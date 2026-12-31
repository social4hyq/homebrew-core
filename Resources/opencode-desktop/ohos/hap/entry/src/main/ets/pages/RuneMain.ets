import { common } from '@kit.AbilityKit';
import { FrameNode, window } from '@kit.ArkUI';
import { systemDateTime } from '@kit.BasicServicesKit';
import * as nativeModule from 'libopencode_desktop_ohos.so';
import { DefaultXComponent } from '@ohos-rs/ability';

interface UcMenuItemData {
  id: string;
  type: string;
  label: string;
  shortcut: string;
  enabled: boolean;
  win: string;
}

interface UcTopMenuData {
  key: string;
  label: string;
  items: UcMenuItemData[];
}

interface UcThemeData {
  dark: boolean;
  bg: string;
  menuBg: string;
  fg: string;
  muted: string;
  border: string;
  hover: string;
  active: string;
}

@Entry
@Component
struct RuneMain {
  @State private topMenus: UcTopMenuData[] = [];
  @State private activeShown: boolean = false;
  @State private activeId: string = '';
  @State private hoveredKey: string = '';
  @State private hoveredBtn: string = '';
  @State private maximized: boolean = false;
  @State private themeBg: string = '#17191D';
  @State private themeMenuBg: string = '#1F242B';
  @State private themeFg: string = '#F1F5F9';
  @State private themeMuted: string = '#94A3B8';
  @State private themeBorder: string = '#2E3540';
  @State private themeHover: string = '#252B33';
  @State private themeActive: string = '#2E3540';

  private titleAreas: Map<string, Area> = new Map();
  private dropdownNodes: Map<string, FrameNode> = new Map();
  private pressedKey: string = '';
  private pressedAt: number = 0;
  private dismissedKey: string = '';
  private dismissedAt: number = 0;
  private menuPollTimer: number = -1;
  private refreshTimer: number = -1;
  private themeTimer: number = -1;
  private themePollTimer: number = -1;
  private winRef: window.Window | null = null;

  aboutToAppear(): void {
    this.syncWindowStatus();
    this.refreshMenus();
    this.refreshTheme();
    if (this.themeTimer < 0) {
      this.themeTimer = setInterval(() => {
        this.refreshTheme();
      }, 1000);
    }
  }

  aboutToDisappear(): void {
    if (this.menuPollTimer >= 0) {
      clearTimeout(this.menuPollTimer);
      this.menuPollTimer = -1;
    }
    if (this.refreshTimer >= 0) {
      clearTimeout(this.refreshTimer);
      this.refreshTimer = -1;
    }
    if (this.themeTimer >= 0) {
      clearInterval(this.themeTimer);
      this.themeTimer = -1;
    }
    if (this.themePollTimer >= 0) {
      clearTimeout(this.themePollTimer);
      this.themePollTimer = -1;
    }
    this.releaseAllDropdownMice();
    this.titleAreas.clear();
    try {
      const w = window.findWindow(this.getUIContext().getWindowName());
      if (w !== undefined) {
        w.off('windowSizeChange');
        w.off('windowRectChange');
      }
    } catch (_) {}
  }

  onPageShow(): void {
    this.syncWindowStatus();
    if (this.topMenus.length === 0) {
      this.refreshMenus();
    }
  }

  onBackPress(): boolean {
    try {
      return nativeModule.onBackPressIntercept();
    } catch (_) {
      return false;
    }
  }

  private mainWin(): window.Window | null {
    if (this.winRef !== null) {
      return this.winRef;
    }
    try {
      const w = window.findWindow(this.getUIContext().getWindowName());
      this.winRef = w;
      w.on('windowSizeChange', (_size: window.Size) => {
        this.syncWindowStatus();
      });
      return w;
    } catch (_) {
      return null;
    }
  }

  private syncWindowStatus(): void {
    try {
      const w = this.mainWin();
      if (w !== null) {
        this.maximized = Number(w.getWindowStatus()) === 2;
      }
    } catch (_) {}
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private refreshMenus(): void {
    try {
      if (!nativeModule.requestUcMenuModel()) {
        this.scheduleRetryMenus(500);
        return;
      }
      let attempts = 0;
      const poll = (): void => {
        attempts += 1;
        try {
          const json = nativeModule.takeUcMenuModel();
          if (json.length > 0) {
            const parsed = JSON.parse(json) as UcTopMenuData[];
            if (parsed.length > 0) {
              this.topMenus = parsed;
              return;
            }
          }
        } catch (_) {}
        if (attempts < 40) {
          this.menuPollTimer = setTimeout(poll, 30);
        } else {
          this.scheduleRetryMenus(1000);
        }
      };
      this.menuPollTimer = setTimeout(poll, 20);
    } catch (_) {
      this.scheduleRetryMenus(1000);
    }
  }

  private scheduleRetryMenus(delayMs: number): void {
    if (this.refreshTimer >= 0) {
      clearTimeout(this.refreshTimer);
    }
    this.refreshTimer = setTimeout(() => {
      this.refreshTimer = -1;
      this.refreshMenus();
    }, delayMs);
  }

  private refreshTheme(): void {
    try {
      if (!nativeModule.requestUcTheme()) {
        return;
      }
    } catch (_) {
      return;
    }
    let attempts = 0;
    const poll = (): void => {
      attempts += 1;
      let json = '';
      try {
        json = nativeModule.takeUcTheme();
      } catch (_) {
        json = '';
      }
      if (json.length > 0) {
        this.applyThemeJson(json);
        return;
      }
      if (attempts < 12) {
        this.themePollTimer = setTimeout(poll, 25);
      }
    };
    this.themePollTimer = setTimeout(poll, 25);
  }

  private applyThemeJson(json: string): void {
    try {
      const t = JSON.parse(json) as UcThemeData;
      if (typeof t.bg === 'string' && t.bg.length > 0 && this.themeBg !== t.bg) {
        this.themeBg = t.bg;
      }
      if (typeof t.menuBg === 'string' && t.menuBg.length > 0 && this.themeMenuBg !== t.menuBg) {
        this.themeMenuBg = t.menuBg;
      }
      if (typeof t.fg === 'string' && t.fg.length > 0 && this.themeFg !== t.fg) {
        this.themeFg = t.fg;
      }
      if (typeof t.muted === 'string' && t.muted.length > 0 && this.themeMuted !== t.muted) {
        this.themeMuted = t.muted;
      }
      if (typeof t.border === 'string' && t.border.length > 0 && this.themeBorder !== t.border) {
        this.themeBorder = t.border;
      }
      if (typeof t.hover === 'string' && t.hover.length > 0 && this.themeHover !== t.hover) {
        this.themeHover = t.hover;
      }
      if (typeof t.active === 'string' && t.active.length > 0 && this.themeActive !== t.active) {
        this.themeActive = t.active;
      }
    } catch (_) {}
  }

  private getMenuItems(menuId: string): UcMenuItemData[] {
    for (const m of this.topMenus) {
      if (m.key === menuId) {
        return m.items;
      }
    }
    return [];
  }

  private switchOnHover(menuId: string): void {
    if (this.activeShown && this.activeId !== menuId) {
      for (const m of this.topMenus) {
        if (m.key === menuId) {
          this.activeId = menuId;
          return;
        }
      }
    }
  }

  private dropdownNodeId(menuId: string): string {
    return `opencode-uc-menu-${menuId}`;
  }

  private observeDropdownMouse(menuId: string): void {
    if (!this.activeShown || this.activeId !== menuId || this.dropdownNodes.has(menuId)) {
      return;
    }
    try {
      let node = this.getUIContext().getFrameNodeById(this.dropdownNodeId(menuId));
      while (node && node.getNodeType() !== 'MenuWrapper') {
        node = node.getParent();
      }
      if (node) {
        const n = node as FrameNode;
        n.commonEvent.setOnMouse((event: MouseEvent) => this.handleDropdownMouse(event));
        this.dropdownNodes.set(menuId, n);
      }
    } catch (_) {}
  }

  private releaseDropdownMouse(menuId: string): void {
    try {
      this.dropdownNodes.get(menuId)?.commonEvent.setOnMouse(undefined);
    } catch (_) {}
    this.dropdownNodes.delete(menuId);
  }

  private releaseAllDropdownMice(): void {
    for (const key of Array.from(this.dropdownNodes.keys())) {
      this.releaseDropdownMouse(key);
    }
  }

  private handleDropdownMouse(event: MouseEvent): void {
    if (event.action !== MouseAction.Move || !this.activeShown) {
      return;
    }
    for (const m of this.topMenus) {
      const area = this.titleAreas.get(m.key);
      if (area !== undefined) {
        const x = Number(area.globalPosition.x);
        const y = Number(area.globalPosition.y);
        if (event.windowX >= x && event.windowX < x + Number(area.width) &&
          event.windowY >= y && event.windowY < y + Number(area.height)) {
          this.switchOnHover(m.key);
          return;
        }
      }
    }
  }

  private handleTitleClick(menuId: string): void {
    const pressedDuringDismissal =
      this.pressedKey === menuId && this.pressedAt > 0 && this.pressedAt <= this.dismissedAt;
    const dismissedByPress = pressedDuringDismissal && this.dismissedKey === menuId;
    this.pressedKey = '';
    if ((this.activeShown && this.activeId === menuId) || dismissedByPress) {
      this.activeShown = false;
      this.activeId = '';
      return;
    }
    this.activeId = menuId;
    this.activeShown = true;
  }

  private pickMenuItem(it: UcMenuItemData): void {
    if (!it.enabled) {
      return;
    }
    this.activeShown = false;
    this.activeId = '';
    const winAct = it.win ? it.win : '';
    if (winAct.length > 0) {
      if (winAct === 'minimize') {
        this.minimizeWindow();
      } else if (winAct === 'maximize') {
        this.toggleMaxWindow();
      } else if (winAct === 'fullscreen') {
        this.toggleFullWindow();
      } else {
        this.closeWindow();
      }
      return;
    }
    try {
      nativeModule.runUcMenuItem(it.id);
    } catch (_) {}
    setTimeout(() => this.refreshMenus(), 250);
  }

  private minimizeWindow(): void {
    try {
      this.mainWin()?.minimize().catch(() => {});
    } catch (_) {}
  }

  private toggleMaxWindow(): void {
    try {
      const w = this.mainWin();
      if (w === null) {
        return;
      }
      if (this.maximized || Number(w.getWindowStatus()) === 2) {
        w.recover().then(() => this.syncWindowStatus()).catch(() => {});
      } else {
        w.maximize(window.MaximizePresentation.FOLLOW_APP_IMMERSIVE_SETTING)
          .then(() => this.syncWindowStatus()).catch(() => {});
      }
      setTimeout(() => this.syncWindowStatus(), 400);
    } catch (_) {}
  }

  private closeWindow(): void {
    try {
      this.context().terminateSelf().catch(() => {});
    } catch (_) {}
  }

  private toggleFullWindow(): void {
    try {
      const w = this.mainWin();
      if (w === null) {
        return;
      }
      const props = w.getWindowProperties();
      if (props.isFullScreen || props.isLayoutFullScreen) {
        w.recover().catch(() => {});
      } else {
        w.maximize(window.MaximizePresentation.ENTER_IMMERSIVE).catch(() => {});
      }
    } catch (_) {}
  }

  private startWindowMove(): void {
    try {
      this.mainWin()?.startMoving().catch(() => {});
    } catch (_) {}
  }

  private runBtnAction(key: string): void {
    if (key === 'min') {
      this.minimizeWindow();
    } else if (key === 'close') {
      this.closeWindow();
    } else {
      this.toggleMaxWindow();
    }
  }

  @Builder
  WindowButtonShell(btnKey: string) {
    Column() {
      this.BtnContent(btnKey);
    }
    .width(30)
    .height(28)
    .borderRadius(5)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.btnBg(btnKey))
    .id('uc-oc-btn-' + btnKey)
    .accessibilityText(btnKey)
    .focusable(false)
    .onHover((isH: boolean) => { this.hoveredBtn = isH ? btnKey : ''; })
    .onClick(() => this.runBtnAction(btnKey))
  }

  @Builder
  BtnContent(btnKey: string) {
    if (btnKey === 'min') {
      Row().width(10).height(1.6).backgroundColor(this.themeFg).borderRadius(1)
    } else if (btnKey === 'max') {
      Column().width(10).height(10).border({ width: 1.5, color: this.themeFg, radius: 1.2 })
    } else if (btnKey === 'restore') {
      Stack() {
        Column().width(9).height(9).border({ width: 1.4, color: this.themeFg, radius: 1 }).offset({ x: -1.5, y: 1.5 })
        Column().width(9).height(9).border({ width: 1.4, color: this.themeFg, radius: 1 }).offset({ x: 1.5, y: -1.5 })
      }.width(16).height(16).alignContent(Alignment.Center)
    } else {
      Stack() {
        Row().width(12).height(1.6).borderRadius(1).backgroundColor(this.closeIconColor()).rotate({ angle: 45 })
        Row().width(12).height(1.6).borderRadius(1).backgroundColor(this.closeIconColor()).rotate({ angle: -45 })
      }.width(16).height(16).alignContent(Alignment.Center)
    }
  }

  private btnBg(key: string): ResourceColor {
    if (this.hoveredBtn !== key) {
      return Color.Transparent;
    }
    return key === 'close' ? '#E81123' : this.themeHover;
  }

  private closeIconColor(): ResourceColor {
    return (this.hoveredBtn === 'close') ? '#FFFFFF' : this.themeFg;
  }

  @Builder
  SubMenuItems(items: UcMenuItemData[]) {
    ForEach(items, (it: UcMenuItemData, rIdx: number) => {
      if (it.type === 'separator') {
        Divider().margin({ left: 8, right: 8 }).color(this.themeBorder)
      } else {
        MenuItem({
          content: it.label,
          labelInfo: it.shortcut.length > 0 ? it.shortcut : undefined,
        })
          .enabled(it.enabled)
          .contentFont({ size: 13 })
          .labelFont({ size: 11.5 })
          .contentFontColor(this.themeFg)
          .labelFontColor(this.themeMuted)
          .focusable(false)
          .onClick(() => this.pickMenuItem(it))
      }
    }, (it: UcMenuItemData, rIdx: number) => it.id + '-' + rIdx)
  }

  @Builder
  DropdownContent(menuId: string) {
    Menu() {
      this.SubMenuItems(this.getMenuItems(menuId))
    }
    .id(this.dropdownNodeId(menuId))
    .width(228)
    .backgroundColor(this.themeMenuBg)
    .fontColor(this.themeFg)
    .fontSize(13)
    .focusable(true)
  }

  build() {
    Column() {
      Row() {
        Row({ space: 2 }) {
          ForEach(this.topMenus, (item: UcTopMenuData, index: number) => {
            Text(item.label)
              .height(28)
              .padding({ left: 10, right: 10 })
              .fontSize(13)
              .fontColor(this.themeFg)
              .borderRadius(5)
              .backgroundColor(this.activeShown && this.activeId === item.key
                ? this.themeActive : (this.hoveredKey === item.key ? this.themeHover : Color.Transparent))
              .margin({ left: index === 0 ? 4 : 0 })
              .focusable(false)
              .onAreaChange((_old: Area, area: Area) => {
                this.titleAreas.set(item.key, area);
              })
              .onTouch((event: TouchEvent) => {
                if (event.type === TouchType.Down) {
                  this.pressedKey = item.key;
                  this.pressedAt = event.timestamp;
                }
              })
              .onMouse((event: MouseEvent) => {
                if (event.action === MouseAction.Press) {
                  this.pressedKey = item.key;
                  this.pressedAt = event.timestamp;
                }
              })
              .onClick(() => this.handleTitleClick(item.key))
              .onHover((isHover: boolean) => {
                this.hoveredKey = isHover ? item.key : '';
                if (isHover) {
                  this.switchOnHover(item.key);
                }
              })
              .bindMenu(
                this.activeShown && this.activeId === item.key,
                this.DropdownContent(item.key),
                {
                  showInSubWindow: false,
                  transition: TransitionEffect.IDENTITY.animation({ duration: 0 }),
                  aboutToAppear: () => this.observeDropdownMouse(item.key),
                  onAppear: () => this.observeDropdownMouse(item.key),
                  aboutToDisappear: () => {
                    this.releaseDropdownMouse(item.key);
                    if (this.activeId === item.key) {
                      this.dismissedKey = item.key;
                      this.dismissedAt = systemDateTime.getUptime(systemDateTime.TimeType.ACTIVE, true);
                      this.activeShown = false;
                    }
                  },
                  onDisappear: () => {
                    if (!this.activeShown && this.activeId === item.key) {
                      this.activeId = '';
                    }
                  },
                },
              )
          }, (item: UcTopMenuData) => item.key)
        }
        .height('100%')
        .alignItems(VerticalAlign.Center)

        Row()
          .layoutWeight(1)
          .height('100%')
          .onMouse((event: MouseEvent) => {
            if (event.action === MouseAction.Press && event.button === MouseButton.Left) {
              this.startWindowMove();
            }
          })

        Row({ space: 3 }) {
          this.WindowButtonShell('min')
          if (this.maximized) {
            this.WindowButtonShell('restore')
          } else {
            this.WindowButtonShell('max')
          }
          this.WindowButtonShell('close')
        }
        .height('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ right: 6 })
        .focusable(false)
      }
      .width('100%')
      .height(34)
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.themeBg)

      Row()
        .width('100%')
        .height(1)
        .backgroundColor(this.themeBorder)

      Row() {
        Column() {
          DefaultXComponent({ moduleName: 'opencode_desktop_ohos', windowId: 0 })
        }
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .layoutWeight(1)
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.themeBg)
    .focusable(false)
  }
}
