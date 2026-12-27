import { common } from '@kit.AbilityKit'
import { image } from '@kit.ImageKit'
import { copyPhoto, decodePreview, savePhoto } from './Transfer'
import { Block, Note, Version } from '../data/Model'
import { palette } from '../pages/Palette'
import { initialPhoto, PhotoFrame, PhotoGeometry } from './PhotoGeometry'
import { savedTime } from '../pages/Library'
import { plain } from '../data/LibraryIndex'

const VIEWER_MAX_SIDE = 2048

@Component
export struct PhotoViewer {
  @Prop @Watch('reload') path: string
  valid: () => boolean = () => false
  close: () => void = () => {}
  @StorageProp('insetTop') private insetTop: number = 0
  @StorageProp('insetBottom') private insetBottom: number = 0
  @StorageProp('insetLeft') private insetLeft: number = 0
  @StorageProp('insetRight') private insetRight: number = 0
  @State private frame: PhotoFrame = initialPhoto()
  @State private failed: boolean = false
  @State private bitmap: image.PixelMap | undefined = undefined
  private geometry: PhotoGeometry = new PhotoGeometry()
  private from: PhotoFrame = initialPhoto()
  private loadGen: number = 0
  private aiController: ImageAnalyzerController = new ImageAnalyzerController()
  private analyzerOptions: ImageAIOptions = {
    types: [ImageAnalyzerType.TEXT, ImageAnalyzerType.SUBJECT],
    aiController: this.aiController
  }

  aboutToAppear(): void {
    this.reload()
  }

  aboutToDisappear(): void {
    this.loadGen++
    this.releaseBitmap()
  }

  private releaseBitmap(): void {
    const current = this.bitmap
    this.bitmap = undefined
    current?.release().catch(() => {})
  }

  private reload(): void {
    const gen = ++this.loadGen
    this.failed = false
    this.frame = initialPhoto()
    this.releaseBitmap()
    if (!this.path) {
      this.failed = true
      return
    }
    decodePreview(this.path, VIEWER_MAX_SIDE).then(async (pixelMap: image.PixelMap) => {
      if (gen !== this.loadGen) {
        pixelMap.release().catch(() => {})
        return
      }
      try {
        const info = await pixelMap.getImageInfo()
        if (gen !== this.loadGen) {
          pixelMap.release().catch(() => {})
          return
        }
        this.geometry.imageWidth = info.size.width
        this.geometry.imageHeight = info.size.height
        this.bitmap = pixelMap
        this.clamp()
      } catch (_) {
        pixelMap.release().catch(() => {})
        if (gen === this.loadGen) this.failed = true
      }
    }).catch(() => {
      if (gen === this.loadGen) this.failed = true
    })
  }

  private clamp(): void {
    this.frame = this.geometry.move(this.frame.scale, this.frame.x, this.frame.y)
  }

  private async send(copy: boolean): Promise<void> {
    if (!this.valid()) return
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
    try {
      if (copy) {
        await copyPhoto(ctx, this.path, this.valid)
        if (!this.valid()) return
        this.getUIContext().getPromptAction().showToast({ message: '图片已复制' })
      } else {
        await savePhoto(ctx, this.path, this.valid)
      }
    } catch {
      if (!this.valid()) return
      try {
        this.getUIContext().getPromptAction().showToast({ message: '请确认原图已下载，且有足够的存储空间' })
      } catch (_) { /* The picker may have closed with its window. */ }
    }
  }

  private analyzerActive(): boolean {
    return !this.failed && this.frame.scale <= 1.05
  }

  @Builder
  private action(text: string, label: string, press: () => void, enabled: () => boolean) {
    Button(text).accessibilityText(label).fontSize(text === '−' || text === '＋' ? 23 : 15)
      .fontColor(Color.White).backgroundColor(Color.Transparent).padding(0)
      .layoutWeight(1).height(48).enabled(enabled()).onClick(() => press())
  }

  build() {
    Column() {
      Stack() {
        if (this.bitmap) {
          Image(this.bitmap, this.analyzerOptions).width('100%').height('100%').objectFit(ImageFit.Contain)
            .interpolation(ImageInterpolation.High)
            .draggable(false)
            .enableAnalyzer(this.analyzerActive())
            .scale({ x: this.frame.scale, y: this.frame.scale })
            .translate({ x: this.frame.x, y: this.frame.y }).accessibilityText('图片，双击或双指缩放，长按识图')
            .onComplete((event) => {
              if (!event || !event.width || !event.height) return
              this.geometry.imageWidth = event.width
              this.geometry.imageHeight = event.height
              this.clamp()
            })
            .onError(() => { this.failed = true })
        }
        if (this.failed) {
          Text('图片尚未下载或已损坏').fontSize(15).fontColor(Color.White)
        }
      }.width('100%').layoutWeight(1).clip(true)
      .onAreaChange((_old: Area, current: Area) => {
        this.geometry.width = Number(current.width)
        this.geometry.height = Number(current.height)
        this.clamp()
      })
      .onGestureJudgeBegin((gestureInfo: GestureInfo, _event: BaseGestureEvent): GestureJudgeResult => {
        if (!gestureInfo.isSystemGesture && gestureInfo.type === GestureControl.GestureType.PAN_GESTURE &&
          this.frame.scale <= 1.05) {
          return GestureJudgeResult.REJECT
        }
        return GestureJudgeResult.CONTINUE
      })
      .gesture(GestureGroup(GestureMode.Exclusive,
        TapGesture({ count: 2 }).onAction((event: GestureEvent) => {
          const finger = event.fingerList[0]
          this.frame = this.geometry.doubleTap(this.frame, finger?.localX ?? this.geometry.width / 2,
            finger?.localY ?? this.geometry.height / 2)
        }),
        PinchGesture().onActionStart(() => { this.from = this.frame })
          .onActionUpdate((event: GestureEvent) => {
            this.frame = this.geometry.zoom(this.from, this.from.scale * event.scale,
              event.pinchCenterX, event.pinchCenterY)
          }),
        PanGesture().onActionStart(() => { this.from = this.frame })
          .onActionUpdate((event: GestureEvent) => {
            this.frame = this.geometry.move(this.from.scale, this.from.x + event.offsetX, this.from.y + event.offsetY)
          })
      ))
      Row() {
        this.action('关闭', '关闭预览', () => this.close(), () => true)
        this.action('−', '缩小', () => { this.frame = this.geometry.step(this.frame, false) },
          () => !this.failed && this.frame.scale > 1)
        this.action('＋', '放大', () => { this.frame = this.geometry.step(this.frame, true) },
          () => !this.failed && this.frame.scale < 8)
        this.action('复制', '复制图片', () => this.send(true), () => !this.failed)
        this.action('另存为', '图片另存为', () => this.send(false), () => !this.failed)
      }.width('100%').constraintSize({ maxWidth: 560 }).height(54)
    }.width('100%').height('100%').backgroundColor(Color.Black)
    .padding({ top: this.insetTop, bottom: this.insetBottom, left: this.insetLeft, right: this.insetRight })
  }
}

@Component
export struct HistoryViewer {
  @Prop versions: Version[]
  @Prop dark: boolean
  close: () => void = () => {}
  load: (item: Version) => Note | undefined = () => undefined
  restore: (item: Version) => void = () => {}
  @State private selected: number = -1
  @State private body: string = ''

  private summary(note: Note): string {
    return note.blocks.map((b: Block) => {
      const prefix = b.type === 'check' ? (b.checked ? '◉ ' : '○ ') : b.type === 'bullet' ? '• ' : ''
      return prefix + (b.type === 'image' ? '〔图片〕' : plain(b))
    }).join('\n')
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        Text(this.selected < 0 ? '版本历史' : '查看版本').fontSize(21).fontWeight(FontWeight.Bold)
          .fontColor(palette(this.dark).text)
        Blank()
        Button(this.selected < 0 ? '完成' : '返回').fontColor(palette(this.dark).accent)
          .backgroundColor(palette(this.dark).soft).onClick(() => {
            if (this.selected >= 0) this.selected = -1
            else this.close()
          })
      }.width('100%')
      if (this.selected >= 0 && this.selected < this.versions.length) {
        Scroll() {
          Text(this.body).fontSize(17).lineHeight(27)
            .fontColor(palette(this.dark).text).width('100%')
        }.width('100%').layoutWeight(1).align(Alignment.TopStart)
        Text('恢复前会自动保留当前版本。文件夹和置顶状态保持不变。')
          .fontColor(palette(this.dark).muted).fontSize(14)
        Button('恢复此版本').backgroundColor(palette(this.dark).soft).fontColor(palette(this.dark).accent)
          .width('100%').height(46).onClick(() => this.restore(this.versions[this.selected]))
      } else {
        Text(this.versions.length ? '仅保留这台设备最近的 20 个版本。' : '这台设备上还没有历史版本。')
          .alignSelf(ItemAlign.Start).fontColor(palette(this.dark).muted).fontSize(14)
        List({ space: 8 }) {
          ForEach(this.versions, (item: Version, i: number) => {
            ListItem() {
              Column({ space: 6 }) {
                Text(savedTime(item.savedAt)).fontSize(13).fontColor(palette(this.dark).muted)
                Text(item.title).fontSize(17).fontColor(palette(this.dark).text)
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              }.padding(16).alignItems(HorizontalAlign.Start).width('100%').backgroundColor(palette(this.dark).card)
              .borderRadius(15).onClick(() => {
                const note = this.load(item)
                if (note) {
                  this.body = this.summary(note)
                  this.selected = i
                }
              })
            }
          }, (item: Version) => item.seq.toString())
        }.layoutWeight(1)
      }
    }.padding({ left: 20, right: 20, bottom: 24, top: 12 }).width('100%').height('100%')
    .backgroundColor(palette(this.dark).bg)
  }
}
