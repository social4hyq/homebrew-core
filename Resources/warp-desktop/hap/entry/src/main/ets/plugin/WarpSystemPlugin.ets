import {
  AsyncPluginBase,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeLifecycleEvent,
  BridgePluginHookContext,
  BridgeTypedValue,
  expectBridgeRequestType,
} from '@ohos-rs/ability';
import { accessibility } from '@kit.AccessibilityKit';
import { autoStartupManager, common } from '@kit.AbilityKit';
import Want from '@ohos.app.ability.Want';
import { BusinessError } from '@ohos.base';
import emitter from '@ohos.events.emitter';
import hilog from '@ohos.hilog';
import { inputConsumer } from '@kit.InputKit';
import image from '@ohos.multimedia.image';
import backgroundTaskManager from '@ohos.resourceschedule.backgroundTaskManager';
import wantAgent from '@ohos.wantAgent';
import { statusBarManager } from '@kit.StatusBarExtensionKit';

const DOMAIN = 0x0000;
const TAG = 'WarpSystem';
const BUNDLE_NAME = 'com.social4hyq.warp';
const MICROPHONE_PERMISSION_EVENT_ID = 9001;

export interface WarpSystemPluginOptions {
  startHidden?: boolean;
}

class WarpSystemActionRequest {
  readonly action: string;
  readonly value: string;

  constructor(action: string, value: string) {
    this.action = action;
    this.value = value;
  }
}

class WarpSystemAcknowledgement {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

interface WarpSystemShortcut {
  portableText: string;
  preKeys: number[];
  finalKey: number;
}

interface WarpSystemShortcutsRequest {
  shortcuts: WarpSystemShortcut[];
}

interface ArkHotkeySubscription {
  options: inputConsumer.HotkeyOptions;
  callback: (event: inputConsumer.HotkeyOptions) => void;
}

interface WarpSystemAnnounceRequest {
  text: string;
}

export class WarpSystemPlugin extends AsyncPluginBase {
  readonly id = 'warp.system';
  readonly requires: BridgeContextRequirement[] = ['ability'];

  private trayRegistered: boolean = false;
  private trayTimer: number = -1;
  private trayMenuRefreshTimer: number = -1;
  private trayMenuSignature: string = '';
  private trayBusy: boolean = false;
  private trayTick: number = 0;
  private keepAliveStarted: boolean = false;
  private autoStartupState: string = 'unknown';
  private autoStartupRequestSeq: number = 0;
  private startHidden: boolean = false;
  private hiddenToTray: boolean = false;
  private cleanedUp: boolean = false;
  private shortcutSubscriptions: Map<string, ArkHotkeySubscription> = new Map();
  private screenReaderHandler: ((enabled: boolean) => void) | null = null;
  private microphoneEventCallback: ((event: emitter.EventData) => void) | null = null;

  constructor(options?: WarpSystemPluginOptions) {
    super();
    this.startHidden = options?.startHidden === true;
  }

  override onLifecycle(event: BridgeLifecycleEvent, _context: BridgePluginHookContext): void {
    if (this.cleanedUp) {
      return;
    }
    if (event.kind === 'window-stage-create') {
      this.setupTray();
      this.setupAccessibility();
      this.setupMicrophone();
    } else if (event.kind === 'ability-destroy') {
      this.cleanup();
    }
  }

  override onDispose(_context: BridgePluginHookContext): void {
    this.cleanup();
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive() || this.cleanedUp) {
      throw new Error('Warp system bridge session is no longer active');
    }
    if (action === 'hide-to-tray') {
      expectBridgeRequestType(payload, this.id, action, 'warp.system.EmptyRequest');
      const accepted = await this.hideToTray();
      if (!context.isActive()) {
        throw new Error('Warp system bridge session closed during hide-to-tray');
      }
      return {
        typeName: 'warp.system.Acknowledgement',
        value: new WarpSystemAcknowledgement(accepted),
      };
    }
    if (action === 'show-window') {
      expectBridgeRequestType(payload, this.id, action, 'warp.system.EmptyRequest');
      if (this.hiddenToTray) {
        await this.showWindow();
      }
      if (!context.isActive()) {
        throw new Error('Warp system bridge session closed during show-window');
      }
      return {
        typeName: 'warp.system.Acknowledgement',
        value: new WarpSystemAcknowledgement(true),
      };
    }
    if (action === 'sync-shortcuts') {
      expectBridgeRequestType(payload, this.id, action, 'warp.system.ShortcutsRequest');
      const request = payload.value as WarpSystemShortcutsRequest;
      if (!request || !Array.isArray(request.shortcuts)) {
        throw new Error('Warp shortcuts request requires a shortcuts array');
      }
      this.applyShortcuts(request.shortcuts);
      if (!context.isActive()) {
        throw new Error('Warp system bridge session closed during sync-shortcuts');
      }
      return {
        typeName: 'warp.system.Acknowledgement',
        value: new WarpSystemAcknowledgement(true),
      };
    }
    if (action === 'announce') {
      expectBridgeRequestType(payload, this.id, action, 'warp.system.AnnounceRequest');
      const request = payload.value as WarpSystemAnnounceRequest;
      if (!request || typeof request.text !== 'string' || request.text.trim().length === 0) {
        throw new Error('Warp announcement requires non-empty text');
      }
      let accepted = false;
      try {
        await accessibility.sendAccessibilityEvent({
          type: 'announceForAccessibility',
          bundleName: this.abilityContext().abilityInfo.bundleName,
          triggerAction: 'common',
          textAnnouncedForAccessibility: request.text.substring(0, 2048),
        });
        accepted = true;
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'accessibility announce failed: %{public}s', String(error));
      }
      if (!context.isActive()) {
        throw new Error('Warp system bridge session closed during announce');
      }
      return {
        typeName: 'warp.system.Acknowledgement',
        value: new WarpSystemAcknowledgement(accepted),
      };
    }
    throw new Error(`Unsupported warp.system action '${action}'`);
  }

  private notifyScreenReaderState(enabled: boolean): void {
    try {
      const context = this.getContext();
      if (!context.isActive()) {
        return;
      }
      context.invokeNativeSync('screen-reader-state', 'std.bool', 'std.bool', enabled as ESObject);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'screen reader state notify failed: %{public}s', String(error));
    }
  }

  private notifyMicrophoneState(granted: boolean): void {
    try {
      const context = this.getContext();
      if (!context.isActive()) {
        return;
      }
      context.invokeNativeSync('microphone-state', 'std.bool', 'std.bool', granted as ESObject);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'microphone state notify failed: %{public}s', String(error));
    }
  }

  private setupMicrophone(): void {
    if (this.cleanedUp || this.microphoneEventCallback !== null) {
      return;
    }
    const callback = (event: emitter.EventData): void => {
      if (this.cleanedUp) {
        return;
      }
      const data = event.data;
      const granted = data !== undefined && data['granted'] === 1;
      hilog.info(DOMAIN, TAG, 'microphone permission state: %{public}s',
        granted ? 'granted' : 'denied');
      this.notifyMicrophoneState(granted);
    };
    try {
      emitter.on({ eventId: MICROPHONE_PERMISSION_EVENT_ID }, callback);
      this.microphoneEventCallback = callback;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'microphone event setup failed: %{public}s', String(error));
    }
    try {
      const existing = AppStorage.get<boolean>('warpMicrophoneGranted');
      if (existing !== undefined) {
        hilog.info(DOMAIN, TAG, 'microphone initial state: %{public}s',
          existing ? 'granted' : 'denied');
        this.notifyMicrophoneState(existing);
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'microphone initial state read failed: %{public}s', String(error));
    }
  }

  private setupAccessibility(): void {
    if (this.cleanedUp || this.screenReaderHandler !== null) {
      return;
    }
    try {
      const handler = (enabled: boolean): void => {
        if (this.cleanedUp) {
          return;
        }
        hilog.info(DOMAIN, TAG, 'screen reader state changed: %{public}s',
          enabled ? 'enabled' : 'disabled');
        this.notifyScreenReaderState(enabled);
      };
      accessibility.on('screenReaderStateChange', handler);
      this.screenReaderHandler = handler;
      const initial = accessibility.isScreenReaderOpenSync();
      hilog.info(DOMAIN, TAG, 'screen reader initial state: %{public}s',
        initial ? 'enabled' : 'disabled');
      this.notifyScreenReaderState(initial);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'accessibility setup failed: %{public}s', String(error));
    }
  }

  private applyShortcuts(shortcuts: WarpSystemShortcut[]): void {
    const desired: Map<string, WarpSystemShortcut> = new Map();
    shortcuts.forEach((spec: WarpSystemShortcut) => {
      if (!spec || typeof spec.portableText !== 'string' || spec.portableText.length === 0 ||
        !Array.isArray(spec.preKeys) || spec.preKeys.length === 0 || spec.preKeys.length > 4 ||
        !Number.isInteger(spec.finalKey) || spec.finalKey <= 0 ||
        spec.preKeys.some((key: number) => !Number.isInteger(key) || key <= 0)) {
        hilog.warn(DOMAIN, TAG, 'ignoring invalid global shortcut registration');
        return;
      }
      desired.set(spec.portableText, spec);
    });
    this.shortcutSubscriptions.forEach((subscription: ArkHotkeySubscription, portableText: string) => {
      if (desired.has(portableText)) {
        return;
      }
      try {
        inputConsumer.off('hotkeyChange', subscription.options, subscription.callback);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'unregister shortcut %{public}s failed: %{public}s',
          portableText, String(error));
      }
      this.shortcutSubscriptions.delete(portableText);
    });
    desired.forEach((spec: WarpSystemShortcut, portableText: string) => {
      if (this.shortcutSubscriptions.has(portableText)) {
        return;
      }
      const options: inputConsumer.HotkeyOptions = {
        preKeys: spec.preKeys.slice(),
        finalKey: spec.finalKey,
        isRepeat: false,
      };
      const callback = (_event: inputConsumer.HotkeyOptions): void => {
        if (this.cleanedUp) {
          return;
        }
        hilog.info(DOMAIN, TAG, 'global shortcut triggered: %{public}s', portableText);
        this.sendAction('shortcut', portableText);
      };
      try {
        inputConsumer.on('hotkeyChange', options, callback);
        this.shortcutSubscriptions.set(portableText, { options, callback });
        hilog.info(DOMAIN, TAG, 'registered global shortcut: %{public}s', portableText);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'register shortcut %{public}s failed: %{public}s',
          portableText, String(error));
      }
    });
  }

  private sendAction(action: string, value: string): boolean {
    try {
      const context = this.getContext();
      if (!context.isActive()) {
        return false;
      }
      const accepted = context.invokeNativeSync(
        'action',
        'warp.system.ActionRequest',
        'std.bool',
        new WarpSystemActionRequest(action, value) as ESObject,
      ) as boolean;
      return accepted === true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'sendAction %{public}s failed: %{public}s', action, String(error));
      return false;
    }
  }

  private abilityContext(): common.UIAbilityContext {
    return this.getContext().abilityContext;
  }

  private makeTrayIcon(resourceId: number): image.PixelMap {
    const bytes = this.abilityContext().resourceManager.getMediaContentSync(resourceId);
    const source = image.createImageSource(bytes.buffer as ArrayBuffer);
    try {
      return source.createPixelMapSync({ desiredSize: { width: 48, height: 48 } });
    } finally {
      source.release();
    }
  }

  private applyAutoStartupState(next: string): void {
    const changed = next !== this.autoStartupState;
    this.autoStartupState = next;
    if (changed) {
      hilog.info(DOMAIN, TAG, 'auto startup state: %{public}s', next);
      if (this.trayRegistered && !this.cleanedUp) {
        this.scheduleTrayMenuRefresh();
      }
    }
  }

  private refreshAutoStartupStatus(): void {
    let supported = true;
    try {
      supported = autoStartupManager.isAutoStartupSupported();
    } catch (_) {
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
      if (this.cleanedUp) {
        return;
      }
      this.abilityContext().startAbility({
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: 'application_settings',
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

  private async showWindow(): Promise<void> {
    this.hiddenToTray = false;
    this.startHidden = false;
    try {
      await this.abilityContext().showAbility();
      hilog.info(DOMAIN, TAG, 'showAbility OK');
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'showAbility failed: %{public}s', String(error));
    }
  }

  private async hideToTray(): Promise<boolean> {
    this.hiddenToTray = true;
    this.startHidden = true;
    try {
      await this.abilityContext().hideAbility();
      hilog.info(DOMAIN, TAG, 'hideAbility OK');
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'hideAbility failed: %{public}s', String(error));
      try {
        const stage = this.getContext().getWindowStage();
        const win = await stage.getMainWindow();
        await win.minimize();
        return true;
      } catch (fallbackError) {
        hilog.error(DOMAIN, TAG, 'minimize fallback failed: %{public}s', String(fallbackError));
        return false;
      }
    }
  }

  private quitFromTray(): void {
    const deliverQuit = (): void => {
      if (this.cleanedUp) {
        return;
      }
      if (this.sendAction('quit', '')) {
        return;
      }
      hilog.warn(DOMAIN, TAG, 'quit action not delivered, terminating ability directly');
      this.cleanup();
      try {
        this.abilityContext().terminateSelf().catch((error: BusinessError) => {
          hilog.error(DOMAIN, TAG, 'terminateSelf failed: %{public}s', JSON.stringify(error));
        });
      } catch (error) {
        hilog.error(DOMAIN, TAG, 'terminateSelf threw: %{public}s', String(error));
      }
    };
    if (this.hiddenToTray) {
      this.showWindow().then(() => {
        setTimeout(deliverQuit, 200);
      });
    } else {
      deliverQuit();
    }
  }

  private trayAction(_code: string): statusBarManager.StatusBarMenuAction {
    return { abilityName: '', notifyOnly: true };
  }

  private autoStartupTitle(): string {
    if (this.autoStartupState === 'enabled') {
      return '开机自启：已开启 · 打开设置';
    }
    if (this.autoStartupState === 'disabled') {
      return '⚠ 开机自启未开启 · 去设置';
    }
    if (this.autoStartupState === 'unsupported') {
      return '开机自启：设备不支持';
    }
    return '开机自启：检测中…';
  }

  private buildTrayMenus(): statusBarManager.StatusBarGroupMenu[] {
    const groups: statusBarManager.StatusBarGroupMenu[] = [];
    const primary: statusBarManager.StatusBarMenuItem[] = [
      { title: '显示 Warp 窗口', menuCode: 'show', menuAction: this.trayAction('show') },
      { title: '隐藏到托盘', menuCode: 'hide', menuAction: this.trayAction('hide') },
      { title: '新建窗口', menuCode: 'new-window', menuAction: this.trayAction('new-window') },
    ];
    groups.push(primary);
    groups.push([{
      title: this.autoStartupTitle(),
      menuCode: 'open-autostart',
      menuAction: this.trayAction('open-autostart'),
    }]);
    groups.push([{
      title: '退出 Warp',
      menuCode: 'quit',
      menuAction: this.trayAction('quit'),
    }]);
    return groups;
  }

  private refreshTrayMenu(force: boolean): void {
    if (!this.trayRegistered || this.trayBusy || this.cleanedUp) {
      return;
    }
    this.trayBusy = true;
    try {
      const signature = this.autoStartupState;
      if (!force && signature === this.trayMenuSignature) {
        return;
      }
      this.trayMenuSignature = signature;
      statusBarManager.updateStatusBarMenu(this.abilityContext(), this.buildTrayMenus());
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'refreshTrayMenu failed: %{public}s', String(error));
    } finally {
      this.trayBusy = false;
    }
  }

  private scheduleTrayMenuRefresh(): void {
    // Updating the status bar menu synchronously inside rightMenuClick can race
    // the system menu close and surface a bogus "no app to open" dialog.
    // Debounce so initial registration and state queries coalesce into one update.
    if (this.trayMenuRefreshTimer >= 0) {
      clearTimeout(this.trayMenuRefreshTimer);
    }
    this.trayMenuRefreshTimer = setTimeout(() => {
      this.trayMenuRefreshTimer = -1;
      if (!this.cleanedUp) {
        this.refreshTrayMenu(true);
      }
    }, 600);
  }

  private handleTrayCommand(code: string): void {
    if (code === 'show') {
      this.showWindow();
    } else if (code === 'hide') {
      this.hideToTray();
    } else if (code === 'new-window') {
      this.showWindow().then(() => {
        this.sendAction('new-window', '');
      });
    } else if (code === 'open-autostart') {
      this.openAutoStartSettings();
    } else if (code === 'quit') {
      this.quitFromTray();
    }
  }

  private startKeepAlive(): void {
    if (this.keepAliveStarted || this.cleanedUp) {
      return;
    }
    this.keepAliveStarted = true;
    const context = this.abilityContext();
    const wants: Want[] = [{
      bundleName: BUNDLE_NAME,
      abilityName: 'EntryAbility',
      parameters: { fromTray: true },
    }];
    wantAgent.getWantAgent({
      wants: wants,
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: 1001,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    }).then((agent) => {
      return backgroundTaskManager.startBackgroundRunning(
        context,
        backgroundTaskManager.BackgroundMode.TASK_KEEPING,
        agent,
      );
    }).then(() => {
      hilog.info(DOMAIN, TAG, 'startBackgroundRunning OK');
    }).catch((error: BusinessError) => {
      this.keepAliveStarted = false;
      hilog.error(DOMAIN, TAG, 'startKeepAlive failed: %{public}s', JSON.stringify(error));
    });
  }

  private stopKeepAlive(): void {
    if (!this.keepAliveStarted) {
      return;
    }
    this.keepAliveStarted = false;
    try {
      backgroundTaskManager.stopBackgroundRunning(this.abilityContext(), (error: BusinessError) => {
        if (error) {
          hilog.warn(DOMAIN, TAG, 'stopBackgroundRunning failed: %{public}s', JSON.stringify(error));
        }
      });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'stopBackgroundRunning threw: %{public}s', String(error));
    }
  }

  // The status bar icon is also what makes context.hideAbility() available.
  private setupTray(): void {
    if (this.trayRegistered || this.cleanedUp) {
      return;
    }
    try {
      const context = this.abilityContext();
      const iconWhite = this.makeTrayIcon($r('app.media.tray_white').id);
      const iconBlack = this.makeTrayIcon($r('app.media.tray_black').id);
      const item: statusBarManager.StatusBarItem = {
        icons: { white: iconWhite, black: iconBlack },
        quickOperation: { title: 'Warp', height: 84, abilityName: '' },
        statusBarGroupMenu: this.buildTrayMenus(),
        hoverTips: 'Warp',
      };
      try {
        statusBarManager.off('statusBarIconClick');
        statusBarManager.off('rightMenuClick');
      } catch (_) {
        // No previous listeners.
      }
      statusBarManager.on('statusBarIconClick', (event: emitter.EventData) => {
        hilog.info(DOMAIN, TAG, 'statusBarIconClick data=%{public}s', JSON.stringify(event.data));
        if (event.data !== undefined && event.data['iconClickType'] === 'leftClick') {
          this.showWindow();
        }
      });
      statusBarManager.on('rightMenuClick', (event: emitter.EventData) => {
        const code = event.data !== undefined ? event.data['menuCode'] as string : '';
        hilog.info(DOMAIN, TAG, 'rightMenuClick code=%{public}s', code);
        this.handleTrayCommand(code);
      });
      statusBarManager.addToStatusBar(context, item);
      this.trayRegistered = true;
      hilog.info(DOMAIN, TAG, 'status bar tray registered');
      this.refreshAutoStartupStatus();
      this.startKeepAlive();
      this.scheduleTrayMenuRefresh();
      this.trayTimer = setInterval(() => {
        this.trayTick++;
        this.refreshTrayMenu(false);
        if (this.trayTick % 3 === 0) {
          this.refreshAutoStartupStatus();
        }
      }, 4000);
      if (this.startHidden) {
        setTimeout(() => {
          if (this.startHidden && !this.cleanedUp) {
            this.hideToTray();
          }
        }, 300);
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setupTray failed: %{public}s', String(error));
    }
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
    if (this.trayMenuRefreshTimer >= 0) {
      clearTimeout(this.trayMenuRefreshTimer);
      this.trayMenuRefreshTimer = -1;
    }
    this.stopKeepAlive();
    this.shortcutSubscriptions.forEach((subscription: ArkHotkeySubscription, portableText: string) => {
      try {
        inputConsumer.off('hotkeyChange', subscription.options, subscription.callback);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'shortcut cleanup %{public}s failed: %{public}s',
          portableText, String(error));
      }
    });
    this.shortcutSubscriptions.clear();
    if (this.screenReaderHandler !== null) {
      try {
        accessibility.off('screenReaderStateChange', this.screenReaderHandler);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'screen reader cleanup failed: %{public}s', String(error));
      }
      this.screenReaderHandler = null;
    }
    if (this.microphoneEventCallback !== null) {
      try {
        emitter.off(MICROPHONE_PERMISSION_EVENT_ID, this.microphoneEventCallback);
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'microphone cleanup failed: %{public}s', String(error));
      }
      this.microphoneEventCallback = null;
    }
    try {
      statusBarManager.off('statusBarIconClick');
      statusBarManager.off('rightMenuClick');
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'statusBarManager.off failed: %{public}s', String(error));
    }
    if (this.trayRegistered) {
      try {
        statusBarManager.removeFromStatusBar(this.abilityContext());
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'removeFromStatusBar failed: %{public}s', String(error));
      }
      this.trayRegistered = false;
    }
  }
}
