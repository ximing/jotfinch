interface TaskRow {
  id: string
  blockId: string
  title: string
  source: string
  checked: boolean
}

const tasksCardStorage = new LocalStorage()

@Entry(tasksCardStorage)
@Component
struct TasksCard {
  @LocalStorageProp('dimension') dimension: number = 3
  @LocalStorageProp('space') space: string = ''
  @LocalStorageProp('heading') heading: string = '待办'
  @LocalStorageProp('badge') badge: string = '0'
  @LocalStorageProp('section') section: string = 'all'
  @LocalStorageProp('folder') folder: string = ''
  @LocalStorageProp('tasks') tasks: TaskRow[] = []

  private openTasks(): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: {
        action: 'openLibrary',
        space: this.space,
        section: this.section,
        folder: this.folder,
        tasks: true
      }
    })
  }

  private openTaskSource(item: TaskRow): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: {
        action: 'openNote',
        space: this.space,
        section: this.section,
        folder: this.folder,
        tasks: true,
        noteId: item.id,
        targetBlock: item.blockId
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
        section: this.section,
        folder: this.folder,
        tasks: true
      }
    })
  }

  private toggleTask(item: TaskRow): void {
    postCardAction(this, {
      action: 'message',
      params: {
        action: 'toggleTask',
        space: this.space,
        noteId: item.id,
        blockId: item.blockId,
        checked: item.checked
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
        .onClick(() => this.openTasks())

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
        .onClick(() => this.createTask())
      }
      .width('100%')
      .height(this.isLarge() ? 44 : 38)
      .padding({ left: 12, right: 10 })
      .linearGradient({
        angle: 90,
        colors: [[$r('app.color.card_header_start'), 0], [$r('app.color.card_header_end'), 1]]
      })

      if (!this.tasks.length) {
        Column({ space: 8 }) {
          Text('暂无待办')
            .fontSize(12.5)
            .fontColor($r('app.color.card_muted'))
          Text('新建待办')
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.card_accent'))
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor($r('app.color.card_soft'))
            .onClick(() => this.createTask())
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick(() => this.openTasks())
      } else {
        Column() {
          ForEach(this.tasks, (item: TaskRow, index: number) => {
            Column() {
              if (index > 0) {
                Divider()
                  .color($r('app.color.card_line'))
                  .strokeWidth(0.5)
                  .margin({ left: 30 })
              }
              Row({ space: 4 }) {
                Stack({ alignContent: Alignment.Center }) {
                  Stack({ alignContent: Alignment.Center }) {
                    if (item.checked) {
                      Text('✓')
                        .fontSize(11)
                        .fontWeight(FontWeight.Bold)
                        .fontColor('#FFFFFF')
                    }
                  }
                  .width(17)
                  .height(17)
                  .borderRadius(9)
                  .backgroundColor(item.checked ? $r('app.color.card_accent_bg') : Color.Transparent)
                  .border({
                    width: item.checked ? 0 : 1.5,
                    color: $r('app.color.card_check_ring')
                  })
                }
                .width(28)
                .height(28)
                .onClick(() => this.toggleTask(item))

                Column({ space: 1 }) {
                  Text(item.title)
                    .fontSize(this.isLarge() ? 13.5 : 12.5)
                    .fontWeight(item.checked ? FontWeight.Regular : FontWeight.Medium)
                    .fontColor(item.checked ? $r('app.color.card_muted') : $r('app.color.card_text'))
                    .decoration({
                      type: item.checked ? TextDecorationType.LineThrough : TextDecorationType.None
                    })
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')

                  if (!this.isCompact() && item.source) {
                    Text(item.source)
                      .fontSize(10.5)
                      .fontColor($r('app.color.card_muted'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                .onClick(() => this.openTaskSource(item))
              }
              .width('100%')
              .layoutWeight(1)
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .layoutWeight(1)
          }, (item: TaskRow, index: number) => index + ':' + item.id + ':' + item.blockId + ':' + item.checked + ':' + item.title)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 6, right: 12, top: 3, bottom: 4 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.card_bg'))
  }
}
