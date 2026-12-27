interface NoteRow {
  id: string
  title: string
  summary: string
  stamp: string
  folder: string
  tint: string
  pinned: boolean
  hasChecks: boolean
}

const notesCardStorage = new LocalStorage()

@Entry(notesCardStorage)
@Component
struct NotesCard {
  @LocalStorageProp('dimension') dimension: number = 3
  @LocalStorageProp('space') space: string = ''
  @LocalStorageProp('heading') heading: string = '全部备忘'
  @LocalStorageProp('badge') badge: string = '0'
  @LocalStorageProp('section') section: string = 'all'
  @LocalStorageProp('folder') folder: string = ''
  @LocalStorageProp('notes') notes: NoteRow[] = []

  private openLibrary(): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: {
        action: 'openLibrary',
        space: this.space,
        section: this.section,
        folder: this.folder,
        tasks: false
      }
    })
  }

  private openNote(id: string): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: {
        action: 'openNote',
        space: this.space,
        section: this.section,
        folder: this.folder,
        noteId: id
      }
    })
  }

  private createNote(): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: {
        action: 'newNote',
        space: this.space,
        section: this.section,
        folder: this.folder
      }
    })
  }

  private isCompact(): boolean {
    return this.dimension <= 2
  }

  private isLarge(): boolean {
    return this.dimension === 4
  }

  build() {
    Column() {
      Row({ space: 6 }) {
        Row({ space: 5 }) {
          Text(this.heading)
            .fontSize(this.isLarge() ? 15 : 13.5)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.card_header_ink'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: this.isCompact() ? '68%' : '76%' })
          Text(this.badge)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.card_header_ink'))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(9)
            .backgroundColor($r('app.color.card_header_pill'))
            .maxLines(1)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
        .onClick(() => this.openLibrary())

        Stack({ alignContent: Alignment.Center }) {
          Text('＋')
            .fontSize(this.isLarge() ? 16 : 15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.card_btn_ink'))
        }
        .width(this.isLarge() ? 28 : 24)
        .height(this.isLarge() ? 28 : 24)
        .borderRadius(14)
        .backgroundColor($r('app.color.card_btn_bg'))
        .onClick(() => this.createNote())
      }
      .width('100%')
      .height(this.isLarge() ? 44 : 38)
      .padding({ left: 12, right: 10 })
      .linearGradient({
        angle: 90,
        colors: [[$r('app.color.card_header_start'), 0], [$r('app.color.card_header_end'), 1]]
      })

      if (!this.notes.length) {
        Column({ space: 8 }) {
          Text('暂无备忘')
            .fontSize(12.5)
            .fontColor($r('app.color.card_muted'))
          Text('新建备忘')
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.card_accent'))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor($r('app.color.card_soft'))
            .onClick(() => this.createNote())
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick(() => this.openLibrary())
      } else {
        Column() {
          ForEach(this.notes, (item: NoteRow, index: number) => {
            Column() {
              if (index > 0) {
                Divider()
                  .color($r('app.color.card_line'))
                  .strokeWidth(0.5)
                  .margin({ left: 10 })
              }
              Row({ space: 8 }) {
                Row()
                  .width(3)
                  .height(this.isCompact() ? 13 : 22)
                  .borderRadius(2)
                  .backgroundColor(item.tint || '#E8B807')
                Column({ space: 1 }) {
                  Row({ space: 4 }) {
                    if (item.pinned) {
                      Text('★')
                        .fontSize(10.5)
                        .fontColor($r('app.color.card_accent'))
                    }
                    Text(item.title)
                      .fontSize(this.isLarge() ? 13.5 : 12.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.card_text'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    if (!this.isCompact() && item.stamp) {
                      Text(item.stamp)
                        .fontSize(10.5)
                        .fontColor($r('app.color.card_muted'))
                        .maxLines(1)
                    }
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Center)

                  if (!this.isCompact()) {
                    Text(item.summary || item.folder)
                      .fontSize(11)
                      .fontColor($r('app.color.card_muted'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .layoutWeight(1)
              .alignItems(VerticalAlign.Center)
              .padding({ left: 2, right: 2 })
              .onClick(() => this.openNote(item.id))
            }
            .width('100%')
            .layoutWeight(1)
          }, (item: NoteRow, index: number) => index + ':' + item.id + ':' + item.title + ':' + item.stamp + ':' + item.pinned)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 10, right: 12, top: 3, bottom: 4 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.card_bg'))
  }
}
