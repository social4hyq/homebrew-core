import UIAbility from '@ohos.app.ability.UIAbility';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import fileIo from '@ohos.file.fs';
import systemdBridge from 'libsystemd_bridge.so';
import Want from '@ohos.app.ability.Want';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import { Configuration } from '@ohos.app.ability.Configuration';
import ConfigurationConstant from '@ohos.app.ability.ConfigurationConstant';
import window from '@ohos.window';
import preferences from '@ohos.data.preferences';
import display from '@ohos.display';
import notificationManager from '@ohos.notificationManager';
import hilog from '@ohos.hilog';
import backgroundTaskManager from '@ohos.resourceschedule.backgroundTaskManager';
import wantAgent from '@ohos.wantAgent';
import { BusinessError } from '@ohos.base';
import image from '@ohos.multimedia.image';
import emitter from '@ohos.events.emitter';
import { statusBarManager } from '@kit.StatusBarExtensionKit';
import { autoStartupManager, Permissions } from '@kit.AbilityKit';
import { DaemonController, RUNTIME_BIN_PATH, ServiceUnit } from '../daemon/DaemonController';
import { detectSystemChinese, pickText, resolveChinese } from '../i18n/Locale';

const DOMAIN = 0x0000;
const TAG = 'OhosSystemd';
const BUNDLE_NAME = 'com.social4hyq.harbor';
const HOST_HOME = '/storage/Users/currentUser';
const FULL_DISK_PERMISSION: Permissions = 'ohos.permission.ACCESS_USER_FULL_DISK';
const WATCHED_PERMISSIONS: Array<Permissions> = [FULL_DISK_PERMISSION];
// Logical window sizes in vp; converted to physical px via display density.
const MIN_WINDOW_WIDTH = 1080;
const MIN_WINDOW_HEIGHT = 680;
const DEFAULT_WINDOW_WIDTH = 1240;
const DEFAULT_WINDOW_HEIGHT = 800;

interface WindowDisplayMetrics {
  width: number;
  height: number;
  density: number;
}

export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | undefined = undefined;
  private daemon: DaemonController = new DaemonController();
  private startHidden: boolean = false;
  private trayRegistered: boolean = false;
  private keepAliveStarted: boolean = false;
  private keepAliveStarting: boolean = false;
  private cleanedUp: boolean = false;
  private trayTimer: number = -1;
  private trayMenuSignature: string = '';
  private trayBusy: boolean = false;
  private trayTick: number = 0;
  private autoStartupState: string = 'unknown';
  private autoStartupRequestSeq: number = 0;
  private bundledRuntimeReady: boolean = false;
  private windowPrefs: preferences.Preferences | undefined = undefined;
  private windowSaveTimer: number = -1;
  private restoringWindow: boolean = false;
  private windowRestoreTimer: number = -1;
  private customWindowSize: boolean = false;
  private windowShownLayoutApplied: boolean = false;
  private unitStates: Map<string, string> = new Map<string, string>();
  private unitStatesPrimed: boolean = false;
  private notificationPermissionRequested: boolean = false;
  private activated: boolean = false;
  private windowStage: window.WindowStage | undefined = undefined;
  private grantedAtLaunch: boolean = false;
  private restartRequested: boolean = false;
  private permissionWatcherRegistered: boolean = false;
  private windowStageEventWatched: boolean = false;
  private windowMaximized: boolean = false;
  private systemZh: boolean = true;
  private languageMode: string = 'system';

  private isZh(): boolean {
    return resolveChinese(this.languageMode, this.systemZh);
  }

  private t(zh: string, en: string): string {
    return pickText(this.isZh(), zh, en);
  }

  private loadLanguagePrefs(): void {
    try {
      const prefs = preferences.getPreferencesSync(this.context, { name: 'harbor_locale' });
      const saved: string = prefs.getSync('mode', 'system') as string;
      if (saved === 'system' || saved === 'zh' || saved === 'en') {
        this.languageMode = saved;
      }
    } catch (error) {
      this.languageMode = 'system';
    }
    AppStorage.setOrCreate('harborLanguageMode', this.languageMode);
  }

  private readonly onLocaleChangedEvent = (mode?: string): void => {
    if (mode === 'system' || mode === 'zh' || mode === 'en') {
      this.languageMode = mode;
    } else {
      this.loadLanguagePrefs();
    }
    AppStorage.setOrCreate('harborLanguageMode', this.languageMode);
    this.trayMenuSignature = '';
    this.refreshTrayMenu(true);
  };

  private readonly onPermissionGrantedEvent = (): void => {
    this.activateIfPermitted(true);
  };

  private readonly onRestartAppEvent = (): void => {
    this.restartForFreshSandbox();
  };

  private readonly onPermissionStateChange = (info: abilityAccessCtrl.PermissionStateChangeInfo): void => {
    if (info.change === abilityAccessCtrl.PermissionStateChangeType.PERMISSION_GRANTED_OPER) {
      hilog.info(DOMAIN, TAG, 'full-disk permission state changed to granted');
      this.activateIfPermitted(true);
    }
  };

  private readonly handlePermissionWindowStageEvent = (event: window.WindowStageEventType): void => {
    if (event === window.WindowStageEventType.ACTIVE || event === window.WindowStageEventType.SHOWN) {
      this.activateIfPermitted(true);
    }
  };

  private hasWeakSandboxAccess(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
      );
      // Developer ID release profiles have an empty allowed-acls list, so
      // READ_WRITE_USER_FILE is unavailable there. ACCESS_USER_FULL_DISK is a
      // manual_settings permission that local-install apps may declare and the
      // user enables once in Settings; debug ACL HAPs keep READ_WRITE_USER_FILE.
      const tokenId = bundle.appInfo.accessTokenId;
      const manager = abilityAccessCtrl.createAtManager();
      if (manager.checkAccessTokenSync(tokenId, 'ohos.permission.CUSTOM_SANDBOX') !==
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
      return manager.checkAccessTokenSync(tokenId, FULL_DISK_PERMISSION) ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        manager.checkAccessTokenSync(tokenId, 'ohos.permission.READ_WRITE_USER_FILE') ===
          abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  private hasHostDirectoryAccess(): boolean {
    try {
      return fileIo.listFileSync(HOST_HOME, { listNum: 1 }).length > 0;
    } catch (error) {
      return false;
    }
  }

  private registerPermissionWatcher(): void {
    if (this.permissionWatcherRegistered) {
      return;
    }
    try {
      abilityAccessCtrl.createAtManager().on(
        'selfPermissionStateChange',
        WATCHED_PERMISSIONS,
        this.onPermissionStateChange,
      );
      this.permissionWatcherRegistered = true;
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(DOMAIN, TAG, 'watch full-disk permission failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
    }
  }

  private unregisterPermissionWatcher(): void {
    if (!this.permissionWatcherRegistered) {
      return;
    }
    this.permissionWatcherRegistered = false;
    try {
      abilityAccessCtrl.createAtManager().off(
        'selfPermissionStateChange',
        WATCHED_PERMISSIONS,
        this.onPermissionStateChange,
      );
    } catch (error) {
      // Ignore cleanup failures.
    }
  }

  private unregisterWindowStageWatcher(): void {
    if (!this.windowStageEventWatched || this.windowStage === undefined) {
      this.windowStageEventWatched = false;
      return;
    }
    this.windowStageEventWatched = false;
    try {
      this.windowStage.off('windowStageEvent', this.handlePermissionWindowStageEvent);
    } catch (error) {
      // Ignore cleanup failures.
    }
  }

  private restartForFreshSandbox(): boolean {
    if (this.restartRequested) {
      return true;
    }
    try {
      const restartWant: Want = {
        bundleName: this.context.abilityInfo.bundleName,
        abilityName: this.context.abilityInfo.name,
      };
      this.restartRequested = true;
      this.context.getApplicationContext().restartApp(restartWant);
      return true;
    } catch (error) {
      this.restartRequested = false;
      const failure = error as BusinessError;
      hilog.warn(DOMAIN, TAG, 'restartApp deferred: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
      this.context.eventHub.emit('harborRestartRequired');
      return false;
    }
  }

  private activateIfPermitted(allowRestart: boolean): boolean {
    if (this.activated) {
      return true;
    }
    if (!this.hasWeakSandboxAccess()) {
      return false;
    }
    if (!this.grantedAtLaunch && !this.hasHostDirectoryAccess()) {
      hilog.info(DOMAIN, TAG, 'full-disk permission granted mid-session but host directory is not yet mounted');
      AppStorage.setOrCreate('harborNeedsRestart', true);
      this.context.eventHub.emit('harborRestartRequired');
      if (allowRestart) {
        this.restartForFreshSandbox();
      }
      return false;
    }
    this.activated = true;
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
    AppStorage.setOrCreate('harborNeedsRestart', false);
    AppStorage.setOrCreate('harborPermissionActivated', true);
    this.context.eventHub.emit('harborPermissionActivated');
    this.ensureDaemonTracked();
    if (!this.trayRegistered) {
      this.setupTray();
    }
    this.startKeepAlive().catch((error: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'startKeepAlive failed: %{public}s', JSON.stringify(error));
    });
    this.refreshAutoStartupStatus();
    if (this.startHidden && !this.cleanedUp) {
      this.hideToTray();
    }
    return true;
  }

  private defaultDisplay(): display.Display | undefined {
    try {
      return display.getDefaultDisplaySync();
    } catch (error) {
      return undefined;
    }
  }

  private displayMetrics(): WindowDisplayMetrics {
    const disp = this.defaultDisplay();
    if (disp === undefined) {
      return { width: 2560, height: 1600, density: 1 };
    }
    return {
      width: disp.width,
      height: disp.height,
      density: disp.densityPixels > 0 ? disp.densityPixels : 1
    };
  }

  private minWindowWidthPx(): number {
    const m = this.displayMetrics();
    return Math.min(Math.round(MIN_WINDOW_WIDTH * m.density), Math.floor(m.width * 0.9));
  }

  private minWindowHeightPx(): number {
    const m = this.displayMetrics();
    return Math.min(Math.round(MIN_WINDOW_HEIGHT * m.density), Math.floor(m.height * 0.85));
  }

  private isNearFullScreen(width: number, height: number): boolean {
    const disp = this.defaultDisplay();
    if (disp === undefined) {
      return false;
    }
    return width >= disp.width * 0.92 && height >= disp.height * 0.9;
  }

  private hasValidSavedRect(): boolean {
    if (this.windowPrefs === undefined) {
      return false;
    }
    try {
      const savedWidth: number = this.windowPrefs.getSync('width', 0) as number;
      const savedHeight: number = this.windowPrefs.getSync('height', 0) as number;
      return savedWidth >= this.minWindowWidthPx() && savedHeight >= this.minWindowHeightPx() &&
        !this.isNearFullScreen(savedWidth, savedHeight);
    } catch (error) {
      return false;
    }
  }

  private saveWindowRect(rect: window.Rect): void {
    if (this.restoringWindow || this.windowPrefs === undefined) {
      return;
    }
    const left = Math.round(rect.left);
    const top = Math.round(rect.top);
    const width = Math.round(rect.width);
    const height = Math.round(rect.height);
    if (width < 100 || height < 100 || this.isNearFullScreen(width, height)) {
      return;
    }
    this.customWindowSize = true;
    if (this.windowSaveTimer >= 0) {
      clearTimeout(this.windowSaveTimer);
    }
    this.windowSaveTimer = setTimeout(() => {
      this.windowSaveTimer = -1;
      if (this.windowPrefs === undefined) {
        return;
      }
      try {
        this.windowPrefs.putSync('left', left);
        this.windowPrefs.putSync('top', top);
        this.windowPrefs.putSync('width', width);
        this.windowPrefs.putSync('height', height);
        this.windowPrefs.flushSync();
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'save window rect failed: %{public}s', JSON.stringify(error));
      }
    }, 400);
  }

  private applyWindowLayout(win: window.Window, useSaved: boolean): void {
    if (this.windowPrefs === undefined) {
      return;
    }
    try {
      const m = this.displayMetrics();
      let targetWidth = 0;
      let targetHeight = 0;
      let targetLeft = -1;
      let targetTop = -1;
      if (useSaved && this.hasValidSavedRect()) {
        targetWidth = this.windowPrefs.getSync('width', 0) as number;
        targetHeight = this.windowPrefs.getSync('height', 0) as number;
        targetLeft = this.windowPrefs.getSync('left', -1) as number;
        targetTop = this.windowPrefs.getSync('top', -1) as number;
      } else {
        targetWidth = Math.min(Math.round(DEFAULT_WINDOW_WIDTH * m.density), Math.floor(m.width * 0.85));
        targetHeight = Math.min(Math.round(DEFAULT_WINDOW_HEIGHT * m.density), Math.floor(m.height * 0.8));
        targetWidth = Math.max(this.minWindowWidthPx(), targetWidth);
        targetHeight = Math.max(this.minWindowHeightPx(), targetHeight);
        targetLeft = Math.max(0, Math.floor((m.width - targetWidth) / 2));
        targetTop = Math.max(0, Math.floor((m.height - targetHeight) / 2));
      }
      this.restoringWindow = true;
      if (this.windowRestoreTimer >= 0) {
        clearTimeout(this.windowRestoreTimer);
      }
      this.windowRestoreTimer = setTimeout(() => {
        this.windowRestoreTimer = -1;
        this.restoringWindow = false;
      }, 1500);
      // resize() only works in floating mode (1300002 when maximized/fullscreen).
      // recover() rejects with 1300001 when the window is already floating.
      win.recover().catch(() => {}).then(() => {
        return win.resize(targetWidth, targetHeight);
      }).then(() => {
        if (targetLeft >= 0 && targetTop >= 0) {
          const m = this.displayMetrics();
          const safeLeft = Math.max(0, Math.min(targetLeft, m.width - targetWidth));
          const safeTop = Math.max(90, Math.min(targetTop, m.height - targetHeight - 150));
          return win.moveWindowTo(safeLeft, safeTop);
        }
        return Promise.resolve();
      }).catch((error: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'restore window rect failed: %{public}s', JSON.stringify(error));
      });
    } catch (error) {
      this.restoringWindow = false;
      hilog.warn(DOMAIN, TAG, 'read window prefs failed: %{public}s', JSON.stringify(error));
    }
  }

  private restoreWindowRect(win: window.Window): void {
    this.customWindowSize = this.hasValidSavedRect();
    this.applyWindowLayout(win, this.customWindowSize);
  }

  private scheduleShownWindowLayout(): void {
    if (this.windowShownLayoutApplied) {
      return;
    }
    setTimeout(() => {
      if (this.windowShownLayoutApplied || this.mainWindow === undefined ||
        this.windowPrefs === undefined || this.cleanedUp || !this.activated) {
        return;
      }
      try {
        if (!this.mainWindow.isWindowShowing()) {
          return;
        }
      } catch (error) {
        return;
      }
      this.windowShownLayoutApplied = true;
      this.applyWindowLayout(this.mainWindow, this.customWindowSize);
    }, 350);
  }

  private ensureBundledRuntime(): void {
    const runtimePath = RUNTIME_BIN_PATH;
    this.daemon.setRuntimePath(runtimePath);
    if (this.bundledRuntimeReady) {
      return;
    }
    try {
      const bytes = this.context.resourceManager.getRawFileContentSync('ohos-systemd.bin');
      const installResult: number = systemdBridge.installRuntime(runtimePath, bytes.buffer as ArrayBuffer);
      if (installResult !== 0) {
        throw new Error('installRuntime failed: ' + installResult + ' (bytes=' + bytes.byteLength + ')');
      }
      this.bundledRuntimeReady = true;
      hilog.info(DOMAIN, TAG, 'bundled ohos-systemd ready: %{public}s (%{public}d bytes)',
        runtimePath, bytes.byteLength);
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'prepare bundled runtime failed: %{public}s', String(error));
    }
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('harborAutoStartupState', 'unknown');
    AppStorage.setOrCreate('harborDaemonError', '');
    AppStorage.setOrCreate('harborPermissionActivated', false);
    AppStorage.setOrCreate('harborNeedsRestart', false);
    this.systemZh = detectSystemChinese(this.context.config?.language);
    AppStorage.setOrCreate('harborSystemZh', this.systemZh);
    this.loadLanguagePrefs();
    this.context.eventHub.on('harborLocaleChanged', this.onLocaleChangedEvent);
    const autoStartup = launchParam !== undefined &&
      launchParam.launchReason === AbilityConstant.LaunchReason.AUTO_STARTUP;
    let hideRequested = true;
    if (want !== undefined && want.parameters !== undefined) {
      hideRequested = want.parameters['hide'] !== false;
    }
    // Tray-first: both boot auto-start and normal icon launches start hidden
    // in the tray; pass `hide: false` to open the main window directly.
    this.startHidden = autoStartup || hideRequested;
    hilog.info(DOMAIN, TAG, 'onCreate launchReason=%{public}d autoStartup=%{public}s hide=%{public}s',
      launchParam !== undefined ? launchParam.launchReason : -1,
      autoStartup ? 'true' : 'false',
      this.startHidden ? 'true' : 'false');
    this.grantedAtLaunch = this.hasWeakSandboxAccess();
    this.context.eventHub.on('harborPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.on('harborRestartApp', this.onRestartAppEvent);
    this.context.eventHub.on('harborWindowAction', this.onHarborWindowAction);
    this.registerPermissionWatcher();
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // Never hide on re-launch: clicking the launcher icon while resident in the
    // tray is the explicit gesture to open the main window. Only provider RPC
    // wants (pair/kick) stay windowless.
    this.startHidden = false;
    const action = want !== undefined && want.action !== undefined ? want.action : '';
    const paramAction = want !== undefined && want.parameters !== undefined
      ? String(want.parameters['provider_action'] ?? '') : '';
    const providerRequest = action === 'harbor.provider.pair' || action === 'harbor.provider.kick' ||
      paramAction === 'harbor.provider.pair' || paramAction === 'harbor.provider.kick';
    hilog.info(DOMAIN, TAG, 'onNewWant launchReason=%{public}d provider=%{public}s',
      launchParam !== undefined ? launchParam.launchReason : -1,
      providerRequest ? 'true' : 'false');
    if (this.activateIfPermitted(true)) {
      this.ensureDaemonTracked();
      this.handleProviderWant(want);
    }
    this.refreshAutoStartupStatus();
    if (!providerRequest && !this.cleanedUp) {
      this.showWindow();
    }
  }

  private handleProviderWant(want: Want | undefined): void {
    if (want === undefined || want.parameters === undefined) {
      return;
    }
    const action = (want.action !== undefined && want.action.length > 0)
      ? want.action
      : String(want.parameters['provider_action'] ?? '');
    if (action !== 'harbor.provider.pair' && action !== 'harbor.provider.kick') {
      return;
    }
    const providerId = String(want.parameters['provider_id'] ?? '');
    const caller = String(want.parameters['ohos.aafwk.param.callerBundleName'] ?? '');
    if (providerId.length === 0) {
      return;
    }
    if (action === 'harbor.provider.pair') {
      if (caller.length === 0 || caller !== providerId) {
        hilog.error(DOMAIN, TAG, 'provider pair rejected: caller=%{public}s != %{public}s', caller, providerId);
        return;
      }
      const pubkey = String(want.parameters['pubkey'] ?? '');
      const tokenSha = String(want.parameters['token_sha256'] ?? '');
      const res = this.daemon.runProvider(['pair', providerId, '--pubkey', pubkey, '--token-sha256', tokenSha]);
      hilog.info(DOMAIN, TAG, 'provider pair %{public}s -> %{public}s', providerId, res);
      const kickRes = this.daemon.runProvider(['kick', providerId]);
      hilog.info(DOMAIN, TAG, 'provider pair+kick %{public}s -> %{public}s', providerId, kickRes);
    } else if (action === 'harbor.provider.kick') {
      const res = this.daemon.runProvider(['kick', providerId]);
      hilog.info(DOMAIN, TAG, 'provider kick %{public}s -> %{public}s', providerId, res);
    }
  }

  private ensureDaemonTracked(): void {
    this.ensureBundledRuntime();
    this.daemon.ensureDaemon().then(() => {
      if (!this.cleanedUp) {
        AppStorage.setOrCreate('harborDaemonError', this.daemon.errorText());
      }
    }).catch((error: BusinessError) => {
      AppStorage.setOrCreate('harborDaemonError', '启动守护进程异常：' + JSON.stringify(error));
      hilog.error(DOMAIN, TAG, 'ensureDaemon failed: %{public}s', JSON.stringify(error));
    });
  }

  private applyAutoStartupState(next: string): void {
    const changed = next !== this.autoStartupState;
    this.autoStartupState = next;
    AppStorage.setOrCreate('harborAutoStartupState', next);
    if (changed) {
      hilog.info(DOMAIN, TAG, 'auto startup state: %{public}s', next);
      if (this.trayRegistered && !this.cleanedUp) {
        this.refreshTrayMenu(true);
      }
    }
  }

  private refreshAutoStartupStatus(): void {
    let supported = true;
    try {
      supported = autoStartupManager.isAutoStartupSupported();
    } catch (error) {
      supported = false;
    }
    if (!supported) {
      this.applyAutoStartupState('unsupported');
      return;
    }
    const seq = ++this.autoStartupRequestSeq;
    autoStartupManager.getAutoStartupStatusForSelf().then((enabled: boolean) => {
      if (seq !== this.autoStartupRequestSeq || this.cleanedUp) {
        return;
      }
      this.applyAutoStartupState(enabled ? 'enabled' : 'disabled');
    }).catch((error: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'getAutoStartupStatusForSelf failed: %{public}s', JSON.stringify(error));
    });
  }

  private scheduleAutoStartupRecheck(delayMs: number): void {
    setTimeout(() => {
      if (!this.cleanedUp) {
        this.refreshAutoStartupStatus();
      }
    }, delayMs);
  }

  private openAutoStartSettings(): void {
    this.showWindow();
    setTimeout(() => {
      this.context.startAbility({
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: 'application_settings'
      }).then(() => {
        hilog.info(DOMAIN, TAG, 'opened application settings');
      }).catch((error: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'open settings failed: %{public}s', JSON.stringify(error));
      });
      this.scheduleAutoStartupRecheck(1500);
      this.scheduleAutoStartupRecheck(3500);
      this.scheduleAutoStartupRecheck(6000);
    }, 250);
  }

  private makeTrayIcon(resourceId: number): image.PixelMap {
    const bytes = this.context.resourceManager.getMediaContentSync(resourceId);
    const source = image.createImageSource(bytes.buffer as ArrayBuffer);
    try {
      return source.createPixelMapSync({ desiredSize: { width: 48, height: 48 } });
    } finally {
      source.release();
    }
  }

  private showWindow(): void {
    this.startHidden = false;
    this.context.showAbility().then(() => {
      hilog.info(DOMAIN, TAG, 'showAbility OK');
      this.scheduleShownWindowLayout();
    }).catch((error: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'showAbility failed: %{public}s', JSON.stringify(error));
    });
  }

  private hideToTray(): void {
    this.context.hideAbility().then(() => {
      hilog.info(DOMAIN, TAG, 'hideAbility OK');
    }).catch((error: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'hideAbility failed: %{public}s', JSON.stringify(error));
      if (this.mainWindow !== undefined) {
        this.mainWindow.minimize().catch((e: BusinessError) => {
          hilog.error(DOMAIN, TAG, 'minimize failed: %{public}s', JSON.stringify(e));
        });
      }
    });
  }

  private quitFromTray(): void {
    hilog.info(DOMAIN, TAG, 'quit from tray');
    this.cleanup();
    this.context.terminateSelf().catch((error: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'terminateSelf failed: %{public}s', JSON.stringify(error));
    });
  }

  private cleanup(): void {
    if (this.cleanedUp) {
      return;
    }
    this.cleanedUp = true;
    if (this.trayTimer >= 0) {
      clearInterval(this.trayTimer);
      this.trayTimer = -1;
    }
    if (this.windowRestoreTimer >= 0) {
      clearTimeout(this.windowRestoreTimer);
      this.windowRestoreTimer = -1;
    }
    if (this.windowSaveTimer >= 0) {
      clearTimeout(this.windowSaveTimer);
      this.windowSaveTimer = -1;
    }
    this.daemon.stopDaemon();
    this.stopKeepAlive();
    try {
      statusBarManager.off('statusBarIconClick');
      statusBarManager.off('rightMenuClick');
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'statusBarManager.off failed: %{public}s', JSON.stringify(error));
    }
    try {
      statusBarManager.removeFromStatusBar(this.context);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'removeFromStatusBar failed: %{public}s', JSON.stringify(error));
    }
  }

  private shortServiceName(name: string): string {
    if (name.endsWith('.service')) {
      return name.substring(0, name.length - 8);
    }
    return name;
  }

  private serviceMark(unit: ServiceUnit): string {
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

  private serviceStatusText(unit: ServiceUnit): string {
    if (unit.start_limit_hit === true || unit.sub_state === 'start-limit-hit') {
      return this.t('已熔断', 'Tripped');
    }
    if (unit.active_state === 'active') {
      return this.t('运行中', 'Running');
    }
    if (unit.active_state === 'activating') {
      return this.t('重启中', 'Restarting');
    }
    if (unit.active_state === 'deactivating') {
      return this.t('停止中', 'Stopping');
    }
    if (unit.active_state === 'failed') {
      return this.t('失败', 'Failed');
    }
    return this.t('已停止', 'Stopped');
  }

  private trayAction(code: string): statusBarManager.StatusBarMenuAction {
    return { abilityName: 'EntryAbility', notifyOnly: true, menuCode: code };
  }

  private buildTrayMenus(units: ServiceUnit[]): statusBarManager.StatusBarGroupMenu[] {
    const groups: statusBarManager.StatusBarGroupMenu[] = [];
    const primary: statusBarManager.StatusBarMenuItem[] = [];
    if (this.autoStartupState === 'disabled') {
      primary.push({
        title: this.t('⚠ 开机自启未开启 · 去设置', '⚠ Auto-start off · Settings'),
        menuCode: 'open-autostart',
        menuAction: this.trayAction('open-autostart')
      });
    }
    primary.push(
      { title: this.t('显示服务坞主窗口', 'Open Harbor Window'), menuCode: 'show', menuAction: this.trayAction('show') },
      { title: this.t('刷新服务状态', 'Refresh Services'), menuCode: 'refresh', menuAction: this.trayAction('refresh') }
    );
    groups.push(primary);

    let activeCount = 0;
    let enabledCount = 0;
    let failedCount = 0;
    for (const unit of units) {
      if (unit.active_state === 'active') {
        activeCount++;
      }
      if (unit.enabled === 'enabled') {
        enabledCount++;
      }
      if (this.daemon.isAbnormalUnit(unit)) {
        failedCount++;
      }
    }
    primary.push({
      title: this.isZh()
        ? ('运行中 ' + activeCount + ' · 异常 ' + failedCount + ' · 自启 ' + enabledCount)
        : ('Running ' + activeCount + ' · Abnormal ' + failedCount + ' · Enabled ' + enabledCount),
      menuCode: 'show',
      menuAction: this.trayAction('show')
    });

    const sortedUnits = units.slice();
    sortedUnits.sort((a: ServiceUnit, b: ServiceUnit) => {
      const rank = (u: ServiceUnit): number => {
        if (this.daemon.isAbnormalUnit(u)) {
          return 0;
        }
        if (u.active_state === 'active') {
          return 1;
        }
        if (u.enabled === 'enabled') {
          return 2;
        }
        return 3;
      };
      const diff = rank(a) - rank(b);
      return diff !== 0 ? diff : (a.name < b.name ? -1 : (a.name > b.name ? 1 : 0));
    });

    let shown = 0;
    for (const unit of sortedUnits) {
      if (shown >= 10) {
        break;
      }
      const shortName = this.shortServiceName(unit.name);
      const toggleTitle = unit.enabled === 'enabled'
        ? this.t('禁用开机自启', 'Disable Auto-start')
        : this.t('启用开机自启', 'Enable Auto-start');
      const subMenu: statusBarManager.StatusBarSubMenuItem[] = [
        { subTitle: this.t('启动服务', 'Start'), menuCode: 'start:' + unit.name,
          menuAction: this.trayAction('start:' + unit.name) },
        { subTitle: this.t('停止服务', 'Stop'), menuCode: 'stop:' + unit.name,
          menuAction: this.trayAction('stop:' + unit.name) },
        { subTitle: this.t('重启服务', 'Restart'), menuCode: 'restart:' + unit.name,
          menuAction: this.trayAction('restart:' + unit.name) },
        { subTitle: toggleTitle, menuCode: 'toggle:' + unit.name,
          menuAction: this.trayAction('toggle:' + unit.name) }
      ];
      const item: statusBarManager.StatusBarMenuItem = {
        title: this.serviceMark(unit) + ' ' + shortName + ' · ' + this.serviceStatusText(unit),
        menuCode: 'svc:' + unit.name,
        subMenu: subMenu,
        menuAction: this.trayAction('svc:' + unit.name)
      };
      groups.push([item]);
      shown++;
    }

    const batch: statusBarManager.StatusBarMenuItem[] = [
      {
        title: this.isZh()
          ? ('启动已启用服务 (' + activeCount + '/' + enabledCount + ')')
          : ('Start Enabled Services (' + activeCount + '/' + enabledCount + ')'),
        menuCode: 'start-enabled',
        menuAction: this.trayAction('start-enabled')
      },
      { title: this.t('重新加载服务配置', 'Reload Configuration'), menuCode: 'reload', menuAction: this.trayAction('reload') }
    ];
    groups.push(batch);
    groups.push([{ title: this.t('退出服务坞', 'Quit Harbor'), menuCode: 'quit', menuAction: this.trayAction('quit') }]);
    return groups;
  }

  private refreshTrayMenu(force: boolean): void {
    if (!this.trayRegistered || this.trayBusy || this.cleanedUp) {
      return;
    }
    this.trayBusy = true;
    try {
      const units = this.daemon.listUnits();
      this.checkUnitFailures(units);
      const signatureParts: string[] = [];
      for (const unit of units) {
        signatureParts.push(unit.name + ':' + unit.active_state + ':' + unit.enabled + ':' + unit.pid);
      }
      const signature = this.autoStartupState + '|' + (this.isZh() ? 'zh' : 'en') + '|' + signatureParts.join('|');
      if (!force && signature === this.trayMenuSignature) {
        return;
      }
      this.trayMenuSignature = signature;
      statusBarManager.updateStatusBarMenu(this.context, this.buildTrayMenus(units));
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'refreshTrayMenu failed: %{public}s', JSON.stringify(error));
    } finally {
      this.trayBusy = false;
    }
  }

  private scheduleTrayMenuRefresh(refreshAutoStartup: boolean): void {
    // Updating the status bar menu synchronously inside rightMenuClick can
    // race the system menu close and surface a bogus "no app to open" dialog.
    setTimeout(() => {
      if (this.cleanedUp) {
        return;
      }
      if (refreshAutoStartup) {
        this.refreshAutoStartupStatus();
      }
      this.refreshTrayMenu(true);
    }, 400);
  }

  private handleTrayCommand(code: string): void {
    if (code === 'show') {
      this.showWindow();
    } else if (code === 'quit') {
      this.quitFromTray();
    } else if (code === 'refresh') {
      this.scheduleTrayMenuRefresh(true);
    } else if (code === 'open-autostart') {
      this.openAutoStartSettings();
    } else if (code === 'start-enabled') {
      this.daemon.startEnabled();
      this.scheduleTrayMenuRefresh(false);
    } else if (code === 'reload') {
      this.daemon.reloadUnits();
      this.scheduleTrayMenuRefresh(false);
    } else if (code.startsWith('start:')) {
      this.daemon.startUnit(code.substring(6));
      this.scheduleTrayMenuRefresh(false);
    } else if (code.startsWith('stop:')) {
      this.daemon.stopUnit(code.substring(5));
      this.scheduleTrayMenuRefresh(false);
    } else if (code.startsWith('restart:')) {
      this.daemon.restartUnit(code.substring(8));
      this.scheduleTrayMenuRefresh(false);
    } else if (code.startsWith('toggle:')) {
      this.daemon.toggleUnit(code.substring(7));
      this.scheduleTrayMenuRefresh(false);
    }
  }

  // The status bar icon is also what makes context.hideAbility() available.
  private notificationIdFor(name: string): number {
    let hash = 0;
    for (let i = 0; i < name.length; i++) {
      hash = (hash * 31 + name.charCodeAt(i)) % 1000000;
    }
    return 2000 + Math.abs(hash) % 8000;
  }

  private publishServiceFailure(unit: ServiceUnit): void {
    if (!this.notificationPermissionRequested) {
      this.notificationPermissionRequested = true;
      notificationManager.requestEnableNotification(this.context).catch((error: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'requestEnableNotification failed: %{public}s', JSON.stringify(error));
      });
    }
    const exitText = unit.exit_code === undefined || unit.exit_code === null
      ? this.t('未知', 'unknown') : '' + unit.exit_code;
    const request: notificationManager.NotificationRequest = {
      id: this.notificationIdFor(unit.name),
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: this.t('Harbor 服务异常', 'Harbor Service Alert'),
          text: this.isZh()
            ? (unit.name + ' 已进入失败状态（退出码 ' + exitText + '）')
            : (unit.name + ' entered failed state (exit code ' + exitText + ')'),
          additionalText: this.t('打开服务坞查看日志', 'Open Harbor to inspect logs')
        }
      }
    };
    notificationManager.publish(request).catch((error: BusinessError) => {
      hilog.warn(DOMAIN, TAG, 'publish failure notification failed: %{public}s', JSON.stringify(error));
    });
  }

  private checkUnitFailures(units: ServiceUnit[]): void {
    if (!this.unitStatesPrimed) {
      if (units.length === 0) {
        return;
      }
      for (const unit of units) {
        this.unitStates.set(unit.name, unit.active_state);
      }
      this.unitStatesPrimed = true;
      return;
    }
    const seen: Set<string> = new Set<string>();
    for (const unit of units) {
      seen.add(unit.name);
      const previous = this.unitStates.get(unit.name);
      const nowAbnormal = unit.active_state === 'failed' || unit.start_limit_hit === true;
      if (nowAbnormal && previous !== undefined && previous !== 'failed') {
        this.publishServiceFailure(unit);
      }
      this.unitStates.set(unit.name, nowAbnormal ? 'failed' : unit.active_state);
    }
    for (const name of Array.from(this.unitStates.keys())) {
      if (!seen.has(name)) {
        this.unitStates.delete(name);
      }
    }
  }

  private setupTray(): void {
    try {
      const iconWhite = this.makeTrayIcon($r('app.media.tray_white').id);
      const iconBlack = this.makeTrayIcon($r('app.media.tray_black').id);
      const item: statusBarManager.StatusBarItem = {
        icons: { white: iconWhite, black: iconBlack },
        quickOperation: { title: this.t('服务坞', 'Harbor'), height: 84, abilityName: '' },
        statusBarGroupMenu: this.buildTrayMenus([]),
        hoverTips: this.t('服务坞 · ohos-systemd', 'Harbor · ohos-systemd')
      };
      try {
        statusBarManager.off('statusBarIconClick');
        statusBarManager.off('rightMenuClick');
      } catch (error) {
        // No previous listeners.
      }
      statusBarManager.on('statusBarIconClick', (event: emitter.EventData) => {
        if (event.data !== undefined && event.data['iconClickType'] === 'leftClick') {
          this.showWindow();
        }
      });
      statusBarManager.on('rightMenuClick', (event: emitter.EventData) => {
        const code = event.data !== undefined ? event.data['menuCode'] as string : '';
        this.handleTrayCommand(code);
      });
      statusBarManager.addToStatusBar(this.context, item);
      this.trayRegistered = true;
      hilog.info(DOMAIN, TAG, 'status bar tray registered');
      this.refreshTrayMenu(true);
      this.refreshAutoStartupStatus();
      if (this.trayTimer < 0) {
        this.trayTimer = setInterval(() => {
          this.refreshTrayMenu(false);
          if (this.daemon.pid() <= 0) {
            this.ensureDaemonTracked();
          }
          this.trayTick++;
          if (this.trayTick % 3 === 0) {
            this.refreshAutoStartupStatus();
          }
        }, 4000);
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setupTray failed: %{public}s', JSON.stringify(error));
    }
  }

  private async startKeepAlive(): Promise<void> {
    if (this.keepAliveStarted || this.keepAliveStarting) {
      return;
    }
    this.keepAliveStarting = true;
    try {
      const wants: Want[] = [{
        bundleName: BUNDLE_NAME,
        abilityName: 'EntryAbility',
        parameters: { fromNotification: true }
      }];
      const agent = await wantAgent.getWantAgent({
        wants: wants,
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 1001,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      await backgroundTaskManager.startBackgroundRunning(
        this.context, backgroundTaskManager.BackgroundMode.TASK_KEEPING, agent);
      this.keepAliveStarted = true;
      hilog.info(DOMAIN, TAG, 'startBackgroundRunning OK');
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'startBackgroundRunning failed: %{public}s', JSON.stringify(error));
    } finally {
      this.keepAliveStarting = false;
    }
  }

  private stopKeepAlive(): void {
    if (!this.keepAliveStarted) {
      return;
    }
    this.keepAliveStarted = false;
    try {
      backgroundTaskManager.stopBackgroundRunning(this.context, (error: BusinessError) => {
        if (error) {
          hilog.error(DOMAIN, TAG, 'stopBackgroundRunning failed: %{public}s', JSON.stringify(error));
        }
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'stopBackgroundRunning threw: %{public}s', JSON.stringify(error));
    }
  }

  private readonly onHarborWindowAction = (action: string): void => {
    if (this.cleanedUp) {
      return;
    }
    if (action === 'close') {
      this.hideToTray();
      return;
    }
    if (this.mainWindow === undefined) {
      return;
    }
    const win = this.mainWindow;
    if (action === 'minimize') {
      win.minimize().catch((error: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'minimize failed: %{public}s', JSON.stringify(error));
      });
    } else if (action === 'zoom') {
      if (this.windowMaximized) {
        win.recover().catch((error: BusinessError) => {
          hilog.warn(DOMAIN, TAG, 'recover failed: %{public}s', JSON.stringify(error));
        });
        this.windowMaximized = false;
      } else {
        win.maximize().catch((error: BusinessError) => {
          hilog.warn(DOMAIN, TAG, 'maximize failed: %{public}s', JSON.stringify(error));
        });
        this.windowMaximized = true;
      }
    } else if (action === 'drag') {
      win.startMoving().catch((error: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'startMoving failed: %{public}s', JSON.stringify(error));
      });
    }
  };

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, TAG, 'onWindowStageCreate');
    this.windowStage = windowStage;
    const active = this.activateIfPermitted(false);
    if (!active) {
      try {
        windowStage.on('windowStageEvent', this.handlePermissionWindowStageEvent);
        this.windowStageEventWatched = true;
      } catch (error) {
        const failure = error as BusinessError;
        hilog.warn(DOMAIN, TAG, 'watch windowStageEvent failed: %{public}s',
          failure.message ? failure.message : JSON.stringify(error));
      }
    } else if (this.startHidden) {
      // Boot/tray launch: hide before loading UI so the main window never appears.
      this.hideToTray();
    }

    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'loadContent OK');
      if (this.startHidden && this.activated && !this.cleanedUp) {
        this.hideToTray();
      }
    });

    try {
      windowStage.on('windowStageClose', () => {
        hilog.info(DOMAIN, TAG, 'windowStageClose -> hide to tray');
        this.hideToTray();
        return true;
      });
      windowStage.getMainWindow((err: BusinessError, win: window.Window) => {
        if (!err.code) {
          this.mainWindow = win;
          try {
            win.setWindowDecorVisible(false);
            win.setWindowTitleButtonVisible(false, false, false);
            win.setWindowTitleMoveEnabled(false);
          } catch (error) {
            hilog.warn(DOMAIN, TAG, 'setWindowDecorVisible failed: %{public}s', JSON.stringify(error));
          }
          win.setWindowLimits({ minWidth: this.minWindowWidthPx(), minHeight: this.minWindowHeightPx() }).catch((error: BusinessError) => {
            hilog.warn(DOMAIN, TAG, 'setWindowLimits failed: %{public}s', JSON.stringify(error));
          });
          try {
            this.windowPrefs = preferences.getPreferencesSync(this.context, { name: 'harbor_window' });
            this.restoreWindowRect(win);
            win.on('windowRectChange', (options: window.RectChangeOptions) => {
              this.saveWindowRect(options.rect);
            });
          } catch (error) {
            hilog.warn(DOMAIN, TAG, 'init window prefs failed: %{public}s', JSON.stringify(error));
          }
          if (this.activated) {
            this.startKeepAlive().catch((error: BusinessError) => {
              hilog.error(DOMAIN, TAG, 'startKeepAlive failed: %{public}s', JSON.stringify(error));
            });
          }
          if (this.startHidden && this.activated && !this.cleanedUp) {
            this.hideToTray();
          }
        }
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'windowStage setup failed: %{public}s', JSON.stringify(error));
    }
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, 'onForeground');
    if (!this.activated) {
      this.activateIfPermitted(true);
    }
    if (this.activated && this.daemon.pid() <= 0) {
      this.ensureDaemonTracked();
    }
    this.scheduleShownWindowLayout();
    this.refreshAutoStartupStatus();
    // Settings writes may take a moment to propagate; recheck shortly after
    // returning from the system Settings page.
    this.scheduleAutoStartupRecheck(500);
    this.scheduleAutoStartupRecheck(1500);
    this.scheduleAutoStartupRecheck(3000);
    this.scheduleAutoStartupRecheck(5000);
    this.scheduleAutoStartupRecheck(8000);
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, 'onBackground');
    if (this.mainWindow !== undefined && this.windowPrefs !== undefined) {
      try {
        this.saveWindowRect(this.mainWindow.getWindowProperties().windowRect);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'save window rect on background failed: %{public}s', JSON.stringify(error));
      }
    }
  }

  onWindowStageDestroy(): void {
    this.unregisterWindowStageWatcher();
    this.windowStage = undefined;
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    const nextZh = detectSystemChinese(newConfig.language);
    if (nextZh !== this.systemZh) {
      this.systemZh = nextZh;
      AppStorage.setOrCreate('harborSystemZh', this.systemZh);
      this.trayMenuSignature = '';
      this.refreshTrayMenu(true);
    }
    if (newConfig.colorMode !== undefined) {
      AppStorage.setOrCreate('harborSystemDark', newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    }
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onDestroy');
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
    this.context.eventHub.off('harborPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.off('harborRestartApp', this.onRestartAppEvent);
    this.context.eventHub.off('harborWindowAction', this.onHarborWindowAction);
    this.context.eventHub.off('harborLocaleChanged', this.onLocaleChangedEvent);
    this.cleanup();
  }
}
