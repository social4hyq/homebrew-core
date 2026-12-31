@Entry
@Component
struct Index {
  build() {
    Column() {
      Text('PhotoCraft')
        .fontSize(20)
        .fontColor('#FFFFFF')
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#242424')
  }
}
