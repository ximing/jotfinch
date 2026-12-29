import { common } from '@kit.AbilityKit'
import { text } from '@kit.ArkGraphics2D'
import { EditorPosition } from '../data/Workspace'
import { fileIo as fs } from '@kit.CoreFileKit'
import { image } from '@kit.ImageKit'
import { Block, BUNDLE_NAME, makeNote, Note, Run, sameBlocks } from '../data/Model'
import { Store, storeFor } from '../data/Store'
import { editorCommand, format, highlightSegments, imageWindow, insertPhotos, kind, MAX_HIGHLIGHTS, Point, Positions, replace, styleAt, textOf, toolWidth, withBlocks } from './Editing'
import { decodePreview, exportZip, importImageUris, pickPhotos, SharedDraft } from './Transfer'
import { canScanDocument, DocScanSheet } from './DocScan'
import { allowedDropTypes, buildImagePathDragData, buildTextDragData, DROP_OPTIONS, hasDroppableContent, loadDropDraft } from './DragDrop'
import { PhotoViewer } from './Viewer'
import { dateTime } from '../pages/Library'
import { palette } from '../pages/Palette'
import { CIRCLE, CHECK, DOTS, FOLDER, glyph, PIN } from '../pages/Glyph'

const BACK = 'M15 4L7 12L15 20'
const UNDO = 'M9 3L3 9L9 15M4 9H14A6 6 0 0 1 14 21H11'
const REDO = 'M15 3L21 9L15 15M20 9H10A6 6 0 0 0 10 21H13'
const PHOTO = 'M5 3H19Q22 3 22 6V18Q22 21 19 21H5Q2 21 2 18V6Q2 3 5 3ZM2 18L8 12L13 17L17 13L22 18M16 7A1.5 1.5 0 1 0 16.1 7Z'
const BULLET = 'M8 5H21M8 12H21M8 19H21M3 5H4M3 12H4M3 19H4'
const NUMBER = 'M10 6H21M10 17H21M3 5L5 3V9M3 15C4 12 10 14 6 17L3 20H7'
const THUMB_MAX_SIDE = 768
const THUMB_CACHE_LIMIT = 12
const THUMB_CONCURRENCY = 2

interface Snapshot {
  blocks: Block[]
  caret: Point
}

export class EditorSession {
  composing: () => boolean = () => false
  changed: () => void = () => {}
  read: () => EditorPosition | undefined = () => undefined
  restore?: EditorPosition

  capture(id: string): EditorPosition {
    const position = this.restore ?? this.read()
    return position?.id === id ? position : { id, start: 0, end: 0, scroll: 0 }
  }
}

@Component
export struct NoteEditor {
  @Prop @Watch('receive') note: Note
  @Prop @Watch('redraw') dark: boolean
  @Prop @Watch('locate') query: string = ''
  @Prop @Watch('locate') targetBlock: string = ''
  @Prop status: string = ''
  onSettings: () => void = () => {}
  store: Store = storeFor(this.getUIContext().getHostContext() as common.UIAbilityContext)
  session: EditorSession = new EditorSession()
  onBack: () => void = () => {}
  onHistory: () => void = () => {}
  onMove: () => void = () => {}
  onDelete: () => void = () => {}
  onPin: () => void = () => {}
  onChange: (note: Note, force: boolean, previous: Note) => void = () => {}
  onInsert: (note: Note, previous: Note) => Note | undefined = () => undefined

  @State private showDate: boolean = false
  @State private activeKind: string = 'text'
  @State private activeBold: boolean = false
  @State private activeSize: string = 'm'
  @State private canUndo: boolean = false
  @State private canRedo: boolean = false
  @State private imported: number = 0
  private importId: number = 0
  private picking: boolean = false
  @State private photoOpen: boolean = false
  @State private scanOpen: boolean = false
  @State private dragOver: boolean = false
  private dropKey: string = ''
  @State private photoPath: string = ''
  private photoOwner: () => boolean = () => false
  private doc: Note = makeNote()
  private positions: Positions = new Positions(this.doc.blocks)
  @State private viewport: number = 1
  @State private toolWidth: number = 42
  private scroll: Scroller = new Scroller()
  private revealTimer: number = -1
  private redrawTimer: number = -1
  private thumbRedrawTimer: number = -1
  private pasted: boolean = false
  private controller: RichEditorController = new RichEditorController()
  private undoStack: Snapshot[] = []
  private redoStack: Snapshot[] = []
  private drawing: boolean = false
  private ready: boolean = false
  private editedAt: number = 0
  private start: number = 0
  private end: number = 0
  private typing: Run | undefined = undefined
  private typingAt: number = -1
  private missing: string[] = []
  private photoWidth: number = 240
  private activeQuery: string = ''
  private thumbs: Map<string, image.PixelMap> = new Map()
  private loadingThumbs: Set<string> = new Set()
  private failedThumbs: Set<string> = new Set()
  private thumbGen: number = 0
  private imageRows: number[] = []
  private visibleImages: Set<number> = new Set<number>()
  private wanted: Set<string> = new Set<string>()
  private topRow: number = 0
  private scrollTimer: number = -1

  aboutToAppear(): void {
    this.session.read = () => {
      if (!this.ready) return undefined
      return { id: this.doc.id, start: this.start, end: this.end, scroll: this.scroll.currentOffset().yOffset }
    }
    this.session.composing = () => {
      try {
        return this.ready && !!this.controller.getPreviewText()?.value
      } catch (_) {
        return false
      }
    }
    this.doc = this.note
    this.positions = new Positions(this.doc.blocks)
    this.activeQuery = this.query.trim()
  }

  aboutToDisappear(): void {
    clearTimeout(this.revealTimer)
    clearTimeout(this.redrawTimer)
    clearTimeout(this.thumbRedrawTimer)
    this.importId++
    this.thumbGen++
    clearTimeout(this.scrollTimer)
    this.wanted.clear()
    this.dragOver = false
    this.scanOpen = false
    if (this.dropKey) {
      const key = this.dropKey
      this.dropKey = ''
      try {
        this.getUIContext().getDragController().cancelDataLoading(key)
      } catch (_) { /* Loading may have already completed or detached. */ }
    }
    if (this.ready) {
      try {
        this.controller.deleteSpans()
      } catch (_) { /* Controller may already be detached on teardown. */ }
    }
    this.ready = false
    this.releaseAllThumbs()
    this.session.composing = () => false
    this.session.read = () => undefined
  }

  private receive(): void {
    const changed = this.doc.id !== this.note.id
    const textChanged = changed || !sameBlocks(this.doc, this.note)
    this.doc = this.note
    if (textChanged) {
      this.undoStack = []
      this.redoStack = []
      this.editedAt = 0
      this.updateUndo()
      this.photoOpen = false
      this.scanOpen = false
      this.dragOver = false
      this.positions = new Positions(this.doc.blocks)
      if (changed) {
        this.importId++
        this.thumbGen++
        this.pasted = false
        this.failedThumbs.clear()
        this.locate()
      } else this.redraw()
    } else if (this.missing.some((path: string) => this.readable(path))) {
      this.failedThumbs.clear()
      this.redraw()
    }
  }

  private locate(): void {
    this.activeQuery = this.query.trim()
    if (!this.ready) return
    const saved = this.session.restore
    if (saved && saved.id === this.doc.id) {
      this.topRow = this.positions.at(saved.start).row
      this.draw(saved.start, saved.end)
      this.reveal(saved.scroll)
      return
    }
    const row = Math.max(0, this.doc.blocks.findIndex((block: Block) => block.id === this.targetBlock))
    const i = textOf(this.doc.blocks[row]).toLowerCase().indexOf(this.query.trim().toLowerCase())
    if (this.doc.blocks.length === 1 && !textOf(this.doc.blocks[0]) && !this.doc.deleted) {
      try {
        this.getUIContext().getFocusController().requestFocus('jotfinch-body')
      } catch (_) { /* A window that is not yet focused still accepts taps. */ }
    }
    this.topRow = row
    this.draw(this.positions.starts[row] + Math.max(0, i))
    if (row || i > 0) this.reveal()
    else this.reveal(0)
  }

  // RichEditor exposes caret and line geometry but no scroll controller.
  // Keep it full-height inside one native Scroll, with offsets in vp.
  private reveal(saved?: number): void {
    clearTimeout(this.revealTimer)
    const id = this.doc.id
    this.revealTimer = setTimeout(() => {
      if (!this.ready || id !== this.doc.id) return
      try {
        if (saved !== undefined) {
          this.scroll.scrollTo({ xOffset: 0, yOffset: saved, animation: false })
          this.session.restore = undefined
          return
        }
        const length = this.positions.ends[this.positions.ends.length - 1]
        const from = Math.max(0, Math.min(this.end, length - 1))
        const boxes = length ? this.controller.getLayoutManager().getRectsForRange(
          { start: from, end: from + 1 }, text.RectWidthStyle.TIGHT, text.RectHeightStyle.MAX) : []
        const box = boxes[0]?.rect
        const y = this.scroll.currentOffset().yOffset
        const top = box ? this.getUIContext().px2vp(box.top) + 8 : 0
        const bottom = box ? this.getUIContext().px2vp(box.bottom) + 24 : 0
        if (top < y || bottom > y + this.viewport) {
          const target = top < y ? top - 8 : bottom - this.viewport
          this.scroll.scrollTo({ xOffset: 0, yOffset: Math.max(target, 0), animation: false })
        }
      } catch (_) { /* A keyboard transition can detach a controller. */ }
    }, 24)
  }

  private redraw(): void {
    clearTimeout(this.redrawTimer)
    if (!this.ready) return
    // Theme and fold changes can reflow image spans while an IME candidate
    // is active. Replacing the spans then would discard the candidate.
    if (this.session.composing()) {
      this.redrawTimer = setTimeout(() => this.redraw(), 120)
      return
    }
    this.draw(this.start, this.end)
  }

  private readable(path: string): boolean {
    try {
      return fs.accessSync(path)
    } catch (_) {
      return false
    }
  }

  private style(block: Block, run: Run, highlight: boolean = false): RichEditorTextStyle {
    const colors = palette(this.dark)
    const heading = block.type === 'title' || block.type === 'heading'
    const checked = block.type === 'check' && block.checked
    const base = block.type === 'title' ? 28 : block.type === 'heading' ? 22 : 18
    const size = Math.round(base * (run.size === 'l' ? 1.22 : run.size === 's' ? 0.83 : 1))
    return {
      fontSize: size, lineHeight: size + 10,
      fontWeight: heading || run.bold ? FontWeight.Bold : FontWeight.Regular,
      fontColor: checked ? colors.muted : colors.text,
      decoration: { type: checked ? TextDecorationType.LineThrough : TextDecorationType.None },
      textBackgroundStyle: { color: highlight ? colors.highlight : Color.Transparent, radius: 3 }
    }
  }

  private openPhoto(path: string): void {
    this.controller.stopEditing()
    this.photoPath = path
    this.photoOwner = this.store.sessionValid()
    this.photoOpen = true
  }

  private followImages(): void {
    if (this.imageRows.length <= THUMB_CACHE_LIMIT || this.scrollTimer !== -1) return
    this.scrollTimer = setTimeout(() => {
      this.scrollTimer = -1
      if (!this.ready) return
      try {
        const y = this.getUIContext().vp2px(Math.max(0, this.scroll.currentOffset().yOffset - 8))
        const glyph = this.controller.getLayoutManager().getGlyphPositionAtCoordinate(0, y)
        this.topRow = this.positions.at(glyph.position).row
        const window = imageWindow(this.imageRows, this.topRow, THUMB_CACHE_LIMIT)
        if (window.some((row: number) => !this.visibleImages.has(row))) this.redraw()
      } catch (_) { /* Layout can be temporarily unavailable during rotation. */ }
    }, 90)
  }

  private trimThumbs(inUse: Set<string>): void {
    for (const entry of Array.from(this.thumbs.entries())) {
      if (inUse.has(entry[0])) continue
      this.thumbs.delete(entry[0])
      entry[1].release().catch(() => {})
    }
  }

  private releaseAllThumbs(): void {
    this.thumbs.forEach((pixelMap: image.PixelMap) => {
      pixelMap.release().catch(() => {})
    })
    this.thumbs.clear()
    this.loadingThumbs.clear()
    this.failedThumbs.clear()
  }

  private scheduleThumbRedraw(): void {
    clearTimeout(this.thumbRedrawTimer)
    this.thumbRedrawTimer = setTimeout(() => {
      this.thumbRedrawTimer = -1
      this.redraw()
    }, 16)
  }

  private pumpThumbs(): void {
    if (!this.ready) return
    for (const path of this.wanted) {
      if (this.loadingThumbs.size >= THUMB_CONCURRENCY) break
      if (this.thumbs.has(path) || this.loadingThumbs.has(path) || this.failedThumbs.has(path)) continue
      this.loadingThumbs.add(path)
      const gen = this.thumbGen
      decodePreview(path, THUMB_MAX_SIDE).then((pixelMap: image.PixelMap) => {
        if (gen !== this.thumbGen || !this.ready || !this.wanted.has(path)) {
          pixelMap.release().catch(() => {})
          return
        }
        this.thumbs.set(path, pixelMap)
        this.scheduleThumbRedraw()
      }).catch(() => {
        if (gen === this.thumbGen) this.failedThumbs.add(path)
      }).finally(() => {
        this.loadingThumbs.delete(path)
        this.pumpThumbs()
      })
    }
  }

  private drawImage(block: Block, row: number, inUse: Set<string>): void {
    const path = this.store.imagePath(block.attachmentId ?? '')
    if (this.visibleImages.has(row)) {
      if (!this.readable(path)) this.missing.push(path)
      else {
        inUse.add(path)
        this.wanted.add(path)
      }
    }
    // The placeholder occupies exactly one editor position and the final
    // image size. Scrolling an original into memory must not move the caret.
    const cached = inUse.has(path) ? this.thumbs.get(path) : undefined
    this.controller.addImageSpan(cached ?? $r('app.media.finch_background'), {
      imageStyle: { size: [this.photoWidth, Math.min(240, this.photoWidth * 0.75)], objectFit: ImageFit.Contain,
        layoutStyle: { borderRadius: 12 } },
      gesture: { onClick: () => {
        if (this.readable(path)) this.openPhoto(path)
        else this.toast('等待下载原图')
      } }
    })
  }

  private drawBlock(block: Block, row: number, search: string, remaining: number, inUse: Set<string>): number {
    if (row > 0) this.controller.addTextSpan('\n', { style: this.style(block, styleAt(block, 0)) })
    if (block.type === 'image') {
      this.drawImage(block, row, inUse)
      return remaining
    }
    const label = this.positions.labels[row]
    if (label) {
      this.controller.addTextSpan(label, {
        style: { fontColor: palette(this.dark).accent, fontSize: block.type === 'check' ? 23 : 18 },
        gesture: { onClick: () => this.tick(row) }
      })
    }
    const result = highlightSegments(block.runs, search, remaining)
    for (const seg of result.segments) {
      this.controller.addTextSpan(seg.text, { style: this.style(block, seg.run, seg.highlight) })
    }
    return result.remaining
  }

  private draw(from: number, to: number = from): void {
    clearTimeout(this.thumbRedrawTimer)
    this.thumbRedrawTimer = -1
    this.drawing = true
    const inUse = new Set<string>()
    try {
      this.typing = undefined
      this.missing = []
      this.wanted.clear()
      this.imageRows = []
      this.doc.blocks.forEach((block: Block, i: number) => {
        if (block.type === 'image') this.imageRows.push(i)
      })
      this.visibleImages = new Set<number>(imageWindow(this.imageRows, this.topRow, THUMB_CACHE_LIMIT))
      this.controller.deleteSpans()
      const search = this.activeQuery.toLowerCase()
      let remaining = MAX_HIGHLIGHTS
      this.doc.blocks.forEach((block: Block, i: number) => {
        remaining = this.drawBlock(block, i, search, remaining, inUse)
      })
      const length = this.positions.ends[this.positions.ends.length - 1]
      this.start = Math.min(length, Math.max(0, from))
      this.end = Math.min(length, Math.max(this.start, to))
      if (this.start !== this.end) this.controller.setSelection(this.start, this.end, { menuPolicy: MenuPolicy.HIDE })
      else this.controller.setCaretOffset(this.start)
      this.syncToolbar()
    } finally {
      this.drawing = false
    }
    this.trimThumbs(inUse)
    this.pumpThumbs()
    this.followImages()
  }

  private syncToolbar(): void {
    const point = this.positions.at(this.start)
    const block = this.doc.blocks[point.row]
    const run = this.typing && this.typingAt === this.start ? this.typing :
      styleAt(block, point.col + (this.end > this.start ? 1 : 0))
    this.activeKind = block.type
    this.activeBold = run.bold
    this.activeSize = run.size
    if (this.start === this.end) this.controller.setTypingStyle(this.style(block, run))
  }

  private selection(range: RichEditorRange): void {
    if (!this.ready || this.drawing) return
    const a = range.start ?? -1
    const b = range.end ?? a
    if (a < 0 || b < 0) return
    this.start = Math.min(a, b)
    this.end = Math.max(a, b)
    this.session.changed()
    this.syncToolbar()
  }

  private updateUndo(): void {
    this.canUndo = this.undoStack.length > 0
    this.canRedo = this.redoStack.length > 0
  }

  private remember(offset: number, group: boolean = false): void {
    const now = Date.now()
    if (!group || now - this.editedAt > 550 || this.undoStack.length === 0) {
      this.undoStack.push({ blocks: this.doc.blocks, caret: this.positions.at(offset) })
      if (this.undoStack.length > 60) this.undoStack.shift()
    }
    this.redoStack = []
    this.editedAt = group ? now : 0
    this.updateUndo()
  }

  private commit(blocks: Block[], force: boolean, start: number, end: number, repaint: boolean,
    inlineRow: number = -1): void {
    const previous = this.doc
    this.doc = withBlocks(previous, blocks)
    if (inlineRow >= 0) {
      const length = textOf(blocks[inlineRow]).length
      this.positions.shift(inlineRow, length - (this.positions.ends[inlineRow] - this.positions.starts[inlineRow]))
    } else this.positions = new Positions(blocks)
    this.start = start
    this.end = end
    if (repaint) this.redraw()
    else this.syncToolbar()
    this.onChange(this.doc, force, previous)
    this.session.restore = undefined
    this.reveal()
  }

  private undo(redo: boolean): void {
    const src = redo ? this.redoStack : this.undoStack
    const dest = redo ? this.undoStack : this.redoStack
    const snap = src.pop()
    if (!snap) return
    dest.push({ blocks: this.doc.blocks, caret: this.positions.at(this.start) })
    this.editedAt = 0
    this.updateUndo()
    const pos = new Positions(snap.blocks).offset(snap.caret)
    this.commit(snap.blocks, false, pos, pos, true)
  }

  // Keep the native input connection during composition. Rebuild only for structural or explicit style changes.
  private input(before: TextRange, after: TextRange): void {
    if (!this.ready || this.drawing || this.doc.deleted) return
    const paste = this.pasted
    this.pasted = false
    const start = before.start ?? 0
    const end = before.end ?? start
    const from = after.start ?? start
    const to = after.end ?? from
    let input = ''
    if (to > from) {
      const spans = this.controller.getSpans({ start: from, end: to })
      for (const span of spans) {
        const value = (span as RichEditorTextSpanResult).value
        if (value === undefined) {
          this.draw(start)
          this.toast('请使用工具栏添加原图')
          return
        }
        const offset = span.spanPosition.spanRange[0]
        input += value.slice(Math.max(0, from - offset), to - offset)
      }
    }
    if (start === end && !input) return
    const a = this.positions.at(start)
    const b = this.positions.at(end)
    const first = this.doc.blocks[a.row]
    const removingPrefix = !input && a.row === b.row && a.col === b.col && start < this.positions.starts[a.row]
    // Like Android, paste as plain text in the current style. A redraw
    // removes transient clipboard formatting without requesting clipboard access.
    // Keep inline typing free of deleteSpans() even when opened from search.
    const inline = !paste && a.row === b.row && first.type !== 'image' && start >= this.positions.starts[a.row] &&
      !/[\r\n\u0000\uFFFC]/.test(input)
    if (this.activeQuery) this.activeQuery = ''
    const explicit = this.typing && this.typingAt === start ? this.typing : undefined
    const style = explicit ?? styleAt(first, a.col)
    this.remember(start, inline && end - start < 2)
    const result = replace(this.doc.blocks, a, b, input, style)
    if (removingPrefix) result.blocks = kind(result.blocks, a.row, a.row, 'text')
    const pos = inline ? to : new Positions(result.blocks).offset(result.caret)
    this.typing = inline ? explicit : undefined
    this.typingAt = pos
    this.commit(result.blocks, end - start >= 2 || first.type === 'image', pos, pos, !inline, inline ? a.row : -1)
  }

  private setKind(type: string): void {
    const a = this.positions.at(this.start)
    const b = this.positions.at(this.end)
    const last = this.positions.at(Math.max(this.start, this.end - 1))
    this.remember(this.start)
    const blocks = kind(this.doc.blocks, a.row, last.row, type)
    const positions = new Positions(blocks)
    this.commit(blocks, false, positions.offset(a), positions.offset(b), true)
  }

  private setStyle(size: string): void {
    const bold = !this.activeBold
    if (this.start === this.end) {
      this.typing = { text: '', size: size || this.activeSize, bold: size ? this.activeBold : bold }
      this.typingAt = this.start
      this.syncToolbar()
      return
    }
    this.remember(this.start)
    const blocks = format(this.doc.blocks, this.positions.at(this.start), this.positions.at(this.end), bold, size)
    this.commit(blocks, false, this.start, this.end, true)
  }

  private shortcut(event: KeyEvent): boolean {
    if (!this.ready || this.doc.deleted || this.session.composing()) return false
    const command = editorCommand(event)
    if (!command) return false
    if (command === 'bold') this.setStyle('')
    else if (command === 'check') this.tick(this.positions.at(this.start).row)
    else this.undo(command === 'redo')
    return true
  }

  private tick(row: number): void {
    const b = this.doc.blocks[row]
    if (b.type !== 'check' || this.doc.deleted) return
    const blocks = this.doc.blocks.slice()
    blocks[row] = { id: b.id, type: b.type, checked: !b.checked, runs: b.runs }
    this.remember(this.start)
    this.commit(blocks, false, this.start, this.end, true)
  }

  private toast(message: string): void {
    if (!this.ready) return
    try {
      this.getUIContext().getPromptAction().showToast({ message: message })
    } catch (_) { /* The view may have closed while waiting for a system picker. */ }
  }

  private insertPhotoBlocks(blockId: string, pictures: Block[]): void {
    const row = this.doc.blocks.findIndex((b: Block) => b.id === blockId)
    if (row < 0) throw new Error('段落已变更')
    const result = insertPhotos(this.doc.blocks, row, pictures)
    // First commit the note and attachment queue. A storage failure leaves
    // the editor, selection and undo history untouched.
    const saved = this.onInsert(withBlocks(this.doc, result.blocks), this.doc)
    if (!saved) throw new Error('无法保存原图')
    this.remember(this.start)
    this.doc = saved
    this.positions = new Positions(saved.blocks)
    this.draw(this.positions.offset(result.caret))
    this.reveal()
  }

  private async addPictures(documents: boolean): Promise<void> {
    if (this.picking) return
    this.picking = true
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    const request = ++this.importId
    const id = this.doc.id
    const blockId = this.doc.blocks[this.positions.at(this.start).row].id
    const valid = (): boolean => this.ready && this.importId === request && this.doc.id === id && !this.doc.deleted
    try {
      await pickPhotos(context, this.store, documents, valid, (pictures: Block[]) => {
        if (!valid()) throw new Error('已取消导入')
        this.insertPhotoBlocks(blockId, pictures)
      }, (count: number) => { this.imported = count })
    } catch (_) {
      if (valid()) this.toast('未添加图片。请检查存储空间，选择 10 MiB、6400 万像素以内的 JPEG、PNG 或 WebP')
    } finally {
      this.picking = false
      this.imported = 0
    }
  }

  private async importUris(uris: string[]): Promise<void> {
    if (!uris.length || this.doc.deleted) return
    if (this.picking) {
      this.toast('正在导入图片，请稍候')
      return
    }
    this.picking = true
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    const request = ++this.importId
    const id = this.doc.id
    const blockId = this.doc.blocks[this.positions.at(this.start).row].id
    const valid = (): boolean => this.ready && this.importId === request && this.doc.id === id && !this.doc.deleted
    const bundleName = context.applicationInfo?.name || BUNDLE_NAME
    try {
      await importImageUris(this.store, uris, valid, (pictures: Block[]) => {
        if (!valid()) throw new Error('已取消导入')
        this.insertPhotoBlocks(blockId, pictures)
      }, (count: number) => { this.imported = count }, bundleName)
    } catch (_) {
      if (valid()) this.toast('未添加图片。请检查存储空间，选择 10 MiB、6400 万像素以内的 JPEG、PNG 或 WebP')
    } finally {
      this.picking = false
      this.imported = 0
    }
  }

  private openScanner(): void {
    if (this.picking || this.doc.deleted || !canScanDocument()) return
    this.controller.stopEditing()
    this.scanOpen = true
  }

  private selectedText(a: Point, b: Point): string {
    const parts: string[] = []
    for (let row = a.row; row <= b.row; row++) {
      const block = this.doc.blocks[row]
      if (!block || block.type === 'image') continue
      const full = textOf(block)
      const from = row === a.row ? a.col : 0
      const to = row === b.row ? b.col : full.length
      parts.push(full.slice(from, to))
    }
    return parts.join('\n')
  }

  private handleDragStart(event: DragEvent): void {
    if (!this.ready || this.end <= this.start) return
    const a = this.positions.at(this.start)
    const b = this.positions.at(this.end)
    if (a.row === b.row && this.doc.blocks[a.row]?.type === 'image') {
      const path = this.store.imagePath(this.doc.blocks[a.row].attachmentId ?? '')
      if (this.readable(path)) {
        const data = buildImagePathDragData(path)
        if (data) event.setData(data)
      }
      return
    }
    const data = buildTextDragData(this.selectedText(a, b))
    if (data) event.setData(data)
  }

  private applyDrop(noteId: string, draft: SharedDraft): void {
    if (!this.ready || this.doc.id !== noteId || this.doc.deleted) return
    if (!hasDroppableContent(draft)) {
      this.toast('不支持拖入此内容')
      return
    }
    if (draft.text) {
      if (this.activeQuery) this.activeQuery = ''
      const a = this.positions.at(this.start)
      const b = this.positions.at(this.end)
      const first = this.doc.blocks[a.row]
      const explicit = this.typing && this.typingAt === this.start ? this.typing : undefined
      const style = explicit ?? styleAt(first, a.col)
      this.remember(this.start)
      const result = replace(this.doc.blocks, a, b, draft.text, style)
      const pos = new Positions(result.blocks).offset(result.caret)
      this.typing = undefined
      this.typingAt = pos
      this.commit(result.blocks, true, pos, pos, true)
    }
    if (draft.uris.length > 0) {
      this.importUris(draft.uris)
    }
  }

  private handleDrop(event: DragEvent): void {
    this.dragOver = false
    if (!this.ready || this.doc.deleted) {
      event.setResult(DragResult.DRAG_CANCELED)
      return
    }
    const id = this.doc.id
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    const bundleName = context.applicationInfo?.name || BUNDLE_NAME
    this.dropKey = loadDropDraft(event, bundleName, (draft: SharedDraft) => {
      this.dropKey = ''
      this.applyDrop(id, draft)
    }, () => {
      this.dropKey = ''
      if (this.ready && this.doc.id === id) this.toast('无法读取拖入的内容')
    })
    // Set result synchronously so RichEditor does not run its own default drop handler.
    event.setResult(DragResult.DRAG_SUCCESSFUL)
  }

  @Builder
  private pictureSources() {
    Menu() {
      MenuItem({ content: '从图库选择' }).onClick(() => this.addPictures(false))
      MenuItem({ content: '从文件选择' }).onClick(() => this.addPictures(true))
      if (canScanDocument()) {
        MenuItem({ content: '扫描文档' }).onClick(() => this.openScanner())
      }
    }
  }

  @Builder
  private scanner() {
    DocScanSheet({
      onComplete: (uris: string[]) => {
        this.scanOpen = false
        this.importUris(uris)
      },
      onCancel: () => {
        this.scanOpen = false
      },
      onError: () => {
        this.scanOpen = false
        this.toast('文档扫描失败，请重试')
      }
    })
  }

  private async exportCurrent(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
      await exportZip(ctx, this.store, [this.doc])
    } catch {
      this.toast('无法导出，请确认原图已下载并检查存储空间')
    }
  }

  @Builder
  private actions() {
    Menu() {
      if (!this.note.deleted) {
        MenuItem({ content: this.note.pinned ? '取消置顶' : '置顶' }).onClick(() => this.onPin())
        MenuItem({ content: '移动到文件夹' }).onClick(() => this.onMove())
        MenuItem({ content: '版本历史' }).onClick(() => {
          this.controller.stopEditing()
          this.onHistory()
        })
      }
      MenuItem({ content: '导出 Markdown 和图片' }).onClick(() => this.exportCurrent())
      MenuItem({ content: this.note.deleted ? '恢复备忘' : '移入最近删除' })
        .contentFontColor(this.note.deleted ? palette(this.dark).accent : palette(this.dark).danger)
        .onClick(() => this.onDelete())
    }
  }

  @Builder
  private preview() {
    PhotoViewer({
      path: this.photoPath, valid: () => this.ready && this.photoOpen && this.photoOwner(),
      close: () => { this.photoOpen = false }
    })
  }

  @Builder
  private icon(path: string, label: string, active: () => boolean, action: () => void, tool: boolean = false) {
    Button({ type: ButtonType.Circle }) {
      glyph(path, () => active() ? palette(this.dark).accent : palette(this.dark).text, 21)
    }.width(tool ? this.toolWidth : 42).height(42).accessibilityText(label).focusOnTouch(false)
    .backgroundColor(active() ? palette(this.dark).soft : Color.Transparent).onClick(() => action())
  }

  @Builder
  private topBar() {
    Row() {
      this.icon(BACK, '返回列表', () => false, () => this.onBack())
      Column({ space: 1 }) {
        Text(this.note.deleted ? '最近删除' : this.note.folder || '默认').fontSize(15)
          .fontColor(palette(this.dark).text).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.status) {
          Text(this.status).fontSize(12).fontColor(palette(this.dark).muted).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.layoutWeight(1).height(48).alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.Center)
      .accessibilityDescription('账号与同步').onClick(() => this.onSettings())
      if (this.note.pinned && !this.note.deleted) {
        this.icon(PIN, '取消置顶', () => true, () => this.onPin())
      }
      if (!this.note.deleted) {
        Button({ type: ButtonType.Circle }) {
          glyph(UNDO, () => palette(this.dark).text, 20)
        }.width(42).height(42).enabled(this.canUndo).focusOnTouch(false)
          .accessibilityText('撤销').backgroundColor(Color.Transparent).onClick(() => this.undo(false))
        Button({ type: ButtonType.Circle }) {
          glyph(REDO, () => palette(this.dark).text, 20)
        }.width(42).height(42).enabled(this.canRedo).focusOnTouch(false)
          .accessibilityText('重做').backgroundColor(Color.Transparent).onClick(() => this.undo(true))
      } else {
        Button('恢复').backgroundColor(palette(this.dark).soft).fontColor(palette(this.dark).accent)
          .onClick(() => this.onDelete())
      }
      Button({ type: ButtonType.Circle }) {
        glyph(DOTS, () => palette(this.dark).text, 20)
      }.width(42).height(42).accessibilityText('更多').backgroundColor(Color.Transparent)
      .bindMenu(this.actions)
    }.width('100%').height(54).padding({ left: 6, right: 6 })
  }

  @Builder
  private formatMenu() {
    Menu() {
      MenuItem({ content: '标题' }).onClick(() => this.setKind('title'))
      MenuItem({ content: '小标题' }).onClick(() => this.setKind('heading'))
      MenuItem({ content: '正文' }).onClick(() => this.setKind('text'))
      MenuItem({ content: '大号字' }).onClick(() => this.setStyle('l'))
      MenuItem({ content: '标准字' }).onClick(() => this.setStyle('m'))
      MenuItem({ content: '小号字' }).onClick(() => this.setStyle('s'))
    }
  }

  @Builder
  private tools() {
    Divider().color(palette(this.dark).line).strokeWidth(0.5)
    Scroll() {
      Row() {
        Button('Aa').fontColor(this.activeKind === 'title' || this.activeKind === 'heading' || this.activeSize !== 'm' ?
          palette(this.dark).accent : palette(this.dark).text)
          .fontSize(19).height(42).width(this.toolWidth).padding(0).focusOnTouch(false)
          .backgroundColor(Color.Transparent).accessibilityText('段落和字号').bindMenu(this.formatMenu)
        Button('B', { type: ButtonType.Circle }).fontWeight(FontWeight.Bold).fontSize(20)
          .fontColor(this.activeBold ? palette(this.dark).accent : palette(this.dark).text)
          .width(this.toolWidth).height(42).accessibilityText('加粗').focusOnTouch(false)
          .backgroundColor(this.activeBold ? palette(this.dark).soft : Color.Transparent).onClick(() => this.setStyle(''))
        this.icon(CIRCLE + CHECK, '清单', () => this.activeKind === 'check', () => this.setKind('check'), true)
        this.icon(BULLET, '项目符号列表', () => this.activeKind === 'bullet', () => this.setKind('bullet'), true)
        this.icon(NUMBER, '编号列表', () => this.activeKind === 'ordered', () => this.setKind('ordered'), true)
        Button({ type: ButtonType.Circle }) {
          glyph(PHOTO, () => palette(this.dark).text, 21)
        }.width(this.toolWidth).height(42).accessibilityText('插入图片').focusOnTouch(false)
        .backgroundColor(Color.Transparent).bindMenu(this.pictureSources)
        this.icon(FOLDER, '移到文件夹', () => false, () => this.onMove(), true)
        this.icon('M4 12L10 18L20 6', '完成', () => true, () => {
          this.controller.stopEditing()
          this.onBack()
        }, true)
      }.height(54)
    }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
    .onAreaChange((_old: Area, area: Area) => {
      this.toolWidth = toolWidth(Number(area.width))
    })
  }

  build() {
    Column() {
      this.topBar()
      if (this.showDate) {
        Text(dateTime(this.note.updatedAt)).fontSize(13).fontColor(palette(this.dark).muted)
          .height(28).maxLines(1).textAlign(TextAlign.Center)
      }
      Scroll(this.scroll) {
        RichEditor({ controller: this.controller })
          .id('jotfinch-body').accessibilityText('笔记正文').width('100%').constraintSize({ minHeight: this.viewport })
          .padding({ left: 22, right: 22, top: 8, bottom: 28 })
          .enabled(!this.note.deleted).backgroundColor(palette(this.dark).editor)
          .placeholder('写下想法…', { fontColor: palette(this.dark).muted, font: { size: 20 } })
          .caretColor(palette(this.dark).accent).enterKeyType(EnterKeyType.NEW_LINE)
          .onReady(() => {
            this.ready = true
            this.locate()
          })
          .onAreaChange((_old: Area, area: Area) => {
            const w = Math.max(90, Math.min(520, Math.floor(Number(area.width)) - 48))
            if (w === this.photoWidth) return
            this.photoWidth = w
            if (this.doc.blocks.some((block: Block) => block.type === 'image')) this.redraw()
          })
          .onPaste(() => { this.pasted = true })
          .onKeyPreIme((event: KeyEvent) => this.shortcut(event))
          .onSelectionChange((r: RichEditorRange) => this.selection(r))
          .onDidChange((before: TextRange, after: TextRange) => this.input(before, after))
          .draggable(!this.note.deleted)
          .onDragStart((event: DragEvent) => { this.handleDragStart(event) })
          .allowDrop(this.note.deleted ? null : allowedDropTypes())
          .onDragEnter((event: DragEvent) => {
            if (!this.note.deleted) {
              this.dragOver = true
              event.setResult(DragResult.DROP_ENABLED)
              event.dragBehavior = DragBehavior.COPY
            }
          })
          .onDragMove((event: DragEvent) => {
            if (!this.note.deleted) {
              event.setResult(DragResult.DROP_ENABLED)
              event.dragBehavior = DragBehavior.COPY
            }
          })
          .onDragLeave(() => { this.dragOver = false })
          .onDrop((event: DragEvent) => { this.handleDrop(event) }, DROP_OPTIONS)
      }.width('100%').layoutWeight(1).align(Alignment.TopStart)
      .border({
        width: this.dragOver ? 2 : 0,
        color: this.dragOver ? palette(this.dark).accent : Color.Transparent,
        radius: this.dragOver ? 12 : 0
      })
      .bindContentCover($$this.scanOpen, this.scanner)
      .onDidScroll(() => this.followImages())
      .onScrollStop(() => {
        this.session.changed()
        this.followImages()
      })
      .onAreaChange((_old: Area, area: Area) => {
        const height = Number(area.height)
        if (height <= 0) return
        const shrinking = height < this.viewport
        this.viewport = height
        if (shrinking && this.ready && !this.session.restore && this.controller.isEditing()) this.reveal()
      })
      if (this.imported > 0) {
        Button('取消导入 · 已读取 ' + this.imported + ' 张图片').fontColor(palette(this.dark).accent)
          .backgroundColor(palette(this.dark).soft).height(44).margin({ bottom: 6 })
          .onClick(() => { this.importId++ })
      } else if (!this.note.deleted) {
        this.tools()
      }
    }.width('100%').height('100%').backgroundColor(palette(this.dark).editor)
    .onAreaChange((_old: Area, area: Area) => { this.showDate = Number(area.height) >= 510 })
    .bindContentCover($$this.photoOpen, this.preview)
  }
}
