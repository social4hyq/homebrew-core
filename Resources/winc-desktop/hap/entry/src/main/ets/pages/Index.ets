@Entry
@Component
struct Index {
  build() {
    Column() {
      Text('Winc')
        .fontSize(20)
        .fontColor('#FFFFFF')
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#1E1E1E')
  }
}
