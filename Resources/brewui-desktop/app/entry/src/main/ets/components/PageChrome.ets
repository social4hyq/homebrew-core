import { C, F, L } from '../theme/Tokens';
import { copyText } from './Shell';

@Component
export struct Segments {
  @Prop labels: string[] = [];
  @Link selected: string;

  build() {
    Row({ space: 2 }) {
      ForEach(this.labels, (label: string) => {
        Button(label, { type: ButtonType.Normal }).height(28).borderRadius(L.radiusSm)
          .padding({ left: L.md, right: L.md }).fontSize(F.callout)
          .fontWeight(this.selected === label ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.selected === label ? C.textPrimary : C.textSecondary)
          .backgroundColor(this.selected === label ? C.surface : Color.Transparent)
          .border({ width: this.selected === label ? 1 : 0, color: C.borderDefault, radius: L.radiusSm })
          .accessibilitySelected(this.selected === label).onClick(() => { this.selected = label; })
      }, (label: string) => label)
    }.padding(3).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusMd)
  }
}

@Component
export struct StatusPill {
  @Prop label: string = '';
  @Prop fg: ResourceColor = C.textSecondary;
  @Prop bg: ResourceColor = C.surfaceRecessed;

  build() {
    Text(this.label)
      .fontSize(F.caption2)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.fg)
      .padding({ left: 7, right: 7, top: 3, bottom: 3 })
      .backgroundColor(this.bg)
      .borderRadius(L.radiusSm)
  }
}

@Component
export struct CommandCard {
  @Prop @Watch('resetCopyLabel') command: string = '';
  @Prop caption: string = '终端命令';
  @Prop maxCommandLines: number = 2147483647;
  @State copyLabel: string = '复制';

  private resetCopyLabel(): void { this.copyLabel = '复制'; }

  build() {
    Column() {
      Row({ space: L.sm }) {
        Text('›_').fontFamily('monospace').fontSize(F.callout).fontWeight(FontWeight.Bold).fontColor(C.brandPrimary)
        Text(this.caption).fontSize(F.caption).fontWeight(FontWeight.Medium)
          .fontColor(C.textSecondary).layoutWeight(1)
        Button(this.copyLabel, { type: ButtonType.Normal }).height(24).borderRadius(L.radiusSm)
          .fontSize(F.caption).fontColor(this.copyLabel === '已复制' ? C.statusSuccess : C.textLink)
          .backgroundColor(Color.Transparent).padding({ left: L.sm, right: L.sm }).onClick(() => {
            copyText(this.command).then(() => { this.copyLabel = '已复制'; })
              .catch(() => { this.copyLabel = '复制失败'; });
          })
      }.width('100%').padding({ left: L.md, right: L.xs, top: 4, bottom: 4 })
      .backgroundColor(C.surfaceRecessed)
      Text(this.command).fontSize(F.code).fontColor(C.textPrimary).fontFamily('monospace')
        .maxLines(this.maxCommandLines).textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%').padding({ left: L.md, right: L.md, top: L.sm, bottom: L.sm })
        .backgroundColor(C.surfaceElevated)
        .copyOption(CopyOptions.LocalDevice)
    }.width('100%').border({ width: 1, color: C.borderDefault, radius: L.radiusMd }).clip(true)
  }
}

@Component
export struct DetailLink {
  @Prop label: string = '';
  @Prop value: string = '';
  onOpen: () => void = () => {};

  build() {
    Row({ space: L.md }) {
      Text(this.label).width(96).fontSize(F.callout).fontColor(C.textSecondary)
      Text(this.value).layoutWeight(1).fontSize(F.callout).fontColor(C.textLink)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        .copyOption(CopyOptions.LocalDevice)
      Button('打开 ↗', { type: ButtonType.Normal }).height(26).fontSize(F.caption)
        .fontColor(C.textLink).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
        .padding({ left: L.sm, right: L.sm })
        .accessibilityText('打开' + this.label).onClick(() => { this.onOpen(); })
    }.width('100%').padding({ top: 3, bottom: 3 }).alignItems(VerticalAlign.Center)
  }
}

@Component
export struct DetailLine {
  @Prop label: string = '';
  @Prop value: string = '';

  build() {
    Row({ space: L.md }) {
      Text(this.label).width(96).fontSize(F.callout).fontColor(C.textSecondary)
      Text(this.value || '—').layoutWeight(1).fontSize(F.callout).fontColor(C.textPrimary)
        .copyOption(CopyOptions.LocalDevice)
    }.width('100%').padding({ top: 4, bottom: 4 }).alignItems(VerticalAlign.Top)
  }
}
