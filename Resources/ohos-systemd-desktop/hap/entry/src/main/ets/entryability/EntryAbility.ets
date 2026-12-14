import UIAbility from '@ohos.app.ability.UIAbility';
import Want from '@ohos.app.ability.Want';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import window from '@ohos.window';
import hilog from '@ohos.hilog';
import backgroundTaskManager from '@ohos.resourceschedule.backgroundTaskManager';
import wantAgent from '@ohos.wantAgent';
import { BusinessError } from '@ohos.base';
import image from '@ohos.multimedia.image';
import emitter from '@ohos.events.emitter';
import { statusBarManager } from '@kit.StatusBarExtensionKit';
import { DaemonController } from '../daemon/DaemonController';

const DOMAIN = 0x0000;
const TAG = 'OhosSystemd';
const BUNDLE_NAME = 'com.social4hyq.ohossystemd';

export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | undefined = undefined;
  private daemon: DaemonController = new DaemonController();
  private startHidden: boolean = false;
  private trayRegistered: boolean = false;
  private keepAliveStarted: boolean = false;
  private cleanedUp: boolean = false;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const autoStartup = launchParam !== undefined &&
      launchParam.launchReason === AbilityConstant.LaunchReason.AUTO_STARTUP;
    let hideRequested = false;
    if (want !== undefined && want.parameters !== undefined) {
      hideRequested = want.parameters['hide'] === true;
    }
    // Boot auto-start is launched by the system with AUTO_STARTUP; the CLI
    // can request the same tray-only launch with the `hide` boolean parameter.
    this.startHidden = autoStartup || hideRequested;
    hilog.info(DOMAIN, TAG, 'onCreate launchReason=%{public}d autoStartup=%{public}s hide=%{public}s',
      launchParam !== undefined ? launchParam.launchReason : -1,
      autoStartup ? 'true' : 'false',
      this.startHidden ? 'true' : 'false');
    this.daemon.ensureDaemon().catch((error: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'ensureDaemon failed: %{public}s', JSON.stringify(error));
    });
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    let hideRequested = false;
    if (want !== undefined && want.parameters !== undefined) {
      hideRequested = want.parameters['hide'] === true;
    }
    if (hideRequested) {
      this.startHidden = true;
    }
    this.daemon.ensureDaemon().catch((error: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'ensureDaemon in onNewWant failed: %{public}s', JSON.stringify(error));
    });
    if (hideRequested && this.trayRegistered) {
      this.hideToTray();
    }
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
    this.context.showAbility().then(() => {
      hilog.info(DOMAIN, TAG, 'showAbility OK');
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

  // The status bar icon is also what makes context.hideAbility() available.
  private setupTray(): void {
    try {
      const iconWhite = this.makeTrayIcon($r('app.media.tray_white').id);
      const iconBlack = this.makeTrayIcon($r('app.media.tray_black').id);
      const item: statusBarManager.StatusBarItem = {
        icons: { white: iconWhite, black: iconBlack },
        quickOperation: { title: 'ohos-systemd', height: 80, abilityName: '' },
        statusBarGroupMenu: [[
          {
            title: '显示窗口',
            menuCode: 'show',
            menuAction: { abilityName: '', notifyOnly: true }
          },
          {
            title: '退出',
            menuCode: 'quit',
            menuAction: { abilityName: '', notifyOnly: true }
          }
        ]],
        hoverTips: 'ohos-systemd 服务管理器'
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
        if (code === 'show') {
          this.showWindow();
        } else if (code === 'quit') {
          this.quitFromTray();
        }
      });
      statusBarManager.addToStatusBar(this.context, item);
      this.trayRegistered = true;
      hilog.info(DOMAIN, TAG, 'status bar tray registered');
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setupTray failed: %{public}s', JSON.stringify(error));
    }
  }

  private async startKeepAlive(): Promise<void> {
    if (this.keepAliveStarted) {
      return;
    }
    this.keepAliveStarted = true;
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
      hilog.info(DOMAIN, TAG, 'startBackgroundRunning OK');
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'startBackgroundRunning failed: %{public}s', JSON.stringify(error));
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

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, TAG, 'onWindowStageCreate');
    // Register the status bar icon first; hideAbility() requires it.
    this.setupTray();

    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'loadContent OK');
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
          this.startKeepAlive().catch((error: BusinessError) => {
            hilog.error(DOMAIN, TAG, 'startKeepAlive failed: %{public}s', JSON.stringify(error));
          });
          if (this.startHidden) {
            // Let the tray registration and window creation settle, then hide
            // so boot auto-start runs only as a tray icon.
            setTimeout(() => {
              if (this.startHidden && !this.cleanedUp) {
                this.hideToTray();
              }
            }, 300);
          }
        }
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'windowStage setup failed: %{public}s', JSON.stringify(error));
    }
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, 'onForeground');
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, 'onBackground');
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onDestroy');
    this.cleanup();
  }
}
