import { common } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@ohos.base';
import pasteboard from '@ohos.pasteboard';
import preferences from '@ohos.data.preferences';
import ConfigurationConstant from '@ohos.app.ability.ConfigurationConstant';
import uiAppearance from '@ohos.uiAppearance';
import { CommandResult, DaemonController, FailureDiagnosis, HOME, ServiceUnit } from '../daemon/DaemonController';
import { detectSystemChinese, pickText, resolveChinese } from '../i18n/Locale';

const COLOR_INK = '#1A1A18';
const COLOR_MUTED = '#5C5C58';
const COLOR_DIM = '#9C9C96';
const COLOR_CANVAS = '#F5F5F0';
const COLOR_PANEL = '#FAFAF7';
const COLOR_SURFACE = '#FFFFFF';
const COLOR_PANEL_ALT = '#E2E2DC';
const COLOR_HOVER = '#F0F0EB';
const COLOR_SELECTED = '#FEF3DC';
const COLOR_LINE = '#EAEAE3';
const COLOR_BORDER = '#DCDCD4';
const COLOR_ACCENT = '#E8971C';
const COLOR_ACCENT_TEXT = '#9A6310';
const COLOR_ACCENT_SOFT = '#FEF3DC';
const COLOR_CTA = '#007AFF';
const COLOR_RUNNING = '#3CB371';
const COLOR_RUNNING_SOFT = '#EBF7F1';
const COLOR_STOPPED = '#6B6B66';
const COLOR_WARNING = '#C77A12';
const COLOR_WARNING_SOFT = '#FEF8EC';
const COLOR_DANGER = '#D9534F';
const COLOR_DANGER_SOFT = '#FDECEC';
const COLOR_INFO = '#5B9BD5';
const COLOR_INFO_SOFT = '#EBF3FB';
const TERMINAL_BG = '#141414';

interface HistoryEntry {
  time: string;
  action: string;
  target: string;
  result: string;
}

interface PaletteCommand {
  id: string;
  title: string;
  hint: string;
  enabled: boolean;
  action: () => void;
}

interface KvOpts {
  label: string;
  value: string;
  fg: string;
}

interface ModalHeaderOpts {
  title: string;
  subtitle: string;
  onClose: () => void;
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
  @State domain: string = 'services';
  @State logMoreOpen: boolean = false;
  @State logFontSize: number = 11;
  @State detailTab: string = 'overview';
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
  @State newUnitMode: string = 'form';
  @State newUnitDesc: string = '';
  @State newUnitExec: string = '';
  @State newUnitWorkDir: string = '';
  @State newUnitRestart: boolean = true;
  @State overrideEditorContent: string = '';
  @State overrideLoadedFor: string = '';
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
  @StorageLink('harborSystemZh') systemZh: boolean = true;
  @StorageLink('harborLanguageMode') languageMode: string = 'system';
  @State themeMode: string = 'system';
  @State sortBy: string = 'name';
  @State pinnedNames: string[] = [];
  @State actionBusy: boolean = false;
  @State sidebarWidth: number = 220;
  @State inspectorWidth: number = 400;
  @State sidebarVisible: boolean = true;
  @State hoveredUnitName: string = '';
  @State hoveredMenu: string = '';
  @State hoveredNavKey: string = '';
  @State commandPaletteOpen: boolean = false;
  @State commandPaletteQuery: string = '';
  @State paletteIndex: number = 0;
  @State shortcutHelpOpen: boolean = false;
  @State actionNotice: string = '';
  @State actionNoticeDetail: string = '';
  @State actionNoticeKind: string = 'warning';
  @State actionNoticeUnit: string = '';
  @State statusDetailOpen: boolean = false;
  @State statusDetailText: string = '';
  @State statusDetailTitle: string = '';
  private sidebarDragStartWidth: number = 220;
  private inspectorDragStartWidth: number = 400;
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
  private localePrefs: preferences.Preferences | undefined = undefined;
  private pinPrefs: preferences.Preferences | undefined = undefined;
  private actionVerifyTimers: number[] = [];
  private actionVerifySeq: number = 0;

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
    this.loadLanguagePrefs();
    this.loadPinPrefs();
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
    this.clearActionVerifyTimers();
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
    // Palette colors are computed inline from isDarkTheme(); calling setColorMode()
    // on ApplicationContext recreates the window/process and disturbs tray residency.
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
      return this.t('深色', 'Dark');
    }
    if (this.themeMode === 'light') {
      return this.t('浅色', 'Light');
    }
    return this.t('跟随', 'System');
  }

  private isZh(): boolean {
    return resolveChinese(this.languageMode, this.systemZh);
  }

  private t(zh: string, en: string): string {
    return pickText(this.isZh(), zh, en);
  }

  private loadLanguagePrefs(): void {
    this.systemZh = detectSystemChinese();
    try {
      const context = getContext(this) as common.UIAbilityContext;
      this.localePrefs = preferences.getPreferencesSync(context, { name: 'harbor_locale' });
      const saved: string = this.localePrefs.getSync('mode', 'system') as string;
      if (saved === 'system' || saved === 'zh' || saved === 'en') {
        this.languageMode = saved;
      }
    } catch (error) {
      this.languageMode = 'system';
    }
  }

  private setLanguageMode(mode: string): void {
    if (mode !== 'system' && mode !== 'zh' && mode !== 'en') {
      return;
    }
    this.languageMode = mode;
    if (this.localePrefs !== undefined) {
      try {
        this.localePrefs.putSync('mode', mode);
        this.localePrefs.flushSync();
      } catch (error) {
        // Ignore persistence failure.
      }
    }
    try {
      const context = getContext(this) as common.UIAbilityContext;
      context.eventHub.emit('harborLocaleChanged', mode);
    } catch (error) {
      // Ignore eventHub failure.
    }
    this.statusMessage = this.t('语言已切换：', 'Language switched: ') + this.languageModeLabel();
  }

  private languageModeLabel(): string {
    if (this.languageMode === 'zh') {
      return '中文';
    }
    if (this.languageMode === 'en') {
      return 'English';
    }
    return this.t('跟随系统', 'System');
  }

  private cycleLanguageMode(): void {
    if (this.languageMode === 'system') {
      this.setLanguageMode('zh');
    } else if (this.languageMode === 'zh') {
      this.setLanguageMode('en');
    } else {
      this.setLanguageMode('system');
    }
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
      case "#FFFFFF": return "#2D2D2D";
      case "#DDE6E4": return "#223640";
      case "#0F766E": return "#2BB8A8";
      case "#14B8A6": return "#2DD4BF";
      case "#0E1D2A": return "#09151D";
      case "#16A36A": return "#34D399";
      case "#88989C": return "#93A6AC";
      case "#C77A12": return "#F5C26B";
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
      case "#1A1A18": return "#F0F0ED";
      case "#5C5C58": return "#B0B0B0";
      case "#9C9C96": return "#6B6B6B";
      case "#F5F5F0": return "#1A1A1A";
      case "#FAFAF7": return "#222222";
      case "#E2E2DC": return "#2D2D2D";
      case "#F0F0EB": return "#2D2D2D";
      case "#FEF3DC": return "#2E2618";
      case "#EAEAE3": return "#2B2B2B";
      case "#DCDCD4": return "#3A3A3A";
      case "#E8971C": return "#E8971C";
      case "#9A6310": return "#F5C26B";
      case "#007AFF": return "#0A84FF";
      case "#3CB371": return "#52C98A";
      case "#EBF7F1": return "#1D2E25";
      case "#6B6B66": return "#9C9C96";
      case "#FEF8EC": return "#332918";
      case "#D9534F": return "#E87370";
      case "#FDECEC": return "#342020";
      case "#5B9BD5": return "#7AB3E0";
      case "#EBF3FB": return "#1E2936";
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
      return '#E87370';
    }
    if (lower.includes('warn') || line.includes('警告')) {
      return '#F5C26B';
    }
    return '#D4D4D4';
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
    this.overrideEditorContent = this.daemon.readOverrideFile(unit, this.isZh());
    this.overrideLoadedFor = unit.name;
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

  private syncNewUnitFromForm(): void {
    const desc = this.newUnitDesc.trim().length > 0 ? this.newUnitDesc.trim() : (this.newUnitName.trim() || 'Custom Service');
    const execCmd = this.newUnitExec.trim().length > 0 ? this.newUnitExec.trim() : '/bin/sh -c "echo hello; sleep 30"';
    let lines: string[] = [
      '[Unit]',
      'Description=' + desc,
      '',
      '[Service]',
      'ExecStart=' + execCmd
    ];
    if (this.newUnitWorkDir.trim().length > 0) {
      lines.push('WorkingDirectory=' + this.newUnitWorkDir.trim());
    }
    lines.push('Restart=' + (this.newUnitRestart ? 'on-failure' : 'no'));
    if (this.newUnitRestart) {
      lines.push('RestartSec=2');
    }
    lines.push('');
    lines.push('[Install]');
    lines.push('WantedBy=default.target');
    lines.push('');
    this.newUnitContent = lines.join('\n');
  }

  private openNewUnit(): void {
    this.newUnitName = '';
    this.newUnitMode = 'form';
    this.newUnitDesc = '';
    this.newUnitExec = '';
    this.newUnitWorkDir = '';
    this.newUnitRestart = true;
    this.syncNewUnitFromForm();
    this.unitViewerOpen = false;
    this.envViewerOpen = false;
    this.logExpanded = false;
    this.newUnitOpen = true;
  }

  private createNewUnit(enable: boolean): void {
    if (this.newUnitMode === 'form') {
      this.syncNewUnitFromForm();
    }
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

  private saveCurrentOverride(unit: ServiceUnit): void {
    const result = this.daemon.saveOverrideFile(unit, this.overrideEditorContent);
    if (result.code !== 0) {
      this.statusMessage = '保存 Override 失败：' + result.output;
      this.recordHistory('保存 Override', unit.name, '失败：' + result.output);
      return;
    }
    const reload = this.daemon.reloadDaemonConfiguration();
    this.recordHistory('保存 Override', unit.name, reload.code === 0 ? '成功' : '重载失败');
    this.statusMessage = reload.code === 0
      ? '已保存覆写配置并重载：' + unit.name + '（重启服务后生效）'
      : '已保存覆写配置，但重载失败：' + reload.output;
    this.refresh(false);
  }

  private deleteCurrentOverride(unit: ServiceUnit): void {
    const result = this.daemon.deleteOverrideFile(unit);
    if (result.code !== 0) {
      this.statusMessage = '删除 Override 失败：' + result.output;
      return;
    }
    const reload = this.daemon.reloadDaemonConfiguration();
    this.overrideEditorContent = this.daemon.readOverrideFile(unit);
    this.recordHistory('删除 Override', unit.name, '成功');
    this.statusMessage = reload.code === 0
      ? '已移除覆写配置并重载：' + unit.name
      : '已移除覆写配置，但重载失败：' + reload.output;
    this.refresh(false);
  }

  private resetAndRestartUnit(unit: ServiceUnit): void {
    this.daemon.resetFailed(unit.name);
    this.runAction('restart', unit.name);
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
    if (this.actionBusy) {
      return;
    }
    this.clearActionVerifyTimers();
    this.actionVerifySeq++;
    this.actionBusy = true;
    let result: CommandResult;
    try {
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
    } finally {
      this.actionBusy = false;
    }
    this.refresh(false);
    const label = this.actionLabel(action);
    if (result.code !== 0) {
      const failure = result.output.length > 0 ? result.output : name;
      this.actionNotice = label + '失败：' + name;
      this.actionNoticeDetail = failure;
      this.actionNoticeKind = 'error';
      this.actionNoticeUnit = name;
      this.statusMessage = '操作失败：' + failure;
      this.recordHistory(label, name, '失败：' + failure);
      return;
    }
    if (action === 'enable' || action === 'disable') {
      this.clearActionNotice();
      this.statusMessage = (action === 'enable' ? '已开启开机自启：' : '已关闭开机自启：') + name;
      this.recordHistory(label, name, '成功');
      return;
    }
    this.clearActionNotice();
    this.statusMessage = label + '指令已下发，正在确认 ' + name + ' 运行状态…';
    this.scheduleActionCheck(action, name, label, 900);
    this.scheduleActionCheck(action, name, label, 2400);
  }



  private startAllEnabled(): void {
    if (this.actionBusy) {
      return;
    }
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
      return this.t('用户', 'User');
    }
    if (unit.source.indexOf('/.harmonybrew/') >= 0 || unit.source.indexOf('/opt/harmonybrew/') >= 0 ||
      unit.source.indexOf('/opt/homebrew/') >= 0) {
      return 'Homebrew';
    }
    return this.t('外部', 'External');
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

  private filteredUnits(): ServiceUnit[] {
    const keyword = this.query.trim().toLowerCase();
    const list = this.units.filter((unit: ServiceUnit) => {
      let inDomain = true;
      if (this.domain === 'services') {
        inDomain = !this.isTimerUnit(unit);
      } else if (this.domain === 'timers') {
        inDomain = this.isTimerUnit(unit);
      } else if (this.domain === 'failed') {
        inDomain = this.daemon.isAbnormalUnit(unit);
      } else if (this.domain === 'readonly') {
        inDomain = this.isReadOnlyUnit(unit);
      }
      if (!inDomain) {
        return false;
      }
      let matchFilter = true;
      if (this.filter === 'active') {
        matchFilter = unit.active_state === 'active' || unit.active_state === 'activating';
      } else if (this.filter === 'stopped') {
        matchFilter = unit.active_state === 'inactive' || unit.active_state === 'deactivating';
      } else if (this.filter === 'enabled') {
        matchFilter = unit.enabled === 'enabled';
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
    const sorted = list.slice();
    sorted.sort((a: ServiceUnit, b: ServiceUnit) => {
      const pa = this.isPinned(a.name) ? 0 : 1;
      const pb = this.isPinned(b.name) ? 0 : 1;
      if (pa !== pb) {
        return pa - pb;
      }
      if (this.sortBy === 'status') {
        const rank = (u: ServiceUnit): number => {
          if (u.active_state === 'active') {
            return 0;
          }
          if (u.active_state === 'activating') {
            return 1;
          }
          if (u.active_state === 'failed') {
            return 2;
          }
          return 3;
        };
        const diff = rank(a) - rank(b);
        return diff !== 0 ? diff : (a.name < b.name ? -1 : (a.name > b.name ? 1 : 0));
      }
      if (this.sortBy === 'memory') {
        const ma = a.memory_bytes ?? 0;
        const mb = b.memory_bytes ?? 0;
        if (ma !== mb) {
          return mb - ma;
        }
      } else if (this.sortBy === 'uptime') {
        const ua = a.uptime_seconds ?? -1;
        const ub = b.uptime_seconds ?? -1;
        if (ua !== ub) {
          return ub - ua;
        }
      }
      return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0);
    });
    return sorted;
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

  private countFailed(): number {
    let count = 0;
    for (const unit of this.units) {
      if (this.daemon.isAbnormalUnit(unit)) {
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
      return this.t('启动中…', 'Starting…');
    }
    const pending = this.pendingEnabledCount();
    if (pending === 0) {
      return this.t('已启用服务均运行', 'All Enabled Running');
    }
    return this.t('启动已启用服务 (', 'Start Enabled (') + pending + ')';
  }

  private filterTitle(): string {
    if (this.domain === 'timers') {
      return this.t('定时器', 'Timers');
    }
    if (this.domain === 'failed') {
      return this.t('异常服务', 'Abnormal Services');
    }
    if (this.domain === 'readonly') {
      return this.t('只读 Unit', 'Read-Only Units');
    }
    return this.t('全部服务', 'Services');
  }


  private statusLabel(unit: ServiceUnit): string {
    if (unit.start_limit_hit === true || unit.sub_state === 'start-limit-hit') {
      return this.t('已熔断', 'Tripped');
    }
    if (unit.active_state === 'active') {
      return unit.sub_state === 'exited' ? this.t('已完成', 'Exited') : this.t('运行中', 'Running');
    }
    if (unit.active_state === 'activating') {
      return unit.restarts >= 3 ? this.t('崩溃重启中', 'Crash-loop') : this.t('重启中', 'Restarting');
    }
    if (unit.active_state === 'deactivating') {
      return this.t('停止中', 'Stopping');
    }
    if (unit.active_state === 'failed') {
      return this.t('失败', 'Failed');
    }
    return this.t('已停止', 'Stopped');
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

  private loadPinPrefs(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      this.pinPrefs = preferences.getPreferencesSync(context, { name: 'harbor_pins' });
      const raw: string = this.pinPrefs.getSync('names', '[]') as string;
      const parsed: string[] = JSON.parse(raw) as string[];
      if (parsed !== undefined && parsed !== null) {
        this.pinnedNames = parsed;
      }
    } catch (error) {
      this.pinnedNames = [];
    }
  }

  private savePinPrefs(): void {
    if (this.pinPrefs === undefined) {
      return;
    }
    try {
      this.pinPrefs.putSync('names', JSON.stringify(this.pinnedNames));
      this.pinPrefs.flushSync();
    } catch (error) {
      // Pin changes still apply immediately in memory.
    }
  }

  private isPinned(name: string): boolean {
    return this.pinnedNames.indexOf(name) >= 0;
  }

  private togglePin(name: string): void {
    const next: string[] = [];
    for (const item of this.pinnedNames) {
      if (item !== name) {
        next.push(item);
      }
    }
    if (this.isPinned(name)) {
      this.pinnedNames = next;
      this.statusMessage = '已取消置顶：' + name;
    } else {
      this.pinnedNames = [name].concat(next);
      this.statusMessage = '已置顶到列表顶部：' + name;
    }
    this.savePinPrefs();
  }

  private cliCommand(action: string, unitName: string): string {
    return 'systemctl --user ' + action + ' ' + unitName;
  }

  private restartFailedUnits(): void {
    if (this.actionBusy) {
      return;
    }
    const targets: string[] = [];
    for (const unit of this.units) {
      if (unit.active_state === 'failed') {
        targets.push(unit.name);
      }
    }
    if (targets.length === 0) {
      this.statusMessage = '当前没有异常服务';
      return;
    }
    this.actionBusy = true;
    try {
      for (const name of targets) {
        this.daemon.restartUnit(name);
      }
    } finally {
      this.actionBusy = false;
    }
    this.refresh(false);
    this.statusMessage = '已对 ' + targets.length + ' 个异常服务下发重启，正在确认…';
    const seq = ++this.actionVerifySeq;
    this.clearActionVerifyTimers();
    const t: number = setTimeout(() => {
      this.actionVerifyTimers = this.actionVerifyTimers.filter((id: number) => id !== t);
      if (seq !== this.actionVerifySeq) {
        return;
      }
      this.refresh(false);
      let ok = 0;
      const badLines: string[] = [];
      for (const name of targets) {
        const u = this.findUnit(name);
        if (u !== undefined && u.active_state === 'active') {
          ok++;
        } else if (u !== undefined) {
          badLines.push(name + '：' + this.shortStatusLine(this.extractUnitFailureHint(u)));
        }
      }
      this.statusMessage = '异常服务重启确认：' + ok + '/' + targets.length + ' 已运行';
      this.recordHistory('重启异常服务', 'failed', ok + '/' + targets.length + ' 恢复运行');
      if (badLines.length > 0) {
        this.actionNotice = '部分异常服务重启后仍未运行（' + badLines.length + ' 个）';
        this.actionNoticeDetail = badLines.slice(0, 3).join('\n');
        this.actionNoticeKind = 'error';
      }
    }, 2400);
    this.actionVerifyTimers.push(t);
  }


  private openTimerTarget(): void {
    const target = this.timerTargetText(this.selectedUnit());
    if (target === '—') {
      return;
    }
    const found = this.findUnit(target);
    if (found !== undefined) {
      this.domain = 'services';
      this.filter = 'all';
      this.detailTab = 'overview';
      this.selectUnit(found);
      this.statusMessage = '已打开触发目标：' + target;
    } else {
      this.copyText(target, '目标名称');
      this.statusMessage = '列表中未找到该目标单元，已复制名称：' + target;
    }
  }

  private sortButtonLabel(): string {
    if (this.sortBy === 'memory') {
      return this.t('排序：内存', 'Sort: Memory');
    }
    if (this.sortBy === 'uptime') {
      return this.t('排序：时长', 'Sort: Uptime');
    }
    if (this.sortBy === 'status') {
      return this.t('排序：状态', 'Sort: Status');
    }
    return this.t('排序：名称', 'Sort: Name');
  }

  private clearActionVerifyTimers(): void {
    for (const t of this.actionVerifyTimers) {
      clearTimeout(t);
    }
    this.actionVerifyTimers = [];
  }

  private clearActionNotice(): void {
    this.actionNotice = '';
    this.actionNoticeDetail = '';
    this.actionNoticeUnit = '';
  }

  private extractUnitFailureHint(unit: ServiceUnit): string {
    const raw = this.daemon.readLogTail(unit, 40);
    const lines: string[] = [];
    for (const line of raw.split('\n')) {
      const t = line.trim();
      if (t.length > 0 && t.indexOf('暂无日志输出') < 0 && t.indexOf('没有配置日志路径') < 0) {
        lines.push(t.length > 160 ? t.substring(0, 160) + '…' : t);
      }
    }
    if (lines.length === 0) {
      return '日志无新输出（' + unit.active_state + '/' + unit.sub_state + '）';
    }
    const keywords = ['error', 'fail', 'already', 'refused', 'in use', 'denied', 'unauthorized', 'exit', 'not found', '失败', '错误', '占用'];
    const preferred: string[] = [];
    for (let i = lines.length - 1; i >= 0 && preferred.length < 2; i--) {
      const low = lines[i].toLowerCase();
      for (const kw of keywords) {
        if (low.indexOf(kw) >= 0) {
          preferred.unshift(lines[i]);
          break;
        }
      }
    }
    const picked = preferred.length > 0 ? preferred : lines.slice(Math.max(0, lines.length - 2));
    return picked.join('\n');
  }

  private shortStatusLine(text: string): string {
    const first = text.split('\n')[0] || '';
    return first.length > 64 ? first.substring(0, 64) + '…' : first;
  }

  private scheduleActionCheck(action: string, name: string, label: string, delayMs: number): void {
    const seq = this.actionVerifySeq;
    const timerId: number = setTimeout(() => {
      this.actionVerifyTimers = this.actionVerifyTimers.filter((id: number) => id !== timerId);
      if (seq !== this.actionVerifySeq) {
        return;
      }
      this.evaluateActionOutcome(action, name, label, delayMs < 2000);
    }, delayMs);
    this.actionVerifyTimers.push(timerId);
  }

  private evaluateActionOutcome(action: string, name: string, label: string, isEarlyCheck: boolean): void {
    this.refresh(false);
    const unit = this.findUnit(name);
    if (unit === undefined) {
      if (!isEarlyCheck) {
        this.actionNotice = name + ' 操作后未在单元列表中找到';
        this.actionNoticeDetail = '';
        this.actionNoticeKind = 'warning';
        this.actionNoticeUnit = name;
        this.statusMessage = '未找到服务：' + name;
      }
      return;
    }
    const state = unit.active_state;
    if (action === 'stop') {
      if (state === 'inactive') {
        this.actionVerifySeq++;
        this.clearActionVerifyTimers();
        this.clearActionNotice();
        this.statusMessage = '已停止：' + name;
        this.recordHistory(label, name, '成功');
      } else if (!isEarlyCheck) {
        this.actionNotice = name + ' 停止指令已下发，当前仍为 ' + state;
        this.actionNoticeDetail = this.extractUnitFailureHint(unit);
        this.actionNoticeKind = 'warning';
        this.actionNoticeUnit = name;
        this.statusMessage = '停止确认：' + name + ' 当前为 ' + state;
        this.recordHistory(label, name, '未完全停止');
      }
      return;
    }
    if (state === 'active') {
      this.actionVerifySeq++;
      this.clearActionVerifyTimers();
      this.clearActionNotice();
      this.statusMessage = '已启动并运行：' + name;
      this.recordHistory(label, name, '成功');
      return;
    }
    if (state === 'activating') {
      if (!isEarlyCheck) {
        this.statusMessage = '服务仍在启动中：' + name;
      }
      return;
    }
    if (isEarlyCheck) {
      return;
    }
    const hint = this.extractUnitFailureHint(unit);
    const exitCode = this.exitText(unit);
    const stateDetail = state + '/' + unit.sub_state + (exitCode !== '—' ? '，退出码 ' + exitCode : '');
    this.actionNotice = name + ' 启动后未保持运行（' + stateDetail + '）';
    this.actionNoticeDetail = hint;
    this.actionNoticeKind = state === 'failed' ? 'error' : 'warning';
    this.actionNoticeUnit = name;
    this.statusMessage = '启动未成功：' + this.shortUnitName(name) + ' · ' + this.shortStatusLine(hint);
    this.recordHistory(label, name, '未保持运行');
  }

  private openStatusDetail(name: string): void {
    const res = this.daemon.unitStatus(name);
    this.statusDetailTitle = 'systemctl status · ' + name;
    this.statusDetailText = res.output.length > 0 ? res.output : ('status 退出码 ' + res.code + '，无文本输出');
    this.unitViewerOpen = false;
    this.envViewerOpen = false;
    this.logExpanded = false;
    this.newUnitOpen = false;
    this.historyOpen = false;
    this.depGraphOpen = false;
    this.statusDetailOpen = true;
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
      return this.t('启动服务', 'Start');
    }
    if (real === 'stop') {
      return this.t('停止', 'Stop');
    }
    if (real === 'restart') {
      return this.t('重启', 'Restart');
    }
    if (real === 'enable') {
      return this.t('启用自启', 'Enable');
    }
    if (real === 'disable') {
      return this.t('禁用自启', 'Disable');
    }
    return real;
  }

  private actionButtonEnabled(action: string): boolean {
    if (this.actionBusy) {
      return false;
    }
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


  private isSelectedUnitRunning(): boolean {
    const state = this.selectedUnit().active_state;
    return state === 'active' || state === 'activating';
  }

  private serviceRowKey(unit: ServiceUnit): string {
    return unit.name + '|' + unit.description + '|' + unit.source + '|' +
      unit.active_state + '|' + unit.sub_state + '|' + unit.enabled + '|' +
      unit.pid + '|' + (unit.kind ?? 'service') + '|' + (unit.template === true ? '1' : '0') +
      '|' + (unit.timer_next_seconds ?? -1);
  }

  private shortUnitName(name: string): string {
    if (name.endsWith('.service')) {
      return name.substring(0, name.length - 8);
    }
    return name;
  }

  private domainCount(): number {
    let count = 0;
    for (const unit of this.units) {
      if (this.domain === 'services' && !this.isTimerUnit(unit)) {
        count++;
      } else if (this.domain === 'timers' && this.isTimerUnit(unit)) {
        count++;
      } else if (this.domain === 'failed' && unit.active_state === 'failed') {
        count++;
      } else if (this.domain === 'readonly' && this.isReadOnlyUnit(unit)) {
        count++;
      }
    }
    return count;
  }

  private setDomain(d: string): void {
    this.domain = d;
    this.filter = 'all';
    this.ensureVisibleSelection();
  }

  private selectFilter(key: string): void {
    if (key === 'services' || key === 'timers' || key === 'failed' || key === 'readonly') {
      this.setDomain(key);
      return;
    }
    if (this.domain === 'failed' || this.domain === 'readonly') {
      this.domain = 'services';
    }
    this.filter = key;
    this.ensureVisibleSelection();
  }

  private ensureVisibleSelection(): void {
    const list = this.filteredUnits();
    let found = false;
    for (const unit of list) {
      if (unit.name === this.selectedName) {
        found = true;
        break;
      }
    }
    if (!found && list.length > 0) {
      this.selectUnit(list[0]);
    } else if (list.length === 0) {
      this.selectedName = '';
      this.logText = '';
    }
  }

  private reloadUnits(): void {
    const result = this.daemon.reloadDaemonConfiguration();
    if (result.code === 0) {
      this.statusMessage = '已重新加载服务配置';
      this.recordHistory('重新加载配置', 'daemon', '成功');
    } else {
      this.statusMessage = '重载配置失败：' + result.output;
      this.recordHistory('重新加载配置', 'daemon', '失败：' + result.output);
    }
    this.refresh(false);
  }

  private openExpandedLog(): void {
    this.logMoreOpen = false;
    this.logExpanded = true;
    if (this.logFollow) {
      setTimeout(() => {
        this.expandedLogScroller.scrollEdge(Edge.Bottom);
      }, 60);
    }
  }


  private openShortcutHelp(): void {
    this.shortcutHelpOpen = true;
  }


  private emitWindowAction(action: string): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      context.eventHub.emit('harborWindowAction', action);
    } catch (error) {
      // Window actions are best-effort.
    }
  }

  private openCommandPalette(): void {
    this.commandPaletteQuery = '';
    this.paletteIndex = 0;
    this.commandPaletteOpen = true;
    setTimeout(() => {
      focusControl.requestFocus('harborCommandPaletteInput');
    }, 50);
  }


  private closeOverlaysOnEscape(): boolean {
    if (this.commandPaletteOpen) {
      this.commandPaletteOpen = false;
      return true;
    }
    if (this.shortcutHelpOpen) {
      this.shortcutHelpOpen = false;
      return true;
    }
    if (this.logExpanded) {
      this.logExpanded = false;
      return true;
    }
    if (this.unitViewerOpen) {
      this.unitViewerOpen = false;
      return true;
    }
    if (this.envViewerOpen) {
      this.envViewerOpen = false;
      return true;
    }
    if (this.newUnitOpen) {
      this.newUnitOpen = false;
      return true;
    }
    if (this.historyOpen) {
      this.historyOpen = false;
      return true;
    }
    if (this.depGraphOpen) {
      this.depGraphOpen = false;
      return true;
    }
    if (this.statusDetailOpen) {
      this.statusDetailOpen = false;
      return true;
    }
    if (this.query.length > 0) {
      this.query = '';
      return true;
    }
    return false;
  }

  private paletteCommands(): PaletteCommand[] {
    const hasSelection = this.selectedName.length > 0 && this.findUnit(this.selectedName) !== undefined;
    const template = hasSelection ? this.isTemplateUnit(this.selectedUnit()) : true;
    const list: PaletteCommand[] = [
      { id: 'start-sel', title: '启动当前服务', hint: this.selectedName, enabled: hasSelection && !template,
        action: () => this.runAction('start', this.selectedName) },
      { id: 'stop-sel', title: '停止当前服务', hint: this.selectedName, enabled: hasSelection && !template,
        action: () => this.runAction('stop', this.selectedName) },
      { id: 'restart-sel', title: '重启当前服务', hint: this.selectedName, enabled: hasSelection && !template,
        action: () => this.runAction('restart', this.selectedName) },
      { id: 'toggle-auto', title: this.selectedUnit().enabled === 'enabled' ? '禁用当前服务开机自启' : '启用当前服务开机自启',
        hint: this.selectedName, enabled: hasSelection,
        action: () => this.runAction(this.actionButtonRealAction('toggle'), this.selectedName) },
      { id: 'start-enabled', title: '启动已启用服务', hint: '批量启动', enabled: !this.startingEnabled,
        action: () => this.startAllEnabled() },
      { id: 'refresh', title: '刷新服务状态', hint: 'Ctrl+R', enabled: true,
        action: () => this.refresh(true) },
      { id: 'reload', title: '重新加载服务配置', hint: 'daemon-reload', enabled: true,
        action: () => this.reloadUnits() },
      { id: 'new-unit', title: '新建服务…', hint: '创建 Unit', enabled: true,
        action: () => this.openNewUnit() },
      { id: 'unit-file', title: '查看 / 编辑 Unit 文件', hint: this.selectedName, enabled: hasSelection,
        action: () => this.openUnitViewer(this.selectedUnit()) },
      { id: 'env', title: '环境变量…', hint: 'environment.d', enabled: true,
        action: () => this.openEnvViewer() },
      { id: 'graph', title: '查看依赖图', hint: this.selectedName, enabled: hasSelection,
        action: () => this.openDependencyGraph() },
      { id: 'history', title: '操作历史…', hint: '' + this.historyEntries.length + ' 条', enabled: true,
        action: () => this.openHistory() },
      { id: 'console', title: '打开完整实时日志窗口', hint: 'Ctrl+`', enabled: true,
        action: () => this.openExpandedLog() },
      { id: 'theme-dark', title: '切换主题：深色', hint: '视图', enabled: true,
        action: () => this.setThemeMode('dark') },
      { id: 'theme-light', title: '切换主题：浅色', hint: '视图', enabled: true,
        action: () => this.setThemeMode('light') },
      { id: 'theme-system', title: '切换主题：跟随系统', hint: '视图', enabled: true,
        action: () => this.setThemeMode('system') },
      { id: 'autostart', title: '打开开机自启设置', hint: '系统设置', enabled: true,
        action: () => this.openAutoStartSettings() },
      { id: 'shortcuts', title: '键盘快捷键', hint: '帮助', enabled: true,
        action: () => { this.openShortcutHelp(); } }
    ];
    return list;
  }

  private filteredPaletteCommands(): PaletteCommand[] {
    const keyword = this.commandPaletteQuery.trim().toLowerCase();
    const result: PaletteCommand[] = [];
    for (const cmd of this.paletteCommands()) {
      if (!cmd.enabled) {
        continue;
      }
      if (keyword.length === 0 || cmd.title.toLowerCase().includes(keyword) ||
        cmd.hint.toLowerCase().includes(keyword)) {
        result.push(cmd);
      }
    }
    return result;
  }

  private runPaletteCommand(cmd: PaletteCommand): void {
    if (!this.commandPaletteOpen) {
      return;
    }
    this.commandPaletteOpen = false;
    setTimeout(() => {
      cmd.action();
    }, 40);
  }

  private runSelectedPaletteCommand(): void {
    const list = this.filteredPaletteCommands();
    if (list.length === 0) {
      return;
    }
    const index = Math.max(0, Math.min(this.paletteIndex, list.length - 1));
    this.runPaletteCommand(list[index]);
  }

  private adjustPaletteIndex(delta: number): void {
    const count = this.filteredPaletteCommands().length;
    if (count === 0) {
      this.paletteIndex = 0;
      return;
    }
    this.paletteIndex = (this.paletteIndex + delta + count) % count;
  }

  private handlePaletteInputKey(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    if (event.keyCode === 2070) {
      this.commandPaletteOpen = false;
      return true;
    }
    if (event.keyCode === 2012) {
      this.adjustPaletteIndex(-1);
      return true;
    }
    if (event.keyCode === 2013) {
      this.adjustPaletteIndex(1);
      return true;
    }
    if (event.keyCode === 2054) {
      this.runSelectedPaletteCommand();
      return true;
    }
    return false;
  }

  private handleKeyEvent(event: KeyEvent): void {
    if (event.type !== KeyType.Down) {
      return;
    }
    let ctrl = false;
    let shift = false;
    try {
      if (event.getModifierKeyState !== undefined) {
        ctrl = event.getModifierKeyState(['Ctrl']);
        shift = event.getModifierKeyState(['Shift']);
      }
    } catch (error) {
      ctrl = false;
    }
    if (event.keyCode === 2070) {
      if (this.closeOverlaysOnEscape()) {
        event.stopPropagation();
      }
      return;
    }
    if (this.commandPaletteOpen) {
      if (event.keyCode === 2012) {
        this.adjustPaletteIndex(-1);
        event.stopPropagation();
      } else if (event.keyCode === 2013) {
        this.adjustPaletteIndex(1);
        event.stopPropagation();
      }
      return;
    }
    if (!ctrl) {
      return;
    }
    if (event.keyCode === 2027) {
      this.openCommandPalette();
      event.stopPropagation();
    } else if (event.keyCode === 2022) {
      focusControl.requestFocus('harborServiceSearch');
      event.stopPropagation();
    } else if (event.keyCode === 2034) {
      this.refresh(true);
      event.stopPropagation();
    } else if (event.keyCode === 2018) {
      this.sidebarVisible = !this.sidebarVisible;
      event.stopPropagation();
    } else if (event.keyCode >= 2001 && event.keyCode <= 2004) {
      const keys: string[] = ['all', 'active', 'stopped', 'enabled'];
      this.selectFilter(keys[event.keyCode - 2001]);
      event.stopPropagation();
    } else if (event.keyCode === 2056) {
      this.openExpandedLog();
      event.stopPropagation();
    } else if (event.keyCode === 2058) {
      this.logFontSize = Math.min(18, this.logFontSize + 1);
      this.saveLogPrefs();
      event.stopPropagation();
    } else if (event.keyCode === 2057) {
      this.logFontSize = Math.max(9, this.logFontSize - 1);
      this.saveLogPrefs();
      event.stopPropagation();
    } else if (event.keyCode === 2000) {
      this.logFontSize = 11;
      this.saveLogPrefs();
      event.stopPropagation();
    } else if (event.keyCode === 2064 && shift) {
      this.openShortcutHelp();
      event.stopPropagation();
    }
  }


  private detailMoreMenu(): Array<MenuElement> {
    const unit = this.selectedUnit();
    const items: Array<MenuElement> = [
      {
        value: this.isPinned(unit.name) ? '取消置顶' : '置顶到列表顶部',
        action: () => {
          this.togglePin(unit.name);
        }
      },
      {
        value: '查看 / 编辑 Unit 文件',
        action: () => {
          this.openUnitViewer(unit);
        }
      },
      {
        value: '查看环境变量',
        action: () => {
          this.openEnvViewer();
        }
      },
      {
        value: '查看依赖图',
        action: () => {
          this.openDependencyGraph();
        }
      },
      {
        value: '复制重启命令',
        enabled: !this.isTemplateUnit(unit),
        action: () => {
          this.copyText(this.cliCommand('restart', unit.name), '重启命令');
        }
      },
      {
        value: '查看 systemctl status',
        action: () => {
          this.openStatusDetail(unit.name);
        }
      },
      {
        value: '复制状态查看命令',
        action: () => {
          this.copyText(this.cliCommand('status', unit.name), '状态命令');
        }
      },
      {
        value: '复制 Unit 路径',
        enabled: unit.source.length > 0,
        action: () => {
          this.copyText(unit.source, ' Unit 路径');
        }
      },
      {
        value: '复制日志路径',
        enabled: unit.log_path.length > 0,
        action: () => {
          this.copyText(unit.log_path, '日志路径');
        }
      },
      {
        value: '复制服务名称',
        action: () => {
          this.copyText(unit.name, '服务名称');
        }
      }
    ];
    return items;
  }


  private rowMenu(unit: ServiceUnit): Array<MenuElement> {
    const template = this.isTemplateUnit(unit);
    const active = unit.active_state === 'active' || unit.active_state === 'activating';
    return [
      { value: this.isPinned(unit.name) ? '取消置顶' : '置顶到列表顶部',
        action: () => { this.togglePin(unit.name); } },
      { value: '启动服务', enabled: !template && !active,
        action: () => { this.runAction('start', unit.name); } },
      { value: '停止服务', enabled: !template && active,
        action: () => { this.runAction('stop', unit.name); } },
      { value: '重启服务', enabled: !template,
        action: () => { this.runAction('restart', unit.name); } },
      { value: unit.enabled === 'enabled' ? '禁用开机自启' : '启用开机自启',
        action: () => { this.runAction(unit.enabled === 'enabled' ? 'disable' : 'enable', unit.name); } },
      { value: '复制重启命令', enabled: !template,
        action: () => { this.copyText(this.cliCommand('restart', unit.name), '重启命令'); } },
      { value: '查看 / 编辑 Unit 文件',
        action: () => { this.selectUnit(unit); this.openUnitViewer(unit); } },
      { value: '查看依赖图',
        action: () => { this.selectUnit(unit); this.openDependencyGraph(); } }
    ];
  }


  private logMoreMenu(): Array<MenuElement> {
    const items: Array<MenuElement> = [
      {
        value: '刷新日志',
        action: () => {
          this.loadLog(true);
          this.statusMessage = '已刷新日志';
        }
      },
      {
        value: '复制全部日志',
        action: () => {
          this.copyText(this.logDisplayText(), '日志');
        }
      },
      {
        value: '滚动到顶部',
        action: () => {
          this.logScroller.scrollEdge(Edge.Top);
        }
      },
      {
        value: '滚动到底部',
        action: () => {
          this.logScroller.scrollEdge(Edge.Bottom);
        }
      },
      {
        value: '显示最近 80 行' + (this.logLineLimit === 80 ? ' ✓' : ''),
        action: () => {
          this.logLineLimit = 80;
          this.saveLogPrefs();
          this.loadLog(true);
        }
      },
      {
        value: '显示最近 200 行' + (this.logLineLimit === 200 ? ' ✓' : ''),
        action: () => {
          this.logLineLimit = 200;
          this.saveLogPrefs();
          this.loadLog(true);
        }
      },
      {
        value: '显示最近 500 行' + (this.logLineLimit === 500 ? ' ✓' : ''),
        action: () => {
          this.logLineLimit = 500;
          this.saveLogPrefs();
          this.loadLog(true);
        }
      },
      {
        value: '增大字号（当前 ' + this.logFontSize + '）',
        action: () => {
          this.logFontSize = Math.min(18, this.logFontSize + 1);
          this.saveLogPrefs();
        }
      },
      {
        value: '减小字号（当前 ' + this.logFontSize + '）',
        action: () => {
          this.logFontSize = Math.max(9, this.logFontSize - 1);
          this.saveLogPrefs();
        }
      },
      {
        value: '清空日志',
        action: () => {
          this.clearCurrentLog();
        }
      }
    ];
    return items;
  }


  private fileMenu(): Array<MenuElement> {
    return [
      { value: '新建服务…', action: () => { this.openNewUnit(); } },
      { value: '环境变量…', action: () => { this.openEnvViewer(); } },
      { value: '操作历史…', action: () => { this.openHistory(); } },
      { value: '重新加载服务配置', action: () => { this.reloadUnits(); } },
      { value: '隐藏主窗口到托盘', action: () => { this.emitWindowAction('close'); } }
    ];
  }

  private editMenu(): Array<MenuElement> {
    const hasUnit = this.selectedName.length > 0;
    return [
      { value: '刷新服务', action: () => { this.refresh(true); } },
      { value: '查看 / 编辑 Unit 文件', enabled: hasUnit,
        action: () => { this.openUnitViewer(this.selectedUnit()); } },
      { value: '复制 Unit 路径', enabled: hasUnit,
        action: () => { this.copyText(this.selectedUnit().source, ' Unit 路径'); } },
      { value: '命令面板', action: () => { this.openCommandPalette(); } }
    ];
  }

  private viewMenu(): Array<MenuElement> {
    return [
      { value: (this.domain === 'services' ? '✓ ' : '') + '服务', action: () => { this.setDomain('services'); } },
      { value: (this.domain === 'timers' ? '✓ ' : '') + '定时器', action: () => { this.setDomain('timers'); } },
      { value: (this.domain === 'failed' ? '✓ ' : '') + '异常服务', action: () => { this.setDomain('failed'); } },
      { value: (this.domain === 'readonly' ? '✓ ' : '') + '只读 Unit', action: () => { this.setDomain('readonly'); } },
      { value: (this.sidebarVisible ? '✓ ' : '') + '显示侧边栏', action: () => { this.sidebarVisible = !this.sidebarVisible; } },
      { value: '放大实时日志窗口', action: () => { this.openExpandedLog(); } },
      { value: (this.themeMode === 'system' ? '✓ ' : '') + '主题：跟随系统', action: () => { this.setThemeMode('system'); } },
      { value: (this.themeMode === 'light' ? '✓ ' : '') + '主题：浅色', action: () => { this.setThemeMode('light'); } },
      { value: (this.themeMode === 'dark' ? '✓ ' : '') + '主题：深色', action: () => { this.setThemeMode('dark'); } }
    ];
  }

  private toolsMenu(): Array<MenuElement> {
    return [
      { value: this.startEnabledButtonLabel(), enabled: !this.startingEnabled && this.pendingEnabledCount() > 0,
        action: () => { this.startAllEnabled(); } },
      { value: '重新加载服务配置', action: () => { this.reloadUnits(); } },
      { value: '查看依赖图', enabled: this.selectedName.length > 0,
        action: () => { this.openDependencyGraph(); } },
      { value: '环境变量', action: () => { this.openEnvViewer(); } },
      { value: '打开开机自启设置', action: () => { this.openAutoStartSettings(); } }
    ];
  }

  private helpMenu(): Array<MenuElement> {
    return [
      { value: '键盘快捷键', action: () => { this.openShortcutHelp(); } },
      { value: '命令面板', action: () => { this.openCommandPalette(); } },
      { value: '关于服务坞', action: () => { this.openShortcutHelp(); } }
    ];
  }

  private sortMenu(): Array<MenuElement> {
    return [
      { value: (this.sortBy === 'name' ? '✓ ' : '') + this.t('名称', 'Name'), action: () => { this.sortBy = 'name'; } },
      { value: (this.sortBy === 'status' ? '✓ ' : '') + this.t('运行状态', 'Status'), action: () => { this.sortBy = 'status'; } },
      { value: (this.sortBy === 'memory' ? '✓ ' : '') + this.t('内存占用', 'Memory'), action: () => { this.sortBy = 'memory'; } },
      { value: (this.sortBy === 'uptime' ? '✓ ' : '') + this.t('运行时长', 'Uptime'), action: () => { this.sortBy = 'uptime'; } }
    ];
  }


  private statusSegWidth(key: string): number {
    if (!this.isZh()) {
      return key === 'all' ? 46 : 68;
    }
    if (key === 'active' || key === 'stopped') {
      return 64;
    }
    return 56;
  }

  private statusSegLabel(key: string): string {
    if (key === 'active') {
      return this.t('运行中', 'Running');
    }
    if (key === 'stopped') {
      return this.t('已停止', 'Stopped');
    }
    if (key === 'enabled') {
      return this.t('自启', 'Enabled');
    }
    return this.t('全部', 'All');
  }

  @Builder
  menuBarItem(label: string, menus: Array<MenuElement>) {
    Text(label)
      .fontSize(13)
      .fontColor(this.color(COLOR_INK))
      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
      .borderRadius(5)
      .backgroundColor(this.hoveredMenu === label ? this.color(COLOR_HOVER) : Color.Transparent)
      .onHover((isHover: boolean) => {
        this.hoveredMenu = isHover ? label : '';
      })
      .bindMenu(menus)
  }

  private overflowMenu(): Array<MenuElement> {
    return [
      { value: this.t('新建服务…', 'New Service…'), action: () => { this.openNewUnit(); } },
      { value: this.t('环境变量…', 'Environment…'), action: () => { this.openEnvViewer(); } },
      { value: this.t('重新加载服务配置', 'Reload Configuration'), action: () => { this.reloadUnits(); } },
      { value: this.startEnabledButtonLabel(), enabled: !this.startingEnabled && this.pendingEnabledCount() > 0,
        action: () => { this.startAllEnabled(); } },
      { value: this.t('打开开机自启设置', 'Open Auto-start Settings'), action: () => { this.openAutoStartSettings(); } },
      { value: this.t('操作历史…', 'Action History…'), action: () => { this.openHistory(); } },
      { value: this.t('切换主题（当前：', 'Theme (') + this.themeModeLabel() + this.t('）', ')'), action: () => { this.cycleThemeMode(); } },
      { value: this.t('切换语言（当前：', 'Language (') + this.languageModeLabel() + this.t('）', ')'), action: () => { this.cycleLanguageMode(); } },
      { value: this.t('快捷键与关于', 'Shortcuts & About'), action: () => { this.openShortcutHelp(); } }
    ];
  }

  @Builder
  topMenuStrip() {
    Row() {
      Text('☰')
        .fontSize(13)
        .fontColor(this.color(COLOR_MUTED))
        .width(28)
        .height(26)
        .textAlign(TextAlign.Center)
        .borderRadius(6)
        .backgroundColor(this.hoveredMenu === '__sidebar' ? this.color(COLOR_HOVER) : Color.Transparent)
        .onHover((isHover: boolean) => {
          this.hoveredMenu = isHover ? '__sidebar' : '';
        })
        .onClick(() => {
          this.sidebarVisible = !this.sidebarVisible;
        })
        .accessibilityText(this.t('切换侧边栏', 'Toggle Sidebar'))

      Text(this.t('服务坞', 'Harbor'))
        .fontSize(12.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.color(COLOR_INK))
        .margin({ left: 6 })

      Row() {}
        .layoutWeight(1)
        .height('100%')
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down) {
            this.emitWindowAction('drag');
          }
        })

      Text('Ctrl K')
        .fontSize(10)
        .fontColor(this.color(COLOR_MUTED))
        .backgroundColor(this.hoveredMenu === '__palette' ? this.color(COLOR_HOVER) : this.color(COLOR_PANEL_ALT))
        .padding({ left: 7, right: 7, top: 2, bottom: 2 })
        .borderRadius(4)
        .margin({ right: 6 })
        .onHover((isHover: boolean) => {
          this.hoveredMenu = isHover ? '__palette' : '';
        })
        .onClick(() => {
          this.openCommandPalette();
        })
        .accessibilityText('打开命令面板')

      Text('···')
        .fontSize(13)
        .fontColor(this.color(COLOR_INK))
        .width(28)
        .height(24)
        .textAlign(TextAlign.Center)
        .borderRadius(5)
        .backgroundColor(this.hoveredMenu === '__more' ? this.color(COLOR_HOVER) : this.color(COLOR_PANEL_ALT))
        .bindMenu(this.overflowMenu())
        .onHover((isHover: boolean) => {
          this.hoveredMenu = isHover ? '__more' : '';
        })
        .accessibilityText('更多操作')

      Row({ space: 4 }) {
        this.winCtrlButton('minimize')
        this.winCtrlButton('zoom')
        this.winCtrlButton('close')
      }
      .margin({ left: 8, right: 2 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(36)
    .padding({ left: 8, right: 8 })
    .backgroundColor(this.color(COLOR_PANEL))
    .border({ width: { bottom: 1 }, color: this.color(COLOR_LINE) })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  filterItem(key: string, label: string, iconText: string) {
    Row({ space: 8 }) {
      Text(iconText)
        .fontSize(12)
        .fontColor(this.domain === key ? this.color(COLOR_ACCENT_TEXT) : this.color(COLOR_MUTED))
        .width(20)
        .textAlign(TextAlign.Center)
      Text(label)
        .fontSize(13)
        .fontWeight(this.domain === key ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.domain === key ? this.color(COLOR_ACCENT_TEXT) : this.color(COLOR_INK))
        .layoutWeight(1)
      if (key === 'failed' && this.countFailed() > 0) {
        Text('' + this.countFailed())
          .fontSize(9.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.color(COLOR_DANGER))
          .backgroundColor(this.color(COLOR_DANGER_SOFT))
          .padding({ left: 7, right: 7 })
          .height(18)
          .borderRadius(9)
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .height(34)
    .padding({ left: 8, right: 8 })
    .borderRadius(6)
    .backgroundColor(this.domain === key
      ? this.color(COLOR_SELECTED)
      : (this.hoveredNavKey === key ? this.color(COLOR_HOVER) : Color.Transparent))
    .onHover((isHover: boolean) => {
      this.hoveredNavKey = isHover ? key : '';
    })
    .onClick(() => {
      this.setDomain(key);
    })
  }

  @Builder
  sideActionItem(key: string, label: string, iconText: string, action: () => void) {
    Row({ space: 8 }) {
      Text(iconText)
        .fontSize(12)
        .fontColor(this.color(COLOR_MUTED))
        .width(20)
        .textAlign(TextAlign.Center)
      Text(label)
        .fontSize(13)
        .fontColor(this.color(COLOR_INK))
        .layoutWeight(1)
    }
    .width('100%')
    .height(34)
    .padding({ left: 8, right: 8 })
    .borderRadius(6)
    .backgroundColor(this.hoveredNavKey === key ? this.color(COLOR_HOVER) : Color.Transparent)
    .onHover((isHover: boolean) => {
      this.hoveredNavKey = isHover ? key : '';
    })
    .onClick(() => {
      action();
    })
  }

  @Builder
  sidebarPane() {
    Column() {
      Scroll() {
        Column({ space: 2 }) {
          Row({ space: 10 }) {
            Image($r('app.media.startIcon'))
              .width(26)
              .height(26)
              .borderRadius(6)
            Text(this.t('服务坞', 'Harbor'))
              .fontSize(16)
              .fontWeight(600)
              .fontColor(this.color(COLOR_INK))
          }
          .width('100%')
          .height(44)
          .padding({ left: 8, right: 8 })
          .margin({ bottom: 4 })
          .alignItems(VerticalAlign.Center)

          this.filterItem('services', this.t('全部服务', 'All Services'), '▤')
          this.filterItem('failed', this.t('异常服务', 'Abnormal'), '!')
          this.filterItem('timers', this.t('定时器', 'Timers'), '◷')

          Row()
            .width('100%')
            .height(1)
            .backgroundColor(this.color(COLOR_LINE))
            .margin({ top: 8, bottom: 8 })

          this.sideActionItem('side-env', this.t('环境变量', 'Environment'), '≡', () => {
            this.openEnvViewer();
          })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.TopStart)
      .scrollBar(BarState.Off)

      if (this.autoStartupState === 'disabled') {
        Row() {
          Text(this.t('开机自启未开启', 'Auto-start off'))
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color(COLOR_ACCENT_TEXT))
          Blank()
          Text(this.t('去设置', 'Settings'))
            .fontSize(11)
            .fontColor(this.color(COLOR_CTA))
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .margin({ bottom: 8 })
        .borderRadius(7)
        .backgroundColor(this.color(COLOR_WARNING_SOFT))
        .onClick(() => {
          this.openAutoStartSettings();
        })
      }

      Row({ space: 6 }) {
        Circle()
          .width(6)
          .height(6)
          .fill(this.daemonPid > 0 ? this.color(COLOR_RUNNING) : this.color(COLOR_DIM))
        Text(this.daemonPid > 0 ? this.t('Harbor 执行端已连接', 'Harbor daemon ready') : this.daemonStatusLabel())
          .fontSize(11)
          .fontColor(this.color(COLOR_MUTED))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .alignItems(VerticalAlign.Center)

      Row() {
        Text(this.t('主题 · ', 'Theme · ') + this.themeModeLabel())
          .fontSize(10.5)
          .fontColor(this.color(COLOR_MUTED))
          .onClick(() => {
            this.cycleThemeMode();
          })
        Text('  |  ')
          .fontSize(10)
          .fontColor(this.color(COLOR_DIM))
        Text(this.t('语言 · ', 'Lang · ') + this.languageModeLabel())
          .fontSize(10.5)
          .fontColor(this.color(COLOR_MUTED))
          .onClick(() => {
            this.cycleLanguageMode();
          })
        Blank()
      }
      .width('100%')
      .padding({ left: 12, right: 10, bottom: 4 })
      .alignItems(VerticalAlign.Center)
    }
    .width(this.sidebarWidth)
    .height('100%')
    .padding({ left: 8, right: 8, bottom: 6, top: 8 })
    .backgroundColor(this.color(COLOR_PANEL))
  }

  @Builder
  statusSegControl() {
    Row({ space: 2 }) {
      ForEach(['all', 'active', 'stopped', 'enabled'], (key: string) => {
        Button(this.statusSegLabel(key))
          .width(this.statusSegWidth(key))
          .height(24)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.filter === key ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.filter === key ? this.color(COLOR_CTA) : Color.Transparent)
          .borderRadius(5)
          .padding(0)
          .onClick(() => {
            this.selectFilter(key);
          })
      }, (key: string) => key)
    }
    .padding(2)
    .borderRadius(7)
    .backgroundColor(this.color(COLOR_PANEL_ALT))
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  actionNoticeBanner() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(this.actionNoticeKind === 'error' ? '!' : '!')
          .fontSize(11)
          .fontWeight(600)
          .fontColor(this.color(COLOR_DANGER))
          .width(16)
          .height(16)
          .borderRadius(8)
          .backgroundColor(this.color(COLOR_DANGER_SOFT))
          .textAlign(TextAlign.Center)
        Text(this.actionNotice)
          .fontSize(12)
          .fontWeight(600)
          .fontColor(this.color(COLOR_INK))
          .layoutWeight(1)
          .maxLines(2)
        if (this.actionNoticeUnit.length > 0) {
          Text('systemctl status')
            .fontSize(11)
            .fontColor(this.color(COLOR_CTA))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .onClick(() => {
              this.openStatusDetail(this.actionNoticeUnit);
            })
        }
        Text('×')
          .fontSize(14)
          .fontColor(this.color(COLOR_MUTED))
          .width(20)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.clearActionNotice();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.actionNoticeDetail.length > 0) {
        Text(this.actionNoticeDetail)
          .fontSize(11)
          .fontFamily('monospace')
          .fontColor(this.color(COLOR_INK))
          .width('100%')
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)
          .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
      }
    }
    .width('100%')
    .padding(12)
    .margin({ left: 12, right: 12, top: 10 })
    .borderRadius(8)
    .backgroundColor(this.actionNoticeKind === 'error' ? this.color(COLOR_DANGER_SOFT) : this.color(COLOR_WARNING_SOFT))
    .border({ width: 1, color: this.color(COLOR_LINE) })
  }

  @Builder
  centerPane() {
    Column() {
      Column({ space: 12 }) {
        Row() {
          Column({ space: 4 }) {
            Text(this.filterTitle())
              .fontSize(17)
              .fontWeight(600)
              .fontColor(this.color(COLOR_INK))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.listSubtitleText())
              .fontSize(12)
              .fontColor(this.color(COLOR_MUTED))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Row({ space: 6 }) {
            this.searchGlyph()
            TextInput({ placeholder: this.t('搜索服务名称、描述或命令', 'Search service name, description, or command'), text: this.query })
              .fontSize(12)
              .fontColor(this.color(COLOR_INK))
              .placeholderColor(this.color(COLOR_DIM))
              .height(26)
              .layoutWeight(1)
              .backgroundColor(Color.Transparent)
              .padding(0)
              .id('harborServiceSearch')
              .onChange((value: string) => {
                this.query = value;
              })
            if (this.query.length > 0) {
              Text(this.t('清除', 'Clear'))
                .fontSize(11)
                .fontColor(this.color(COLOR_CTA))
                .padding({ left: 4, right: 2 })
                .onClick(() => {
                  this.query = '';
                })
            }
          }
          .width(240)
          .height(30)
          .padding({ left: 8, right: 6 })
          .borderRadius(6)
          .backgroundColor(this.color(COLOR_SURFACE))
          .border({ width: 1, color: this.color(COLOR_BORDER) })
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.domain === 'services' || this.domain === 'timers') {
          this.statusSegControl()
        }

        Row({ space: 8 }) {
          if (this.domain === 'failed') {
            Button(this.actionBusy ? '正在重启…' : '一键重启异常服务 (' + this.countFailed() + ')')
              .height(28)
              .padding({ left: 10, right: 10 })
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
              .backgroundColor(this.color(COLOR_CTA))
              .borderRadius(6)
              .enabled(!this.actionBusy && this.countFailed() > 0)
              .onClick(() => {
                this.restartFailedUnits();
              })
          } else if (this.domain === 'services') {
            Button(this.startEnabledButtonLabel())
              .height(28)
              .padding({ left: 10, right: 10 })
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.color(COLOR_INK))
              .backgroundColor(this.color(COLOR_PANEL_ALT))
              .border({ width: 1, color: this.color(COLOR_BORDER) })
              .borderRadius(6)
              .enabled(!this.startingEnabled && this.pendingEnabledCount() > 0 && !this.actionBusy)
              .onClick(() => {
                this.startAllEnabled();
              })
            Button(this.t('+ 新建', '+ New'))
              .height(28)
              .padding({ left: 10, right: 10 })
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
              .backgroundColor(this.color(COLOR_CTA))
              .borderRadius(6)
              .onClick(() => {
                this.openNewUnit();
              })
            if (this.countFailed() > 0) {
              Button(this.t('查看异常 (', 'Abnormal (') + this.countFailed() + ')')
                .height(28)
                .padding({ left: 10, right: 10 })
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.color(COLOR_DANGER))
                .backgroundColor(this.color(COLOR_DANGER_SOFT))
                .borderRadius(6)
                .onClick(() => {
                  this.setDomain('failed');
                })
            }
          }
          Blank()
          Button(this.sortButtonLabel())
            .height(28)
            .padding({ left: 10, right: 10 })
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .border({ width: 1, color: this.color(COLOR_BORDER) })
            .borderRadius(6)
            .bindMenu(this.sortMenu())
          Button('刷新')
            .height(28)
            .padding({ left: 10, right: 10 })
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .border({ width: 1, color: this.color(COLOR_BORDER) })
            .borderRadius(6)
            .onClick(() => {
              this.refresh(true);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding(16)
      .border({ width: { bottom: 1 }, color: this.color(COLOR_LINE) })
      .alignItems(HorizontalAlign.Start)

      if (this.daemonPid <= 0) {
        Row() {
          Text(this.daemonStarting ? '正在启动守护进程…' : '守护进程启动失败')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.daemonError.length > 0 ? this.color(COLOR_DANGER) : this.color(COLOR_ACCENT_TEXT))
            .margin({ left: 6 })
          Text('  ' + this.daemonDetailText())
            .fontSize(11)
            .fontColor(this.color(COLOR_MUTED))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text('重试')
            .fontSize(11)
            .fontColor(this.color(COLOR_CTA))
            .onClick(() => {
              this.daemonStarting = true;
              this.startupPollCount = 0;
              this.pollDaemonStartup();
            })
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        .backgroundColor(this.daemonError.length > 0 ? this.color(COLOR_DANGER_SOFT) : this.color(COLOR_WARNING_SOFT))
      }

      if (this.actionNotice.length > 0) {
        this.actionNoticeBanner()
      }

      Column() {
        if (this.filteredUnits().length === 0) {
          Column({ space: 8 }) {
            Text(this.domainCount() === 0 ? '○' : '⌕')
              .fontSize(24)
              .fontColor(this.color(COLOR_DIM))
            Text(this.domainCount() === 0
              ? (this.domain === 'timers' ? '暂无定时器单元' : '此分类下没有服务')
              : '没有匹配的服务')
              .fontSize(14)
              .fontWeight(600)
              .fontColor(this.color(COLOR_INK))
            Text(this.domainCount() === 0
              ? '在 ~/.config/systemd/user 或 Homebrew opt 中添加单元'
              : '尝试清空搜索关键词或切换筛选')
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
              .textAlign(TextAlign.Center)
            if (this.query.length > 0) {
              Button('清除搜索')
                .height(28)
                .fontSize(12)
                .fontColor(this.color(COLOR_INK))
                .backgroundColor(this.color(COLOR_PANEL_ALT))
                .border({ width: 1, color: this.color(COLOR_BORDER) })
                .borderRadius(6)
                .onClick(() => {
                  this.query = '';
                })
            }
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .padding(20)
        } else {
          List({ space: 0 }) {
            ForEach(this.filteredUnits(), (unit: ServiceUnit) => {
              ListItem() {
                this.serviceRow(unit)
              }
            }, (unit: ServiceUnit) => this.serviceRowKey(unit))
          }
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.Spring)
        }
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(this.color(COLOR_PANEL))
    }
    .layoutWeight(1)
    .height('100%')
    .backgroundColor(this.color(COLOR_PANEL))
  }

  private listSubtitleText(): string {
    if (this.domain === 'failed') {
      return this.isZh()
        ? (this.domainCount() + ' 个异常单元待处理')
        : (this.domainCount() + ' abnormal unit(s)');
    }
    if (this.domain === 'readonly') {
      return this.isZh()
        ? (this.countReadOnly() + ' 个只读来源 Unit')
        : (this.countReadOnly() + ' read-only unit(s)');
    }
    return this.isZh()
      ? (this.domainCount() + ' 个单元 · ' + this.countActive() + ' 个正在运行')
      : (this.domainCount() + ' units · ' + this.countActive() + ' running');
  }

  @Builder
  serviceRow(unit: ServiceUnit) {
    Row({ space: 9 }) {
      Circle()
        .width(6)
        .height(6)
        .fill(this.statusColor(unit))
        .flexShrink(0)

      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(this.shortUnitName(unit.name))
            .fontSize(13)
            .fontWeight(600)
            .fontColor(this.color(COLOR_INK))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          if (this.isPinned(unit.name)) {
            Text('置顶')
              .fontSize(9)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.color(COLOR_ACCENT_TEXT))
              .backgroundColor(this.color(COLOR_ACCENT_SOFT))
              .padding({ left: 5, right: 5 })
              .height(16)
              .borderRadius(4)
          }
          if (this.unitSourceLabel(unit) !== '用户') {
            Text(this.unitSourceLabel(unit))
              .fontSize(9.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.color(COLOR_ACCENT_TEXT))
              .backgroundColor(this.color(COLOR_ACCENT_SOFT))
              .padding({ left: 7, right: 7 })
              .height(18)
              .borderRadius(9)
          }
          if (this.isTemplateUnit(unit)) {
            Text('模板')
              .fontSize(9.5)
              .fontColor(this.color(COLOR_ACCENT_TEXT))
              .backgroundColor(this.color(COLOR_WARNING_SOFT))
              .padding({ left: 7, right: 7 })
              .height(18)
              .borderRadius(9)
          }
          Blank()
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(this.rowMetaText(unit))
          .fontSize(10)
          .fontFamily('monospace')
          .fontColor(this.color(COLOR_MUTED))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Row() {
        if (this.hoveredUnitName === unit.name || this.selectedName === unit.name) {
          Text('···')
            .fontSize(11)
            .fontColor(this.color(COLOR_MUTED))
            .width(24)
            .height(20)
            .textAlign(TextAlign.Center)
            .borderRadius(4)
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .bindMenu(this.rowMenu(unit))
        } else {
          Text('›')
            .fontSize(11)
            .fontColor(this.color(COLOR_DIM))
            .width(24)
            .textAlign(TextAlign.Center)
        }
      }
      .width(24)
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(52)
    .padding({ left: 12, right: 12 })
    .backgroundColor(this.selectedName === unit.name
      ? this.color(COLOR_SELECTED)
      : (this.hoveredUnitName === unit.name ? this.color(COLOR_HOVER) : Color.Transparent))
    .border({ width: { bottom: 0.5 }, color: this.color(COLOR_LINE) })
    .alignItems(VerticalAlign.Center)
    .onHover((isHover: boolean) => {
      this.hoveredUnitName = isHover ? unit.name : '';
    })
    .onClick(() => {
      this.selectUnit(unit);
    })
  }

  private rowMetaText(unit: ServiceUnit): string {
    if (this.isTimerUnit(unit)) {
      return '下次 ' + this.timerNextText(unit) + ' · ' + (unit.enabled === 'enabled' ? '自启' : '手动');
    }
    if (unit.pid > 0) {
      return this.statusLabel(unit) + ' · PID ' + unit.pid;
    }
    return this.statusLabel(unit) + ' · ' + unit.sub_state;
  }

  @Builder
  kvRow(o: KvOpts) {
    Row({ space: 8 }) {
      Text(o.label)
        .fontSize(11)
        .fontColor(this.color(COLOR_MUTED))
        .width(100)
      Text(o.value)
        .fontSize(11.5)
        .fontColor(o.fg)
        .layoutWeight(1)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .copyOption(CopyOptions.LocalDevice)
        .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
    }
    .width('100%')
    .padding({ top: 3, bottom: 3 })
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  actionButton(action: string) {
    Button(this.actionButtonLabel(action))
      .height(28)
      .padding({ left: 10, right: 10 })
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor(action === 'start'
        ? '#FFFFFF'
        : (this.actionButtonEnabled(action)
          ? (action === 'stop' ? this.color(COLOR_DANGER) : this.color(COLOR_INK))
          : this.color(COLOR_DIM)))
      .backgroundColor(action === 'start'
        ? (this.actionButtonEnabled(action) ? this.color(COLOR_CTA) : this.color(COLOR_PANEL_ALT))
        : (action === 'stop' && this.actionButtonEnabled(action) ? this.color(COLOR_DANGER_SOFT) : this.color(COLOR_PANEL_ALT)))
      .border({
        width: 1,
        color: action === 'start'
          ? (this.actionButtonEnabled(action) ? this.color(COLOR_CTA) : this.color(COLOR_PANEL_ALT))
          : this.color(COLOR_BORDER)
      })
      .borderRadius(6)
      .enabled(this.actionButtonEnabled(action))
      .onClick(() => {
        this.runAction(this.actionButtonRealAction(action), this.selectedUnit().name);
      })
  }

  @Builder
  templatePanel(unit: ServiceUnit) {
    Column({ space: 6 }) {
      Text('模板实例 · 指定实例名后启动')
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.color(COLOR_ACCENT_TEXT))
        .width('100%')
      Row({ space: 6 }) {
        Row() {
          TextInput({ placeholder: '实例名，如 work', text: this.templateInstanceName })
            .height(24)
            .fontSize(11)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(Color.Transparent)
            .padding(0)
            .onChange((value: string) => {
              this.templateInstanceName = value;
            })
        }
        .layoutWeight(1)
        .height(28)
        .padding({ left: 8, right: 8 })
        .backgroundColor(this.color(COLOR_SURFACE))
        .borderRadius(6)
        .border({ width: 1, color: this.color(COLOR_BORDER) })
        Button('启动')
          .height(28)
          .padding({ left: 10, right: 10 })
          .fontSize(11)
          .fontColor('#FFFFFF')
          .backgroundColor(this.color(COLOR_CTA))
          .borderRadius(6)
          .onClick(() => {
            this.runTemplateInstance(this.selectedUnit(), false);
          })
        Button('并启用')
          .height(28)
          .padding({ left: 10, right: 10 })
          .fontSize(11)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color(COLOR_PANEL_ALT))
          .borderRadius(6)
          .onClick(() => {
            this.runTemplateInstance(this.selectedUnit(), true);
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(10)
    .borderRadius(9)
    .backgroundColor(this.color(COLOR_WARNING_SOFT))
  }

  @Builder
  depChips(items: string[] | undefined, emptyText: string) {
    if (items === undefined || items.length === 0) {
      Text(emptyText)
        .fontSize(11)
        .fontColor(this.color(COLOR_MUTED))
        .width('100%')
    } else {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(items, (dep: string) => {
          Text(dep)
            .fontSize(10)
            .fontFamily('monospace')
            .fontColor(this.findUnit(dep) !== undefined ? this.color(COLOR_CTA) : this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_SURFACE))
            .padding({ left: 7, right: 7, top: 3, bottom: 3 })
            .margin({ right: 6, bottom: 6 })
            .borderRadius(6)
            .maxLines(1)
            .onClick(() => {
              const target = this.findUnit(dep);
              if (target !== undefined) {
                this.selectUnit(target);
              } else {
                this.copyText(dep, '依赖名称');
              }
            })
        }, (dep: string) => dep)
      }
      .width('100%')
    }
  }

  @Builder
  diagnosisCard(unit: ServiceUnit, diag: FailureDiagnosis) {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text('!')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .width(18)
          .height(18)
          .textAlign(TextAlign.Center)
          .borderRadius(9)
          .backgroundColor(this.color(COLOR_DANGER))
        Text(diag.title)
          .fontSize(12.5)
          .fontWeight(600)
          .fontColor(this.color(COLOR_DANGER))
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(diag.explanation)
        .fontSize(11)
        .fontColor(this.color(COLOR_INK))
        .width('100%')
      Text(this.t('建议：', 'Suggestion: ') + diag.suggestion)
        .fontSize(11)
        .fontColor(this.color(COLOR_MUTED))
        .width('100%')

      Row({ space: 6 }) {
        Button(this.t('查看日志', 'View Logs'))
          .height(26)
          .padding({ left: 9, right: 9 })
          .fontSize(11)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color(COLOR_SURFACE))
          .border({ width: 1, color: this.color(COLOR_BORDER) })
          .borderRadius(6)
          .onClick(() => {
            this.detailTab = 'logs';
            this.loadLog(true);
          })
        Button(this.t('编辑覆写', 'Edit Override'))
          .height(26)
          .padding({ left: 9, right: 9 })
          .fontSize(11)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color(COLOR_SURFACE))
          .border({ width: 1, color: this.color(COLOR_BORDER) })
          .borderRadius(6)
          .onClick(() => {
            if (this.overrideLoadedFor !== unit.name) {
              this.overrideEditorContent = this.daemon.readOverrideFile(unit, this.isZh());
              this.overrideLoadedFor = unit.name;
            }
            this.detailTab = 'config';
          })
        Button(this.t('重置并重启', 'Reset & Restart'))
          .height(26)
          .padding({ left: 9, right: 9 })
          .fontSize(11)
          .fontColor('#FFFFFF')
          .backgroundColor(this.color(COLOR_DANGER))
          .borderRadius(6)
          .onClick(() => {
            this.resetAndRestartUnit(unit);
          })
      }
      .width('100%')
      .margin({ top: 2 })
    }
    .width('100%')
    .padding(11)
    .borderRadius(9)
    .backgroundColor(this.color(COLOR_DANGER_SOFT))
    .border({ width: 1, color: this.color(COLOR_DANGER) })
  }

  @Builder
  detailConfigSections(unit: ServiceUnit) {
    Column({ space: 10 }) {
      Column({ space: 8 }) {
        Row({ space: 6 }) {
          Text(this.t('Drop-in 覆写配置', 'Drop-in Override'))
            .fontSize(12)
            .fontWeight(600)
            .fontColor(this.color(COLOR_INK))
            .layoutWeight(1)
          if (this.daemon.hasOverrideFile(unit)) {
            Text(this.t('已生效', 'Active'))
              .fontSize(10)
              .fontColor(this.color(COLOR_RUNNING))
              .backgroundColor(this.color(COLOR_RUNNING_SOFT))
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(4)
          }
        }
        .width('100%')

        Text(this.daemon.overrideFilePath(unit))
          .fontSize(10)
          .fontFamily('monospace')
          .fontColor(this.color(COLOR_DIM))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)

        TextArea({ placeholder: '# [Service]\n# ExecStart=\n# ExecStart=...', text: this.overrideEditorContent })
          .height(148)
          .width('100%')
          .fontSize(11.5)
          .fontFamily('monospace')
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color(COLOR_SURFACE))
          .borderRadius(8)
          .border({ width: 1, color: this.color(COLOR_BORDER) })
          .onChange((value: string) => {
            this.overrideEditorContent = value;
          })

        Row({ space: 6 }) {
          Button(this.t('保存覆写并重载', 'Save & Reload'))
            .height(28)
            .padding({ left: 10, right: 10 })
            .fontSize(11.5)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color(COLOR_CTA))
            .borderRadius(6)
            .onClick(() => {
              this.saveCurrentOverride(unit);
            })
          if (this.daemon.hasOverrideFile(unit)) {
            Button(this.t('移除覆写', 'Remove Override'))
              .height(28)
              .padding({ left: 10, right: 10 })
              .fontSize(11.5)
              .fontColor(this.color(COLOR_DANGER))
              .backgroundColor(this.color(COLOR_DANGER_SOFT))
              .borderRadius(6)
              .onClick(() => {
                this.deleteCurrentOverride(unit);
              })
          }
          Blank()
          Button(this.t('查看原 Unit', 'View Base Unit'))
            .height(28)
            .padding({ left: 10, right: 10 })
            .fontSize(11.5)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_SURFACE))
            .border({ width: 1, color: this.color(COLOR_BORDER) })
            .borderRadius(6)
            .onClick(() => {
              this.openUnitViewer(unit);
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding(12)
      .borderRadius(9)
      .backgroundColor(this.color(COLOR_PANEL_ALT))

      Column({ space: 8 }) {
        Text('依赖关系')
          .fontSize(12)
          .fontWeight(600)
          .fontColor(this.color(COLOR_INK))
          .width('100%')
        Text('Requires 依赖')
          .fontSize(11)
          .fontColor(this.color(COLOR_MUTED))
          .width('100%')
        this.depChips(unit.requires, '没有 Requires 依赖')
        Text('After 启动顺序')
          .fontSize(11)
          .fontColor(this.color(COLOR_MUTED))
          .width('100%')
        this.depChips(unit.after, '无特定启动顺序依赖')
        Text(this.dependencyText(unit.requires))
          .fontSize(10)
          .fontColor(this.color(COLOR_DIM))
          .width('100%')
          .maxLines(1)
          .copyOption(CopyOptions.LocalDevice)
      }
      .width('100%')
      .padding(12)
      .borderRadius(9)
      .backgroundColor(this.color(COLOR_PANEL_ALT))
    }
    .width('100%')
  }

  @Builder
  timerTargetRow() {
    Row({ space: 8 }) {
      Text('触发目标')
        .fontSize(11)
        .fontColor(this.color(COLOR_MUTED))
        .width(100)
      Text(this.timerTargetText(this.selectedUnit()))
        .fontSize(11.5)
        .fontColor(this.color(COLOR_CTA))
        .layoutWeight(1)
        .maxLines(2)
      Text('打开 ›')
        .fontSize(10)
        .fontColor(this.color(COLOR_CTA))
    }
    .width('100%')
    .padding({ top: 3, bottom: 3 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.openTimerTarget();
    })
  }

  @Builder
  detailPane() {
    Column({ space: 10 }) {
      Row({ space: 9 }) {
        Column() {
          Text('▣')
            .fontSize(22)
            .fontColor(this.color(COLOR_ACCENT))
        }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .borderRadius(10)
        .border({ width: 1, color: this.color(COLOR_ACCENT) })

        Column({ space: 4 }) {
          Text(this.selectedUnit().name)
            .fontSize(16)
            .fontWeight(600)
            .fontColor(this.color(COLOR_INK))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Row({ space: 6 }) {
            Text(this.statusLabel(this.selectedUnit()))
              .fontSize(9.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.statusColor(this.selectedUnit()))
              .backgroundColor(this.statusSoftColor(this.selectedUnit()))
              .padding({ left: 7, right: 7 })
              .height(18)
              .borderRadius(9)
            if (this.selectedUnit().pid > 0) {
              Text('PID ' + this.selectedUnit().pid)
                .fontSize(10)
                .fontFamily('monospace')
                .fontColor(this.color(COLOR_DIM))
            }
            Text(this.unitSourceLabel(this.selectedUnit()))
              .fontSize(10)
              .fontColor(this.color(COLOR_MUTED))
            if (this.daemon.hasOverrideFile(this.selectedUnit())) {
              Text('已覆写')
                .fontSize(9.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.color(COLOR_CTA))
                .backgroundColor(this.color(COLOR_INFO_SOFT))
                .padding({ left: 6, right: 6 })
                .height(18)
                .borderRadius(9)
            }
          }
          .alignItems(VerticalAlign.Center)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.isTemplateUnit(this.selectedUnit())) {
        this.templatePanel(this.selectedUnit())
      } else {
        Row({ space: 6 }) {
          if (this.isSelectedUnitRunning()) {
            this.actionButton('stop')
            this.actionButton('restart')
          } else {
            this.actionButton('start')
            this.actionButton('restart')
          }
          Button('···')
            .height(28)
            .padding({ left: 9, right: 9 })
            .fontSize(12)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .border({ width: 1, color: this.color(COLOR_BORDER) })
            .borderRadius(6)
            .bindMenu(this.detailMoreMenu())
          Blank()
          Row({ space: 4 }) {
            Text(this.t('自启', 'Auto-start'))
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
            Toggle({ type: ToggleType.Switch, isOn: this.selectedUnit().enabled === 'enabled' })
              .selectedColor(this.color(COLOR_CTA))
              .onChange((isOn: boolean) => {
                const currentlyEnabled = this.selectedUnit().enabled === 'enabled';
                if (isOn !== currentlyEnabled) {
                  this.runAction(this.actionButtonRealAction('toggle'), this.selectedUnit().name);
                }
              })
          }
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      if (this.daemon.diagnoseFailure(this.selectedUnit(), this.logText, this.isZh()) !== undefined) {
        this.diagnosisCard(this.selectedUnit(), this.daemon.diagnoseFailure(this.selectedUnit(), this.logText, this.isZh())!)
      }

      Row({ space: 2 }) {
        Button(this.t('概览', 'Overview'))
          .width(this.isZh() ? 64 : 74)
          .height(24)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.detailTab === 'overview' ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.detailTab === 'overview' ? this.color(COLOR_CTA) : Color.Transparent)
          .borderRadius(5)
          .padding(0)
          .onClick(() => {
            this.detailTab = 'overview';
          })
        Button(this.t('实时日志', 'Live Logs'))
          .width(this.isZh() ? 76 : 78)
          .height(24)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.detailTab === 'logs' ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.detailTab === 'logs' ? this.color(COLOR_CTA) : Color.Transparent)
          .borderRadius(5)
          .padding(0)
          .onClick(() => {
            this.detailTab = 'logs';
            this.loadLog(true);
          })
        Button(this.t('配置与依赖', 'Config'))
          .width(this.isZh() ? 88 : 68)
          .height(24)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.detailTab === 'config' ? '#FFFFFF' : this.color(COLOR_INK))
          .backgroundColor(this.detailTab === 'config' ? this.color(COLOR_CTA) : Color.Transparent)
          .borderRadius(5)
          .padding(0)
          .onClick(() => {
            const u = this.selectedUnit();
            if (this.overrideLoadedFor !== u.name) {
              this.overrideEditorContent = this.daemon.readOverrideFile(u, this.isZh());
              this.overrideLoadedFor = u.name;
            }
            this.detailTab = 'config';
          })
      }
      .padding(2)
      .borderRadius(7)
      .backgroundColor(this.color(COLOR_PANEL_ALT))
      .margin({ top: 2 })
      .alignItems(VerticalAlign.Center)

      if (this.detailTab === 'overview') {
        Column() {
          this.kvRow({ label: this.t('进程 ID', 'PID'), value: this.pidText(this.selectedUnit()), fg: this.color(COLOR_INK) })
          this.kvRow({ label: this.t('运行状态', 'State'), value: this.selectedUnit().active_state + ' / ' + this.selectedUnit().sub_state, fg: this.statusColor(this.selectedUnit()) })
          this.kvRow({ label: this.t('退出码', 'Exit Code'), value: this.exitText(this.selectedUnit()), fg: this.color(COLOR_INK) })
          this.kvRow({ label: this.t('运行时长', 'Uptime'), value: this.uptimeText(this.selectedUnit()), fg: this.color(COLOR_INK) })
          this.kvRow({ label: this.t('内存占用', 'Memory'), value: this.memoryText(this.selectedUnit()), fg: this.color(COLOR_INK) })
          this.kvRow({ label: this.t('重启次数', 'Restarts'), value: '' + this.selectedUnit().restarts, fg: this.color(COLOR_INK) })
          if (this.isTimerUnit(this.selectedUnit())) {
            this.timerTargetRow()
            this.kvRow({ label: this.t('下次触发', 'Next Trigger'), value: this.timerNextText(this.selectedUnit()), fg: this.color(COLOR_ACCENT_TEXT) })
          }
          this.kvRow({ label: this.t('启动命令', 'ExecStart'), value: this.commandText(this.selectedUnit()), fg: this.color(COLOR_INK) })
          this.kvRow({ label: this.t('Unit 文件', 'Unit File'), value: this.selectedUnit().source.length > 0 ? this.selectedUnit().source : '—', fg: this.color(COLOR_INK) })
          this.kvRow({ label: this.t('日志文件', 'Log File'), value: this.selectedUnit().log_path.length > 0 ? this.selectedUnit().log_path : '—', fg: this.color(COLOR_INK) })
        }
        .width('100%')
        .padding(12)
        .borderRadius(9)
        .backgroundColor(this.color(COLOR_PANEL_ALT))
      } else if (this.detailTab === 'logs') {
        Column({ space: 8 }) {
          Row({ space: 6 }) {
            Text(this.logMetaText())
              .fontSize(10.5)
              .fontColor(this.color(COLOR_DIM))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Button('复制日志')
              .height(26)
              .padding({ left: 8, right: 8 })
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
              .backgroundColor(Color.Transparent)
              .borderRadius(6)
              .onClick(() => {
                this.copyText(this.logDisplayText(), '日志');
              })
            Button('放大')
              .height(26)
              .padding({ left: 8, right: 8 })
              .fontSize(11)
              .fontColor(this.color(COLOR_INK))
              .backgroundColor(this.color(COLOR_PANEL_ALT))
              .border({ width: 1, color: this.color(COLOR_BORDER) })
              .borderRadius(6)
              .onClick(() => {
                this.openExpandedLog();
              })
            Button('···')
              .height(26)
              .padding({ left: 8, right: 8 })
              .fontSize(12)
              .fontColor(this.color(COLOR_INK))
              .backgroundColor(this.color(COLOR_PANEL_ALT))
              .border({ width: 1, color: this.color(COLOR_BORDER) })
              .borderRadius(6)
              .bindMenu(this.logMoreMenu())
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          this.logToolbarCompact()
          this.logTerminalCard()
        }
        .width('100%')
      } else {
        this.detailConfigSections(this.selectedUnit())
      }
    }
  }

  @Builder
  inspectorPane() {
    Column() {
      if (this.selectedName.length > 0 && this.units.length > 0 && this.findUnit(this.selectedName) !== undefined) {
        Scroll() {
          Column() {
            this.detailPane()
          }
          .width('100%')
          .padding(20)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .height('100%')
        .align(Alignment.TopStart)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring)
      } else {
        Column({ space: 8 }) {
          Text(this.t('选择一个服务', 'Select a Service'))
            .fontSize(14)
            .fontWeight(600)
            .fontColor(this.color(COLOR_INK))
          Text(this.t('查看详情与实时日志', 'Inspect details and live logs'))
            .fontSize(11)
            .fontColor(this.color(COLOR_MUTED))
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .padding(24)
      }
    }
    .width(this.inspectorWidth)
    .height('100%')
    .backgroundColor(this.color(COLOR_PANEL))
  }

  @Builder
  lineLimitChip(limit: number) {
    Button('' + limit + ' 行')
      .fontSize(11)
      .height(28)
      .fontColor(this.logLineLimit === limit ? '#FFFFFF' : this.color(COLOR_INK))
      .backgroundColor(this.logLineLimit === limit ? this.color(COLOR_CTA) : this.color(COLOR_PANEL_ALT))
      .borderRadius(6)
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
      return this.color(COLOR_ACCENT_TEXT);
    }
    return this.color(COLOR_CTA);
  }

  @Builder
  logLevelChip(level: string, label: string) {
    Button(label)
      .fontSize(11)
      .height(26)
      .fontColor(this.logLevelFilter === level ? '#FFFFFF' : this.logLevelColor(level))
      .backgroundColor(this.logLevelFilter === level ? this.logLevelColor(level) : this.color(COLOR_PANEL_ALT))
      .borderRadius(6)
      .margin({ right: 4, bottom: 4 })
      .onClick(() => {
        this.logLevelFilter = level;
        this.saveLogPrefs();
        if (this.logFollow) {
          setTimeout(() => {
            this.scrollLogToBottom();
          }, 60);
        }
      })
  }

  private scrollLogToBottom() {
    if (this.logExpanded) {
      this.expandedLogScroller.scrollEdge(Edge.Bottom);
    } else {
      this.logScroller.scrollEdge(Edge.Bottom);
    }
  }

  @Builder
  logToolbarCompact() {
    Row({ space: 4 }) {
      Row() {
        TextInput({ placeholder: '搜索日志...', text: this.logQuery })
          .fontSize(11)
          .fontColor(this.color(COLOR_INK))
          .placeholderColor(this.color(COLOR_DIM))
          .height(22)
          .width('100%')
          .backgroundColor(Color.Transparent)
          .padding(0)
          .onChange((value: string) => {
            this.logQuery = value;
          })
      }
      .layoutWeight(1)
      .height(26)
      .padding({ left: 8, right: 6 })
      .backgroundColor(this.color(COLOR_SURFACE))
      .borderRadius(6)
      .border({ width: 1, color: this.color(COLOR_LINE) })

      Button('全部')
        .fontSize(10)
        .height(26)
        .padding({ left: 7, right: 7 })
        .fontColor(this.logLevelFilter === 'all' ? '#FFFFFF' : this.color(COLOR_INK))
        .backgroundColor(this.logLevelFilter === 'all' ? this.logLevelColor('all') : this.color(COLOR_PANEL_ALT))
        .borderRadius(6)
        .onClick(() => {
          this.logLevelFilter = 'all';
          this.saveLogPrefs();
        })
      Button('警告')
        .fontSize(10)
        .height(26)
        .padding({ left: 7, right: 7 })
        .fontColor(this.logLevelFilter === 'warn' ? '#FFFFFF' : this.color(COLOR_INK))
        .backgroundColor(this.logLevelFilter === 'warn' ? this.logLevelColor('warn') : this.color(COLOR_PANEL_ALT))
        .borderRadius(6)
        .onClick(() => {
          this.logLevelFilter = 'warn';
          this.saveLogPrefs();
        })
      Button('错误')
        .fontSize(10)
        .height(26)
        .padding({ left: 7, right: 7 })
        .fontColor(this.logLevelFilter === 'error' ? '#FFFFFF' : this.color(COLOR_INK))
        .backgroundColor(this.logLevelFilter === 'error' ? this.logLevelColor('error') : this.color(COLOR_PANEL_ALT))
        .borderRadius(6)
        .onClick(() => {
          this.logLevelFilter = 'error';
          this.saveLogPrefs();
        })
      Button(this.logPaused ? '继续' : '暂停')
        .fontSize(10)
        .height(26)
        .padding({ left: 7, right: 7 })
        .fontColor(this.logPaused ? '#FFFFFF' : this.color(COLOR_INK))
        .backgroundColor(this.logPaused ? this.color(COLOR_WARNING) : this.color(COLOR_PANEL_ALT))
        .borderRadius(6)
        .onClick(() => {
          this.logPaused = !this.logPaused;
          this.logFollow = !this.logPaused;
          this.saveLogPrefs();
          if (!this.logPaused) {
            this.loadLog(true);
            this.scrollLogToBottom();
          }
          this.statusMessage = this.logPaused ? '已暂停日志刷新' : '已继续日志刷新';
        })
    }
    .width('100%')
    .height(28)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  logTerminalCard() {
    Scroll(this.logScroller) {
      this.logLines(false)
    }
    .width('100%')
    .height(170)
    .backgroundColor(TERMINAL_BG)
    .borderRadius(9)
    .border({ width: 1, color: this.color(COLOR_LINE) })
    .padding(10)
    .scrollBar(BarState.Auto)
    .align(Alignment.TopStart)
  }

  @Builder
  logToolbar(expanded: boolean) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Row() {
          TextInput({ placeholder: '搜索日志...', text: this.logQuery })
            .height(24)
            .fontSize(12)
            .fontColor(this.color(COLOR_INK))
            .placeholderColor(this.color(COLOR_DIM))
            .backgroundColor(Color.Transparent)
            .padding(0)
            .onChange((value: string) => {
              this.logQuery = value;
            })
        }
        .height(30)
        .padding({ left: 10, right: 10 })
        .backgroundColor(this.color(COLOR_PANEL))
        .border({ width: 1, color: this.color(COLOR_LINE) })
        .borderRadius(6)
        .layoutWeight(1)
        if (this.logQuery.length > 0) {
          Button('清除')
            .fontSize(11)
            .height(28)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(6)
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
          .backgroundColor(this.logPaused ? this.color(COLOR_WARNING) : this.color(COLOR_PANEL_ALT))
          .borderRadius(6)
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
          .backgroundColor(this.logFollow ? this.color(COLOR_CTA) : this.color(COLOR_PANEL_ALT))
          .borderRadius(6)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logFollow = !this.logFollow;
            this.saveLogPrefs();
            if (this.logFollow) {
              this.scrollLogToBottom();
            }
          })
        Button('刷新')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color(COLOR_PANEL_ALT))
          .borderRadius(6)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.loadLog(true);
            this.statusMessage = '已刷新日志';
          })
        Button('A-')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color(COLOR_PANEL_ALT))
          .borderRadius(6)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logFontSize = Math.max(9, this.logFontSize - 1);
            this.saveLogPrefs();
          })
        Button('A+')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color(COLOR_PANEL_ALT))
          .borderRadius(6)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.logFontSize = Math.min(18, this.logFontSize + 1);
            this.saveLogPrefs();
          })
        Button('顶部')
          .fontSize(11)
          .height(28)
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color(COLOR_PANEL_ALT))
          .borderRadius(6)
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
          .backgroundColor(this.color(COLOR_PANEL_ALT))
          .borderRadius(6)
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
          .fontColor(this.color(COLOR_DANGER))
          .backgroundColor(this.color(COLOR_DANGER_SOFT))
          .borderRadius(6)
          .margin({ right: 6, bottom: 4 })
          .onClick(() => {
            this.clearCurrentLog();
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(8)
    .backgroundColor(this.color(COLOR_PANEL))
    .borderRadius(10)
  }

  @Builder
  logLines(expanded: boolean) {
    Column({ space: 1 }) {
      ForEach(this.logDisplayLines(), (line: string, index: number) => {
        Text(line.length > 0 ? line : ' ')
          .fontSize(expanded ? this.logFontSize + 1 : this.logFontSize)
          .lineHeight((expanded ? this.logFontSize + 1 : this.logFontSize) + 6)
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
  logBody() {
    Scroll(this.expandedLogScroller) {
      this.logLines(true)
    }
    .width('100%')
    .layoutWeight(1)
    .backgroundColor(TERMINAL_BG)
    .borderRadius(9)
    .padding(12)
    .scrollBar(BarState.Auto)
    .align(Alignment.TopStart)
  }


  @Builder
  consoleDrawer() {
    Row() {
      Circle()
        .width(6)
        .height(6)
        .fill(this.actionNotice.length > 0 || this.statusMessage.includes('失败')
          ? this.color(COLOR_DANGER) : this.color(COLOR_RUNNING))
      Text(this.statusMessage)
        .fontSize(11)
        .fontColor(this.color(COLOR_MUTED))
        .margin({ left: 8 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .copyOption(CopyOptions.LocalDevice)
        .layoutWeight(1)
      Text(this.t('更新于 ', 'Updated ') + this.lastRefresh)
        .fontSize(10)
        .fontColor(this.color(COLOR_DIM))
    }
    .width('100%')
    .height(28)
    .padding({ left: 14, right: 14 })
    .backgroundColor(this.color(COLOR_PANEL))
    .border({ width: { top: 1 }, color: this.color(COLOR_LINE) })
    .alignItems(VerticalAlign.Center)
  }


  @Builder
  winCtrlButton(kind: string) {
    Column() {
      if (kind === 'minimize') {
        Row()
          .width(10)
          .height(1.5)
          .backgroundColor(this.winCtrlIconColor(kind))
      } else if (kind === 'zoom') {
        Column() {}
          .width(10)
          .height(10)
          .border({ width: 1.2, color: this.winCtrlIconColor(kind) })
          .borderRadius(1.5)
      } else {
        Text('×')
          .fontSize(16)
          .fontColor(this.winCtrlIconColor(kind))
          .width(14)
          .height(18)
          .textAlign(TextAlign.Center)
          .lineHeight(16)
      }
    }
    .width(32)
    .height(26)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .borderRadius(5)
    .backgroundColor(this.winCtrlBg(kind))
    .accessibilityText(kind === 'minimize' ? '最小化窗口' : (kind === 'zoom' ? '最大化或还原窗口' : '关闭窗口到托盘'))
    .onHover((isHover: boolean) => {
      this.hoveredMenu = isHover ? '__win_' + kind : '';
    })
    .onClick(() => {
      if (kind === 'minimize') {
        this.emitWindowAction('minimize');
      } else if (kind === 'zoom') {
        this.emitWindowAction('zoom');
      } else {
        this.emitWindowAction('close');
      }
    })
  }



  private winCtrlIconColor(kind: string): ResourceColor {
    if (kind === 'close' && this.hoveredMenu === '__win_close') {
      return '#FFFFFF';
    }
    return this.color(COLOR_INK);
  }


  private winCtrlBg(kind: string): ResourceColor {
    if (this.hoveredMenu === '__win_' + kind) {
      return kind === 'close' ? '#E81123' : this.color(COLOR_HOVER);
    }
    return Color.Transparent;
  }


  @Builder
  searchGlyph() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {}
        .width(9)
        .height(9)
        .borderRadius(5)
        .border({ width: 1.5, color: this.color(COLOR_MUTED) })
        .offset({ x: 1, y: 1 })
      Row() {}
        .width(6)
        .height(1.5)
        .backgroundColor(this.color(COLOR_MUTED))
        .rotate({ angle: 45 })
        .offset({ x: 9, y: 10 })
    }
    .width(16)
    .height(16)
  }


  @Builder
  sidebarResizer() {
    Column() {
      Row()
        .width(1)
        .height('100%')
        .backgroundColor(this.color(COLOR_LINE))
    }
    .width(6)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Color.Transparent)
    .gesture(
      PanGesture({ direction: PanDirection.Horizontal })
        .onActionStart(() => {
          this.sidebarDragStartWidth = this.sidebarWidth;
        })
        .onActionUpdate((event: GestureEvent) => {
          this.sidebarWidth = Math.max(180, Math.min(320, Math.round(this.sidebarDragStartWidth + event.offsetX)));
        })
    )
  }


  @Builder
  inspectorResizer() {
    Column() {
      Row()
        .width(1)
        .height('100%')
        .backgroundColor(this.color(COLOR_LINE))
    }
    .width(6)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Color.Transparent)
    .gesture(
      PanGesture({ direction: PanDirection.Horizontal })
        .onActionStart(() => {
          this.inspectorDragStartWidth = this.inspectorWidth;
        })
        .onActionUpdate((event: GestureEvent) => {
          this.inspectorWidth = Math.max(300, Math.min(480, Math.round(this.inspectorDragStartWidth - event.offsetX)));
        })
    )
  }

  @Builder
  modalHeader(o: ModalHeaderOpts) {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(o.title)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.color(COLOR_INK))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (o.subtitle.length > 0) {
          Text(o.subtitle)
            .fontSize(11)
            .fontColor(this.color(COLOR_MUTED))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Button('关闭')
        .fontSize(12)
        .height(30)
        .fontColor(this.color(COLOR_INK))
        .backgroundColor(this.color(COLOR_PANEL_ALT))
        .borderRadius(8)
        .onClick(() => {
          o.onClose();
        })
    }
    .width('100%')
    .margin({ bottom: 14 })
    .alignItems(VerticalAlign.Center)
  }


  @Builder
  modalScrim(onClose: () => void) {
    Column() {}
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')
      .opacity(0.38)
      .onClick(() => {
        onClose();
      })
  }


  @Builder
  expandedLogPane() {
    Stack({ alignContent: Alignment.Center }) {
      this.modalScrim(() => { this.logExpanded = false; })
      Column() {
        this.modalHeader({ title: '日志 · ' + (this.selectedName.length > 0 ? this.shortUnitName(this.selectedName) : '未选择服务'), subtitle: this.logMetaText(), onClose: () => { this.logExpanded = false; } })
        this.logToolbar(true)
        this.logBody()
      }
      .width('84%')
      .height('84%')
      .padding(20)
      .borderRadius(14)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 24, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 6 })
    }
    .width('100%')
    .height('100%')
  }


  @Builder
  newUnitPane() {
    Stack({ alignContent: Alignment.Center }) {
      this.modalScrim(() => { this.newUnitOpen = false; })
      Column() {
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Text('新建服务')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_INK))
            Text('保存到 ~/.config/systemd/user/<name>.service')
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Button('仅创建')
            .fontSize(12)
            .height(32)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(8)
            .onClick(() => {
              this.createNewUnit(false);
            })
          Button('创建并启用')
            .fontSize(12)
            .height(32)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color(COLOR_CTA))
            .borderRadius(8)
            .onClick(() => {
              this.createNewUnit(true);
            })
          Button('关闭')
            .fontSize(12)
            .height(32)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(8)
            .onClick(() => {
              this.newUnitOpen = false;
            })
        }
        .width('100%')
        .margin({ bottom: 14 })

        Row({ space: 6 }) {
          Button(this.t('表单向导', 'Form Wizard'))
            .height(26)
            .padding({ left: 10, right: 10 })
            .fontSize(11.5)
            .fontColor(this.newUnitMode === 'form' ? '#FFFFFF' : this.color(COLOR_INK))
            .backgroundColor(this.newUnitMode === 'form' ? this.color(COLOR_CTA) : this.color(COLOR_PANEL_ALT))
            .borderRadius(6)
            .onClick(() => {
              this.newUnitMode = 'form';
            })
          Button(this.t('INI 源码', 'INI Source'))
            .height(26)
            .padding({ left: 10, right: 10 })
            .fontSize(11.5)
            .fontColor(this.newUnitMode === 'ini' ? '#FFFFFF' : this.color(COLOR_INK))
            .backgroundColor(this.newUnitMode === 'ini' ? this.color(COLOR_CTA) : this.color(COLOR_PANEL_ALT))
            .borderRadius(6)
            .onClick(() => {
              if (this.newUnitMode === 'form') {
                this.syncNewUnitFromForm();
              }
              this.newUnitMode = 'ini';
            })
        }
        .width('100%')
        .margin({ bottom: 10 })

        TextInput({ placeholder: '服务名称（如 my-service.service）', text: this.newUnitName })
          .height(36)
          .fontSize(12)
          .fontColor(this.color(COLOR_INK))
          .placeholderColor(this.color(COLOR_DIM))
          .backgroundColor(this.color(COLOR_PANEL))
          .borderRadius(8)
          .onChange((value: string) => {
            this.newUnitName = value;
          })

        if (this.newUnitMode === 'form') {
          Column({ space: 10 }) {
            TextInput({ placeholder: '服务描述（可选，如 本地代理服务）', text: this.newUnitDesc })
              .height(36)
              .fontSize(12)
              .fontColor(this.color(COLOR_INK))
              .placeholderColor(this.color(COLOR_DIM))
              .backgroundColor(this.color(COLOR_PANEL))
              .borderRadius(8)
              .onChange((value: string) => {
                this.newUnitDesc = value;
              })
            TextInput({ placeholder: '启动命令 ExecStart（如 /storage/Users/currentUser/.harmonybrew/bin/xxx --flag）', text: this.newUnitExec })
              .height(36)
              .fontSize(12)
              .fontFamily('monospace')
              .fontColor(this.color(COLOR_INK))
              .placeholderColor(this.color(COLOR_DIM))
              .backgroundColor(this.color(COLOR_PANEL))
              .borderRadius(8)
              .onChange((value: string) => {
                this.newUnitExec = value;
              })
            TextInput({ placeholder: '工作目录 WorkingDirectory（可选，默认用户主目录）', text: this.newUnitWorkDir })
              .height(36)
              .fontSize(12)
              .fontFamily('monospace')
              .fontColor(this.color(COLOR_INK))
              .placeholderColor(this.color(COLOR_DIM))
              .backgroundColor(this.color(COLOR_PANEL))
              .borderRadius(8)
              .onChange((value: string) => {
                this.newUnitWorkDir = value;
              })
            Row({ space: 8 }) {
              Text('异常退出时自动重启（Restart=on-failure）')
                .fontSize(12)
                .fontColor(this.color(COLOR_INK))
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.newUnitRestart })
                .selectedColor(this.color(COLOR_CTA))
                .onChange((isOn: boolean) => {
                  this.newUnitRestart = isOn;
                })
            }
            .width('100%')
            .padding({ top: 4, bottom: 4 })
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .margin({ top: 10 })
          .layoutWeight(1)
        } else {
          Text('内容需包含 [Service] 与 ExecStart=；创建后自动 daemon-reload，可选同时启用开机自启')
            .fontSize(11)
            .fontColor(this.color(COLOR_MUTED))
            .width('100%')
            .margin({ top: 6, bottom: 8 })
          TextArea({ placeholder: 'Unit 文件内容', text: this.newUnitContent })
            .fontSize(12)
            .fontColor(this.color(COLOR_INK))
            .fontFamily('monospace')
            .backgroundColor(this.color(COLOR_PANEL))
            .borderRadius(10)
            .border({ width: 1, color: this.color(COLOR_LINE) })
            .width('100%')
            .layoutWeight(1)
            .onChange((value: string) => {
              this.newUnitContent = value;
            })
        }
      }
      .width('76%')
      .height('80%')
      .padding(20)
      .borderRadius(14)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 24, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 6 })
    }
    .width('100%')
    .height('100%')
  }


  @Builder
  unitViewerPane() {
    Stack({ alignContent: Alignment.Center }) {
      this.modalScrim(() => { this.unitViewerOpen = false; })
      Column() {
        Row({ space: 8 }) {
          Column({ space: 3 }) {
            Text('Unit 文件 · ' + this.shortUnitName(this.selectedName))
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_INK))
            Text(this.selectedUnit().source)
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .copyOption(CopyOptions.LocalDevice)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Text(this.unitEditable ? '可编辑' : '只读')
            .fontSize(11)
            .fontColor(this.unitEditable ? this.color(COLOR_RUNNING) : this.color(COLOR_MUTED))
          Button('复制全部')
            .fontSize(12)
            .height(32)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(8)
            .onClick(() => {
              this.copyText(this.unitEditable ? this.unitEditorContent : this.unitText, ' Unit 文件');
            })
          if (this.unitEditable) {
            Button('保存并重载')
              .fontSize(12)
              .height(32)
              .fontColor('#FFFFFF')
              .backgroundColor(this.color(COLOR_CTA))
              .borderRadius(8)
              .onClick(() => {
                this.saveCurrentUnit(this.selectedUnit());
              })
            Button(this.unitDeleteConfirm ? '确认删除' : '删除服务')
              .fontSize(12)
              .height(32)
              .fontColor(this.color(COLOR_DANGER))
              .backgroundColor(this.color(COLOR_DANGER_SOFT))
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
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(8)
            .onClick(() => {
              this.unitViewerOpen = false;
            })
        }
        .width('100%')
        .margin({ bottom: 12 })

        Text(this.unitEditable
          ? '仅支持编辑 ~/.config/systemd/user 下的 .service；保存需包含 ExecStart=，保存后自动 daemon-reload'
          : '该 Unit 来自 Homebrew 或外部路径，只读查看；可在详情页或使用编辑器修改对应文件')
          .fontSize(11)
          .fontColor(this.color(COLOR_MUTED))
          .width('100%')
          .margin({ bottom: 8 })

        if (this.unitEditable) {
          TextArea({ placeholder: '# Unit 文件内容', text: this.unitEditorContent })
            .fontSize(12)
            .fontFamily('monospace')
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL))
            .borderRadius(10)
            .border({ width: 1, color: this.color(COLOR_LINE) })
            .width('100%')
            .layoutWeight(1)
            .onChange((value: string) => {
              this.unitEditorContent = value;
            })
        } else {
          Scroll() {
            Text(this.unitText)
              .fontSize(12)
              .fontColor('#D4D4D4')
              .fontFamily('monospace')
              .wordBreak(WordBreak.BREAK_ALL)
              .width('100%')
              .copyOption(CopyOptions.LocalDevice)
              .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
          }
          .width('100%')
          .layoutWeight(1)
          .backgroundColor(TERMINAL_BG)
          .borderRadius(10)
          .padding(14)
          .scrollBar(BarState.Auto)
          .align(Alignment.TopStart)
        }
      }
      .width('78%')
      .height('82%')
      .padding(20)
      .borderRadius(14)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 24, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 6 })
    }
    .width('100%')
    .height('100%')
  }


  @Builder
  envViewerPane() {
    Stack({ alignContent: Alignment.Center }) {
      this.modalScrim(() => { this.envViewerOpen = false; })
      Column({ space: 10 }) {
        this.modalHeader({ title: '环境变量', subtitle: 'environment.d 编辑 + 当前 manager 环境', onClose: () => { this.envViewerOpen = false; } })

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.envFiles, (name: string) => {
            Button(name)
              .fontSize(11)
              .height(28)
              .fontColor(this.envEditorName === name ? '#FFFFFF' : this.color(COLOR_INK))
              .backgroundColor(this.envEditorName === name ? this.color(COLOR_CTA) : this.color(COLOR_PANEL_ALT))
              .borderRadius(7)
              .margin({ right: 6, bottom: 6 })
              .onClick(() => {
                this.selectEnvFile(name);
              })
          }, (name: string) => name)
          Button('+ 新建')
            .fontSize(11)
            .height(28)
            .fontColor(this.color(COLOR_CTA))
            .backgroundColor(this.color(COLOR_INFO_SOFT))
            .borderRadius(7)
            .margin({ right: 6, bottom: 6 })
            .onClick(() => {
              this.newEnvFile();
            })
        }
        .width('100%')

        Row({ space: 8 }) {
          TextInput({ placeholder: '文件名（如 99-custom.conf）', text: this.envEditorName })
            .height(34)
            .fontSize(12)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL))
            .borderRadius(8)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.envEditorName = value;
            })
          Button('保存并应用')
            .fontSize(12)
            .height(34)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color(COLOR_CTA))
            .borderRadius(8)
            .onClick(() => {
              this.saveEnvFile();
            })
          Button('复制预览')
            .fontSize(12)
            .height(34)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(8)
            .onClick(() => {
              this.copyText(this.envText, '环境变量');
            })
        }
        .width('100%')

        TextArea({ placeholder: '# KEY=VALUE', text: this.envEditorContent })
          .height(150)
          .fontSize(12)
          .fontFamily('monospace')
          .fontColor(this.color(COLOR_INK))
          .backgroundColor(this.color(COLOR_PANEL))
          .borderRadius(10)
          .border({ width: 1, color: this.color(COLOR_LINE) })
          .onChange((value: string) => {
            this.envEditorContent = value;
          })

        Text('保存后写入 ~/.config/environment.d 并自动执行 daemon-reload；下方为当前配置与生效环境预览')
          .fontSize(10)
          .fontColor(this.color(COLOR_MUTED))
          .width('100%')

        Scroll() {
          Text(this.envText)
            .fontSize(12)
            .fontColor('#D4D4D4')
            .fontFamily('monospace')
            .wordBreak(WordBreak.BREAK_ALL)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(TERMINAL_BG)
        .borderRadius(10)
        .padding(14)
        .scrollBar(BarState.Auto)
        .align(Alignment.TopStart)
      }
      .width('78%')
      .height('84%')
      .padding(20)
      .borderRadius(14)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 24, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 6 })
    }
    .width('100%')
    .height('100%')
  }


  @Builder
  dependencyGraphPane() {
    Stack({ alignContent: Alignment.Center }) {
      this.modalScrim(() => { this.depGraphOpen = false; })
      Column() {
        Row({ space: 8 }) {
          Column({ space: 3 }) {
            Text('依赖图 · ' + this.shortUnitName(this.selectedName))
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_INK))
            Text('Requires / After 关系')
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Button('复制全部')
            .fontSize(12)
            .height(32)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(8)
            .onClick(() => {
              this.copyText(this.dependencyGraphText(), '依赖图');
            })
          Button('关闭')
            .fontSize(12)
            .height(32)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(8)
            .onClick(() => {
              this.depGraphOpen = false;
            })
        }
        .width('100%')
        .margin({ bottom: 14 })

        Scroll() {
          Text(this.dependencyGraphText())
            .fontSize(13)
            .fontColor('#D4D4D4')
            .fontFamily('monospace')
            .wordBreak(WordBreak.BREAK_ALL)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(TERMINAL_BG)
        .borderRadius(10)
        .padding(14)
        .scrollBar(BarState.Auto)
        .align(Alignment.TopStart)
      }
      .width('70%')
      .height('78%')
      .padding(20)
      .borderRadius(14)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 24, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 6 })
    }
    .width('100%')
    .height('100%')
  }


  @Builder
  historyPane() {
    Stack({ alignContent: Alignment.Center }) {
      this.modalScrim(() => { this.historyOpen = false; })
      Column() {
        Row({ space: 8 }) {
          Column({ space: 3 }) {
            Text('操作历史')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.color(COLOR_INK))
            Text('最近 ' + this.historyEntries.length + ' 条')
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Button('复制全部')
            .fontSize(12)
            .height(32)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(8)
            .onClick(() => {
              this.copyText(this.historyText, '操作历史');
            })
          Button('清空历史')
            .fontSize(12)
            .height(32)
            .fontColor(this.color(COLOR_DANGER))
            .backgroundColor(this.color(COLOR_DANGER_SOFT))
            .borderRadius(8)
            .onClick(() => {
              this.clearHistory();
            })
          Button('关闭')
            .fontSize(12)
            .height(32)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .borderRadius(8)
            .onClick(() => {
              this.historyOpen = false;
            })
        }
        .width('100%')
        .margin({ bottom: 14 })

        Scroll() {
          Text(this.historyText)
            .fontSize(12)
            .fontColor('#D4D4D4')
            .fontFamily('monospace')
            .wordBreak(WordBreak.BREAK_ALL)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(TERMINAL_BG)
        .borderRadius(10)
        .padding(14)
        .scrollBar(BarState.Auto)
        .align(Alignment.TopStart)
      }
      .width('72%')
      .height('80%')
      .padding(20)
      .borderRadius(14)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 24, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 6 })
    }
    .width('100%')
    .height('100%')
  }


  @Builder
  paletteRow(cmd: PaletteCommand, index: number) {
    Row() {
      Column({ space: 2 }) {
        Text(cmd.title)
          .fontSize(13)
          .fontWeight(index === this.paletteIndex ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.color(COLOR_INK))
        if (cmd.hint.length > 0) {
          Text(cmd.hint)
            .fontSize(11)
            .fontColor(this.color(COLOR_MUTED))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (cmd.hint.indexOf('Ctrl') >= 0) {
        Text(cmd.hint)
          .fontSize(11)
          .fontColor(this.color(COLOR_DIM))
          .backgroundColor(this.color(COLOR_PANEL_ALT))
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(4)
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 8, bottom: 8 })
    .borderRadius(8)
    .backgroundColor(index === this.paletteIndex ? this.color(COLOR_SELECTED) : Color.Transparent)
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.paletteIndex = index;
      }
    })
    .onClick(() => {
      this.runPaletteCommand(cmd);
    })
  }


  @Builder
  commandPalettePane() {
    Stack({ alignContent: Alignment.Top }) {
      this.modalScrim(() => { this.commandPaletteOpen = false; })
      Column({ space: 10 }) {
        Row({ space: 10 }) {
          Text('›')
            .fontSize(16)
            .fontColor(this.color(COLOR_ACCENT))
          TextInput({ placeholder: '输入命令或服务名称…', text: this.commandPaletteQuery })
            .id('harborCommandPaletteInput')
            .defaultFocus(true)
            .height(40)
            .fontSize(14)
            .fontColor(this.color(COLOR_INK))
            .placeholderColor(this.color(COLOR_DIM))
            .backgroundColor(Color.Transparent)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.commandPaletteQuery = value;
              this.paletteIndex = 0;
            })
            .onKeyEvent((event: KeyEvent): boolean => {
              return this.handlePaletteInputKey(event);
            })
            .onSubmit(() => {
              this.runSelectedPaletteCommand();
            })
          Text('Esc')
            .fontSize(10)
            .fontColor(this.color(COLOR_MUTED))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(4)
            .onClick(() => {
              this.commandPaletteOpen = false;
            })
        }
        .width('100%')
        .padding({ left: 12, right: 12 })
        .borderRadius(10)
        .backgroundColor(this.color(COLOR_PANEL))
        .border({ width: 1, color: this.color(COLOR_BORDER) })
        .alignItems(VerticalAlign.Center)

        if (this.filteredPaletteCommands().length === 0) {
          Text('没有匹配的命令')
            .fontSize(12)
            .fontColor(this.color(COLOR_MUTED))
            .padding(16)
        } else {
          Scroll() {
            Column({ space: 2 }) {
              ForEach(this.filteredPaletteCommands(), (cmd: PaletteCommand, index: number) => {
                this.paletteRow(cmd, index)
              }, (cmd: PaletteCommand) => cmd.id)
            }
            .width('100%')
          }
          .width('100%')
          .constraintSize({ maxHeight: 380 })
          .align(Alignment.Top)
          .scrollBar(BarState.Auto)
        }
      }
      .width(560)
      .margin({ top: 96 })
      .padding(14)
      .borderRadius(14)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 32, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 8 })
    }
    .width('100%')
    .height('100%')
  }


  @Builder
  shortcutHelpPane() {
    Stack({ alignContent: Alignment.Center }) {
      this.modalScrim(() => { this.shortcutHelpOpen = false; })
      Column() {
        this.modalHeader({ title: '键盘快捷键与关于', subtitle: '服务坞 Harbor · ArkUI 服务管理器', onClose: () => { this.shortcutHelpOpen = false; } })
        Column({ space: 0 }) {
          this.kvRow({ label: '命令面板', value: 'Ctrl K', fg: this.color(COLOR_INK) })
          this.kvRow({ label: '搜索服务', value: 'Ctrl F', fg: this.color(COLOR_INK) })
          this.kvRow({ label: '刷新服务列表', value: 'Ctrl R', fg: this.color(COLOR_INK) })
          this.kvRow({ label: '显示 / 隐藏侧边栏', value: 'Ctrl B', fg: this.color(COLOR_INK) })
          this.kvRow({ label: '切换服务分组（全部 / 运行中 / 已停止 / 开机自启）', value: 'Ctrl 1 – Ctrl 4', fg: this.color(COLOR_INK) })
          this.kvRow({ label: '打开完整实时日志窗口', value: 'Ctrl `', fg: this.color(COLOR_INK) })
          this.kvRow({ label: '增大 / 缩小日志字号', value: 'Ctrl = / Ctrl -', fg: this.color(COLOR_INK) })
          this.kvRow({ label: '重置日志字号', value: 'Ctrl 0', fg: this.color(COLOR_INK) })
          this.kvRow({ label: '关闭弹窗 / 清空搜索', value: 'Esc', fg: this.color(COLOR_INK) })
        }
        .width('100%')
        Text('Harbor 托管 systemd-userd 用户服务并驻留系统托盘；左键点击托盘图标可随时唤出主窗口。')
          .fontSize(11)
          .fontColor(this.color(COLOR_MUTED))
          .width('100%')
          .margin({ top: 14 })
      }
      .width(540)
      .padding(20)
      .borderRadius(14)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 24, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 6 })
    }
    .width('100%')
    .height('100%')
  }


  @Builder
  permissionGuide() {
    Column() {
      Column({ space: 16 }) {
        Image($r('app.media.startIcon'))
          .width(56)
          .height(56)
          .borderRadius(14)
        Text(this.needsRestart
          ? '权限已开启'
          : (this.waitingForGrant ? '等待开启全盘文件访问' : '允许服务坞访问本机文件'))
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.color(COLOR_INK))
          .textAlign(TextAlign.Center)
        Text(this.needsRestart
          ? '已获得文件访问权限，重新加载应用沙箱后即可进入服务坞。'
          : (this.waitingForGrant
            ? '请在系统设置中开启“允许访问全盘文件”。开启后会自动进入服务坞，无需手动重开。'
            : '服务坞需要访问用户目录以托管本机服务与定时器。请在系统设置中开启“允许访问全盘文件”。'))
          .fontSize(13)
          .lineHeight(20)
          .fontColor(this.color(COLOR_MUTED))
          .textAlign(TextAlign.Center)

        if (this.needsRestart) {
          Button('立即启动服务坞')
            .width('100%')
            .height(40)
            .fontSize(14)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color(COLOR_CTA))
            .borderRadius(10)
            .onClick(() => {
              this.requestRestart();
            })
        } else if (this.waitingForGrant) {
          Button('我已开启，立即继续')
            .width('100%')
            .height(40)
            .fontSize(14)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color(COLOR_CTA))
            .borderRadius(10)
            .onClick(() => {
              this.checkAndNotify(true);
            })
          Text(this.permissionBusy ? '正在打开设置…' : '重新打开系统设置')
            .fontSize(13)
            .fontColor(this.color(COLOR_CTA))
            .onClick(() => {
              this.requestFullDiskPermission();
            })
        } else {
          Button(this.permissionBusy ? '正在打开设置…' : '前往系统设置开启')
            .width('100%')
            .height(40)
            .fontSize(14)
            .fontColor('#FFFFFF')
            .backgroundColor(this.color(COLOR_CTA))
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
      .width(440)
      .padding(28)
      .borderRadius(16)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 24, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 6 })
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.color(COLOR_CANVAS))
  }

  @Builder
  statusDetailPane() {
    Stack({ alignContent: Alignment.Center }) {
      this.modalScrim(() => { this.statusDetailOpen = false; })
      Column() {
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Text(this.statusDetailTitle)
              .fontSize(16)
              .fontWeight(600)
              .fontColor(this.color(COLOR_INK))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('systemctl --user status 实时输出')
              .fontSize(11)
              .fontColor(this.color(COLOR_MUTED))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Button('复制输出')
            .height(28)
            .padding({ left: 10, right: 10 })
            .fontSize(12)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .border({ width: 1, color: this.color(COLOR_BORDER) })
            .borderRadius(6)
            .onClick(() => {
              this.copyText(this.statusDetailText, '状态输出');
            })
          Button('刷新')
            .height(28)
            .padding({ left: 10, right: 10 })
            .fontSize(12)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .border({ width: 1, color: this.color(COLOR_BORDER) })
            .borderRadius(6)
            .onClick(() => {
              const u = this.actionNoticeUnit.length > 0 ? this.actionNoticeUnit : this.selectedName;
              if (u.length > 0) {
                const res = this.daemon.unitStatus(u);
                this.statusDetailText = res.output.length > 0 ? res.output : ('status 退出码 ' + res.code);
              }
            })
          Button('关闭')
            .height(28)
            .padding({ left: 10, right: 10 })
            .fontSize(12)
            .fontColor(this.color(COLOR_INK))
            .backgroundColor(this.color(COLOR_PANEL_ALT))
            .border({ width: 1, color: this.color(COLOR_BORDER) })
            .borderRadius(6)
            .onClick(() => {
              this.statusDetailOpen = false;
            })
        }
        .width('100%')
        .margin({ bottom: 12 })
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Text(this.statusDetailText)
            .fontSize(12)
            .lineHeight(18)
            .fontColor('#D4D4D4')
            .fontFamily('monospace')
            .wordBreak(WordBreak.BREAK_ALL)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(TERMINAL_BG)
        .borderRadius(9)
        .padding(14)
        .scrollBar(BarState.Auto)
        .align(Alignment.TopStart)
      }
      .width('72%')
      .height('74%')
      .padding(20)
      .borderRadius(14)
      .backgroundColor(this.color(COLOR_SURFACE))
      .border({ width: 1, color: this.color(COLOR_BORDER) })
      .shadow({ radius: 24, color: this.color(COLOR_BORDER), offsetX: 0, offsetY: 6 })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack() {
      if (!this.permissionGranted || this.needsRestart) {
        this.permissionGuide()
      } else {
        Column() {
          this.topMenuStrip()

          Row() {
            if (this.sidebarVisible) {
              this.sidebarPane()
              this.sidebarResizer()
            }

            Row() {
              this.centerPane()
              this.inspectorResizer()
              this.inspectorPane()
            }
            .layoutWeight(1)
            .height('100%')
          }
          .width('100%')
          .layoutWeight(1)

          this.consoleDrawer()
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
        if (this.commandPaletteOpen) {
          this.commandPalettePane()
        }
        if (this.shortcutHelpOpen) {
          this.shortcutHelpPane()
        }
        if (this.statusDetailOpen) {
          this.statusDetailPane()
        }
      }
    }
    .width('100%')
    .height('100%')
    .onKeyEvent((event: KeyEvent) => {
      this.handleKeyEvent(event);
    })
  }
}
