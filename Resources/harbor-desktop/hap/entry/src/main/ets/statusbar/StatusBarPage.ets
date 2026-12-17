import { common } from '@kit.AbilityKit';
import preferences from '@ohos.data.preferences';
import uiAppearance from '@ohos.uiAppearance';

@Entry
@Component
struct StatusBarPage {
  @State darkTheme: boolean = true;

  aboutToAppear(): void {
    let mode = 'system';
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const prefs = preferences.getPreferencesSync(context, { name: 'harbor_theme' });
      const saved: string = prefs.getSync('mode', 'system') as string;
      if (saved === 'system' || saved === 'light' || saved === 'dark') {
        mode = saved;
      }
    } catch (error) {
      mode = 'system';
    }
    let systemDark = false;
    try {
      systemDark = uiAppearance.getDarkMode() === uiAppearance.DarkMode.ALWAYS_DARK;
    } catch (error) {
      systemDark = false;
    }
    this.darkTheme = mode === 'dark' || (mode === 'system' && systemDark);
  }

  build() {
    Row() {
      Column({ space: 4 }) {
        Text('服务坞')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.darkTheme ? '#F2FBF9' : '#142A33')
        Text('后台常驻中 · 右键查看服务快捷操作')
          .fontSize(11)
          .fontColor(this.darkTheme ? '#9EB7BA' : '#5F7479')
      }
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.darkTheme ? '#0E1D2A' : '#F3F6F5')
  }
}
