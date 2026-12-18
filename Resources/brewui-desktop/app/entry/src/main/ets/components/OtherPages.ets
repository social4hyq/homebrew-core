// Services / Doctor / Configuration
import { C, L, F } from '../theme/Tokens';
import common from '@ohos.app.ability.common';
import {
  DoctorResult, DoctorFinding, ConfigItem, CleanupReport, CleanupRemoval,
  parseCleanupReport, cleanupReportIsEmpty,
} from '../data/BrewRunner';
import {
  BrewService, BrewServiceInfo, BrewServiceLog, BrewEnvData,
  queryServiceInfo, queryServiceLog, loadBrewEnv, saveBrewEnv,
  startJob, waitForJob, BrewJobStatus,
} from '../data/BrewHost';
import { copyText } from './Shell';
import { Appearance } from '../theme/Appearance';
import { CommandCard, DetailLine, Segments, StatusPill } from './PageChrome';
import { T } from '../data/I18n';

function serviceStatus(status: string): string {
  if (status === 'started') return T('运行中');
  if (status === 'disabled') return T('已禁用');
  if (status === 'error') return T('异常');
  if (status === 'not-found') return T('服务定义丢失');
  if (status === 'stopped') return T('已停止');
  return T('未启动');
}

function isSelfService(name: string): boolean {
  return name === 'brewui-desktop' || name === 'harbor-desktop';
}

function isSystemRestricted(info: BrewServiceInfo | null): boolean {
  return info !== null && info.controllable === 'false';
}

// ============ Services 页 ============
@Component
export struct ServicesPage {
  @Prop services: BrewService[] = [];
  @Prop loaded: boolean = false;
  @Prop error: string = '';
  @Prop actionError: string = '';
  @Prop widthAvailable: number = 0;
  @Prop taskRunning: boolean = false;
  onRefresh: () => void = () => {};
  onServiceAction: (action: string, name: string) => void = () => {};
  onCleanupServices: () => void = () => {};
  @State selected: string = '';
  @State filter: string = T('全部');
  @State showDetails: boolean = false;
  @State serviceInfo: BrewServiceInfo | null = null;
  @State serviceLog: BrewServiceLog | null = null;
  @State detailLoading: boolean = false;
  @State logCopyLabel: string = T('复制日志');
  private loadedDetailFor: string = '';
  private serviceScroller: ListScroller = new ListScroller();

  private moveService(step: number): void {
    const services = this.visibleServices();
    if (services.length === 0) return;
    const activeName = this.active()?.name;
    const current = services.findIndex((service: BrewService) => service.name === activeName);
    let next = current + step;
    if (next < 0) next = 0;
    if (next >= services.length) next = services.length - 1;
    this.selected = services[next].name;
    this.showDetails = true;
    this.loadedDetailFor = '';
    this.serviceScroller.scrollToIndex(next, false, ScrollAlign.AUTO);
  }

  private visibleServices(): BrewService[] {
    if (this.filter === T('全部')) return this.services;
    return this.services.filter((service: BrewService) => this.filter === T('运行中') ?
      service.status === 'started' : service.status !== 'started');
  }

  private active(): BrewService | undefined {
    const services = this.visibleServices();
    const match = services.find((item: BrewService) => item.name === this.selected) ?? services[0];
    if (match && match.name !== this.loadedDetailFor) {
      this.loadedDetailFor = match.name;
      void this.loadDetails(match.name);
    }
    return match;
  }

  private async loadDetails(name: string): Promise<void> {
    this.detailLoading = true;
    this.logCopyLabel = T('复制日志');
    try {
      const info = await queryServiceInfo(name);
      const log = await queryServiceLog(name);
      if (this.loadedDetailFor === name) {
        this.serviceInfo = info;
        this.serviceLog = log;
      }
    } catch (error) {
      if (this.loadedDetailFor === name) {
        this.serviceInfo = null;
        this.serviceLog = null;
      }
    } finally {
      if (this.loadedDetailFor === name) this.detailLoading = false;
    }
  }

  @Builder
  ServiceList() {
    Column({ space: L.md }) {
      CommandCard({ command: 'brew-services list --json' })
      Segments({ labels: [T('全部'), T('运行中'), T('已停止')], selected: this.filter })
      if (!this.loaded || this.error || this.visibleServices().length === 0) {
        Text(!this.loaded ? T('正在查询服务…') :
          this.error || (this.services.length === 0 ? T('没有可显示的服务') : T('此筛选下没有服务')))
          .fontSize(F.body).fontColor(C.textSecondary).padding({ top: L.md })
      }
      List({ space: 4, scroller: this.serviceScroller }) {
        ForEach(this.visibleServices(), (service: BrewService) => {
          ListItem() {
            Row({ space: L.sm }) {
              Column({ space: 4 }) {
                Text(service.name).fontSize(F.body).fontWeight(FontWeight.Bold)
                  .fontColor(this.active()?.name === service.name ? C.selectionInk : C.textPrimary)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                Row({ space: 6 }) {
                  Circle({ width: 6, height: 6 })
                    .fill(service.status === 'started' ? C.statusSuccess :
                      service.status === 'error' ? C.statusError : C.textTertiary)
                  Text(serviceStatus(service.status)).fontSize(F.caption).fontColor(C.textSecondary)
                  if (service.pid > 0) {
                    Text('PID ' + service.pid).fontSize(F.caption2).fontFamily('monospace').fontColor(C.textTertiary)
                  }
                }
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([C.textTertiary])
            }.width('100%').padding(L.md).borderRadius(L.radiusMd)
            .backgroundColor(this.active()?.name === service.name ? C.selectionFill : Color.Transparent)
            .accessibilityText(service.name + T('，状态：') + serviceStatus(service.status))
            .focusable(true).onClick(() => {
              this.selected = service.name;
              this.showDetails = true;
              this.loadedDetailFor = service.name;
              void this.loadDetails(service.name);
            })
          }
        }, (service: BrewService) => service.name)
      }.width('100%').layoutWeight(1)
        .keyboardShortcut(FunctionKey.DPAD_UP, [], () => { this.moveService(-1); })
        .keyboardShortcut(FunctionKey.DPAD_DOWN, [], () => { this.moveService(1); })
    }.width('100%').height('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
  }

  @Builder
  ServiceDetails() {
    Scroll() {
      Column({ space: L.md }) {
        if (this.widthAvailable < 710) {
          Button(T('‹ 返回服务'), { type: ButtonType.Normal }).fontSize(F.callout).fontColor(C.textLink)
            .backgroundColor(Color.Transparent).height(28).onClick(() => { this.showDetails = false; })
        }
        if (this.active()) {
          Row({ space: L.md }) {
            Column() {
              SymbolGlyph($r('sys.symbol.bolt_circle')).fontSize(20).fontColor([C.selectionInk])
            }.width(44).height(44).justifyContent(FlexAlign.Center)
              .backgroundColor(C.selectionFill).borderRadius(L.radiusMd)
            Column({ space: 4 }) {
              Text(this.active()!.name).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
              Row({ space: L.sm }) {
                StatusPill({
                  label: serviceStatus(this.active()!.status),
                  fg: this.active()!.status === 'started' ? C.statusSuccess :
                    this.active()!.status === 'error' ? C.statusError : C.textSecondary,
                  bg: this.active()!.status === 'started' ? C.statusSuccessSubtle :
                    this.active()!.status === 'error' ? C.statusErrorSubtle : C.surfaceRecessed
                })
                if (this.serviceInfo?.type) {
                  StatusPill({ label: this.serviceInfo.type, fg: C.textSecondary, bg: C.surfaceRecessed })
                }
              }
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          }.width('100%')

          if (this.actionError.length > 0) {
            Text(this.actionError).fontSize(F.callout).fontColor(C.statusError).width('100%')
              .padding(L.sm).backgroundColor(C.statusErrorSubtle).borderRadius(L.radiusSm)
          }

          if (isSelfService(this.active()!.name)) {
            Text(T('BrewUI 与 Harbor 宿主服务由终端托管，请在终端使用 brew-services 管理。'))
              .fontSize(F.callout).fontColor(C.textSecondary).width('100%').padding(L.sm)
              .backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
          } else if (isSystemRestricted(this.serviceInfo)) {
            Text(T('仅当前用户拥有的用户级服务可在此管理；系统或其他用户的服务保持只读。'))
              .fontSize(F.callout).fontColor(C.statusWarning).width('100%').padding(L.sm)
              .backgroundColor(C.statusWarningSubtle).borderRadius(L.radiusSm)
          } else {
            Row({ space: L.sm }) {
              if (this.active()!.status !== 'started') {
                Button(T('启动服务'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                  .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
                  .enabled(!this.taskRunning)
                  .accessibilityText(T('启动服务') + ' ' + this.active()!.name)
                  .onClick(() => { this.onServiceAction('start', this.active()!.name); })
              } else {
                Button(T('停止'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                  .fontSize(F.callout).fontColor(C.statusError).backgroundColor(C.statusErrorSubtle)
                  .enabled(!this.taskRunning)
                  .accessibilityText(T('停止') + ' ' + this.active()!.name)
                  .onClick(() => { this.onServiceAction('stop', this.active()!.name); })
              }
              Button(T('重启'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.brandTint)
                .enabled(!this.taskRunning)
                .accessibilityText(T('重启') + ' ' + this.active()!.name)
                .onClick(() => { this.onServiceAction('restart', this.active()!.name); })
              Button(T('刷新日志'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.textSecondary).backgroundColor(C.surfaceRecessed)
                .enabled(!this.detailLoading).onClick(() => { void this.loadDetails(this.active()!.name); })
            }.width('100%')
          }

          Column({ space: L.xs }) {
            Text(T('服务详情')).fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            DetailLine({ label: T('进程 ID'), value: this.active()!.pid > 0 ? String(this.active()!.pid) : '—' })
            DetailLine({ label: T('运行状态'), value: this.serviceInfo?.status || serviceStatus(this.active()!.status) })
            DetailLine({ label: T('重启次数'), value: this.serviceInfo?.restarts || '—' })
            DetailLine({ label: T('开机/自启'), value: this.serviceInfo?.enabled || '—' })
            DetailLine({ label: T('启动命令'), value: this.serviceInfo?.command || '—' })
            DetailLine({ label: T('Unit 文件'), value: this.serviceInfo?.unit || '—' })
            DetailLine({ label: T('日志文件'), value: this.serviceInfo?.log || '—' })
            if (this.serviceInfo?.env) {
              DetailLine({ label: T('环境变量'), value: this.serviceInfo.env })
            }
          }.width('100%').padding(L.md).backgroundColor(C.surface)
          .border({ width: 1, color: C.borderSeparator, radius: L.radiusMd }).alignItems(HorizontalAlign.Start)

          Column({ space: L.xs }) {
            Row({ space: L.sm }) {
              Text(T('运行日志')).fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary).layoutWeight(1)
              Button(this.logCopyLabel, { type: ButtonType.Normal }).height(26).borderRadius(L.radiusSm)
                .fontSize(F.caption).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
                .enabled((this.serviceLog?.content ?? '').length > 0)
                .accessibilityText(this.logCopyLabel + ' ' + this.active()!.name)
                .onClick(() => {
                  copyText(this.serviceLog?.content ?? '').then(() => { this.logCopyLabel = T('已复制'); })
                    .catch(() => { this.logCopyLabel = T('复制失败'); });
                })
            }.width('100%')
            Scroll() {
              Text(this.detailLoading ? T('正在加载日志…') : (this.serviceLog?.content?.trim() || T('暂无日志输出')))
                .fontSize(F.codeSmall).fontFamily('monospace').fontColor(C.codeDefault)
                .width('100%').copyOption(CopyOptions.LocalDevice)
            }.width('100%').height(160).padding(L.md).align(Alignment.TopStart)
            .backgroundColor(C.terminal).borderRadius(L.radiusMd)
          }.width('100%').alignItems(HorizontalAlign.Start)
        } else {
          Column({ space: L.sm }) {
            SymbolGlyph($r('sys.symbol.bolt_circle')).fontSize(32).fontColor([C.textTertiary])
            Text(T('选择一个服务以查看详情与日志')).fontSize(F.body).fontColor(C.textSecondary)
          }.width('100%').padding({ top: L.xxl }).justifyContent(FlexAlign.Center)
        }
      }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').backgroundColor(C.surfaceElevated).align(Alignment.TopStart)
  }

  build() {
    Column({ space: 0 }) {
      Row({ space: L.sm }) {
        Column({ space: 2 }) {
          Text(T('服务')).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(this.loaded ? this.services.filter((s: BrewService) => s.status === 'started').length + T(' 个服务正在运行') :
            T('查看并管理 brew-services 后台服务')).fontSize(F.caption).fontColor(C.textSecondary)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Button(T('清理失效服务'), { type: ButtonType.Normal }).fontSize(F.callout).fontColor(C.textSecondary)
          .backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm).height(30).padding({ left: L.md, right: L.md })
          .enabled(!this.taskRunning).onClick(() => { this.onCleanupServices(); })
        Button(T('刷新'), { type: ButtonType.Normal }).fontSize(F.callout).fontColor(C.textLink)
          .backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm).height(30).padding({ left: L.md, right: L.md })
          .enabled(this.loaded).onClick(() => { this.onRefresh(); })
      }.width('100%').padding({ left: L.lg, right: L.lg, top: L.md, bottom: L.md })
       .backgroundColor(C.surface).border({ width: { bottom: 1 }, color: C.borderSeparator })
      Row({ space: 0 }) {
        if (this.widthAvailable >= 710 || !this.showDetails) {
          Column() { this.ServiceList() }.layoutWeight(1).height('100%')
        }
        if (this.widthAvailable >= 710 || this.showDetails) {
          Column() { this.ServiceDetails() }.layoutWeight(1.15).height('100%')
            .border({ width: { left: this.widthAvailable >= 710 ? 1 : 0 }, color: C.borderSeparator })
        }
      }.width('100%').layoutWeight(1)
    }.width('100%').height('100%').backgroundColor(C.surface)
    .border({ width: 1, color: C.borderDefault, radius: L.radiusLg }).clip(true)
    .keyboardShortcut('r', [ModifierKey.CTRL], () => { this.onRefresh(); })
  }
}

// ============ Doctor 页（实时 brew doctor --json）============
function tierLabel(tier: number): string {
  if (tier === 4) return T('不支持');
  return tier >= 3 ? T('严重') : tier === 2 ? T('警告') : T('提示');
}
function tierColor(tier: number): ResourceColor {
  if (tier === 4 || tier >= 3) return C.statusError;
  return tier === 2 ? C.statusWarning : C.statusInfo;
}
function tierBackground(tier: number): ResourceColor {
  if (tier === 4 || tier >= 3) return C.statusErrorSubtle;
  return tier === 2 ? C.statusWarningSubtle : C.brandTint;
}
function packageNameValid(name: string): boolean {
  return /^[A-Za-z0-9][A-Za-z0-9+_.@-]*(?:\/[A-Za-z0-9][A-Za-z0-9+_.@-]*){0,2}$/.test(name);
}
function doctorFixArguments(command: string): string[] | undefined {
  const trimmed = command.trim();
  if (!trimmed.startsWith('brew ')) return undefined;
  const parts = trimmed.split(/\s+/).slice(1);
  if (parts.length === 2 && (parts[0] === 'link' || parts[0] === 'unlink') && packageNameValid(parts[1])) {
    return parts;
  }
  if (parts.length === 1 && (parts[0] === 'cleanup' || parts[0] === 'update')) return parts;
  if (parts.length === 2 && parts[0] === 'cleanup' && parts[1] === '--prune=all') return parts;
  return undefined;
}

@Component
export struct DoctorPage {
  @Prop result: DoctorResult = { tier: 0, findings: [] };
  @Prop loaded: boolean = false;
  @Prop valid: boolean = false;
  @Prop rawOutput: string = '';
  @Prop compact: boolean = false;
  @Prop widthAvailable: number = 0;
  @Prop taskRunning: boolean = false;
  onRunAgain: () => void = () => {};
  onRunFix: (args: string[]) => Promise<boolean> = (_args: string[]) => Promise.resolve(false);
  @State copyLabel: string = T('复制输出');
  @State selectedFinding: string = '';
  @State detailCopyLabel: string = T('复制详情');
  @State fixingCommand: string = '';
  @State fixError: string = '';

  private findings(): DoctorFinding[] {
    return this.result.findings.slice().sort((a: DoctorFinding, b: DoctorFinding) => b.tier - a.tier);
  }

  private currentFinding(): DoctorFinding | undefined {
    const findings = this.findings();
    return findings.find((finding: DoctorFinding) => finding.text === this.selectedFinding) ?? findings[0];
  }

  private moveFinding(step: number): void {
    const findings = this.findings();
    if (findings.length === 0) return;
    const active = this.currentFinding();
    const current = active ? findings.findIndex((finding: DoctorFinding) => finding.text === active.text) : -1;
    let next = current < 0 ? 0 : current + step;
    if (next < 0) next = 0;
    if (next >= findings.length) next = findings.length - 1;
    this.selectedFinding = findings[next].text;
    this.detailCopyLabel = T('复制详情');
    this.fixError = '';
  }

  private async openLink(url: string): Promise<void> {
    if (!/^https?:\/\//i.test(url)) return;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await context.openLink(url, { appLinkingOnly: false });
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({ message: T('无法打开链接，请复制网址后重试。') });
    }
  }

  private async runFix(finding: DoctorFinding, command: string): Promise<void> {
    const args = doctorFixArguments(command);
    if (!args || this.taskRunning || this.fixingCommand.length > 0) return;
    this.fixingCommand = command;
    this.fixError = '';
    try {
      const ok = await this.onRunFix(args);
      if (!ok) this.fixError = T('修复命令未成功完成，详情见控制台。');
    } catch (error) {
      this.fixError = T('修复失败：') + (error as Error).message;
    } finally {
      this.fixingCommand = '';
    }
  }

  @Builder
  FindingDetails(finding: DoctorFinding) {
    if (finding.remediation.text.length > 0) {
      Column({ space: L.xs }) {
        Text(T('修复建议')).fontSize(F.callout).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
        Text(finding.remediation.text).fontSize(F.body).fontColor(C.textSecondary).width('100%')
          .copyOption(CopyOptions.LocalDevice)
      }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
      .backgroundColor(C.brandTint).borderRadius(L.radiusMd)
    }
    if (finding.remediation.commands.length > 0) {
      Column({ space: L.sm }) {
        Text(T('建议执行的命令')).fontSize(F.callout).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
        ForEach(finding.remediation.commands, (command: string) => {
          Row({ space: L.sm }) {
            Text(command).fontSize(F.codeSmall).fontFamily('monospace').fontColor(C.textPrimary)
              .layoutWeight(1).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
              .copyOption(CopyOptions.LocalDevice)
            Button(T('复制'), { type: ButtonType.Normal }).height(26).borderRadius(L.radiusSm)
              .fontSize(F.caption).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
              .accessibilityText(T('复制') + ' ' + command)
              .onClick(() => { copyText(command); })
            if (doctorFixArguments(command) !== undefined) {
              Button(this.fixingCommand === command ? T('修复中…') : T('运行修复'), { type: ButtonType.Normal })
                .height(26).borderRadius(L.radiusSm).fontSize(F.caption).fontColor(Color.White)
                .backgroundColor(C.ctaBlue)
                .enabled(!this.taskRunning && this.fixingCommand.length === 0)
                .accessibilityText(T('运行修复') + ' ' + command)
                .onClick(() => { void this.runFix(finding, command); })
            }
          }.width('100%').padding(L.sm).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
        }, (command: string) => command)
        if (this.fixError.length > 0) {
          Text(this.fixError).fontSize(F.callout).fontColor(C.statusError).width('100%')
        }
      }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
      .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })
    }
    if (finding.links.length > 0) {
      Column({ space: L.xs }) {
        Text(T('更多信息')).fontSize(F.callout).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
        ForEach(finding.links, (link: string) => {
          Text(link).fontSize(F.callout).fontColor(C.textLink).width('100%')
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .copyOption(CopyOptions.LocalDevice).onClick(() => { void this.openLink(link); })
        }, (link: string) => link)
      }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
      .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })
    }
  }

  @Builder
  SplitFindings() {
    Row({ space: 0 }) {
      List({ space: 4 }) {
        ForEach(this.findings(), (finding: DoctorFinding, index: number) => {
          ListItem() {
            Column({ space: L.xs }) {
              StatusPill({
                label: tierLabel(finding.tier),
                fg: tierColor(finding.tier),
                bg: tierBackground(finding.tier)
              })
              Text(finding.text.trim().split('\n')[0]).fontSize(F.body).fontWeight(FontWeight.Medium)
                .fontColor(C.textPrimary).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start).borderRadius(L.radiusMd)
            .backgroundColor(this.currentFinding()?.text === finding.text ? C.selectionFill : Color.Transparent)
            .accessibilityText(tierLabel(finding.tier) + ': ' + finding.text.trim().split('\n')[0])
            .accessibilitySelected(this.currentFinding()?.text === finding.text)
            .focusable(true).onClick(() => {
              this.selectedFinding = finding.text;
              this.detailCopyLabel = T('复制详情');
              this.fixError = '';
            })
          }
        }, (finding: DoctorFinding, index: number) => index + ':' + finding.text)
      }.layoutWeight(1).height('100%').padding(L.md)
        .keyboardShortcut(FunctionKey.DPAD_UP, [], () => { this.moveFinding(-1); })
        .keyboardShortcut(FunctionKey.DPAD_DOWN, [], () => { this.moveFinding(1); })

      Scroll() {
        Column({ space: L.md }) {
          if (this.currentFinding()) {
            Row({ space: L.sm }) {
              StatusPill({
                label: tierLabel(this.currentFinding()!.tier),
                fg: tierColor(this.currentFinding()!.tier),
                bg: tierBackground(this.currentFinding()!.tier)
              })
              Blank()
              Button(this.detailCopyLabel, { type: ButtonType.Normal }).height(28).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed).onClick(() => {
                  copyText(this.currentFinding()!.text).then(() => { this.detailCopyLabel = T('已复制'); })
                    .catch(() => { this.detailCopyLabel = T('复制失败'); });
                })
            }.width('100%')
            Text(this.currentFinding()!.text.trim().split('\n')[0]).fontSize(F.title2).fontWeight(FontWeight.Bold)
              .fontColor(C.textPrimary).width('100%')
            if (this.currentFinding()!.text.trim().includes('\n')) {
              Text(this.currentFinding()!.text.trim().split('\n').slice(1).join('\n').trim())
                .fontSize(F.body).fontColor(C.textSecondary).width('100%').copyOption(CopyOptions.LocalDevice)
            }
            if (this.currentFinding()!.affects.length > 0) {
              DetailLine({ label: T('涉及软件包'), value: this.currentFinding()!.affects.join('、') })
            }
            this.FindingDetails(this.currentFinding()!)
          }
        }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
      }.layoutWeight(1.15).height('100%').backgroundColor(C.surfaceElevated).align(Alignment.TopStart)
      .border({ width: { left: 1 }, color: C.borderSeparator })
    }.width('100%').layoutWeight(1)
  }

  build() {
    Column({ space: 0 }) {
      Row({ space: L.sm }) {
        Column({ space: 2 }) {
          Text(T('Doctor 诊断')).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(this.loaded ? (this.valid ? T('本次检查报告了 ') + this.result.findings.length + T(' 项发现') : T('诊断输出不可用')) :
            T('正在检查 Harmonybrew 环境…')).fontSize(F.caption).fontColor(C.textSecondary)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button(this.copyLabel, { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
          .padding({ left: L.md, right: L.md })
          .enabled(this.loaded && this.rawOutput.length > 0).onClick(() => {
            copyText(this.rawOutput).then(() => { this.copyLabel = T('已复制'); })
              .catch(() => { this.copyLabel = T('复制失败'); });
          })
        Button(T('运行诊断'), { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
          .padding({ left: L.md, right: L.md })
          .enabled(this.loaded && !this.taskRunning).onClick(() => {
            this.copyLabel = T('复制输出');
            this.fixError = '';
            this.onRunAgain();
          })
      }.width('100%').padding({ left: L.lg, right: L.lg, top: L.md, bottom: L.md })
      .border({ width: { bottom: 1 }, color: C.borderSeparator })

      if (this.loaded && this.valid && this.result.findings.length === 0) {
        Column({ space: L.sm }) {
          SymbolGlyph($r('sys.symbol.checkmark_shield')).fontSize(40).fontColor([C.statusSuccess])
          Text(T('系统环境健康')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(T('brew doctor 未发现任何警告或配置问题。')).fontSize(F.callout).fontColor(C.textSecondary)
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.loaded && this.valid && !this.compact && this.widthAvailable >= 710) {
        this.SplitFindings()
      } else if (this.loaded) {
        Scroll() {
          Column({ space: L.md }) {
            if (!this.valid) {
              Text(this.rawOutput || T('未收到诊断结果，请重新运行诊断。'))
                .fontSize(F.body).fontColor(C.statusWarning).width('100%').copyOption(CopyOptions.LocalDevice)
            }
            ForEach(this.findings(), (finding: DoctorFinding) => {
              Column({ space: L.sm }) {
                StatusPill({
                  label: tierLabel(finding.tier),
                  fg: tierColor(finding.tier),
                  bg: tierBackground(finding.tier)
                })
                Text(finding.text.trim()).fontSize(this.compact ? F.callout : F.body).fontColor(C.textPrimary)
                  .width('100%').copyOption(CopyOptions.LocalDevice)
                if (finding.affects.length > 0) {
                  Text(T('涉及 ') + finding.affects.join('、')).fontSize(F.callout).fontColor(C.textSecondary)
                    .width('100%').copyOption(CopyOptions.LocalDevice)
                }
                this.FindingDetails(finding)
              }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
              .backgroundColor(C.surfaceElevated)
              .border({ width: { left: 3 }, color: tierColor(finding.tier), radius: L.radiusMd })
            }, (finding: DoctorFinding, index: number) => index + ':' + finding.text)
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
        }.width('100%').layoutWeight(1).align(Alignment.TopStart)
      }
    }.width('100%').height('100%').backgroundColor(C.surface)
    .border({ width: 1, color: C.borderDefault, radius: L.radiusLg }).clip(true)
  }
}

// ============ Configuration 页（brew config + taps + brew.env + cleanup）============
@Component
export struct ConfigurationPage {
  @Prop config: ConfigItem[] = [];
  @Prop loaded: boolean = false;
  @Prop taps: string[] = [];
  @Prop tapsLoaded: boolean = false;
  @Prop appearance: Appearance = Appearance.System;
  @Prop appearanceMessage: string = '';
  @Prop appearanceSaving: boolean = false;
  @Prop taskRunning: boolean = false;
  @Prop hostConnected: boolean = false;
  @Prop configError: string = '';
  @State trustTarget: string = '';
  @State newTapName: string = '';
  @State reportCopyLabel: string = T('复制报告');
  @State brewEnvPath: string = '';
  @State brewEnvContent: string = '';
  @State brewEnvStatus: string = '';
  @State brewEnvSaving: boolean = false;
  @State cleanupPruneAll: boolean = false;
  @State cleanupLoading: boolean = false;
  @State cleanupRunning: boolean = false;
  @State cleanupError: string = '';
  @State cleanupReport: CleanupReport | null = null;
  onAppearance: (value: Appearance) => void = () => {};
  onTrust: (target: string, grant: boolean) => void = () => {};
  onAddTap: (tap: string) => void = () => {};
  onUntap: (tap: string) => void = () => {};
  onExportBrewfile: () => void = () => {};
  onCleanupRun: (pruneAll: boolean) => Promise<boolean> = (_pruneAll: boolean) => Promise.resolve(false);
  onRefresh: () => void = () => {};

  aboutToAppear(): void {
    void this.fetchBrewEnv();
    void this.previewCleanup();
  }

  private async previewCleanup(): Promise<void> {
    if (this.cleanupLoading) return;
    this.cleanupLoading = true;
    this.cleanupError = '';
    const pruneAll = this.cleanupPruneAll;
    const args = pruneAll ? ['cleanup', '--dry-run', '--prune=all'] : ['cleanup', '--dry-run'];
    try {
      const job = await startJob(args);
      const result: BrewJobStatus = await waitForJob(job, () => {});
      if (result.cancelled) {
        this.cleanupError = T('清理预览已取消。');
        this.cleanupReport = null;
      } else if (result.exitCode === 0) {
        if (pruneAll === this.cleanupPruneAll) {
          this.cleanupReport = parseCleanupReport(result.output, pruneAll);
        }
      } else {
        this.cleanupReport = null;
        this.cleanupError = result.output.trim() || T('清理预览失败（退出码 ') + result.exitCode + '）。';
      }
    } catch (error) {
      this.cleanupReport = null;
      this.cleanupError = T('无法读取清理预览：') + (error as Error).message;
    } finally {
      this.cleanupLoading = false;
    }
  }

  private toggleCleanupPrune(checked: boolean): void {
    if (this.cleanupLoading || this.cleanupRunning) return;
    this.cleanupPruneAll = checked;
    this.cleanupReport = null;
    void this.previewCleanup();
  }

  private async performCleanup(): Promise<void> {
    const report = this.cleanupReport;
    if (!report || cleanupReportIsEmpty(report) || this.taskRunning || this.cleanupRunning) return;
    this.cleanupRunning = true;
    try {
      const succeeded = await this.onCleanupRun(this.cleanupPruneAll);
      if (succeeded) {
        this.cleanupReport = null;
        await this.previewCleanup();
      }
    } finally {
      this.cleanupRunning = false;
    }
  }

  private cleanupCommand(): string {
    return 'brew cleanup --dry-run' + (this.cleanupPruneAll ? ' --prune=all' : '');
  }

  private cleanupKindLabel(kind: string): string {
    if (kind === 'brokenLink') return T('失效链接');
    if (kind === 'emptyDirectory') return T('空目录');
    return T('文件');
  }

  private async fetchBrewEnv(): Promise<void> {
    try {
      const data: BrewEnvData = await loadBrewEnv();
      this.brewEnvPath = data.path;
      this.brewEnvContent = data.content;
      this.brewEnvStatus = '';
    } catch (error) {
      this.brewEnvStatus = T('无法读取 brew.env');
    }
  }

  private async saveEnv(): Promise<void> {
    if (this.brewEnvSaving) return;
    this.brewEnvSaving = true;
    this.brewEnvStatus = '';
    try {
      const reply = await saveBrewEnv(this.brewEnvContent);
      this.brewEnvPath = reply.path;
      this.brewEnvStatus = T('已保存（仅限 HOMEBREW_* 变量）');
    } catch (error) {
      this.brewEnvStatus = T('保存失败：') + (error as Error).message;
    } finally {
      this.brewEnvSaving = false;
    }
  }

  private validTrustTarget(): boolean {
    return /^[A-Za-z0-9][A-Za-z0-9+_.@-]*(\/[A-Za-z0-9][A-Za-z0-9+_.@-]*){1,2}$/.test(this.trustTarget.trim());
  }

  private validTapName(): boolean {
    return /^[A-Za-z0-9][A-Za-z0-9+_.@-]*\/[A-Za-z0-9][A-Za-z0-9+_.@-]*$/.test(this.newTapName.trim());
  }

  private confirmTrust(grant: boolean): void {
    const target = this.trustTarget.trim();
    if (!this.validTrustTarget()) return;
    this.getUIContext().showAlertDialog({
      title: (grant ? T('信任 ') : T('撤销信任 ')) + target + '？',
      message: grant ? T('Harmonybrew 将允许加载此来源的代码。请先核对来源。此设置保存在宿主用户配置中。') :
        T('撤销后，BrewUI 将按 Harmonybrew 的信任规则重新检查这个来源。'),
      primaryButton: { value: T('取消'), action: () => {} },
      secondaryButton: { value: grant ? T('确认信任') : T('撤销信任'), action: () => { this.onTrust(target, grant); } }
    });
  }

  private confirmUntap(tap: string): void {
    this.getUIContext().showAlertDialog({
      title: T('移除 Tap ') + tap + '？',
      message: T('将执行 brew untap ') + tap + '。',
      primaryButton: { value: T('取消'), action: () => {} },
      secondaryButton: { value: T('移除'), fontColor: C.statusError, action: () => { this.onUntap(tap); } }
    });
  }

  private appearanceLabel(value: Appearance): string {
    if (value === Appearance.Light) return T('浅色');
    if (value === Appearance.Dark) return T('深色');
    return T('跟随系统');
  }

  private configGroup(item: ConfigItem): string {
    if (/^(HOMEBREW_VERSION|ORIGIN|HEAD|Last commit|Branch|Core tap JSON|Core cask tap JSON|HOMEBREW_PREFIX|Homebrew Ruby)$/.test(item.key)) {
      return 'homebrew';
    }
    if (/^(HOMEBREW_CASK_OPTS|HOMEBREW_DOWNLOAD_CONCURRENCY|HOMEBREW_MAKE_JOBS|HOMEBREW_FORBID_PACKAGES_FROM_PATHS)$/.test(item.key)) {
      return 'build';
    }
    return 'system';
  }

  private configGroupTitle(group: string): string {
    if (group === 'homebrew') return 'Homebrew';
    if (group === 'build') return 'Build settings';
    return 'System';
  }

  private reportText(): string {
    let report = '';
    for (const group of ['homebrew', 'system', 'build']) {
      const items = this.config.filter((item: ConfigItem) => this.configGroup(item) === group);
      if (items.length === 0) continue;
      const lines = items.map((item: ConfigItem) => item.key + ': ' + item.value).join('\n');
      report += this.configGroupTitle(group) + '\n' + lines + '\n\n';
    }
    const envItems = this.config.filter((item: ConfigItem) => item.key.startsWith('HOMEBREW_'));
    const envLines = envItems.length > 0 ?
      envItems.map((item: ConfigItem) => item.key + '=' + item.value).join('\n') : '(none)';
    report += 'Environment (HOMEBREW_*)\n' + envLines;
    return report;
  }

  @Builder
  ConfigGroup(title: string, group: string) {
    Column({ space: L.xs }) {
      Text(title).fontSize(F.title3).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
        .margin({ bottom: L.xs })
      ForEach(this.config.filter((item: ConfigItem) => this.configGroup(item) === group), (item: ConfigItem) => {
        DetailLine({ label: item.key, value: item.value })
      }, (item: ConfigItem, index: number) => item.key + String(index))
    }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start).backgroundColor(C.surface)
    .border({ width: 1, color: C.borderDefault, radius: L.radiusMd })
  }

  build() {
    Column({ space: 0 }) {
      Row({ space: L.sm }) {
        Column({ space: 2 }) {
          Text(T('配置')).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(T('外观、Tap 源管理、brew.env、缓存清理与环境报告')).fontSize(F.caption).fontColor(C.textSecondary)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button(this.reportCopyLabel, { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
          .padding({ left: L.md, right: L.md })
          .enabled(this.loaded && this.config.length > 0).onClick(() => {
            copyText(this.reportText())
              .then(() => { this.reportCopyLabel = T('已复制'); }).catch(() => { this.reportCopyLabel = T('复制失败'); });
          })
        Button(T('刷新'), { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
          .padding({ left: L.md, right: L.md })
          .onClick(() => { this.reportCopyLabel = T('复制报告'); this.onRefresh(); void this.fetchBrewEnv(); })
      }.width('100%').padding({ left: L.lg, right: L.lg, top: L.md, bottom: L.md })
       .backgroundColor(C.surface).border({ width: { bottom: 1 }, color: C.borderSeparator })

      Scroll() {
        Column({ space: L.md }) {
          Row({ space: L.sm }) {
            Circle({ width: 8, height: 8 }).fill(this.hostConnected ? C.statusSuccess : C.statusWarning)
            Text(this.hostConnected ?
              T('BrewUI 正在通过本机执行端（127.0.0.1:19877 · brew-services 托管）运行 Harmonybrew。') :
              T('无法连接本机执行端，请在终端运行 brew-services start brewui-desktop。'))
              .fontSize(F.callout).fontColor(this.hostConnected ? C.textLink : C.statusWarning).layoutWeight(1)
          }.width('100%').padding(L.md)
            .backgroundColor(this.hostConnected ? C.brandTint : C.statusWarningSubtle).borderRadius(L.radiusMd)

          Column({ space: L.sm }) {
            Text(T('外观主题')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Row({ space: L.xs }) {
              ForEach([Appearance.System, Appearance.Light, Appearance.Dark], (value: Appearance) => {
                Button(this.appearanceLabel(value), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                  .fontSize(F.body).fontColor(this.appearance === value ? C.textPrimary : C.textSecondary)
                  .backgroundColor(this.appearance === value ? C.surface : Color.Transparent)
                  .border({ width: this.appearance === value ? 1 : 0, color: C.borderDefault, radius: L.radiusSm })
                  .padding({ left: L.md, right: L.md })
                  .accessibilitySelected(this.appearance === value).enabled(!this.appearanceSaving)
                  .onClick(() => { this.onAppearance(value); })
              }, (value: Appearance) => value)
            }.padding(3).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusMd)
            if (this.appearanceMessage.length > 0) {
              Text(this.appearanceMessage).fontSize(F.callout).fontColor(C.statusWarning)
            }
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
          .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })

          Column({ space: L.sm }) {
            Text(T('Tap 软件源管理')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Text(T('管理已订阅的第三方 Homebrew Tap 仓库。')).fontSize(F.callout).fontColor(C.textSecondary)
            Row({ space: L.sm }) {
              TextInput({ text: this.newTapName, placeholder: T('添加 Tap（例如 user/repo）') })
                .layoutWeight(1).height(34).fontSize(F.body).fontColor(C.textPrimary)
                .placeholderColor(C.textTertiary).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
                .accessibilityText(T('添加 Tap（例如 user/repo）'))
                .onChange((value: string) => { this.newTapName = value; })
              Button(T('添加 Tap'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
                .enabled(this.validTapName() && !this.taskRunning)
                .onClick(() => { this.onAddTap(this.newTapName.trim()); this.newTapName = ''; })
            }.width('100%')
            if (this.tapsLoaded && this.taps.length > 0) {
              Flex({ wrap: FlexWrap.Wrap, space: { main: { value: 8, unit: 1 }, cross: { value: 8, unit: 1 } } }) {
                ForEach(this.taps, (tap: string) => {
                  Row({ space: 6 }) {
                    Text(tap).fontSize(F.caption).fontFamily('monospace').fontColor(C.textPrimary)
                    if (tap !== 'homebrew/core' && tap !== 'harmonybrew/core') {
                      Button('×', { type: ButtonType.Normal }).width(20).height(20).padding(0)
                        .fontSize(F.caption).fontColor(C.textSecondary).backgroundColor(Color.Transparent)
                        .enabled(!this.taskRunning).onClick(() => { this.confirmUntap(tap); })
                    }
                  }.padding({ left: L.sm, right: L.xs, top: 4, bottom: 4 })
                  .backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
                }, (tap: string) => tap)
              }.width('100%')
            }
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
          .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })

          Column({ space: L.sm }) {
            Text(T('Tap 信任')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Text(T('配置本机执行端的信任规则，可指定整个 tap 或单个 formula。'))
              .fontSize(F.callout).fontColor(C.textSecondary)
            Row({ space: L.sm }) {
              TextInput({ text: this.trustTarget, placeholder: T('用户/tap[/formula]') })
                .layoutWeight(1).height(34).fontSize(F.body).fontColor(C.textPrimary)
                .placeholderColor(C.textTertiary).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
                .accessibilityText(T('用户/tap[/formula]'))
                .onChange((value: string) => { this.trustTarget = value; })
              Button(T('信任'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.body).fontColor(Color.White).backgroundColor(C.ctaBlue)
                .enabled(this.validTrustTarget() && !this.taskRunning).onClick(() => { this.confirmTrust(true); })
              Button(T('撤销信任'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.body).fontColor(C.textLink).backgroundColor(C.brandTint)
                .enabled(this.validTrustTarget() && !this.taskRunning).onClick(() => { this.confirmTrust(false); })
            }.width('100%')
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
          .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })

          Column({ space: L.sm }) {
            Row({ space: L.sm }) {
              Column({ space: 2 }) {
                Text(T('环境变量（brew.env）')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
                Text(this.brewEnvPath || '~/.config/homebrew/brew.env').fontSize(F.caption).fontFamily('monospace')
                  .fontColor(C.textTertiary)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Button(T('保存 brew.env'), { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
                .enabled(!this.brewEnvSaving).onClick(() => { void this.saveEnv(); })
            }.width('100%')
            TextArea({ text: this.brewEnvContent, placeholder: T('# 例如：\nHOMEBREW_NO_AUTO_UPDATE=1\nHOMEBREW_CURL_RETRIES=3') })
              .accessibilityText(T('环境变量（brew.env）'))
              .width('100%').height(110).fontSize(F.code).fontFamily('monospace')
              .fontColor(C.textPrimary).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
              .onChange((value: string) => { this.brewEnvContent = value; })
            if (this.brewEnvStatus.length > 0) {
              Text(this.brewEnvStatus).fontSize(F.caption)
                .fontColor(this.brewEnvStatus.startsWith(T('已保存')) ? C.statusSuccess : C.statusError)
            }
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
          .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })

          Column({ space: L.sm }) {
            Text(T('磁盘与缓存清理')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Text(T('先运行 brew cleanup --dry-run 预览，再按相同参数清理旧版本 Formula/Cask 残留与下载缓存。'))
              .fontSize(F.callout).fontColor(C.textSecondary)
            CommandCard({ command: this.cleanupCommand() })
            Row({ space: L.sm }) {
              Row({ space: L.xs }) {
                Checkbox().select(this.cleanupPruneAll).selectedColor(C.ctaBlue).width(20).height(20)
                  .enabled(!this.cleanupLoading && !this.cleanupRunning)
                  .accessibilityText(T('清理全部缓存下载（--prune=all）'))
                  .onChange((value: boolean) => { this.toggleCleanupPrune(value); })
                Text(T('清理全部缓存下载（--prune=all）')).fontSize(F.callout).fontColor(C.textPrimary)
              }.layoutWeight(1)
              Button(this.cleanupLoading ? T('检查中…') : T('重新检查'), { type: ButtonType.Normal }).height(32)
                .borderRadius(L.radiusSm).fontSize(F.callout).fontColor(C.textLink)
                .backgroundColor(C.brandTint).enabled(!this.cleanupLoading && !this.cleanupRunning)
                .onClick(() => { void this.previewCleanup(); })
              Button(this.cleanupRunning ? T('清理中…') : T('清理所预览的内容'), { type: ButtonType.Normal })
                .height(32).borderRadius(L.radiusSm).fontSize(F.callout).fontColor(Color.White)
                .backgroundColor(C.ctaBlue)
                .enabled(!this.taskRunning && !this.cleanupLoading && !this.cleanupRunning &&
                  this.cleanupReport !== null && !cleanupReportIsEmpty(this.cleanupReport!))
                .onClick(() => { void this.performCleanup(); })
            }.width('100%')
            if (this.cleanupError.length > 0) {
              Text(this.cleanupError).fontSize(F.callout).fontColor(C.statusError).width('100%')
                .copyOption(CopyOptions.LocalDevice)
            } else if (this.cleanupLoading) {
              Text(T('正在检查可清理内容…')).fontSize(F.callout).fontColor(C.textTertiary)
            } else if (this.cleanupReport !== null && cleanupReportIsEmpty(this.cleanupReport!)) {
              Text(T('没有可清理的内容')).fontSize(F.callout).fontColor(C.textSecondary)
            } else if (this.cleanupReport !== null) {
              if (this.cleanupReport!.reclaimableSpace.length > 0) {
                Text(T('预计可释放约 ') + this.cleanupReport!.reclaimableSpace + T(' 磁盘空间'))
                  .fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.statusSuccess).width('100%')
              }
              if (this.cleanupReport!.unneededFormulae.length > 0) {
                Column({ space: 4 }) {
                  Text(T('将自动移除 ') + this.cleanupReport!.unneededFormulae.length + T(' 个不再需要的依赖'))
                    .fontSize(F.callout).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
                  Flex({ wrap: FlexWrap.Wrap, space: { main: { value: 6, unit: 1 }, cross: { value: 6, unit: 1 } } }) {
                    ForEach(this.cleanupReport!.unneededFormulae, (name: string) => {
                      Text(name).fontSize(F.caption).fontFamily('monospace').fontColor(C.textPrimary)
                        .padding({ left: L.sm, right: L.sm, top: 3, bottom: 3 })
                        .backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
                    }, (name: string) => name)
                  }.width('100%')
                }.width('100%').alignItems(HorizontalAlign.Start)
              }
              if (this.cleanupReport!.removals.length > 0) {
                Column({ space: 4 }) {
                  Text(T('将移除 ') + this.cleanupReport!.removals.length + T(' 项旧版本与缓存'))
                    .fontSize(F.callout).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
                  ForEach(this.cleanupReport!.removals.slice(0, 80), (removal: CleanupRemoval) => {
                    Row({ space: L.sm }) {
                      Text(this.cleanupKindLabel(removal.kind)).fontSize(F.caption2).fontColor(C.textSecondary)
                        .width(52)
                      Text(removal.path).fontSize(F.codeSmall).fontFamily('monospace').fontColor(C.textPrimary)
                        .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                        .copyOption(CopyOptions.LocalDevice)
                      if (removal.size.length > 0) {
                        Text(removal.size).fontSize(F.caption).fontColor(C.textSecondary)
                      }
                    }.width('100%')
                  }, (removal: CleanupRemoval, index: number) => index + ':' + removal.path)
                  if (this.cleanupReport!.removals.length > 80) {
                    Text(T('另有 ') + (this.cleanupReport!.removals.length - 80) + T(' 项未在此展开'))
                      .fontSize(F.caption).fontColor(C.textTertiary)
                  }
                }.width('100%').alignItems(HorizontalAlign.Start).padding(L.sm)
                .backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
              }
              if (this.cleanupReport!.unreadLines.length > 0) {
                Column({ space: 4 }) {
                  Text(T('Homebrew 输出的其他内容'))
                    .fontSize(F.caption).fontWeight(FontWeight.Bold).fontColor(C.textSecondary)
                  ForEach(this.cleanupReport!.unreadLines, (line: string) => {
                    Text(line).fontSize(F.codeSmall).fontFamily('monospace').fontColor(C.textSecondary)
                      .width('100%').copyOption(CopyOptions.LocalDevice)
                  }, (line: string, index: number) => index + ':' + line)
                }.width('100%').alignItems(HorizontalAlign.Start)
              }
            }
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
          .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })

          Column({ space: L.sm }) {
            Text(T('Brewfile 导出')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Text(T('将当前已安装的软件包导出到主目录下的 Brewfile，便于备份或迁移。'))
              .fontSize(F.callout).fontColor(C.textSecondary)
            CommandCard({ command: 'brew bundle dump --file=Brewfile --force' })
            Button(T('导出到 ~/Brewfile'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
              .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
              .enabled(!this.taskRunning).onClick(() => { this.onExportBrewfile(); })
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
          .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })

          if (!this.loaded) {
            Text(T('正在读取 brew config…')).fontSize(F.callout).fontColor(C.textTertiary)
          } else if (this.configError.length > 0 && this.config.length === 0) {
            Column({ space: L.sm }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle')).fontSize(36).fontColor([C.textTertiary])
              Text(T('Homebrew 未找到')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
              Text(T('无法读取 brew config：') + this.configError).fontSize(F.callout).fontColor(C.textSecondary)
                .copyOption(CopyOptions.LocalDevice)
              Button(T('重试'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.brandTint)
                .onClick(() => { this.onRefresh(); })
            }.width('100%').padding(L.xl).alignItems(HorizontalAlign.Center)
            .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })
          } else if (this.config.length === 0) {
            Text(T('未收到 Harmonybrew 环境报告')).fontSize(F.callout).fontColor(C.textSecondary)
          } else {
            this.ConfigGroup('Homebrew', 'homebrew')
            this.ConfigGroup('System', 'system')
            this.ConfigGroup('Build settings', 'build')
          }
        }.width('100%').padding({ left: L.xl, right: L.xl, top: L.md, bottom: L.xl })
      }.layoutWeight(1).height('100%').backgroundColor(C.surfaceElevated)
    }.width('100%').height('100%').backgroundColor(C.surfaceElevated)
    .border({ width: 1, color: C.borderDefault, radius: L.radiusLg }).clip(true)
  }
}
