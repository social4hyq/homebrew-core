import { AbilityConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import common from '@ohos.app.ability.common';
import window from '@ohos.window';
import webview from '@ohos.web.webview';
import * as nativeModule from 'libopenharmony_ability.so';

interface WindowCallbacks {
  onWindowStageCreate?: () => void;
  onWindowStageDestroy?: () => void;
  onAbilityCreate?: (state: string) => void;
  onAbilityDestroy?: () => void;
  onAbilitySaveState?: () => string;
  onWindowStageEvent?: (event: number) => void;
  onWindowSizeChange?: (size: object) => void;
  onWindowRectChange?: (options: object) => void;
  onAvoidAreaChange?: (options: object) => void;
}

interface EnvCallbacks {
  onMemoryLevel?: (level: number) => void;
  onConfigurationUpdated?: (config: object) => void;
}

interface KeyboardCallbacks {
  onKeyboardHeightChange?: (height: number) => void;
}

interface Lifecycle {
  windowStageEventCallback?: WindowCallbacks;
  environmentCallback?: EnvCallbacks;
  keyboardEventCallback?: KeyboardCallbacks;
}

const STATE_KEY: string = 'ohos.rs.ability.application.state';
const TAG: string = 'OpenIdeaAbility';

let lifecycle: Lifecycle | null = null;

function logErr(step: string, err: Error): void {
  console.error(`${TAG} ${step}: ${err?.stack ?? ''}`);
}

function pushOpenWant(want: Want): void {
  try {
    const found: string[] = [];
    if (want.uri && want.uri.length > 0) {
      found.push(want.uri);
    }
    const params = want.parameters as Record<string, Object> | undefined;
    if (params) {
      const keys: string[] = ['fileUri', 'filePath', 'path'];
      for (const k of keys) {
        const v: Object | undefined = params[k];
        if (typeof v === 'string') {
          const s: string = v as string;
          if (s.startsWith('file://') || s.startsWith('/')) {
            found.push(s);
          }
        }
      }
    }
    if (found.length > 0) {
      const cur: string[] = AppStorage.get<string[]>('openideaPendingUris') ?? [];
      AppStorage.setOrCreate('openideaPendingUris', [...cur, ...found]);
      console.info(`${TAG} queued ${found.length} want open items`);
    }
  } catch (e) {
    logErr('pushOpenWant', e as Error);
  }
}

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam);
    pushOpenWant(want);
    if (typeof nativeModule.registerCustomProtocol === 'function') {
      nativeModule.registerCustomProtocol();
      webview.WebviewController.initializeWebEngine();
    }
    const wantParams = want.parameters as Record<string, Object> | undefined;
    const devPortRaw = wantParams?.openidea_devtools_port;
    if (devPortRaw !== undefined) {
      const devPort = Number(devPortRaw);
      if (Number.isInteger(devPort) && devPort > 1024 && devPort < 65535) {
        try {
          webview.WebviewController.setWebDebuggingAccess(true, devPort);
          console.info(`${TAG} opt-in web debugging on port ${devPort}`);
        } catch (e) {
          logErr('setWebDebuggingAccess', e as Error);
        }
      }
    }
    const ctx = this.context as common.UIAbilityContext;
    const initContext: Record<string, Object> = {
      'basePath': ctx.filesDir ?? '',
      'prefPath': ctx.filesDir ?? '',
      'preferredLocales': ctx.config?.language ?? '',
      'moduleName': 'openharmony_ability',
      'resourceManager': ctx.resourceManager as Object,
    };
    lifecycle = nativeModule.init(initContext) as Lifecycle;
    try {
      lifecycle.windowStageEventCallback?.onAbilityCreate?.('');
    } catch (e) {
      logErr('onAbilityCreate', e as Error);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    super.onWindowStageCreate(windowStage);
    const lc = lifecycle;
    try {
      lc?.windowStageEventCallback?.onWindowStageCreate?.();
      windowStage.on('windowStageEvent', (event: window.WindowStageEventType) => {
        this.hideWindowChrome(windowStage);
        lc?.windowStageEventCallback?.onWindowStageEvent?.(event as number);
      });
    } catch (e) {
      logErr('windowStageEvent', e as Error);
    }
    try {
      const win = windowStage.getMainWindowSync();
      win.setWindowLayoutFullScreen(false);
      this.hideWindowChrome(windowStage);
      setTimeout(() => this.hideWindowChrome(windowStage), 800);
      win.on('windowSizeChange', (size: window.Size) => {
        lc?.windowStageEventCallback?.onWindowSizeChange?.(size);
      });
      win.on('windowRectChange', (options: window.RectChangeOptions) => {
        lc?.windowStageEventCallback?.onWindowRectChange?.(options);
      });
      win.on('avoidAreaChange', (options: window.AvoidAreaOptions) => {
        lc?.windowStageEventCallback?.onAvoidAreaChange?.(options);
      });
      win.on('keyboardHeightChange', (height: number) => {
        lc?.keyboardEventCallback?.onKeyboardHeightChange?.(height);
      });
    } catch (e) {
      logErr('window listeners', e as Error);
    }
    windowStage.loadContent('pages/Index').catch((err: Error) => {
      logErr('loadContent', err);
    });
  }

  private hideWindowChrome(windowStage: window.WindowStage): void {
    try {
      const w = windowStage.getMainWindowSync();
      w.setWindowDecorVisible(false);
      w.setWindowTitleButtonVisible(false, false, false);
      w.setWindowTitleMoveEnabled(false);
    } catch (e) {
      logErr('hideWindowChrome', e as Error);
    }
  }

  onWindowStageDestroy(): void {
    super.onWindowStageDestroy();
    lifecycle?.windowStageEventCallback?.onWindowStageDestroy?.();
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onNewWant(want, launchParam);
    pushOpenWant(want);
  }

  onDestroy(): void {
    super.onDestroy();
    lifecycle?.windowStageEventCallback?.onAbilityDestroy?.();
  }

  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    super.onMemoryLevel(level);
    lifecycle?.environmentCallback?.onMemoryLevel?.(level as number);
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    super.onConfigurationUpdate(newConfig);
    lifecycle?.environmentCallback?.onConfigurationUpdated?.(newConfig as Object);
  }

  onSaveState(reason: AbilityConstant.StateType, wantParam: Record<string, Object>): AbilityConstant.OnSaveResult {
    try {
      wantParam[STATE_KEY] = lifecycle?.windowStageEventCallback?.onAbilitySaveState?.() ?? '';
    } catch (_) {
      wantParam[STATE_KEY] = '';
    }
    return AbilityConstant.OnSaveResult.RECOVERY_AGREE;
  }
}
