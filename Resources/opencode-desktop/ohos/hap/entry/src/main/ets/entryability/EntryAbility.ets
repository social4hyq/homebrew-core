import { AbilityConstant, Want } from '@kit.AbilityKit';
import hilog from '@ohos.hilog';
import { NativeAbility } from '@ohos-rs/ability';
import * as nativeModule from 'libopencode_desktop_ohos.so';

const TAG = 'OpenCode';

export default class EntryAbility extends NativeAbility {
  public moduleName: string = 'opencode_desktop_ohos';
  public defaultPage: boolean = true;
  public bridgePlugins = [];

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (typeof nativeModule.init !== 'function') {
      throw new Error('OpenCode native module is unavailable');
    }
    hilog.info(0x0000, TAG, 'EntryAbility onCreate');
    super.onCreate(want, launchParam);
  }
}
