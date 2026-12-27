interface NoteLine {
  blockId: string
  kind: string
  text: string
  checked: boolean
  prefix: string
}

const noteStickyStorage = new LocalStorage()

@Entry(noteStickyStorage)
@Component
struct NoteStickyCard {
  @LocalStorageProp('dimension') dimension: number = 2
  @LocalStorageProp('space') space: string = ''
  @LocalStorageProp('heading') heading: string = '便签'
  @LocalStorageProp('subtitle') subtitle: string = ''
  @LocalStorageProp('badge') badge: string = ''
  @LocalStorageProp('noteId') noteId: string = ''
  @LocalStorageProp('noteTint') noteTint: string = '#E8B807'
  @LocalStorageProp('notePinned') notePinned: boolean = false
  @LocalStorageProp('noteMissing') noteMissing: boolean = false
  @LocalStorageProp('lines') lines: NoteLine[] = []

  private openCurrent(blockId: string = ''): void {
    if (!this.noteId) {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: {
          action: this.noteMissing ? 'openLibrary' : 'newNote',
          space: this.space,
          section: 'all',
          folder: ''
        }
      })
      return
    }
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: {
        action: 'openNote',
        space: this.space,
        noteId: this.noteId,
        targetBlock: blockId
      }
    })
  }

  private toggleLine(line: NoteLine): void {
    if (!this.noteId) return
    postCardAction(this, {
      action: 'message',
      params: {
        action: 'toggleTask',
        space: this.space,
        noteId: this.noteId,
        blockId: line.blockId,
        checked: line.checked
      }
    })
  }

  private isLarge(): boolean {
    return this.dimension === 4
  }

  build() {
    Column() {
      Row({ space: 6 }) {
        Row()
          .width(3)
          .height(14)
          .borderRadius(2)
          .backgroundColor(this.noteTint || '#E8B807')
        if (this.notePinned) {
          Text('★')
            .fontSize(11)
            .fontColor($r('app.color.card_header_ink'))
        }
        Text(this.heading)
          .fontSize(this.isLarge() ? 15 : 13.5)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.card_header_ink'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.badge) {
          Text(this.badge)
            .fontSize(10.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.card_header_ink'))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(8)
            .backgroundColor($r('app.color.card_header_pill'))
        } else if (this.dimension >= 3 && this.subtitle) {
          Text(this.subtitle)
            .fontSize(10.5)
            .fontColor($r('app.color.card_header_ink'))
            .opacity(0.78)
            .maxLines(1)
        }
      }
      .width('100%')
      .height(this.isLarge() ? 44 : 38)
      .padding({ left: 11, right: 11 })
      .alignItems(VerticalAlign.Center)
      .linearGradient({
        angle: 90,
        colors: [[$r('app.color.card_header_start'), 0], [$r('app.color.card_header_end'), 1]]
      })
      .onClick(() => this.openCurrent())

      if (this.noteMissing) {
        Column({ space: 6 }) {
          Text('原备忘已移出')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.card_text'))
          Text('长按编辑卡片重新选择')
            .fontSize(11)
            .fontColor($r('app.color.card_muted'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .padding(10)
        .onClick(() => this.openCurrent())
      } else if (!this.noteId) {
        Column({ space: 8 }) {
          Text('暂无便签')
            .fontSize(12.5)
            .fontColor($r('app.color.card_muted'))
          Text('新建备忘')
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.card_accent'))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor($r('app.color.card_soft'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick(() => this.openCurrent())
      } else if (!this.lines.length) {
        Column({ space: 4 }) {
          Text(this.subtitle || '点击继续编辑')
            .fontSize(12)
            .fontColor($r('app.color.card_muted'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick(() => this.openCurrent())
      } else {
        Column({ space: this.isLarge() ? 4 : 2 }) {
          ForEach(this.lines, (line: NoteLine, index: number) => {
            if (line.kind === 'check') {
              Row({ space: 4 }) {
                Stack({ alignContent: Alignment.Center }) {
                  Stack({ alignContent: Alignment.Center }) {
                    if (line.checked) {
                      Text('✓')
                        .fontSize(10)
                        .fontWeight(FontWeight.Bold)
                        .fontColor('#FFFFFF')
                    }
                  }
                  .width(15)
                  .height(15)
                  .borderRadius(8)
                  .backgroundColor(line.checked ? $r('app.color.card_accent_bg') : Color.Transparent)
                  .border({
                    width: line.checked ? 0 : 1.5,
                    color: $r('app.color.card_check_ring')
                  })
                }
                .width(24)
                .height(24)
                .onClick(() => this.toggleLine(line))

                Text(line.text)
                  .fontSize(this.isLarge() ? 13 : 12)
                  .fontColor(line.checked ? $r('app.color.card_muted') : $r('app.color.card_text'))
                  .decoration({
                    type: line.checked ? TextDecorationType.LineThrough : TextDecorationType.None
                  })
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                  .onClick(() => this.openCurrent(line.blockId))
              }
              .width('100%')
              .height(this.isLarge() ? 25 : 23)
              .alignItems(VerticalAlign.Center)
            } else {
              Text((line.prefix || '') + line.text)
                .fontSize(this.isLarge() ? 13 : 12)
                .fontColor(line.kind === 'image' ? $r('app.color.card_muted') : $r('app.color.card_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .padding({ left: 3, top: 2, bottom: 2 })
                .onClick(() => this.openCurrent(line.blockId))
            }
          }, (line: NoteLine, index: number) => index + ':' + line.blockId + ':' + line.checked + ':' + line.text)
        }
        .width('100%')
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 9, right: 11, top: 7, bottom: 7 })
        .onClick(() => this.openCurrent())
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.card_bg'))
  }
}
