import { C, L } from '../theme/Tokens';
import {
  APPEARANCE_STORAGE, Appearance, applyAppearance, saveAppearance,
  loadDismissedSelfUpgrade, saveDismissedSelfUpgrade,
} from '../theme/Appearance';
import common from '@ohos.app.ability.common';
import { Sidebar, ConsolePanel, ConsoleEntry, Page } from '../components/Shell';
import { InstalledPage, UpgradesPage, DiscoverPage } from '../components/PackagePages';
import { ServicesPage, DoctorPage, ConfigurationPage } from '../components/OtherPages';
import { SelfUpgradeBanner } from '../components/PageChrome';
import { DesktopApp, DesktopAppsPage, parseDesktopAppsState, formatOhosDoctor } from '../components/DesktopAppsPage';
import {
  parseInfoJson, parseDoctorJson, parseConfig, parseInstalledCasks, parseTaps,
  readInstalledCache, writeInstalledCache,
  LivePkg, DoctorResult, ConfigItem, InstalledCask,
} from '../data/BrewRunner';
import { CataloguePackage } from '../data/BrewCatalogue';
import { BrewJobStatus, BrewService, cancelJob, queryServices, startJob, waitForBrewHost, waitForJob } from '../data/BrewHost';
import { T } from '../data/I18n';

@Entry
@Component
struct Index {
  @State @Watch('onPageChanged') current: Page = Page.Installed;
  @State hostConnected: boolean = false;
  @State packages: LivePkg[] = [];
  @State casks: InstalledCask[] = [];
  @State loaded: boolean = false;
  @State inventoryError: boolean = false;
  @State inventoryLoading: boolean = true;
  @State installedSelection: string = '';
  @State doctor: DoctorResult = { tier: 0, findings: [] };
  @State doctorLoaded: boolean = false;
  @State doctorValid: boolean = false;
  @State doctorOutput: string = '';
  @State config: ConfigItem[] = [];
  @State configLoaded: boolean = false;
  @State configError: string = '';
  @State taps: string[] = [];
  @State tapsLoaded: boolean = false;
  @State consoleText: string = T('$ brew …\n→ 正在读取实时数据…');
  @State consoleHistory: ConsoleEntry[] = [];
  @State services: BrewService[] = [];
  @State servicesLoaded: boolean = false;
  @State servicesError: string = '';
  @State servicesActionError: string = '';
  @State desktopApps: DesktopApp[] = [];
  @State desktopPending: number = 0;
  @State desktopLoaded: boolean = false;
  @State desktopLoading: boolean = false;
  @State desktopError: string = '';
  @State desktopActionError: string = '';
  @State desktopDiagnosis: string = '';
  @State desktopDiagnosisTarget: string = '';
  // 写任务状态
  @State taskPhase: string = '';   // 'T(' 空闲 | ')running' | 'done' | 'failed' | 'cancelled'
  @State taskLabel: string = '';
  @State workspaceWidth: number = 0;
  @StorageLink(APPEARANCE_STORAGE) appearance: Appearance = Appearance.System;
  @StorageProp('brewuiForegroundTick') @Watch('onForegroundTick') foregroundTick: number = 0;
  @State appearanceMessage: string = '';
  @State appearanceSaving: boolean = false;
  @State dismissedSelfUpgrade: string = '';
  private writeJob: string = '';
  private cancelling: boolean = false;
  private inventoryRefreshPending: boolean = false;
  private readJobs: Set<string> = new Set<string>();
  private historySeq: number = 1;

  private runJob(args: string[], id: string, done: (out: string, succeeded: boolean) => void,
    timeoutMs: number = 0): void {
    if (this.readJobs.has(id)) return;
    this.readJobs.add(id);
    startJob(args).then((job: string) => waitForJob(job, () => {}, timeoutMs)).then((result: BrewJobStatus) => {
      this.readJobs.delete(id);
      done(result.output, result.exitCode === 0 && !result.cancelled);
    }).catch((error: Error) => {
      this.readJobs.delete(id);
      done(error.message, false);
    });
  }

  private timestamp(): string {
    const now = new Date();
    return String(now.getHours()).padStart(2, '0') + ':' +
      String(now.getMinutes()).padStart(2, '0') + ':' + String(now.getSeconds()).padStart(2, '0');
  }

  private addHistory(id: number, label: string, text: string, phase: string): void {
    const entry: ConsoleEntry = { id: id, label: label, text: text, phase: phase, timestamp: this.timestamp() };
    this.consoleHistory = this.consoleHistory.concat(entry).slice(-50);
  }

  private updateHistory(id: number, text: string, phase: string): void {
    this.consoleHistory = this.consoleHistory.map((entry: ConsoleEntry) => {
      if (entry.id !== id) return entry;
      return { id: entry.id, label: entry.label, text: text, phase: phase, timestamp: entry.timestamp };
    });
  }

  private onForegroundTick(): void {
    if (!this.hostConnected) return;
    this.loadConfig();
    this.loadServices();
    if (this.current === Page.Configuration) this.loadTaps();
  }

  private onPageChanged(): void {
    if (this.current === Page.Services) {
      this.loadServices();
    } else if (this.current === Page.Configuration) {
      this.loadConfig();
      this.loadTaps();
    } else if (this.current === Page.DesktopApps) {
      this.loadDesktopApps(true);
    }
  }

  private shellArg(arg: string): string {
    if (/^[A-Za-z0-9_@%+=:,./-]+$/.test(arg)) return arg;
    return "'" + arg.replace(/'/g, "'\\''") + "'";
  }

  private displayCommand(executable: string, args: string[]): string {
    return executable + ' ' + args.map((arg: string) => this.shellArg(arg)).join(' ');
  }

  private refreshData(): void {
    if (this.readJobs.has('info-all')) {
      this.inventoryRefreshPending = true;
      return;
    }
    this.inventoryLoading = true;
    this.runJob(['info', '--installed', '--json=v2'], 'info-all', (out: string, succeeded: boolean) => {
      const pkgs = succeeded ? parseInfoJson(out) : undefined;
      this.inventoryError = pkgs === undefined;
      if (pkgs !== undefined) {
        this.packages = pkgs;
        this.casks = parseInstalledCasks(out);
        this.loaded = true;
        writeInstalledCache(pkgs, this.casks);
      }
      if (this.taskPhase === '') {
        this.consoleText = '$ brew info --installed --json=v2\n' +
          (pkgs !== undefined ? T('✓ 已读取 ') + pkgs.length + T(' 个软件包') : T('✕ 无法读取已安装的软件包\n') + out);
      }
      if (this.inventoryRefreshPending) {
        this.inventoryRefreshPending = false;
        this.refreshData();
      } else {
        this.inventoryLoading = false;
      }
    });
  }

  private loadDoctor(): void {
    this.doctorLoaded = false;
    this.runJob(['doctor', '--json'], 'doctor', (out: string) => {
      this.doctorOutput = out;
      const result = parseDoctorJson(out);
      this.doctor = result ?? { tier: 0, findings: [] };
      this.doctorValid = result !== undefined;
      this.doctorLoaded = true;
    });
  }

  private loadServices(): Promise<BrewService[]> {
    this.servicesLoaded = false;
    this.servicesError = '';
    return queryServices().then((services: BrewService[]) => {
      this.services = services;
      return services;
    }).catch((error: Error) => {
      this.servicesError = error.message;
      return [];
    }).finally(() => { this.servicesLoaded = true; });
  }

  private loadTaps(): void {
    this.tapsLoaded = false;
    this.runJob(['tap'], 'tap-list', (out: string, succeeded: boolean) => {
      if (succeeded) this.taps = parseTaps(out);
      this.tapsLoaded = true;
    });
  }

  aboutToAppear(): void {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.dismissedSelfUpgrade = loadDismissedSelfUpgrade(context);
    } catch (error) { /* Default to showing the upgrade banner. */ }
    const cached = readInstalledCache();
    if (cached !== undefined) {
      this.packages = cached.packages;
      this.casks = cached.casks;
      this.loaded = true;
    }
    waitForBrewHost().then(() => {
      this.hostConnected = true;
      this.reloadBrew();
      this.loadServices();
    }).catch(() => {
      this.hostConnected = false;
      this.reloadBrew();
      this.loadServices();
    });
  }

  private reloadBrew(): void {
    this.refreshData();
    this.loadDoctor();
    this.loadConfig();
    this.loadTaps();
  }

  private loadConfig(): void {
    this.configLoaded = false;
    this.configError = '';
    this.runJob(['config'], 'config', (out: string, succeeded: boolean) => {
      if (succeeded) {
        this.config = parseConfig(out);
        this.configError = '';
      } else {
        this.config = [];
        this.configError = out.trim().length > 0 ? out.trim() : T('找不到 Harmonybrew 或无法读取 brew config。');
      }
      this.configLoaded = true;
    });
  }

  private loadDesktopApps(preserveConsole: boolean = false): void {
    this.desktopLoading = true;
    if (!preserveConsole) {
      this.desktopActionError = '';
      this.desktopDiagnosis = '';
      this.desktopDiagnosisTarget = '';
    }
    this.runJob(['ohos-app', 'state'], 'desktop-apps', (out: string, succeeded: boolean) => {
      const parsed = succeeded ? parseDesktopAppsState(out) : undefined;
      if (parsed !== undefined) {
        this.desktopApps = parsed.apps;
        this.desktopPending = parsed.pending;
        this.desktopError = '';
      } else {
        this.desktopError = succeeded ? T('桌面应用状态格式无效，详情见控制台。') :
          (T('无法访问设备工具链（debug 证书/UDID 需要 hdc）。请在终端执行 ohos-app install <name>-desktop。') +
            (out.trim().length > 0 ? '\n' + out : ''));
      }
      this.desktopLoaded = true;
      this.desktopLoading = false;
      if (!preserveConsole) {
        this.consoleText = '$ ohos-app state\n' + (parsed !== undefined ?
          T('✓ 已读取 ') + parsed.apps.length + T(' 个桌面应用，') + parsed.pending + T(' 个待部署') :
          T('✕ 无法读取桌面应用状态\n') + out);
      }
    }, 8000);
  }

  private async runWrite(label: string, args: string[], refreshInventory: boolean = true,
    executable: string = 'brew'): Promise<void> {
    if (this.taskPhase === 'running') return;
    this.taskLabel = label;
    this.taskPhase = 'running';
    const command = '$ ' + this.displayCommand(executable, args);
    const jobId = this.historySeq++;
    this.consoleText = command + T('\n→ 执行中…');
    this.addHistory(jobId, label, this.consoleText, 'running');
    try {
      this.writeJob = await startJob(args);
      this.hostConnected = true;
      const result = await waitForJob(this.writeJob, (status: BrewJobStatus) => {
        if (status.output.length > 0) {
          this.consoleText = command + '\n' + status.output;
          this.updateHistory(jobId, this.consoleText, 'running');
        }
      });
      if (result.cancelled) {
        this.taskPhase = 'cancelled';
        this.consoleText = command + '\n' + result.output + T('\n已取消');
      } else if (result.exitCode === 0) {
        this.taskPhase = 'done';
        this.consoleText = command + '\n' + result.output + T('\n✓ 完成 (exit 0)');
      } else {
        this.taskPhase = 'failed';
        this.consoleText = command + '\n' + result.output + T('\n✕ 失败 (exit ') + result.exitCode + ')';
      }
      this.updateHistory(jobId, this.consoleText, this.taskPhase);
      if (refreshInventory) this.refreshData();
    } catch (error) {
      this.taskPhase = 'failed';
      this.consoleText += '\n✕ ' + (error as Error).message;
      this.updateHistory(jobId, this.consoleText, this.taskPhase);
    } finally {
      this.writeJob = '';
    }
  }

  private doUninstall(p: LivePkg): void {
    void this.runWrite(T('卸载 ') + p.name, ['uninstall', '--' + p.kind, p.fullName || p.name]);
  }

  private doPin(p: LivePkg, pin: boolean): void {
    void this.runWrite((pin ? T('固定 ') : T('取消固定 ')) + p.name, [pin ? 'pin' : 'unpin', p.fullName || p.name]);
  }

  private doReinstall(p: LivePkg): void {
    void this.runWrite(T('重装 ') + p.name, ['reinstall', '--' + p.kind, p.fullName || p.name]);
  }

  private async installDiscovered(pkg: CataloguePackage): Promise<string> {
    if (this.taskPhase === 'running') return 'busy';
    await this.runWrite(T('安装 ') + pkg.displayName, ['install', '--' + pkg.kind, pkg.fullName]);
    return this.taskPhase;
  }

  private diagnoseDesktopApp(app: DesktopApp): void {
    if (this.taskPhase === 'running') return;
    this.runJob(['ohos-app', 'doctor', app.id, '--json'], 'desktop-doctor', (out: string, succeeded: boolean) => {
      const formatted = formatOhosDoctor(out);
      this.desktopDiagnosis = succeeded ? formatted : (out.trim().length > 0 ? formatted : T('无法运行环境诊断：') + out);
      this.desktopDiagnosisTarget = app.id;
      this.consoleText = '$ ohos-app doctor ' + app.id + ' --json\n' + this.desktopDiagnosis;
    });
  }

  private async installDesktopApp(app: DesktopApp, basic: boolean, start: boolean): Promise<void> {
    if (this.taskPhase === 'running') return;
    const args = ['ohos-app', 'install', app.id];
    if (basic) args.push('--variant', 'basic');
    if (start) args.push('--start');
    this.desktopActionError = '';
    this.desktopDiagnosis = '';
    this.desktopDiagnosisTarget = '';
    await this.runWrite(T('部署 ') + (app.id.split('/').pop() ?? app.id), args, false, 'ohos-app');
    if (this.taskPhase === 'failed') {
      this.desktopActionError = T('部署失败，详情见控制台。');
      this.diagnoseDesktopApp(app);
    }
    if (this.taskPhase === 'cancelled') this.desktopActionError = T('部署已取消。');
    this.loadDesktopApps(true);
  }

  private doUpgrade(p: LivePkg): void {
    void this.runWrite(T('升级 ') + p.name, ['upgrade', '--' + p.kind, p.fullName || p.name]);
  }

  private async doUpgradeSelected(packages: LivePkg[]): Promise<void> {
    if (packages.length === 0) return;
    const formulae = packages.filter((p: LivePkg) => p.kind === 'formula').map((p: LivePkg) => p.fullName || p.name);
    const casks = packages.filter((p: LivePkg) => p.kind === 'cask').map((p: LivePkg) => p.fullName || p.name);
    if (formulae.length > 0) {
      await this.runWrite(T('升级 ') + formulae.length + T(' 个 Formula'), ['upgrade', '--formula'].concat(formulae));
    }
    if (casks.length > 0 && this.taskPhase !== 'cancelled') {
      await this.runWrite(T('升级 ') + casks.length + T(' 个 Cask'), ['upgrade', '--cask'].concat(casks));
    }
  }

  private async runDoctorFix(args: string[]): Promise<boolean> {
    if (this.taskPhase === 'running') return false;
    await this.runWrite(T('运行 Doctor 修复'), args, true);
    const succeeded = this.taskPhase === 'done';
    this.loadDoctor();
    return succeeded;
  }

  private async runCleanup(pruneAll: boolean): Promise<boolean> {
    if (this.taskPhase === 'running') return false;
    const args = pruneAll ? ['cleanup', '--prune=all'] : ['cleanup'];
    await this.runWrite(pruneAll ? T('清理旧版本与全部缓存') : T('清理旧版本与缓存'), args, true);
    return this.taskPhase === 'done';
  }

  private exportBrewfile(): void {
    void this.runWrite(T('导出 Brewfile'), ['bundle', 'dump', '--file=Brewfile', '--force'], false);
  }

  private selfUpgradePackage(): LivePkg | undefined {
    return this.packages.find((p: LivePkg) => p.kind === 'formula' && p.name === 'brewui-desktop' &&
      p.outdated && p.latestVersion !== this.dismissedSelfUpgrade);
  }

  private dismissSelfUpgrade(): void {
    const pkg = this.selfUpgradePackage();
    if (pkg === undefined) return;
    this.dismissedSelfUpgrade = pkg.latestVersion;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      void saveDismissedSelfUpgrade(context, pkg.latestVersion);
    } catch (error) { /* Session-only dismissal. */ }
  }

  private async runSelfUpgrade(): Promise<boolean> {
    if (this.taskPhase === 'running') return false;
    await this.runWrite(T('升级 BrewUI 公式'), ['upgrade', '--formula', 'brewui-desktop'], false);
    if (this.taskPhase !== 'done') return false;
    await this.runWrite(T('部署新版 BrewUI'), ['ohos-app', 'install', 'brewui-desktop', '--variant', 'basic', '--start'],
      false, 'ohos-app');
    return this.taskPhase === 'done';
  }

  private async previewUpgrade(packages: LivePkg[]): Promise<void> {
    if (packages.length === 0) return;
    const formulae = packages.filter((p: LivePkg) => p.kind === 'formula').map((p: LivePkg) => p.fullName || p.name);
    const casks = packages.filter((p: LivePkg) => p.kind === 'cask').map((p: LivePkg) => p.fullName || p.name);
    if (formulae.length > 0) {
      await this.runWrite(T('预览 Formula 升级'), ['upgrade', '--dry-run', '--formula'].concat(formulae), false);
    } else if (casks.length > 0) {
      await this.runWrite(T('预览 Cask 升级'), ['upgrade', '--dry-run', '--cask'].concat(casks), false);
    }
  }

  private async runServiceAction(action: string, name: string): Promise<void> {
    this.servicesActionError = '';
    await this.runWrite(action + T(' 服务 ') + name, ['brew-services', action, name], false, 'brew-services');
    if (this.taskPhase !== 'done') {
      this.servicesActionError = T('服务操作未成功完成，详情见控制台。');
      await this.loadServices();
      return;
    }
    const services = await this.loadServices();
    const target = services.find((service: BrewService) => service.name === name);
    const running = target !== undefined && target.status === 'started';
    const reached = action === 'stop' ? !running : running;
    if (!reached) {
      this.servicesActionError = T('服务命令已完成，但服务状态未达到预期，请检查服务日志。');
    }
  }

  private async runServiceCleanup(): Promise<void> {
    this.servicesActionError = '';
    await this.runWrite(T('清理失效服务'), ['brew-services', 'cleanup'], false, 'brew-services');
    await this.loadServices();
  }

  private async addTap(tap: string): Promise<void> {
    await this.runWrite(T('添加 Tap ') + tap, ['tap', tap], false);
    this.loadTaps();
  }

  private async untap(tap: string): Promise<void> {
    await this.runWrite(T('移除 Tap ') + tap, ['untap', tap], false);
    this.loadTaps();
  }

  private async doCancel(): Promise<void> {
    if (this.writeJob.length === 0 || this.cancelling) return;
    this.cancelling = true;
    try {
      await cancelJob(this.writeJob);
    } catch (error) {
      this.consoleText += T('\n✕ 取消请求失败：') + (error as Error).message;
    } finally {
      this.cancelling = false;
    }
  }

  private changeTrust(target: string, grant: boolean): void {
    const command = grant ? 'trust' : 'untrust';
    const args = target.split('/').length === 3 ? [command, '--formula', target] : [command, target];
    void this.runWrite((grant ? T('信任 ') : T('撤销信任 ')) + target, args);
  }

  private upgradeCount(): number {
    let n = 0;
    for (const p of this.packages) if (p.outdated && !p.pinned) n++;
    return n;
  }

  private async changeAppearance(value: Appearance): Promise<void> {
    if (this.appearanceSaving || this.appearance === value) return;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.appearanceMessage = '';
    try {
      applyAppearance(context, value);
    } catch (error) {
      this.appearanceMessage = T('无法切换外观，请重试。');
      return;
    }
    this.appearance = value;
    this.appearanceSaving = true;
    try {
      await saveAppearance(context, value);
    } catch (error) {
      this.appearanceMessage = T('外观已切换，未能保存到下次启动。');
    } finally {
      this.appearanceSaving = false;
    }
  }

  build() {
    Column({ space: 0 }) {
      Row({ space: 0 }) {
        Sidebar({
          current: this.current,
          upgradeCount: this.upgradeCount(),
          desktopCount: this.desktopPending,
          hostConnected: this.hostConnected,
        })

        Column({ space: L.md }) {
          if (this.selfUpgradePackage() !== undefined) {
            SelfUpgradeBanner({
              version: this.selfUpgradePackage()?.latestVersion ?? '',
              command: 'brew upgrade --formula brewui-desktop && ohos-app install brewui-desktop',
              onUpgrade: () => this.runSelfUpgrade(),
              onLater: () => { this.dismissSelfUpgrade(); }
            })
          }
          Column() {
            if (this.current === Page.Installed) {
              InstalledPage({
                packages: this.packages,
                loaded: this.loaded,
                loadFailed: this.inventoryError,
                selected: this.installedSelection,
                onUninstall: (p: LivePkg) => { this.doUninstall(p); },
                onUpgrade: (p: LivePkg) => { this.doUpgrade(p); },
                onPin: (p: LivePkg, pin: boolean) => { this.doPin(p, pin); },
                onReinstall: (p: LivePkg) => { this.doReinstall(p); },
                onRefresh: () => { this.refreshData(); },
                taskPhase: this.taskPhase,
              })
            } else if (this.current === Page.Upgrades) {
              UpgradesPage({
                packages: this.packages, loaded: this.loaded, loading: this.inventoryLoading,
                loadFailed: this.inventoryError, widthAvailable: this.workspaceWidth, taskPhase: this.taskPhase,
                onUpgrade: (p: LivePkg) => { this.doUpgrade(p); },
                onUninstall: (p: LivePkg) => { this.doUninstall(p); },
                onPin: (p: LivePkg, pin: boolean) => { this.doPin(p, pin); },
                onReinstall: (p: LivePkg) => { this.doReinstall(p); },
                onUpgradeSelected: (items: LivePkg[]) => { void this.doUpgradeSelected(items); },
                onPreview: (items: LivePkg[]) => { void this.previewUpgrade(items); },
                onUpdateIndex: () => { void this.runWrite(T('更新软件源索引'), ['update'], true); },
                onRefresh: () => { this.refreshData(); },
                onOpenInstalled: (p: LivePkg) => {
                  this.installedSelection = p.kind + ':' + (p.fullName || p.name);
                  this.current = Page.Installed;
                },
              })
            } else if (this.current === Page.DesktopApps) {
              DesktopAppsPage({ apps: this.desktopApps, pending: this.desktopPending, loaded: this.desktopLoaded,
                loading: this.desktopLoading, errorHint: this.desktopError, actionError: this.desktopActionError,
                taskPhase: this.taskPhase, diagnosis: this.desktopDiagnosis,
                diagnosisTarget: this.desktopDiagnosisTarget, onRefresh: () => { this.loadDesktopApps(); },
                onInstall: (app: DesktopApp, basic: boolean, start: boolean) => {
                  void this.installDesktopApp(app, basic, start);
                },
                onDiagnose: (app: DesktopApp) => { this.diagnoseDesktopApp(app); } })
            } else if (this.current === Page.Discover) {
              DiscoverPage({ installed: this.packages, installedCasks: this.casks, widthAvailable: this.workspaceWidth,
                taskRunning: this.taskPhase === 'running',
                onInstall: (pkg: CataloguePackage) => this.installDiscovered(pkg),
                onOpenInstalled: (p: LivePkg) => {
                  this.installedSelection = p.kind + ':' + (p.fullName || p.name);
                  this.current = Page.Installed;
                } })
            } else if (this.current === Page.Services) {
              ServicesPage({
                services: this.services,
                loaded: this.servicesLoaded,
                error: this.servicesError,
                actionError: this.servicesActionError,
                widthAvailable: this.workspaceWidth,
                taskRunning: this.taskPhase === 'running',
                onRefresh: () => { this.loadServices(); },
                onServiceAction: (action: string, name: string) => { void this.runServiceAction(action, name); },
                onCleanupServices: () => { void this.runServiceCleanup(); },
              })
            } else if (this.current === Page.Doctor) {
              DoctorPage({ result: this.doctor, loaded: this.doctorLoaded, valid: this.doctorValid,
                rawOutput: this.doctorOutput, widthAvailable: this.workspaceWidth,
                taskRunning: this.taskPhase === 'running',
                onRunAgain: () => { this.loadDoctor(); },
                onRunFix: (args: string[]) => this.runDoctorFix(args) })
            } else if (this.current === Page.Configuration) {
              ConfigurationPage({
                config: this.config,
                loaded: this.configLoaded,
                taps: this.taps,
                tapsLoaded: this.tapsLoaded,
                appearance: this.appearance,
                appearanceMessage: this.appearanceMessage,
                appearanceSaving: this.appearanceSaving,
                taskRunning: this.taskPhase === 'running',
                hostConnected: this.hostConnected,
                configError: this.configError,
                onTrust: (target: string, grant: boolean) => { this.changeTrust(target, grant); },
                onAddTap: (tap: string) => { void this.addTap(tap); },
                onUntap: (tap: string) => { void this.untap(tap); },
                onExportBrewfile: () => { this.exportBrewfile(); },
                onCleanupRun: (pruneAll: boolean) => this.runCleanup(pruneAll),
                onAppearance: (value: Appearance) => { void this.changeAppearance(value); },
                onRefresh: () => { this.loadConfig(); this.loadTaps(); }
              })
            }
          }
          .width('100%').layoutWeight(1).onAreaChange((_, area) => { this.workspaceWidth = Number(area.width); })

          ConsolePanel({
            consoleText: this.consoleText,
            phase: this.taskPhase,
            label: this.taskLabel,
            history: this.consoleHistory,
            onCancel: () => { void this.doCancel(); },
            onClearHistory: () => {
              this.consoleHistory = this.consoleHistory.filter((entry: ConsoleEntry) => entry.phase === 'running');
            },
            onDismissHistory: (id: number) => {
              this.consoleHistory = this.consoleHistory.filter((entry: ConsoleEntry) => entry.id !== id);
            }
          })
        }
        .layoutWeight(1).height('100%').padding(L.md)
      }
      .width('100%').height('100%')
    }
    .width('100%').height('100%')
    .backgroundColor(C.windowBase)
  }
}
