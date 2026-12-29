import { backgroundTaskManager, workScheduler } from '@kit.BackgroundTasksKit'
import { connection as networks } from '@kit.NetworkKit'
import { BUNDLE_NAME } from './Model'

const PERIODIC = 1
const RETRY = 2
const NEXT_RETRY = 3
const RETRY_DELAY = 15000

function job(id: number, space: string, attempt: number = 0, bundleName: string = BUNDLE_NAME): workScheduler.WorkInfo {
  const work: workScheduler.WorkInfo = {
    workId: id,
    bundleName: bundleName || BUNDLE_NAME,
    abilityName: 'SyncAbility',
    networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
    isPersisted: true,
    parameters: { space: space, attempt: attempt }
  }
  if (id === PERIODIC) {
    work.isRepeat = true
    work.repeatCycleTime = 30 * 60 * 1000
  } else {
    work.earliestStartTime = Math.min(15 * 60 * 1000, RETRY_DELAY * Math.pow(2, attempt))
  }
  return work
}

function isRetry(id: number): boolean {
  return id === RETRY || id === NEXT_RETRY
}

// The system can deliver only a work ID. Recover its own registration, never
// infer an account from the current UI. backgroundSync checks the session again.
export async function resolveSyncWork(work: workScheduler.WorkInfo,
  bundleName: string = BUNDLE_NAME): Promise<workScheduler.WorkInfo | undefined> {
  const id = work.workId
  if (id !== PERIODIC && !isRetry(id)) return undefined
  const space = work.parameters?.['space']
  if (space !== undefined) return typeof space === 'string' && space ? work : undefined
  const expectedBundle = bundleName || BUNDLE_NAME
  try {
    const jobs = await workScheduler.obtainAllWorks()
    return jobs.find((registered: workScheduler.WorkInfo) => {
      const owner = registered.parameters?.['space']
      return registered.workId === id && registered.bundleName === expectedBundle &&
        registered.abilityName === 'SyncAbility' && typeof owner === 'string' && !!owner
    })
  } catch (_) {
    // Without a registration we cannot safely associate this trigger with a session.
    return undefined
  }
}

// Do not reuse the ID of a running extension task. Register the next attempt
// before releasing the current one, and never retry an obsolete session.
export async function retryWork(previous: workScheduler.WorkInfo, active: () => boolean,
  bundleName: string = ''): Promise<void> {
  const space = previous.parameters?.['space']
  if (!active() || typeof space !== 'string' || !space) return
  try {
    const jobs = await workScheduler.obtainAllWorks()
    if (!active() || jobs.some((item: workScheduler.WorkInfo) => isRetry(item.workId) &&
      item.workId !== previous.workId && item.parameters?.['space'] === space)) return
    const prior = Number(previous.parameters?.['attempt'] ?? 0)
    const attempt = Number.isSafeInteger(prior) && prior >= 0 ? Math.min(6, prior + 1) : 1
    const resolvedBundle = bundleName || previous.bundleName || BUNDLE_NAME
    workScheduler.startWork(job(previous.workId === RETRY ? NEXT_RETRY : RETRY, space, attempt, resolvedBundle))
  } catch (_) { /* Periodic work is still available when retries are restricted. */ }
}

export function finishWork(work: workScheduler.WorkInfo): void {
  try {
    // Keep the low-frequency job registered, release this one-shot for good.
    workScheduler.stopWork(work, isRetry(work.workId))
  } catch (_) { /* The OS may already have stopped a completed one-shot. */ }
}

// Never move a pending one-shot's deadline on each keystroke. Reconcile the
// latest request after obtainAllWorks, including pause or a switch in flight.
export class SyncWork {
  private bundleName: string
  private space: string = ''
  private pending: boolean = false
  private checking: boolean = false
  private checkedAt: number = -1

  constructor(bundleName: string = BUNDLE_NAME) {
    this.bundleName = bundleName || BUNDLE_NAME
  }

  setBundleName(bundleName?: string): void {
    if (bundleName) this.bundleName = bundleName
  }

  async update(space: string, pending: boolean, force: boolean = false): Promise<void> {
    const now = Date.now()
    if (!force && this.space === space && this.pending === pending &&
      this.checkedAt >= 0 && now >= this.checkedAt && now - this.checkedAt < RETRY_DELAY) return
    this.space = space
    this.pending = pending
    if (this.checking) return
    this.checking = true
    try {
      const jobs = await workScheduler.obtainAllWorks()
      let periodic = false
      let retry = false
      for (const prior of jobs) {
        const id = prior.workId
        if (id !== PERIODIC && !isRetry(id)) continue
        if (this.space && prior.parameters?.['space'] === this.space) {
          if (id === PERIODIC) {
            periodic = true
            continue
          }
          if (this.pending && !retry) {
            retry = true
            continue
          }
        }
        workScheduler.stopWork(prior, true)
      }
      if (this.space && !periodic) workScheduler.startWork(job(PERIODIC, this.space, 0, this.bundleName))
      if (this.space && this.pending && !retry) workScheduler.startWork(job(RETRY, this.space, 0, this.bundleName))
      this.checkedAt = Date.now()
    } catch (_) {
      // OS policy can deny background work. Foreground triggers keep running.
      this.checkedAt = -1
    } finally {
      this.checking = false
    }
  }
}

// Extensions must not remove a job that a foreground login just replaced.
export async function enqueueExternalSync(space: string, bundle: string, active: () => boolean): Promise<void> {
  try {
    if (!space || space === 'local' || !active()) return
    const jobs = await workScheduler.obtainAllWorks()
    if (!active() || jobs.some((work: workScheduler.WorkInfo) => isRetry(work.workId) &&
      work.parameters?.['space'] === space)) return
    const id = jobs.some((work: workScheduler.WorkInfo) => work.workId === RETRY) ? NEXT_RETRY : RETRY
    if (!jobs.some((work: workScheduler.WorkInfo) => work.workId === id)) workScheduler.startWork(job(id, space, 0, bundle))
  } catch (_) { /* A periodic task and the next foreground sync remain available. */ }
}

export class EditBurst {
  private first: number = -1

  delay(now: number): number {
    if (this.first < 0 || now < this.first) this.first = now
    return Math.min(400, Math.max(0, this.first + 2000 - now))
  }

  reset(): void {
    this.first = -1
  }
}

export class NetworkWatch {
  private watch?: networks.NetConnection

  start(available: () => void): void {
    if (this.watch) return
    try {
      const net = networks.createNetConnection()
      this.watch = net
      net.on('netAvailable', () => {
        if (this.watch === net) available()
      })
      net.register((error) => {
        if (error && this.watch === net) this.watch = undefined
        if (!error && this.watch !== net) this.release(net)
      })
    } catch (_) {
      this.watch = undefined
    }
  }

  private release(net: networks.NetConnection): void {
    try {
      net.unregister(() => {})
    } catch (_) { /* The network service may already be gone. */ }
  }

  stop(): void {
    const previous = this.watch
    this.watch = undefined
    if (previous) this.release(previous)
  }
}

// Return a release function so a foreground transition also ends the request.
export function transient(expired: () => void): () => void {
  let requestId = -1
  const release = (): void => {
    if (requestId < 0) return
    const id = requestId
    requestId = -1
    try {
      if (canIUse('SystemCapability.ResourceSchedule.BackgroundTaskManager.TransientTask')) {
        backgroundTaskManager.cancelSuspendDelay(id)
      }
    } catch (_) { /* Already reclaimed by the system. */ }
  }
  try {
    if (canIUse('SystemCapability.ResourceSchedule.BackgroundTaskManager.TransientTask')) {
      const info = backgroundTaskManager.requestSuspendDelay('保存并同步备忘', () => {
        expired()
        release()
      })
      requestId = info.requestId
    }
  } catch (_) { /* Try the flush in the remaining lifecycle time. */ }
  return release
}
