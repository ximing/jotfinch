@Entry
@Component
struct Unavailable {
  build() {
    Column({ space: 14 }) {
      Image($r('app.media.finch')).width(64).height(64)
      Text('暂时无法打开备忘录').fontSize(21).fontWeight(FontWeight.Medium)
      Text('请解锁设备、检查剩余空间后重新打开。为保护未同步的备忘，请保留应用数据。')
        .fontSize(15).opacity(0.75).textAlign(TextAlign.Center).constraintSize({ maxWidth: 380 })
    }.width('100%').height('100%').padding(30).justifyContent(FlexAlign.Center)
  }
}
