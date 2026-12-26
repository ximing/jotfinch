import { workScheduler, WorkSchedulerExtensionAbility } from '@kit.BackgroundTasksKit'
import { backgroundSync } from '../data/Store'
import { finishWork, retryWork, resolveSyncWork } from '../data/SyncWork'

export default class SyncAbility extends WorkSchedulerExtensionAbility {
  private jobs: Map<number, number> = new Map<number, number>()
  private generation: number = 0

  onWorkStart(work: workScheduler.WorkInfo): void {
    const generation = ++this.generation
    const id = work.workId
    this.jobs.set(id, generation)
    const cancelled = (): boolean => this.jobs.get(id) !== generation
    resolveSyncWork(work).then(async (registered?: workScheduler.WorkInfo) => {
      if (!registered || cancelled()) return
      const space = registered.parameters?.['space']
      if (typeof space !== 'string' || !space) return
      await backgroundSync(this.context, cancelled, space, (active: () => boolean) => retryWork(registered, active))
    }).catch(() => {
      console.warn('Jotfinch: background sync deferred')
    }).finally(() => {
      if (!cancelled()) {
        this.jobs.delete(id)
        finishWork(work)
      }
    })
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    this.jobs.delete(work.workId)
  }
}
