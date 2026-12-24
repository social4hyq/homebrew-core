import { common } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@ohos.base';
import pasteboard from '@ohos.pasteboard';
import preferences from '@ohos.data.preferences';
import ConfigurationConstant from '@ohos.app.ability.ConfigurationConstant';
import uiAppearance from '@ohos.uiAppearance';
import { CommandResult, DaemonController, HOME, ServiceUnit } from '../daemon/DaemonController';

const COLOR_INK = '#142A33';
const COLOR_MUTED = '#5F7479';
const COLOR_CANVAS = '#F3F6F5';
const COLOR_SURFACE = '#FFFFFF';
const COLOR_LINE = '#DDE6E4';
const COLOR_ACCENT = '#0F766E';
const COLOR_MINT = '#14B8A6';
const COLOR_SIDEBAR = '#0E1D2A';
const COLOR_RUNNING = '#16A36A';
const COLOR_STOPPED = '#88989C';
const COLOR_WARNING = '#C77A12';
const COLOR_DANGER = '#C0392B';

interface HistoryEntry {
  time: string;
  action: string;
  target: string;
  result: string;
}

function emptyUnit(): ServiceUnit {
  return {
    name: '',
    description: '',
    source: '',
    active_state: 'inactive',
    sub_state: 'dead',
    pid: 0,
    restarts: 0,
    enabled: 'disabled',
    exec_start: [],
    log_path: ''
  };
}

@Entry
@Component
struct Index {
  @State units: ServiceUnit[] = [];
  @State selectedName: string = '';
  @State filter: string = 'all';
  @State query: string = '';
  @State logText: string = '';
  @State logQuery: string = '';
  @State logLevelFilter: string = 'all';
  @State logLineLimit: number = 80;
  @State logPaused: boolean = false;
  @State logFollow: boolean = true;
  @State logExpanded: boolean = false;
  @State logCollapsed: boolean = false;
  @State logMoreOpen: boolean = false;
  @State logFontSize: number = 11;
  @State detailTab: string = 'logs';
  @State unitViewerOpen: boolean = false;
  @State unitEditable: boolean = false;
  @State unitDeleteConfirm: boolean = false;
  @State unitEditorContent: string = '';
  @State envViewerOpen: boolean = false;
  @State newUnitOpen: boolean = false;
  @State historyOpen: boolean = false;
  @State depGraphOpen: boolean = false;
  @State historyText: string = '暂无操作历史';
  @State newUnitName: string = '';
  @State newUnitContent: string = '';
  @State templateInstanceName: string = '';
  @State unitText: string = '';
  @State envText: string = '';
  @State envFiles: string[] = [];
  @State envEditorName: string = '';
  @State envEditorContent: string = '';
  @State statusMessage: string = '就绪';
  @State startingEnabled: boolean = false;
  @State daemonPid: number = 0;
  @State daemonOwner: string = '';
  @State lastRefresh: string = '';
  @State daemonStarting: boolean = true;
  @StorageLink('harborAutoStartupState') autoStartupState: string = 'unknown';
  @StorageLink('harborDaemonError') daemonError: string = '';
  @StorageLink('harborSystemDark') systemDark: boolean = false;
  @State themeMode: string = 'system';
  @State permissionGranted: boolean = false;
  @State permissionBusy: boolean = false;
  @State waitingForGrant: boolean = false;
  @State needsRestart: boolean = false;
  @State permissionError: string = '';
  private permissionPollTimer: number = -1;
  private serviceMonitoringStarted: boolean = false;
  private daemon: DaemonController = new DaemonController();
  private refreshTimer: number = -1;
  private startupPollTimer: number = -1;
  private startupPollCount: number = 0;
  private logScroller: Scroller = new Scroller();
  private expandedLogScroller: Scroller = new Scroller();
  private historyEntries: HistoryEntry[] = [];
  private historyPrefs: preferences.Preferences | undefined = undefined;
  private logPrefs: preferences.Preferences | undefined = undefined;
  private themePrefs: preferences.Preferences | undefined = undefined;

  private readonly onRestartRequired = (): void => {
    this.stopPermissionPolling();
    this.waitingForGrant = false;
    this.needsRestart = true;
    this.permissionError = '';
  };

  private readonly onPermissionActivated = (): void => {
    this.stopPermissionPolling();
    this.permissionGranted = true;
    this.needsRestart = false;
    this.waitingForGrant = false;
    this.permissionError = '';
    this.startServiceMonitoring();
  };

  aboutToAppear(): void {
    this.loadHistory();
    this.loadLogPrefs();
    this.loadThemePrefs();
    const context = getContext(this) as common.UIAbilityContext;
    context.eventHub.on('harborRestartRequired', this.onRestartRequired);
    context.eventHub.on('harborPermissionActivated', this.onPermissionActivated);
    if (AppStorage.get<boolean>('harborPermissionActivated') === true) {
      this.onPermissionActivated();
    } else if (AppStorage.get<boolean>('harborNeedsRestart') === true) {
      this.onRestartRequired();
    } else if (this.checkAndNotify(false)) {
      this.startServiceMonitoring();
    }
  }

  aboutToDisappear(): void {
    this.stopPermissionPolling();
    const context = getContext(this) as common.UIAbilityContext;
    context.eventHub.off('harborRestartRequired', this.onRestartRequired);
    context.eventHub.off('harborPermissionActivated', this.onPermissionActivated);
    if (this.refreshTimer >= 0) {
      clearInterval(this.refreshTimer);
      this.refreshTimer = -1;
    }
    if (this.startupPollTimer >= 0) {
      clearTimeout(this.startupPollTimer);
      this.startupPollTimer = -1;
    }
  }

  onPageShow(): void {
    if (this.checkAndNotify(false)) {
      this.refresh(false);
    }
  }

  private hasWeakSandboxAccess(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
      );
      const tokenId = bundle.appInfo.accessTokenId;
      const manager = abilityAccessCtrl.createAtManager();
      if (manager.checkAccessTokenSync(tokenId, 'ohos.permission.CUSTOM_SANDBOX') !==
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
      return manager.checkAccessTokenSync(tokenId, 'ohos.permission.ACCESS_USER_FULL_DISK') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        manager.checkAccessTokenSync(tokenId, 'ohos.permission.READ_WRITE_USER_FILE') ===
          abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  private startPermissionPolling(): void {
    if (this.permissionPollTimer >= 0) {
      return;
    }
    this.permissionPollTimer = setInterval(() => {
      if (this.hasWeakSandboxAccess()) {
        this.checkAndNotify(false);
      }
    }, 1000);
  }

  private stopPermissionPolling(): void {
    if (this.permissionPollTimer >= 0) {
      clearInterval(this.permissionPollTimer);
      this.permissionPollTimer = -1;
    }
  }

  private checkAndNotify(showHint: boolean): boolean {
    if (this.hasWeakSandboxAccess()) {
      this.stopPermissionPolling();
      this.permissionGranted = true;
      this.permissionError = '';
      this.waitingForGrant = false;
      this.startServiceMonitoring();
      const context = getContext(this) as common.UIAbilityContext;
      context.eventHub.emit('harborPermissionGranted');
      return true;
    }
    this.permissionGranted = false;
    if (showHint) {
      this.permissionError = '尚未检测到已开启“允许访问全盘文件”，请确认系统设置中的开关已打开。';
    }
    return false;
  }

  private async requestFullDiskPermission(): Promise<void> {
    if (this.permissionBusy) {
      return;
    }
    this.permissionBusy = true;
    this.permissionError = '';
    const context = getContext(this) as common.UIAbilityContext;
    try {
      const result = await abilityAccessCtrl.createAtManager()
        .openPermissionOnSetting(context, 'ohos.permission.ACCESS_USER_FULL_DISK');
      if (result === abilityAccessCtrl.SelectedResult.GRANTED || this.hasWeakSandboxAccess()) {
        this.checkAndNotify(false);
      } else if (result === abilityAccessCtrl.SelectedResult.OPENED) {
        this.waitingForGrant = true;
        this.startPermissionPolling();
      }
    } catch (error) {
      const failure = error as BusinessError;
      this.permissionError = '无法打开权限设置：' +
        (failure.message ? failure.message : JSON.stringify(error));
    } finally {
      this.permissionBusy = false;
    }
  }

  private requestRestart(): void {
    const context = getContext(this) as common.UIAbilityContext;
    context.eventHub.emit('harborRestartApp');
  }

  private startServiceMonitoring(): void {
    if (this.serviceMonitoringStarted) {
      return;
    }
    this.serviceMonitoringStarted = true;
    this.refresh(true);
    this.pollDaemonStartup();
    this.refreshTimer = setInterval(() => {
      const currentSystemDark = this.detectSystemDark();
      if (currentSystemDark !== this.systemDark) {
        this.systemDark = currentSystemDark;
      }
      this.refresh(false);
    }, 5000);
  }

  private detectSystemDark(): boolean {
    try {
      return uiAppearance.getDarkMode() === uiAppearance.DarkMode.ALWAYS_DARK;
    } catch (error) {
      try {
        const context = getContext(this) as common.UIAbilityContext;
        return context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      } catch (inner) {
        return false;
      }
    }
  }

  private loadThemePrefs(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      this.themePrefs = preferences.getPreferencesSync(context, { name: 'harbor_theme' });
      const saved: string = this.themePrefs.getSync('mode', 'system') as string;
      if (saved === 'system' || saved === 'light' || saved === 'dark') {
        this.themeMode = saved;
      }
    } catch (error) {
      this.themePrefs = undefined;
    }
    this.systemDark = this.detectSystemDark();
    this.applyAppColorMode();
  }

  private saveThemePrefs(): void {
    if (this.themePrefs === undefined) {
      return;
    }
    try {
      this.themePrefs.putSync('mode', this.themeMode);
      this.themePrefs.flushSync();
    } catch (error) {
      // Ignore preference write failures; the selected theme still applies now.
    }
  }

  private applyAppColorMode(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const appContext = context.getApplicationContext();
      if (this.themeMode === 'dark') {
        appContext.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
      } else if (this.themeMode === 'light') {
        appContext.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
      } else {
        appContext.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
      }
    } catch (error) {
      // Fallback palette still follows themeMode/systemDark even if API fails.
    }
  }

  private setThemeMode(mode: string): void {
    if (mode !== 'system' && mode !== 'light' && mode !== 'dark') {
      return;
    }
    this.themeMode = mode;
    this.saveThemePrefs();
    this.applyAppColorMode();
    if (mode === 'dark') {
      this.statusMessage = '主题已切换为深色';
    } else if (mode === 'light') {
      this.statusMessage = '主题已切换为浅色';
    } else {
      this.statusMessage = '主题已切换为跟随系统';
    }
  }

  private themeModeLabel(): string {
    if (this.themeMode === 'dark') {
      return '深色';
    }
    if (this.themeMode === 'light') {
      return '浅色';
    }
    return '跟随';
  }

  private cycleThemeMode(): void {
    if (this.themeMode === 'system') {
      this.setThemeMode('light');
    } else if (this.themeMode === 'light') {
      this.setThemeMode('dark');
    } else {
      this.setThemeMode('system');
    }
  }

  private isDarkTheme(): boolean {
    return this.themeMode === 'dark' || (this.themeMode === 'system' && this.systemDark);
  }

  private darkColor(light: string): string {
    switch (light) {
      case "#142A33": return "#E8F3F2";
      case "#5F7479": return "#9AB0B5";
      case "#F3F6F5": return "#0B141A";
      case "#FFFFFF": return "#12212B";
      case "#DDE6E4": return "#223640";
      case "#0F766E": return "#2BB8A8";
      case "#14B8A6": return "#2DD4BF";
      case "#0E1D2A": return "#09151D";
      case "#16A36A": return "#34D399";
      case "#88989C": return "#93A6AC";
      case "#C77A12": return "#F0AD4E";
      case "#C0392B": return "#F87171";
      case "#162F3D": return "#10232E";
      case "#16303D": return "#122D38";
      case "#193340": return "#132A34";
      case "#1B4B52": return "#17454C";
      case "#1E3A8A": return "#93C5FD";
      case "#223B6B": return "#BFD6FF";
      case "#245A5F": return "#2C6670";
      case "#2563EB": return "#4F8DF7";
      case "#4B5563": return "#C3D2D8";
      case "#4B646C": return "#5C7A83";
      case "#4CE0B8": return "#4CE0B8";
      case "#6F8E96": return "#82A0A8";
      case "#79C7BE": return "#3E9A91";
      case "#7B8F94": return "#8FA7AC";
      case "#7C4A03": return "#F5B95B";
      case "#88A2A9": return "#8FAAB0";
      case "#8A4B00": return "#FFC46B";
      case "#8A5A1A": return "#F0C680";
      case "#8A9A9E": return "#7F989E";
      case "#8B1E14": return "#FFB3AA";
      case "#8BA7AE": return "#9BB6BC";
      case "#9AA8AB": return "#7C9198";
      case "#9EB0B4": return "#6F868E";
      case "#A84235": return "#F2A198";
      case "#B45309": return "#F5B041";
      case "#B8C9CE": return "#B4C7CC";
      case "#BFDBFE": return "#2C4A6B";
      case "#D7E8E6": return "#D9EAE8";
      case "#D8F7F1": return "#D8F7F1";
      case "#DBEAFE": return "#1E3A5F";
      case "#E3F4EC": return "#163A2D";
      case "#E4F2EF": return "#1B353B";
      case "#E5E7EB": return "#2A3A43";
      case "#E6ECEB": return "#2A3A42";
      case "#E7F0EF": return "#1B303A";
      case "#E8F5F2": return "#173B38";
      case "#EDF1F1": return "#24343D";
      case "#EFF6FF": return "#172B3F";
      case "#F0D39A": return "#6B4E22";
      case "#F1F6F5": return "#172A34";
      case "#F2FBF9": return "#F0FAF8";
      case "#F5B7B1": return "#7A3A35";
      case "#F5C77E": return "#F5C77E";
      case "#F9E4E1": return "#3F2320";
      case "#FBF1DF": return "#3A2E18";
      case "#FDE9C8": return "#4A3415";
      case "#FDECEA": return "#3A1E1C";
      case "#FF8A80": return "#FF8A80";
      case "#FFD180": return "#FFD180";
      case "#FFF6E5": return "#352914";
      default: return "";
    }
  }

  private color(light: string): string {
    if (!this.isDarkTheme()) {
      return light;
    }
    const dark = this.darkColor(light);
    return dark.length > 0 ? dark : light;
  }

  private loadLogPrefs(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      this.logPrefs = preferences.getPreferencesSync(context, { name: 'harbor_log' });
      const limit: number = this.logPrefs.getSync('lineLimit', 80) as number;
      if (limit === 80 || limit === 200 || limit === 500) {
        this.logLineLimit = limit;
      }
      const level: string = this.logPrefs.getSync('levelFilter', 'all') as string;
      if (level === 'all' || level === 'error' || level === 'warn') {
        this.logLevelFilter = level;
      }
      const font: number = this.logPrefs.getSync('fontSize', 11) as number;
      if (font >= 9 && font <= 18) {
        this.logFontSize = font;
      }
      this.logFollow = this.logPrefs.getSync('follow', true) as boolean;
      this.logCollapsed = this.logPrefs.getSync('collapsed', false) as boolean;
    } catch (error) {
      this.logPrefs = undefined;
    }
  }

  private saveLogPrefs(): void {
    if (this.logPrefs === undefined) {
      return;
    }
    try {
      this.logPrefs.putSync('lineLimit', this.logLineLimit);
      this.logPrefs.putSync('levelFilter', this.logLevelFilter);
      this.logPrefs.putSync('fontSize', this.logFontSize);
      this.logPrefs.putSync('follow', this.logFollow);
      this.logPrefs.putSync('collapsed', this.logCollapsed);
      this.logPrefs.flushSync();
    } catch (error) {
      // Ignore preference write failures; controls still work for this session.
    }
  }

  private logLineColor(line: string): string {
    const lower = line.toLowerCase();
    if (lower.includes('error') || lower.includes('fail') ||
      lower.includes('exception') || lower.includes('fatal') ||
      lower.includes('panic') || lower.includes('traceback') ||
      line.includes('失败') || line.includes('错误')) {
      return this.color('#FF8A80');
    }
    if (lower.includes('warn') || line.includes('警告')) {
      return this.color('#FFD180');
    }
    return this.color('#D7E8E6');
  }

  private logDisplayLines(): string[] {
    const text = this.logDisplayText();
    if (text.length === 0) {
      return ['暂无日志输出'];
    }
    return text.split('\n');
  }

  private formatHistory(): string {
    if (this.historyEntries.length === 0) {
      return '暂无操作历史';
    }
    const lines: string[] = [];
    for (let i = 0; i < this.historyEntries.length; i++) {
      const e = this.historyEntries[i];
      lines.push('[' + e.time + '] ' + e.action + ' ' + e.target + ' → ' + e.result);
    }
    return lines.join('\n');
  }

  private loadHistory(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      this.historyPrefs = preferences.getPreferencesSync(context, { name: 'harbor_history' });
      const raw: string = this.historyPrefs.getSync('entries', '[]') as string;
      const parsed: HistoryEntry[] = JSON.parse(raw) as HistoryEntry[];
      if (parsed !== undefined && parsed !== null) {
        this.historyEntries = parsed.slice(0, 100);
      }
    } catch (error) {
      this.historyEntries = [];
    }
    this.historyText = this.formatHistory();
  }

  private persistHistory(): void {
    if (this.historyPrefs === undefined) {
      return;
    }
    try {
      this.historyPrefs.putSync('entries', JSON.stringify(this.historyEntries));
      this.historyPrefs.flushSync();
    } catch (error) {
      // Ignore persistence errors; history remains available in memory.
    }
  }

  private recordHistory(action: string, target: string, result: string): void {
    const now = new Date();
    const hh = now.getHours() < 10 ? '0' + now.getHours() : '' + now.getHours();
    const mm = now.getMinutes() < 10 ? '0' + now.getMinutes() : '' + now.getMinutes();
    const ss = now.getSeconds() < 10 ? '0' + now.getSeconds() : '' + now.getSeconds();
    const entry: HistoryEntry = {
      time: hh + ':' + mm + ':' + ss,
      action: action,
      target: target,
      result: result
    };
    this.historyEntries = [entry].concat(this.historyEntries).slice(0, 100);
    this.historyText = this.formatHistory();
    this.persistHistory();
  }

  private clearHistory(): void {
    this.historyEntries = [];
    this.historyText = '暂无操作历史';
    this.persistHistory();
    this.statusMessage = '已清空操作历史';
  }

  private openHistory(): void {
    this.logExpanded = false;
    this.unitViewerOpen = false;
    this.envViewerOpen = false;
    this.newUnitOpen = false;
    this.depGraphOpen = false;
    this.historyOpen = true;
  }

  private openDependencyGraph(): void {
    this.logExpanded = false;
    this.unitViewerOpen = false;
    this.envViewerOpen = false;
    this.newUnitOpen = false;
    this.historyOpen = false;
    this.depGraphOpen = true;
  }

  private reverseDependencyNames(names: string[] | undefined, field: string): string[] {
    const result: string[] = [];
    const needle = this.selectedName;
    for (let i = 0; i < this.units.length; i++) {
      const unit = this.units[i];
      const deps: string[] | undefined = field === 'requires' ? unit.requires : unit.after;
      if (deps === undefined) {
        continue;
      }
      for (let j = 0; j < deps.length; j++) {
        if (deps[j] === needle) {
          result.push(unit.name);
          break;
        }
      }
    }
    if (names === undefined) {
      return result;
    }
    return result;
  }

  private dependencyGraphText(): string {
    const unit = this.selectedUnit();
    const requiredBy = this.reverseDependencyNames(unit.requires, 'requires');
    const followedBy = this.reverseDependencyNames(unit.after, 'after');
    const lines: string[] = [];
    lines.push('服务：' + unit.name);
    lines.push('');
    lines.push('Requires 依赖（硬依赖）：' + this.dependencyText(unit.requires));
    lines.push('被 Requires（依赖此服务）：' + (requiredBy.length > 0 ? requiredBy.join('、') : '—'));
    lines.push('');
    lines.push('After 启动顺序：' + this.dependencyText(unit.after));
    lines.push('后续启动（After 此服务）：' + (followedBy.length > 0 ? followedBy.join('、') : '—'));
    return lines.join('\n');
  }

  private actionLabel(action: string): string {
    if (action === 'start') {
      return '启动服务';
    }
    if (action === 'stop') {
      return '停止服务';
    }
    if (action === 'restart') {
      return '重启服务';
    }
    if (action === 'enable') {
      return '启用自启';
    }
    if (action === 'disable') {
      return '禁用自启';
    }
    return action;
  }

  private pollDaemonStartup(): void {
    if (this.daemon.pid() > 0) {
      this.refresh(true);
      return;
    }
    if (this.daemonError.length > 0) {
      this.daemonStarting = false;
      this.refresh(true);
      return;
    }
    if (this.startupPollCount >= 40) {
      this.daemonStarting = false;
      this.refresh(true);
      return;
    }
    this.startupPollCount++;
    this.startupPollTimer = setTimeout(() => {
      this.startupPollTimer = -1;
      this.pollDaemonStartup();
    }, 250);
  }

  private openAutoStartSettings(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      context.startAbility({
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: 'application_settings'
      }).then(() => {
        this.statusMessage = '已打开设置：应用启动管理 → 添加应用 → 服务坞';
      }).catch((error: BusinessError) => {
        this.statusMessage = '打开设置失败，请手动进入 设置 → 应用和元服务 → 应用启动管理';
      });
    } catch (error) {
      this.statusMessage = '打开设置失败，请手动进入 设置 → 应用和元服务 → 应用启动管理';
    }
  }

  private autoStartupLabel(): string {
    if (this.autoStartupState === 'enabled') {
      return '已开启';
    }
    if (this.autoStartupState === 'disabled') {
      return '未开启';
    }
    if (this.autoStartupState === 'unsupported') {
      return '设备不支持';
    }
    return '检测中…';
  }

  private autoStartupMark(): string {
    if (this.autoStartupState === 'enabled') {
      return '●';
    }
    if (this.autoStartupState === 'disabled') {
      return '!';
    }
    return '○';
  }

  private autoStartupColor(): string {
    if (this.autoStartupState === 'enabled') {
      return this.color('#4CE0B8');
    }
    if (this.autoStartupState === 'disabled') {
      return this.color('#F5C77E');
    }
    return this.color('#8BA7AE');
  }

  private refresh(showMessage: boolean): void {
    const previousPid = this.daemonPid;
    const pid = this.daemon.pid();
    this.daemonPid = pid;
    this.daemonOwner = pid > 0 ? this.daemon.ownerText() : '';
    if (pid > 0) {
      this.daemonStarting = false;
      this.startupPollCount = 0;
      this.units = this.daemon.listUnits();
    } else {
      this.units = [];
    }
    if (this.selectedName.length === 0 || !this.findUnit(this.selectedName)) {
      if (this.units.length > 0) {
        this.selectedName = this.units[0].name;
      } else {
        this.selectedName = '';
      }
    }
    this.loadLog();
    const now = new Date();
    const hh = now.getHours() < 10 ? '0' + now.getHours() : '' + now.getHours();
    const mm = now.getMinutes() < 10 ? '0' + now.getMinutes() : '' + now.getMinutes();
    const ss = now.getSeconds() < 10 ? '0' + now.getSeconds() : '' + now.getSeconds();
    this.lastRefresh = hh + ':' + mm + ':' + ss;
    if (showMessage) {
      if (this.daemonPid > 0) {
        this.statusMessage = '已刷新 ' + this.units.length + ' 个服务';
      } else if (this.daemonStarting) {
        this.statusMessage = '正在启动服务管理器…';
      } else if (this.daemonError.length > 0) {
        this.statusMessage = '守护进程启动失败';
      } else {
        this.statusMessage = '守护进程未运行';
      }
    } else if (previousPid <= 0 && pid > 0) {
      this.statusMessage = '已刷新 ' + this.units.length + ' 个服务';
    }
  }

  private findUnit(name: string): ServiceUnit | undefined {
    for (const unit of this.units) {
      if (unit.name === name) {
        return unit;
      }
    }
    return undefined;
  }

  private selectedUnit(): ServiceUnit {
    const found = this.findUnit(this.selectedName);
    if (found !== undefined) {
      return found;
    }
    if (this.units.length > 0) {
      return this.units[0];
    }
    return emptyUnit();
  }

  private loadLog(force: boolean = false): void {
    if (!force && this.logPaused) {
      return;
    }
    if (this.units.length === 0 || this.selectedName.length === 0) {
      this.logText = '';
      return;
    }
    const unit = this.selectedUnit();
    this.logText = this.daemon.readLogTail(unit, this.logLineLimit);
    if (this.logFollow) {
      setTimeout(() => {
        if (this.logExpanded) {
          this.expandedLogScroller.scrollEdge(Edge.Bottom);
        } else {
          this.logScroller.scrollEdge(Edge.Bottom);
        }
      }, 60);
    }
  }

  private logLineLevelMatches(line: string): boolean {
    if (this.logLevelFilter === 'all') {
      return true;
    }
    const lower = line.toLowerCase();
    const isError = lower.includes('error') || lower.includes('fail') ||
      lower.includes('exception') || lower.includes('fatal') ||
      lower.includes('panic') || lower.includes('traceback') ||
      line.includes('失败') || line.includes('错误');
    if (this.logLevelFilter === 'error') {
      return isError;
    }
    if (this.logLevelFilter === 'warn') {
      return isError || lower.includes('warn') || line.includes('警告');
    }
    return true;
  }

  private logDisplayText(): string {
    if (this.logText.length === 0) {
      return '暂无日志输出';
    }
    const keyword = this.logQuery.trim().toLowerCase();
    if (keyword.length === 0 && this.logLevelFilter === 'all') {
      return this.logText;
    }
    const lines = this.logText.split('\n');
    const matched: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      if (!this.logLineLevelMatches(lines[i])) {
        continue;
      }
      if (keyword.length > 0 && !lines[i].toLowerCase().includes(keyword)) {
        continue;
      }
      matched.push(lines[i]);
    }
    if (matched.length === 0) {
      return '没有匹配的日志行';
    }
    return matched.join('\n');
  }

  private logMatchCount(): number {
    const keyword = this.logQuery.trim().toLowerCase();
    if (this.logText.length === 0) {
      return 0;
    }
    if (keyword.length === 0 && this.logLevelFilter === 'all') {
      return 0;
    }
    const lines = this.logText.split('\n');
    let count = 0;
    for (let i = 0; i < lines.length; i++) {
      if (!this.logLineLevelMatches(lines[i])) {
        continue;
      }
      if (keyword.length > 0 && !lines[i].toLowerCase().includes(keyword)) {
        continue;
      }
      count++;
    }
    return count;
  }

  private logMetaText(): string {
    const total = this.logText.length === 0 ? 0 : this.logText.split('\n').length;
    if (this.logQuery.trim().length > 0 || this.logLevelFilter !== 'all') {
      return '匹配 ' + this.logMatchCount() + ' / ' + total + ' 行';
    }
    return '最后 ' + this.logLineLimit + ' 行';
  }

  private copyText(text: string, label: string): void {
    if (text.length === 0) {
      this.statusMessage = '没有可复制的内容';
      return;
    }
    pasteboard.getSystemPasteboard()
      .setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text))
      .then(() => {
        this.statusMessage = '已复制' + label + '到剪贴板';
      })
      .catch((error: BusinessError) => {
        this.statusMessage = '复制失败：' + JSON.stringify(error);
      });
  }

  private selectUnit(unit: ServiceUnit): void {
    this.selectedName = unit.name;
    this.templateInstanceName = '';
    this.logMoreOpen = false;
    this.loadLog(true);
  }

  private isTemplateUnit(unit: ServiceUnit): boolean {
    return unit.template === true || unit.name.indexOf('@.') >= 0;
  }

  private isTimerUnit(unit: ServiceUnit): boolean {
    return unit.kind === 'timer' || unit.name.endsWith('.timer');
  }

  private timerTargetText(unit: ServiceUnit): string {
    if (unit.timer_unit === undefined || unit.timer_unit === null || unit.timer_unit.length === 0) {
      return '—';
    }
    return unit.timer_unit;
  }

  private timerNextText(unit: ServiceUnit): string {
    const next = unit.timer_next_seconds;
    if (next === undefined || next === null) {
      return '未安排';
    }
    if (next <= 0.05) {
      return '即将触发';
    }
    const total = Math.ceil(next);
    if (total >= 3600) {
      return Math.floor(total / 3600) + 'h ' + Math.floor((total % 3600) / 60) + 'm';
    }
    if (total >= 60) {
      return Math.floor(total / 60) + 'm ' + (total % 60) + 's';
    }
    return total + 's';
  }

  private runTemplateInstance(unit: ServiceUnit, enable: boolean): void {
    const instance = this.templateInstanceName.trim();
    if (instance.length === 0) {
      this.statusMessage = '请输入实例名称';
      return;
    }
    if (!/^[A-Za-z0-9_.:-]+$/.test(instance)) {
      this.statusMessage = '实例名称只能包含字母、数字、点、下划线、冒号和短横线';
      return;
    }
    const fullName = unit.name.replace('@.', '@' + instance + '.');
    const startResult = this.daemon.startUnit(fullName);
    if (startResult.code !== 0) {
      const failure = startResult.output.length > 0 ? startResult.output : fullName;
      this.statusMessage = '启动实例失败：' + failure;
      this.recordHistory('启动模板实例', fullName, '失败：' + failure);
      return;
    }
    let message = '已启动实例：' + fullName;
    let resultText = '成功';
    if (enable) {
      const enableResult = this.daemon.enableUnit(fullName);
      if (enableResult.code === 0) {
        message += '，已设置开机自启';
        resultText = '已启动并启用';
      } else {
        message += '，启用失败：' + enableResult.output;
        resultText = '已启动，启用失败';
      }
    }
    this.statusMessage = message;
    this.recordHistory(enable ? '启动并启用模板实例' : '启动模板实例', fullName, resultText);
    this.refresh(false);
    this.selectedName = fullName;
    this.templateInstanceName = '';
    this.loadLog(true);
  }

  private clearCurrentLog(): void {
    if (this.units.length === 0 || this.selectedName.length === 0) {
      return;
    }
    const unit = this.selectedUnit();
    const result = this.daemon.clearUnitLog(unit);
    if (result.code === 0) {
      this.statusMessage = '已清空日志：' + unit.name;
      this.recordHistory('清空日志', unit.name, '成功');
      this.loadLog(true);
    } else {
      this.statusMessage = '清空日志失败：' + result.output;
      this.recordHistory('清空日志', unit.name, '失败：' + result.output);
    }
  }

  private openNewUnit(): void {
    this.newUnitName = '';
    this.newUnitContent = '[Unit]\nDescription=New Service\n\n[Service]\nExecStart=/bin/sh -c "echo hello; sleep 30"\nRestart=on-failure\nRestartSec=2\n\n[Install]\nWantedBy=default.target\n';
    this.unitViewerOpen = false;
    this.envViewerOpen = false;
    this.logExpanded = false;
    this.newUnitOpen = true;
  }

  private createNewUnit(enable: boolean): void {
    const result = this.daemon.createUnitFile(this.newUnitName, this.newUnitContent);
    if (result.code !== 0) {
      this.statusMessage = '创建服务失败：' + result.output;
      this.recordHistory('新建服务', this.newUnitName, '失败：' + result.output);
      return;
    }
    const createdName = result.output;
    const reload = this.daemon.reloadDaemonConfiguration();
    let message = reload.code === 0
      ? '已创建并重载服务：' + createdName
      : '已创建 ' + createdName + '，但重载失败：' + reload.output;
    if (enable && reload.code === 0) {
      const enableResult = this.daemon.enableUnit(createdName);
      if (enableResult.code === 0) {
        message += '，已设置开机自启';
      } else {
        message += '，启用失败：' + enableResult.output;
      }
    }
    this.statusMessage = message;
    this.recordHistory('新建服务', createdName, enable ? '已创建并启用' : '已创建');
    this.newUnitOpen = false;
    this.refresh(false);
    this.selectedName = createdName;
    this.loadLog(true);
  }

  private openUnitViewer(unit: ServiceUnit): void {
    const text = this.daemon.readUnitFile(unit);
    this.unitText = text;
    this.unitEditorContent = text;
    this.unitEditable = this.daemon.isUnitEditable(unit);
    this.unitDeleteConfirm = false;
    this.depGraphOpen = false;
    this.envViewerOpen = false;
    this.logExpanded = false;
    this.unitViewerOpen = true;
  }

  private deleteCurrentUnit(unit: ServiceUnit): void {
    this.daemon.disableUnit(unit.name);
    const result = this.daemon.deleteUnitFile(unit);
    if (result.code !== 0) {
      this.statusMessage = '删除服务失败：' + result.output;
      this.recordHistory('删除服务', unit.name, '失败：' + result.output);
      return;
    }
    this.recordHistory('删除服务', unit.name, '成功');
    const reload = this.daemon.reloadDaemonConfiguration();
    this.unitDeleteConfirm = false;
    this.unitViewerOpen = false;
    this.selectedName = '';
    this.statusMessage = reload.code === 0
      ? '已删除服务：' + unit.name
      : '已删除 ' + unit.name + '，但重载失败：' + reload.output;
    this.refresh(false);
  }

  private saveCurrentUnit(unit: ServiceUnit): void {
    const result = this.daemon.saveUnitFile(unit, this.unitEditorContent);
    if (result.code !== 0) {
      this.statusMessage = '保存 Unit 失败：' + result.output;
      this.recordHistory('保存 Unit', unit.name, '失败：' + result.output);
      return;
    }
    this.recordHistory('保存 Unit', unit.name, '成功');
    const reload = this.daemon.reloadDaemonConfiguration();
    if (reload.code !== 0) {
      this.statusMessage = '已保存 Unit，但重载失败：' + reload.output;
    } else {
      this.statusMessage = '已保存并重载 Unit：' + unit.name;
    }
    this.unitText = this.daemon.readUnitFile(unit);
    this.refresh(false);
  }

  private reloadEnvViewer(): void {
    this.envFiles = this.daemon.listEnvironmentFiles();
    this.envText = this.daemon.readManagerEnvironmentInfo();
  }

  private selectEnvFile(name: string): void {
    this.envEditorName = name;
    this.envEditorContent = this.daemon.readEnvironmentFile(name);
  }

  private newEnvFile(): void {
    this.envEditorName = '99-custom.conf';
    this.envEditorContent = '# KEY=VALUE\n';
  }

  private saveEnvFile(): void {
    const result = this.daemon.saveEnvironmentFile(this.envEditorName.trim(), this.envEditorContent);
    if (result.code !== 0) {
      this.statusMessage = '保存环境配置失败：' + result.output;
      this.recordHistory('保存环境变量', this.envEditorName.trim(), '失败：' + result.output);
      return;
    }
    this.recordHistory('保存环境变量', this.envEditorName.trim(), '成功');
    this.envEditorName = this.envEditorName.trim();
    const reload = this.daemon.reloadDaemonConfiguration();
    if (reload.code !== 0) {
      this.statusMessage = '已保存，但重载失败：' + reload.output;
    } else {
      this.statusMessage = '已保存环境配置并重载：' + this.envEditorName;
    }
    this.reloadEnvViewer();
  }

  private openEnvViewer(): void {
    this.reloadEnvViewer();
    if (this.envEditorName.length === 0) {
      if (this.envFiles.length > 0) {
        this.selectEnvFile(this.envFiles[0]);
      } else {
        this.newEnvFile();
      }
    }
    this.unitViewerOpen = false;
    this.logExpanded = false;
    this.envViewerOpen = true;
  }

  private runAction(action: string, name: string): void {
    let result: CommandResult;
    if (action === 'start') {
      result = this.daemon.startUnit(name);
    } else if (action === 'stop') {
      result = this.daemon.stopUnit(name);
    } else if (action === 'restart') {
      result = this.daemon.restartUnit(name);
    } else if (action === 'enable') {
      result = this.daemon.enableUnit(name);
    } else if (action === 'disable') {
      result = this.daemon.disableUnit(name);
    } else {
      result = { code: 1, output: '未知操作' };
    }
    if (result.code === 0) {
      this.statusMessage = '已完成操作：' + name;
      this.recordHistory(this.actionLabel(action), name, '成功');
    } else {
      const failure = result.output.length > 0 ? result.output : name;
      this.statusMessage = '操作失败：' + failure;
      this.recordHistory(this.actionLabel(action), name, '失败：' + failure);
    }
    this.refresh(false);
  }

  private startAllEnabled(): void {
    const pendingBefore = this.pendingEnabledCount();
    if (pendingBefore === 0) {
      this.statusMessage = '已启用服务均处于运行状态';
      this.refresh(false);
      return;
    }
    this.startingEnabled = true;
    const result = this.daemon.startEnabled();
    this.startingEnabled = false;
    this.refresh(false);
    const pendingAfter = this.pendingEnabledCount();
    if (result.code === 0) {
      const started = pendingBefore - pendingAfter;
      if (pendingAfter === 0) {
        this.statusMessage = '已启动 ' + started + ' 个已启用服务';
        this.recordHistory('启动全部已启用服务', 'all', '成功（' + started + ' 个）');
      } else {
        this.statusMessage = '已启动 ' + started + ' 个，仍有 ' + pendingAfter + ' 个未运行';
        this.recordHistory('启动全部已启用服务', 'all', '部分成功');
      }
    } else {
      const failure = result.output.length > 0 ? result.output : '未知错误';
      this.statusMessage = '启动失败：' + failure;
      this.recordHistory('启动全部已启用服务', 'all', '失败：' + failure);
    }
  }

  private unitSourceLabel(unit: ServiceUnit): string {
    if (unit.source.startsWith(HOME + '/.config/systemd/user')) {
      return '用户';
    }
    if (unit.source.indexOf('/.harmonybrew/') >= 0 || unit.source.indexOf('/opt/harmonybrew/') >= 0 ||
      unit.source.indexOf('/opt/homebrew/') >= 0) {
      return 'Homebrew';
    }
    return '外部';
  }

  private isReadOnlyUnit(unit: ServiceUnit): boolean {
    return !this.daemon.isUnitEditable(unit);
  }

  private countReadOnly(): number {
    let count = 0;
    for (const unit of this.units) {
      if (this.isReadOnlyUnit(unit)) {
        count++;
      }
    }
    return count;
  }

  private filterCount(key: string): number {
    if (key === 'all') {
      return this.units.length;
    }
    if (key === 'active') {
      return this.countActive();
    }
    if (key === 'stopped') {
      return this.countStopped();
    }
    if (key === 'enabled') {
      return this.countEnabled();
    }
    if (key === 'failed') {
      return this.countFailed();
    }
    if (key === 'readonly') {
      return this.countReadOnly();
    }
    return 0;
  }

  private filteredUnits(): ServiceUnit[] {
    const keyword = this.query.trim().toLowerCase();
    return this.units.filter((unit: ServiceUnit) => {
      let matchFilter = true;
      if (this.filter === 'active') {
        matchFilter = unit.active_state === 'active' || unit.active_state === 'activating';
      } else if (this.filter === 'stopped') {
        matchFilter = unit.active_state === 'inactive' || unit.active_state === 'deactivating';
      } else if (this.filter === 'enabled') {
        matchFilter = unit.enabled === 'enabled';
      } else if (this.filter === 'failed') {
        matchFilter = unit.active_state === 'failed';
      } else if (this.filter === 'readonly') {
        matchFilter = this.isReadOnlyUnit(unit);
      }
      if (!matchFilter) {
        return false;
      }
      if (keyword.length === 0) {
        return true;
      }
      const command = unit.exec_start.join(' ').toLowerCase();
      return unit.name.toLowerCase().includes(keyword) ||
        unit.description.toLowerCase().includes(keyword) ||
        command.includes(keyword);
    });
  }

  private countActive(): number {
    let count = 0;
    for (const unit of this.units) {
      if (unit.active_state === 'active') {
        count++;
      }
    }
    return count;
  }

  private countStopped(): number {
    let count = 0;
    for (const unit of this.units) {
      if (unit.active_state === 'inactive' || unit.active_state === 'deactivating') {
        count++;
      }
    }
    return count;
  }

  private countEnabled(): number {
    let count = 0;
    for (const unit of this.units) {
      if (unit.enabled === 'enabled') {
        count++;
      }
    }
    return count;
  }

  private countFailed(): number {
    let count = 0;
    for (const unit of this.units) {
      if (unit.active_state === 'failed') {
        count++;
      }
    }
    return count;
  }

  private pendingEnabledCount(): number {
    let count = 0;
    for (const unit of this.units) {
      if (unit.enabled === 'enabled' && unit.active_state !== 'active' && unit.active_state !== 'activating') {
        count++;
      }
    }
    return count;
  }

  private startEnabledButtonLabel(): string {
    if (this.startingEnabled) {
      return '启动中…';
    }
    const pending = this.pendingEnabledCount();
    if (pending === 0) {
      return '已启用服务均运行';
    }
    return '启动已启用服务 (' + pending + ')';
  }

  private filterTitle(): string {
    if (this.filter === 'active') {
      return '运行中的服务';
    }
    if (this.filter === 'stopped') {
      return '已停止的服务';
    }
    if (this.filter === 'enabled') {
      return '开机自启服务';
    }
    if (this.filter === 'failed') {
      return '异常服务';
    }
    if (this.filter === 'readonly') {
      return '只读 Unit';
    }
    return '全部服务';
  }

  private statusLabel(unit: ServiceUnit): string {
    if (unit.active_state === 'active') {
      return '运行中';
    }
    if (unit.active_state === 'activating') {
      return '重启中';
    }
    if (unit.active_state === 'deactivating') {
      return '停止中';
    }
    if (unit.active_state === 'failed') {
      return '失败';
    }
    return '已停止';
  }

  private statusColor(unit: ServiceUnit): string {
    if (unit.active_state === 'active') {
      return this.color(COLOR_RUNNING);
    }
    if (unit.active_state === 'activating' || unit.active_state === 'deactivating') {
      return this.color(COLOR_WARNING);
    }
    if (unit.active_state === 'failed') {
      return this.color(COLOR_DANGER);
    }
    return this.color(COLOR_STOPPED);
  }

  private statusSoftColor(unit: ServiceUnit): string {
    if (unit.active_state === 'active') {
      return this.color('#E3F4EC');
    }
    if (unit.active_state === 'activating' || unit.active_state === 'deactivating') {
      return this.color('#FBF1DF');
    }
    if (unit.active_state === 'failed') {
      return this.color('#F9E4E1');
    }
    return this.color('#EDF1F1');
  }

  private statusMark(unit: ServiceUnit): string {
    if (unit.active_state === 'active') {
      return '●';
    }
    if (unit.active_state === 'activating' || unit.active_state === 'deactivating') {
      return '◐';
    }
    if (unit.active_state === 'failed') {
      return '!';
    }
    return '○';
  }

  private enabledLabel(unit: ServiceUnit): string {
    return unit.enabled === 'enabled' ? '开机自启' : '手动启动';
  }

  private commandText(unit: ServiceUnit): string {
    if (unit.exec_start.length === 0) {
      return '—';
    }
    return unit.exec_start.join(' ');
  }

  private pidText(unit: ServiceUnit): string {
    return unit.pid > 0 ? '' + unit.pid : '—';
  }

  private dependencyText(items: string[] | undefined): string {
    if (items === undefined || items.length === 0) {
      return '—';
    }
    return items.join('、');
  }

  private uptimeText(unit: ServiceUnit): string {
    const seconds = unit.uptime_seconds;
    if (seconds === undefined || seconds === null || seconds < 0) {
      return '—';
    }
    const total = Math.floor(seconds);
    const days = Math.floor(total / 86400);
    const hours = Math.floor((total % 86400) / 3600);
    const minutes = Math.floor((total % 3600) / 60);
    const secs = total % 60;
    if (days > 0) {
      return days + 'd ' + hours + 'h';
    }
    if (hours > 0) {
      return hours + 'h ' + minutes + 'm';
    }
    if (minutes > 0) {
      return minutes + 'm ' + secs + 's';
    }
    return secs + 's';
  }

  private memoryText(unit: ServiceUnit): string {
    const bytes = unit.memory_bytes;
    if (bytes === undefined || bytes === null || bytes < 0) {
      return '—';
    }
    if (bytes >= 1073741824) {
      return (bytes / 1073741824).toFixed(1) + ' GB';
    }
    if (bytes >= 1048576) {
      return (bytes / 1048576).toFixed(1) + ' MB';
    }
    if (bytes >= 1024) {
      return (bytes / 1024).toFixed(1) + ' KB';
    }
    return bytes + ' B';
  }

  private exitText(unit: ServiceUnit): string {
    if (unit.exit_code === undefined || unit.exit_code === null) {
      return '—';
    }
    return '' + unit.exit_code;
  }

  private daemonStatusLabel(): string {
    if (this.daemonPid <= 0) {
      if (this.daemonError.length > 0) {
        return '守护进程启动失败';
      }
      return this.daemonStarting ? '正在启动守护进程…' : '守护进程未运行';
    }
    if (this.daemonOwner === 'hap') {
      return 'Harbor 后台托管中';
    }
    return '外部守护进程中';
  }

  private daemonDetailText(): string {
    if (this.daemonPid > 0) {
      return 'PID ' + this.daemonPid;
    }
    if (this.daemonError.length > 0) {
      return this.daemonError;
    }
    return this.daemonStarting ? '正在等待 systemd-userd 就绪' : '未检测到 systemd-userd';
  }

  @Builder
  filterItem(key: string, label: string) {
    Row() {
      Text(label)
        .fontSize(14)
        .fontColor(this.filter === key ? '#FFFFFF' : this.color('#B8C9CE'))
        .fontWeight(this.filter === key ? FontWeight.Medium : FontWeight.Normal)
      Blank()
      Text('' + this.filterCount(key))
        .fontSize(12)
        .fontColor(this.filter === key ? this.color('#D8F7F1') : this.color('#88A2A9'))
        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
        .backgroundColor(this.filter === key ? this.color('#245A5F') : this.color('#193340'))
        .borderRadius(10)
    }
    .width('100%')
    .height(38)
    .padding({ left: 12, right: 10 })
    .borderRadius(10)
    .backgroundColor(this.filter === key ? this.color('#1B4B52') : Color.Transparent)
    .onClick(() => {
      this.filter = key;
    })
  }

  @Builder
  statCard(label: string, value: number, color: string, hint: string) {
    Column({ space: 4 }) {
      Row() {
        Text(label)
          .fontSize(12)
          .fontColor(this.color(COLOR_MUTED))
        Blank()
        Text(hint)
          .fontSize(11)
          .fontColor(color)
      }
      .width('100%')
      Text('' + value)
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor(color)
        .width('100%')
    }
    .layoutWeight(1)
    .padding(14)
    .backgroundColor(this.color(COLOR_SURFACE))
    .borderRadius(14)
    .border({ width: 1, color: this.color(COLOR_LINE) })
  }

  private serviceRowKey(unit: ServiceUnit): string {
    return unit.name + '|' + unit.description + '|' + unit.source + '|' +
      unit.active_state + '|' + unit.sub_state + '|' + unit.enabled + '|' +
      unit.pid + '|' + (unit.kind ?? 'service') + '|' + (unit.template === true ? '1' : '0');
  }

  @Builder
  serviceRow(unit: ServiceUnit) {
    Row({ space: 10 }) {
      Column() {
        Text(this.statusMark(unit))
          .fontSize(16)
          .fontColor(this.statusColor(unit))
      }
      .width(22)
      .justifyContent(FlexAlign.Center)

      Column({ space: 5 }) {
        Row({ space: 8 }) {
          Text(unit.name.endsWith('.service') ? unit.name.substring(0, unit.name.length - 8) : unit.name)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color(COLOR_INK))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.unitSourceLabel(unit) !== '用户') {
            Text(this.unitSourceLabel(unit))
              .fontSize(10)
              .fontColor(this.color('#4B5563'))
              .backgroundColor(this.color('#E5E7EB'))
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(6)
          }
          if (this.isTimerUnit(unit)) {
            Text('定时器')
              .fontSize(10)
              .fontColor(this.color('#1E3A8A'))
              .backgroundColor(this.color('#DBEAFE'))
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(6)
          }
          if (this.isTemplateUnit(unit)) {
            Text('模板')
              .fontSize(10)
              .fontColor(this.color('#7C4A03'))
              .backgroundColor(this.color('#FDE9C8'))
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(6)
          }
          Text(this.statusLabel(unit))
            .fontSize(11)
            .fontColor(this.statusColor(unit))
            .backgroundColor(this.statusSoftColor(unit))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(9)
        }
        .width('100%')
        Text(unit.description)
          .fontSize(12)
          .fontColor(this.color(COLOR_MUTED))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row({ space: 8 }) {
          Text(unit.enabled === 'enabled' ? '自启' : '手动')
            .fontSize(10)
            .fontColor(unit.enabled === 'enabled' ? this.color(COLOR_ACCENT) : this.color(COLOR_STOPPED))
            .backgroundColor(unit.enabled === 'enabled' ? this.color('#E3F4EC') : this.color('#EDF1F1'))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(6)
          Text(unit.pid > 0 ? 'PID ' + unit.pid : unit.sub_state)
            .fontSize(11)
            .fontColor(this.color('#7B8F94'))
        }
        .width('100%')
      }
      .layoutWeight(1)
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.selectedName === unit.name ? this.color('#E8F5F2') : this.color(COLOR_SURFACE))
    .borderRadius(12)
    .border({
      width: 1,
      color: this.selectedName === unit.name ? this.color('#79C7BE') : this.color(COLOR_LINE)
    })
    .onClick(() => {
      this.selectUnit(unit);
    })
  }

  private actionButtonRealAction(action: string): string {
    if (action === 'toggle') {
      return this.selectedUnit().enabled === 'enabled' ? 'disable' : 'enable';
    }
    return action;
  }

  private actionButtonLabel(action: string): string {
    const real = this.actionButtonRealAction(action);
    if (real === 'start') {
      return '启动';
    }
    if (real === 'stop') {
      return '停止';
    }
    if (real === 'restart') {
      return '重启';
    }
    if (real === 'enable') {
      return '启用自启';
    }
    if (real === 'disable') {
      return '禁用自启';
    }
    return real;
  }

  private actionButtonEnabled(action: string): boolean {
    const unit = this.selectedUnit();
    if (this.isTemplateUnit(unit)) {
      return false;
    }
    const real = this.actionButtonRealAction(action);
    if (real === 'start') {
      return unit.active_state !== 'active' && unit.active_state !== 'activating';
    }
    if (real === 'stop') {
      return unit.active_state === 'active' || unit.active_state === 'activating';
    }
    return true;
  }

  private actionButtonAccent(action: string): string {
    const real = this.actionButtonRealAction(action);
    if (real === 'start') {
      return this.color(COLOR_RUNNING);
    }
    if (real === 'stop') {
      return this.color('#4B646C');
    }
    if (real === 'restart') {
      return this.color('#2563EB');
    }
    return this.color(COLOR_ACCENT);
  }

  @Builder
  actionButton(action: string) {
    Button(this.actionButtonLabel(action))
      .fontSize(13)
      .fontColor(this.actionButtonEnabled(action) ? '#FFFFFF' : this.color('#9AA8AB'))
      .backgroundColor(this.actionButtonEnabled(action) ? this.actionButtonAccent(action) : this.color('#E6ECEB'))
      .height(34)
      .padding({ left: 14, right: 14 })
      .borderRadius(9)
      .enabled(this.actionButtonEnabled(action))
      .onClick(() => {
        this.runAction(this.actionButtonRealAction(action), this.selectedUnit().name);
      })
  }

  @Builder
  detailPane() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Column({ space: 5 }) {
          Row({ space: 8 }) {
            Text(this.selectedUnit().name)
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_INK))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.statusLabel(this.selectedUnit()))
              .fontSize(11)
              .fontColor(this.statusColor(this.selectedUnit()))
              .backgroundColor(this.statusSoftColor(this.selectedUnit()))
              .padding({ left: 9, right: 9, top: 3, bottom: 3 })
              .borderRadius(9)
            Text(this.enabledLabel(this.selectedUnit()))
              .fontSize(11)
              .fontColor(this.selectedUnit().enabled === 'enabled' ? this.color(COLOR_ACCENT) : this.color(COLOR_MUTED))
              .backgroundColor(this.selectedUnit().enabled === 'enabled' ? this.color('#E3F4EC') : this.color('#EDF1F1'))
              .padding({ left: 9, right: 9, top: 3, bottom: 3 })
              .borderRadius(9)
          }
          Text(this.selectedUnit().description)
            .fontSize(12)
            .fontColor(this.color(COLOR_MUTED))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      Row({ space: 8 }) {
        this.actionButton('start')
        this.actionButton('stop')
        this.actionButton('restart')
        this.actionButton('toggle')
        Blank()
        Text('来源 · ' + this.unitSourceLabel(this.selectedUnit()))
          .fontSize(10)
          .fontColor(this.color(COLOR_MUTED))
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .backgroundColor(this.color('#F1F6F5'))
          .borderRadius(8)
      }
      .width('100%')

      if (this.isTemplateUnit(this.selectedUnit())) {
        Column({ space: 8 }) {
          Text('模板实例')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color('#7C4A03'))
            .width('100%')
          Text('该 Unit 是模板（@），需指定实例名后启动或启用；%i 会替换为实例名。')
            .fontSize(11)
            .fontColor(this.color('#8A5A1A'))
            .width('100%')
          Row({ space: 8 }) {
            TextInput({ placeholder: '实例名称，如 work', text: this.templateInstanceName })
              .height(34)
              .fontSize(12)
              .layoutWeight(1)
              .onChange((value: string) => {
                this.templateInstanceName = value;
              })
            Button('启动实例')
              .fontSize(12)
              .height(34)
              .fontColor('#FFFFFF')
              .backgroundColor(this.color(COLOR_ACCENT))
              .borderRadius(8)
              .onClick(() => {
                this.runTemplateInstance(this.selectedUnit(), false);
              })
            Button('启动并启用')
              .fontSize(12)
              .height(34)
              .fontColor('#FFFFFF')
              .backgroundColor(this.color(COLOR_RUNNING))
              .borderRadius(8)
              .onClick(() => {
                this.runTemplateInstance(this.selectedUnit(), true);
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(12)
        .backgroundColor(this.color('#FFF6E5'))
        .borderRadius(10)
        .border({ width: 1, color: this.color('#F0D39A') })
      }

      if (this.isTimerUnit(this.selectedUnit())) {
        Column({ space: 6 }) {
          Text('定时器配置')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color('#1E3A8A'))
            .width('100%')
          Text('触发目标：' + this.timerTargetText(this.selectedUnit()))
            .fontSize(12)
            .fontColor(this.color('#223B6B'))
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
          Text('下次触发：' + this.timerNextText(this.selectedUnit()))
            .fontSize(12)
            .fontColor(this.color('#223B6B'))
            .width('100%')
        }
        .width('100%')
        .padding(12)
        .backgroundColor(this.color('#EFF6FF'))
        .borderRadius(10)
        .border({ width: 1, color: this.color('#BFDBFE') })
      }

      Row() {
        Column({ space: 3 }) {
          Text('运行状态')
            .fontSize(10)
            .fontColor(this.color(COLOR_MUTED))
          Text(this.selectedUnit().active_state + ' / ' + this.selectedUnit().sub_state)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color(COLOR_INK))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Row().width(1).height(28).backgroundColor(this.color(COLOR_LINE)).margin({ left: 8, right: 10 })
        Column({ space: 3 }) {
          Text('PID')
            .fontSize(10)
            .fontColor(this.color(COLOR_MUTED))
          Text(this.pidText(this.selectedUnit()))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color(COLOR_INK))
            .copyOption(CopyOptions.LocalDevice)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Row().width(1).height(28).backgroundColor(this.color(COLOR_LINE)).margin({ left: 8, right: 10 })
        Column({ space: 3 }) {
          Text('运行时长')
            .fontSize(10)
            .fontColor(this.color(COLOR_MUTED))
          Text(this.uptimeText(this.selectedUnit()))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color(COLOR_INK))
            .copyOption(CopyOptions.LocalDevice)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Row().width(1).height(28).backgroundColor(this.color(COLOR_LINE)).margin({ left: 8, right: 10 })
        Column({ space: 3 }) {
          Text('内存占用')
            .fontSize(10)
            .fontColor(this.color(COLOR_MUTED))
          Text(this.memoryText(this.selectedUnit()))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color(COLOR_INK))
            .copyOption(CopyOptions.LocalDevice)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 10, bottom: 10 })
      .backgroundColor(this.color(COLOR_SURFACE))
      .borderRadius(12)
      .border({ width: 1, color: this.color(COLOR_LINE) })

      Row({ space: 4 }) {
        Button('实时日志')
          .fontSize(12)
          .height(32)
          .layoutWeight(1)
          .fontColor(this.detailTab === 'logs' ? '#FFFFFF' : this.color(COLOR_MUTED))
          .fontWeight(this.detailTab === 'logs' ? FontWeight.Medium : FontWeight.Normal)
          .backgroundColor(this.detailTab === 'logs' ? this.color(COLOR_ACCENT) : Color.Transparent)
          .borderRadius(8)
          .onClick(() => {
            this.detailTab = 'logs';
          })
        Button('配置与依赖')
          .fontSize(12)
          .height(32)
          .layoutWeight(1)
          .fontColor(this.detailTab === 'config' ? '#FFFFFF' : this.color(COLOR_MUTED))
          .fontWeight(this.detailTab === 'config' ? FontWeight.Medium : FontWeight.Normal)
          .backgroundColor(this.detailTab === 'config' ? this.color(COLOR_ACCENT) : Color.Transparent)
          .borderRadius(8)
          .onClick(() => {
            this.detailTab = 'config';
          })
      }
      .width('100%')
      .padding(3)
      .backgroundColor(this.color('#F1F6F5'))
      .borderRadius(10)
      .border({ width: 1, color: this.color(COLOR_LINE) })

      if (this.detailTab === 'logs') {
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Text('实时日志')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.color(COLOR_INK))
            Text(this.logMetaText())
              .fontSize(10)
              .fontColor(this.color(COLOR_MUTED))
            Blank()
            Button('刷新')
              .fontSize(10)
              .height(26)
              .fontColor(this.color(COLOR_ACCENT))
              .backgroundColor(this.color('#E4F2EF'))
              .borderRadius(7)
              .onClick(() => {
                this.loadLog(true);
                this.statusMessage = '已刷新日志';
              })
          }
          .width('100%')
          this.logToolbarCompact()
          this.logBody(false)
        }
        .width('100%')
        .layoutWeight(1)
      } else {
        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 10 }) {
              Row() {
                Text('依赖关系')
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.color(COLOR_INK))
                Blank()
                Button('依赖图')
                  .fontSize(10)
                  .height(28)
                  .fontColor(this.color(COLOR_INK))
                  .backgroundColor(this.color('#E7F0EF'))
                  .borderRadius(7)
                  .onClick(() => {
                    this.openDependencyGraph();
                  })
              }
              .width('100%')
              Row({ space: 10 }) {
                Column({ space: 4 }) {
                  Text('Requires 依赖')
                    .fontSize(10)
                    .fontColor(this.color(COLOR_MUTED))
                  Text(this.dependencyText(this.selectedUnit().requires))
                    .fontSize(12)
                    .fontColor(this.color(COLOR_INK))
                    .width('100%')
                    .wordBreak(WordBreak.BREAK_ALL)
                    .copyOption(CopyOptions.LocalDevice)
                    .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .padding(10)
                .backgroundColor(this.color('#F1F6F5'))
                .borderRadius(8)
                Column({ space: 4 }) {
                  Text('After 启动顺序')
                    .fontSize(10)
                    .fontColor(this.color(COLOR_MUTED))
                  Text(this.dependencyText(this.selectedUnit().after))
                    .fontSize(12)
                    .fontColor(this.color(COLOR_INK))
                    .width('100%')
                    .wordBreak(WordBreak.BREAK_ALL)
                    .copyOption(CopyOptions.LocalDevice)
                    .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .padding(10)
                .backgroundColor(this.color('#F1F6F5'))
                .borderRadius(8)
              }
              .width('100%')
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.color(COLOR_SURFACE))
            .borderRadius(12)
            .border({ width: 1, color: this.color(COLOR_LINE) })

            Column({ space: 10 }) {
              Text('运行配置')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.color(COLOR_INK))
                .width('100%')
              Column({ space: 4 }) {
                Text('启动命令')
                  .fontSize(10)
                  .fontColor(this.color(COLOR_MUTED))
                  .width('100%')
                Text(this.commandText(this.selectedUnit()))
                  .fontSize(12)
                  .fontColor(this.color(COLOR_INK))
                  .width('100%')
                  .maxLines(3)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .copyOption(CopyOptions.LocalDevice)
                  .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
              }
              .width('100%')
              .padding(10)
              .backgroundColor(this.color('#F1F6F5'))
              .borderRadius(8)
              Row({ space: 10 }) {
                Column({ space: 4 }) {
                  Text('自动重启次数')
                    .fontSize(10)
                    .fontColor(this.color(COLOR_MUTED))
                  Text('' + this.selectedUnit().restarts)
                    .fontSize(12)
                    .fontColor(this.color(COLOR_INK))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .padding(10)
                .backgroundColor(this.color('#F1F6F5'))
                .borderRadius(8)
                Column({ space: 4 }) {
                  Text('退出码')
                    .fontSize(10)
                    .fontColor(this.color(COLOR_MUTED))
                  Text(this.exitText(this.selectedUnit()))
                    .fontSize(12)
                    .fontColor(this.color(COLOR_INK))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .padding(10)
                .backgroundColor(this.color('#F1F6F5'))
                .borderRadius(8)
              }
              .width('100%')
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.color(COLOR_SURFACE))
            .borderRadius(12)
            .border({ width: 1, color: this.color(COLOR_LINE) })

            Column({ space: 10 }) {
              Text('文件与路径')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.color(COLOR_INK))
                .width('100%')
              Column({ space: 4 }) {
                Text('Unit 文件')
                  .fontSize(10)
                  .fontColor(this.color(COLOR_MUTED))
                  .width('100%')
                Text(this.selectedUnit().source.length > 0 ? this.selectedUnit().source : '—')
                  .fontSize(11)
                  .fontColor(this.color(COLOR_INK))
                  .width('100%')
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .copyOption(CopyOptions.LocalDevice)
                  .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
              }
              .width('100%')
              .padding(10)
              .backgroundColor(this.color('#F1F6F5'))
              .borderRadius(8)
              Column({ space: 4 }) {
                Text('日志文件')
                  .fontSize(10)
                  .fontColor(this.color(COLOR_MUTED))
                  .width('100%')
                Text(this.selectedUnit().log_path.length > 0 ? this.selectedUnit().log_path : '—')
                  .fontSize(11)
                  .fontColor(this.color(COLOR_INK))
                  .width('100%')
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .copyOption(CopyOptions.LocalDevice)
                  .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
              }
              .width('100%')
              .padding(10)
              .backgroundColor(this.color('#F1F6F5'))
              .borderRadius(8)
              Flex({ wrap: FlexWrap.Wrap }) {
                Button('查看 Unit 文件')
                  .fontSize(11)
                  .height(30)
                  .fontColor(this.color(COLOR_INK))
                  .backgroundColor(this.color('#E7F0EF'))
                  .borderRadius(8)
                  .margin({ right: 8, bottom: 4 })
                  .onClick(() => {
                    this.openUnitViewer(this.selectedUnit());
                  })
                Button('查看环境变量')
                  .fontSize(11)
                  .height(30)
                  .fontColor(this.color(COLOR_INK))
                  .backgroundColor(this.color('#E7F0EF'))
                  .borderRadius(8)
                  .margin({ right: 8, bottom: 4 })
                  .onClick(() => {
                    this.openEnvViewer();
                  })
                Button('复制 Unit 路径')
                  .fontSize(11)
                  .height(30)
                  .fontColor(this.color(COLOR_INK))
                  .backgroundColor(this.color('#E7F0EF'))
                  .borderRadius(8)
                  .margin({ right: 8, bottom: 4 })
                  .onClick(() => {
                    this.copyText(this.selectedUnit().source, ' Unit 路径');
                  })
                Button('复制日志路径')
                  .fontSize(11)
                  .height(30)
                  .fontColor(this.color(COLOR_INK))
                  .backgroundColor(this.color('#E7F0EF'))
                  .borderRadius(8)
                  .margin({ right: 8, bottom: 4 })
                  .onClick(() => {
                    this.copyText(this.selectedUnit().log_path, '日志路径');
                  })
              }
              .width('100%')
            }
            .width('100%')
            .padding(14)
            .backgroundColor(this.color(COLOR_SURFACE))
            .borderRadius(12)
            .border({ width: 1, color: this.color(COLOR_LINE) })
          }
          .width('100%')
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .align(Alignment.TopStart)
      }
    }
    .width('100%')
    .height('100%')
    .padding(18)
  }
  @Builder
  lineLimitChip(limit: number) {
    Button('' + limit + ' 行')
      .fontSize(11)
      .height(28)
      .fontColor(this.logLineLimit === limit ? '#FFFFFF' : this.color(COLOR_INK))
      .backgroundColor(this.logLineLimit === limit ? this.color(COLOR_ACCENT) : this.color('#E7F0EF'))
      .borderRadius(8)
      .margin({ right: 6, bottom: 4 })
      .onClick(() => {
        this.logLineLimit = limit;
        this.saveLogPrefs();
        this.loadLog(true);
      })
  }

  private logLevelColor(level: string): string {
    if (level === 'error') {
      return this.color(COLOR_DANGER);
    }
    if (level === 'warn') {
      return this.color(COLOR_WARNING);
    }
    return this.color(COLOR_ACCENT);
  }

  @Builder
  logLevelChip(level: string, label: string) {
    Button(label)
      .fontSize(11)
      .height(28)
      .fontColor(this.logLevelFilter === level ? '#FFFFFF' : this.color(COLOR_INK))
      .backgroundColor(this.logLevelFilter === level ? this.logLevelColor(level) : this.color('#E7F0EF'))
      .borderRadius(8)
      .margin({ right: 6, bottom: 4 })
      .onClick(() => {
        this.logLevelFilter = level;
        this.saveLogPrefs();
        if (this.logFollow) {
          setTimeout(() => {
            if (this.logExpanded) {
              this.expandedLogScroller.scrollEdge(Edge.Bottom);
            } else {
              this.logScroller.scrollEdge(Edge.Bottom);
            }
          }, 60);
        }
      })
  }

  @Builder
  logToolbarCompact() {
    Column({ space: 6 }) {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        TextInput({ placeholder: '搜索日志...', text: this.logQuery })
          .width(200)
          .height(30)
          .fontSize(12)
          .margin({ right: 6, bottom: 4 })
          .onChange((value: string) => {
            this.logQuery = value;
          })
        if (this.logQuery.length > 0) {
          Button('清除')
            .fontSize(10)
            .height(28)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color('#E7F0EF'))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.logQuery = '';
            })
        }
        Button('全部')
          .fontSize(10)
          .height(28)
          .fontColor(this.logLevelFilter === 'all' ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.logLevelFilter === 'all' ? this.color(COLOR_ACCENT) : this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logLevelFilter = 'all';
            this.saveLogPrefs();
          })
        Button('错误')
          .fontSize(10)
          .height(28)
          .fontColor(this.logLevelFilter === 'error' ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.logLevelFilter === 'error' ? this.color(COLOR_DANGER) : this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logLevelFilter = 'error';
            this.saveLogPrefs();
          })
        Button('警告')
          .fontSize(10)
          .height(28)
          .fontColor(this.logLevelFilter === 'warn' ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.logLevelFilter === 'warn' ? this.color(COLOR_WARNING) : this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logLevelFilter = 'warn';
            this.saveLogPrefs();
          })
        Button(this.logPaused ? '继续' : '暂停')
          .fontSize(10)
          .height(28)
          .fontColor(this.logPaused ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.logPaused ? this.color(COLOR_WARNING) : this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logPaused = !this.logPaused;
            if (!this.logPaused) {
              this.loadLog(true);
            }
            this.statusMessage = this.logPaused ? '已暂停日志刷新' : '已继续日志刷新';
          })
        Button(this.logFollow ? '跟随:开' : '跟随:关')
          .fontSize(10)
          .height(28)
          .fontColor(this.logFollow ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.logFollow ? this.color(COLOR_ACCENT) : this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logFollow = !this.logFollow;
            this.saveLogPrefs();
            if (this.logFollow) {
              this.logScroller.scrollEdge(Edge.Bottom);
            }
          })
        Button(this.logMoreOpen ? '收起' : '更多')
          .fontSize(10)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logMoreOpen = !this.logMoreOpen;
          })
      }
      .width('100%')
      if (this.logMoreOpen) {
        Flex({ wrap: FlexWrap.Wrap }) {
          this.lineLimitChip(80)
          this.lineLimitChip(200)
          this.lineLimitChip(500)
          Button('A-')
            .fontSize(11)
            .height(28)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color('#E7F0EF'))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.logFontSize = Math.max(9, this.logFontSize - 1);
              this.saveLogPrefs();
            })
          Button('A+')
            .fontSize(11)
            .height(28)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color('#E7F0EF'))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.logFontSize = Math.min(18, this.logFontSize + 1);
              this.saveLogPrefs();
            })
          Button('顶部')
            .fontSize(11)
            .height(28)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color('#E7F0EF'))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.logScroller.scrollEdge(Edge.Top);
            })
          Button('底部')
            .fontSize(11)
            .height(28)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color('#E7F0EF'))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.logScroller.scrollEdge(Edge.Bottom);
            })
          Button('复制全部')
            .fontSize(11)
            .height(28)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color('#E7F0EF'))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.copyText(this.logDisplayText(), '日志');
            })
          Button('清空日志')
            .fontSize(11)
            .height(28)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color(COLOR_DANGER))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.clearCurrentLog();
            })
          Button('放大')
            .fontSize(11)
            .height(28)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color('#245A5F'))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.logMoreOpen = false;
              this.logExpanded = true;
              if (this.logFollow) {
                setTimeout(() => {
                  this.expandedLogScroller.scrollEdge(Edge.Bottom);
                }, 60);
              }
            })
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(8)
    .backgroundColor(this.color('#F1F6F5'))
    .borderRadius(10)
  }

  @Builder
  logToolbar(expanded: boolean) {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        TextInput({ placeholder: '搜索日志...', text: this.logQuery })
          .height(32)
          .fontSize(12)
          .layoutWeight(1)
          .onChange((value: string) => {
            this.logQuery = value;
          })
        if (this.logQuery.length > 0) {
          Button('清除')
            .fontSize(11)
            .height(28)
            .backgroundColor(this.color('#E7F0EF'))
            .fontColor(this.color(COLOR_INK))
            .borderRadius(8)
            .onClick(() => {
              this.logQuery = '';
            })
        }
      }
      .width('100%')

      Flex({ wrap: FlexWrap.Wrap }) {
        this.lineLimitChip(80)
        this.lineLimitChip(200)
        this.lineLimitChip(500)
        this.logLevelChip('all', '全部')
        this.logLevelChip('error', '错误')
        this.logLevelChip('warn', '警告')
        Button(this.logPaused ? '继续' : '暂停')
          .fontSize(11)
          .height(28)
          .fontColor(this.logPaused ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.logPaused ? this.color(COLOR_WARNING) : this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logPaused = !this.logPaused;
            if (!this.logPaused) {
              this.loadLog(true);
            }
            this.statusMessage = this.logPaused ? '已暂停日志刷新' : '已继续日志刷新';
          })
        Button(this.logFollow ? '跟随:开' : '跟随:关')
          .fontSize(11)
          .height(28)
          .fontColor(this.logFollow ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.logFollow ? this.color(COLOR_ACCENT) : this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logFollow = !this.logFollow;
            this.saveLogPrefs();
            if (this.logFollow) {
              if (this.logExpanded) {
                this.expandedLogScroller.scrollEdge(Edge.Bottom);
              } else {
                this.logScroller.scrollEdge(Edge.Bottom);
              }
            }
          })
        Button('刷新')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.loadLog(true);
            this.statusMessage = '已刷新日志';
          })
        Button('复制全部')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.copyText(this.logDisplayText(), '日志');
          })
        Button('A-')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logFontSize = Math.max(9, this.logFontSize - 1);
            this.saveLogPrefs();
          })
        Button('A+')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logFontSize = Math.min(18, this.logFontSize + 1);
            this.saveLogPrefs();
          })
        Button('顶部')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            if (expanded) {
              this.expandedLogScroller.scrollEdge(Edge.Top);
            } else {
              this.logScroller.scrollEdge(Edge.Top);
            }
          })
        Button('底部')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            if (expanded) {
              this.expandedLogScroller.scrollEdge(Edge.Bottom);
            } else {
              this.logScroller.scrollEdge(Edge.Bottom);
            }
          })
        Button('清空日志')
          .fontSize(11)
          .height(28)
          .fontColor('#FFFFFF')
          .backgroundColor(this.color(COLOR_DANGER))
          .borderRadius(8)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.clearCurrentLog();
          })
        if (!expanded) {
          Button('放大')
            .fontSize(11)
            .height(28)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color('#245A5F'))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.logExpanded = true;
              if (this.logFollow) {
                setTimeout(() => {
                  this.expandedLogScroller.scrollEdge(Edge.Bottom);
                }, 60);
              }
            })
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(8)
    .backgroundColor(expanded ? this.color('#16303D') : this.color('#F1F6F5'))
    .borderRadius(10)
  }

  @Builder
  logLines(expanded: boolean) {
    Column({ space: 0 }) {
      ForEach(this.logDisplayLines(), (line: string, index: number) => {
        Text(line.length > 0 ? line : ' ')
          .fontSize(expanded ? this.logFontSize + 2 : this.logFontSize)
          .fontColor(this.logLineColor(line))
          .fontFamily('monospace')
          .wordBreak(WordBreak.BREAK_ALL)
          .width('100%')
          .copyOption(CopyOptions.LocalDevice)
          .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
      }, (line: string, index: number) => index + '|' + line)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  logBody(expanded: boolean) {
    if (expanded) {
      Scroll(this.expandedLogScroller) {
        this.logLines(true)
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(this.color('#0E1D2A'))
      .borderRadius(10)
      .padding(14)
      .scrollBar(BarState.Auto)
      .align(Alignment.TopStart)
    } else {
      Scroll(this.logScroller) {
        this.logLines(false)
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(this.color('#0E1D2A'))
      .borderRadius(10)
      .padding(12)
      .scrollBar(BarState.Auto)
      .align(Alignment.TopStart)
    }
  }

  @Builder
  expandedLogPane() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text('日志 · ' + (this.selectedName.length > 0 ? this.selectedName : '未选择服务'))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.color('#F2FBF9'))
        Text(this.logMetaText())
          .fontSize(12)
          .fontColor(this.color('#8BA7AE'))
        Blank()
        Button('关闭')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.logExpanded = false;
          })
      }
      .width('100%')
      this.logToolbar(true)
      this.logBody(true)
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.color('#0E1D2A'))
  }

  @Builder
  newUnitPane() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text('新建服务')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.color('#F2FBF9'))
        Text('保存到 ~/.config/systemd/user/<name>.service')
          .fontSize(11)
          .fontColor(this.color('#8BA7AE'))
        Blank()
        Button('创建并启用')
          .fontSize(12)
          .height(32)
          .fontColor('#FFFFFF')
          .backgroundColor(this.color(COLOR_ACCENT))
          .borderRadius(8)
          .onClick(() => {
            this.createNewUnit(true);
          })
        Button('仅创建')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.createNewUnit(false);
          })
        Button('关闭')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.newUnitOpen = false;
          })
      }
      .width('100%')
      TextInput({ placeholder: '服务名称（如 my-service.service）', text: this.newUnitName })
        .height(36)
        .fontSize(12)
        .onChange((value: string) => {
          this.newUnitName = value;
        })
      Text('内容需包含 [Service] 与 ExecStart=；创建后自动 daemon-reload，可选同时启用开机自启')
        .fontSize(10)
        .fontColor(this.color('#6F8E96'))
        .width('100%')
      TextArea({ placeholder: 'Unit 文件内容', text: this.newUnitContent })
        .fontSize(12)
        .backgroundColor(this.color('#F1F6F5'))
        .borderRadius(10)
        .width('100%')
        .layoutWeight(1)
        .onChange((value: string) => {
          this.newUnitContent = value;
        })
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.color('#0E1D2A'))
  }

  @Builder
  unitViewerPane() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text('Unit 文件 · ' + this.selectedName)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.color('#F2FBF9'))
        Text(this.unitEditable ? '可编辑' : '只读')
          .fontSize(11)
          .fontColor(this.unitEditable ? this.color('#4CE0B8') : this.color('#8BA7AE'))
        Blank()
        Button('复制全部')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.copyText(this.unitEditable ? this.unitEditorContent : this.unitText, ' Unit 文件');
          })
        if (this.unitEditable) {
          Button('保存并重载')
            .fontSize(12)
            .height(32)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color(COLOR_ACCENT))
            .borderRadius(8)
            .onClick(() => {
              this.saveCurrentUnit(this.selectedUnit());
            })
        }
        if (this.unitEditable) {
          Button(this.unitDeleteConfirm ? '确认删除' : '删除服务')
            .fontSize(12)
            .height(32)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color(COLOR_DANGER))
            .borderRadius(8)
            .onClick(() => {
              if (!this.unitDeleteConfirm) {
                this.unitDeleteConfirm = true;
                this.statusMessage = '再次点击确认删除 ' + this.selectedUnit().name;
                return;
              }
              this.deleteCurrentUnit(this.selectedUnit());
            })
        }
        Button('关闭')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.unitViewerOpen = false;
          })
      }
      .width('100%')
      Text('路径：' + this.selectedUnit().source)
        .fontSize(11)
        .fontColor(this.color('#8BA7AE'))
        .width('100%')
        .copyOption(CopyOptions.LocalDevice)
        .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
      if (this.unitEditable) {
        Text('仅支持编辑 ~/.config/systemd/user 下的 .service；保存需包含 ExecStart=，保存后自动 daemon-reload')
          .fontSize(10)
          .fontColor(this.color('#6F8E96'))
          .width('100%')
        TextArea({ placeholder: '# Unit 文件内容', text: this.unitEditorContent })
          .fontSize(12)
          .backgroundColor(this.color('#F1F6F5'))
          .borderRadius(10)
          .width('100%')
          .layoutWeight(1)
          .onChange((value: string) => {
            this.unitEditorContent = value;
          })
      } else {
        Text('该 Unit 来自 Homebrew 或外部路径，只读查看；可在详情页或使用编辑器修改对应文件')
          .fontSize(10)
          .fontColor(this.color('#6F8E96'))
          .width('100%')
        Scroll() {
          Text(this.unitText)
            .fontSize(12)
            .fontColor(this.color('#D7E8E6'))
            .fontFamily('monospace')
            .wordBreak(WordBreak.BREAK_ALL)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(this.color('#0E1D2A'))
        .borderRadius(10)
        .padding(14)
        .scrollBar(BarState.Auto)
        .align(Alignment.TopStart)
      }
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.color('#0E1D2A'))
  }

  @Builder
  envViewerPane() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Text('环境变量')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.color('#F2FBF9'))
        Text('environment.d 编辑 + 当前 manager 环境')
          .fontSize(11)
          .fontColor(this.color('#8BA7AE'))
        Blank()
        Button('复制全部')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.copyText(this.envText, '环境变量');
          })
        Button('关闭')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.envViewerOpen = false;
          })
      }
      .width('100%')

      Row({ space: 6 }) {
        Text('配置文件')
          .fontSize(11)
          .fontColor(this.color('#8BA7AE'))
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.envFiles, (name: string) => {
            Button(name)
              .fontSize(10)
              .height(26)
              .fontColor(this.envEditorName === name ? '#FFFFFF' : this.color(COLOR_INK))
              .backgroundColor(this.envEditorName === name ? this.color(COLOR_ACCENT) : this.color('#E7F0EF'))
              .borderRadius(8)
              .margin({ right: 6, bottom: 4 })
              .onClick(() => {
                this.selectEnvFile(name);
              })
          }, (name: string) => name)
          Button('新建')
            .fontSize(10)
            .height(26)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color('#E7F0EF'))
            .borderRadius(8)
            .margin({ right: 6, bottom: 4 })
            .onClick(() => {
              this.newEnvFile();
            })
        }
        .layoutWeight(1)
      }
      .width('100%')

      Row({ space: 8 }) {
        TextInput({ placeholder: '文件名（如 99-custom.conf）', text: this.envEditorName })
          .height(32)
          .fontSize(12)
          .layoutWeight(1)
          .onChange((value: string) => {
            this.envEditorName = value;
          })
        Button('保存并应用')
          .fontSize(11)
          .height(32)
          .fontColor('#FFFFFF')
          .backgroundColor(this.color(COLOR_ACCENT))
          .borderRadius(8)
          .onClick(() => {
            this.saveEnvFile();
          })
      }
      .width('100%')

      TextArea({ placeholder: '# KEY=VALUE', text: this.envEditorContent })
        .height(150)
        .fontSize(12)
        .backgroundColor(this.color('#F1F6F5'))
        .borderRadius(10)
        .onChange((value: string) => {
          this.envEditorContent = value;
        })

      Text('保存后写入 ~/.config/environment.d 并自动执行 daemon-reload；下方为当前配置与生效环境预览')
        .fontSize(10)
        .fontColor(this.color('#6F8E96'))
        .width('100%')

      Scroll() {
        Text(this.envText)
          .fontSize(12)
          .fontColor(this.color('#D7E8E6'))
          .fontFamily('monospace')
          .wordBreak(WordBreak.BREAK_ALL)
          .width('100%')
          .copyOption(CopyOptions.LocalDevice)
          .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(this.color('#0E1D2A'))
      .borderRadius(10)
      .padding(14)
      .scrollBar(BarState.Auto)
      .align(Alignment.TopStart)
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.color('#0E1D2A'))
  }

  @Builder
  dependencyGraphPane() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text('依赖图 · ' + this.selectedName)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.color('#F2FBF9'))
        Text('Requires / After 关系')
          .fontSize(11)
          .fontColor(this.color('#8BA7AE'))
        Blank()
        Button('复制全部')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.copyText(this.dependencyGraphText(), '依赖图');
          })
        Button('关闭')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.depGraphOpen = false;
          })
      }
      .width('100%')
      Scroll() {
        Text(this.dependencyGraphText())
          .fontSize(13)
          .fontColor(this.color('#D7E8E6'))
          .fontFamily('monospace')
          .wordBreak(WordBreak.BREAK_ALL)
          .width('100%')
          .copyOption(CopyOptions.LocalDevice)
          .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(this.color('#0E1D2A'))
      .borderRadius(10)
      .padding(14)
      .scrollBar(BarState.Auto)
      .align(Alignment.TopStart)
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.color('#0E1D2A'))
  }

  @Builder
  historyPane() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text('操作历史')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.color('#F2FBF9'))
        Text('最近 ' + this.historyEntries.length + ' 条')
          .fontSize(11)
          .fontColor(this.color('#8BA7AE'))
        Blank()
        Button('复制全部')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.copyText(this.historyText, '操作历史');
          })
        Button('清空历史')
          .fontSize(12)
          .height(32)
          .fontColor('#FFFFFF')
          .backgroundColor(this.color(COLOR_DANGER))
          .borderRadius(8)
          .onClick(() => {
            this.clearHistory();
          })
        Button('关闭')
          .fontSize(12)
          .height(32)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color('#E7F0EF'))
          .borderRadius(8)
          .onClick(() => {
            this.historyOpen = false;
          })
      }
      .width('100%')
      Scroll() {
        Text(this.historyText)
          .fontSize(12)
          .fontColor(this.color('#D7E8E6'))
          .fontFamily('monospace')
          .wordBreak(WordBreak.BREAK_ALL)
          .width('100%')
          .copyOption(CopyOptions.LocalDevice)
          .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(this.color('#0E1D2A'))
      .borderRadius(10)
      .padding(14)
      .scrollBar(BarState.Auto)
      .align(Alignment.TopStart)
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.color('#0E1D2A'))
  }

  @Builder
  permissionGuide() {
    Column({ space: 14 }) {
      Image($r('app.media.startIcon'))
        .width(64)
        .height(64)
        .borderRadius(14)
      Text('授予文件访问权限')
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.color(COLOR_INK))
      Text('服务坞需要访问本机用户目录以托管服务与定时器。请在系统设置中开启“允许访问全盘文件”后返回。')
        .fontSize(14)
        .fontColor(this.color(COLOR_MUTED))
        .textAlign(TextAlign.Center)
      if (this.needsRestart) {
        Text('权限已开启，需要重新加载应用沙箱以立即生效。')
          .fontSize(13)
          .fontColor(this.color(COLOR_WARNING))
          .textAlign(TextAlign.Center)
        Button('立即启动服务坞')
          .fontSize(15)
          .fontColor('#FFFFFF')
          .backgroundColor(this.color(COLOR_ACCENT))
          .height(40)
          .borderRadius(10)
          .onClick(() => {
            this.requestRestart();
          })
      } else if (this.waitingForGrant) {
        Text('请在系统设置中开启“允许访问全盘文件”，开启后会自动进入服务坞。')
          .fontSize(13)
          .fontColor(this.color(COLOR_MUTED))
          .textAlign(TextAlign.Center)
        Button('我已开启，立即继续')
          .fontSize(15)
          .fontColor('#FFFFFF')
          .backgroundColor(this.color(COLOR_ACCENT))
          .height(40)
          .borderRadius(10)
          .onClick(() => {
            this.checkAndNotify(true);
          })
        Text(this.permissionBusy ? '正在打开设置…' : '重新打开系统设置')
          .fontSize(13)
          .fontColor(this.color(COLOR_ACCENT))
          .onClick(() => {
            this.requestFullDiskPermission();
          })
      } else {
        Button(this.permissionBusy ? '正在打开设置…' : '前往系统设置开启')
          .fontSize(15)
          .fontColor('#FFFFFF')
          .backgroundColor(this.color(COLOR_ACCENT))
          .height(40)
          .borderRadius(10)
          .enabled(!this.permissionBusy)
          .onClick(() => {
            this.requestFullDiskPermission();
          })
      }
      if (this.permissionError.length > 0) {
        Text(this.permissionError)
          .fontSize(12)
          .fontColor(this.color(COLOR_DANGER))
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.color(COLOR_CANVAS))
  }

  build() {
    Stack() {
      if (!this.permissionGranted || this.needsRestart) {
        this.permissionGuide()
      } else {
      Row() {
      // Sidebar
      Column({ space: 12 }) {
        Row({ space: 10 }) {
          Image($r('app.media.startIcon'))
            .width(40)
            .height(40)
            .borderRadius(10)
          Column({ space: 2 }) {
            Text('服务坞')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color('#F2FBF9'))
            Text('Harbor Service Manager')
              .fontSize(10)
              .fontColor(this.color('#8BA7AE'))
          }
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 4, right: 4, top: 6, bottom: 10 })

        Text('服务')
          .fontSize(11)
          .fontColor(this.color('#6F8E96'))
          .width('100%')
          .padding({ left: 6 })
        this.filterItem('all', '所有服务')
        this.filterItem('active', '运行中')
        this.filterItem('stopped', '已停止')
        this.filterItem('enabled', '开机自启')
        this.filterItem('failed', '异常服务')
        this.filterItem('readonly', '只读 Unit')

        Blank()

        Column({ space: 6 }) {
          Row({ space: 8 }) {
            Text(this.autoStartupMark())
              .fontSize(12)
              .fontColor(this.autoStartupColor())
            Text('开机自启')
              .fontSize(11)
              .fontColor(this.color('#B8C9CE'))
            Blank()
            Text(this.autoStartupLabel())
              .fontSize(11)
              .fontColor(this.autoStartupColor())
              .fontWeight(FontWeight.Medium)
          }
          .width('100%')
          Row({ space: 8 }) {
            Text(this.daemonPid > 0 ? '●' : '○')
              .fontSize(12)
              .fontColor(this.daemonPid > 0 ? this.color('#4CE0B8') : this.color('#8BA7AE'))
            Text(this.daemonStatusLabel())
              .fontSize(11)
              .fontColor(this.color('#D7E8E6'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          Text(this.daemonDetailText() + ' · 托盘驻留')
            .fontSize(9)
            .fontColor(this.color('#6F8E96'))
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .copyOption(CopyOptions.LocalDevice)
          if (this.autoStartupState === 'disabled') {
            Text('点击去系统设置开启开机自启')
              .fontSize(9)
              .fontColor(this.color('#F5C77E'))
              .width('100%')
          }
        }
        .padding(12)
        .backgroundColor(this.color('#162F3D'))
        .borderRadius(12)
        .width('100%')
        .onClick(() => {
          if (this.autoStartupState === 'disabled') {
            this.openAutoStartSettings();
          }
        })

        Row({ space: 6 }) {
          Button('主题 · ' + this.themeModeLabel())
            .fontSize(10)
            .height(30)
            .fontColor(this.color('#B8C9CE'))
            .backgroundColor(this.color('#162F3D'))
            .borderRadius(9)
            .layoutWeight(1)
            .onClick(() => {
              this.cycleThemeMode();
            })
          Button('操作历史')
            .fontSize(10)
            .height(30)
            .fontColor(this.color('#B8C9CE'))
            .backgroundColor(this.color('#162F3D'))
            .borderRadius(9)
            .layoutWeight(1)
            .onClick(() => {
              this.openHistory();
            })
        }
        .width('100%')
      }
      .width(210)
      .height('100%')
      .padding(16)
      .backgroundColor(this.color(COLOR_SIDEBAR))

      // Main content
      Column({ space: 14 }) {
        Row({ space: 12 }) {
          Column({ space: 3 }) {
            Text('SERVICE WORKSPACE')
              .fontSize(9)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.color(COLOR_ACCENT))
              .letterSpacing(1.5)
            Text(this.filterTitle())
              .fontSize(25)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_INK))
            Text('管理用户态服务、开机自启与实时日志')
              .fontSize(12)
              .fontColor(this.color(COLOR_MUTED))
          }
          .alignItems(HorizontalAlign.Start)
          Blank()
          Button('刷新')
            .fontSize(13)
            .fontColor(this.color(COLOR_ACCENT))
            .backgroundColor(this.color('#E4F2EF'))
            .height(36)
            .borderRadius(10)
            .onClick(() => {
              this.refresh(true);
            })
          Button(this.startEnabledButtonLabel())
            .fontSize(13)
            .fontColor(this.pendingEnabledCount() > 0 && !this.startingEnabled ? '#FFFFFF' : this.color(COLOR_MUTED))
            .backgroundColor(this.pendingEnabledCount() > 0 && !this.startingEnabled ? this.color(COLOR_ACCENT) : this.color('#E7F0EF'))
            .height(36)
            .borderRadius(10)
            .enabled(!this.startingEnabled && this.pendingEnabledCount() > 0)
            .onClick(() => {
              this.startAllEnabled();
            })
        }
        .width('100%')

        if (this.countFailed() > 0) {
          Row({ space: 12 }) {
            Text('!')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .width(32)
              .height(32)
              .textAlign(TextAlign.Center)
              .backgroundColor(this.color(COLOR_DANGER))
              .borderRadius(16)
            Column({ space: 3 }) {
              Text('有 ' + this.countFailed() + ' 个服务处于异常状态')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.color('#8B1E14'))
              Text('点击查看异常服务并打开日志排查')
                .fontSize(12)
                .fontColor(this.color('#A84235'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Button('查看异常')
              .fontSize(12)
              .fontColor('#FFFFFF')
              .backgroundColor(this.color(COLOR_DANGER))
              .height(32)
              .borderRadius(8)
              .onClick(() => {
                this.filter = 'failed';
              })
          }
          .width('100%')
          .padding(14)
          .backgroundColor(this.color('#FDECEA'))
          .borderRadius(12)
          .border({ width: 1, color: this.color('#F5B7B1') })
        }

        if (this.autoStartupState === 'disabled') {
          Row({ space: 12 }) {
            Text('!')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color('#B45309'))
              .width(32)
              .height(32)
              .textAlign(TextAlign.Center)
              .backgroundColor(this.color('#FDE9C8'))
              .borderRadius(16)
            Column({ space: 3 }) {
              Text('开机自启未开启')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.color('#8A4B00'))
              Text('重启后 Magpie 等服务不会自动恢复。请打开设置 → 应用启动管理 → 添加应用 → 勾选服务坞。')
                .fontSize(12)
                .fontColor(this.color('#8A5A1A'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Button('打开设置')
              .fontSize(12)
              .fontColor('#FFFFFF')
              .backgroundColor(this.color('#C77A12'))
              .height(32)
              .borderRadius(8)
              .onClick(() => {
                this.openAutoStartSettings();
              })
          }
          .width('100%')
          .padding(14)
          .backgroundColor(this.color('#FFF6E5'))
          .borderRadius(12)
          .border({ width: 1, color: this.color('#F0D39A') })
        }

        Row() {
          Row({ space: 6 }) {
            Text('' + this.units.length)
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_INK))
            Text('个服务')
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
          }
          .alignItems(VerticalAlign.Bottom)
          Row().width(1).height(20).backgroundColor(this.color(COLOR_LINE)).margin({ left: 16, right: 16 })
          Row({ space: 6 }) {
            Text('' + this.countActive())
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_RUNNING))
            Text('运行中')
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
          }
          .alignItems(VerticalAlign.Bottom)
          Row().width(1).height(20).backgroundColor(this.color(COLOR_LINE)).margin({ left: 16, right: 16 })
          Row({ space: 6 }) {
            Text('' + this.countEnabled())
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_ACCENT))
            Text('开机自启')
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
          }
          .alignItems(VerticalAlign.Bottom)
          Row().width(1).height(20).backgroundColor(this.color(COLOR_LINE)).margin({ left: 16, right: 16 })
          Row({ space: 6 }) {
            Text('' + this.countFailed())
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_DANGER))
            Text('异常')
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
          }
          .alignItems(VerticalAlign.Bottom)
          Blank()
          Text('最近刷新 ' + this.lastRefresh)
            .fontSize(11)
            .fontColor(this.color(COLOR_MUTED))
        }
        .width('100%')
        .height(46)
        .padding({ left: 16, right: 16 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.color(COLOR_SURFACE))
        .borderRadius(12)
        .border({ width: 1, color: this.color(COLOR_LINE) })

        Row({ space: 14 }) {
          // Service list
          Column({ space: 10 }) {
            Row({ space: 8 }) {
              TextInput({ placeholder: '搜索服务名称、描述或命令', text: this.query })
                .height(40)
                .fontSize(13)
                .layoutWeight(1)
                .backgroundColor(this.color(COLOR_SURFACE))
                .borderRadius(10)
                .border({ width: 1, color: this.color(COLOR_LINE) })
                .onChange((value: string) => {
                  this.query = value;
                })
              Button('新建')
                .fontSize(12)
                .height(40)
                .fontColor('#FFFFFF')
                .backgroundColor(this.color(COLOR_ACCENT))
                .borderRadius(10)
                .onClick(() => {
                  this.openNewUnit();
                })
            }
            .width('100%')
            if (this.filteredUnits().length === 0) {
              Column({ space: 8 }) {
                Text('○')
                  .fontSize(32)
                  .fontColor(this.color('#9EB0B4'))
                Text(this.units.length === 0 ? '还没有发现服务' : '没有匹配的服务')
                  .fontSize(14)
                  .fontColor(this.color(COLOR_MUTED))
                Text('在 ~/.config/systemd/user 或 Homebrew opt 中添加 .service 单元')
                  .fontSize(11)
                  .fontColor(this.color('#8A9A9E'))
                  .textAlign(TextAlign.Center)
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
              .padding(20)
            } else {
              List({ space: 8 }) {
                ForEach(this.filteredUnits(), (unit: ServiceUnit) => {
                  ListItem() {
                    this.serviceRow(unit)
                  }
                }, (unit: ServiceUnit) => this.serviceRowKey(unit))
              }
              .width('100%')
              .layoutWeight(1)
              .scrollBar(BarState.Auto)
              .edgeEffect(EdgeEffect.Spring)
            }
          }
          .width('37%')
          .height('100%')

          // Detail
          Column() {
            if (this.selectedName.length > 0 && this.units.length > 0) {
              this.detailPane()
            } else {
              Column({ space: 10 }) {
                Text('服务详情')
                  .fontSize(18)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.color(COLOR_INK))
                Text('选择一个服务查看运行状态、启动命令和日志。')
                  .fontSize(13)
                  .fontColor(this.color(COLOR_MUTED))
              }
              .width('100%')
              .height('100%')
              .justifyContent(FlexAlign.Center)
            }
          }
          .layoutWeight(1)
          .height('100%')
          .backgroundColor(this.color(COLOR_SURFACE))
          .borderRadius(16)
          .border({ width: 1, color: this.color(COLOR_LINE) })
        }
        .width('100%')
        .layoutWeight(1)

        Row() {
          Text(this.statusMessage)
            .fontSize(11)
            .fontColor(this.color(COLOR_MUTED))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .copyOption(CopyOptions.LocalDevice)
            .layoutWeight(1)
          Text('Harbor · ' + this.daemon.prefixPath())
            .fontSize(10)
            .fontColor(this.color('#8A9A9E'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({ left: 4, right: 4 })
      }
        .layoutWeight(1)
        .height('100%')
        .padding(20)
        .backgroundColor(this.color(COLOR_CANVAS))
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.color(COLOR_CANVAS))
      if (this.logExpanded) {
        this.expandedLogPane()
      }
      if (this.unitViewerOpen) {
        this.unitViewerPane()
      }
      if (this.envViewerOpen) {
        this.envViewerPane()
      }
      if (this.newUnitOpen) {
        this.newUnitPane()
      }
      if (this.historyOpen) {
        this.historyPane()
      }
      if (this.depGraphOpen) {
        this.dependencyGraphPane()
      }
      }
    }
    .width('100%')
    .height('100%')
  }
}
