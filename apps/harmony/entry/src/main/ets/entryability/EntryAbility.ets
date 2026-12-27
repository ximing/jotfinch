import { Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit'
import { display, KeyboardAvoidMode, window } from '@kit.ArkUI'
import { bindIntentContext } from '../data/IntentsBridge'
import { storeFor } from '../data/Store'
import { parseCardRoute } from '../data/WidgetData'
import { readShare } from '../editor/Transfer'
import { projectHinge, Rect } from './Viewport'

export default class EntryAbility extends UIAbility {
  private main?: window.Window
  private shareId: number = 0

  onCreate(want: Want): void {
    bindIntentContext(this.context)
    PersistentStorage.persistProp('jotfinchTheme', 'system')
    this.onConfigurationUpdate(this.context.config)
    this.open(want)
  }

  onNewWant(want: Want): void {
    this.open(want)
  }

  private async open(want: Want): Promise<void> {
    if (want.action === 'ohos.want.action.sendData' || want.action === 'ohos.want.action.sendMultipleData') {
      const id = ++this.shareId
      try {
        const draft = await readShare(want, this.context.applicationInfo?.name)
        if (this.shareId === id) AppStorage.setOrCreate('incoming', JSON.stringify(draft))
      } catch (_) {
        AppStorage.setOrCreate('entryNotice', '无法读取分享内容，请在原应用重新分享')
      }
    } else if (want.uri?.startsWith('jotfinch://auth/callback?')) {
      try {
        const store = storeFor(this.context)
        await store.ready()
        await store.callback(want.uri)
      } catch (_) {
        AppStorage.setOrCreate('entryNotice', '登录未完成，请重新尝试')
      }
    } else if (want.parameters) {
      const route = parseCardRoute(want.parameters['params'] as Object | string | undefined) ??
        parseCardRoute(want.parameters as Object)
      if (route) {
        AppStorage.setOrCreate('cardRoute', JSON.stringify(route))
      }
    }
  }

  onConfigurationUpdate(config: Configuration): void {
    AppStorage.setOrCreate('systemDark', config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK)
    this.measure()
  }

  private measure = (): void => {
    const win = this.main
    if (!win) return
    try {
      this.updateInsets(win, win.getWindowProperties(), win.getUIContext().vp2px(1) || 1)
    } catch (_) {
      // Window teardown may race the last rotation or folding callback.
    }
  }

  private updateInsets(win: window.Window, props: window.WindowProperties, density: number): void {
    let left = 0
    let top = 0
    let right = 0
    let bottom = 0
    const creases: Rect[] = []
    const bounds = props.windowRect
    for (const type of [window.AvoidAreaType.TYPE_SYSTEM, window.AvoidAreaType.TYPE_CUTOUT,
      window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR]) {
      try {
        const area = win.getWindowAvoidArea(type)
        left = Math.max(left, area.leftRect.width)
        right = Math.max(right, area.rightRect.width)
        top = Math.max(top, area.topRect.height)
        bottom = Math.max(bottom, area.bottomRect.height)
      } catch (_) { /* Optional on external displays. */ }
    }
    // RESIZE_WITH_CARET already ends the page at the docked keyboard.
    // A floating or physical keyboard leaves the navigation inset in place.
    try {
      if (win.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD).bottomRect.height > 0) bottom = 0
    } catch (_) { /* Keep the system inset if keyboard geometry is unavailable. */ }
    try {
      if (display.isFoldable() && display.getFoldStatus() !== display.FoldStatus.FOLD_STATUS_FOLDED) {
        const region = display.getCurrentFoldCreaseRegion()
        if (region.displayId === props.displayId) {
          for (const r of region.creaseRects) {
            creases.push({ left: r.left, top: r.top, width: r.width, height: r.height })
          }
        }
      }
    } catch (_) { /* Continue with window-based layout. */ }
    const content: Rect = {
      left: bounds.left + left, top: bounds.top + top,
      width: bounds.width - left - right, height: bounds.height - top - bottom
    }
    const hinge = projectHinge(content, creases, density)
    AppStorage.setOrCreate('insetLeft', left / density)
    AppStorage.setOrCreate('insetRight', right / density)
    AppStorage.setOrCreate('insetTop', top / density)
    AppStorage.setOrCreate('insetBottom', bottom / density)
    AppStorage.setOrCreate('hingeX', hinge.x)
    AppStorage.setOrCreate('hingeY', hinge.y)
    AppStorage.setOrCreate('hingeWidth', hinge.width)
    AppStorage.setOrCreate('hingeHeight', hinge.height)
  }

  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    let win: window.Window
    try {
      win = stage.getMainWindowSync()
      this.main = win
      await win.setWindowLayoutFullScreen(true).catch(() => {})
      if (this.main !== win) return
      await stage.loadContent('pages/Index')
    } catch (_) {
      if (this.main) await stage.loadContent('pages/Unavailable').catch(() => {})
      return
    }
    if (this.main !== win) return
    this.measure()
    try {
      win.on('windowRectChange', this.measure)
      win.on('avoidAreaChange', this.measure)
      win.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE_WITH_CARET)
      try {
        win.getUIContext().getDragController().setDragEventStrictReportingEnabled(true)
      } catch (_) { /* Optional on older or preview runtimes. */ }
      if (display.isFoldable()) {
        display.on('foldStatusChange', this.measure)
        display.on('foldDisplayModeChange', this.measure)
      }
    } catch (_) {
      // Page-level area observation still handles resizing and split-screen.
      console.warn('Jotfinch: window events unavailable')
    }
  }

  onWindowStageDestroy(): void {
    const win = this.main
    this.main = undefined
    try {
      if (display.isFoldable()) {
        display.off('foldStatusChange', this.measure)
        display.off('foldDisplayModeChange', this.measure)
      }
      win?.off('windowRectChange', this.measure)
      win?.off('avoidAreaChange', this.measure)
    } catch (_) { /* The system may have already invalidated the window. */ }
  }

  onForeground(): void {
    storeFor(this.context).start()
  }

  onBackground(): void {
    storeFor(this.context).background().catch(() => {
      console.warn('Jotfinch: background sync deferred')
    })
  }
}
