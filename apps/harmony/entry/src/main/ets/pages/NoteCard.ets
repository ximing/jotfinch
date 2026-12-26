import { Preview } from '../data/LibraryIndex'
import { marked, Mark, stamp, tint } from './Library'
import { palette } from './Palette'
import { glyph, CIRCLE, CHECK, PIN } from './Glyph'

@Component
export struct NoteCard {
  @Prop row: Preview
  @Prop query: string
  @Prop dark: boolean
  @Prop choosing: boolean
  @Prop selected: boolean
  @Prop blocked: boolean
  open: () => void = () => {}
  longPress: () => void = () => {}
  toggle: () => void = () => {}

  @Builder
  line(text: string, heading: boolean) {
    Text() {
      ForEach(marked(text, this.query), (item: Mark) => {
        Span(item.text)
          .textBackgroundStyle({ color: item.match ? palette(this.dark).highlight : Color.Transparent, radius: 3 })
      })
    }.fontSize(heading ? 17 : 14).fontWeight(heading ? FontWeight.Medium : FontWeight.Regular)
    .fontColor(heading && !this.row.checked ? palette(this.dark).text :
      this.blocked && !heading ? palette(this.dark).accent : palette(this.dark).muted)
    .decoration({ type: heading && this.row.checked ? TextDecorationType.LineThrough : TextDecorationType.None })
    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
  }

  build() {
    Row() {
      if (this.row.task || this.choosing) {
        Button({ type: ButtonType.Circle }) {
          glyph(() => CIRCLE + ((this.choosing ? this.selected : this.row.checked) ? CHECK : ''),
            () => (this.choosing ? this.selected : this.row.checked) ? palette(this.dark).accent : palette(this.dark).muted, 24)
        }
        .width(44).height(44).backgroundColor(Color.Transparent)
        .accessibilityText(this.choosing ? (this.selected ? '取消选择' : '选择备忘') :
          (this.row.checked ? '标为未完成' : '标为已完成'))
        .onClick(() => this.toggle())
      } else {
        Column() {
          Row().width(3).height(14).borderRadius(2).backgroundColor(tint(this.row.folder))
        }.width(27).alignItems(HorizontalAlign.End).padding({ right: 8, top: 5 }).alignSelf(ItemAlign.Start)
      }
      Column({ space: 4 }) {
        Row({ space: 4 }) {
          this.line(this.row.title, true)
          if (this.row.pinned) {
            glyph(PIN, () => palette(this.dark).muted, 17)
          }
        }.width('100%')
        Row({ space: 5 }) {
          Text(stamp(this.row.updatedAt)).fontSize(14).fontColor(palette(this.dark).muted).maxLines(1)
            .constraintSize({ maxWidth: '50%' }).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.row.hasChecks) {
            glyph(CIRCLE + CHECK, () => palette(this.dark).muted, 15)
          }
          this.line(this.blocked ? '仅存本机，修改内容后重试' : this.row.summary, false)
        }.width('100%')
      }.layoutWeight(1)
    }
    .width('100%').constraintSize({ minHeight: 72 }).padding({ top: 13, bottom: 13, right: 14 })
    .borderRadius(17).backgroundColor(this.selected ? palette(this.dark).soft : palette(this.dark).card)
    .onClick(() => this.open())
    .gesture(LongPressGesture().onAction(() => this.longPress()))
  }
}
