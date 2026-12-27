import { common } from '@kit.AbilityKit'
import { relationalStore } from '@kit.ArkData'
import { formInfo, formProvider } from '@kit.FormKit'
import { Journal } from '../data/Journal'
import { FolderItem, Preview } from '../data/LibraryIndex'
import { openWidgetDb, refreshPreviewForm, refreshSingleForm } from '../data/WidgetBridge'
import {
  activeSpace, FormKind, FormRecord, normalizeDimension, normalizeFormKind,
  readForm, saveForm, updateFormConfig, widgetStamp, widgetTint
} from '../data/WidgetData'
import { CLOSE, FOLDER, glyph, NOTES, PIN } from './Glyph'
import { Palette, palette } from './Palette'

@Entry({ useSharedStorage: true })
@Component
struct WidgetEdit {
  @LocalStorageProp('editFormId') private formId: string = ''
  @LocalStorageProp('editPreviewFormId') private previewFormId: string = ''
  @LocalStorageProp('editDark') @Watch('updateColors') private dark: boolean = false

  @State private colors: Palette = palette(false)
  @State private loading: boolean = true
  @State private saving: boolean = false
  @State private savedNotice: boolean = false
  @State private error: string = ''
  @State private kind: FormKind = 'notes'
  @State private currentSection: string = 'all'
  @State private currentFolder: string = ''
  @State private currentNoteId: string = ''
  @State private totalNotes: number = 0
  @State private pinnedNotes: number = 0
  @State private folders: FolderItem[] = []
  @State private notes: Preview[] = []

  private db?: relationalStore.RdbStore

  private editContext(): common.FormEditExtensionContext {
    return this.getUIContext().getHostContext() as common.FormEditExtensionContext
  }

  aboutToAppear(): void {
    this.updateColors()
    this.load().catch(() => {
      this.loading = false
      this.error = '无法读取卡片配置'
    })
  }

  private updateColors(): void {
    this.colors = palette(this.dark)
  }

  private async load(): Promise<void> {
    this.loading = true
    this.error = ''
    this.savedNotice = false
    if (!this.formId) {
      this.loading = false
      this.error = '未获取到卡片标识，请返回桌面长按卡片重试'
      return
    }
    const db = await openWidgetDb(this.editContext())
    this.db = db
    const space = activeSpace(db)
    let record: FormRecord | undefined = readForm(db, this.formId)
    if (!record) {
      let resolvedKind: FormKind = 'notes'
      let resolvedDim = 3
      try {
        const info: formInfo.RunningFormInfo = await formProvider.getPublishedRunningFormInfoById(this.formId)
        resolvedKind = normalizeFormKind(info.formName)
        resolvedDim = normalizeDimension(info.dimension, resolvedKind)
      } catch (_) { /* Fall back to default notes card. */ }
      record = {
        formId: this.formId,
        kind: resolvedKind,
        dimension: resolvedDim,
        space: space,
        section: 'all',
        folder: '',
        noteId: '',
        temporary: false
      }
      saveForm(db, record)
    }
    this.kind = record.kind
    const sameSpace = !record.space || record.space === space
    this.currentSection = sameSpace ? record.section : 'all'
    this.currentFolder = sameSpace && record.section === 'folder' ? record.folder : ''
    this.currentNoteId = sameSpace ? record.noteId : ''
    const journal = new Journal(db, space)
    const counts = journal.library.counts()
    if (this.kind === 'tasks') {
      this.totalNotes = journal.library.matches({ section: 'all', folder: '', tasks: true, query: '' }).remaining
      this.pinnedNotes = journal.library.matches({ section: 'pinned', folder: '', tasks: true, query: '' }).remaining
      this.folders = counts.folders.map((item: FolderItem): FolderItem => ({
        name: item.name,
        count: journal.library.matches({ section: 'folder', folder: item.name, tasks: true, query: '' }).remaining
      }))
    } else {
      this.totalNotes = counts.all
      this.pinnedNotes = counts.pinned
      this.folders = counts.folders
    }
    if (this.kind === 'note') {
      this.notes = journal.library.rows({ section: 'all', folder: '', tasks: false, query: '' }, 0, 80)
    }
    this.loading = false
  }

  private close(): void {
    try {
      this.editContext().terminateSelf()
    } catch (_) { /* Session may already be closing. */ }
  }

  private async chooseScope(section: string, folder: string): Promise<void> {
    if (this.saving || !this.db || !this.formId) return
    this.saving = true
    this.error = ''
    try {
      const updated = updateFormConfig(this.db, this.formId, section, folder, '')
      if (!updated) throw new Error('missing form')
      this.currentSection = updated.section
      this.currentFolder = updated.folder
      this.currentNoteId = ''
      await refreshSingleForm(this.editContext(), this.formId, this.kind, undefined, this.db)
      if (this.previewFormId && this.previewFormId !== this.formId) {
        await refreshPreviewForm(this.editContext(), this.formId, this.previewFormId, this.kind, undefined, this.db)
        this.savedNotice = true
        this.saving = false
      } else {
        this.close()
      }
    } catch (_) {
      this.saving = false
      this.error = '保存卡片设置失败，请重试'
    }
  }

  private async chooseNote(noteId: string): Promise<void> {
    if (this.saving || !this.db || !this.formId) return
    this.saving = true
    this.error = ''
    try {
      const updated = updateFormConfig(this.db, this.formId, 'all', '', noteId)
      if (!updated) throw new Error('missing form')
      this.currentSection = 'all'
      this.currentFolder = ''
      this.currentNoteId = updated.noteId
      await refreshSingleForm(this.editContext(), this.formId, 'note', undefined, this.db)
      if (this.previewFormId && this.previewFormId !== this.formId) {
        await refreshPreviewForm(this.editContext(), this.formId, this.previewFormId, 'note', undefined, this.db)
        this.savedNotice = true
        this.saving = false
      } else {
        this.close()
      }
    } catch (_) {
      this.saving = false
      this.error = '保存卡片设置失败，请重试'
    }
  }

  private heading(): string {
    if (this.kind === 'tasks') return '编辑待办卡片'
    if (this.kind === 'note') return '选择固定便签'
    return '编辑备忘卡片'
  }

  @Builder
  scopeRow(label: string, icon: string, iconColor: () => string, count: number, selected: boolean, action: () => void) {
    Row({ space: 12 }) {
      glyph(icon, iconColor, 20)
      Text(label)
        .fontSize(16)
        .fontWeight(selected ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.colors.text)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Text(count.toString())
        .fontSize(14)
        .fontColor(this.colors.muted)
      if (selected) {
        Text('✓')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.accent)
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 50 })
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor(selected ? this.colors.soft : this.colors.card)
    .onClick(action)
  }

  @Builder
  noteOption(row: Preview) {
    Row({ space: 10 }) {
      Row()
        .width(3)
        .height(26)
        .borderRadius(2)
        .backgroundColor(widgetTint(row.folder))
      Column({ space: 3 }) {
        Row({ space: 4 }) {
          if (row.pinned) {
            glyph(PIN, () => this.colors.accent, 14)
          }
          Text(row.title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.colors.text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        Text(widgetStamp(row.updatedAt) + '  ' + (row.summary || row.folder || '默认'))
          .fontSize(12.5)
          .fontColor(this.colors.muted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.currentNoteId === row.id) {
        Text('✓')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.accent)
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 58 })
    .padding({ left: 12, right: 14, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor(this.currentNoteId === row.id ? this.colors.soft : this.colors.card)
    .onClick(() => this.chooseNote(row.id))
  }

  build() {
    Column() {
      Row() {
        Text(this.heading())
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.text)
          .layoutWeight(1)
        Button({ type: ButtonType.Circle }) {
          glyph(CLOSE, () => this.colors.muted, 16)
        }
        .width(34)
        .height(34)
        .backgroundColor(this.colors.card)
        .accessibilityText('关闭')
        .onClick(() => this.close())
      }
      .width('100%')
      .padding({ left: 18, right: 16, top: 16, bottom: 12 })

      if (this.error) {
        Text(this.error)
          .fontSize(14)
          .fontColor(this.colors.danger)
          .width('100%')
          .padding({ left: 18, right: 18, bottom: 8 })
      } else if (this.savedNotice) {
        Text('已同步到桌面卡片与预览')
          .fontSize(13)
          .fontColor(this.colors.accent)
          .width('100%')
          .padding({ left: 18, right: 18, bottom: 8 })
      }

      if (this.loading) {
        Column() {
          LoadingProgress().width(32).height(32).color(this.colors.accent)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (!this.formId) {
        Column({ space: 12 }) {
          glyph(NOTES, () => this.colors.muted, 34)
          Text('请从桌面长按卡片进入编辑')
            .fontSize(15)
            .fontColor(this.colors.muted)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.kind === 'note') {
        List({ space: 8 }) {
          ListItem() {
            Row({ space: 10 }) {
              glyph(NOTES, () => this.colors.accent, 20)
              Column({ space: 2 }) {
                Text('自动跟随最新备忘')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.colors.text)
                Text('优先展示最近置顶或最新编辑的一篇备忘')
                  .fontSize(12.5)
                  .fontColor(this.colors.muted)
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              if (!this.currentNoteId) {
                Text('✓')
                  .fontSize(16)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.colors.accent)
              }
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .borderRadius(16)
            .backgroundColor(!this.currentNoteId ? this.colors.soft : this.colors.card)
            .onClick(() => this.chooseNote(''))
          }
          ForEach(this.notes, (row: Preview) => {
            ListItem() {
              this.noteOption(row)
            }
          }, (row: Preview) => row.id + ':' + row.updatedAt)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, bottom: 18 })
        .scrollBar(BarState.Off)
      } else {
        Scroll() {
          Column({ space: 8 }) {
            this.scopeRow(this.kind === 'tasks' ? '全部待办' : '全部备忘', NOTES, () => this.colors.accent,
              this.totalNotes, this.currentSection === 'all', () => this.chooseScope('all', ''))
            this.scopeRow(this.kind === 'tasks' ? '置顶备忘中的待办' : '已置顶', PIN, () => this.colors.muted,
              this.pinnedNotes, this.currentSection === 'pinned', () => this.chooseScope('pinned', ''))
            Text('按文件夹筛选')
              .fontSize(13)
              .fontColor(this.colors.muted)
              .width('100%')
              .padding({ left: 6, top: 8, bottom: 2 })
            ForEach(this.folders, (item: FolderItem) => {
              this.scopeRow(item.name || '默认', FOLDER, () => widgetTint(item.name), item.count,
                this.currentSection === 'folder' && this.currentFolder === item.name,
                () => this.chooseScope('folder', item.name))
            }, (item: FolderItem) => item.name + ':' + item.count)
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 18 })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.bg)
  }
}
