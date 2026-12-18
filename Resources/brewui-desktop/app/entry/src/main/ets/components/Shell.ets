import pasteboard from '@ohos.pasteboard';
import fileIo from '@ohos.file.fs';
import common from '@ohos.app.ability.common';
import { C, L, F } from '../theme/Tokens';
import { CONSOLE_STORAGE, saveConsoleExpanded } from '../theme/Appearance';
import { T } from '../data/I18n';

export enum Page { Installed, Upgrades, DesktopApps, Discover, Services, Doctor, Configuration }

interface NavItem { page: Page; title: string; symbol: Resource; group: string; }

const NAV_ITEMS: NavItem[] = [
  { page: Page.Installed, title: T('已安装'), symbol: $r('sys.symbol.archivebox'), group: 'packages' },
  { page: Page.Upgrades, title: T('升级'), symbol: $r('sys.symbol.arrow_up_circle'), group: 'packages' },
  { page: Page.Discover, title: T('发现'), symbol: $r('sys.symbol.magnifyingglass'), group: 'packages' },
  { page: Page.DesktopApps, title: T('桌面应用'), symbol: $r('sys.symbol.grid'), group: 'packages' },
  { page: Page.Services, title: T('服务'), symbol: $r('sys.symbol.bolt_circle'), group: 'system' },
  { page: Page.Doctor, title: T('Doctor 诊断'), symbol: $r('sys.symbol.checkmark_shield'), group: 'system' },
  { page: Page.Configuration, title: T('配置'), symbol: $r('sys.symbol.slider_horizontal_2_square'), group: 'system' },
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
        .accessibilityText(item.title)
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

      this.NavGroup(T('软件包'), 'packages')
      this.NavGroup(T('系统与运维'), 'system')

      Blank()

      Row({ space: 6 }) {
        Circle({ width: 7, height: 7 })
          .fill(this.hostConnected ? C.statusSuccess : C.statusWarning)
        Text(this.hostConnected ? T('执行端已连接') : T('执行端未连接'))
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

export interface AnsiSpan {
  text: string;
  color: ResourceColor;
  bold: boolean;
}

function normalizeTerminalLine(raw: string): string {
  let line = raw;
  if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
  const cr = line.lastIndexOf('\r');
  if (cr >= 0) {
    const tail = line.substring(cr + 1);
    line = tail.length > 0 ? tail : line.substring(0, cr);
  }
  return line;
}

function basicAnsiColor(code: number): ResourceColor | undefined {
  switch (code) {
    case 30: return '#4E5A6B';
    case 31: return '#FF6B6B';
    case 32: return '#5FD068';
    case 33: return '#FFD166';
    case 34: return '#6CB6FF';
    case 35: return '#D183E8';
    case 36: return '#56D4DD';
    case 37: return '#E5E9F0';
    case 90: return '#7C8798';
    case 91: return '#FF8E8E';
    case 92: return '#8BE28E';
    case 93: return '#FFE08A';
    case 94: return '#8CC8FF';
    case 95: return '#E0A3F0';
    case 96: return '#7FE3E8';
    case 97: return '#FFFFFF';
    default: return undefined;
  }
}

function color256(index: number): ResourceColor {
  const basic = basicAnsiColor(index < 8 ? 30 + index : 82 + index);
  if (index >= 0 && index < 16 && basic !== undefined) return basic;
  if (index >= 16 && index <= 231) {
    const value = index - 16;
    const r = Math.floor(value / 36);
    const g = Math.floor((value % 36) / 6);
    const b = value % 6;
    const channel = (c: number): number => c === 0 ? 0 : 55 + c * 40;
    return '#' + channel(r).toString(16).padStart(2, '0') +
      channel(g).toString(16).padStart(2, '0') + channel(b).toString(16).padStart(2, '0');
  }
  const grey = index > 231 ? Math.min(255, 8 + (index - 232) * 10) : 8;
  const hex = grey.toString(16).padStart(2, '0');
  return '#' + hex + hex + hex;
}

function parseAnsiSpans(raw: string): AnsiSpan[] {
  const line = normalizeTerminalLine(raw);
  const fallback = outputColor(line);
  let color: ResourceColor = fallback;
  let bold = false;
  let current = '';
  const spans: AnsiSpan[] = [];
  const flush = (): void => {
    if (current.length > 0) {
      spans.push({ text: current, color: color, bold: bold });
      current = '';
    }
  };
  let index = 0;
  while (index < line.length) {
    if (line.charCodeAt(index) === 27 && line.charAt(index + 1) === '[') {
      let end = index + 2;
      while (end < line.length) {
        const code = line.charCodeAt(end);
        if (code >= 64 && code <= 126) break;
        end++;
      }
      if (end < line.length) {
        const params = line.substring(index + 2, end);
        const command = line.charAt(end);
        if (command === 'm') {
          flush();
          const parts = params.length === 0 ? ['0'] : params.split(';');
          let partIndex = 0;
          while (partIndex < parts.length) {
            const value = parts[partIndex].length === 0 ? 0 : Number(parts[partIndex]);
            if (value === 0) {
              color = fallback;
              bold = false;
            } else if (value === 1) {
              bold = true;
            } else if (value === 22) {
              bold = false;
            } else if (value === 39) {
              color = fallback;
            } else if (value === 38 || value === 48) {
              const next = partIndex + 1 < parts.length ? Number(parts[partIndex + 1]) : -1;
              if (next === 5 && partIndex + 2 < parts.length) {
                const palette = Number(parts[partIndex + 2]);
                if (value === 38 && Number.isFinite(palette)) color = color256(palette);
                partIndex += 2;
              } else if (next === 2 && partIndex + 4 < parts.length) {
                if (value === 38) {
                  const r = Number(parts[partIndex + 2]);
                  const g = Number(parts[partIndex + 3]);
                  const b = Number(parts[partIndex + 4]);
                  if (Number.isFinite(r) && Number.isFinite(g) && Number.isFinite(b)) {
                    color = '#' + Math.max(0, Math.min(255, r)).toString(16).padStart(2, '0') +
                      Math.max(0, Math.min(255, g)).toString(16).padStart(2, '0') +
                      Math.max(0, Math.min(255, b)).toString(16).padStart(2, '0');
                  }
                }
                partIndex += 4;
              }
            } else {
              const mapped = basicAnsiColor(value);
              if (mapped !== undefined) color = mapped;
            }
            partIndex++;
          }
        }
        index = end + 1;
        continue;
      }
    }
    current += line.charAt(index);
    index++;
  }
  flush();
  if (spans.length === 0) spans.push({ text: line, color: fallback, bold: false });
  return spans;
}

@Component
export struct ConsolePanel {
  @Prop @Watch('updateTranscript') consoleText: string = '';
  @Prop @Watch('updatePhase') phase: string = '';
  @Prop label: string = '';
  @Prop history: ConsoleEntry[] = [];
  onCancel: () => void = () => {};
  onClearHistory: () => void = () => {};
  onDismissHistory: (id: number) => void = () => {};
  @StorageLink(CONSOLE_STORAGE) expanded: boolean = false;
  @State follow: boolean = true;
  @State paused: boolean = false;
  @State transcript: string = '';
  @State cleared: string = '';
  @State copyLabel: string = T('复制');
  @State selectedHistoryId: number = -1;
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void { this.updateTranscript(); }

  private updatePhase(): void {
    if (this.phase === 'running') {
      this.setExpanded(true);
      this.selectedHistoryId = -1;
    }
  }

  private setExpanded(value: boolean): void {
    this.expanded = value;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      void saveConsoleExpanded(context, value);
    } catch (error) { /* Persistence is best-effort. */ }
  }

  private updateTranscript(): void {
    if (!this.paused) {
      this.transcript = this.consoleText === this.cleared ? '' : this.consoleText;
      this.copyLabel = T('复制');
    }
  }

  private selectedEntry(): ConsoleEntry | undefined {
    if (this.selectedHistoryId < 0) return undefined;
    return this.history.find((item: ConsoleEntry) => item.id === this.selectedHistoryId);
  }

  private currentPhase(): string {
    const entry = this.selectedEntry();
    return entry !== undefined ? entry.phase : this.phase;
  }

  private displayedText(): string {
    const entry = this.selectedEntry();
    if (entry !== undefined) return entry.text;
    return this.transcript;
  }

  private displayedLines(): string[] {
    const text = this.displayedText();
    if (text.length === 0) return [];
    const lines = text.replace(/\r\n/g, '\n').trimEnd().split('\n');
    return lines.map((line: string) => normalizeTerminalLine(line)).slice(-600);
  }

  private completedCount(): number {
    return this.history.filter((entry: ConsoleEntry) => entry.phase !== 'running').length;
  }

  private selectedCanDismiss(): boolean {
    const entry = this.selectedEntry();
    return this.selectedHistoryId >= 0 && entry !== undefined && entry.phase !== 'running';
  }

  private saveLog(): void {
    const text = this.displayedText();
    if (text.length === 0) return;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const path = context.filesDir + '/brewui-console-' + Date.now() + '.log';
      const file = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, text.replace(/\u001b\[[0-9;?]*[ -\/]*[@-~]/g, ''));
      } finally {
        fileIo.closeSync(file);
      }
      this.getUIContext().getPromptAction().showToast({ message: T('日志已保存：') + path });
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({ message: T('保存日志失败：') + (error as Error).message });
    }
  }

  private status(): string {
    switch (this.currentPhase()) {
      case 'running': return T('正在运行');
      case 'done': return T('已完成');
      case 'failed': return T('执行失败');
      case 'cancelled': return T('已取消');
      default: return T('就绪');
    }
  }

  private statusDotColor(): ResourceColor {
    const current = this.currentPhase();
    if (current === 'failed') return C.statusError;
    if (current === 'running') return C.brandPrimary;
    if (current === 'done') return C.statusSuccess;
    return C.textTertiary;
  }

  @Builder
  ConsoleLine(rawLine: string) {
    Text() {
      ForEach(parseAnsiSpans(rawLine), (span: AnsiSpan, index: number) => {
        Span(span.text).fontColor(span.color)
          .fontWeight(span.bold ? FontWeight.Bold : FontWeight.Normal)
      }, (span: AnsiSpan, index: number) => index + ':' + span.text)
    }
    .fontSize(F.code).fontFamily('monospace').width('100%')
    .copyOption(CopyOptions.LocalDevice)
    .accessibilityText(rawLine)
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Button({ type: ButtonType.Normal }) {
          Row({ space: 6 }) {
            SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_up'))
              .fontSize(13).fontColor([C.textSecondary])
            Text(T('控制台')).fontSize(F.body).fontWeight(FontWeight.Medium).fontColor(C.textPrimary)
          }
        }
        .height(30)
        .padding({ left: L.sm, right: L.sm })
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.expanded ? T('收起控制台') : T('展开控制台'))
        .onClick(() => { this.setExpanded(!this.expanded); })

        Row({ space: 5 }) {
          Circle({ width: 6, height: 6 }).fill(this.statusDotColor())
          Text(this.status()).fontSize(F.caption).fontWeight(FontWeight.Medium).fontColor(C.textSecondary)
        }
        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
        .backgroundColor(C.surfaceRecessed)
        .borderRadius(L.radiusPill)
        .accessibilityText(T('控制台状态：') + this.status())

        Text(this.label).fontSize(F.caption).fontColor(C.textTertiary).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)

        if (this.phase === 'running' || this.currentPhase() === 'running') {
          Button(T('取消任务'), { type: ButtonType.Normal }).consoleTool()
            .fontColor(C.statusError).backgroundColor(C.statusErrorSubtle)
            .accessibilityText(T('取消当前任务'))
            .onClick(() => { this.onCancel(); })
        }
        if (this.expanded) {
          if (this.history.length > 0 && this.selectedHistoryId >= 0) {
            Button(T('返回实时'), { type: ButtonType.Normal }).consoleTool()
              .fontColor(C.ctaBlue)
              .onClick(() => { this.selectedHistoryId = -1; })
          }
          if (this.selectedCanDismiss()) {
            Button(T('移除任务'), { type: ButtonType.Normal }).consoleTool()
              .onClick(() => {
                this.onDismissHistory(this.selectedHistoryId);
                this.selectedHistoryId = -1;
              })
          }
          Button(this.copyLabel, { type: ButtonType.Normal }).consoleTool()
            .enabled(this.displayedText().length > 0).onClick(() => {
              copyText(this.displayedText()).then(() => { this.copyLabel = T('已复制'); })
                .catch(() => { this.copyLabel = T('复制失败'); });
            })
          Button(T('保存日志'), { type: ButtonType.Normal }).consoleTool()
            .enabled(this.displayedText().length > 0).onClick(() => { this.saveLog(); })
          Button(T('清空'), { type: ButtonType.Normal }).consoleTool()
            .enabled(this.displayedText().length > 0)
            .onClick(() => {
              this.selectedHistoryId = -1;
              this.cleared = this.consoleText;
              this.transcript = '';
            })
          if (this.completedCount() > 0) {
            Button(T('清空已完成'), { type: ButtonType.Normal }).consoleTool()
              .onClick(() => {
                this.selectedHistoryId = -1;
                this.onClearHistory();
              })
          }
          Button(this.paused ? T('继续显示') : T('暂停显示'), { type: ButtonType.Normal }).consoleTool()
            .onClick(() => { this.paused = !this.paused; this.updateTranscript(); })
          Button(this.follow ? T('自动滚动 ✓') : T('自动滚动'), { type: ButtonType.Normal }).consoleTool()
            .onClick(() => {
              this.follow = !this.follow;
              if (this.follow) this.scroller.scrollEdge(Edge.Bottom);
            })
        }
      }.width('100%').height(42).padding({ left: L.xs, right: L.sm })

      if (this.expanded) {
        if (this.history.length > 0) {
          Scroll() {
            Row({ space: L.xs }) {
              ForEach(this.history.slice().reverse(), (entry: ConsoleEntry) => {
                Button((entry.phase === 'running' ? '● ' : entry.phase === 'failed' ? '✕ ' : '') +
                  entry.label + ' · ' + entry.timestamp, { type: ButtonType.Normal })
                  .height(24).fontSize(F.caption2).borderRadius(L.radiusSm)
                  .padding({ left: L.sm, right: L.sm })
                  .fontColor(this.selectedHistoryId === entry.id ? Color.White : C.textSecondary)
                  .backgroundColor(this.selectedHistoryId === entry.id ? C.ctaBlue : C.surfaceRecessed)
                  .accessibilityText(T('查看任务：') + entry.label + T('，状态：') + entry.phase)
                  .onClick(() => { this.selectedHistoryId = entry.id; })
              }, (entry: ConsoleEntry) => String(entry.id))
            }.padding({ left: L.md, right: L.md, top: L.xs, bottom: L.xs })
          }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
          .width('100%').backgroundColor(C.surfaceElevated)
          .border({ width: { top: 1 }, color: C.borderSeparator })
        }

        Scroll(this.scroller) {
          Column({ space: 3 }) {
            if (this.displayedLines().length === 0) {
              Text(T('暂无输出')).fontSize(F.code).fontColor(C.textTertiary)
            } else {
              ForEach(this.displayedLines(), (line: string, index: number) => {
                this.ConsoleLine(line)
              }, (line: string, index: number) => index + ':' + line)
            }
          }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
          .onAreaChange(() => { if (this.follow) this.scroller.scrollEdge(Edge.Bottom); })
        }.width('100%').height(172).align(Alignment.TopStart).backgroundColor(C.terminal)
        .accessibilityText(T('控制台输出'))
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
