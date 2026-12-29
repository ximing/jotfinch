import { common, Want } from '@kit.AbilityKit'
import { LengthMetrics, window } from '@kit.ArkUI'
import { formInfo, formProvider } from '@kit.FormKit'
import { Block, makeBlock, makeNote, Note, Version } from '../data/Model'
import { Store, storeFor } from '../data/Store'
import { CardRoute, parseCardRoute } from '../data/WidgetData'
import { Workspace } from '../data/Workspace'
import { sharePrivacy } from '../entryability/SharePrivacy'
import { EditorSession, NoteEditor } from '../editor/NoteEditor'
import { allowedDropTypes, DROP_OPTIONS, hasDroppableContent, loadDropDraft } from '../editor/DragDrop'
import { HistoryViewer } from '../editor/Viewer'
import { appendShare, exportZip, SharedDraft } from '../editor/Transfer'
import { ADD, CLOSE, DOTS, FOLDER, glyph, NOTES, PANEL, PIN, TRASH } from './Glyph'
import { Counts, Filter, FolderItem, Matches, plain, Preview, targetOf, titleOf } from '../data/LibraryIndex'
import { dialogArea, DialogArea, drawerTarget, drawerWidth, folderError, panes, Panes, tint } from './Library'
import { CardSource } from './CardSource'
import { NoteCard } from './NoteCard'
import { Palette, palette } from './Palette'
import { SharePane } from './SharePane'

interface Recovery {
  note: Note
  previous: Note
}

@Entry
@Component
struct Index {
  @StorageProp('insetTop') private insetTop: number = 0
  @StorageProp('insetBottom') private insetBottom: number = 0
  @StorageProp('insetLeft') private insetLeft: number = 0
  @StorageProp('insetRight') private insetRight: number = 0
  @StorageProp('hingeX') @Watch('reflow') private hingeX: number = 0
  @StorageProp('hingeY') @Watch('reflow') private hingeY: number = 0
  @StorageProp('hingeWidth') @Watch('reflow') private hingeWidth: number = 0
  @StorageProp('hingeHeight') @Watch('reflow') private hingeHeight: number = 0
  @StorageProp('systemDark') @Watch('appearance') private systemDark: boolean = false
  @StorageLink('jotfinchTheme') @Watch('appearance') private theme: string = 'system'
  @StorageLink('incoming') @Watch('handleShare') private incoming: string = ''
  @StorageLink('cardRoute') @Watch('handleCardRoute') private cardRoute: string = ''
  @StorageLink('entryNotice') @Watch('notifyEntry') private entryNotice: string = ''

  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext
  private store: Store = storeFor(this.context)
  private openRequest: number = 0
  @State private opened: boolean = false
  @State private openError: boolean = false
  private scroller: ListScroller = new ListScroller()
  private editor: EditorSession = new EditorSession()
  private search: SearchController = new SearchController()
  private cards: CardSource = new CardSource()
  private searchTimer: number = -1
  private checkpointTimer: number = -1
  private restoreTimer: number = -1
  private resumeList: boolean = false
  private first: number = 0
  private top: number = 0
  private measured: boolean = false
  private refreshTimer: number = -1
  private firstEdit: boolean = false
  private failed: Note | undefined = undefined
  private beforeFailure: Note | undefined = undefined
  private moving: string[] = []
  private recovery: Map<string, Recovery> = new Map<string, Recovery>()
  private openingShare: boolean = false
  private currentSession: () => boolean = () => false
  private shareRequest: number = 0
  private draft: SharedDraft = { text: '', uris: [] }
  private exporting: boolean = false

  @State private widthVp: number = 360
  @State private heightVp: number = 720
  @State private layout: Panes = panes(360, 720, 0, 0, 0, 0)
  @State private dialogBounds: DialogArea = dialogArea(360, 720, 0, 0, 0, 0)
  @State private dark: boolean = false
  @State private colors: Palette = palette(false)
  @State @Watch('workspaceChanged') private drawer: boolean = false
  @State private drawerProgress: number = 0
  private dragFrom: number = 0
  private dragAt: number = -1
  @State @Watch('workspaceChanged') private section: string = 'all'
  @State @Watch('workspaceChanged') private folder: string = ''
  @State @Watch('workspaceChanged') private tasks: boolean = false
  @State @Watch('workspaceChanged') private query: string = ''
  @State private matches: Matches = { total: 0, remaining: 0 }
  @State private needle: string = ''
  @State private totals: Counts = { all: 0, pinned: 0, trash: 0, folders: [] }
  @State @Watch('workspaceChanged') private selecting: boolean = false
  @State @Watch('workspaceChanged') private selected: string[] = []
  @State @Watch('workspaceChanged') private active: Note | undefined = undefined
  @State private target: string = ''
  @State private lookup: string = ''
  @State private unsaved: boolean = false
  @State private panel: string = ''
  @State private chosen: Note | undefined = undefined
  @State private versions: Version[] = []
  @State private input: string = ''
  @State private oldName: string = ''
  @State private error: string = ''
  @State private shareBusy: boolean = false
  @State private space: string = ''
  @State private account: string = ''
  @State private server: string = ''
  @State private status: string = ''
  @State private pending: number = 0
  @State private paused: boolean = false
  @State private expired: boolean = false
  @State private dropTarget: string = ''
  private dropBusy: boolean = false

  aboutToAppear(): void {
    this.appearance()
    this.prepare()
  }

  private async prepare(): Promise<void> {
    const request = ++this.openRequest
    this.openError = false
    try {
      if (!this.store.initialized) await this.store.ready()
      if (request !== this.openRequest) return
      this.attach()
    } catch (_) {
      if (request === this.openRequest) {
        this.openError = true
        this.opened = false
      }
    }
  }

  private attach(): void {
    this.store.checkpoint = () => this.checkpoint()
    this.editor.changed = () => this.workspaceChanged()
    this.store.notice = (message: string) => this.toast(message)
    this.cards.failed = () => this.toast('读取列表失败，请重新打开分类')
    this.reload()
    this.store.changed = () => this.changed()
    this.opened = true
    this.handleShare()
    this.handleCardRoute()
    this.notifyEntry()
  }

  aboutToDisappear(): void {
    this.openRequest++
    this.closePrivacy()
    this.checkpoint()
    this.store.checkpoint = () => {}
    this.editor.changed = () => {}
    clearTimeout(this.restoreTimer)
    clearTimeout(this.refreshTimer)
    clearTimeout(this.searchTimer)
    this.store.changed = () => {}
    this.store.notice = () => {}
  }

  private workspaceChanged(): void {
    if (this.checkpointTimer === -1) this.checkpointTimer = setTimeout(() => this.checkpoint(), 750)
  }

  private listVisible(): boolean {
    return this.matches.total > 0 && (this.layout.split || !this.active)
  }

  private checkpoint(): void {
    clearTimeout(this.checkpointTimer)
    this.checkpointTimer = -1
    if (!this.space || this.space !== this.store.space) return
    try {
      if (this.listVisible() && !this.resumeList && this.measured) {
        const rect = this.scroller.getItemRect(this.first)
        if (rect.height > 0) this.top = rect.y
      }
    } catch (_) { /* Layout can detach before the window closes. */ }
    const state: Workspace = {
      section: this.section, folder: this.folder, tasks: this.tasks, query: this.query,
      drawer: this.drawer, selecting: this.selecting, selected: this.selected.slice(),
      first: this.first, top: this.top
    }
    try {
      if (this.active) state.editor = this.editor.capture(this.active.id)
      this.store.saveWorkspace(this.space, state)
    } catch (_) {
      // Navigation state is best effort. Content is committed separately.
    }
  }

  private resume(state: Workspace): void {
    this.section = state.section
    this.folder = state.folder
    this.tasks = state.tasks
    this.query = state.query
    this.needle = state.query.trim()
    this.setDrawer(state.drawer && this.layout.side === 0, false)
    this.selecting = state.selecting
    this.selected = state.selected
    this.first = state.first
    this.top = state.top
    this.resumeList = !!state.first || !!state.top
    if (state.editor) {
      const note = this.store.note(state.editor.id)
      if (note && note.deleted === (this.section === 'trash')) {
        this.editor.restore = state.editor
        this.lookup = this.needle
        this.active = note
        this.firstEdit = true
      }
    }
  }

  private restoreList(): void {
    if (!this.resumeList || !this.measured || !this.listVisible() || this.restoreTimer !== -1) return
    this.restoreTimer = setTimeout(() => {
      this.restoreTimer = -1
      if (!this.resumeList || !this.listVisible()) return
      this.first = Math.min(this.first, this.matches.total - 1)
      try {
        this.scroller.scrollToIndex(this.first, false, ScrollAlign.START, { extraOffset: LengthMetrics.vp(-this.top) })
        this.resumeList = false
      } catch (_) { /* Retry when the list has a visible layout. */ }
    }, 16)
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message })
    } catch {
      // An in-flight export can finish after the ability has lost its window.
    }
  }

  private notifyEntry(): void {
    if (this.entryNotice) {
      const text = this.entryNotice
      this.entryNotice = ''
      this.toast(text)
    }
  }

  private handleCardRoute(): void {
    if (!this.opened || !this.cardRoute) return
    const raw = this.cardRoute
    this.cardRoute = ''
    const route: CardRoute | undefined = parseCardRoute(raw)
    if (!route || !this.canLeave()) return
    this.dismiss()
    this.setDrawer(false, false)
    this.endSelection()
    const sameSpace = !route.space || route.space === this.space
    const section = sameSpace ? route.section : 'all'
    const folder = sameSpace && section === 'folder' &&
      this.totals.folders.some((item: FolderItem) => item.name === route.folder) ? route.folder : ''
    const resolvedSection = section === 'folder' && !folder && route.folder ? 'all' : section
    if (route.action === 'openNote' && sameSpace && route.noteId) {
      const note = this.fresh(route.noteId)
      if (note && !note.deleted) {
        this.browse(resolvedSection, folder, route.tasks)
        this.openNote(note, route.targetBlock)
        return
      }
      this.toast('原备忘已移出')
    }
    if (route.action === 'search') {
      this.browse(resolvedSection, folder, route.tasks)
      if (!this.layout.split) this.active = undefined
      if (route.query) {
        this.query = route.query
        this.resetList()
      } else {
        setTimeout(() => {
          try {
            this.getUIContext().getFocusController().requestFocus('library-search')
          } catch (_) { /* Focus is best effort during window transition. */ }
        }, 50)
      }
      return
    }
    this.browse(resolvedSection, folder, route.action === 'newTask' ? true : route.tasks)
    if (route.action === 'newNote') {
      const note = makeNote(folder)
      note.pinned = resolvedSection === 'pinned'
      if (route.title || route.content) {
        const blocks: Block[] = []
        if (route.title) blocks.push(makeBlock('title', route.title))
        if (route.content) {
          const lines = route.content.replace(/\r\n?/g, '\n').split('\n')
          lines.forEach((line: string, index: number) => {
            blocks.push(makeBlock(!route.title && index === 0 ? 'title' : 'text', line))
          })
        }
        if (blocks.length) note.blocks = blocks
      }
      this.openNote(note)
      this.firstEdit = false
    } else if (route.action === 'newTask') {
      this.show('task', route.title || route.content || '')
    } else if (!this.layout.split) {
      this.active = undefined
    }
  }

  private openWidgetGallery(): void {
    this.dismiss()
    try {
      const bundle = this.context.abilityInfo.bundleName
      const params: Record<string, Object> = {}
      params[formInfo.FormParam.MODULE_NAME_KEY] = 'entry'
      params[formInfo.FormParam.NAME_KEY] = this.tasks ? 'tasks' : 'notes'
      params[formInfo.FormParam.DIMENSION_KEY] = formInfo.FormDimension.Dimension_2_4
      const want: Want = {
        bundleName: bundle,
        abilityName: 'FormAbility',
        parameters: params
      }
      formProvider.openFormManager(want)
    } catch (_) {
      this.toast('长按或上滑桌面 Jotfinch 图标即可添加桌面卡片')
    }
  }

  private closePrivacy(): void {
    if (this.panel !== 'share' && !this.openingShare) return
    this.shareRequest++
    this.openingShare = false
    sharePrivacy.close()
  }

  private async handleShare(): Promise<void> {
    if (!this.opened || !this.incoming) return
    const data = this.incoming
    this.incoming = ''
    if (this.unsaved || this.shareBusy || this.panel === 'share' || this.openingShare) {
      this.toast('请先处理当前内容，再从原应用分享')
      return
    }
    const request = ++this.shareRequest
    this.openingShare = true
    try {
      const draft = JSON.parse(data) as SharedDraft
      if (!(await sharePrivacy.protect(this.context)) || request !== this.shareRequest) return
      if (this.unsaved) throw new Error('正在编辑')
      this.draft = draft
      this.setDrawer(false)
      this.show('share')
    } catch (_) {
      if (request === this.shareRequest) this.toast('无法安全打开分享预览，请重新分享')
    } finally {
      if (request === this.shareRequest) {
        if (this.panel !== 'share') sharePrivacy.close()
        this.openingShare = false
      }
    }
  }

  private appearance(): void {
    this.dark = this.theme === 'dark' || (this.theme === 'system' && this.systemDark)
    this.colors = palette(this.dark)
    const ink = this.dark ? '#FFFFFF' : '#141519'
    window.getLastWindow(this.context).then((win: window.Window) => {
      return win.setWindowSystemBarProperties({ statusBarContentColor: ink, navigationBarContentColor: ink })
    }).catch(() => {})
  }

  private setDrawer(open: boolean, animate: boolean = true): void {
    this.dragAt = -1
    this.drawer = open && this.layout.side === 0
    if (this.drawer) this.search.stopEditing()
    const target = this.drawer ? 1 : 0
    const distance = Math.abs(target - this.drawerProgress)
    if (!animate || distance === 0) {
      this.drawerProgress = target
      return
    }
    this.getUIContext().animateTo({ duration: 95 + Math.round(distance * 155), curve: Curve.EaseOut }, () => {
      this.drawerProgress = target
    })
  }

  private startDrag(event: GestureEvent): void {
    if (this.panel || this.layout.side || Math.abs(event.offsetX) < Math.abs(event.offsetY) * 1.3) return
    this.search.stopEditing()
    this.dragAt = Date.now()
    this.dragFrom = this.drawerProgress
  }

  private drag(event: GestureEvent): void {
    if (this.dragAt < 0) return
    const width = Math.max(1, drawerWidth(this.widthVp, this.hingeX))
    this.drawerProgress = Math.max(0, Math.min(1, this.dragFrom + event.offsetX / width))
  }

  private endDrag(event: GestureEvent): void {
    if (this.dragAt < 0) return
    this.drag(event)
    this.setDrawer(drawerTarget(event.offsetX, Date.now() - this.dragAt, this.drawerProgress))
  }

  private reflow(): void {
    this.layout = panes(this.widthVp, this.heightVp, this.hingeX, this.hingeWidth, this.hingeY, this.hingeHeight)
    this.dialogBounds = dialogArea(this.widthVp, this.heightVp, this.hingeX, this.hingeWidth, this.hingeY, this.hingeHeight)
    if (this.layout.side > 0) this.setDrawer(false, false)
    this.restoreList()
  }

  private changed(): void {
    // Store commits synchronously. Coalesce list projection during rapid typing,
    // but never keep an old account on screen, even for one frame.
    if (this.space !== this.store.space || !this.currentSession()) {
      this.refresh()
    } else if (this.refreshTimer === -1) {
      this.refreshTimer = setTimeout(() => this.refresh(), 85)
    }
  }

  private refresh(): void {
    const switching = this.space !== this.store.space
    try {
      this.reload()
    } catch (_) {
      // Never propagate a failed view read into an already committed write.
      // In particular, a failed login refresh must not expose the old library.
      if (switching) {
        this.opened = false
        this.openError = true
      } else {
        this.toast('读取备忘失败，请重试')
      }
    }
  }

  private reload(): void {
    clearTimeout(this.refreshTimer)
    this.refreshTimer = -1
    if (!this.currentSession()) {
      this.currentSession = this.store.sessionValid()
      if (this.panel === 'share' || this.openingShare) {
        this.shareBusy = false
        this.dismiss()
        this.toast('账号已切换，请重新分享')
      }
    }
    if (this.space !== this.store.space) {
      // A browser callback may complete after a disk error. Keep the uncommitted
      // edit in memory, invisible until the original account is active again.
      if (this.failed && this.beforeFailure) {
        this.recovery.set(this.space, { note: this.failed, previous: this.beforeFailure })
      }
      const initial = !this.space
      this.space = this.store.space
      this.active = undefined
      this.resumeList = false
      this.editor.restore = undefined
      this.first = 0
      this.top = 0
      this.chosen = undefined
      this.versions = []
      this.failed = undefined
      this.beforeFailure = undefined
      this.unsaved = false
      this.setDrawer(false, false)
      this.panel = ''
      this.shareBusy = false
      this.folder = ''
      this.section = 'all'
      this.tasks = false
      this.query = ''
      this.needle = ''
      clearTimeout(this.searchTimer)
      this.endSelection()
      this.draft = { text: '', uris: [] }
      this.input = ''
      this.moving = []
      this.target = ''
      this.lookup = ''
      this.server = this.store.server
      const saved = initial ? this.store.workspace() : undefined
      if (saved) this.resume(saved)
      const retained = this.recovery.get(this.space)
      if (retained) {
        this.active = retained.note
        this.failed = retained.note
        this.beforeFailure = retained.previous
        this.unsaved = true
        this.recovery.delete(this.space)
      }
    }
    this.account = this.store.user
    this.status = this.store.status
    this.paused = this.store.paused
    this.expired = this.store.expired
    this.pending = this.store.pending
    this.totals = this.store.library.counts()
    if (this.section === 'folder' && !this.totals.folders.some((f: FolderItem) => f.name === this.folder)) {
      this.section = 'all'
      this.folder = ''
    }
    this.filter()
    if (this.active && this.editor.composing()) {
      this.refreshTimer = setTimeout(() => this.refresh(), 500)
    } else if (!this.unsaved) {
      const copies = this.store.takeConflicts()
      let redirected = false
      if (this.active) {
        let id = this.active.id
        for (let i = 0; i < copies.size && copies.has(id); i++) id = copies.get(id) ?? id
        redirected = id !== this.active.id
        const latest = this.store.note(id)
        if (redirected) {
          this.target = ''
          this.lookup = ''
        }
        if (latest) this.active = latest.deleted !== this.active.deleted ? undefined : latest
      }
      if (copies.size) this.toast(redirected ? '两份内容均已保留，正在编辑冲突副本' : '两份内容均已保留，请查看冲突副本')
    }
    if (this.selecting) {
      this.selected = this.store.library.live(this.selected)
    }
  }

  private filter(): void {
    const filter: Filter = { section: this.section, folder: this.folder, tasks: this.tasks, query: this.needle }
    this.matches = this.store.library.matches(filter)
    this.cards.reload(this.store.library, filter, this.matches.total)
    this.restoreList()
  }

  private resetList(): void {
    clearTimeout(this.searchTimer)
    this.needle = this.query.trim()
    this.resumeList = false
    this.first = 0
    this.top = 0
    try {
      this.filter()
      if (this.matches.total) this.scroller.scrollToIndex(0)
    } catch (_) {
      this.toast('暂时无法读取备忘，请重试')
    }
  }

  private browse(section: string, folder: string = '', tasks: boolean = this.tasks): void {
    this.section = section
    this.folder = folder
    this.tasks = section !== 'trash' && tasks
    this.query = ''
    this.setDrawer(false)
    this.endSelection()
    this.resetList()
  }

  private canLeave(): boolean {
    if (this.unsaved) this.toast('请先重试保存，或复制尚未保存的内容')
    return !this.unsaved
  }

  private openNote(note: Note, target: string = '', lookup: string = ''): void {
    if (!this.canLeave()) return
    this.search.stopEditing()
    this.editor.restore = undefined
    this.target = target
    this.lookup = lookup
    this.firstEdit = true
    this.active = note
  }

  private fresh(id: string): Note | undefined {
    if (this.space !== this.store.space) return undefined
    try {
      return this.store.note(id)
    } catch (_) {
      this.toast('暂时无法读取备忘，请重试')
      return undefined
    }
  }

  private compose(): void {
    if (!this.canLeave()) return
    if (this.tasks) {
      this.show('task')
      return
    }
    const note = makeNote(this.folder)
    note.pinned = this.section === 'pinned'
    this.openNote(note)
    this.firstEdit = false
  }

  private save(note: Note, checkpoint: boolean, before: Note): void {
    if (this.active?.id !== note.id || this.space !== this.store.space) return
    const blank = !note.blocks.some((b: Block) => plain(b).length > 0)
    try {
      if (blank && !this.unsaved && !this.store.note(note.id)) {
        this.active = note
        return
      }
      const saved = this.store.save(note, checkpoint || this.firstEdit, this.beforeFailure ?? before)
      this.firstEdit = false
      this.active = saved
      this.unsaved = false
      this.failed = undefined
      this.beforeFailure = undefined
      if (saved.id !== note.id) this.toast('两份内容均已保留，正在编辑冲突副本')
    } catch (error) {
      if (!this.unsaved) {
        this.beforeFailure = before
        this.toast((error as Error).message || '未能保存备忘')
      }
      this.failed = note
      this.unsaved = true
    }
  }

  private insertPictures(note: Note, previous: Note): Note | undefined {
    if (this.active?.id !== note.id || this.space !== this.store.space || !this.canLeave()) return undefined
    const saved = this.store.save(note, true, previous)
    this.firstEdit = false
    this.active = saved
    if (saved.id !== note.id) this.toast('两份内容均已保留，正在编辑冲突副本')
    return saved
  }

  private closeNote(): void {
    if (!this.canLeave()) return
    this.active = undefined
    this.refresh()
  }

  private check(row: Preview): void {
    if (!this.canLeave() || !row.id || this.space !== this.store.space) return
    try {
      if (!this.store.checkTask(row.id, row.target, !row.checked)) this.toast('原待办已更改')
      this.refresh()
    } catch {
      this.toast('本机写入失败，请重试')
    }
  }

  private act(id: string, action: string): void {
    if (!this.canLeave()) return
    const note = this.fresh(id)
    if (!note) {
      if (this.active?.id === id && action === 'delete') this.closeNote()
      else this.toast('请先写下内容')
      return
    }
    if (action === 'pin') {
      if (note.deleted) return
      note.pinned = !note.pinned
    } else {
      note.deleted = action === 'delete'
    }
    try {
      note.updatedAt = Date.now()
      const saved = this.store.save(note, action === 'delete')
      if (this.active?.id === id) this.active = action === 'pin' ? saved : undefined
      if (action === 'delete') this.toast('已移到最近删除，可在侧栏恢复')
      if (action === 'restore') this.toast('已恢复备忘')
      this.refresh()
    } catch {
      this.toast('本机写入失败，请重试')
    }
  }

  private endSelection(): void {
    this.selecting = false
    this.selected = []
  }

  private toggle(id: string): void {
    this.selected = this.selected.includes(id) ? this.selected.filter((item: string) => item !== id) :
      this.selected.concat(id)
  }

  private tap(row: Preview): void {
    if (this.selecting) {
      this.toggle(row.id)
    } else {
      const note = this.fresh(row.id)
      if (note) {
        this.openNote(note, targetOf(note, row, this.needle, (id: string) => this.store.library.ocrText(id)),
          this.needle)
      }
    }
  }

  private handleDropCreate(event: DragEvent, targetFolder: string, pinned: boolean = false): void {
    this.dropTarget = ''
    if (this.dropBusy || !this.canLeave()) {
      event.setResult(DragResult.DRAG_FAILED)
      return
    }
    event.setResult(DragResult.DRAG_SUCCESSFUL)
    const owner = this.space
    const valid = this.store.sessionValid()
    const bundle = this.context.applicationInfo?.name
    this.dropBusy = true
    loadDropDraft(event, bundle, (draft: SharedDraft) => {
      if (!hasDroppableContent(draft) || !valid() || this.space !== owner) {
        this.dropBusy = false
        return
      }
      appendShare(this.store, '', targetFolder, draft, () => valid() && this.space === owner, () => {}, bundle)
        .then((saved: Note) => {
          if (pinned && !saved.pinned) {
            saved.pinned = true
            this.store.save(saved, false)
          }
          this.refresh()
          this.openNote(saved)
          this.toast(targetFolder ? '已保存到「' + targetFolder + '」' : '已拖入新建备忘')
        })
        .catch(() => {
          if (valid() && this.space === owner) this.toast('无法导入拖入的内容，请检查图片格式和大小')
        })
        .finally(() => { this.dropBusy = false })
    }, () => { this.dropBusy = false })
  }

  private hold(row: Preview): void {
    if (this.selecting) this.toggle(row.id)
    else {
      this.chosen = this.fresh(row.id)
      if (this.chosen) this.show('actions')
    }
  }

  private show(panel: string, input: string = ''): void {
    this.search.stopEditing()
    this.input = input
    this.error = ''
    this.panel = panel
  }

  private dismiss(): void {
    if (this.shareBusy) return
    this.closePrivacy()
    this.panel = ''
    this.versions = []
    this.chosen = undefined
    this.draft = { text: '', uris: [] }
  }

  onBackPress(): boolean {
    if (this.panel) this.dismiss()
    else if (this.drawer) this.setDrawer(false)
    else if (this.selecting) this.endSelection()
    else if (this.active) this.closeNote()
    else if (this.query) {
      this.query = ''
      this.resetList()
    } else if (this.section !== 'all' || this.tasks) this.browse('all', '', false)
    else return false
    return true
  }

  private move(ids: string[]): void {
    if (!ids.length || !this.canLeave()) return
    if (ids.length === 1 && !this.fresh(ids[0])) {
      this.toast('请先写下内容')
      return
    }
    this.moving = ids.slice()
    this.show('move')
  }

  private commitMove(name: string): void {
    try {
      this.store.move(this.moving, name)
      this.endSelection()
      this.dismiss()
      this.refresh()
      this.toast('已移动到「' + (name || '默认') + '」')
    } catch {
      this.error = '无法移动，请确认文件夹仍然存在'
    }
  }

  private rename(name: string): void {
    this.oldName = name
    this.show('rename', name)
  }

  private submit(): void {
    const value = this.input.trim()
    try {
      if (this.panel === 'task') {
        if (!value) {
          this.error = '请输入待办内容'
          return
        }
        const note = makeNote(this.folder)
        note.pinned = this.section === 'pinned'
        note.blocks = [makeBlock('check', value)]
        this.store.save(note)
        this.query = ''
      } else {
        this.error = folderError(value, this.panel === 'rename' ?
          this.totals.folders.filter((item: FolderItem) => item.name !== this.oldName) : this.totals.folders)
        if (this.error) return
        if (this.panel === 'rename') {
          this.store.renameFolder(this.oldName, value)
          if (this.section === 'folder' && this.folder === this.oldName) this.folder = value
        } else {
          this.store.addFolder(value)
          if (this.panel === 'createMove') {
            this.commitMove(value)
            return
          }
          this.browse('folder', value)
        }
      }
      this.dismiss()
      this.refresh()
      this.resetList()
    } catch {
      this.error = '本机写入失败，请重试'
    }
  }

  private async connect(switching: boolean): Promise<void> {
    if (!this.canLeave()) return
    try {
      await this.store.login(switching, this.server.trim())
    } catch {
      if (this.panel) this.error = '请检查 HTTPS 服务地址及浏览器设置'
      else this.toast('无法打开浏览器，请重新登录')
    }
  }

  private history(id: string): void {
    if (!this.canLeave()) return
    try {
      this.versions = this.store.history(id)
      if (!this.versions.length) {
        this.dismiss()
        this.toast('这篇备忘暂无历史版本')
        return
      }
      this.show('history')
    } catch {
      this.toast('无法读取历史版本')
    }
  }

  private readVersion(item: Version): Note | undefined {
    if (this.store.space !== this.space) return undefined
    try {
      const note = this.store.version(item)
      if (note) return note
    } catch (_) { /* A sync may have rotated old snapshots out. */ }
    this.toast('该版本已过期，请重新打开版本历史')
    return undefined
  }

  private restore(item: Version): void {
    if (!this.canLeave() || this.space !== this.store.space) return
    try {
      this.store.restore(item)
      this.dismiss()
      this.refresh()
      this.toast('已恢复，原正文保留在版本历史中')
    } catch {
      this.toast('版本不可用，请刷新后重试')
    }
  }

  private async exportNotes(id: string = ''): Promise<void> {
    if (this.exporting) return
    this.dismiss()
    this.exporting = true
    try {
      await exportZip(this.context, this.store, id ? [id] : this.store.library.exportIds())
    } catch (e) {
      this.toast((e as Error).message || '无法导出，请重试')
    } finally {
      this.exporting = false
    }
  }

  private sectionTitle(): string {
    if (this.section === 'pinned') return '已置顶'
    if (this.section === 'trash') return '最近删除'
    if (this.section === 'folder') return this.folder || '默认'
    return this.tasks ? '全部待办' : '全部备忘'
  }

  private emptyText(): string {
    if (this.query.trim()) return '没有找到匹配的内容'
    if (this.section === 'trash') return '最近删除为空'
    const add = this.compact() ? '点右上角 ＋' : '点下方 ＋'
    if (this.tasks) return '暂无待办\n' + add + ' 添加一件事'
    if (this.section === 'pinned') return '尚无置顶备忘'
    return '从一条备忘开始\n' + add + ' 记下想法'
  }

  private compact(): boolean {
    return (this.layout.stacked ? this.layout.list : this.heightVp) < 470
  }

  @Builder
  roundButton(icon: string, label: string, action: () => void) {
    Button({ type: ButtonType.Circle }) {
      glyph(icon, () => this.colors.text, 23)
    }
    .width(42).height(42).backgroundColor(this.colors.glass).border({ color: this.colors.frame, width: 1 })
    .shadow({ radius: 10, color: this.colors.shadow, offsetY: 3 }).accessibilityText(label).onClick(action)
  }

  @Builder
  tab(tasks: boolean) {
    Text(tasks ? '待办' : '备忘')
      .fontSize(15).maxFontScale(1.5).fontWeight(this.tasks === tasks ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(this.tasks === tasks ? this.colors.accent : this.colors.muted)
      .layoutWeight(1).height(34).maxLines(1).textAlign(TextAlign.Center).borderRadius(18)
      .backgroundColor(this.tasks === tasks ? this.colors.selected : Color.Transparent)
      .accessibilitySelected(this.tasks === tasks)
      .onClick(() => {
        if (this.tasks !== tasks) {
          this.browse(this.section === 'trash' ? 'all' : this.section, this.folder, tasks)
        }
      })
  }

  @Builder
  rowCount() {
    Text(this.tasks ? this.matches.total + ' 条待办 · ' + this.matches.remaining +
      ' 条未完成' : this.matches.total + ' 条备忘')
      .fontSize(this.compact() ? 12 : 14).fontColor(this.colors.muted).maxFontScale(1.6).maxLines(1)
  }

  @Builder
  header() {
    Row() {
      if (!this.layout.side) {
        this.roundButton(PANEL, '打开侧栏', () => this.setDrawer(true))
        Blank()
      }
      Row() {
        this.tab(false)
        this.tab(true)
      }.width(this.compact() && !this.layout.side ? '44%' : '48%').constraintSize({ minWidth: 104, maxWidth: 164 }).height(42).padding(4).borderRadius(24)
      .backgroundColor(this.colors.glass).border({ color: this.colors.frame, width: 1 })
      .shadow({ radius: 10, color: this.colors.shadow, offsetY: 3 })
      Blank()
      if (this.compact() && !this.selecting && this.section !== 'trash') {
        this.addButton(38)
        Row().width(6)
      }
      this.roundButton(DOTS, '更多选项', () => this.show('more'))
    }.width('100%').padding({ top: 6, bottom: 6 })

    if (this.compact()) {
      Row({ space: 8 }) {
        Text(this.sectionTitle()).fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.colors.text)
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        this.rowCount()
      }.width('100%').padding({ bottom: 5 })
    } else {
      Column({ space: 3 }) {
        Text(this.sectionTitle()).fontSize(30).fontWeight(FontWeight.Bold).maxFontScale(1.5)
          .fontColor(this.colors.text).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        this.rowCount()
      }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 7, bottom: 11 })
    }

    Search({ placeholder: '搜索', value: this.query, controller: this.search }).id('library-search')
      .fontColor(this.colors.text).placeholderColor(this.colors.muted)
      .searchIcon({ size: 17, color: this.colors.muted }).caretStyle({ color: this.colors.accent })
      .width('100%').height(42).borderRadius(24).backgroundColor(this.colors.glass)
      .border({ color: this.colors.frame, width: 1 }).shadow({ radius: 10, color: this.colors.shadow, offsetY: 3 })
      .margin({ bottom: this.compact() ? 8 : 12 })
      .onChange((text: string) => {
        this.query = text
        clearTimeout(this.searchTimer)
        if (!text.trim()) this.resetList()
        else this.searchTimer = setTimeout(() => this.resetList(), 130)
      })
  }

  @Builder
  swipeButton(row: Preview, pin: boolean) {
    Button(pin ? (row.pinned ? '取消置顶' : '置顶') : '删除', { type: ButtonType.Normal })
      .fontSize(15).fontColor(pin ? '#392D00' : '#FFFFFF').height(70).width(88)
      .backgroundColor(pin ? '#F2C538' : '#C44035').borderRadius(16)
      .onClick(() => {
        this.scroller.closeAllSwipeActions()
        this.act(row.id, pin ? 'pin' : 'delete')
      })
  }

  @Builder
  cardList() {
    List({ space: 12, scroller: this.scroller }) {
      LazyForEach(this.cards, (row: Preview) => {
        ListItem() {
          NoteCard({
            row: row, dark: this.dark, query: this.needle, choosing: this.selecting,
            selected: this.selecting ? this.selected.includes(row.id) : this.layout.split && this.active?.id === row.id,
            blocked: this.store.blocked(row.id),
            open: () => this.tap(row), longPress: () => this.hold(row),
            toggle: () => {
              if (this.selecting) this.toggle(row.id)
              else if (row.task) this.check(row)
            }
          })
        }
        .enabled(!!row.id)
        .swipeAction(this.selecting || row.task || this.section === 'trash' ? {} : {
          start: {
            builder: () => { this.swipeButton(row, true) }, actionAreaDistance: 28,
            onAction: () => this.act(row.id, 'pin')
          },
          end: {
            builder: () => { this.swipeButton(row, false) }, actionAreaDistance: 28,
            onAction: () => this.act(row.id, 'delete')
          }
        })
      }, (row: Preview) => JSON.stringify(row) + this.store.blocked(row.id))
    }.width('100%').layoutWeight(1).contentEndOffset(6).cachedCount(4)
    .scrollBar(BarState.Off).onScrollStart(() => this.search.stopEditing())
    .onAreaChange((_old: Area, area: Area) => {
      this.measured = Number(area.height) > 0
      this.restoreList()
    })
    .onScrollIndex((first: number) => {
      if (!this.resumeList && first >= 0 && this.listVisible()) this.first = first
    })
    .onScrollStop(() => this.workspaceChanged())
  }

  @Builder
  addButton(size: number) {
    Button({ type: ButtonType.Circle }) {
      glyph(ADD, '#FFFFFF', size > 40 ? 26 : 19)
    }.width(size).height(size).backgroundColor('#E8B807').shadow({ radius: 12, color: '#32756837', offsetY: 4 })
    .accessibilityText(this.tasks ? '新建待办' : '新建备忘').onClick(() => this.compose())
  }

  @Builder
  library() {
    Column() {
      this.header()
      if (this.matches.total) {
        this.cardList()
      } else {
        Text(this.emptyText()).fontSize(16).lineHeight(25).textAlign(TextAlign.Center)
          .fontColor(this.colors.muted).layoutWeight(1)
      }
      if (this.selecting) {
        Row({ space: 8 }) {
          Button('取消').layoutWeight(1).backgroundColor(this.colors.card)
            .fontColor(this.colors.text).onClick(() => this.endSelection())
          Button('移动 (' + this.selected.length + ')').layoutWeight(1).backgroundColor(this.colors.soft)
            .fontColor(this.colors.accent).enabled(this.selected.length > 0)
            .onClick(() => this.move(this.selected))
        }.padding({ top: 8, bottom: 8 }).width('100%')
      } else if (this.section !== 'trash' && !this.compact()) {
        Row() {
          this.addButton(56)
        }.width('100%').justifyContent(FlexAlign.Center).padding({ top: 10, bottom: 16 })
      }
    }.width(this.layout.stacked ? '100%' : this.layout.list)
    .padding({ left: 16, right: 16 }).height(this.layout.stacked ? this.layout.list : '100%')
    .visibility(!this.layout.split && this.active ? Visibility.None : Visibility.Visible)
    .flexShrink(0).backgroundColor(this.colors.bg)
    .border({ width: this.dropTarget === '__list__' ? 2 : 0, color: this.colors.accent })
    .allowDrop(this.section === 'trash' ? [] : allowedDropTypes())
    .onDragEnter((event?: DragEvent) => {
      if (this.section === 'trash' || !event) return
      event.setResult(DragResult.DROP_ENABLED)
      event.dragBehavior = DragBehavior.COPY
      this.dropTarget = '__list__'
    })
    .onDragMove((event?: DragEvent) => {
      if (this.section === 'trash' || !event) return
      event.setResult(DragResult.DROP_ENABLED)
      event.dragBehavior = DragBehavior.COPY
    })
    .onDragLeave(() => {
      if (this.dropTarget === '__list__') this.dropTarget = ''
    })
    .onDrop((event?: DragEvent) => {
      if (this.section === 'trash' || !event) return
      this.handleDropCreate(event, this.section === 'folder' ? this.folder : '', this.section === 'pinned')
    }, DROP_OPTIONS)
  }

  @Builder
  category(section: string, name: string, label: string, icon: string, count: () => number) {
    Row({ space: 12 }) {
      glyph(icon, () => section === 'folder' ? tint(name) : this.colors.muted, 23)
      Text(label).fontSize(16).fontWeight(FontWeight.Medium).fontColor(this.colors.text)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
      Text(count().toString()).fontSize(14).fontColor(this.colors.muted)
    }.width('100%').padding({ left: 11, right: 11, top: 10, bottom: 10 })
    .constraintSize({ minHeight: 48 }).borderRadius(18)
    .backgroundColor(this.dropTarget === section + ':' + name ||
      (this.section === section && this.folder === name) ? this.colors.soft : Color.Transparent)
    .border({ width: this.dropTarget === section + ':' + name ? 1.5 : 0, color: this.colors.accent })
    .allowDrop(section === 'trash' ? [] : allowedDropTypes())
    .onDragEnter((event?: DragEvent) => {
      if (section === 'trash' || !event) return
      event.setResult(DragResult.DROP_ENABLED)
      event.dragBehavior = DragBehavior.COPY
      this.dropTarget = section + ':' + name
    })
    .onDragMove((event?: DragEvent) => {
      if (section === 'trash' || !event) return
      event.setResult(DragResult.DROP_ENABLED)
      event.dragBehavior = DragBehavior.COPY
    })
    .onDragLeave(() => {
      if (this.dropTarget === section + ':' + name) this.dropTarget = ''
    })
    .onDrop((event?: DragEvent) => {
      if (section === 'trash' || !event) return
      this.handleDropCreate(event, section === 'folder' ? name : '', section === 'pinned')
    }, DROP_OPTIONS)
    .onClick(() => this.browse(section, name))
    .gesture(LongPressGesture().onAction(() => {
      if (section === 'folder' && name) this.rename(name)
    }))
  }

  @Builder
  sidebar(permanent: boolean) {
    Column() {
      Row() {
        if (permanent) {
          Text('Jotfinch').fontSize(23).fontWeight(FontWeight.Bold).fontColor(this.colors.text)
            .margin({ left: 10 }).maxFontScale(1.6)
        } else {
          this.roundButton(CLOSE, '收起侧栏', () => { this.setDrawer(false) })
        }
      }.width('100%').height(56)
      Scroll() {
        Column() {
          this.category('all', '', '全部备忘', NOTES, () => this.totals.all)
          this.category('pinned', '', '已置顶', PIN, () => this.totals.pinned)
          this.category('trash', '', '最近删除', TRASH, () => this.totals.trash)
          Row() {
            Text('文件夹').fontSize(14).fontColor(this.colors.muted)
            Blank()
            if (this.totals.folders.length > 1) {
              Text('编辑').fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.colors.accent)
                .padding(10).onClick(() => this.show('chooseFolder'))
            }
          }.width('100%').height(48).padding({ left: 11 }).margin({ top: 8 })
          ForEach(this.totals.folders, (item: FolderItem) => {
            this.category('folder', item.name, item.name || '默认', FOLDER, () => item.count)
          })
        }.width('100%')
      }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Off)
      Text('新建文件夹').fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.colors.accent)
        .width('100%').padding({ top: 14, bottom: 14, left: 10 }).onClick(() => this.show('folder'))
      if (permanent) {
        Divider().color(this.colors.line)
        Text(this.account ? this.account + ' · ' + this.status : '统一登录').fontSize(14)
          .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).padding(11)
          .fontColor(this.colors.muted).onClick(() => this.show('settings'))
      }
    }
    .padding({ left: 12, right: 12 }).backgroundColor(this.colors.bg)
    .width(permanent ? this.layout.side : drawerWidth(this.widthVp, this.hingeX)).height('100%')
    .border({ width: { right: permanent ? 1 : 0 }, color: this.colors.line }).flexShrink(0)
    .translate({ x: permanent ? 0 : drawerWidth(this.widthVp, this.hingeX) * (this.drawerProgress - 1) })
  }

  @Builder
  detail() {
    Column() {
      if (this.unsaved) {
        Text('本机写入失败 · 点此重试保存').width('100%').padding(8).fontColor(this.colors.danger)
          .onClick(() => {
            if (this.failed && this.beforeFailure) this.save(this.failed, true, this.beforeFailure)
          })
      }
      if (this.active) {
        Column() {
          NoteEditor({
            note: this.active, store: this.store, session: this.editor, dark: this.dark, targetBlock: this.target, query: this.lookup,
            status: this.status, onSettings: () => this.show('settings'),
            onChange: (note: Note, force: boolean, previous: Note) => this.save(note, force, previous),
            onInsert: (note: Note, previous: Note) => this.insertPictures(note, previous),
            onBack: () => this.closeNote(),
            onHistory: () => { if (this.active) this.history(this.active.id) },
            onMove: () => { if (this.active) this.move([this.active.id]) },
            onDelete: () => { if (this.active) this.act(this.active.id, this.active.deleted ? 'restore' : 'delete') },
            onPin: () => { if (this.active) this.act(this.active.id, 'pin') }
          })
        }.width('100%').layoutWeight(1)
      } else {
        Column({ space: 14 }) {
          glyph(NOTES, () => this.colors.muted, 38)
          Text('选择一条备忘').fontSize(19).fontWeight(FontWeight.Medium).fontColor(this.colors.muted)
          if (this.section !== 'trash') {
            Button(this.tasks ? '新建待办' : '新建备忘').fontColor(this.colors.accent)
              .backgroundColor(this.colors.soft).onClick(() => this.compose())
          }
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      }
    }.height('100%').width('100%').flexShrink(1).backgroundColor(this.colors.editor)
    .visibility(this.layout.split || this.active ? Visibility.Visible : Visibility.None)
  }

  private panelTitle(): string {
    switch (this.panel) {
      case 'settings': return '账号与同步'
      case 'share': return '保存到 Jotfinch'
      case 'theme': return '外观主题'
      case 'chooseFolder': return '编辑文件夹'
      case 'rename': return '重命名文件夹'
      case 'folder':
      case 'createMove': return '新建文件夹'
      case 'task': return '新建待办'
      case 'actions': return this.chosen ? titleOf(this.chosen) : '备忘'
      case 'move': return '移动到文件夹'
      case 'logout': return '退出当前账号？'
      default: return '更多'
    }
  }

  @Builder
  action(text: string, invoke: () => void, danger: boolean = false, appearance: string = '') {
    Row() {
      Text(text).fontSize(16).layoutWeight(1).fontColor(danger ? this.colors.danger : this.colors.text)
      if (this.theme === appearance) {
        Text('✓').fontSize(17).fontWeight(FontWeight.Bold).fontColor(this.colors.accent)
      }
    }.width('100%').constraintSize({ minHeight: 48 }).padding(10).borderRadius(14)
    .backgroundColor(this.theme === appearance ? this.colors.soft : Color.Transparent).onClick(invoke)
  }

  @Builder
  explain(text: string) {
    Text(text).fontSize(14).fontColor(this.colors.muted).padding(10).width('100%')
  }

  @Builder
  themes() {
    this.action('跟随系统', () => { this.theme = 'system' }, false, 'system')
    this.action('浅色', () => { this.theme = 'light' }, false, 'light')
    this.action('深色', () => { this.theme = 'dark' }, false, 'dark')
  }

  private toggleSync(): void {
    try {
      this.store.setPaused(!this.paused)
      this.refresh()
    } catch {
      this.error = '暂时无法更改同步状态'
    }
  }

  @Builder
  settings() {
    if (this.space === 'local') {
      this.explain('本机备忘独立保留。使用已有的 Aimo 账号登录后，可在其他设备同步个人空间的备忘。')
      TextInput({ text: this.server, placeholder: 'HTTPS 服务地址' }).fontSize(15)
        .fontColor(this.colors.text).placeholderColor(this.colors.muted).backgroundColor(this.colors.bg)
        .onChange((value: string) => { this.server = value })
      this.action('统一登录', () => this.connect(false))
    } else {
      Text(this.account).fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.colors.text)
        .width('100%').padding(10)
      Text(this.store.server + '\n' + this.status + ' · 待传 ' + this.pending)
        .fontSize(14).fontColor(this.colors.muted).padding(10).width('100%')
      if (this.expired) {
        this.explain('会话已失效。离线内容已保留，重新登录后继续同步。')
      } else if (this.paused) {
        this.action('继续同步', () => this.toggleSync())
      } else {
        this.action('立即同步', () => this.store.sync().catch(() => this.toast('同步失败，已保留本机修改')))
        this.action('暂停同步', () => this.toggleSync())
      }
      this.action('重新登录', () => this.connect(false))
      this.action('切换账号', () => this.connect(true))
      this.action('退出账号', () => this.show('logout'), true)
    }
    Divider().color(this.colors.line)
    this.explain('外观主题')
    this.themes()
  }

  @Builder
  more() {
    this.action(this.space === 'local' ? '统一登录' : '账号与同步', () => this.show('settings'))
    this.action('桌面卡片', () => this.openWidgetGallery())
    this.action('外观主题', () => this.show('theme'))
    this.action('新建文件夹', () => this.show('folder'))
    this.action('搜索', () => {
      this.dismiss()
      this.getUIContext().getFocusController().requestFocus('library-search')
    })
    if (this.section !== 'trash' && !this.tasks && this.matches.total && !this.selecting) {
      this.action('多选移动', () => {
        this.selecting = true
        this.dismiss()
      })
    }
    this.action('导出全部备忘为 ZIP', () => this.exportNotes())
  }

  @Builder
  actions(note: Note) {
    if (note.deleted) {
      this.action('恢复备忘', () => {
        this.dismiss()
        this.act(note.id, 'restore')
      })
    } else {
      this.action(note.pinned ? '取消置顶' : '置顶', () => {
        this.dismiss()
        this.act(note.id, 'pin')
      })
      this.action('移动到文件夹', () => this.move([note.id]))
      this.action('版本历史', () => this.history(note.id))
      this.action('导出 Markdown 和图片', () => this.exportNotes(note.id))
      if (!this.tasks) {
        this.action('多选移动', () => {
          this.selecting = true
          this.selected = [note.id]
          this.dismiss()
        })
      }
      this.action('移到最近删除', () => {
        this.dismiss()
        this.act(note.id, 'delete')
      }, true)
    }
  }

  @Builder
  prompt() {
    TextInput({ text: this.input, placeholder: this.panel === 'task' ? '待办内容' : '文件夹名称' })
      .fontColor(this.colors.text).backgroundColor(this.colors.bg).placeholderColor(this.colors.muted)
      .onChange((text: string) => {
        this.input = text
        this.error = ''
      })
      .onSubmit(() => this.submit())
    Button(this.panel === 'task' ? '添加' : this.panel === 'createMove' ? '创建并移动' : '保存')
      .fontColor(this.colors.accent).backgroundColor(this.colors.soft).margin({ top: 14 }).width('100%')
      .onClick(() => this.submit())
  }

  @Builder
  panelBody() {
    if (this.panel === 'more') {
      this.more()
    } else if (this.panel === 'settings') {
      this.settings()
    } else if (this.panel === 'theme') {
      this.themes()
    } else if (this.panel === 'logout') {
      this.explain('退出后返回本机空间。未上传的修改会保留在此账号下，再次登录后继续同步。')
      this.action('退出账号', () => {
        if (this.canLeave()) this.store.logout().catch(() => this.toast('退出未完成，请检查网络后重试'))
      }, true)
    } else if (this.panel === 'actions' && this.chosen) {
      this.actions(this.chosen)
    } else if (this.panel === 'move' || this.panel === 'chooseFolder') {
      if (this.panel === 'move') {
        this.action('新建文件夹…', () => this.show('createMove'))
      }
      ForEach(this.totals.folders, (item: FolderItem) => {
        if (this.panel === 'move') {
          this.action(item.name || '默认', () => this.commitMove(item.name))
        } else if (item.name) {
          this.action(item.name, () => this.rename(item.name))
        }
      })
    } else {
      this.prompt()
    }
    if (this.error) {
      Text(this.error).fontSize(14).fontColor(this.colors.danger).width('100%').padding(10)
    }
  }

  @Builder
  scrim(dismiss: () => void) {
    Row().width('100%').height('100%').backgroundColor('#49000000').onClick(dismiss)
      .hitTestBehavior(HitTestMode.Block)
  }

  @Builder
  historyPanel() {
    Stack() {
      this.scrim(() => this.dismiss())
      Column() {
        HistoryViewer({
          dark: this.dark, versions: this.versions, close: () => this.dismiss(),
          load: (item: Version) => this.readVersion(item),
          restore: (item: Version) => this.restore(item)
        })
      }.width(Math.min(520, this.dialogBounds.width - 24)).height(Math.min(680, this.dialogBounds.height - 24))
      .borderRadius(24).clip(true).offset({ x: this.dialogBounds.offsetX, y: this.dialogBounds.offsetY })
      .shadow({ radius: 30, color: this.colors.shadow, offsetY: 10 })
    }.width('100%').height('100%')
  }

  @Builder
  dialog() {
    Stack() {
      this.scrim(() => this.dismiss())
      Column() {
        Row() {
          Text(this.panelTitle()).fontSize(20).fontColor(this.colors.text).fontWeight(FontWeight.Bold)
            .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Button({ type: ButtonType.Circle }) {
            glyph(CLOSE, () => this.colors.muted, 16)
          }.width(34).height(34).backgroundColor(this.colors.bg).accessibilityText('关闭')
          .enabled(!this.shareBusy).onClick(() => this.dismiss())
        }.width('100%').margin({ bottom: 12 }).padding({ left: 8 })
        if (this.panel === 'share') {
          Column() {
            SharePane({
              store: this.store, draft: this.draft, dark: this.dark, busy: $shareBusy,
              done: (message: string) => {
                this.shareBusy = false
                this.dismiss()
                this.toast(message)
                this.refresh()
              }
            })
          }.width('100%').height(Math.max(100, Math.min(540, this.dialogBounds.height - 140)))
        } else {
          Scroll() {
            Column() {
              this.panelBody()
            }.width('100%')
          }.width('100%').constraintSize({ maxHeight: Math.max(80, this.dialogBounds.height - 130) })
        }
      }
      .offset({ x: this.dialogBounds.offsetX, y: this.dialogBounds.offsetY })
      .width(Math.min(420, this.dialogBounds.width - 32)).padding(18).borderRadius(26).backgroundColor(this.colors.card)
      .shadow({ radius: 30, color: this.colors.shadow, offsetY: 10 })
    }.width('100%').height('100%')
  }

  @Builder
  opening() {
    Column({ space: 14 }) {
      Image($r('app.media.finch')).width(64).height(64)
      if (this.openError) {
        Text('暂时无法打开备忘录').fontSize(21).fontColor(this.colors.text).fontWeight(FontWeight.Medium)
        Text('请解锁设备、检查剩余空间后重试。为保护未同步的备忘，请保留应用数据。')
          .fontSize(15).fontColor(this.colors.muted).textAlign(TextAlign.Center).constraintSize({ maxWidth: 380 })
        Button('重试').fontColor(this.colors.accent).backgroundColor(this.colors.soft).onClick(() => this.prepare())
      } else {
        LoadingProgress().width(32).height(32).color(this.colors.accent)
      }
    }.width('100%').height('100%').padding(30).justifyContent(FlexAlign.Center)
  }

  // Extend the pane touching each system bar through its safe area.
  @Builder
  private systemInset(top: boolean) {
    Row() {
      if (this.layout.split && !this.layout.stacked) {
        Row().width(this.layout.side + this.layout.list).height('100%')
        Row().width(this.layout.gap).height('100%').backgroundColor(this.colors.line)
      }
      if (this.layout.split && (!this.layout.stacked || !top)) {
        Row().layoutWeight(1).height('100%').backgroundColor(this.colors.editor)
      }
    }.width('100%').height(top ? this.insetTop : this.insetBottom)
  }

  build() {
    Column() {
      if (!this.opened) {
        this.opening()
      } else {
        this.systemInset(true)
        Stack({ alignContent: Alignment.Start }) {
          // All fold states share one editor mount and one list controller. Resizing
          // must not recreate a RichEditor, lose composition, or select another note.
          Flex({ direction: this.layout.stacked ? FlexDirection.Column : FlexDirection.Row }) {
            if (this.layout.side > 0) {
              this.sidebar(true)
            }
            this.library()
            if (this.layout.split) {
              Row().width(this.layout.stacked ? '100%' : this.layout.gap)
                .height(this.layout.stacked ? this.layout.gap : '100%')
                .backgroundColor(this.colors.line).flexShrink(0)
            }
            this.detail()
          }.width('100%').height('100%')
          .translate({ x: this.layout.split ? 0 : this.drawerProgress * drawerWidth(this.widthVp, this.hingeX) })
          .accessibilityLevel(this.drawer || this.panel ? 'no-hide-descendants' : 'auto')
          if (!this.layout.side && (this.layout.split || !this.active)) {
            Row().width(32).height('100%').hitTestBehavior(HitTestMode.Transparent)
              .gesture(PanGesture({ direction: PanDirection.Right, distance: 8 })
                .onActionStart((e: GestureEvent) => this.startDrag(e))
                .onActionUpdate((e: GestureEvent) => this.drag(e))
                .onActionEnd((e: GestureEvent) => this.endDrag(e))
                .onActionCancel(() => this.setDrawer(this.drawer)))
            Stack({ alignContent: Alignment.Start }) {
              Row().width('100%').height('100%').backgroundColor(this.dark ? '#78000000' : '#32000000')
                .opacity(this.drawerProgress).accessibilityText('关闭侧栏').onClick(() => this.setDrawer(false))
              this.sidebar(false)
            }.width('100%').height('100%')
            .accessibilityLevel(this.drawer && !this.panel ? 'auto' : 'no-hide-descendants')
            .hitTestBehavior(this.drawerProgress > 0 ? HitTestMode.Default : HitTestMode.BLOCK_DESCENDANTS)
            .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 8 })
              .onActionStart((e: GestureEvent) => this.startDrag(e))
              .onActionUpdate((e: GestureEvent) => this.drag(e))
              .onActionEnd((e: GestureEvent) => this.endDrag(e))
              .onActionCancel(() => this.setDrawer(this.drawer)))
          }
          if (this.panel === 'history') {
            this.historyPanel()
          } else if (this.panel) {
            this.dialog()
          }
        }.width('100%').layoutWeight(1).clip(true)
        .onAreaChange((_oldArea: Area, area: Area) => {
          this.widthVp = Number(area.width)
          this.heightVp = Number(area.height)
          this.reflow()
        })
        this.systemInset(false)
      }
    }.width('100%').height('100%')
    .backgroundColor(this.opened && this.active && !this.layout.split ? this.colors.editor : this.colors.bg)
    .padding({ left: this.insetLeft, right: this.insetRight })
  }
}
