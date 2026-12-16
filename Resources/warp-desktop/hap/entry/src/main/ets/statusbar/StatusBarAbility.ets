import { StatusBarViewExtensionAbility } from '@kit.StatusBarExtensionKit';
import { UIExtensionContentSession, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'WarpStatusBar';

export default class StatusBarAbility extends StatusBarViewExtensionAbility {
  onCreate(): void {
    hilog.info(0xd0000, TAG, 'onCreate');
  }

  onSessionCreate(want: Want, session: UIExtensionContentSession): void {
    hilog.info(0xd0000, TAG, 'onSessionCreate');
    session.loadContent('statusbar/StatusBarPage');
  }

  onForeground(): void {
    hilog.info(0xd0000, TAG, 'onForeground');
  }

  onBackground(): void {
    hilog.info(0xd0000, TAG, 'onBackground');
  }

  onSessionDestroy(session: UIExtensionContentSession): void {
    hilog.info(0xd0000, TAG, 'onSessionDestroy');
  }

  onDestroy(): void {
    hilog.info(0xd0000, TAG, 'onDestroy');
  }
}
