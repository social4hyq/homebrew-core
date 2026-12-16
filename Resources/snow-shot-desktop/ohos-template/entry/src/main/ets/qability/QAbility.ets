import { image } from '@kit.ImageKit';
import { notificationManager } from '@kit.NotificationKit';
import { statusBarManager } from '@kit.StatusBarExtensionKit';
import { emitter } from '@kit.BasicServicesKit';
import { BusinessError } from '@ohos.base';
import { inputConsumer } from '@kit.InputKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import QAbilityStage from '../qabilitystage/QAbilityStage';
import UIAbility from '@ohos.app.ability.UIAbility';
import Want from '@ohos.app.ability.Want';
import Window from '@ohos.window'
import hilog from '@ohos.hilog';
import qpa from 'libqohos.so';
import {LOG_DOMAIN, LOG_TAG} from '../common/QtAppConstants';

interface NativeTrayState {
  enabled: boolean;
  leftClickAction: string;
  middleClickAction: string;
  menuVersion: number;
  iconVersion: number;
}

interface NativeTrayMenuItem {
  menuCode: string;
  title: string;
  needsForeground: boolean;
  isCapture: boolean;
}

interface NativeTrayNotification {
  id: number;
  title: string;
  body: string;
  severity: string;
}

interface SnowShotNativeModule {
  registerNativeWindow(id: number, present: boolean): void;
  setFocusedWindowForCapture(id: number, x: number, y: number, width: number, height: number,
    displayId: number): void;
  getTrayEnabled(): boolean;
  setTrayAvailable(available: boolean): void;
  getTrayState(): NativeTrayState;
  getTrayMenu(): Array<Array<NativeTrayMenuItem>>;
  getTrayIconPng(): ArrayBuffer | undefined;
  activateTrayClick(clickType: string, capture?: boolean): void;
  activateTrayMenu(menuCode: string, capture?: boolean): void;
  takePendingNotifications(): Array<NativeTrayNotification>;
  restoreMainWindow(): void;
  setMainWindowCaptureHidden(hidden: boolean): void;
  quitFromTray(): void;
  hideMainWindowForHotkey(): void;
  rejectHotkeyRegistration(portableText: string, errorCode: number): void;
  takePendingUserFileExports(): Array<NativeUserFileExport>;
  completeUserFileExport(id: number, succeeded: boolean, error?: string): boolean;
  takePendingUserFileSavePickers(): Array<NativeUserFileSavePickerRequest>;
  completeUserFileSavePicker(id: number, uri: string, suffixIndex: number, error?: string): boolean;
  getRegisteredHotkeys(): Array<NativeHotkeyRegistration>;
  activateHotkey(portableText: string): void;
  parseShortcut(portableText: string): NativeHotkeyRegistration | null;
}

interface NativeHotkeyRegistration {
  portableText: string;
  preKeys: number[];
  finalKey: number;
}

interface NativeUserFileExport {
  id: number;
  sourcePath: string;
  uri: string;
}

interface NativeUserFileSavePickerRequest {
  id: number;
  suggestedName: string;
  suffixChoices: Array<string>;
}

interface ArkHotkeySubscription {
  options: inputConsumer.HotkeyOptions;
  callback: (options: inputConsumer.HotkeyOptions) => void;
}

interface PersistedShortcutBinding {
  portable: string;
}

interface PersistedShortcutConfig {
  global_shortcuts?: Record<string, Array<PersistedShortcutBinding>>;
}

interface PersistedScreenshotConfig {
  image_save_directory?: string;
}

interface PersistedRecordingConfig {
  video_save_directory?: string;
}

interface PersistedStorageConfig {
  screenshot?: PersistedScreenshotConfig;
  screen_recording?: PersistedRecordingConfig;
}

export default class QAbility extends UIAbility {

  private static localTrayReady: boolean = false;
  private localTrayIcon?: image.PixelMap;
  private trayRetryAfter: number = 0;
  private trayMenuVersion: number = -1;
  private trayIconVersion: number = -1;
  private trayMenuMeta: Map<string, NativeTrayMenuItem> = new Map<string, NativeTrayMenuItem>();

  private static isTrayCaptureAction(action: string): boolean {
    return action === 'screenshot' ||
      action === 'screenshot_copy' ||
      action === 'screenshot_fixed';
  }

  private createTrayIconPixelMap(): image.PixelMap {
    const pngBuffer: ArrayBuffer | undefined = this.snowShotNative?.getTrayIconPng();
    if (pngBuffer !== undefined && pngBuffer.byteLength > 0) {
      const source = image.createImageSource(pngBuffer);
      try {
        return source.createPixelMapSync({ desiredSize: { width: 48, height: 48 } });
      } finally {
        source.release();
      }
    }
    const bytes = this.context.resourceManager.getMediaContentSync($r('app.media.app_icon').id);
    const source = image.createImageSource(bytes.buffer as ArrayBuffer);
    try {
      return source.createPixelMapSync({ desiredSize: { width: 48, height: 48 } });
    } finally {
      source.release();
    }
  }

  private buildStatusBarGroupMenus(): Array<Array<statusBarManager.StatusBarMenuItem>> {
    this.trayMenuMeta.clear();
    const groups: Array<Array<NativeTrayMenuItem>> =
      this.snowShotNative?.getTrayMenu() ?? [];
    const result: Array<Array<statusBarManager.StatusBarMenuItem>> = [];
    groups.forEach((group: Array<NativeTrayMenuItem>) => {
      const items: Array<statusBarManager.StatusBarMenuItem> = [];
      group.forEach((entry: NativeTrayMenuItem) => {
        // The status bar always appends its own working Exit item.
        if (entry.menuCode === 'tray.exit') {
          return;
        }
        this.trayMenuMeta.set(entry.menuCode, entry);
        items.push({
          title: entry.title,
          menuCode: entry.menuCode,
          menuAction: { abilityName: '', notifyOnly: true }
        });
      });
      if (items.length > 0) {
        result.push(items);
      }
    });
    if (result.length === 0) {
      const fallback: NativeTrayMenuItem = {
        menuCode: 'tray.show-main-window',
        title: '显示主窗口',
        needsForeground: true,
        isCapture: false
      };
      this.trayMenuMeta.set(fallback.menuCode, fallback);
      result.push([{
        title: fallback.title,
        menuCode: fallback.menuCode,
        menuAction: { abilityName: '', notifyOnly: true }
      }]);
    }
    return result;
  }

  private static trayCapturePendingUntil: number = 0;

  private static isTrayCapturePending(): boolean {
    return Date.now() < QAbility.trayCapturePendingUntil;
  }

  private dispatchTrayCapture(activate: () => void, fromMenu: boolean): void {
    if (QAbility.isTrayCapturePending()) {
      return;
    }
    QAbility.trayCapturePendingUntil = Date.now() + 5000;
    const owner = QAbility.shortcutBridgeOwner ?? this;
    const resolution = owner.beginFocusedWindowResolution(owner);
    owner.snowShotNative?.hideMainWindowForHotkey();
    // Wait for the system menu to dismiss before requesting foreground.
    setTimeout(() => {
      owner.context.showAbility().then(() => {
        setTimeout(() => {
          resolution.then(() => owner.prepareHostWindowForCapture(),
            () => owner.prepareHostWindowForCapture()).finally(() => {
            activate();
          });
        }, 120);
      }).catch((error: BusinessError) => {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_TRAY_CAPTURE_FAILED %{public}s',
          JSON.stringify(error));
      });
    }, fromMenu ? 160 : 50);
  }

  private async prepareHostWindowForCapture(): Promise<void> {
    if (this.mainWindowStage === undefined) {
      return;
    }
    try {
      const mainWindow = this.mainWindowStage.getMainWindowSync();
      // Mirror the macOS background-window guard: keep the host window out of
      // the frozen frame, including its OHOS container border and shadow.
      mainWindow.setWindowContainerColor('#00000000', '#FF000000');
      mainWindow.setWindowDecorVisible(false);
      this.snowShotNative?.setMainWindowCaptureHidden(true);
      try {
        const snapshotWindow: ESObject = mainWindow as ESObject;
        if (typeof snapshotWindow.setSnapshotSkip === 'function') {
          snapshotWindow.setSnapshotSkip(true);
        }
      } catch (error) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_CAPTURE_SNAPSHOT_SKIP_FAILED %{public}s',
          JSON.stringify(error));
      }
      await mainWindow.setWindowShadowEnabled(false).catch((error: BusinessError) => {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_CAPTURE_SHADOW_FAILED %{public}s',
          JSON.stringify(error));
      });
      this.mainWindowCapturePrepared = true;
    } catch (error) {
      const e = error as BusinessError;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_CAPTURE_BACKGROUND_FAILED %{public}s',
        JSON.stringify(e));
    }
  }

  private restoreHostWindowForDisplay(): void {
    if (!this.mainWindowCapturePrepared || this.mainWindowStage === undefined) {
      return;
    }
    this.mainWindowCapturePrepared = false;
    try {
      const mainWindow = this.mainWindowStage.getMainWindowSync();
      mainWindow.setWindowDecorVisible(false);
      try {
        const snapshotWindow: ESObject = mainWindow as ESObject;
        if (typeof snapshotWindow.setSnapshotSkip === 'function') {
          snapshotWindow.setSnapshotSkip(false);
        }
      } catch (error) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_RESTORE_SNAPSHOT_SKIP_FAILED %{public}s',
          JSON.stringify(error));
      }
      mainWindow.setWindowShadowEnabled(true).catch((error: BusinessError) => {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_RESTORE_SHADOW_FAILED %{public}s',
          JSON.stringify(error));
      });
      this.snowShotNative?.setMainWindowCaptureHidden(false);
    } catch (error) {
      const e = error as BusinessError;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_RESTORE_BACKGROUND_FAILED %{public}s',
        JSON.stringify(e));
    }
  }

  private dispatchTrayClick(clickType: string, action: string): void {
    if (action === 'none' || this.snowShotNative === null) {
      return;
    }
    if (QAbility.isTrayCaptureAction(action)) {
      this.dispatchTrayCapture(() => this.snowShotNative?.activateTrayClick(clickType, true), false);
      return;
    }
    (QAbility.shortcutBridgeOwner ?? this).restoreHostWindowForDisplay();
    this.context.showAbility().then(() => {
      this.snowShotNative?.activateTrayClick(clickType);
    }).catch((error: BusinessError) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_TRAY_CLICK_FAILED %{public}s', JSON.stringify(error));
    });
  }

  private dispatchTrayMenu(menuCode: string): void {
    if (this.snowShotNative === null) {
      return;
    }
    const meta: NativeTrayMenuItem | undefined = this.trayMenuMeta.get(menuCode);
    const isCapture: boolean = meta?.isCapture ?? false;
    const needsForeground: boolean = meta?.needsForeground ?? (menuCode === 'show');
    if (isCapture) {
      this.dispatchTrayCapture(() => this.snowShotNative?.activateTrayMenu(menuCode, true), true);
      return;
    }
    if (needsForeground) {
      (QAbility.shortcutBridgeOwner ?? this).restoreHostWindowForDisplay();
      this.context.showAbility().then(() => {
        this.snowShotNative?.activateTrayMenu(menuCode);
      }).catch((error: BusinessError) => {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_TRAY_MENU_FG_FAILED %{public}s', JSON.stringify(error));
      });
      return;
    }
    this.snowShotNative.activateTrayMenu(menuCode);
  }

  private notificationPermissionRequested: boolean = false;

  private publishPendingNotifications(): void {
    if (this.snowShotNative === null) {
      return;
    }
    try {
      const items: Array<NativeTrayNotification> =
        this.snowShotNative.takePendingNotifications();
      if (items.length === 0) {
        return;
      }
      if (!this.notificationPermissionRequested) {
        this.notificationPermissionRequested = true;
        notificationManager.requestEnableNotification(this.context).catch(() => {});
      }
      items.forEach((item: NativeTrayNotification) => {
        const req: notificationManager.NotificationRequest = {
          id: item.id,
          content: {
            notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
            normal: {
              title: item.title,
              text: item.body
            }
          }
        };
        notificationManager.publish(req).catch((error: BusinessError) => {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_NOTIFICATION_FAILED %{public}s', JSON.stringify(error));
        });
      });
    } catch (error) {
      const e = error as BusinessError;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_NOTIFICATION_POLL_FAILED ' + e.code + ' ' + e.message);
    }
  }

  private syncOhosTray(): void {
    if (QAbility.shortcutBridgeOwner !== this || this.snowShotNative == null) {
      return;
    }
    this.publishPendingNotifications();
    const state: NativeTrayState = this.snowShotNative.getTrayState();
    if (state.enabled) {
      if (!QAbility.localTrayReady) {
        this.setupOhosTray(state);
      } else {
        this.refreshOhosTray(state);
      }
    } else if (QAbility.localTrayReady) {
      try {
        statusBarManager.removeFromStatusBar(this.context);
        statusBarManager.off('statusBarIconClick');
        statusBarManager.off('rightMenuClick');
        QAbility.localTrayReady = false;
        this.trayMenuVersion = -1;
        this.trayIconVersion = -1;
        this.localTrayIcon?.release();
        this.localTrayIcon = undefined;
      } catch (error) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'Tray removal failed: %{public}s', JSON.stringify(error));
      }
    }
    this.snowShotNative.setTrayAvailable(QAbility.localTrayReady);
  }

  private refreshOhosTray(state: NativeTrayState): void {
    if (state.iconVersion !== this.trayIconVersion) {
      try {
        const nextIcon = this.createTrayIconPixelMap();
        statusBarManager.updateStatusBarIcon(this.context, { white: nextIcon, black: nextIcon });
        this.localTrayIcon?.release();
        this.localTrayIcon = nextIcon;
        this.trayIconVersion = state.iconVersion;
      } catch (error) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_TRAY_ICON_UPDATE_FAILED %{public}s', JSON.stringify(error));
      }
    }
    if (state.menuVersion !== this.trayMenuVersion) {
      try {
        const groupMenus = this.buildStatusBarGroupMenus();
        statusBarManager.updateStatusBarMenu(this.context, groupMenus);
        this.trayMenuVersion = state.menuVersion;
      } catch (error) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_TRAY_MENU_UPDATE_FAILED %{public}s', JSON.stringify(error));
      }
    }
  }

  private setupOhosTray(state: NativeTrayState): void {
    if (QAbility.localTrayReady || QAbility.shortcutBridgeOwner !== this || Date.now() < this.trayRetryAfter) {
      return;
    }
    try {
      this.localTrayIcon = this.createTrayIconPixelMap();
      const groupMenus = this.buildStatusBarGroupMenus();
      const item: statusBarManager.StatusBarItem = {
        icons: { white: this.localTrayIcon, black: this.localTrayIcon },
        quickOperation: { title: 'SnowShot', height: 80, abilityName: '' },
        statusBarGroupMenu: groupMenus,
        hoverTips: 'SnowShot'
      };
      statusBarManager.on('statusBarIconClick', (event: emitter.EventData) => {
        const clickType: string = (event.data?.['iconClickType'] as string) ?? '';
        if (clickType === 'leftClick' || clickType === 'middleClick') {
          const currentState = this.snowShotNative?.getTrayState();
          const action: string = clickType === 'middleClick'
            ? (currentState?.middleClickAction ?? 'screenshot_fixed')
            : (currentState?.leftClickAction ?? 'screenshot');
          this.dispatchTrayClick(clickType, action);
        }
      });
      statusBarManager.on('rightMenuClick', (event: emitter.EventData) => {
        const code: string = (event.data?.['menuCode'] as string) ?? '';
        if (code.length > 0) {
          this.dispatchTrayMenu(code);
        }
      });
      statusBarManager.addToStatusBar(this.context, item);
      QAbility.localTrayReady = true;
      this.trayMenuVersion = state.menuVersion;
      this.trayIconVersion = state.iconVersion;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_TRAY_REGISTERED');
    } catch (error) {
      this.trayRetryAfter = Date.now() + 5000;
      statusBarManager.off('statusBarIconClick');
      statusBarManager.off('rightMenuClick');
      this.localTrayIcon?.release();
      this.localTrayIcon = undefined;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'SNOW_OHOS_TRAY_REGISTER_FAILED %{public}s', JSON.stringify(error));
    }
  }

  private static shortcutBridgeOwner: QAbility | null = null;
  private static shortcutBridgeCandidates: Set<QAbility> = new Set<QAbility>();
  private static foregroundPickerAbility: QAbility | null = null;

  private nativeWindowId?: number;

  private mainWindowStage?: Window.WindowStage;
  private mainWindowCapturePrepared: boolean = false;

  private registerWindowStage(windowStage: Window.WindowStage): void {
    this.mainWindowStage = windowStage;
    this.nativeWindowId = windowStage.getMainWindowSync().getWindowProperties().id;
    this.snowShotNative?.registerNativeWindow(this.nativeWindowId, true);
  }

  private localStorage: LocalStorage | null = null;
  private permissionRequest?: Promise<void>;
  private snowShotNative: SnowShotNativeModule | null = null;
  private pendingHotkeyActivations: Set<string> = new Set<string>();
  private focusedWindowResolution: Promise<void> = Promise.resolve();
  private shortcutSyncTimer?: number;
  private shortcutSubscriptions: Map<string, ArkHotkeySubscription> = new Map();
  private failedShortcutTexts: Map<string, number> = new Map();
  private shortcutRegistrySeen: boolean = false;
  private earlyShortcutsRegistered: boolean = false;
  private earlyShortcutsRetryCount: number = 0;
  private static readonly earlyShortcutsMaxRetries: number = 12;
  private static readonly earlyShortcutsRetryDelayMs: number = 150;
  private activeUserFileExports: Set<number> = new Set<number>();
  private activeUserFileSavePickers: Set<number> = new Set<number>();
  private queuedUserFileSavePickers: Array<NativeUserFileSavePickerRequest> =
    new Array<NativeUserFileSavePickerRequest>();

  private async presentUserFileSavePicker(request: NativeUserFileSavePickerRequest): Promise<void> {
    let uri: string = '';
    let suffixIndex: number = -1;
    let errorMessage: string = '';
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [request.suggestedName];
      options.fileSuffixChoices = request.suffixChoices;
      const documentPicker = new picker.DocumentViewPicker(this.context);
      const results: Array<string> = await documentPicker.save(options);
      if (results.length > 0) {
        uri = results[0];
        suffixIndex = documentPicker.getSelectedIndex();
      } else {
        errorMessage = 'The user-file save picker returned no document';
      }
    } catch (error) {
      const e = error as BusinessError;
      errorMessage = e.message;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'USER_FILE_SAVE_PICKER_FAILED ' + request.id + ' ' + e.code);
    } finally {
      this.activeUserFileSavePickers.delete(request.id);
      try {
        this.snowShotNative?.completeUserFileSavePicker(
          request.id, uri, suffixIndex, errorMessage);
      } catch (error) {
        const e = error as BusinessError;
        hilog.error(LOG_DOMAIN, LOG_TAG,
          'USER_FILE_SAVE_PICKER_COMPLETION_FAILED ' + request.id + ' ' + e.code);
      }
      this.startNextUserFileSavePicker();
    }
  }

  private startNextUserFileSavePicker(): void {
    if (this.activeUserFileSavePickers.size > 0 || this.queuedUserFileSavePickers.length === 0) {
      return;
    }
    const request: NativeUserFileSavePickerRequest | undefined =
      this.queuedUserFileSavePickers.shift();
    if (request === undefined || this.activeUserFileSavePickers.has(request.id)) {
      return;
    }
    this.activeUserFileSavePickers.add(request.id);
    this.presentUserFileSavePicker(request);
  }

  private startPendingUserFileSavePickers(): void {
    if (this.snowShotNative === null) {
      return;
    }
    try {
      const pending: Array<NativeUserFileSavePickerRequest> =
        this.snowShotNative.takePendingUserFileSavePickers();
      pending.forEach((request: NativeUserFileSavePickerRequest) => {
        if (this.activeUserFileSavePickers.has(request.id) ||
            this.queuedUserFileSavePickers.some((queued: NativeUserFileSavePickerRequest) =>
              queued.id === request.id)) {
          return;
        }
        this.queuedUserFileSavePickers.push(request);
      });
      this.startNextUserFileSavePicker();
    } catch (error) {
      const e = error as BusinessError;
      hilog.error(LOG_DOMAIN, LOG_TAG,
        'USER_FILE_SAVE_PICKER_POLL_FAILED ' + e.code + ' ' + e.message);
    }
  }

  private async publishUserFileExport(request: NativeUserFileExport): Promise<void> {
    let source: fileIo.File | undefined;
    let destination: fileIo.File | undefined;
    let succeeded: boolean = false;
    let errorMessage: string = '';
    try {
      source = fileIo.openSync(request.sourcePath, fileIo.OpenMode.READ_ONLY);
      destination = fileIo.openSync(request.uri,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
      fileIo.truncateSync(destination.fd, 0);
      const bufferSize: number = 256 * 1024;
      for (;;) {
        const buffer: ArrayBuffer = new ArrayBuffer(bufferSize);
        const readSize: number = fileIo.readSync(source.fd, buffer);
        if (readSize === 0) {
          break;
        }
        const writeSize: number = fileIo.writeSync(destination.fd, buffer, {length: readSize});
        if (writeSize !== readSize) {
          throw new Error('Short write while publishing the selected user file');
        }
        await new Promise<void>((resolve: () => void) => setTimeout(resolve, 0));
      }
      succeeded = true;
    } catch (error) {
      const e = error as BusinessError;
      errorMessage = e.message;
      hilog.error(LOG_DOMAIN, LOG_TAG,
        'USER_FILE_EXPORT_FAILED ' + request.id + ' ' + e.code + ' ' + e.message);
    } finally {
      if (destination !== undefined) {
        try {
          fileIo.closeSync(destination.fd);
        } catch (error) {
          const e = error as BusinessError;
          if (succeeded) {
            succeeded = false;
            errorMessage = e.message;
          }
        }
      }
      if (source !== undefined) {
        try {
          fileIo.closeSync(source.fd);
        } catch (error) {
          const e = error as BusinessError;
          if (succeeded) {
            succeeded = false;
            errorMessage = e.message;
          }
        }
      }
      try {
        const completed: boolean = this.snowShotNative?.completeUserFileExport(
          request.id, succeeded, errorMessage) ?? false;
        if (!completed) {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'USER_FILE_EXPORT_LATE_COMPLETION ' + request.id);
        }
      } catch (error) {
        const e = error as BusinessError;
        hilog.error(LOG_DOMAIN, LOG_TAG,
          'USER_FILE_EXPORT_COMPLETION_FAILED ' + request.id + ' ' + e.code + ' ' + e.message);
      }
      this.activeUserFileExports.delete(request.id);
    }
  }

  private startPendingUserFileExports(): void {
    if (this.snowShotNative === null) {
      return;
    }
    try {
      const pending: Array<NativeUserFileExport> = this.snowShotNative.takePendingUserFileExports();
      pending.forEach((request: NativeUserFileExport) => {
        if (this.activeUserFileExports.has(request.id)) {
          return;
        }
        this.activeUserFileExports.add(request.id);
        this.publishUserFileExport(request);
      });
    } catch (error) {
      const e = error as BusinessError;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'USER_FILE_EXPORT_POLL_FAILED ' + e.code + ' ' + e.message);
    }
  }

  private reportHotkeyRegistrationFailure(portableText: string, errorCode: number): void {
    this.failedShortcutTexts.set(portableText, errorCode);
    try {
      if (this.snowShotNative === null) {
        return;
      }
      this.snowShotNative.rejectHotkeyRegistration(portableText, errorCode);
    } catch (error) {
      const e = error as BusinessError;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'NATIVE_HOTKEY_FAILURE_REPORT_FAILED ' + e.code + ' ' + e.message);
    }
  }

  private syncGlobalShortcuts(): void {
    if (QAbility.shortcutBridgeOwner !== this) {
      return;
    }
    this.syncOhosTray();
    let registrations: Array<NativeHotkeyRegistration>;
    try {
      if (this.snowShotNative === null) {
        return;
      }
      QAbility.foregroundPickerAbility?.startPendingUserFileSavePickers();
      this.startPendingUserFileExports();
      registrations = this.snowShotNative.getRegisteredHotkeys() as Array<NativeHotkeyRegistration>;
    } catch (error) {
      const e = error as BusinessError;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'NATIVE_HOTKEY_QUERY_FAILED ' + e.code + ' ' + e.message);
      return;
    }

    if (registrations.length === 0 && !this.shortcutRegistrySeen) {
      return;
    }
    if (registrations.length > 0) {
      this.shortcutRegistrySeen = true;
    }

    const desired = new Set<string>(registrations.map((item: NativeHotkeyRegistration) => item.portableText));
    this.failedShortcutTexts.forEach((_errorCode: number, portableText: string) => {
      if (!desired.has(portableText)) {
        this.failedShortcutTexts.delete(portableText);
      }
    });
    this.shortcutSubscriptions.forEach((subscription: ArkHotkeySubscription, portableText: string) => {
      if (!desired.has(portableText)) {
        try {
          inputConsumer.off('hotkeyChange', subscription.options, subscription.callback);
        } catch (error) {
          const e = error as BusinessError;
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'HOTKEY_UNREGISTER_FAILED ' + portableText + ' ' + e.code);
        }
        this.shortcutSubscriptions.delete(portableText);
      }
    });

    registrations.forEach((registration: NativeHotkeyRegistration) => {
      if (this.shortcutSubscriptions.has(registration.portableText) ||
        this.failedShortcutTexts.has(registration.portableText)) {
        return;
      }
      const options: inputConsumer.HotkeyOptions = {
        preKeys: registration.preKeys.map((key: number) => key),
        finalKey: registration.finalKey,
        isRepeat: false
      };
      const callback = (_event: inputConsumer.HotkeyOptions): void => {
        this.requestGlobalHotkey(registration.portableText);
      };
      try {
        inputConsumer.on('hotkeyChange', options, callback);
        this.shortcutSubscriptions.set(registration.portableText, {options, callback});
      } catch (error) {
        const e = error as BusinessError;
        hilog.error(LOG_DOMAIN, LOG_TAG, 'HOTKEY_REGISTER_FAILED ' + registration.portableText + ' ' + e.code + ' ' + e.message);
        this.reportHotkeyRegistrationFailure(registration.portableText, e.code);
      }
    });
  }

  private startGlobalShortcutBridge(): void {
    if (QAbility.shortcutBridgeOwner !== this || this.shortcutSyncTimer !== undefined) {
      return;
    }
    this.syncGlobalShortcuts();
    this.shortcutSyncTimer = setInterval(() => this.syncGlobalShortcuts(), 500);
  }

  private registerEarlyDefaultShortcuts(): void {
    if (QAbility.shortcutBridgeOwner !== this || this.earlyShortcutsRegistered) {
      return;
    }
    // this.snowShotNative is assigned asynchronously (await import('libsnow_shot.so')
    // in onCreate()); a strict '=== null' check does not catch 'undefined', which is
    // what the field actually holds until that import resolves. On r226 the import
    // had not resolved by the time this ran, so the old guard let an unguarded
    // this.snowShotNative.parseShortcut(...) crash the whole process (device evidence:
    // logs/r226-crash-report.txt, TypeError: Cannot read property parseShortcut of
    // undefined). Treat "not yet available" as retryable instead of fatal: reschedule
    // a bounded number of times rather than silently abandoning early registration
    // (production's own startup still registers shortcuts later, but we should not
    // rely on that as the only path while native loading is still in flight).
    if (this.snowShotNative == null) {
      this.earlyShortcutsRetryCount += 1;
      if (this.earlyShortcutsRetryCount > QAbility.earlyShortcutsMaxRetries) {
        this.earlyShortcutsRegistered = true;
        hilog.warn(LOG_DOMAIN, LOG_TAG,
          'SNOW_TRACE_EARLY_SHORTCUTS_NATIVE_TIMEOUT ' + this.earlyShortcutsRetryCount);
        return;
      }
      setTimeout(() => this.registerEarlyDefaultShortcuts(), QAbility.earlyShortcutsRetryDelayMs);
      return;
    }
    this.earlyShortcutsRegistered = true;
    const defaultTexts: Array<string> = ['Ctrl+Alt+F1', 'Ctrl+Alt+F3', 'Ctrl+F1', 'Ctrl+F3'];
    let configuredTexts: Set<string> = new Set<string>();
    try {
      const configText = fileIo.readTextSync(
        this.context.getApplicationContext().filesDir + '/config.json');
      const config = JSON.parse(configText) as PersistedShortcutConfig;
      const groups = config.global_shortcuts;
      if (groups !== undefined) {
        Object.keys(groups).forEach((key: string) => {
          const bindings = groups[key];
          bindings.forEach((binding: PersistedShortcutBinding) => {
            if (binding.portable.length > 0) {
              configuredTexts.add(binding.portable);
            }
          });
        });
      }
    } catch (error) {
      const e = error as BusinessError;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'EARLY_SHORTCUT_CONFIG_FALLBACK ' + this.context.filesDir +
        '/config.json ' + e.code + ' ' + e.message);
    }
    if (configuredTexts.size === 0) {
      configuredTexts = new Set<string>(defaultTexts);
    }
    configuredTexts.forEach((portableText: string) => {
      if (this.shortcutSubscriptions.has(portableText)) {
        return;
      }
      if (this.snowShotNative == null) {
        return;
      }
      const registration = this.snowShotNative.parseShortcut(portableText) as NativeHotkeyRegistration | null;
      if (registration === null || registration === undefined) {
        return;
      }
      const options: inputConsumer.HotkeyOptions = {
        preKeys: registration.preKeys, finalKey: registration.finalKey, isRepeat: false
      };
      const callback = (_event: inputConsumer.HotkeyOptions): void => {
        this.requestGlobalHotkey(registration.portableText);
      };
      try {
        inputConsumer.on('hotkeyChange', options, callback);
        this.shortcutSubscriptions.set(registration.portableText, {options, callback});
      } catch (error) {
        const e = error as BusinessError;
        hilog.error(LOG_DOMAIN, LOG_TAG, 'SNOW_BRIDGE_EARLY_REGISTER_FAILED ' + registration.portableText + ' ' + e.code + ' ' + e.message);
        this.reportHotkeyRegistrationFailure(registration.portableText, e.code);
      }
    });
  }

  private ensureAssetDirectory(path: string): void {
    try {
      fileIo.mkdirSync(path, true);
    } catch (error) {
      const e = error as BusinessError;
      if (e.code !== 13900015) {
        throw new Error(e.message);
      }
    }
  }

  private hotkeyForegroundRequestPending: boolean = false;

  private flushForegroundHotkeys(): void {
    // Overlay abilities are separate QAbility instances and clear the shared
    // foregroundPickerAbility when they exit; the host bridge ability can still
    // activate hotkeys as long as its native module and window are ready.
    if (this.snowShotNative === null) {
      return;
    }
    const activations: Array<string> = Array.from(this.pendingHotkeyActivations);
    this.pendingHotkeyActivations.clear();
    if (activations.length === 0) {
      return;
    }
    const owner = QAbility.shortcutBridgeOwner ?? this;
    const resolution = owner.focusedWindowResolution;
    owner.prepareHostWindowForCapture().then(() => resolution, () => resolution).finally(() => {
      setTimeout(() => {
        activations.forEach((portableText: string) => {
          this.snowShotNative?.activateHotkey(portableText);
        });
        // Foregrounding the temporary screenshot ability can make QPA rematerialize
        // the top-level window after the pre-capture hide. Keep it hidden once the
        // ability transition settles; the snapshot itself was already taken while
        // the main window was hidden.
        setTimeout(() => {
          this.snowShotNative?.hideMainWindowForHotkey();
        }, 300);
      }, 300);
    });
  }

  private hideMainWindowForPendingHotkeys(): void {
    if (QAbility.isTrayCapturePending() || this.pendingHotkeyActivations.size > 0) {
      this.snowShotNative?.hideMainWindowForHotkey();
    }
  }

  private async resolveFocusedWindowForCapture(): Promise<void> {
    try {
      if (this.mainWindowStage === undefined || this.nativeWindowId === undefined) {
        this.snowShotNative?.setFocusedWindowForCapture(0, 0, 0, 0, 0, 0);
        return;
      }
      const ownWindow = this.mainWindowStage.getMainWindowSync();
      const ownProps = ownWindow.getWindowProperties();
      const displayId: number = ownProps.displayId ?? 0;
      const mainWindows = await Window.getAllMainWindowInfo();
      const candidates = mainWindows.filter((item: Window.MainWindowInfo): boolean =>
        item.showing && item.displayId === displayId && item.windowId > 0 &&
        item.windowId !== this.nativeWindowId);
      if (candidates.length === 0) {
        this.snowShotNative?.setFocusedWindowForCapture(0, 0, 0, 0, 0, displayId);
        return;
      }
      const layouts = await Window.getAllWindowLayoutInfo(displayId);
      const rankings = await Promise.all(candidates.map(
        async (candidate: Window.MainWindowInfo): Promise<number> => {
          try {
            const above = await Window.getAllWindowLayoutInfo(displayId, {
              foregroundAboveWindow: candidate.windowId
            });
            return above.length;
          } catch (error) {
            // Skip windows that cannot be ranked by the layout query.
            return -1;
          }
        }));
      let best: Window.MainWindowInfo | null = null;
      let bestAbove = Number.MAX_SAFE_INTEGER;
      for (let index = 0; index < candidates.length; ++index) {
        const above = rankings[index];
        if (above >= 0 && above < bestAbove) {
          bestAbove = above;
          best = candidates[index];
        }
      }
      if (best === null || bestAbove < 0 || bestAbove >= layouts.length) {
        this.snowShotNative?.setFocusedWindowForCapture(0, 0, 0, 0, 0, displayId);
        return;
      }
      const rect = layouts[bestAbove].windowRect;
      if (rect.width <= 0 || rect.height <= 0) {
        this.snowShotNative?.setFocusedWindowForCapture(0, 0, 0, 0, 0, displayId);
        return;
      }
      this.snowShotNative?.setFocusedWindowForCapture(
        best.windowId, rect.left, rect.top, rect.width, rect.height, displayId);
    } catch (error) {
      this.snowShotNative?.setFocusedWindowForCapture(0, 0, 0, 0, 0, 0);
    }
  }

  private beginFocusedWindowResolution(owner: QAbility): Promise<void> {
    owner.focusedWindowResolution = owner.resolveFocusedWindowForCapture();
    return owner.focusedWindowResolution;
  }

  private requestGlobalHotkey(portableText: string): void {
    const owner = QAbility.shortcutBridgeOwner ?? this;
    this.beginFocusedWindowResolution(owner);
    this.pendingHotkeyActivations.add(portableText);
    if (QAbility.foregroundPickerAbility !== null) {
      this.flushForegroundHotkeys();
      return;
    }
    if (this.hotkeyForegroundRequestPending) {
      return;
    }
    // A hidden UIAbility must be foregrounded before Qt can deliver its action,
    // but QPA may briefly expose the main window during that transition. Hide
    // it synchronously on the Qt thread before asking the system to foreground
    // the ability so the capture snapshot cannot include SnowShot itself.
    this.snowShotNative?.hideMainWindowForHotkey();
    this.hotkeyForegroundRequestPending = true;
    // Let Qt process the queued hide before the platform recreates the foreground surface.
    setTimeout(() => this.context.showAbility().then(() => {
      this.flushForegroundHotkeys();
    }).catch((error: BusinessError) => {
      this.pendingHotkeyActivations.clear();
      hilog.error(LOG_DOMAIN, LOG_TAG,
        'SNOW_OHOS_HOTKEY_FOREGROUND_FAILED %{public}s', JSON.stringify(error));
    }).finally(() => {
      this.hotkeyForegroundRequestPending = false;
    }), 50);
  }

  private installOcrAssets(): void {
    const appFilesDir: string = this.context.getApplicationContext().filesDir;
    const modelId: string = 'ppocrv6-small-463ea9f';
    const names: Array<string> = [
      'ocr/asset-manifest.json',
      'ocr/models/' + modelId + '/PP-OCRv6_det_small.onnx',
      'ocr/models/' + modelId + '/PP-OCRv6_rec_small.onnx',
      'ocr/models/' + modelId + '/ppocrv6_dict.txt',
      'qrcode/detect.prototxt',
      'qrcode/detect.caffemodel',
      'qrcode/sr.prototxt',
      'qrcode/sr.caffemodel'
    ];
    names.forEach((name: string) => {
      const bytes: Uint8Array = this.context.resourceManager.getRawFileContentSync(name);
      const destination: string = appFilesDir + '/assets/' + name;
      const parent: string = destination.substring(0, destination.lastIndexOf('/'));
      this.ensureAssetDirectory(parent);
      const file = fileIo.openSync(destination,
        fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        const written: number = fileIo.writeSync(file.fd, bytes.buffer);
        if (written !== bytes.byteLength) {
          throw new Error('short packaged model write: ' + name + ' (' + written + '/' + bytes.byteLength + ')');
        }
      } finally {
        fileIo.closeSync(file.fd);
      }
    });
  }

  private runtimePermissions(): Array<Permissions> {
    const permissions: Array<Permissions> = [
      'ohos.permission.CUSTOM_SCREEN_CAPTURE',
      'ohos.permission.MICROPHONE',
      'ohos.permission.CAMERA',
      'ohos.permission.READ_PASTEBOARD'
    ];
    let imageDirectory = '';
    let videoDirectory = '';
    try {
      const configText = fileIo.readTextSync(
        this.context.getApplicationContext().filesDir + '/config.json');
      const config = JSON.parse(configText) as PersistedStorageConfig;
      imageDirectory = config.screenshot?.image_save_directory ?? '';
      videoDirectory = config.screen_recording?.video_save_directory ?? '';
    } catch (error) {
      return permissions;
    }
    // Only prompt for the public folder permissions when an existing
    // configuration actually saves there; fresh installs use Images/Videos,
    // which the weak-sandbox user-file permission already covers.
    const usesDocuments =
      imageDirectory.startsWith('/storage/Users/currentUser/Documents') ||
      videoDirectory.startsWith('/storage/Users/currentUser/Documents');
    const usesDownload =
      imageDirectory.startsWith('/storage/Users/currentUser/Download') ||
      videoDirectory.startsWith('/storage/Users/currentUser/Download');
    if (usesDocuments) {
      permissions.push('ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY');
    }
    if (usesDownload) {
      permissions.push('ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY');
    }
    return permissions;
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam) {
    QAbilityStage.initQtAppContextIfNeeded(this.context.getApplicationContext());
    const atManager = abilityAccessCtrl.createAtManager();
    this.permissionRequest = atManager.requestPermissionsFromUser(
      this.context,
      this.runtimePermissions()
    ).then(async () => {
      qpa.handleAbilityOnCreate(this, want, launchParam);
      try {
        this.installOcrAssets();
        const nativeModule: ESObject = await import('libsnow_shot.so');
        this.snowShotNative = nativeModule.default as SnowShotNativeModule;
        if (this.nativeWindowId !== undefined) {
          this.snowShotNative.registerNativeWindow(this.nativeWindowId, true);
        }
        this.flushForegroundHotkeys();
        this.failedShortcutTexts.forEach((errorCode: number, portableText: string) => {
          this.reportHotkeyRegistrationFailure(portableText, errorCode);
        });
      } catch (error) {
        const e = error as BusinessError;
        hilog.error(LOG_DOMAIN, LOG_TAG, 'SNOW_NATIVE_LAZY_IMPORT_FAILED ' + e.code + ' ' + e.message);
      }
    });
  }

  onDestroy(): void | Promise<void> {
    const captureOwner = QAbility.shortcutBridgeOwner;
    if (captureOwner !== null && captureOwner !== this) {
      captureOwner.restoreHostWindowForDisplay();
    }
    QAbility.shortcutBridgeCandidates.delete(this);
    this.releaseGlobalShortcutBridge();
    if (QAbility.shortcutBridgeCandidates.size === 0) {
      this.snowShotNative?.quitFromTray();
      QAbility.localTrayReady = false;
      statusBarManager.off('statusBarIconClick');
      statusBarManager.off('rightMenuClick');
    }
    return qpa.handleAbilityOnDestroy(this);
  }

  onPrepareToTerminate(): boolean {
    return qpa.handleAbilityOnPrepareToTerminate(this);
  }

  onPrepareToTerminateAsync(): Promise<boolean> {
    return qpa.handleAbilityOnPrepareToTerminateAsync(this);
  }

  onWindowStageCreate(windowStage: Window.WindowStage) {
    const continueStageCreate = (): void => {
      QAbility.shortcutBridgeCandidates.add(this);
      if (QAbility.shortcutBridgeOwner === null) {
        QAbility.shortcutBridgeOwner = this;
      }
      this.registerWindowStage(windowStage);
      qpa.handleAbilityOnWindowStageCreate(this, windowStage);
      this.syncOhosTray();
      this.startGlobalShortcutBridge();
      setTimeout(() => this.registerEarlyDefaultShortcuts(), 250);
    };
    if (this.permissionRequest) {
      this.permissionRequest.then(continueStageCreate);
    } else {
      continueStageCreate();
    }
  }

  onWindowStageRestore(windowStage: Window.WindowStage): void {
    QAbility.shortcutBridgeCandidates.add(this);
    if (QAbility.shortcutBridgeOwner === null) {
      QAbility.shortcutBridgeOwner = this;
      this.registerEarlyDefaultShortcuts();
      this.startGlobalShortcutBridge();
    }
    this.registerWindowStage(windowStage);
    qpa.handleAbilityOnWindowStageRestore(this, windowStage);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    qpa.handleAbilityOnNewWant(this, want, launchParam);
    const owner = QAbility.shortcutBridgeOwner;
    const trayCapturePending: boolean = QAbility.isTrayCapturePending();
    if (owner == null || (!trayCapturePending && !owner.hotkeyForegroundRequestPending &&
      owner.pendingHotkeyActivations.size === 0)) {
      (owner ?? this).restoreHostWindowForDisplay();
      this.snowShotNative?.restoreMainWindow();
    }
  }

  onForeground() {
    QAbility.foregroundPickerAbility = this;
    this.startPendingUserFileSavePickers();
    this.startPendingUserFileExports();
    qpa.handleAbilityOnForeground(this);
    QAbility.shortcutBridgeOwner?.hideMainWindowForPendingHotkeys();
    QAbility.shortcutBridgeOwner?.flushForegroundHotkeys();
    if (QAbility.shortcutBridgeOwner === this && !QAbility.isTrayCapturePending() &&
      this.pendingHotkeyActivations.size === 0) {
      this.restoreHostWindowForDisplay();
    }
  }

  onBackground() {
    if (QAbility.foregroundPickerAbility === this) {
      QAbility.foregroundPickerAbility = null;
    }
    qpa.handleAbilityOnBackground(this);
    if (QAbility.shortcutBridgeOwner === this) {
      this.refreshGlobalShortcutSubscriptions();
    }
  }

  onWindowStageDestroy() {
    if (this.nativeWindowId !== undefined) {
      this.snowShotNative?.registerNativeWindow(this.nativeWindowId, false);
      this.nativeWindowId = undefined;
    }
    QAbility.shortcutBridgeCandidates.delete(this);
    this.releaseGlobalShortcutBridge();
    const owner = QAbility.shortcutBridgeOwner;
    if (owner !== null && owner !== this) {
      owner.restoreHostWindowForDisplay();
      owner.refreshGlobalShortcutSubscriptions();
    }
    qpa.handleAbilityOnWindowStageDestroy(this);
  }

  private refreshGlobalShortcutSubscriptions(): void {
    if (QAbility.shortcutBridgeOwner !== this) {
      return;
    }
    this.shortcutSubscriptions.forEach((subscription: ArkHotkeySubscription, portableText: string) => {
      try {
        // Re-arm the global listener after the temporary screenshot ability exits.
        inputConsumer.off('hotkeyChange', subscription.options, subscription.callback);
        inputConsumer.on('hotkeyChange', subscription.options, subscription.callback);
      } catch (error) {
        const e = error as BusinessError;
        hilog.error(LOG_DOMAIN, LOG_TAG, 'HOTKEY_REFRESH_FAILED ' + portableText + ' ' + e.code + ' ' + e.message);
      }
    });
  }

  private releaseGlobalShortcutBridge(): void {
    if (QAbility.shortcutBridgeOwner !== this) {
      return;
    }
    if (this.shortcutSyncTimer !== undefined) {
      clearInterval(this.shortcutSyncTimer);
      this.shortcutSyncTimer = undefined;
    }
    this.shortcutSubscriptions.forEach((subscription: ArkHotkeySubscription) => {
      inputConsumer.off('hotkeyChange', subscription.options, subscription.callback);
    });
    this.shortcutSubscriptions.clear();
    QAbility.shortcutBridgeOwner = null;
    const nextOwner: QAbility | undefined = QAbility.shortcutBridgeCandidates.values().next().value;
    if (nextOwner !== undefined) {
      QAbility.shortcutBridgeOwner = nextOwner;
      nextOwner.registerEarlyDefaultShortcuts();
      nextOwner.startGlobalShortcutBridge();
    }
  }

  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult | Promise<AbilityConstant.OnContinueResult> {
    return qpa.handleAbilityOnContinue(this, wantParam);
  }
}
