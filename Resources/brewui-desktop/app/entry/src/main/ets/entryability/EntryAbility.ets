import UIAbility from '@ohos.app.ability.UIAbility';
import window from '@ohos.window';
import hilog from '@ohos.hilog';
import { BusinessError } from '@ohos.base';
import {
  APPEARANCE_STORAGE, CONSOLE_STORAGE, Appearance, applyAppearance, loadAppearance, loadConsoleExpanded,
} from '../theme/Appearance';
import { configureBrewHost } from '../data/BrewHost';
import { configureCatalogueCache } from '../data/BrewCatalogue';
import { configureBrewDataCache } from '../data/BrewRunner';

const TAG = 'BrewUI';

export default class EntryAbility extends UIAbility {
  private appearance: Appearance = Appearance.System;

  onCreate(): void {
    configureBrewHost(this.context.filesDir, this.context.resourceDir);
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
            win.setWindowLayoutFullScreen(false).catch(() => {});
            win.setWindowLimits({ minWidth: 960, minHeight: 640 }).catch(() => {});
            win.resize(1280, 820).catch(() => {});
          }
        });
      } catch (e) { /* ignore */ }
    });
  }

  onForeground(): void {
    AppStorage.setOrCreate('brewuiForegroundTick', Date.now());
  }

  onDestroy(): void {
    hilog.info(0x0000, TAG, 'onDestroy');
  }
}
