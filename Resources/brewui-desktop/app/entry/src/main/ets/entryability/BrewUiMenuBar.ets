import { BridgePluginHookContext, getMenuBarPort, MenuBarSlotProps, registerWindowMenuBar } from '@ohos-rs/ability';
import {
  getAcceleratorMatcher,
  getMenuClickHandler,
  MenuBarComponent,
  MenuItemData,
  MenuPlugin,
} from '@ohos-rs/ability-plugin-menu';
import hilog from '@ohos.hilog';
import process from '@ohos.process';

const TAG = 'BrewUI';

@Component
struct MenuBarControlButton {
  kind: string = '';
  command: string = '';
  isClose: boolean = false;
  menuKey: string = '';
  windowId: number = 0;

  @State private hovered: boolean = false;
  @State private pressed: boolean = false;

  private iconColor(): ResourceColor {
    if (this.isClose && (this.hovered || this.pressed)) {
      return '#FFFFFF';
    }
    return $r('sys.color.icon_primary');
  }

  private bgColor(): ResourceColor {
    if (this.pressed) {
      return this.isClose ? '#C80E1E' : $r('sys.color.interactive_pressed');
    }
    if (this.hovered) {
      return this.isClose ? '#E81123' : $r('sys.color.interactive_hover');
    }
    return Color.Transparent;
  }

  private runCommand(): void {
    if (this.isClose) {
      // Same terminal step as GPUI's cx.quit() -> AppControlBridgePlugin terminate(0).
      new process.ProcessManager().exit(0);
      return;
    }
    const handler = getMenuClickHandler(this.menuKey);
    if (!handler) {
      hilog.warn(0x0000, TAG, 'menubar window control: click handler missing for %{public}s', this.menuKey);
      return;
    }
    const item: MenuItemData = {
      id: `window-${this.windowId}:${this.command}`,
      type: 'item',
      text: '',
      enabled: true,
    };
    handler(item);
  }

  build() {
    Row() {
      Shape() {
        if (this.kind === 'minimize') {
          Path()
            .commands('M1.5 5 L8.5 5')
            .stroke(this.iconColor())
            .strokeWidth(1.15)
            .strokeLineCap(LineCapStyle.Round)
            .fill(Color.Transparent)
        } else if (this.kind === 'zoom') {
          Rect({ width: 6.5, height: 6.5, radius: 1 })
            .offset({ x: 1.75, y: 1.75 })
            .stroke(this.iconColor())
            .strokeWidth(1.15)
            .strokeLineJoin(LineJoinStyle.Round)
            .fill(Color.Transparent)
        } else {
          Path()
            .commands('M2 2 L8 8 M8 2 L2 8')
            .stroke(this.iconColor())
            .strokeWidth(1.2)
            .strokeLineCap(LineCapStyle.Round)
            .fill(Color.Transparent)
        }
      }
      .viewPort({ x: 0, y: 0, width: 10, height: 10 })
      .width(11)
      .height(11)
      .opacity(this.hovered || this.pressed ? 1.0 : 0.82)
      .hitTestBehavior(HitTestMode.None)
    }
    .id(this.kind === 'minimize' ? 'brewui-win-min' : (this.kind === 'zoom' ? 'brewui-win-zoom' : 'brewui-win-close'))
    .accessibilityText(this.kind === 'minimize' ? '最小化' : (this.kind === 'zoom' ? '最大化或还原' : '关闭'))
    .width(34)
    .height(26)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .borderRadius(6)
    .backgroundColor(this.bgColor())
    .onHover((isHover: boolean) => {
      this.hovered = isHover;
    })
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick(() => this.runCommand())
  }
}

@Component
struct BrewUiMenuBarSlot {
  @Prop windowId: number = 0;
  @Prop menuKey: string = '';
  @State private barHeight: number = 0;

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      MenuBarComponent({
        windowId: this.windowId,
        menuKey: this.menuKey,
        acceleratorMatcher: getAcceleratorMatcher(this.menuKey),
        showMenuBar: true,
      })
        .onAreaChange((_old: Area, area: Area) => {
          this.barHeight = Number(area.height);
        })

      if (this.barHeight > 0 && this.menuKey.length > 0) {
        Row({ space: 2 }) {
          MenuBarControlButton({
            kind: 'minimize',
            command: 'gpui-window-minimize',
            menuKey: this.menuKey,
            windowId: this.windowId,
          })
          MenuBarControlButton({
            kind: 'zoom',
            command: 'gpui-window-zoom',
            menuKey: this.menuKey,
            windowId: this.windowId,
          })
          MenuBarControlButton({
            kind: 'close',
            isClose: true,
            menuKey: this.menuKey,
            windowId: this.windowId,
          })
        }
        .id('brewui-menubar-controls')
        .height(this.barHeight)
        .padding({ right: 6 })
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .backgroundColor($r('app.color.menubar_bg'))
    .border({ width: { bottom: 0.5 }, color: $r('app.color.menubar_border') })
  }
}

@Builder
function brewUiMenuBarBuilder(props: MenuBarSlotProps) {
  BrewUiMenuBarSlot({
    windowId: props.windowId,
    menuKey: props.menuKey ?? '',
  })
}

export class BrewUiMenuPlugin extends MenuPlugin {
  override onInstall(context: BridgePluginHookContext): void {
    super.onInstall(context);
    const win = context.getWindow();
    const port = getMenuBarPort(win);
    if (port) {
      registerWindowMenuBar(win, wrapBuilder(brewUiMenuBarBuilder), port);
    }
  }
}
