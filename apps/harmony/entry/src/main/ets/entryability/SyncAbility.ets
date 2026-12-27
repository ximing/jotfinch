import { workScheduler, WorkSchedulerExtensionAbility } from '@kit.BackgroundTasksKit'
import { backgroundSync } from '../data/Store'
import { finishWork, retryWork, resolveSyncWork } from '../data/SyncWork'

export default class SyncAbility extends WorkSchedulerExtensionAbility {
  private jobs: Map<number, number> = new Map<number, number>()
  private aborters: Map<number, () => void> = new Map<number, () => void>()
  private generation: number = 0

  onWorkStart(work: workScheduler.WorkInfo): void {
    const generation = ++this.generation
    const id = work.workId
    const previousAbort = this.aborters.get(id)
    if (previousAbort) {
      this.aborters.delete(id)
      previousAbort()
    }
    this.jobs.set(id, generation)
    const cancelled = (): boolean => this.jobs.get(id) !== generation
    const bundleName: string = this.context.applicationInfo?.name ?? ''
    resolveSyncWork(work, bundleName).then(async (registered?: workScheduler.WorkInfo) => {
      if (!registered || cancelled()) return
      const space = registered.parameters?.['space']
      if (typeof space !== 'string' || !space) return
      await backgroundSync(
        this.context,
        cancelled,
        space,
        (active: () => boolean) => retryWork(registered, active, bundleName),
        (abort: () => void) => {
          if (cancelled()) {
            abort()
          } else {
            this.aborters.set(id, abort)
          }
        }
      )
    }).catch(() => {
      console.warn('Jotfinch: background sync deferred')
    }).finally(() => {
      if (!cancelled()) {
        this.jobs.delete(id)
        this.aborters.delete(id)
        finishWork(work)
      }
    })
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    const id = work.workId
    this.jobs.delete(id)
    const abort = this.aborters.get(id)
    if (abort) {
      this.aborters.delete(id)
      abort()
    }
  }
}
