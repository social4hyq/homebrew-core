import { C, F, L } from '../theme/Tokens';
import { copyText } from './Shell';
import { T } from '../data/I18n';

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
          .accessibilitySelected(this.selected === label).accessibilityText(label)
          .onClick(() => { this.selected = label; })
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
  @Prop caption: string = T('终端命令');
  @Prop maxCommandLines: number = 2147483647;
  @State copyLabel: string = T('复制');

  private resetCopyLabel(): void { this.copyLabel = T('复制'); }

  build() {
    Column() {
      Row({ space: L.sm }) {
        Text('›_').fontFamily('monospace').fontSize(F.callout).fontWeight(FontWeight.Bold).fontColor(C.brandPrimary)
        Text(this.caption).fontSize(F.caption).fontWeight(FontWeight.Medium)
          .fontColor(C.textSecondary).layoutWeight(1)
        Button(this.copyLabel, { type: ButtonType.Normal }).height(24).borderRadius(L.radiusSm)
          .fontSize(F.caption).fontColor(this.copyLabel === T('已复制') ? C.statusSuccess : C.textLink)
          .backgroundColor(Color.Transparent).padding({ left: L.sm, right: L.sm })
          .accessibilityText(this.copyLabel + ' ' + this.caption)
          .onClick(() => {
            copyText(this.command).then(() => { this.copyLabel = T('已复制'); })
              .catch(() => { this.copyLabel = T('复制失败'); });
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
      Button(T('打开 ↗'), { type: ButtonType.Normal }).height(26).fontSize(F.caption)
        .fontColor(C.textLink).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
        .padding({ left: L.sm, right: L.sm })
        .accessibilityText(T('打开') + this.label).onClick(() => { this.onOpen(); })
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

@Component
export struct SelfUpgradeBanner {
  @Prop version: string = '';
  @Prop command: string = '';
  onUpgrade: () => Promise<boolean> = () => Promise.resolve(false);
  onLater: () => void = () => {};
  @State copyLabel: string = T('复制命令');
  @State upgrading: boolean = false;
  @State feedback: string = '';
  @State feedbackError: boolean = false;

  private confirmUpgrade(): void {
    if (this.upgrading) return;
    this.getUIContext().showAlertDialog({
      title: T('升级 BrewUI') + (this.version.length > 0 ? T(' 到 ') + this.version : '') + '？',
      message: T('将通过 Harmonybrew 升级 brewui-desktop，并重新部署和启动桌面应用。'),
      primaryButton: { value: T('取消'), action: () => {} },
      secondaryButton: {
        value: T('升级并部署'),
        action: () => { void this.performUpgrade(); }
      }
    });
  }

  private async performUpgrade(): Promise<void> {
    if (this.upgrading) return;
    this.upgrading = true;
    this.feedback = '';
    try {
      const succeeded = await this.onUpgrade();
      this.feedbackError = !succeeded;
      this.feedback = succeeded ? T('升级并部署已完成，新版 BrewUI 已启动。') : T('升级未完成，详情见控制台。');
    } catch (error) {
      this.feedbackError = true;
      this.feedback = T('升级失败：') + (error as Error).message;
    } finally {
      this.upgrading = false;
    }
  }

  build() {
    Row({ space: L.sm }) {
      SymbolGlyph($r('sys.symbol.arrow_up_circle')).fontSize(17).fontColor([C.brandPrimary])
      Column({ space: 2 }) {
        Text(T('BrewUI 有可用更新') + (this.version.length > 0 ? ' · ' + this.version : ''))
          .fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
        Text(this.upgrading ? T('正在升级并重新部署应用…') : T('可直接在应用内升级，命令：') + this.command)
          .fontSize(F.caption).fontFamily('monospace').fontColor(C.textSecondary)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)
        if (this.feedback.length > 0) {
          Text(this.feedback).fontSize(F.caption)
            .fontColor(this.feedbackError ? C.statusError : C.statusSuccess)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Column({ space: 4 }) {
        Button(this.upgrading ? T('升级中…') : T('升级并部署'), { type: ButtonType.Normal })
          .height(28).borderRadius(L.radiusSm).fontSize(F.caption)
          .fontColor(Color.White).backgroundColor(C.ctaBlue)
          .enabled(!this.upgrading)
          .accessibilityText(T('升级 BrewUI 并重新部署应用'))
          .onClick(() => { this.confirmUpgrade(); })
        Button(T('稍后'), { type: ButtonType.Normal }).height(26).borderRadius(L.radiusSm)
          .fontSize(F.caption).fontColor(C.textSecondary).backgroundColor(C.surfaceRecessed)
          .enabled(!this.upgrading)
          .accessibilityText(T('稍后'))
          .onClick(() => { this.onLater(); })
      }.alignItems(HorizontalAlign.End)
      Button(this.copyLabel, { type: ButtonType.Normal }).height(28).borderRadius(L.radiusSm)
        .fontSize(F.caption).fontColor(C.textLink).backgroundColor(C.surface)
        .enabled(!this.upgrading)
        .accessibilityText(this.copyLabel)
        .onClick(() => {
          copyText(this.command).then(() => { this.copyLabel = T('已复制'); })
            .catch(() => { this.copyLabel = T('复制失败'); });
        })
    }.width('100%').padding({ left: L.md, right: L.md, top: L.sm, bottom: L.sm })
    .backgroundColor(C.brandTint).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })
  }
}
