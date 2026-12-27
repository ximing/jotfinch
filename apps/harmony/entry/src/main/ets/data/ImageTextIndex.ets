import { BusinessError } from '@kit.BasicServicesKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { textRecognition } from '@kit.CoreVisionKit'
import { image } from '@kit.ImageKit'
import { Journal } from './Journal'

const OCR_SYSCAP = 'SystemCapability.AI.OCR.TextRecognition'
const OCR_MAX_SIDE = 1600
const OCR_MIN_SIDE = 101
const OCR_MAX_CHARS = 10000
const DEFAULT_BATCH_SIZE = 32
const DEFAULT_MAX_PER_PASS = 64
const DEFAULT_YIELD_MS = 20

const ERR_TIMEOUT = 200
const ERR_SERVICE_ABNORMAL = 1001400002

export class OcrServiceError extends Error {
  constructor(message: string = 'OCR service unavailable') {
    super(message)
  }
}

export interface OcrDriver {
  supported(): boolean
  exists(path: string): Promise<boolean>
  init(): Promise<boolean>
  recognize(path: string): Promise<string>
  release(): Promise<void>
}

export interface OcrQueueOptions {
  batchSize?: number
  maxPerPass?: number
  yieldMs?: number
}

interface OcrJob {
  space: string
  journal: Journal
  imagePath: (id: string) => string
  onUpdated: () => void
}

async function decodeForOcr(path: string): Promise<image.PixelMap | undefined> {
  const source = image.createImageSource(path)
  if (!source) return undefined
  let pixelMap: image.PixelMap | undefined = undefined
  try {
    const info = await source.getImageInfo()
    const width = info.size.width
    const height = info.size.height
    if (width < 1 || height < 1) return undefined
    const scale = Math.min(1, OCR_MAX_SIDE / Math.max(width, height))
    const targetWidth = Math.max(1, Math.round(width * scale))
    const targetHeight = Math.max(1, Math.round(height * scale))
    // CoreVisionKit textRecognition requires > 100px on both sides and RGBA_8888 format.
    if (targetWidth < OCR_MIN_SIDE || targetHeight < OCR_MIN_SIDE) return undefined
    pixelMap = await source.createPixelMap({
      desiredSize: { width: targetWidth, height: targetHeight },
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888
    })
    return pixelMap
  } catch (_) {
    if (pixelMap) await pixelMap.release().catch(() => {})
    return undefined
  } finally {
    await source.release().catch(() => {})
  }
}

class NativeOcrDriver implements OcrDriver {
  supported(): boolean {
    try {
      return canIUse(OCR_SYSCAP)
    } catch (_) {
      return false
    }
  }

  async exists(path: string): Promise<boolean> {
    try {
      return await fs.access(path)
    } catch (_) {
      return false
    }
  }

  async init(): Promise<boolean> {
    try {
      return await textRecognition.init()
    } catch (_) {
      return false
    }
  }

  async recognize(path: string): Promise<string> {
    const pixelMap = await decodeForOcr(path)
    if (!pixelMap) return ''
    try {
      const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap }
      const config: textRecognition.TextRecognitionConfiguration = {
        isDirectionDetectionSupported: true
      }
      const result = await textRecognition.recognizeText(visionInfo, config)
      return (result?.value ?? '').slice(0, OCR_MAX_CHARS)
    } catch (error) {
      const code = (error as BusinessError)?.code
      if (code === ERR_TIMEOUT || code === ERR_SERVICE_ABNORMAL) {
        throw new OcrServiceError()
      }
      return ''
    } finally {
      await pixelMap.release().catch(() => {})
    }
  }

  async release(): Promise<void> {
    try {
      await textRecognition.release()
    } catch (_) { /* Best-effort OCR engine cleanup. */ }
  }
}

// Single-flight bounded on-device OCR indexer. Processes one local image at a
// time (CoreVisionKit rejects concurrent calls from the same process), respects
// account switch cancellation, and stores '' for empty or unreadable images so
// they are not retried on every launch.
export class OcrQueue {
  private driver: OcrDriver
  private batchSize: number
  private maxPerPass: number
  private yieldMs: number
  private epoch: number = 0
  private activeSpace: string = ''
  private running: boolean = false
  private pending: boolean = false
  private job?: OcrJob
  private activeRun?: Promise<void>

  constructor(driver?: OcrDriver, options?: OcrQueueOptions) {
    this.driver = driver ?? new NativeOcrDriver()
    this.batchSize = Math.max(1, options?.batchSize ?? DEFAULT_BATCH_SIZE)
    this.maxPerPass = Math.max(1, options?.maxPerPass ?? DEFAULT_MAX_PER_PASS)
    this.yieldMs = Math.max(0, options?.yieldMs ?? DEFAULT_YIELD_MS)
  }

  schedule(space: string, journal: Journal, imagePath: (id: string) => string, onUpdated: () => void): void {
    if (!this.driver.supported()) return
    const next: OcrJob = { space: space, journal: journal, imagePath: imagePath, onUpdated: onUpdated }
    if (this.running) {
      if (this.activeSpace !== space) {
        // Account switched while an image was mid-recognition. Invalidate the
        // in-flight pass so it cannot write or notify for the old space, then
        // start the new space once the single-flight OCR engine finishes.
        this.epoch++
        this.activeSpace = space
      }
      this.job = next
      this.pending = true
      return
    }
    this.activeSpace = space
    this.job = next
    this.pending = false
    const epoch = this.epoch
    this.running = true
    this.activeRun = this.run(epoch, next)
  }

  cancel(): void {
    this.epoch++
    this.activeSpace = ''
    this.pending = false
    this.job = undefined
  }

  // Useful in tests to wait until the active pass drains cleanly.
  async idle(): Promise<void> {
    while (this.activeRun) {
      const current = this.activeRun
      await current
      if (this.activeRun === current && !this.running) break
    }
  }

  private async run(epoch: number, job: OcrJob): Promise<void> {
    let initialized = false
    try {
      const skipped = new Set<string>()
      let processed = 0
      while (this.epoch === epoch && processed < this.maxPerPass) {
        const missing = job.journal.library.missingOcrIds(this.batchSize)
        const candidates = missing.filter((id: string) => !skipped.has(id))
        if (!candidates.length) break
        let handledInBatch = 0
        for (const id of candidates) {
          if (this.epoch !== epoch || processed >= this.maxPerPass) break
          const path = job.imagePath(id)
          if (!path || !(await this.driver.exists(path))) {
            skipped.add(id)
            continue
          }
          if (this.epoch !== epoch) break
          if (!initialized) {
            const ok = await this.driver.init()
            if (!ok) return
            initialized = true
            if (this.epoch !== epoch) break
          }
          let text = ''
          try {
            text = (await this.driver.recognize(path)).slice(0, OCR_MAX_CHARS)
          } catch (error) {
            if (error instanceof OcrServiceError) return
            text = ''
          }
          if (this.epoch !== epoch) break
          try {
            job.journal.library.putOcr(id, text)
          } catch (_) {
            return
          }
          processed++
          handledInBatch++
          if (text.trim().length > 0 && this.epoch === epoch) {
            job.onUpdated()
          }
          if (this.epoch === epoch && processed < this.maxPerPass) {
            await new Promise<void>((resolve) => { setTimeout(() => resolve(), this.yieldMs) })
          }
        }
        if (handledInBatch === 0) break
      }
    } finally {
      if (initialized) {
        await this.driver.release()
      }
      this.running = false
      if (this.pending && this.job) {
        const nextJob = this.job
        const nextEpoch = this.epoch
        this.pending = false
        this.running = true
        this.activeRun = this.run(nextEpoch, nextJob)
      } else {
        this.activeRun = undefined
      }
    }
  }
}
