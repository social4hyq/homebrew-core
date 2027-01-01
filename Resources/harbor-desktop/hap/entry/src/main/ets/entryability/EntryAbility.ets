import UIAbility from '@ohos.app.ability.UIAbility';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import fileIo from '@ohos.file.fs';
import Want from '@ohos.app.ability.Want';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import { Configuration } from '@ohos.app.ability.Configuration';
import ConfigurationConstant from '@ohos.app.ability.ConfigurationConstant';
import window from '@ohos.window';
import display from '@ohos.display';
import preferences from '@ohos.data.preferences';
import notificationManager from '@ohos.notificationManager';
import hilog from '@ohos.hilog';
import backgroundTaskManager from '@ohos.resourceschedule.backgroundTaskManager';
import wantAgent from '@ohos.wantAgent';
import image from '@ohos.multimedia.image';
import emitter from '@ohos.events.emitter';
import { BusinessError } from '@ohos.base';
import { statusBarManager } from '@kit.StatusBarExtensionKit';
import { autoStartupManager, Permissions } from '@kit.AbilityKit';
import systemdBridge from 'libsystemd_bridge.so';
import { DaemonController, HOME, RUNTIME_BIN_PATH, ServiceUnit } from '../daemon/DaemonController';
import { detectSystemChinese, pickText, resolveChinese } from '../i18n/Locale';

const TAG = 'HarborEntry';
const BUNDLE_NAME = 'com.social4hyq.harbor';
const FULL_DISK_PERM: Permissions = 'ohos.permission.ACCESS_USER_FULL_DISK';

export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | undefined = undefined;
  private windowStage: window.WindowStage | undefined = undefined;
  private daemon: DaemonController = new DaemonController();
  private startHidden: boolean = false;
  private hiddenToTray: boolean = false;
  private activated: boolean = false;
  private runtimeReady: boolean = false;
  private trayRegistered: boolean = false;
  private keepAliveStarted: boolean = false;
  private cleanedUp: boolean = false;
  private trayTimer: number = -1;
  private trayTick: number = 0;
  private traySig: string = '';
  private trayBusy: boolean = false;
  private autoStartupState: string = 'unknown';
  private unitStates: Map<string, string> = new Map<string, string>();
  private unitStatesPrimed: boolean = false;
  private notifyRequested: boolean = false;
  private permWatched: boolean = false;
  private stageWatched: boolean = false;
  private grantedAtLaunch: boolean = false;
  private restartRequested: boolean = false;
  private systemZh: boolean = true;
  private languageMode: string = 'system';

  private isZh(): boolean {
    return resolveChinese(this.languageMode, this.systemZh);
  }

  private t(zh: string, en: string): string {
    return pickText(this.isZh(), zh, en);
  }

  private readonly onPermGranted = (): void => { this.activateIfPermitted(true); };
  private readonly onRestartApp = (): void => { this.restartForFreshSandbox(); };
  private readonly onLocaleChanged = (mode?: string): void => {
    if (mode === 'system' || mode === 'zh' || mode === 'en') {
      this.languageMode = mode;
    }
    AppStorage.setOrCreate('harborLanguageMode', this.languageMode);
    this.traySig = '';
    this.refreshTrayMenu(true);
  };
  private readonly onPermChange = (info: abilityAccessCtrl.PermissionStateChangeInfo): void => {
    if (info.change === abilityAccessCtrl.PermissionStateChangeType.PERMISSION_GRANTED_OPER) {
      this.activateIfPermitted(true);
    }
  };
  private readonly onStageEvent = (ev: window.WindowStageEventType): void => {
    if (ev === window.WindowStageEventType.ACTIVE || ev === window.WindowStageEventType.SHOWN) {
      if (!this.activated) {
        this.activateIfPermitted(true);
      }
      if (this.startHidden && this.activated && !this.cleanedUp) {
        this.hideToTray();
      }
    }
  };

  private hasWeakSandboxAccess(): boolean {
    try {
      const tokenId = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
      ).appInfo.accessTokenId;
      const mgr = abilityAccessCtrl.createAtManager();
      if (mgr.checkAccessTokenSync(tokenId, 'ohos.permission.CUSTOM_SANDBOX') !==
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
      return mgr.checkAccessTokenSync(tokenId, FULL_DISK_PERM) === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        mgr.checkAccessTokenSync(tokenId, 'ohos.permission.READ_WRITE_USER_FILE') === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (e) {
      return false;
    }
  }

  private hasHostAccess(): boolean {
    try {
      return fileIo.listFileSync(HOME, { listNum: 1 }).length > 0;
    } catch (e) {
      return false;
    }
  }

  private restartForFreshSandbox(): boolean {
    if (this.restartRequested) {
      return true;
    }
    try {
      this.restartRequested = true;
      this.context.getApplicationContext().restartApp({
        bundleName: this.context.abilityInfo.bundleName,
        abilityName: this.context.abilityInfo.name
      });
      return true;
    } catch (e) {
      this.restartRequested = false;
      return false;
    }
  }

  private activateIfPermitted(fromRuntime: boolean): boolean {
    if (this.activated || this.cleanedUp) {
      return this.activated;
    }
    if (!this.hasWeakSandboxAccess()) {
      return false;
    }
    if (fromRuntime && !this.grantedAtLaunch && !this.hasHostAccess()) {
      AppStorage.setOrCreate('harborNeedsRestart', true);
      this.context.eventHub.emit('harborRestartRequired');
      return false;
    }
    this.activated = true;
    this.cleanupPermWatchers();
    AppStorage.setOrCreate('harborNeedsRestart', false);
    AppStorage.setOrCreate('harborPermissionActivated', true);
    this.context.eventHub.emit('harborPermissionActivated');
    this.ensureBundledRuntime();
    this.ensureDaemonTracked();
    this.setupTray();
    this.startKeepAlive();
    this.refreshAutoStartup();
    if (this.startHidden) {
      this.hideToTray();
      setTimeout(() => {
        if (this.startHidden && !this.cleanedUp) {
          this.hideToTray();
        }
      }, 300);
    }
    return true;
  }

  private cleanupPermWatchers(): void {
    if (this.permWatched) {
      this.permWatched = false;
      try {
        abilityAccessCtrl.createAtManager().off('selfPermissionStateChange', [FULL_DISK_PERM], this.onPermChange);
      } catch (e) { /* ignore */ }
    }
  }

  private ensureBundledRuntime(): void {
    this.daemon.setRuntimePath(RUNTIME_BIN_PATH);
    if (this.runtimeReady) {
      return;
    }
    try {
      const bytes = this.context.resourceManager.getRawFileContentSync('ohos-systemd.bin');
      if (systemdBridge.installRuntime(RUNTIME_BIN_PATH, bytes.buffer as ArrayBuffer) === 0) {
        this.runtimeReady = true;
      }
    } catch (e) {
      hilog.error(0, TAG, 'installRuntime failed: %{public}s', String(e));
    }
  }

  private ensureDaemonTracked(): void {
    this.daemon.ensureDaemon().then(() => {
      AppStorage.setOrCreate('harborDaemonError', this.daemon.errorText());
    }).catch((e: BusinessError) => {
      AppStorage.setOrCreate('harborDaemonError', e.message || JSON.stringify(e));
    });
  }

  private refreshAutoStartup(): void {
    try {
      if (!autoStartupManager.isAutoStartupSupported()) {
        this.autoStartupState = 'unsupported';
        AppStorage.setOrCreate('harborAutoStartupState', 'unsupported');
        return;
      }
      autoStartupManager.getAutoStartupStatusForSelf().then((enabled: boolean) => {
        if (this.cleanedUp) {
          return;
        }
        const next = enabled ? 'enabled' : 'disabled';
        if (next !== this.autoStartupState) {
          this.autoStartupState = next;
          AppStorage.setOrCreate('harborAutoStartupState', next);
          this.traySig = '';
          this.refreshTrayMenu(true);
        }
      }).catch(() => {});
    } catch (e) { /* ignore */ }
  }

  private showWindow(): void {
    this.startHidden = false;
    this.hiddenToTray = false;
    this.context.showAbility().catch(() => {});
    if (this.mainWindow !== undefined) {
      this.mainWindow.restore().catch(() => {});
    }
  }

  private hideToTray(): void {
    if (this.activated && !this.trayRegistered) {
      this.setupTray();
    }
    this.hiddenToTray = true;
    this.context.hideAbility().catch(() => {
      if (this.mainWindow !== undefined) {
        this.mainWindow.minimize().catch(() => {});
      }
    });
  }

  private makeTrayIcon(resId: number): image.PixelMap {
    const src = image.createImageSource(this.context.resourceManager.getMediaContentSync(resId).buffer as ArrayBuffer);
    try {
      return src.createPixelMapSync({ desiredSize: { width: 32, height: 32 } });
    } finally {
      src.release();
    }
  }

  private trayAction(code: string): statusBarManager.StatusBarMenuAction {
    return { abilityName: 'EntryAbility', notifyOnly: true, menuCode: code };
  }

  private buildTrayMenus(units: ServiceUnit[]): statusBarManager.StatusBarGroupMenu[] {
    const groups: statusBarManager.StatusBarGroupMenu[] = [];
    const primary: statusBarManager.StatusBarMenuItem[] = [];
    if (this.autoStartupState === 'disabled') {
      primary.push({ title: this.t('⚠ 开机自启未开启 · 去设置', '⚠ Auto-start off · Settings'), menuCode: 'open-autostart', menuAction: this.trayAction('open-autostart') });
    }
    primary.push(
      { title: this.t('显示服务坞主窗口', 'Open Harbor'), menuCode: 'show', menuAction: this.trayAction('show') },
      { title: this.t('刷新服务状态', 'Refresh'), menuCode: 'refresh', menuAction: this.trayAction('refresh') }
    );
    let activeCount = 0;
    let enabledCount = 0;
    let failedCount = 0;
    for (const u of units) {
      if (u.active_state === 'active') activeCount++;
      if (u.enabled === 'enabled') enabledCount++;
      if (this.daemon.isAbnormalUnit(u)) failedCount++;
    }
    primary.push({
      title: this.isZh()
        ? ('运行中 ' + activeCount + ' · 异常 ' + failedCount + ' · 自启 ' + enabledCount)
        : ('Running ' + activeCount + ' · Abnormal ' + failedCount + ' · Enabled ' + enabledCount),
      menuCode: 'summary',
      menuAction: this.trayAction('summary')
    });
    groups.push(primary);

    const sorted = units.slice().sort((a: ServiceUnit, b: ServiceUnit) => {
      const rank = (u: ServiceUnit): number => this.daemon.isAbnormalUnit(u) ? 0 : (u.active_state === 'active' ? 1 : (u.enabled === 'enabled' ? 2 : 3));
      const d = rank(a) - rank(b);
      return d !== 0 ? d : (a.name < b.name ? -1 : 1);
    });
    for (let i = 0; i < sorted.length && i < 10; i++) {
      const u = sorted[i];
      const shortName = u.name.endsWith('.service') ? u.name.substring(0, u.name.length - 8) : u.name;
      const mark = u.active_state === 'active' ? '●' : (this.daemon.isAbnormalUnit(u) ? '!' : '○');
      groups.push([{
        title: mark + ' ' + shortName,
        menuCode: 'svc:' + u.name,
        menuAction: this.trayAction('svc:' + u.name),
        subMenu: [
          { subTitle: this.t('启动', 'Start'), menuCode: 'start:' + u.name, menuAction: this.trayAction('start:' + u.name) },
          { subTitle: this.t('停止', 'Stop'), menuCode: 'stop:' + u.name, menuAction: this.trayAction('stop:' + u.name) },
          { subTitle: this.t('重启', 'Restart'), menuCode: 'restart:' + u.name, menuAction: this.trayAction('restart:' + u.name) },
          { subTitle: u.enabled === 'enabled' ? this.t('关闭自启', 'Disable') : this.t('开启自启', 'Enable'), menuCode: 'toggle:' + u.name, menuAction: this.trayAction('toggle:' + u.name) }
        ]
      }]);
    }
    groups.push([
      { title: this.t('启动已启用服务', 'Start Enabled'), menuCode: 'start-enabled', menuAction: this.trayAction('start-enabled') },
      { title: this.t('重新加载配置', 'Reload Config'), menuCode: 'reload', menuAction: this.trayAction('reload') }
    ]);
    groups.push([{ title: this.t('退出服务坞', 'Quit Harbor'), menuCode: 'quit', menuAction: this.trayAction('quit') }]);
    return groups;
  }

  private checkUnitFailures(units: ServiceUnit[]): void {
    if (!this.unitStatesPrimed) {
      if (units.length === 0) return;
      for (const u of units) this.unitStates.set(u.name, u.active_state);
      this.unitStatesPrimed = true;
      return;
    }
    for (const u of units) {
      const prev = this.unitStates.get(u.name);
      const bad = u.active_state === 'failed' || u.start_limit_hit === true;
      if (bad && prev !== undefined && prev !== 'failed') {
        if (!this.notifyRequested) {
          this.notifyRequested = true;
          notificationManager.requestEnableNotification(this.context).catch(() => {});
        }
        notificationManager.publish({
          id: 2000 + Math.abs(u.name.length * 97 + u.name.charCodeAt(0)) % 8000,
          content: {
            notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
            normal: {
              title: this.t('Harbor 服务异常', 'Harbor Service Alert'),
              text: this.isZh() ? (u.name + ' 异常退出') : (u.name + ' entered failed state'),
              additionalText: this.t('打开服务坞查看日志', 'Open Harbor to inspect logs')
            }
          }
        }).catch(() => {});
      }
      this.unitStates.set(u.name, bad ? 'failed' : u.active_state);
    }
  }

  private refreshTrayMenu(force: boolean): void {
    if (!this.trayRegistered || this.trayBusy || this.cleanedUp) return;
    this.trayBusy = true;
    try {
      const units = this.daemon.listUnits();
      this.checkUnitFailures(units);
      const sig = this.autoStartupState + '|' + (this.isZh() ? 'zh' : 'en') + '|' +
        units.map((u: ServiceUnit) => u.name + ':' + u.active_state + ':' + u.enabled + ':' + u.pid).join('|');
      if (!force && sig === this.traySig) return;
      this.traySig = sig;
      statusBarManager.updateStatusBarMenu(this.context, this.buildTrayMenus(units));
    } catch (e) { /* ignore */ } finally {
      this.trayBusy = false;
    }
  }

  private handleTrayCommand(code: string): void {
    if (code === 'show' || code === 'summary') { this.showWindow(); return; }
    if (code === 'quit') { this.cleanup(); this.context.terminateSelf().catch(() => {}); return; }
    if (code === 'open-autostart') {
      this.showWindow();
      setTimeout(() => {
        this.context.startAbility({ bundleName: 'com.huawei.hmos.settings', abilityName: 'com.huawei.hmos.settings.MainAbility', uri: 'application_settings' }).catch(() => {});
      }, 250);
      return;
    }
    if (code === 'start-enabled') this.daemon.startEnabled();
    else if (code === 'reload') this.daemon.reloadUnits();
    else if (code.startsWith('start:')) this.daemon.action('start', code.substring(6));
    else if (code.startsWith('stop:')) this.daemon.action('stop', code.substring(5));
    else if (code.startsWith('restart:')) this.daemon.action('restart', code.substring(8));
    else if (code.startsWith('toggle:')) {
      const name = code.substring(7);
      const u = this.daemon.listUnits().find((x: ServiceUnit) => x.name === name);
      if (u !== undefined) this.daemon.action(u.enabled === 'enabled' ? 'disable' : 'enable', name);
    }
    setTimeout(() => this.refreshTrayMenu(true), 400);
  }

  private setupTray(): void {
    if (this.trayRegistered) return;
    try {
      const item: statusBarManager.StatusBarItem = {
        icons: { white: this.makeTrayIcon($r('app.media.tray_white').id), black: this.makeTrayIcon($r('app.media.tray_black').id) },
        quickOperation: { title: this.t('服务坞', 'Harbor'), height: 84, abilityName: '' },
        statusBarGroupMenu: this.buildTrayMenus([]),
        hoverTips: this.t('服务坞 · ohos-systemd', 'Harbor · ohos-systemd')
      };
      try { statusBarManager.off('statusBarIconClick'); statusBarManager.off('rightMenuClick'); } catch (e) { /* ignore */ }
      statusBarManager.on('statusBarIconClick', (ev: emitter.EventData) => {
        if (ev.data !== undefined && ev.data['iconClickType'] === 'leftClick') this.showWindow();
      });
      statusBarManager.on('rightMenuClick', (ev: emitter.EventData) => {
        if (ev.data !== undefined) this.handleTrayCommand(ev.data['menuCode'] as string);
      });
      statusBarManager.addToStatusBar(this.context, item);
      this.trayRegistered = true;
      hilog.info(0, TAG, 'status bar tray registered');
      this.refreshTrayMenu(true);
      this.trayTimer = setInterval(() => {
        this.refreshTrayMenu(false);
        if (this.daemon.pid() <= 0) this.ensureDaemonTracked();
        if (++this.trayTick % 3 === 0) this.refreshAutoStartup();
      }, 4000);
    } catch (e) {
      hilog.error(0, TAG, 'setupTray failed: %{public}s', JSON.stringify(e));
    }
  }

  private startKeepAlive(): void {
    if (this.keepAliveStarted) return;
    this.keepAliveStarted = true;
    wantAgent.getWantAgent({
      wants: [{ bundleName: BUNDLE_NAME, abilityName: 'EntryAbility', parameters: { fromNotification: true } }],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: 1001,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    }).then((agent) => backgroundTaskManager.startBackgroundRunning(this.context, backgroundTaskManager.BackgroundMode.TASK_KEEPING, agent))
      .catch(() => { this.keepAliveStarted = false; });
  }

  private cleanup(): void {
    if (this.cleanedUp) return;
    this.cleanedUp = true;
    if (this.trayTimer >= 0) { clearInterval(this.trayTimer); this.trayTimer = -1; }
    this.daemon.stopDaemon();
    if (this.keepAliveStarted) backgroundTaskManager.stopBackgroundRunning(this.context).catch(() => {});
    try { statusBarManager.off('statusBarIconClick'); statusBarManager.off('rightMenuClick'); statusBarManager.removeFromStatusBar(this.context); } catch (e) { /* ignore */ }
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('harborAutoStartupState', 'unknown');
    AppStorage.setOrCreate('harborDaemonError', '');
    AppStorage.setOrCreate('harborPermissionActivated', false);
    AppStorage.setOrCreate('harborNeedsRestart', false);
    this.systemZh = detectSystemChinese(this.context.config?.language);
    AppStorage.setOrCreate('harborSystemZh', this.systemZh);
    try {
      const saved = preferences.getPreferencesSync(this.context, { name: 'harbor_locale' }).getSync('mode', 'system') as string;
      if (saved === 'system' || saved === 'zh' || saved === 'en') this.languageMode = saved;
    } catch (e) { /* default system */ }
    AppStorage.setOrCreate('harborLanguageMode', this.languageMode);

    const autoStart = launchParam?.launchReason === AbilityConstant.LaunchReason.AUTO_STARTUP;
    const hideParam = want?.parameters !== undefined &&
      (want.parameters['hideWindow'] === true || want.parameters['hide'] === true);
    this.startHidden = autoStart || hideParam;
    this.grantedAtLaunch = this.hasWeakSandboxAccess();
    this.context.eventHub.on('harborPermissionGranted', this.onPermGranted);
    this.context.eventHub.on('harborRestartApp', this.onRestartApp);
    this.context.eventHub.on('harborLocaleChanged', this.onLocaleChanged);
    if (!this.grantedAtLaunch) {
      try { abilityAccessCtrl.createAtManager().on('selfPermissionStateChange', [FULL_DISK_PERM], this.onPermChange); this.permWatched = true; } catch (e) { /* ignore */ }
    }
  }

  onNewWant(want: Want, launchParam?: AbilityConstant.LaunchParam): void {
    const autoStart = launchParam?.launchReason === AbilityConstant.LaunchReason.AUTO_STARTUP;
    const hideParam = want?.parameters !== undefined &&
      (want.parameters['hideWindow'] === true || want.parameters['hide'] === true);
    if (autoStart || hideParam) {
      if (this.activated && !this.cleanedUp) this.hideToTray();
      return;
    }
    this.showWindow();
  }

  onBackPressed(): boolean {
    if (this.activated && this.trayRegistered) {
      this.hideToTray();
      return true;
    }
    return false;
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.windowStage = windowStage;
    try {
      windowStage.on('windowStageEvent', this.onStageEvent);
      this.stageWatched = true;
    } catch (e) { /* ignore */ }
    if (this.activateIfPermitted(false) && this.startHidden) {
      this.hideToTray();
    }
    windowStage.loadContent('pages/Index', () => {
      if (this.startHidden && this.activated && !this.cleanedUp) this.hideToTray();
    });
    windowStage.on('windowStageClose', () => { this.hideToTray(); return true; });
    windowStage.getMainWindow((err: BusinessError, win: window.Window) => {
      if (err.code) return;
      this.mainWindow = win;
      try {
        const d = display.getDefaultDisplaySync();
        const scale = d.densityPixels > 0 ? d.densityPixels : 1;
        win.setWindowLimits({ minWidth: Math.round(900 * scale), minHeight: Math.round(580 * scale) }).catch(() => {});
        win.resize(Math.min(Math.round(1140 * scale), Math.floor(d.width * 0.85)), Math.min(Math.round(740 * scale), Math.floor(d.height * 0.82))).catch(() => {});
      } catch (e) { /* ignore */ }
    });
  }

  onForeground(): void {
    if (!this.activated) this.activateIfPermitted(true);
    if (this.activated && this.daemon.pid() <= 0) this.ensureDaemonTracked();
    this.refreshAutoStartup();
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    const nextZh = detectSystemChinese(newConfig.language);
    if (nextZh !== this.systemZh) {
      this.systemZh = nextZh;
      AppStorage.setOrCreate('harborSystemZh', this.systemZh);
      this.traySig = '';
      this.refreshTrayMenu(true);
    }
    if (newConfig.colorMode !== undefined) {
      AppStorage.setOrCreate('harborSystemDark', newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    }
  }

  onWindowStageDestroy(): void {
    if (this.stageWatched && this.windowStage !== undefined) {
      this.stageWatched = false;
      try {
        this.windowStage.off('windowStageEvent', this.onStageEvent);
      } catch (e) { /* ignore */ }
    }
    this.cleanupPermWatchers();
    this.windowStage = undefined;
  }

  onDestroy(): void {
    this.cleanupPermWatchers();
    this.context.eventHub.off('harborPermissionGranted', this.onPermGranted);
    this.context.eventHub.off('harborRestartApp', this.onRestartApp);
    this.context.eventHub.off('harborLocaleChanged', this.onLocaleChanged);
    this.cleanup();
  }
}
