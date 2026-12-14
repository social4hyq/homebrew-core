@Entry
@Component
struct StatusBarPage {
  build() {
    Row() {
      Column() {
        Text('ohos-systemd')
          .fontSize(14)
          .fontColor('#172D31')
      }
      .padding(12)
    }
    .width('100%')
    .height('100%')
  }
}
