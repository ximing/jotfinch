import { common } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'

// Serialize transitions, including close-during-open and an immediate second
// share. Restore only a privacy flag this app actually changed.
export class SharePrivacy {
  private queue: Promise<void> = Promise.resolve()
  private owned?: window.Window
  private generation: number = 0

  protect(context: common.UIAbilityContext): Promise<boolean> {
    const request = ++this.generation
    const result = this.queue.then(async (): Promise<boolean> => {
      if (request !== this.generation) return false
      const win = await window.getLastWindow(context)
      if (request !== this.generation) return false
      if (this.owned && this.owned !== win) await this.restore()
      if (!win.getWindowProperties().isPrivacyMode) {
        await win.setWindowPrivacyMode(true)
        this.owned = win
      }
      return request === this.generation
    })
    this.queue = result.then(() => {}, () => {})
    return result
  }

  private async restore(): Promise<void> {
    const win = this.owned
    if (!win) return
    this.owned = undefined
    try {
      await win.setWindowPrivacyMode(false)
    } catch (_) {
      // If the window is still alive, retry when the next share closes.
      this.owned = win
    }
  }

  close(): Promise<void> {
    this.generation++
    this.queue = this.queue.then(async () => {
      if (!this.owned) return
      // Allow ArkUI to remove the protected sheet before restoring capture.
      await new Promise<void>((resolve) => { setTimeout(() => resolve(), 34) })
      await this.restore()
    })
    return this.queue
  }
}

export const sharePrivacy = new SharePrivacy()
