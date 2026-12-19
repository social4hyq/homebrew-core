import window from '@ohos.window';
import { StatusBarManagerAdapter } from '../adapter/StatusBarManager';
import { AppWindowAdapter } from '../adapter/AppWindowAdapter';
import { ConfigData } from '../common/Constants';
import Inject from '../common/InjectModule';
import LogUtil from '../utils/LogUtil';

export function installTrayCloseHandler(windowStage: window.WindowStage, getWindowId: () => string, tag: string): void {
  try {
    windowStage.on('windowStageClose', () => {
      const id = getWindowId();
      if (id !== ConfigData.DEFAULT_WINDOW_ID ||
          !Inject.getOrCreate(StatusBarManagerAdapter).hasStatusBarIcon()) {
        return false;
      }
      const widgetId = Number(id.substring(ConfigData.WINDOW_PREFIX.length));
      Inject.getOrCreate(AppWindowAdapter).hideWindow(widgetId);
      return true;
    });
  } catch (error) {
    LogUtil.error(tag, 'Failed to register window close handler: ' + JSON.stringify(error));
  }
}
