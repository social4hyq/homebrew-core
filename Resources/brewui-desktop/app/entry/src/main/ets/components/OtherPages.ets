// Services / Doctor / Configuration
import { C, L, F } from '../theme/Tokens';
import { DoctorResult, DoctorFinding, ConfigItem } from '../data/BrewRunner';
import {
  BrewService, BrewServiceInfo, BrewServiceLog, BrewEnvData,
  queryServiceInfo, queryServiceLog, loadBrewEnv, saveBrewEnv
} from '../data/BrewHost';
import { copyText } from './Shell';
import { Appearance } from '../theme/Appearance';
import { CommandCard, DetailLine, Segments, StatusPill } from './PageChrome';

function serviceStatus(status: string): string {
  if (status === 'started') return '运行中';
  if (status === 'disabled') return '已禁用';
  if (status === 'error') return '异常';
  if (status === 'not-found') return '服务定义丢失';
  if (status === 'stopped') return '已停止';
  return '未启动';
}

function isSelfService(name: string): boolean {
  return name === 'brewui-desktop' || name === 'harbor-desktop';
}

// ============ Services 页 ============
@Component
export struct ServicesPage {
  @Prop services: BrewService[] = [];
  @Prop loaded: boolean = false;
  @Prop error: string = '';
  @Prop widthAvailable: number = 0;
  @Prop taskRunning: boolean = false;
  onRefresh: () => void = () => {};
  onServiceAction: (action: string, name: string) => void = () => {};
  onCleanupServices: () => void = () => {};
  @State selected: string = '';
  @State filter: string = '全部';
  @State showDetails: boolean = false;
  @State serviceInfo: BrewServiceInfo | null = null;
  @State serviceLog: BrewServiceLog | null = null;
  @State detailLoading: boolean = false;
  @State logCopyLabel: string = '复制日志';
  private loadedDetailFor: string = '';

  private visibleServices(): BrewService[] {
    if (this.filter === '全部') return this.services;
    return this.services.filter((service: BrewService) => this.filter === '运行中' ?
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
    this.logCopyLabel = '复制日志';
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
      Segments({ labels: ['全部', '运行中', '已停止'], selected: this.filter })
      if (!this.loaded || this.error || this.visibleServices().length === 0) {
        Text(!this.loaded ? '正在查询服务…' :
          this.error || (this.services.length === 0 ? '没有可显示的服务' : '此筛选下没有服务'))
          .fontSize(F.body).fontColor(C.textSecondary).padding({ top: L.md })
      }
      List({ space: 4 }) {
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
            .focusable(true).onClick(() => {
              this.selected = service.name;
              this.showDetails = true;
              this.loadedDetailFor = service.name;
              void this.loadDetails(service.name);
            })
          }
        }, (service: BrewService) => service.name)
      }.width('100%').layoutWeight(1)
    }.width('100%').height('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
  }

  @Builder
  ServiceDetails() {
    Scroll() {
      Column({ space: L.md }) {
        if (this.widthAvailable < 710) {
          Button('‹ 返回服务', { type: ButtonType.Normal }).fontSize(F.callout).fontColor(C.textLink)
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

          if (isSelfService(this.active()!.name)) {
            Text('BrewUI 与 Harbor 宿主服务由终端托管，请在终端使用 brew-services 管理。')
              .fontSize(F.callout).fontColor(C.textSecondary).width('100%').padding(L.sm)
              .backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
          } else {
            Row({ space: L.sm }) {
              if (this.active()!.status !== 'started') {
                Button('启动服务', { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                  .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
                  .enabled(!this.taskRunning).onClick(() => { this.onServiceAction('start', this.active()!.name); })
              } else {
                Button('停止', { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                  .fontSize(F.callout).fontColor(C.statusError).backgroundColor(C.statusErrorSubtle)
                  .enabled(!this.taskRunning).onClick(() => { this.onServiceAction('stop', this.active()!.name); })
              }
              Button('重启', { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.brandTint)
                .enabled(!this.taskRunning).onClick(() => { this.onServiceAction('restart', this.active()!.name); })
              Button('刷新日志', { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.textSecondary).backgroundColor(C.surfaceRecessed)
                .enabled(!this.detailLoading).onClick(() => { void this.loadDetails(this.active()!.name); })
            }.width('100%')
          }

          Column({ space: L.xs }) {
            Text('服务详情').fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            DetailLine({ label: '进程 ID', value: this.active()!.pid > 0 ? String(this.active()!.pid) : '—' })
            DetailLine({ label: '开机/自启', value: this.serviceInfo?.enabled || '—' })
            DetailLine({ label: '启动命令', value: this.serviceInfo?.command || '—' })
            DetailLine({ label: 'Unit 文件', value: this.serviceInfo?.unit || '—' })
            DetailLine({ label: '日志文件', value: this.serviceInfo?.log || '—' })
            if (this.serviceInfo?.env) {
              DetailLine({ label: '环境变量', value: this.serviceInfo.env })
            }
          }.width('100%').padding(L.md).backgroundColor(C.surface)
          .border({ width: 1, color: C.borderSeparator, radius: L.radiusMd }).alignItems(HorizontalAlign.Start)

          Column({ space: L.xs }) {
            Row({ space: L.sm }) {
              Text('运行日志').fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary).layoutWeight(1)
              Button(this.logCopyLabel, { type: ButtonType.Normal }).height(26).borderRadius(L.radiusSm)
                .fontSize(F.caption).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
                .enabled((this.serviceLog?.content ?? '').length > 0)
                .onClick(() => {
                  copyText(this.serviceLog?.content ?? '').then(() => { this.logCopyLabel = '已复制'; })
                    .catch(() => { this.logCopyLabel = '复制失败'; });
                })
            }.width('100%')
            Scroll() {
              Text(this.detailLoading ? '正在加载日志…' : (this.serviceLog?.content?.trim() || '暂无日志输出'))
                .fontSize(F.codeSmall).fontFamily('monospace').fontColor(C.codeDefault)
                .width('100%').copyOption(CopyOptions.LocalDevice)
            }.width('100%').height(160).padding(L.md).align(Alignment.TopStart)
            .backgroundColor(C.terminal).borderRadius(L.radiusMd)
          }.width('100%').alignItems(HorizontalAlign.Start)
        } else {
          Column({ space: L.sm }) {
            SymbolGlyph($r('sys.symbol.bolt_circle')).fontSize(32).fontColor([C.textTertiary])
            Text('选择一个服务以查看详情与日志').fontSize(F.body).fontColor(C.textSecondary)
          }.width('100%').padding({ top: L.xxl }).justifyContent(FlexAlign.Center)
        }
      }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').backgroundColor(C.surfaceElevated).align(Alignment.TopStart)
  }

  build() {
    Column({ space: 0 }) {
      Row({ space: L.sm }) {
        Column({ space: 2 }) {
          Text('服务').fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(this.loaded ? this.services.filter((s: BrewService) => s.status === 'started').length + ' 个服务正在运行' :
            '查看并管理 brew-services 后台服务').fontSize(F.caption).fontColor(C.textSecondary)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Button('清理失效服务', { type: ButtonType.Normal }).fontSize(F.callout).fontColor(C.textSecondary)
          .backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm).height(30).padding({ left: L.md, right: L.md })
          .enabled(!this.taskRunning).onClick(() => { this.onCleanupServices(); })
        Button('刷新', { type: ButtonType.Normal }).fontSize(F.callout).fontColor(C.textLink)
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
  }
}

// ============ Doctor 页（实时 brew doctor --json）============
function tierLabel(tier: number): string { return tier >= 2 ? '严重' : tier === 1 ? '警告' : '提示'; }
function tierColor(tier: number): ResourceColor { return tier >= 2 ? C.statusError : tier === 1 ? C.statusWarning : C.statusInfo; }

@Component
export struct DoctorPage {
  @Prop result: DoctorResult = { tier: 0, findings: [] };
  @Prop loaded: boolean = false;
  @Prop valid: boolean = false;
  @Prop rawOutput: string = '';
  @Prop compact: boolean = false;
  @Prop widthAvailable: number = 0;
  onRunAgain: () => void = () => {};
  @State copyLabel: string = '复制输出';
  @State selectedFinding: string = '';
  @State detailCopyLabel: string = '复制详情';

  private findings(): DoctorFinding[] {
    return this.result.findings.slice().sort((a: DoctorFinding, b: DoctorFinding) => b.tier - a.tier);
  }

  private currentFinding(): DoctorFinding | undefined {
    const findings = this.findings();
    return findings.find((finding: DoctorFinding) => finding.text === this.selectedFinding) ?? findings[0];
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
                bg: finding.tier >= 2 ? C.statusErrorSubtle : finding.tier === 1 ? C.statusWarningSubtle : C.brandTint
              })
              Text(finding.text.trim().split('\n')[0]).fontSize(F.body).fontWeight(FontWeight.Medium)
                .fontColor(C.textPrimary).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start).borderRadius(L.radiusMd)
            .backgroundColor(this.currentFinding()?.text === finding.text ? C.selectionFill : Color.Transparent)
            .focusable(true).onClick(() => { this.selectedFinding = finding.text; this.detailCopyLabel = '复制详情'; })
          }
        }, (finding: DoctorFinding, index: number) => index + ':' + finding.text)
      }.layoutWeight(1).height('100%').padding(L.md)

      Scroll() {
        Column({ space: L.md }) {
          if (this.currentFinding()) {
            Row({ space: L.sm }) {
              StatusPill({
                label: tierLabel(this.currentFinding()!.tier),
                fg: tierColor(this.currentFinding()!.tier),
                bg: this.currentFinding()!.tier >= 2 ? C.statusErrorSubtle :
                  this.currentFinding()!.tier === 1 ? C.statusWarningSubtle : C.brandTint
              })
              Blank()
              Button(this.detailCopyLabel, { type: ButtonType.Normal }).height(28).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed).onClick(() => {
                  copyText(this.currentFinding()!.text).then(() => { this.detailCopyLabel = '已复制'; })
                    .catch(() => { this.detailCopyLabel = '复制失败'; });
                })
            }.width('100%')
            Text(this.currentFinding()!.text.trim().split('\n')[0]).fontSize(F.title2).fontWeight(FontWeight.Bold)
              .fontColor(C.textPrimary).width('100%')
            if (this.currentFinding()!.text.trim().includes('\n')) {
              Text(this.currentFinding()!.text.trim().split('\n').slice(1).join('\n').trim())
                .fontSize(F.body).fontColor(C.textSecondary).width('100%').copyOption(CopyOptions.LocalDevice)
            }
            if (this.currentFinding()!.affects.length > 0) {
              DetailLine({ label: '涉及软件包', value: this.currentFinding()!.affects.join('、') })
            }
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
          Text('Doctor 诊断').fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(this.loaded ? (this.valid ? '本次检查报告了 ' + this.result.findings.length + ' 项发现' : '诊断输出不可用') :
            '正在检查 Harmonybrew 环境…').fontSize(F.caption).fontColor(C.textSecondary)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button(this.copyLabel, { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
          .padding({ left: L.md, right: L.md })
          .enabled(this.loaded && this.rawOutput.length > 0).onClick(() => {
            copyText(this.rawOutput).then(() => { this.copyLabel = '已复制'; })
              .catch(() => { this.copyLabel = '复制失败'; });
          })
        Button('运行诊断', { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
          .padding({ left: L.md, right: L.md })
          .enabled(this.loaded).onClick(() => { this.copyLabel = '复制输出'; this.onRunAgain(); })
      }.width('100%').padding({ left: L.lg, right: L.lg, top: L.md, bottom: L.md })
      .border({ width: { bottom: 1 }, color: C.borderSeparator })

      if (this.loaded && this.valid && this.result.findings.length === 0) {
        Column({ space: L.sm }) {
          SymbolGlyph($r('sys.symbol.checkmark_shield')).fontSize(40).fontColor([C.statusSuccess])
          Text('系统环境健康').fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text('brew doctor 未发现任何警告或配置问题。').fontSize(F.callout).fontColor(C.textSecondary)
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.loaded && this.valid && !this.compact && this.widthAvailable >= 710) {
        this.SplitFindings()
      } else if (this.loaded) {
        Scroll() {
          Column({ space: L.md }) {
            if (!this.valid) {
              Text(this.rawOutput || '未收到诊断结果，请重新运行诊断。')
                .fontSize(F.body).fontColor(C.statusWarning).width('100%').copyOption(CopyOptions.LocalDevice)
            }
            ForEach(this.findings(), (finding: DoctorFinding) => {
              Column({ space: L.sm }) {
                StatusPill({
                  label: tierLabel(finding.tier),
                  fg: tierColor(finding.tier),
                  bg: finding.tier >= 2 ? C.statusErrorSubtle : finding.tier === 1 ? C.statusWarningSubtle : C.brandTint
                })
                Text(finding.text.trim()).fontSize(this.compact ? F.callout : F.body).fontColor(C.textPrimary)
                  .width('100%').copyOption(CopyOptions.LocalDevice)
                if (finding.affects.length > 0) {
                  Text('涉及 ' + finding.affects.join('、')).fontSize(F.callout).fontColor(C.textSecondary)
                    .width('100%').copyOption(CopyOptions.LocalDevice)
                }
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
  @State trustTarget: string = '';
  @State newTapName: string = '';
  @State reportCopyLabel: string = '复制报告';
  @State brewEnvPath: string = '';
  @State brewEnvContent: string = '';
  @State brewEnvStatus: string = '';
  @State brewEnvSaving: boolean = false;
  onAppearance: (value: Appearance) => void = () => {};
  onTrust: (target: string, grant: boolean) => void = () => {};
  onAddTap: (tap: string) => void = () => {};
  onUntap: (tap: string) => void = () => {};
  onCleanupDryRun: () => void = () => {};
  onCleanupRun: () => void = () => {};
  onRefresh: () => void = () => {};

  aboutToAppear(): void {
    void this.fetchBrewEnv();
  }

  private async fetchBrewEnv(): Promise<void> {
    try {
      const data: BrewEnvData = await loadBrewEnv();
      this.brewEnvPath = data.path;
      this.brewEnvContent = data.content;
      this.brewEnvStatus = '';
    } catch (error) {
      this.brewEnvStatus = '无法读取 brew.env';
    }
  }

  private async saveEnv(): Promise<void> {
    if (this.brewEnvSaving) return;
    this.brewEnvSaving = true;
    this.brewEnvStatus = '';
    try {
      const reply = await saveBrewEnv(this.brewEnvContent);
      this.brewEnvPath = reply.path;
      this.brewEnvStatus = '已保存（仅限 HOMEBREW_* 变量）';
    } catch (error) {
      this.brewEnvStatus = '保存失败：' + (error as Error).message;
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
      title: (grant ? '信任 ' : '撤销信任 ') + target + '？',
      message: grant ? 'Harmonybrew 将允许加载此来源的代码。请先核对来源。此设置保存在宿主用户配置中。' :
        '撤销后，BrewUI 将按 Harmonybrew 的信任规则重新检查这个来源。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: grant ? '确认信任' : '撤销信任', action: () => { this.onTrust(target, grant); } }
    });
  }

  private confirmUntap(tap: string): void {
    this.getUIContext().showAlertDialog({
      title: '移除 Tap ' + tap + '？',
      message: '将执行 brew untap ' + tap + '。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '移除', fontColor: C.statusError, action: () => { this.onUntap(tap); } }
    });
  }

  private appearanceLabel(value: Appearance): string {
    if (value === Appearance.Light) return '浅色';
    if (value === Appearance.Dark) return '深色';
    return '跟随系统';
  }

  private isBrewSetting(item: ConfigItem): boolean {
    return /^(HOMEBREW_|Homebrew |ORIGIN$|HEAD$|Last commit$|Branch$|Core )/.test(item.key);
  }

  @Builder
  ConfigGroup(title: string, brewSettings: boolean) {
    Column({ space: L.xs }) {
      Text(title).fontSize(F.title3).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
        .margin({ bottom: L.xs })
      ForEach(this.config.filter((item: ConfigItem) => this.isBrewSetting(item) === brewSettings), (item: ConfigItem) => {
        DetailLine({ label: item.key, value: item.value })
      }, (item: ConfigItem, index: number) => item.key + String(index))
    }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start).backgroundColor(C.surface)
    .border({ width: 1, color: C.borderDefault, radius: L.radiusMd })
  }

  build() {
    Column({ space: 0 }) {
      Row({ space: L.sm }) {
        Column({ space: 2 }) {
          Text('配置').fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text('外观、Tap 源管理、brew.env、缓存清理与环境报告').fontSize(F.caption).fontColor(C.textSecondary)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button(this.reportCopyLabel, { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
          .padding({ left: L.md, right: L.md })
          .enabled(this.loaded && this.config.length > 0).onClick(() => {
            copyText(this.config.map((item: ConfigItem) => item.key + ': ' + item.value).join('\n'))
              .then(() => { this.reportCopyLabel = '已复制'; }).catch(() => { this.reportCopyLabel = '复制失败'; });
          })
        Button('刷新', { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
          .padding({ left: L.md, right: L.md })
          .onClick(() => { this.reportCopyLabel = '复制报告'; this.onRefresh(); void this.fetchBrewEnv(); })
      }.width('100%').padding({ left: L.lg, right: L.lg, top: L.md, bottom: L.md })
       .backgroundColor(C.surface).border({ width: { bottom: 1 }, color: C.borderSeparator })

      Scroll() {
        Column({ space: L.md }) {
          Row({ space: L.sm }) {
            Circle({ width: 8, height: 8 }).fill(this.hostConnected ? C.statusSuccess : C.statusWarning)
            Text(this.hostConnected ?
              'BrewUI 正在通过本机执行端（127.0.0.1:19877 · brew-services 托管）运行 Harmonybrew。' :
              '无法连接本机执行端，请在终端运行 brew-services start brewui-desktop。')
              .fontSize(F.callout).fontColor(this.hostConnected ? C.textLink : C.statusWarning).layoutWeight(1)
          }.width('100%').padding(L.md)
            .backgroundColor(this.hostConnected ? C.brandTint : C.statusWarningSubtle).borderRadius(L.radiusMd)

          Column({ space: L.sm }) {
            Text('外观主题').fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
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
            Text('Tap 软件源管理').fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Text('管理已订阅的第三方 Homebrew Tap 仓库。').fontSize(F.callout).fontColor(C.textSecondary)
            Row({ space: L.sm }) {
              TextInput({ text: this.newTapName, placeholder: '添加 Tap（例如 user/repo）' })
                .layoutWeight(1).height(34).fontSize(F.body).fontColor(C.textPrimary)
                .placeholderColor(C.textTertiary).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
                .onChange((value: string) => { this.newTapName = value; })
              Button('添加 Tap', { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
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
            Text('Tap 信任').fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Text('配置本机执行端的信任规则，可指定整个 tap 或单个 formula。')
              .fontSize(F.callout).fontColor(C.textSecondary)
            Row({ space: L.sm }) {
              TextInput({ text: this.trustTarget, placeholder: '用户/tap[/formula]' })
                .layoutWeight(1).height(34).fontSize(F.body).fontColor(C.textPrimary)
                .placeholderColor(C.textTertiary).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
                .onChange((value: string) => { this.trustTarget = value; })
              Button('信任', { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.body).fontColor(Color.White).backgroundColor(C.ctaBlue)
                .enabled(this.validTrustTarget() && !this.taskRunning).onClick(() => { this.confirmTrust(true); })
              Button('撤销信任', { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.body).fontColor(C.textLink).backgroundColor(C.brandTint)
                .enabled(this.validTrustTarget() && !this.taskRunning).onClick(() => { this.confirmTrust(false); })
            }.width('100%')
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
          .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })

          Column({ space: L.sm }) {
            Row({ space: L.sm }) {
              Column({ space: 2 }) {
                Text('环境变量（brew.env）').fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
                Text(this.brewEnvPath || '~/.config/homebrew/brew.env').fontSize(F.caption).fontFamily('monospace')
                  .fontColor(C.textTertiary)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Button('保存 brew.env', { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
                .enabled(!this.brewEnvSaving).onClick(() => { void this.saveEnv(); })
            }.width('100%')
            TextArea({ text: this.brewEnvContent, placeholder: '# 例如：\nHOMEBREW_NO_AUTO_UPDATE=1\nHOMEBREW_CURL_RETRIES=3' })
              .width('100%').height(110).fontSize(F.code).fontFamily('monospace')
              .fontColor(C.textPrimary).backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)
              .onChange((value: string) => { this.brewEnvContent = value; })
            if (this.brewEnvStatus.length > 0) {
              Text(this.brewEnvStatus).fontSize(F.caption)
                .fontColor(this.brewEnvStatus.startsWith('已保存') ? C.statusSuccess : C.statusError)
            }
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
          .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })

          Column({ space: L.sm }) {
            Text('磁盘与缓存清理').fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Text('移除旧版本 Formula/Cask 残留与下载缓存以释放存储空间。')
              .fontSize(F.callout).fontColor(C.textSecondary)
            CommandCard({ command: 'brew cleanup' })
            Row({ space: L.sm }) {
              Button('预览可清理空间 (--dry-run)', { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.brandTint)
                .enabled(!this.taskRunning).onClick(() => { this.onCleanupDryRun(); })
              Button('立即清理', { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
                .enabled(!this.taskRunning).onClick(() => { this.onCleanupRun(); })
            }
          }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
          .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusMd })

          if (!this.loaded) {
            Text('正在读取 brew config…').fontSize(F.callout).fontColor(C.textTertiary)
          } else if (this.config.length === 0) {
            Text('未收到 Harmonybrew 环境报告').fontSize(F.callout).fontColor(C.textSecondary)
          } else {
            this.ConfigGroup('Harmonybrew 环境', true)
            this.ConfigGroup('系统信息', false)
          }
        }.width('100%').padding({ left: L.xl, right: L.xl, top: L.md, bottom: L.xl })
      }.layoutWeight(1).height('100%').backgroundColor(C.surfaceElevated)
    }.width('100%').height('100%').backgroundColor(C.surfaceElevated)
    .border({ width: 1, color: C.borderDefault, radius: L.radiusLg }).clip(true)
  }
}
