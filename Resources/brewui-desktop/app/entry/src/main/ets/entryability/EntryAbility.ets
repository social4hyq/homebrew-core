import UIAbility from '@ohos.app.ability.UIAbility';
import brewuiBridge from 'libbrewui_bridge.so';
import fileIo from '@ohos.file.fs';
import window from '@ohos.window';
import display from '@ohos.display';
import preferences from '@ohos.data.preferences';
import hilog from '@ohos.hilog';
import { BusinessError } from '@ohos.base';
import {
  APPEARANCE_STORAGE, CONSOLE_STORAGE, Appearance, applyAppearance, loadAppearance, loadConsoleExpanded,
} from '../theme/Appearance';
import { configureBrewHost, currentHostToken } from '../data/BrewHost';
import { configureCatalogueCache } from '../data/BrewCatalogue';
import { configureBrewDataCache } from '../data/BrewRunner';

const TAG = 'BrewUI';

const HOST_HOME = '/storage/Users/currentUser';
const HOST_STATE_DIR = HOST_HOME + '/.local/state/brewui';
const HOST_RUNTIME_PATH = HOST_STATE_DIR + '/brewui-host';
const HOST_PID_FILE = HOST_STATE_DIR + '/brewui-host.pid';
const HOST_LOG_FILE = HOST_STATE_DIR + '/brewui-host.log';

export default class EntryAbility extends UIAbility {
  private appearance: Appearance = Appearance.System;
  private embeddedHostStarted: boolean = false;
  private mainWindow: window.Window | undefined = undefined;
  private windowPrefs: preferences.Preferences | undefined = undefined;
  private windowSaveTimer: number = -1;
  private restoringWindow: boolean = false;

  private saveWindowRect(rect: window.Rect): void {
    if (this.restoringWindow || this.windowPrefs === undefined) return;
    const left = Math.round(rect.left);
    const top = Math.round(rect.top);
    const width = Math.round(rect.width);
    const height = Math.round(rect.height);
    if (width < 100 || height < 100) return;
    if (this.windowSaveTimer >= 0) clearTimeout(this.windowSaveTimer);
    this.windowSaveTimer = setTimeout(() => {
      this.windowSaveTimer = -1;
      if (this.windowPrefs === undefined) return;
      try {
        this.windowPrefs.putSync('left', left);
        this.windowPrefs.putSync('top', top);
        this.windowPrefs.putSync('width', width);
        this.windowPrefs.putSync('height', height);
        this.windowPrefs.flushSync();
      } catch (error) {
        hilog.warn(0x0000, TAG, 'save window rect failed: %{public}s', JSON.stringify(error));
      }
    }, 400);
  }

  private restoreWindowRect(win: window.Window): boolean {
    if (this.windowPrefs === undefined) return false;
    try {
      const width = this.windowPrefs.getSync('width', 0) as number;
      const height = this.windowPrefs.getSync('height', 0) as number;
      const left = this.windowPrefs.getSync('left', -1) as number;
      const top = this.windowPrefs.getSync('top', -1) as number;
      if (width < 100 || height < 100) return false;
      this.restoringWindow = true;
      win.resize(width, height).then(() => {
        if (left >= 0 && top >= 0) return win.moveWindowTo(left, top);
        return Promise.resolve();
      }).catch((error: BusinessError) => {
        hilog.warn(0x0000, TAG, 'restore window rect failed: %{public}s', JSON.stringify(error));
      });
      setTimeout(() => { this.restoringWindow = false; }, 800);
      return true;
    } catch (error) {
      this.restoringWindow = false;
      hilog.warn(0x0000, TAG, 'read window prefs failed: %{public}s', JSON.stringify(error));
      return false;
    }
  }

  private configureWindow(win: window.Window): void {
    this.mainWindow = win;
    win.setWindowLayoutFullScreen(false).catch(() => {});
    try {
      const screen = display.getDefaultDisplaySync();
      const density = screen.densityPixels > 0 ? screen.densityPixels : 2;
      const minWidth = Math.round(960 * density);
      const minHeight = Math.round(640 * density);
      win.setWindowLimits({ minWidth: minWidth, minHeight: minHeight }).catch(() => {});
      try {
        this.windowPrefs = preferences.getPreferencesSync(this.context, { name: 'brewui_window' });
        win.on('windowRectChange', (options: window.RectChangeOptions) => {
          this.saveWindowRect(options.rect);
        });
      } catch (error) {
        hilog.warn(0x0000, TAG, 'init window prefs failed: %{public}s', JSON.stringify(error));
      }
      if (!this.restoreWindowRect(win)) {
        let defaultWidth = Math.round(1180 * density);
        let defaultHeight = Math.round(780 * density);
        const maxWidth = Math.round(screen.width * 0.92);
        const maxHeight = Math.round(screen.height * 0.88);
        if (maxWidth > 0) defaultWidth = Math.min(defaultWidth, maxWidth);
        if (maxHeight > 0) defaultHeight = Math.min(defaultHeight, maxHeight);
        defaultWidth = Math.max(defaultWidth, minWidth);
        defaultHeight = Math.max(defaultHeight, minHeight);
        win.resize(defaultWidth, defaultHeight).catch((error: BusinessError) => {
          hilog.warn(0x0000, TAG, 'resize window failed: %{public}s', JSON.stringify(error));
        });
      }
    } catch (error) {
      hilog.warn(0x0000, TAG, 'configure window failed: %{public}s', JSON.stringify(error));
    }
  }

  private resolveBrewPrefix(): string {
    const candidates: string[] = [HOST_HOME + '/.harmonybrew', '/opt/harmonybrew'];
    for (const prefix of candidates) {
      try {
        if (fileIo.accessSync(prefix)) return prefix;
      } catch (error) { /* try next */ }
    }
    return HOST_HOME + '/.harmonybrew';
  }

  private ensureEmbeddedHost(): void {
    if (this.embeddedHostStarted) return;
    try {
      const bytes = this.context.resourceManager.getRawFileContentSync('brewui-host');
      const installed = brewuiBridge.installRuntime(HOST_RUNTIME_PATH, bytes.buffer as ArrayBuffer);
      if (installed !== 0) {
        throw new Error('installRuntime failed: ' + installed);
      }
      const oldPid = brewuiBridge.pidFromPidfile(HOST_PID_FILE);
      if (oldPid > 0) {
        brewuiBridge.killAndWait(oldPid, 15, 1500);
      }
      const prefix = this.resolveBrewPrefix();
      const env: Record<string, string> = {};
      env['HOME'] = HOST_HOME;
      env['USER'] = 'currentUser';
      env['LOGNAME'] = 'currentUser';
      env['HOMEBREW_PREFIX'] = prefix;
      env['PATH'] = prefix + '/bin:' + prefix + '/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin';
      env['XDG_CONFIG_HOME'] = HOST_HOME + '/.config';
      env['XDG_CACHE_HOME'] = HOST_HOME + '/.cache';
      env['XDG_DATA_HOME'] = HOST_HOME + '/.local/share';
      env['TMPDIR'] = this.context.cacheDir;
      env['LANG'] = 'zh_CN.UTF-8';
      env['BREWUI_HOST_EMBEDDED'] = '1';
      env['BREWUI_HOST_TOKEN'] = currentHostToken();
      const result = brewuiBridge.spawn(HOST_RUNTIME_PATH, '[]', HOST_LOG_FILE, HOST_PID_FILE,
        JSON.stringify(env));
      hilog.info(0x0000, TAG, 'embedded brewui-host spawn result=%{public}d', result);
      this.embeddedHostStarted = true;
    } catch (error) {
      hilog.error(0x0000, TAG, 'start embedded brewui-host failed: %{public}s', JSON.stringify(error));
    }
  }

  onCreate(): void {
    configureBrewHost(this.context.filesDir, this.context.resourceDir);
    this.ensureEmbeddedHost();
    configureCatalogueCache(this.context.cacheDir);
    configureBrewDataCache(this.context.cacheDir);
    try {
      this.appearance = loadAppearance(this.context);
    } catch (error) {
      hilog.warn(0x0000, TAG, 'Could not read saved appearance');
    }
    AppStorage.setOrCreate(APPEARANCE_STORAGE, this.appearance);
    try {
      AppStorage.setOrCreate(CONSOLE_STORAGE, loadConsoleExpanded(this.context));
    } catch (error) {
      AppStorage.setOrCreate(CONSOLE_STORAGE, false);
    }
    hilog.info(0x0000, TAG, 'BrewUI onCreate');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(0x0000, TAG, 'onWindowStageCreate');
    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err.code) {
        hilog.error(0x0000, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(0x0000, TAG, 'loadContent ok');
      try {
        applyAppearance(this.context, this.appearance);
      } catch (error) {
        AppStorage.setOrCreate(APPEARANCE_STORAGE, Appearance.System);
        hilog.warn(0x0000, TAG, 'Could not apply saved appearance');
      }

      // 横屏 PC 窗口：设置合理初始尺寸
      try {
        windowStage.getMainWindow((e: BusinessError, win: window.Window) => {
          if (!e.code) {
            this.configureWindow(win);
          }
        });
      } catch (e) { /* ignore */ }
    });
  }

  onForeground(): void {
    AppStorage.setOrCreate('brewuiForegroundTick', Date.now());
  }

  onBackground(): void {
    if (this.mainWindow !== undefined && this.windowPrefs !== undefined) {
      try {
        this.saveWindowRect(this.mainWindow.getWindowProperties().windowRect);
      } catch (error) {
        hilog.warn(0x0000, TAG, 'save window rect failed: %{public}s', JSON.stringify(error));
      }
    }
  }

  onDestroy(): void {
    hilog.info(0x0000, TAG, 'onDestroy');
  }
}
