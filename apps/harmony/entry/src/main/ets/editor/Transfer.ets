import { common, Want } from '@kit.AbilityKit'
import { util } from '@kit.ArkTS'
import { BusinessError, pasteboard, zlib } from '@kit.BasicServicesKit'
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit'
import { image } from '@kit.ImageKit'
import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { systemShare } from '@kit.ShareKit'
import { Block, BUNDLE_NAME, makeBlock, MAX_BLOCKS, Note, uuid } from '../data/Model'
import { ImageBatch, Store } from '../data/Store'
import { downsampleSize, exifTransform, markdown, sharedBlocks, textOf } from './Editing'

export interface SharedDraft {
  text: string
  uris: string[]
}

interface Photo {
  bytes: ArrayBuffer
  mime: string
}

const PICKER_LIMIT = 500
const MAX_BYTES = 10 * 1024 * 1024

// Surface explicit validation failures, but do not expose file paths or
// provider diagnostics from a platform BusinessError in a toast or sheet.
function fileError(error: Error, message: string): Error {
  return new Error((error as BusinessError).code !== undefined ? message : error.message || message)
}

async function withFile<T>(path: string, flags: number, action: (fd: number) => Promise<T>): Promise<T> {
  try {
    const file = await fs.open(path, flags)
    try {
      return await action(file.fd)
    } finally {
      await fs.close(file)
    }
  } catch (error) {
    throw fileError(error as Error, '无法访问文件，请检查授权和存储空间')
  }
}

// External Wants must never be able to turn an app-private absolute path into a shared attachment.
export function externalFile(uri: string, bundleName: string = BUNDLE_NAME): boolean {
  const self = (bundleName || BUNDLE_NAME).toLowerCase()
  return /^file:\/\/[a-zA-Z0-9_.-]+\//.test(uri) && !uri.toLowerCase().startsWith('file://' + self + '/') &&
    !/(^|\/)\.\.(\/|$)|%2e%2e|%00/i.test(uri)
}

export async function readShare(want: Want, bundleName: string = BUNDLE_NAME): Promise<SharedDraft> {
  let records: systemShare.SharedRecord[]
  try {
    records = (await systemShare.getSharedData(want)).getRecords()
  } catch (_) {
    throw new Error('无法读取分享内容，请重新分享')
  }
  const uris: string[] = []
  const lines: string[] = []
  for (const record of records) {
    const title = record.title?.split('\n')[0].trim() ?? ''
    const content = record.content?.trim() ?? ''
    if (title && !content.startsWith(title)) lines.push(title)
    if (content) lines.push(content)
    if (record.uri) {
      if (record.utd === 'general.hyperlink' && /^https?:\/\//i.test(record.uri)) {
        if (content !== record.uri) lines.push(record.uri)
      } else {
        if (!externalFile(record.uri, bundleName)) throw new Error('图片地址无效')
        uris.push(record.uri)
      }
    } else if (record.utd !== 'general.plain-text' && record.utd !== 'general.hyperlink' &&
      record.utd !== 'general.text') {
      throw new Error('无法读取分享的图片')
    }
  }
  const text = lines.join('\n').replace(/[\u0000\uFFFC]/g, '').trim()
  if (!text && !uris.length) throw new Error('请选择文字、链接或图片')
  checkCapacity(text, uris.length)
  return { text: text, uris: uris }
}

function suffix(mime: string): string {
  if (mime === 'image/jpeg') return 'jpg'
  if (mime === 'image/png') return 'png'
  if (mime === 'image/webp') return 'webp'
  throw new Error('仅支持 JPEG、PNG 和 WebP 图片')
}

async function inspect(source: image.ImageSource): Promise<string> {
  try {
    const info = await source.getImageInfo()
    const pixels = info.size.width * info.size.height
    if (pixels < 1 || pixels > 64000000) throw new Error('图片超过 6400 万像素')
    suffix(info.mimeType)
    // A valid header alone does not guarantee that the shared stream can be decoded.
    const scale = Math.min(1, 256 / Math.max(info.size.width, info.size.height))
    const sample = await source.createPixelMap({
      desiredSize: {
        width: Math.max(1, Math.round(info.size.width * scale)),
        height: Math.max(1, Math.round(info.size.height * scale))
      }
    })
    await sample.release()
    return info.mimeType
  } finally {
    await source.release()
  }
}

export async function decodePreview(path: string, maxSide: number): Promise<image.PixelMap> {
  const source = image.createImageSource(path)
  if (!source) throw new Error('无法解码图片')
  let pixelMap: image.PixelMap | undefined = undefined
  try {
    const info = await source.getImageInfo()
    if (info.size.width < 1 || info.size.height < 1) throw new Error('图片尺寸无效')
    let orientation = ''
    try {
      orientation = await source.getImageProperty(image.PropertyKey.ORIENTATION)
    } catch (_) { /* PNG, WebP or EXIF-less JPEGs have no orientation tag. */ }
    const transform = exifTransform(orientation)
    const needsTransform = transform.flipH || transform.flipV || transform.rotate !== 0
    const desiredSize = downsampleSize(info.size.width, info.size.height, maxSide)
    pixelMap = await source.createPixelMap({ desiredSize: desiredSize, editable: needsTransform })
    if (transform.flipH || transform.flipV) await pixelMap.flip(transform.flipH, transform.flipV)
    if (transform.rotate) await pixelMap.rotate(transform.rotate)
    return pixelMap
  } catch (error) {
    if (pixelMap) await pixelMap.release().catch(() => {})
    throw error instanceof Error ? error : new Error('无法解码图片')
  } finally {
    await source.release().catch(() => {})
  }
}

async function photo(uri: string, bundleName: string = BUNDLE_NAME): Promise<Photo> {
  if (!externalFile(uri, bundleName)) throw new Error('图片地址无效')
  return withFile<Photo>(uri, fs.OpenMode.READ_ONLY, async (fd: number): Promise<Photo> => {
    const length = (await fs.stat(fd)).size
    if (length < 1 || length > MAX_BYTES) throw new Error('单张图片上限为 10 MiB')
    const bytes = new ArrayBuffer(length)
    if (await fs.read(fd, bytes) !== length) throw new Error('原图读取不完整')
    const mime = await inspect(image.createImageSource(bytes))
    return { bytes: bytes, mime: mime }
  })
}

function checkCapacity(text: string, images: number): void {
  const lines = text.trim() ? text.replace(/\r\n?/g, '\n').split('\n').length : 0
  if (lines + images + (images ? 1 : 0) > MAX_BLOCKS) throw new Error('内容超出单篇备忘的段落上限')
}

async function importPhotos(batch: ImageBatch, uris: string[], valid: () => boolean,
  progress: (count: number) => void, bundleName: string = BUNDLE_NAME): Promise<Block[]> {
  const pictures: Block[] = []
  for (const uri of uris) {
    batch.verify()
    if (!valid()) throw new Error('已取消导入')
    // Stage before reading the next file. Only IDs, never all original byte
    // buffers, are held for the duration of a multi-image selection.
    const item = await photo(uri, bundleName)
    if (!valid()) throw new Error('已取消导入')
    const block = makeBlock('image')
    block.attachmentId = await batch.stage(item.bytes, item.mime)
    pictures.push(block)
    progress(pictures.length)
  }
  batch.verify()
  if (!valid()) throw new Error('已取消导入')
  return pictures
}

async function selectedFiles(context: common.UIAbilityContext, documents: boolean): Promise<string[]> {
  try {
    if (documents) {
      const options = new picker.DocumentSelectOptions()
      options.fileSuffixFilters = ['图片|.jpg,.jpeg,.png,.webp']
      options.maxSelectNumber = PICKER_LIMIT
      return await new picker.DocumentViewPicker(context).select(options)
    }
    const options = new photoAccessHelper.PhotoSelectOptions()
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE
    options.maxSelectNumber = PICKER_LIMIT
    return (await new photoAccessHelper.PhotoViewPicker().select(options)).photoUris
  } catch (_) {
    throw new Error('无法打开选择器，请重新选择图片')
  }
}

async function runImageBatch(batch: ImageBatch, uris: string[], valid: () => boolean,
  insert: (pictures: Block[]) => void, progress: (count: number) => void,
  bundleName: string): Promise<void> {
  try {
    const pictures = await importPhotos(batch, uris, valid, progress, bundleName)
    batch.verify()
    if (!valid()) throw new Error('已取消导入')
    insert(pictures)
  } catch (error) {
    batch.rollback()
    throw new Error((error as Error).message || '未能添加图片')
  }
}

export async function importImageUris(store: Store, uris: string[], valid: () => boolean,
  insert: (pictures: Block[]) => void, progress: (count: number) => void = () => {},
  bundleName: string = BUNDLE_NAME): Promise<void> {
  if (!uris.length) return
  const batch = store.beginImages()
  await runImageBatch(batch, uris, valid, insert, progress, bundleName)
}

export async function pickPhotos(context: common.UIAbilityContext, store: Store, documents: boolean,
  valid: () => boolean, insert: (pictures: Block[]) => void,
  progress: (count: number) => void = () => {}): Promise<void> {
  const batch = store.beginImages()
  let uris: string[]
  try {
    uris = await selectedFiles(context, documents)
  } catch (error) {
    batch.rollback()
    throw new Error((error as Error).message || '未能添加图片')
  }
  if (!uris.length) return
  const bundleName = context.applicationInfo?.name || BUNDLE_NAME
  await runImageBatch(batch, uris, valid, insert, progress, bundleName)
}

export async function appendShare(store: Store, target: string, folder: string, draft: SharedDraft,
  valid: () => boolean = () => true, progress: (count: number) => void = () => {},
  bundleName: string = BUNDLE_NAME): Promise<Note> {
  if (!draft.text.trim() && !draft.uris.length) throw new Error('无法保存分享内容')
  checkCapacity(draft.text, draft.uris.length)
  const batch = store.beginImages()
  try {
    const pictures = await importPhotos(batch, draft.uris, valid, progress, bundleName)
    batch.verify()
    if (!valid()) throw new Error('已取消导入')
    return store.acceptShare(target, folder, sharedBlocks(!target, draft.text, pictures))
  } catch (error) {
    batch.rollback()
    throw new Error((error as Error).message || '未能保存，请重新分享')
  }
}

async function extension(path: string): Promise<string> {
  return withFile<string>(path, fs.OpenMode.READ_ONLY, async (fd: number): Promise<string> => {
    return suffix(await inspect(image.createImageSource(fd)))
  })
}

async function saveAs(context: common.UIAbilityContext, path: string, name: string,
  valid: () => boolean = () => true): Promise<void> {
  try {
    const destinations = await new picker.DocumentViewPicker(context).save({ newFileNames: [name] })
    if (!destinations.length) return
    if (!valid()) throw new Error('账号已变更')
    await withFile<void>(destinations[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC, async (fd: number) => {
      if (!valid()) throw new Error('账号已变更')
      await fs.copyFile(path, fd)
    })
  } catch (error) {
    throw fileError(error as Error, '无法保存，请检查文件位置和存储空间')
  }
}

export async function savePhoto(context: common.UIAbilityContext, path: string, valid: () => boolean): Promise<void> {
  const type = await extension(path)
  if (!valid()) throw new Error('账号已变更')
  await saveAs(context, path, 'Jotfinch-' + Date.now() + '.' + type, valid)
}

export async function copyPhoto(context: common.UIAbilityContext, path: string, valid: () => boolean): Promise<void> {
  if (!valid()) throw new Error('账号已变更')
  const folder = context.cacheDir + '/clipboard'
  let copy = ''
  try {
    if (!fs.accessSync(folder)) await fs.mkdir(folder, true)
    for (const name of await fs.listFile(folder)) {
      const previous = folder + '/' + name
      if ((await fs.stat(previous)).mtime * 1000 < Date.now() - 3600000) await fs.unlink(previous)
    }
    copy = folder + '/' + uuid() + '.' + await extension(path)
    if (!valid()) throw new Error('账号已变更')
    await fs.copyFile(path, copy)
    if (!valid()) throw new Error('账号已变更')
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_URI, fileUri.getUriFromPath(copy))
    // HarmonyOS has no EXTRA_IS_SENSITIVE preview-hiding flag and ShareOption.INAPP
    // would block pasting into other apps on this device. Set the non-deprecated
    // LOCALDEVICE option instead of relying on the deprecated CROSSDEVICE default.
    const property = data.getProperty()
    property.shareOption = pasteboard.ShareOption.LOCALDEVICE
    data.setProperty(property)
    await pasteboard.getSystemPasteboard().setData(data)
  } catch (error) {
    if (copy) await fs.unlink(copy).catch(() => {})
    throw fileError(error as Error, '无法复制图片')
  }
}

function archiveName(index: number, note: Note): string {
  const title = note.blocks.map((b: Block) => textOf(b).trim()).find((s: string) => s.length > 0) ?? ''
  const name = Array.from(title.replace(/[^\p{L}\p{N} _-]/gu, '_').trim()).slice(0, 52).join('') || '备忘'
  return index.toString().padStart(3, '0') + '-' + name + '.md'
}

async function writeMarkdown(path: string, text: string): Promise<void> {
  const flags = fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC
  await withFile<void>(path, flags, async (fd: number) => {
    const expected = util.TextEncoder.create().encodeInto(text).byteLength
    if (await fs.write(fd, text) !== expected) throw new Error('导出内容写入不完整')
  })
}

// Build privately first. Opening the save picker must never leave a partial archive for missing images.
export async function exportZip(context: common.UIAbilityContext, store: Store, notes: Array<Note | string>): Promise<void> {
  if (!notes.length) throw new Error('没有可导出的备忘')
  const valid = store.sessionValid()
  const root = context.cacheDir + '/' + uuid()
  const folder = root + '/Jotfinch'
  const zip = root + '/Jotfinch.zip'
  const images = new Map<string, string>()
  try {
    await fs.mkdir(folder, true)
    let index = 0
    for (const item of notes) {
      if (!valid()) throw new Error('账号已变更')
      const note = typeof item === 'string' ? store.note(item) : item
      if (!note || (typeof item === 'string' && (note.deleted || note.id !== item))) {
        throw new Error('备忘已更改，请重新导出')
      }
      for (const block of note.blocks) {
        const id = block.attachmentId
        if (!id || images.has(id)) continue
        if (!valid()) throw new Error('账号已变更')
        const original = store.imagePath(id)
        if (!fs.accessSync(original)) throw new Error('请等待原图下载完成后再导出')
        const relative = 'images/picture-' + (images.size + 1) + '.' + await extension(original)
        if (images.size === 0) await fs.mkdir(folder + '/images')
        await fs.copyFile(original, folder + '/' + relative)
        images.set(id, relative)
      }
      await writeMarkdown(folder + '/' + archiveName(++index, note), markdown(note, images))
    }
    if (!valid()) throw new Error('账号已变更')
    await zlib.compressFile(folder, zip, {})
    if (!valid()) throw new Error('账号已变更')
    await saveAs(context, zip, 'Jotfinch-' + Date.now() + '.zip', valid)
  } catch (error) {
    throw fileError(error as Error, '导出失败，请检查存储空间和文件授权')
  } finally {
    // A cache eviction during the picker must not mask a successful save.
    try {
      await fs.rmdir(root)
    } catch (_) { /* Cache files are private to this app. */ }
  }
}
