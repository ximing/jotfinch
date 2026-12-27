const quickCardStorage = new LocalStorage()

@Entry(quickCardStorage)
@Component
struct QuickCard {
  @LocalStorageProp('dimension') dimension: number = 1
  @LocalStorageProp('space') space: string = ''
  @LocalStorageProp('subtitle') subtitle: string = '0 条备忘 · 0 项待办'

  private openHome(): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: {
        action: 'openLibrary',
        space: this.space,
        section: 'all',
        folder: '',
        tasks: false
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
        section: 'all',
        folder: ''
      }
    })
  }

  private createTask(): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: {
        action: 'newTask',
        space: this.space,
        section: 'all',
        folder: '',
        tasks: true
      }
    })
  }

  build() {
    if (this.dimension <= 1) {
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('＋')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.card_quick_note_ink'))
          Text('备忘')
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.card_quick_note_ink'))
            .maxLines(1)
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(14)
        .backgroundColor($r('app.color.card_quick_note_bg'))
        .onClick(() => this.createNote())

        Column({ space: 2 }) {
          Text('✓')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.card_quick_task_ink'))
          Text('待办')
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.card_quick_task_ink'))
            .maxLines(1)
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .borderRadius(14)
        .backgroundColor($r('app.color.card_quick_task_bg'))
        .onClick(() => this.createTask())
      }
      .width('100%')
      .height('100%')
      .padding(8)
      .backgroundColor($r('app.color.card_bg'))
    } else {
      Column() {
        Row({ space: 6 }) {
          Image($r('app.media.finch_foreground'))
            .width(18)
            .height(18)
            .objectFit(ImageFit.Contain)
          Text('Jotfinch')
            .fontSize(13.5)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.card_header_ink'))
            .maxLines(1)
        }
        .width('100%')
        .height(36)
        .padding({ left: 11, right: 11 })
        .alignItems(VerticalAlign.Center)
        .linearGradient({
          angle: 90,
          colors: [[$r('app.color.card_header_start'), 0], [$r('app.color.card_header_end'), 1]]
        })
        .onClick(() => this.openHome())

        Column({ space: 7 }) {
          Text(this.subtitle)
            .fontSize(11)
            .fontColor($r('app.color.card_muted'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .onClick(() => this.openHome())

          Row({ space: 6 }) {
            Text('＋')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.card_quick_note_ink'))
            Text('新建备忘')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.card_quick_note_ink'))
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_quick_note_bg'))
          .onClick(() => this.createNote())

          Row({ space: 6 }) {
            Text('✓')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.card_quick_task_ink'))
            Text('新建待办')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.card_quick_task_ink'))
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_quick_task_bg'))
          .onClick(() => this.createTask())
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 10, right: 10, top: 7, bottom: 9 })
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.card_bg'))
    }
  }
}
