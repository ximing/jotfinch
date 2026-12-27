import { common } from '@kit.AbilityKit'
import { Store, storeFor } from '../data/Store'
import { appendShare, SharedDraft } from '../editor/Transfer'
import { Filter, FolderItem, Preview } from '../data/LibraryIndex'
import { CardSource } from './CardSource'
import { palette } from './Palette'

@Component
export struct SharePane {
  store: Store = storeFor(this.getUIContext().getHostContext() as common.UIAbilityContext)
  draft: SharedDraft = { text: '', uris: [] }
  @Prop dark: boolean
  @Link busy: boolean
  done: (message: string) => void = () => {}
  @State private personal: boolean = false
  @State private folders: FolderItem[] = []
  @State private folder: string = ''
  private targets: CardSource = new CardSource()
  @State private targetId: string = ''
  @State private error: string = ''
  private owner: string = ''
  private validOwner: () => boolean = () => false
  private open: boolean = false
  private cancelled: boolean = false
  @State private imported: number = 0

  aboutToAppear(): void {
    this.open = true
    this.owner = this.store.space
    this.validOwner = this.store.sessionValid()
    this.targets.failed = () => { this.error = '读取备忘失败，请重新选择文件夹' }
    this.choose(false, '')
  }

  aboutToDisappear(): void {
    this.open = false
  }

  private destination(): Store {
    return this.personal ? this.store : this.store.local()
  }

  private choose(personal: boolean, folder: string): void {
    if (!this.validOwner()) {
      this.error = '账号已变更，请重新分享'
      return
    }
    this.error = ''
    try {
      this.personal = personal
      this.folder = folder
      this.targetId = ''
      const dest = this.destination()
      this.folders = dest.library.counts().folders
      const filter: Filter = { section: 'folder', folder: folder, tasks: false, query: '' }
      this.targets.reload(dest.library, filter, dest.library.matches(filter).total)
    } catch {
      this.error = '无法读取保存位置，请重试'
    }
  }

  private async accept(): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.cancelled = false
    this.error = ''
    this.imported = 0
    try {
      const dest = this.destination()
      const expected = this.personal ? this.owner : 'local'
      if (!this.validOwner() || dest.space !== expected) throw new Error('账号已变更，请重新分享')
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
      await appendShare(dest, this.targetId, this.folder, this.draft,
        () => this.open && !this.cancelled && this.validOwner() && dest.space === expected,
        (count: number) => { this.imported = count }, ctx?.applicationInfo?.name)
      this.done(this.personal ? '已保存到当前账号' : '已保存到本机空间')
    } catch (e) {
      this.error = (e as Error).message || '未能保存，请重新分享'
    } finally {
      this.busy = false
    }
  }

  @Builder
  option(text: string, chosen: () => boolean, action: () => void) {
    Row({ space: 12 }) {
      Text(text).fontSize(16).fontColor(palette(this.dark).text).layoutWeight(1)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (chosen()) {
        Text('✓').fontColor(palette(this.dark).accent).fontWeight(FontWeight.Bold)
      }
    }.width('100%').constraintSize({ minHeight: 44 }).padding(10).borderRadius(12)
    .backgroundColor(chosen() ? palette(this.dark).soft : Color.Transparent).accessibilitySelected(chosen())
    .onClick(action)
  }

  @Builder
  heading(text: () => string) {
    Text(text()).fontColor(palette(this.dark).muted).fontSize(14).margin({ left: 8, top: 12, bottom: 4 })
  }

  build() {
    Column() {
      List() {
        ListItem() {
          Column() {
            if (this.draft.text.length > 0) {
              Text(this.draft.text).fontColor(palette(this.dark).text).fontSize(15)
                .maxLines(4).textOverflow({ overflow: TextOverflow.Ellipsis }).padding(8)
            }
            if (this.draft.uris.length > 0) {
              this.heading(() => this.draft.uris.length + ' 张图片')
            }
            this.heading(() => '保存位置')
            this.option('仅存本机', () => !this.personal, () => this.choose(false, ''))
            if (this.owner !== 'local') {
              this.option(this.store.user + ' · 个人空间', () => this.personal, () => this.choose(true, ''))
            }
            this.heading(() => this.personal ? '确认后按当前账号的同步设置上传。' : '仅存本机，不会上传。')
            this.heading(() => '文件夹')
            ForEach(this.folders, (item: FolderItem) => {
              this.option(item.name || '默认', () => item.name === this.folder, () => this.choose(this.personal, item.name))
            })
            this.heading(() => '选择备忘')
            this.option('新建备忘', () => this.targetId === '', () => { this.targetId = '' })
          }.width('100%').alignItems(HorizontalAlign.Start)
        }
        LazyForEach(this.targets, (row: Preview) => {
          ListItem() {
            this.option('追加到 · ' + row.title, () => this.targetId === row.id, () => { this.targetId = row.id })
          }.enabled(!!row.id)
        }, (row: Preview) => JSON.stringify(row))
      }.enabled(!this.busy).width('100%').layoutWeight(1)
      if (this.error) {
        Text(this.error).fontColor(palette(this.dark).danger).fontSize(14).padding(6)
      }
      if (this.busy) {
        Button('取消导入 · ' + this.imported + '/' + this.draft.uris.length).width('100%').margin({ top: 10 })
          .backgroundColor(palette(this.dark).soft).fontColor(palette(this.dark).accent)
          .onClick(() => { this.cancelled = true })
      } else {
        Button(this.targetId ? '追加到备忘' : '保存')
          .width('100%').margin({ top: 10 }).backgroundColor(palette(this.dark).soft)
          .fontColor(palette(this.dark).accent).onClick(() => this.accept())
      }
    }.width('100%').height('100%')
  }
}
