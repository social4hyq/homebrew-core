import pasteboard from '@ohos.pasteboard';
import { C, L, F } from '../theme/Tokens';

export enum Page { Installed, Upgrades, DesktopApps, Discover, Services, Doctor, Configuration }

interface NavItem { page: Page; title: string; symbol: Resource; group: string; }

const NAV_ITEMS: NavItem[] = [
  { page: Page.Installed, title: '已安装', symbol: $r('sys.symbol.archivebox'), group: 'packages' },
  { page: Page.Upgrades, title: '升级', symbol: $r('sys.symbol.arrow_up_circle'), group: 'packages' },
  { page: Page.Discover, title: '发现', symbol: $r('sys.symbol.magnifyingglass'), group: 'packages' },
  { page: Page.DesktopApps, title: '桌面应用', symbol: $r('sys.symbol.grid'), group: 'packages' },
  { page: Page.Services, title: '服务', symbol: $r('sys.symbol.bolt_circle'), group: 'system' },
  { page: Page.Doctor, title: 'Doctor 诊断', symbol: $r('sys.symbol.checkmark_shield'), group: 'system' },
  { page: Page.Configuration, title: '配置', symbol: $r('sys.symbol.slider_horizontal_2_square'), group: 'system' },
];

export interface ConsoleEntry {
  id: number;
  label: string;
  text: string;
  phase: string;
  timestamp: string;
}

export async function copyText(text: string): Promise<void> {
  await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
}

@Component
export struct Sidebar {
  @Link current: Page;
  @Prop upgradeCount: number = 0;
  @Prop desktopCount: number = 0;
  @Prop hostConnected: boolean = false;

  @Builder
  NavGroup(title: string, group: string) {
    Column({ space: 2 }) {
      Text(title)
        .fontSize(F.caption2)
        .fontWeight(FontWeight.Medium)
        .fontColor(C.textTertiary)
        .padding({ left: L.sm, top: L.sm, bottom: L.xs })
        .width('100%')
      ForEach(NAV_ITEMS.filter((item: NavItem) => item.group === group), (item: NavItem) => {
        Row({ space: L.sm }) {
          SymbolGlyph(item.symbol)
            .fontSize(16)
            .fontColor([this.current === item.page ? C.selectionInk : C.textTertiary])
            .width(L.iconWidth)
          Text(item.title)
            .fontSize(F.body)
            .fontWeight(this.current === item.page ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.current === item.page ? C.selectionInk : C.textSecondary)
            .layoutWeight(1)
          if (item.page === Page.Upgrades && this.upgradeCount > 0) {
            Text(this.upgradeCount.toString())
              .fontSize(F.caption2)
              .fontWeight(FontWeight.Bold)
              .fontColor(C.statusWarning)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor(C.statusWarningSubtle)
              .borderRadius(L.radiusPill)
          } else if (item.page === Page.DesktopApps && this.desktopCount > 0) {
            Text(this.desktopCount.toString())
              .fontSize(F.caption2)
              .fontWeight(FontWeight.Bold)
              .fontColor(C.selectionInk)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor(C.selectionFill)
              .borderRadius(L.radiusPill)
          }
        }
        .width('100%')
        .height(38)
        .padding({ left: L.sm, right: L.sm })
        .borderRadius(L.radiusSm)
        .backgroundColor(this.current === item.page ? C.selectionFill : Color.Transparent)
        .accessibilitySelected(this.current === item.page)
        .focusable(true)
        .onClick(() => { this.current = item.page; })
      }, (item: NavItem) => item.title)
    }.width('100%')
  }

  build() {
    Column({ space: L.xs }) {
      Row({ space: L.sm }) {
        Column() {
          SymbolGlyph($r('sys.symbol.cup_fill'))
            .fontSize(18)
            .fontColor([Color.White])
        }
        .width(34)
        .height(34)
        .justifyContent(FlexAlign.Center)
        .borderRadius(9)
        .linearGradient({ angle: 135, colors: [[C.brandPrimary, 0], [C.ctaBlue, 1]] })

        Column({ space: 1 }) {
          Text('BrewUI').fontSize(18).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text('Harmonybrew').fontSize(F.caption2).fontColor(C.textTertiary)
        }.alignItems(HorizontalAlign.Start)
      }.width('100%').padding({ left: L.xs, top: L.md, bottom: L.md })

      this.NavGroup('软件包', 'packages')
      this.NavGroup('系统与运维', 'system')

      Blank()

      Row({ space: 6 }) {
        Circle({ width: 7, height: 7 })
          .fill(this.hostConnected ? C.statusSuccess : C.statusWarning)
        Text(this.hostConnected ? '执行端已连接' : '执行端未连接')
          .fontSize(F.caption)
          .fontColor(C.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .padding({ left: L.sm, right: L.sm, top: L.xs, bottom: L.xs })
      .backgroundColor(C.surfaceRecessed)
      .borderRadius(L.radiusSm)
    }
    .width(L.sidebarWidth)
    .height('100%')
    .padding(L.md)
    .backgroundColor(C.surfaceElevated)
    .border({ width: { right: 1 }, color: C.borderSeparator })
  }
}

function outputColor(line: string): ResourceColor {
  if (/^(✕|Error:|error:)/.test(line)) return C.codeError;
  if (/^(Warning:|警告)/.test(line)) return C.statusWarning;
  if (line.startsWith('✓')) return C.statusSuccess;
  if (/^(\$|==>|→)/.test(line)) return C.codeCommand;
  return C.codeDefault;
}

@Component
export struct ConsolePanel {
  @Prop @Watch('updateTranscript') consoleText: string = '';
  @Prop @Watch('updatePhase') phase: string = '';
  @Prop label: string = '';
  @Prop history: ConsoleEntry[] = [];
  onCancel: () => void = () => {};
  @State expanded: boolean = false;
  @State follow: boolean = true;
  @State paused: boolean = false;
  @State transcript: string = '';
  @State cleared: string = '';
  @State copyLabel: string = '复制';
  @State selectedHistoryId: number = -1;
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void { this.updateTranscript(); }

  private updatePhase(): void {
    if (this.phase === 'running') {
      this.expanded = true;
      this.selectedHistoryId = -1;
    }
  }

  private updateTranscript(): void {
    if (!this.paused) {
      this.transcript = this.consoleText === this.cleared ? '' : this.consoleText;
      this.copyLabel = '复制';
    }
  }

  private displayedText(): string {
    if (this.selectedHistoryId >= 0) {
      const entry = this.history.find((item: ConsoleEntry) => item.id === this.selectedHistoryId);
      if (entry) return entry.text;
    }
    return this.transcript;
  }

  private status(): string {
    switch (this.phase) {
      case 'running': return '正在运行';
      case 'done': return '已完成';
      case 'failed': return '执行失败';
      case 'cancelled': return '已取消';
      default: return '就绪';
    }
  }

  private statusDotColor(): ResourceColor {
    if (this.phase === 'failed') return C.statusError;
    if (this.phase === 'running') return C.brandPrimary;
    if (this.phase === 'done') return C.statusSuccess;
    return C.textTertiary;
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Button({ type: ButtonType.Normal }) {
          Row({ space: 6 }) {
            SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_up'))
              .fontSize(13).fontColor([C.textSecondary])
            Text('控制台').fontSize(F.body).fontWeight(FontWeight.Medium).fontColor(C.textPrimary)
          }
        }
        .height(30)
        .padding({ left: L.sm, right: L.sm })
        .backgroundColor(Color.Transparent)
        .onClick(() => { this.expanded = !this.expanded; })

        Row({ space: 5 }) {
          Circle({ width: 6, height: 6 }).fill(this.statusDotColor())
          Text(this.status()).fontSize(F.caption).fontWeight(FontWeight.Medium).fontColor(C.textSecondary)
        }
        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
        .backgroundColor(C.surfaceRecessed)
        .borderRadius(L.radiusPill)

        Text(this.label).fontSize(F.caption).fontColor(C.textTertiary).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)

        if (this.phase === 'running') {
          Button('取消任务', { type: ButtonType.Normal }).consoleTool()
            .fontColor(C.statusError).backgroundColor(C.statusErrorSubtle).onClick(() => { this.onCancel(); })
        }
        if (this.expanded) {
          if (this.history.length > 1) {
            Button(this.selectedHistoryId >= 0 ? '返回实时' : '历史 (' + this.history.length + ')', { type: ButtonType.Normal })
              .consoleTool()
              .fontColor(this.selectedHistoryId >= 0 ? C.ctaBlue : C.textSecondary)
              .onClick(() => {
                if (this.selectedHistoryId >= 0) {
                  this.selectedHistoryId = -1;
                } else if (this.history.length > 0) {
                  const nextIndex = this.history.length > 1 ? this.history.length - 2 : 0;
                  this.selectedHistoryId = this.history[nextIndex].id;
                }
              })
          }
          Button(this.copyLabel, { type: ButtonType.Normal }).consoleTool()
            .enabled(this.displayedText().length > 0).onClick(() => {
              copyText(this.displayedText()).then(() => { this.copyLabel = '已复制'; })
                .catch(() => { this.copyLabel = '复制失败'; });
            })
          Button('清空', { type: ButtonType.Normal }).consoleTool()
            .enabled(this.displayedText().length > 0)
            .onClick(() => {
              this.selectedHistoryId = -1;
              this.cleared = this.consoleText;
              this.transcript = '';
            })
          Button(this.paused ? '继续显示' : '暂停显示', { type: ButtonType.Normal }).consoleTool()
            .onClick(() => { this.paused = !this.paused; this.updateTranscript(); })
          Button(this.follow ? '自动滚动 ✓' : '自动滚动', { type: ButtonType.Normal }).consoleTool()
            .onClick(() => {
              this.follow = !this.follow;
              if (this.follow) this.scroller.scrollEdge(Edge.Bottom);
            })
        }
      }.width('100%').height(42).padding({ left: L.xs, right: L.sm })

      if (this.expanded) {
        if (this.history.length > 1 && this.selectedHistoryId >= 0) {
          Scroll() {
            Row({ space: L.xs }) {
              ForEach(this.history.slice().reverse(), (entry: ConsoleEntry) => {
                Button(entry.label + ' · ' + entry.timestamp, { type: ButtonType.Normal })
                  .height(24).fontSize(F.caption2).borderRadius(L.radiusSm)
                  .padding({ left: L.sm, right: L.sm })
                  .fontColor(this.selectedHistoryId === entry.id ? Color.White : C.textSecondary)
                  .backgroundColor(this.selectedHistoryId === entry.id ? C.ctaBlue : C.surfaceRecessed)
                  .onClick(() => { this.selectedHistoryId = entry.id; })
              }, (entry: ConsoleEntry) => String(entry.id))
            }.padding({ left: L.md, right: L.md, top: L.xs, bottom: L.xs })
          }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
          .width('100%').backgroundColor(C.surfaceElevated)
          .border({ width: { top: 1 }, color: C.borderSeparator })
        }

        Scroll(this.scroller) {
          Column({ space: 3 }) {
            if (this.displayedText().length === 0) {
              Text('暂无输出').fontSize(F.code).fontColor(C.textTertiary)
            } else {
              ForEach(this.displayedText().trimEnd().split('\n').slice(-300), (line: string) => {
                Text(line).fontSize(F.code).fontFamily('monospace').fontColor(outputColor(line))
                  .width('100%').copyOption(CopyOptions.LocalDevice)
              }, (line: string, index: number) => index + ':' + line)
            }
          }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
          .onAreaChange(() => { if (this.follow) this.scroller.scrollEdge(Edge.Bottom); })
        }.width('100%').height(172).align(Alignment.TopStart).backgroundColor(C.terminal)
      }
    }
    .width('100%')
    .backgroundColor(C.surface)
    .border({ width: 1, color: C.borderDefault, radius: L.radiusMd })
    .clip(true)
  }
}

@Extend(Button)
function consoleTool() {
  .fontSize(F.caption).fontColor(C.textSecondary).height(26).borderRadius(L.radiusSm)
  .backgroundColor(C.surfaceRecessed).padding({ left: 8, right: 8 })
}
