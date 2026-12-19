import terminal from 'libghostty_prototype.so';
import { KeyCode } from '@ohos.multimodalInput.keyCode';
import inputConsumer from '@ohos.multimodalInput.inputConsumer';
import display from '@ohos.display';
import pointer from '@ohos.multimodalInput.pointer';
import { notificationManager } from '@kit.NotificationKit';
import { media } from '@kit.MediaKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { unifiedDataChannel } from '@kit.ArkData';
import resourceManager from '@ohos.resourceManager';
import fs from '@ohos.file.fs';
import { window } from '@kit.ArkUI';
import { common, ConfigurationConstant, wantConstant, wantAgent, WantAgent } from '@kit.AbilityKit';
import { fileUri, picker } from '@kit.CoreFileKit';

interface TabInfo {
  title: string;
  pwd: string;
  color?: string;
  bell: boolean;
  progressState: number;
  progress: number;
  panes: number;
  zoomed: boolean;
}

interface SearchInfo {
  active: boolean;
  needle: string;
  total: number;
  selected: number;
}

interface ScrollbarInfo {
  total: number;
  offset: number;
  len: number;
}

interface GlobalHotkeyConfig {
  options: inputConsumer.HotkeyOptions;
  actions: string[];
}

interface RegisteredGlobalHotkey {
  options: inputConsumer.HotkeyOptions;
  actions: string[];
  callback: (options: inputConsumer.HotkeyOptions) => void;
}

interface ResizeOverlayPane {
  columns: number;
  rows: number;
  x: number;
  y: number;
  width: number;
  height: number;
}

interface ImePoint {
  x?: number;
  y?: number;
  width?: number;
  height?: number;
}

interface WindowState {
  x?: number;
  y?: number;
  width?: number;
  height?: number;
}

interface InheritedWindowState {
  cwd?: string;
  fontPoints?: number;
  openConfig?: boolean;
}

interface CellsInfo {
  columns: number;
  rows: number;
  width: number;
  height: number;
  cellWidth: number;
  cellHeight: number;
}

interface GhosttyState {
  tabs: TabInfo[];
  activeTab: number;
  tabCount: number;
  paneCount: number;
  activePane: number;
  paneTitle: string;
  tabTitle: string;
  windowTitle: string;
  pwd: string;
  hoverUrl: string;
  background: string;
  foreground: string;
  configPath: string;
  configErrorCount?: number;
  configErrors?: string;
  search: SearchInfo;
  scrollbar: ScrollbarInfo;
  cells: CellsInfo;
  hasSelection: boolean;
  readonly: boolean;
  exited: boolean;
  exitCode: number;
  exitRuntimeMs: number;
  mouseShape: number;
  dividerHover?: number;
  resizeOverlay?: ResizeOverlayPane[];
  mouseHidden: boolean;
  fontPoints?: number;
  initialWidth?: number;
  initialHeight?: number;
  minWindowWidth?: number;
  minWindowHeight?: number;
  hasWindowPosition?: boolean;
  windowPosX?: number;
  windowPosY?: number;
  inheritWindowCwd?: boolean;
  inheritWindowFontSize?: boolean;
  windowDecorationsVisible?: boolean;
  rightClickAction?: string;
  middleClickAction?: string;
  mouseHideWhileTyping?: boolean;
  bellAudioPath?: string;
  bellAudioVolume?: number;
  quickTerminalAutohide?: boolean;
  windowTheme?: string;
  windowTitlebarBackground?: string;
  windowTitlebarForeground?: string;
  windowShowTabBar?: string;
  gtkTitlebarStyle?: string;
  windowColorspace?: string;
  secureInput?: boolean;
  undoAvailable?: boolean;
  redoAvailable?: boolean;
  backgroundOpacity?: number;
  windowStepResize?: boolean;
  macosWindowButtons?: string;
  macosTitlebarStyle?: string;
  macosTitlebarProxyIcon?: string;
  macosWindowShadow?: boolean;
  macosNonNativeFullscreen?: string;
  windowVsync?: boolean;
  macosOptionAsAlt?: string;
  quickTerminalSpaceBehavior?: string;
  floatOnTop?: boolean;
  macosSecureInputIndication?: boolean;
  macosAutoSecureInput?: boolean;
  initialWindow?: boolean;
  quitAfterLastWindowClosed?: boolean;
  quitAfterLastWindowClosedDelayMs?: number;
  quickTerminalScreen?: string;
  focusFollowsMouse?: boolean;
  windowTitleFontFamily?: string;
  notifyOnCommandFinish?: string;
  notifyOnCommandFinishBell?: boolean;
  notifyOnCommandFinishNotify?: boolean;
  notifyOnCommandFinishAfterMs?: number;
}

interface UiEvent {
  type: string;
  id?: number;
  kind?: string;
  preview?: string;
  url?: string;
  title?: string;
  body?: string;
  exitCode?: number;
  runtimeMs?: number;
  durationMs?: number;
  x?: number;
  y?: number;
  active?: boolean;
  needle?: string;
  current?: string;
  message?: string;
  details?: string;
  count?: number;
  system?: boolean;
  attention?: boolean;
  border?: boolean;
  audio?: boolean;
  name?: string;
  path?: string;
  width?: number;
  height?: number;
  state?: number;
  canRemember?: boolean;
  reason?: string;
  enabled?: boolean;
  healthy?: boolean;
}

interface PaletteCommand {
  id: string;
  category: string;
  title: string;
  detail: string;
  shortcut: string;
  action?: string;
  actionKey?: string;
}

interface CoreCommand {
  title: string;
  description?: string;
  action?: string;
  actionKey?: string;
}

interface Rgb {
  r: number;
  g: number;
  b: number;
}

@Entry
@Component
struct Index {
  @State outputText: string = '';
  @State tabs: TabInfo[] = [];
  @State activeTab: number = 0;
  @State tabCount: number = 0;
  @State paneCount: number = 1;
  @State paneTitle: string = 'Shell';
  @State windowTitle: string = 'Ghostty';
  @State pwd: string = '';
  @State bgMain: string = '#282c34';
  @State foreground: string = '#eeeeee';
  @State isLight: boolean = false;
  @State chromeBg: string = '#20242b';
  @State chromeActive: string = '#343a44';
  @State overlayBg: string = '#1f232a';
  @State hoverBg: string = '#303640';
  @State edgeColor: string = '#3d434d';
  @State mutedColor: string = '#9aa1ab';
  @State accent: string = '#4c9aff';
  @State isFullscreen: boolean = false;
  @State isMaximized: boolean = false;

  @State searchActive: boolean = false;
  @State searchText: string = '';
  @State searchTotal: number = -1;
  @State searchSelected: number = -1;
  @State hoverUrl: string = '';
  @State scrollVisible: boolean = false;
  @State scrollThumbY: number = 0;
  @State scrollThumbH: number = 40;

  @State menuVisible: boolean = false;
  @State menuCategory: string = 'all';
  @State menuSubmenu: string = '';
  @State hoveredMenuItem: string = '';
  @State paletteVisible: boolean = false;
  @State paletteQuery: string = '';
  @State paletteIndex: number = 0;
  @State contextMenuVisible: boolean = false;
  @State contextX: number = 0;
  @State contextY: number = 0;
  @State clipboardConfirmVisible: boolean = false;
  @State clipboardPreview: string = '';
  @State clipboardKind: string = '';
  @State clipboardName: string = '';
  @State clipboardReason: string = '';
  @State clipboardCanRemember: boolean = false;
  @State clipboardRemember: boolean = false;
  @State closeConfirmVisible: boolean = false;
  @State closeConfirmKind: string = 'pane';
  @State closeConfirmTitle: string = '';
  @State urlConfirmVisible: boolean = false;
  @State urlConfirmUrl: string = '';
  @State urlConfirmKind: string = '';
  @State configEditorVisible: boolean = false;
  @State configErrorsVisible: boolean = false;
  @State configErrorsText: string = '';
  @State configErrorCount: number = 0;
  @State configText: string = '';
  @State configPath: string = '';
  @State renameVisible: boolean = false;
  @State renameKind: string = 'tab';
  @State renameValue: string = '';
  @State toastVisible: boolean = false;
  @State toastText: string = '';
  @State notificationVisible: boolean = false;
  @State notificationTitle: string = '';
  @State notificationBody: string = '';
  @State imeMode: boolean = false;
  @State imeText: string = '';
  @State keySequenceActive: boolean = false;
  @State keyTableName: string = '';
  @State tabOverviewVisible: boolean = false;
  @State tabBarMode: string = 'auto';
  @State gtkTitlebarStyle: string = 'native';
  @State windowChromeVisible: boolean = true;
  @State inspectorVisible: boolean = false;
  @State inspectorText: string = '';
  @State secureInputEnabled: boolean = false;
  @State readonlyMode: boolean = false;
  @State hasSelection: boolean = false;
  @State paneExited: boolean = false;
  @State paneExitCode: number = 0;
  @State paneExitRuntimeMs: number = 0;
  @State bellFlash: boolean = false;
  @State resizeOverlays: ResizeOverlayPane[] = [];
  @State imeX: number = 0;
  @State imeY: number = 0;
  @State imeW: number = 0;
  @State imeH: number = 0;

  @State termWidth: number = 800;
  @State termHeight: number = 480;

  private frameTimer: number = -1;
  private toastTimer: number = -1;
  private notificationTimer: number = -1;
  private tickCount: number = 0;
  private currentMods: number = 0;
  private clipboardId: number = 0;
  private lastFrameError: string = '';
  private tabSignature: string = '';
  private scrollTotal: number = 0;
  private scrollOffset: number = 0;
  private scrollLen: number = 0;
  private paletteScroller: Scroller = new Scroller();
  private commands: PaletteCommand[] = [];
  private trustedUrlOrigins: string[] = [];
  private tabTouchIndex: number = -1;
  private tabTouchStartX: number = 0;
  private tabTouchStartMs: number = 0;
  private tabClickSuppressed: boolean = false;
  private coreCommands: PaletteCommand[] = [];
  private coreCommandsLoaded: boolean = false;
  private lastWindowTitle: string = '';
  private systemDark: boolean = false;
  private bellTimer: number = -1;
  private notificationId: number = 1000;
  private lastMouseShape: number = -1;
  private lastDividerHover: number = 0;
  private resizeOverlaySignature: string = '';
  private lastSavedWindowState: string = '';
  private rightShiftDown: boolean = false;
  private rightCtrlDown: boolean = false;
  private rightAltDown: boolean = false;
  private rightMetaDown: boolean = false;
  private pressedKeys: number[] = [];
  private windowSlot: string = '';
  private globalHotkeyRegistered: boolean = false;
  private keyTableStack: string[] = [];
  private fontPoints: number = 16;
  private windowGeometryApplied: boolean = false;
  private lastWindowLimitsSig: string = '';
  private lastWindowDecorationsConfig: boolean = true;
  private bellAudioPath: string = '';
  private bellAudioVolume: number = 0.5;
  private quickTerminalAutohide: boolean = false;
  private windowTheme: string = 'auto';
  private titlebarBackground: string = '';
  private titlebarForeground: string = '';
  private lastWindowButtonsVisible: boolean = true;
  private lastTitlebarClickMs: number = 0;
  private lastTitlebarClickX: number = 0;
  private lastTitlebarClickY: number = 0;
  private secureInputIndication: boolean = true;
  private windowColorspace: string = 'srgb';
  private appliedWindowColorspace: string = '';
  private appliedSecureInput: boolean = false;
  private windowStepResize: boolean = false;
  private stepCellWidth: number = 0;
  private stepCellHeight: number = 0;
  private stepSurfaceWidth: number = 0;
  private stepSurfaceHeight: number = 0;
  private stepResizeTimer: number = -1;
  private stepResizing: boolean = false;
  private stepWindowBound: boolean = false;
  private stepWindow: window.Window | null = null;
  private lastWindowWidthPx: number = 0;
  private lastWindowHeightPx: number = 0;
  private windowSizeListener = (size: window.Size): void => {
    if (!this.windowStepResize || this.stepResizing || this.isFullscreen || this.isMaximized) {
      return;
    }
    if (!size || size.width <= 0 || size.height <= 0) {
      return;
    }
    this.lastWindowWidthPx = size.width;
    this.lastWindowHeightPx = size.height;
    if (this.stepResizeTimer >= 0) {
      clearTimeout(this.stepResizeTimer);
    }
    this.stepResizeTimer = setTimeout(() => {
      this.applyWindowStepResize();
    }, 140);
  };
  private backgroundOpacity: number = 1;
  private backgroundOpacityForcedOpaque: boolean = false;
  @State transparentBackground: boolean = false;
  @State chromeForeground: string = '#eeeeee';
  @State titlebarFontFamily: string = '';
  @State tabColorMenuVisible: boolean = false;
  @State tabColorMenuIndex: number = -1;
  @State tabColorMenuX: number = 8;
  @State tabColorMenuY: number = 44;
  private macosTitlebarProxyIcon: string = 'visible';
  private macosWindowShadow: boolean = true;
  private appliedWindowShadow: boolean = true;
  private macosNonNativeFullscreen: string = 'false';
  private floatOnTop: boolean = false;
  private appliedFloatOnTop: boolean = false;
  private macosAutoSecureInput: boolean = true;
  private openConfigAfterLoad: boolean = false;
  private displayChangeListener = (_displayId: number): void => {
    try {
      terminal.density(display.getDefaultDisplaySync().densityPixels);
    } catch (error) {
    }
  };
  private globalHotkeyBindings: RegisteredGlobalHotkey[] = [];
  private globalHotkeyBindingCount: number = 0;
  private lastMouseHidden: boolean = false;
  private systemColorListener = (dark: boolean): void => {
    this.systemDark = dark;
    this.applySystemColorScheme();
  };
  private ghosttyUriListener = (uri: string): void => {
    this.handleGhosttyUri(uri);
  };
  private appBackgroundListener = (): void => {
    if (this.quickTerminalAutohide) {
      try {
        terminal.hideQuickTerminal();
      } catch (error) {
      }
    }
    try {
      terminal.saveSession();
    } catch (error) {
    }
    this.saveWindowState();
  };
  private appDestroyListener = (): void => {
    try {
      terminal.clearWindowSlot();
    } catch (error) {
    }
  };

  aboutToAppear(): void {
    try {
      terminal.density(display.getDefaultDisplaySync().densityPixels);
    } catch (error) {
      terminal.density(1.0);
    }
    this.hideSystemWindowDecorations();
    setTimeout(() => this.hideSystemWindowDecorations(), 120);
    let abilityName = '';
    try {
      abilityName = (getContext(this) as common.UIAbilityContext).abilityInfo.name;
    } catch (error) {
    }
    if (abilityName.startsWith('WindowAbility')) {
      this.windowSlot = 'window' + abilityName.substring('WindowAbility'.length).toLowerCase();
    }
    terminal.setWorkingDirectory(getContext(this).filesDir);
    if (this.windowSlot.length > 0) {
      try {
        terminal.setWindowSlot(this.windowSlot);
      } catch (error) {
      }
    }
    this.ensureShellIntegration();
    this.ensureBellSound();
    this.installBundledShell();
    this.initCommands();
    this.loadCoreCommands();
    try {
      this.systemDark = (getContext(this) as common.UIAbilityContext).config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (error) {
    }
    this.loadInheritedWindowState();
    this.startSession();
    this.applySystemColorScheme();
    if (this.windowSlot.length === 0) {
      this.reloadQuickTerminalHotkey();
      setTimeout(() => this.bindStepResizeWindow(), 150);
    }
    if (this.openConfigAfterLoad) {
      this.openConfigAfterLoad = false;
      setTimeout(() => this.openConfigEditor(), 200);
    }
    try {
      display.on('change', this.displayChangeListener);
    } catch (error) {
    }
    try {
      getContext(this).eventHub.on('systemColorMode', this.systemColorListener);
      getContext(this).eventHub.on('ghosttyUri', this.ghosttyUriListener);
      getContext(this).eventHub.on('appBackground', this.appBackgroundListener);
      getContext(this).eventHub.on('appDestroy', this.appDestroyListener);
    } catch (error) {
    }
    this.frameTimer = setInterval(() => {
      this.onFrame();
    }, 16);
    setTimeout(() => this.focusTerminal(), 120);
  }

  aboutToDisappear(): void {
    this.unregisterQuickTerminalHotkey();
    try {
      display.off('change', this.displayChangeListener);
    } catch (error) {
    }
    try {
      getContext(this).eventHub.off('systemColorMode', this.systemColorListener);
      getContext(this).eventHub.off('ghosttyUri', this.ghosttyUriListener);
      getContext(this).eventHub.off('appBackground', this.appBackgroundListener);
      getContext(this).eventHub.off('appDestroy', this.appDestroyListener);
    } catch (error) {
    }
    try {
      pointer.setPointerVisibleSync(true);
    } catch (error) {
    }
    if (this.frameTimer >= 0) {
      clearInterval(this.frameTimer);
      this.frameTimer = -1;
    }
    if (this.stepResizeTimer >= 0) {
      clearTimeout(this.stepResizeTimer);
      this.stepResizeTimer = -1;
    }
    if (this.stepWindow != null && this.stepWindowBound) {
      try {
        this.stepWindow.off('windowSizeChange', this.windowSizeListener);
      } catch (error) {
      }
    }
    this.stepWindowBound = false;
    this.stepWindow = null;
    if (this.toastTimer >= 0) {
      clearTimeout(this.toastTimer);
      this.toastTimer = -1;
    }
    if (this.bellTimer >= 0) {
      clearTimeout(this.bellTimer);
      this.bellTimer = -1;
    }
    if (this.notificationTimer >= 0) {
      clearTimeout(this.notificationTimer);
      this.notificationTimer = -1;
    }
    try {
      terminal.saveSession();
    } catch (error) {
    }
    this.saveWindowState();
    terminal.stop();
    try {
      terminal.clearWindowSlot();
    } catch (error) {
    }
  }

  private windowStatePath(): string {
    const suffix = this.windowSlot.length > 0 ? '-' + this.windowSlot : '';
    return getContext(this).filesDir + '/window-state' + suffix + '.json';
  }

  private saveWindowState(): void {
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        try {
          const props = win.getWindowProperties();
          const rect = props.windowRect;
          if (!rect || rect.width < 400 || rect.height < 300) {
            return;
          }
          const disp = display.getDefaultDisplaySync();
          if (rect.width >= disp.width && rect.height >= disp.height) {
            return;
          }
          const state: WindowState = {
            x: Math.round(rect.left),
            y: Math.round(rect.top),
            width: Math.round(rect.width),
            height: Math.round(rect.height)
          };
          const data = JSON.stringify(state);
          if (data === this.lastSavedWindowState) {
            return;
          }
          this.lastSavedWindowState = data;
          this.writeTextResource(this.windowStatePath(), data);
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private writeTextResource(path: string, data: string): void {
    try {
      const file = fs.openSync(path, fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, data);
      fs.closeSync(file);
    } catch (error) {
    }
  }

  private inheritedWindowStatePath(): string {
    return getContext(this).filesDir + '/window-inherit.json';
  }

  private loadInheritedWindowState(): void {
    try {
      const path = this.inheritedWindowStatePath();
      const raw = fs.readTextSync(path);
      if (!raw || raw.length === 0) {
        return;
      }
      const state = JSON.parse(raw) as InheritedWindowState;
      const cwd = typeof state.cwd === 'string' ? state.cwd : '';
      const points = Number(state.fontPoints ?? 0);
      if (state.openConfig === true) {
        this.openConfigAfterLoad = true;
      }
      terminal.setInheritedWindowState(cwd, Number.isFinite(points) ? points : 0);
      try {
        fs.unlinkSync(path);
      } catch (error) {
      }
    } catch (error) {
      try {
        fs.unlinkSync(this.inheritedWindowStatePath());
      } catch (removeError) {
      }
    }
  }

  private readSavedWindowState(): WindowState | null {
    try {
      const path = this.windowStatePath();
      let raw = '';
      try {
        raw = fs.readTextSync(path);
      } catch (error) {
        return null;
      }
      if (!raw || raw.length === 0) {
        return null;
      }
      const state = JSON.parse(raw) as WindowState;
      let x = Math.round(Number(state.x ?? NaN));
      let y = Math.round(Number(state.y ?? NaN));
      let w = Math.round(Number(state.width ?? NaN));
      let h = Math.round(Number(state.height ?? NaN));
      if (!Number.isFinite(x) || !Number.isFinite(y) || !Number.isFinite(w) || !Number.isFinite(h)) {
        return null;
      }
      if (w < 400 || h < 300) {
        return null;
      }
      const disp = display.getDefaultDisplaySync();
      const maxW = Math.max(400, disp.width);
      const maxH = Math.max(300, disp.height);
      if (w > maxW) w = maxW;
      if (h > maxH) h = maxH;
      if (x < 0) x = 0;
      if (y < 0) y = 0;
      if (x > maxW - 160) x = maxW - 160;
      if (y > maxH - 120) y = maxH - 120;
      return { x: x, y: y, width: w, height: h };
    } catch (error) {
      return null;
    }
  }

  private applyWindowGeometry(st: GhosttyState): void {
    const saved = this.readSavedWindowState();
    const initialW = Math.round(Number(st.initialWidth ?? 0));
    const initialH = Math.round(Number(st.initialHeight ?? 0));
    const hasPos = st.hasWindowPosition === true;
    const posX = Math.round(Number(st.windowPosX ?? 0));
    const posY = Math.round(Number(st.windowPosY ?? 0));
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      try {
        if (saved) {
          if (saved.x !== undefined && saved.y !== undefined) {
            win.moveWindowTo(saved.x, saved.y).catch(() => {});
          }
          if (saved.width !== undefined && saved.height !== undefined) {
            win.resize(saved.width, saved.height).catch(() => {});
          }
        } else {
          if (initialW >= 200 && initialH >= 150) {
            win.resize(initialW, initialH).catch(() => {});
          }
          if (hasPos && Number.isFinite(posX) && Number.isFinite(posY)) {
            win.moveWindowTo(Math.max(0, posX), Math.max(0, posY)).catch(() => {});
          }
        }
      } catch (error) {
      }
    }).catch(() => {});
  }

  private applyWindowLimits(st: GhosttyState): void {
    const minW = Math.round(Number(st.minWindowWidth ?? 0));
    const minH = Math.round(Number(st.minWindowHeight ?? 0));
    if (minW <= 0 || minH <= 0) {
      return;
    }
    const sig = `${minW}x${minH}`;
    if (sig === this.lastWindowLimitsSig) {
      return;
    }
    this.lastWindowLimitsSig = sig;
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      try {
        win.setWindowLimits({ minWidth: minW, minHeight: minH }).catch(() => {});
      } catch (error) {
      }
    }).catch(() => {});
  }

  private toggleTabOverview(): void {
    if (this.tabOverviewVisible) {
      this.closeTabOverview();
      return;
    }
    this.menuVisible = false;
    this.paletteVisible = false;
    this.contextMenuVisible = false;
    this.tabOverviewVisible = true;
    setTimeout(() => focusControl.requestFocus('tabOverviewOverlay'), 40);
  }

  private closeTabOverview(): void {
    this.tabOverviewVisible = false;
    this.focusTerminal();
  }

  private selectTabFromOverview(index: number): void {
    this.tabOverviewVisible = false;
    this.runNative(terminal.switchTab(index));
    this.refreshState();
    this.focusTerminal();
  }

  private resizeWindowPixels(widthPx: number, heightPx: number): void {
    if (this.isFullscreen) {
      return;
    }
    let w = widthPx > 0 ? Math.round(widthPx) : 0;
    let h = heightPx > 0 ? Math.round(heightPx) : 0;
    if (w <= 0 || h <= 0) {
      return;
    }
    if (w < 200) w = 200;
    if (h < 150) h = 150;
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      try {
        win.resize(w, h).catch(() => {});
      } catch (error) {
      }
    }).catch(() => {});
  }

  private resetWindowSize(widthPx: number, heightPx: number): void {
    if (this.isFullscreen) {
      return;
    }
    if (this.isMaximized) {
      this.isMaximized = false;
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        win.recover().then(() => {
          this.resizeWindowPixels(widthPx, heightPx);
        }).catch(() => {
          this.resizeWindowPixels(widthPx, heightPx);
        });
      }).catch(() => {
        this.resizeWindowPixels(widthPx, heightPx);
      });
      return;
    }
    this.resizeWindowPixels(widthPx, heightPx);
  }

  private resizeWindowFromProgram(widthPx: number, heightPx: number): void {
    if (this.tabCount !== 1 || this.paneCount !== 1) {
      return;
    }
    this.resizeWindowPixels(widthPx, heightPx);
  }

  private ensureBellSound(): void {
    try {
      const ctx = getContext(this);
      const sampleRate = 22050;
      const samples = Math.floor(sampleRate * 0.12);
      const data = new Uint8Array(44 + samples * 2);
      const putStr = (offset: number, value: string): void => {
        for (let i = 0; i < value.length; i++) {
          data[offset + i] = value.charCodeAt(i);
        }
      };
      const putU16 = (offset: number, value: number): void => {
        data[offset] = value & 0xff;
        data[offset + 1] = (value >> 8) & 0xff;
      };
      const putU32 = (offset: number, value: number): void => {
        data[offset] = value & 0xff;
        data[offset + 1] = (value >> 8) & 0xff;
        data[offset + 2] = (value >> 16) & 0xff;
        data[offset + 3] = (value >> 24) & 0xff;
      };
      putStr(0, 'RIFF');
      putU32(4, 36 + samples * 2);
      putStr(8, 'WAVE');
      putStr(12, 'fmt ');
      putU32(16, 16);
      putU16(20, 1);
      putU16(22, 1);
      putU32(24, sampleRate);
      putU32(28, sampleRate * 2);
      putU16(32, 2);
      putU16(34, 16);
      putStr(36, 'data');
      putU32(40, samples * 2);
      for (let i = 0; i < samples; i++) {
        const t = i / sampleRate;
        const fade = Math.exp(-t * 24);
        const sample = Math.max(-32768, Math.min(32767,
          Math.round(Math.sin(2 * Math.PI * 880 * t) * fade * 0.35 * 32767)));
        putU16(44 + i * 2, sample < 0 ? sample + 65536 : sample);
      }
      this.writeRawResource(ctx.filesDir + '/bell.wav', data);
    } catch (error) {
    }
  }

  private playBellSound(): void {
    try {
      const ctx = getContext(this);
      const path = this.bellAudioPath.length > 0 ? this.bellAudioPath : ctx.filesDir + '/bell.wav';
      const volume = Math.max(0, Math.min(1, Number.isFinite(this.bellAudioVolume) ? this.bellAudioVolume : 0.5));
      media.createAVPlayer().then((player: media.AVPlayer) => {
        let released = false;
        const release = (): void => {
          if (released) {
            return;
          }
          released = true;
          player.release().catch(() => {});
        };
        player.on('stateChange', (state: media.AVPlayerState) => {
          if (state === 'initialized') {
            player.prepare().catch(() => release());
          } else if (state === 'prepared') {
            try {
              player.setVolume(volume);
            } catch (error) {
            }
            player.play().catch(() => release());
          } else if (state === 'completed' || state === 'error') {
            release();
          }
        });
        player.on('error', (_err: BusinessError) => {
          release();
        });
        player.url = 'file://' + path;
      }).catch(() => {});
    } catch (error) {
    }
  }

  private writeRawResource(path: string, data: Uint8Array): void {
    const file = fs.openSync(path, fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    const bytes = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
    fs.writeSync(file.fd, bytes);
    fs.closeSync(file);
  }

  private ensureDir(path: string): void {
    try {
      fs.mkdirSync(path, true);
    } catch (error) {
    }
  }

  private writeIntegrationFile(rm: resourceManager.ResourceManager, name: string, dest: string): void {
    try {
      const data = rm.getRawFileContentSync(name);
      this.writeRawResource(dest, data);
    } catch (error) {
    }
  }

  private ensureShellIntegration(): void {
    try {
      const ctx = getContext(this);
      const root = ctx.filesDir + '/ghostty-resources/shell-integration';
      this.ensureDir(root + '/zsh');
      this.ensureDir(root + '/bash');
      this.ensureDir(root + '/fish/vendor_conf.d');
      this.ensureDir(root + '/elvish/lib');
      this.ensureDir(root + '/nushell/vendor/autoload');
      const rm = ctx.resourceManager;
      this.writeIntegrationFile(rm, 'ghostty-resources/shell-integration/zsh/zshenv', root + '/zsh/.zshenv');
      this.writeIntegrationFile(rm, 'ghostty-resources/shell-integration/zsh/ghostty-integration',
        root + '/zsh/ghostty-integration');
      this.writeIntegrationFile(rm, 'ghostty-resources/shell-integration/bash/ghostty.bash',
        root + '/bash/ghostty.bash');
      this.writeIntegrationFile(rm, 'ghostty-resources/shell-integration/bash/bash-preexec.sh',
        root + '/bash/bash-preexec.sh');
      this.writeIntegrationFile(rm,
        'ghostty-resources/shell-integration/fish/vendor_conf.d/ghostty-shell-integration.fish',
        root + '/fish/vendor_conf.d/ghostty-shell-integration.fish');
      this.writeIntegrationFile(rm,
        'ghostty-resources/shell-integration/elvish/lib/ghostty-integration.elv',
        root + '/elvish/lib/ghostty-integration.elv');
      this.writeIntegrationFile(rm,
        'ghostty-resources/shell-integration/nushell/vendor/autoload/ghostty.nu',
        root + '/nushell/vendor/autoload/ghostty.nu');
    } catch (error) {
      // Shell integration is optional; the fallback shell still works.
    }
  }

  private installBundledShell(): void {
    try {
      const zsh = '/storage/Users/currentUser/.harmonybrew/bin/zsh';
      const libs = '/storage/Users/currentUser/.harmonybrew/opt/pcre2/lib:' +
        '/storage/Users/currentUser/.harmonybrew/opt/ncurses/lib:' +
        '/storage/Users/currentUser/.harmonybrew/opt/readline/lib';
      terminal.setShell(zsh, libs);
    } catch (error) {
      this.showToast('Unable to configure the host zsh');
    }
  }

  private applyCursorShape(shape: number): void {
    let style = pointer.PointerStyle.DEFAULT;
    if (shape === 2) {
      style = pointer.PointerStyle.HELP;
    } else if (shape === 3) {
      style = pointer.PointerStyle.HAND_POINTING;
    } else if (shape === 4) {
      style = pointer.PointerStyle.RUNNING;
    } else if (shape === 5) {
      style = pointer.PointerStyle.LOADING;
    } else if (shape === 7) {
      style = pointer.PointerStyle.CROSS;
    } else if (shape === 8 || shape === 9) {
      style = pointer.PointerStyle.TEXT_CURSOR;
    } else if (shape === 11) {
      style = pointer.PointerStyle.CURSOR_COPY;
    } else if (shape === 12 || shape === 17) {
      style = pointer.PointerStyle.MOVE;
    } else if (shape === 13 || shape === 14) {
      style = pointer.PointerStyle.CURSOR_FORBID;
    } else if (shape === 15) {
      style = pointer.PointerStyle.HAND_OPEN;
    } else if (shape === 16) {
      style = pointer.PointerStyle.HAND_GRABBING;
    } else if (shape === 18 || shape === 21 || shape === 23 || shape === 28) {
      style = pointer.PointerStyle.RESIZE_LEFT_RIGHT;
    } else if (shape === 19 || shape === 20 || shape === 22 || shape === 29) {
      style = pointer.PointerStyle.RESIZE_UP_DOWN;
    } else if (shape === 24 || shape === 27 || shape === 30) {
      style = pointer.PointerStyle.NORTH_EAST_SOUTH_WEST;
    } else if (shape === 25 || shape === 26 || shape === 31) {
      style = pointer.PointerStyle.NORTH_WEST_SOUTH_EAST;
    } else if (shape === 32) {
      style = pointer.PointerStyle.ZOOM_IN;
    } else if (shape === 33) {
      style = pointer.PointerStyle.ZOOM_OUT;
    }
    this.applyPointerStyle(style);
  }

  private applyPointerStyle(style: pointer.PointerStyle): void {
    try {
      this.getUIContext().getCursorController().setCursor(style);
    } catch (error) {
    }
  }

  private applySystemColorScheme(): void {
    try {
      terminal.setColorScheme(!this.systemDark);
    } catch (error) {
    }
  }

  private updateWindowTitle(title: string): void {
    const effective = title.length > 0 ? title : 'Ghostty';
    if (effective === this.lastWindowTitle) {
      return;
    }
    this.lastWindowTitle = effective;
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      win.setWindowTitle(effective).catch(() => {
        this.lastWindowTitle = '';
      });
    }).catch(() => {
      this.lastWindowTitle = '';
    });
  }

  private startSession(): void {
    terminal.stop();
    const error = terminal.start();
    if (error.length > 0) {
      this.showToast(error);
    }
    this.refreshState();
    this.focusTerminal();
  }

  private onFrame(): void {
    const error = terminal.frame();
    if (error.length > 0) {
      if (error !== this.lastFrameError) {
        this.showToast(error);
      }
    }
    this.lastFrameError = error;
    this.tickCount++;
    if (this.tickCount % 2 === 0) {
      this.pollEvents();
      this.refreshState();
    }
    if (this.imeMode && this.tickCount % 4 === 0) {
      this.updateImePoint();
    }
    if (this.tickCount % 120 === 0) {
      if (this.tabCount > 0) {
        try {
          terminal.saveSession();
        } catch (error) {
        }
      }
      this.saveWindowState();
    }
    if (this.tickCount % 32 === 0 && this.tabCount > 0 && !this.paneExited) {
      try {
        const screenText = terminal.screenText();
        if (screenText !== this.outputText) {
          this.outputText = screenText;
        }
      } catch (error) {
      }
    }
  }

  private refreshState(): void {
    try {
      const raw = terminal.state();
      if (raw.length === 0) {
        return;
      }
      const st = JSON.parse(raw) as GhosttyState;
      this.applyState(st);
    } catch (error) {
      // Ignore transient parsing failures.
    }
  }

  private applyState(st: GhosttyState): void {
    let sig = '';
    for (let i = 0; i < st.tabs.length; i++) {
      const t = st.tabs[i];
      sig += `${t.title}\u0001${t.pwd}\u0001${t.color || 'none'}\u0001${t.bell ? 1 : 0}\u0001${t.progressState}\u0001${t.progress}\u0001${t.panes}\u0001${t.zoomed ? 1 : 0}\u0002`;
    }
    if (sig !== this.tabSignature) {
      this.tabSignature = sig;
      this.tabs = st.tabs;
    }
    if (this.activeTab !== st.activeTab) {
      this.activeTab = st.activeTab;
    }
    if (this.tabCount !== st.tabCount) {
      this.tabCount = st.tabCount;
    }
    if (this.paneCount !== st.paneCount) {
      this.paneCount = st.paneCount;
    }
    if (this.paneTitle !== st.paneTitle) {
      this.paneTitle = st.paneTitle;
    }
    if (this.windowTitle !== st.windowTitle) {
      this.windowTitle = st.windowTitle;
      this.updateWindowTitle(st.windowTitle);
    }
    if (this.pwd !== st.pwd) {
      this.pwd = st.pwd;
    }
    if (this.hoverUrl !== st.hoverUrl) {
      this.hoverUrl = st.hoverUrl;
    }
    if (this.readonlyMode !== st.readonly) {
      this.readonlyMode = st.readonly;
    }
    if (this.hasSelection !== st.hasSelection) {
      this.hasSelection = st.hasSelection;
    }
    const exited = st.exited === true;
    if (this.paneExited !== exited) {
      this.paneExited = exited;
    }
    const exitCode = st.exitCode ?? 0;
    if (this.paneExitCode !== exitCode) {
      this.paneExitCode = exitCode;
    }
    const exitRuntimeMs = st.exitRuntimeMs ?? 0;
    if (this.paneExitRuntimeMs !== exitRuntimeMs) {
      this.paneExitRuntimeMs = exitRuntimeMs;
    }
    const shape = st.mouseShape ?? 0;
    const shapeChanged = this.lastMouseShape !== shape;
    if (shapeChanged) {
      this.lastMouseShape = shape;
    }
    const dividerHover = st.dividerHover ?? 0;
    const dividerChanged = this.lastDividerHover !== dividerHover;
    if (dividerChanged) {
      this.lastDividerHover = dividerHover;
    }
    if (dividerHover === 1) {
      if (dividerChanged) {
        this.applyPointerStyle(pointer.PointerStyle.RESIZE_LEFT_RIGHT);
      }
    } else if (dividerHover === 2) {
      if (dividerChanged) {
        this.applyPointerStyle(pointer.PointerStyle.RESIZE_UP_DOWN);
      }
    } else if (shapeChanged || dividerChanged) {
      this.applyCursorShape(shape);
    }
    if (st.fontPoints !== undefined) {
      const pts = Number(st.fontPoints) / 100;
      if (Number.isFinite(pts) && pts > 0) {
        this.fontPoints = pts;
      }
    }
    if (typeof st.bellAudioPath === 'string') {
      this.bellAudioPath = st.bellAudioPath;
    }
    if (st.quickTerminalAutohide !== undefined) {
      this.quickTerminalAutohide = st.quickTerminalAutohide === true;
    }
    let themeChanged = false;
    if (typeof st.windowTheme === 'string' && st.windowTheme !== this.windowTheme) {
      this.windowTheme = st.windowTheme;
      themeChanged = true;
    }
    if (typeof st.windowTitlebarBackground === 'string' &&
      st.windowTitlebarBackground !== this.titlebarBackground) {
      this.titlebarBackground = st.windowTitlebarBackground;
      themeChanged = true;
    }
    if (typeof st.windowTitlebarForeground === 'string' &&
      st.windowTitlebarForeground !== this.titlebarForeground) {
      this.titlebarForeground = st.windowTitlebarForeground;
      themeChanged = true;
    }
    if (typeof st.macosWindowButtons === 'string') {
      const visible = st.macosWindowButtons !== 'hidden';
      if (visible !== this.lastWindowButtonsVisible) {
        this.lastWindowButtonsVisible = visible;
        this.applyWindowButtonsVisible(visible);
      }
    }
    if (st.macosSecureInputIndication !== undefined) {
      this.secureInputIndication = st.macosSecureInputIndication !== false;
    }
    if (typeof st.windowTitleFontFamily === 'string' &&
      st.windowTitleFontFamily !== this.titlebarFontFamily) {
      this.titlebarFontFamily = st.windowTitleFontFamily;
    }
    if (typeof st.macosTitlebarProxyIcon === 'string') {
      this.macosTitlebarProxyIcon = st.macosTitlebarProxyIcon;
    }
    if (st.macosAutoSecureInput !== undefined) {
      this.macosAutoSecureInput = st.macosAutoSecureInput !== false;
    }
    if (typeof st.macosNonNativeFullscreen === 'string') {
      this.macosNonNativeFullscreen = st.macosNonNativeFullscreen;
    }
    if (st.macosWindowShadow !== undefined) {
      const shadow = st.macosWindowShadow !== false;
      if (shadow !== this.macosWindowShadow || shadow !== this.appliedWindowShadow) {
        this.macosWindowShadow = shadow;
        this.applyWindowShadow(shadow);
      }
    }
    if (st.floatOnTop !== undefined) {
      const topmost = st.floatOnTop === true;
      if (topmost !== this.floatOnTop || topmost !== this.appliedFloatOnTop) {
        this.floatOnTop = topmost;
        this.applyWindowTopmost(topmost);
      }
    }
    if (typeof st.windowShowTabBar === 'string' &&
      st.windowShowTabBar !== this.tabBarMode) {
      this.tabBarMode = st.windowShowTabBar;
    }
    if (typeof st.gtkTitlebarStyle === 'string' && st.gtkTitlebarStyle.length > 0 &&
      st.gtkTitlebarStyle !== this.gtkTitlebarStyle) {
      this.gtkTitlebarStyle = st.gtkTitlebarStyle;
    }
    if (themeChanged) {
      this.recomputeTheme();
    }
    if (typeof st.windowColorspace === 'string' &&
      st.windowColorspace !== this.windowColorspace) {
      this.windowColorspace = st.windowColorspace;
    }
    if (this.windowColorspace !== this.appliedWindowColorspace) {
      this.appliedWindowColorspace = this.windowColorspace;
      this.applyWindowColorspace();
    }
    if (st.secureInput !== undefined) {
      const secure = st.secureInput === true;
      if (secure !== this.secureInputEnabled || secure !== this.appliedSecureInput) {
        this.applySecureInput(secure);
      }
    }
    if (st.backgroundOpacity !== undefined) {
      const opacity = Number(st.backgroundOpacity);
      let changed = false;
      if (Number.isFinite(opacity) && opacity !== this.backgroundOpacity) {
        this.backgroundOpacity = opacity;
        this.backgroundOpacityForcedOpaque = false;
        changed = true;
      }
      this.updateBackgroundOpacityView(changed);
    }
    if (st.cells && Number(st.cells.cellWidth) > 0 && Number(st.cells.cellHeight) > 0) {
      this.stepCellWidth = Number(st.cells.cellWidth);
      this.stepCellHeight = Number(st.cells.cellHeight);
      this.stepSurfaceWidth = Number(st.cells.width);
      this.stepSurfaceHeight = Number(st.cells.height);
    }
    if (st.windowStepResize !== undefined) {
      this.windowStepResize = st.windowStepResize === true;
    }
    this.bindStepResizeWindow();
    if (this.inspectorVisible && this.tickCount % 60 === 0) {
      this.refreshInspectorText();
    }
    if (st.bellAudioVolume !== undefined) {
      const volume = Number(st.bellAudioVolume);
      if (Number.isFinite(volume)) {
        this.bellAudioVolume = Math.max(0, Math.min(1, volume));
      }
    }
    const decorVisible = st.windowDecorationsVisible !== false &&
      st.macosTitlebarStyle !== 'hidden';
    if (decorVisible !== this.lastWindowDecorationsConfig ||
      decorVisible !== this.windowChromeVisible) {
      this.lastWindowDecorationsConfig = decorVisible;
      this.windowChromeVisible = decorVisible;
      setTimeout(() => this.applyWindowDecorations(decorVisible), 80);
    }
    this.applyWindowLimits(st);
    if (!this.windowGeometryApplied && st.initialWidth !== undefined) {
      this.windowGeometryApplied = true;
      setTimeout(() => this.applyWindowGeometry(st), 150);
    }
    const hidden = st.mouseHidden === true;
    if (this.lastMouseHidden !== hidden) {
      this.lastMouseHidden = hidden;
      try {
        pointer.setPointerVisibleSync(!hidden);
      } catch (error) {
      }
    }
    const overlays = st.resizeOverlay ?? [];
    let overlaySig = '';
    for (let i = 0; i < overlays.length; i++) {
      const o = overlays[i];
      overlaySig += `${o.columns},${o.rows},${o.x},${o.y},${o.width},${o.height};`;
    }
    if (overlaySig !== this.resizeOverlaySignature) {
      this.resizeOverlaySignature = overlaySig;
      this.resizeOverlays = overlays;
    }
    if (st.configPath && this.configPath !== st.configPath) {
      this.configPath = st.configPath;
    }
    if (st.configErrorCount !== undefined && st.configErrorCount !== this.configErrorCount) {
      this.configErrorCount = st.configErrorCount;
    }
    if (typeof st.configErrors === 'string' && st.configErrors !== this.configErrorsText) {
      this.configErrorsText = st.configErrors;
    }
    if (st.background !== this.bgMain || st.foreground !== this.foreground) {
      this.bgMain = st.background;
      this.foreground = st.foreground;
      this.recomputeTheme();
    }
    if (st.search) {
      if (this.searchActive !== st.search.active) {
        this.searchActive = st.search.active;
        if (!st.search.active) {
          this.searchText = '';
        }
      }
      if (this.searchTotal !== st.search.total) {
        this.searchTotal = st.search.total;
      }
      if (this.searchSelected !== st.search.selected) {
        this.searchSelected = st.search.selected;
      }
    }
    this.updateScrollbar(st.scrollbar);
  }

  private updateScrollbar(sb: ScrollbarInfo): void {
    const total = sb.total;
    const len = sb.len;
    const offset = sb.offset;
    this.scrollTotal = total;
    this.scrollOffset = offset;
    this.scrollLen = len;
    if (total <= len || total === 0) {
      if (this.scrollVisible) {
        this.scrollVisible = false;
      }
      return;
    }
    if (!this.scrollVisible) {
      this.scrollVisible = true;
    }
    const track = Math.max(40, this.termHeight - 16);
    const thumbH = Math.max(20, track * len / total);
    const maxTop = Math.max(0, track - thumbH);
    const top = maxTop * offset / Math.max(1, total - len);
    this.scrollThumbH = thumbH;
    this.scrollThumbY = 8 + top;
  }

  private handleScrollbarTouch(event: TouchEvent): void {
    if (event.type !== TouchType.Down && event.type !== TouchType.Move) {
      return;
    }
    const list = event.touches.length > 0 ? event.touches : event.changedTouches;
    if (list.length === 0 || this.scrollTotal <= this.scrollLen) {
      return;
    }
    const y = list[0].y;
    const track = Math.max(40, this.termHeight - 16);
    const thumbH = Math.max(20, track * this.scrollLen / this.scrollTotal);
    const maxTop = Math.max(1, track - thumbH);
    const top = Math.max(0, Math.min(maxTop, y - 8 - thumbH / 2));
    const ratio = top / maxTop;
    const maxRow = Math.max(0, this.scrollTotal - this.scrollLen);
    const row = Math.round(ratio * maxRow);
    terminal.bindingAction(`scroll_to_row:${row}`);
  }

  private pollEvents(): void {
    try {
      const raw = terminal.pollEvents();
      if (raw.length === 0 || raw === '[]') {
        return;
      }
      const events = JSON.parse(raw) as UiEvent[];
      for (let i = 0; i < events.length; i++) {
        this.handleEvent(events[i]);
      }
    } catch (error) {
      // Ignore malformed events.
    }
  }

  private handleEvent(ev: UiEvent): void {
    const type = ev.type;
    if (type === 'command-palette') {
      this.openPalette();
    } else if (type === 'open-config') {
      if (ev.kind === 'new-window') {
        this.openConfigInNewWindow();
      } else {
        this.openConfigExternally();
      }
    } else if (type === 'toggle-fullscreen') {
      this.toggleFullscreen();
    } else if (type === 'quick-terminal') {
      this.focusTerminal();
    } else if (type === 'new-window') {
      this.openNewWindow();
    } else if (type === 'toggle-window-decorations') {
      this.toggleWindowDecorations();
    } else if (type === 'toggle-tab-overview') {
      this.toggleTabOverview();
    } else if (type === 'reset-window-size') {
      this.resetWindowSize(ev.width ?? 0, ev.height ?? 0);
    } else if (type === 'resize-window') {
      this.resizeWindowFromProgram(ev.width ?? 0, ev.height ?? 0);
    } else if (type === 'toggle-background-opacity') {
      if (this.backgroundOpacity < 0.999) {
        this.backgroundOpacityForcedOpaque = !this.backgroundOpacityForcedOpaque;
        this.updateBackgroundOpacityView(true);
        this.showToast(this.backgroundOpacityForcedOpaque
          ? 'Background opacity: opaque' : 'Background opacity: transparent');
      }
    } else if (type === 'present-terminal') {
      this.presentWindow();
    } else if (type === 'renderer-health') {
      if (ev.healthy === false) {
        this.showNotification('Renderer health', 'The terminal renderer reported an unhealthy state.');
      }
    } else if (type === 'export-terminal-io') {
      this.exportTerminalIo(ev.path ?? '', ev.name ?? 'ghostty-terminal-io.txt');
    } else if (type === 'secure-input') {
      this.applySecureInput(ev.enabled === true);
    } else if (type === 'float-window') {
      const topmost = ev.enabled === true;
      this.floatOnTop = topmost;
      this.applyWindowTopmost(topmost);
    } else if (type === 'inspector') {
      this.handleInspectorAction(ev.state ?? 0);
    } else if (type === 'key-table') {
      const tableState = ev.state ?? 1;
      const tableName = ev.name ?? '';
      if (tableState === 0) {
        if (tableName.length > 0) {
          this.keyTableStack.push(tableName);
        }
      } else if (tableState === 1) {
        if (this.keyTableStack.length > 0) {
          this.keyTableStack.pop();
        }
      } else {
        this.keyTableStack = [];
      }
      this.keyTableName = this.keyTableStack.length > 0 ? this.keyTableStack[this.keyTableStack.length - 1] : '';
    } else if (type === 'goto-window') {
      this.gotoNextWindow();
    } else if (type === 'move-tab-to-new-window') {
      this.moveTabToNewWindow();
    } else if (type === 'toggle-visibility') {
      this.minimizeWindow();
    } else if (type === 'show-on-screen-keyboard') {
      if (!this.imeMode) {
        this.toggleImeMode();
      }
    } else if (type === 'toggle-maximize') {
      this.toggleMaximize();
    } else if (type === 'quit') {
      this.quitApp();
    } else if (type === 'open-url') {
      this.openUrl(ev.url ?? '', ev.kind ?? 'unknown');
    } else if (type === 'start-search') {
      if (ev.needle && ev.needle.length > 0) {
        this.searchText = ev.needle;
      }
      this.searchActive = true;
      setTimeout(() => this.focusSearchInput(), 30);
    } else if (type === 'end-search') {
      this.searchActive = false;
      this.searchText = '';
      this.focusTerminal();
    } else if (type === 'bell') {
      if (ev.border === true) {
        this.triggerBellFlash();
      }
      if (ev.audio === true) {
        this.playBellSound();
      }
      if (ev.system === true) {
        this.publishSystemNotification('Ghostty', 'Bell in ' + (ev.title ?? 'terminal'));
      }
      if (ev.attention !== false) {
        this.showToast('Bell · ' + (ev.title ?? ''));
      }
    } else if (type === 'notification') {
      this.showNotification(ev.title ?? 'Ghostty', ev.body ?? '');
    } else if (type === 'command-finished') {
      const code = ev.exitCode ?? 0;
      if (code !== 0 && code !== -1) {
        this.showToast(`Command finished with exit code ${code}`);
      }
    } else if (type === 'context-menu') {
      this.openContextMenu(ev.x ?? 120, ev.y ?? 120);
    } else if (type === 'clipboard-confirm') {
      this.openClipboardConfirm(ev);
    } else if (type === 'confirm-close') {
      this.closeConfirmKind = ev.kind ?? 'pane';
      this.closeConfirmTitle = ev.title ?? '';
      this.closeConfirmVisible = true;
    } else if (type === 'config-changed') {
      this.loadCoreCommands();
      if (this.windowSlot.length === 0) {
        this.reloadQuickTerminalHotkey();
      }
    } else if (type === 'config-error') {
      const msg = ev.message ?? 'Configuration error';
      const count = ev.count ?? 1;
      this.configErrorCount = count;
      if (typeof ev.details === 'string' && ev.details.length > 0) {
        this.configErrorsText = ev.details;
      } else if (this.configErrorsText.length === 0) {
        this.configErrorsText = msg;
      }
      this.openConfigErrors();
      let body = msg;
      if (count > 1) {
        body += ` (+${count - 1} more)`;
      }
      this.showNotification('Configuration error', body);
    } else if (type === 'prompt-title') {
      this.openRename(ev.kind ?? 'tab', ev.current ?? '');
    } else if (type === 'key-sequence') {
      this.keySequenceActive = ev.active === true;
    }
  }

  private openClipboardConfirm(ev: UiEvent): void {
    this.clipboardId = ev.id ?? 0;
    this.clipboardKind = ev.kind ?? 'read';
    this.clipboardReason = ev.reason ?? this.clipboardKind;
    this.clipboardName = ev.name ?? '';
    this.clipboardCanRemember = ev.canRemember === true;
    this.clipboardRemember = false;
    let preview = ev.preview ?? '';
    if (preview.length > 600) {
      preview = preview.substring(0, 600) + '…';
    }
    this.clipboardPreview = preview;
    this.clipboardConfirmVisible = true;
  }

  private clipboardHeading(): string {
    if (this.clipboardReason === 'unsafe-paste') return 'Allow Unsafe Paste?';
    if (this.clipboardKind === 'write') return 'Allow clipboard write?';
    if (this.clipboardName.length > 0) return `Allow clipboard access for "${this.clipboardName}"?`;
    return 'Allow clipboard access?';
  }

  private clipboardDetail(): string {
    if (this.clipboardReason === 'unsafe-paste') {
      return 'This paste contains multiple lines or control characters that may execute commands.';
    }
    if (this.clipboardReason === 'kitty-read') {
      return 'A terminal application is requesting clipboard contents via the Kitty clipboard protocol.';
    }
    if (this.clipboardReason === 'kitty-write') {
      return 'A terminal application is requesting to write to the clipboard via the Kitty clipboard protocol.';
    }
    if (this.clipboardReason === 'osc52-read' || this.clipboardReason === 'osc52-write') {
      return 'A terminal application is requesting clipboard access via OSC 52.';
    }
    return '';
  }

  private finishClipboard(allow: boolean): void {
    if (!this.clipboardConfirmVisible) {
      return;
    }
    terminal.confirmClipboard(this.clipboardId, allow, this.clipboardRemember);
    this.clipboardConfirmVisible = false;
    this.clipboardPreview = '';
    this.clipboardName = '';
    this.clipboardReason = '';
    this.clipboardCanRemember = false;
    this.clipboardRemember = false;
    this.focusTerminal();
  }

  private finishCloseConfirm(allow: boolean): void {
    if (!this.closeConfirmVisible) {
      return;
    }
    terminal.confirmClose(allow);
    this.closeConfirmVisible = false;
    this.closeConfirmTitle = '';
    this.refreshState();
    this.focusTerminal();
  }

  private closeConfirmHeading(): string {
    if (this.closeConfirmKind === 'quit') return 'Quit Ghostty?';
    if (this.closeConfirmKind === 'window') return 'Close Window?';
    if (this.closeConfirmKind === 'tab') return 'Close Tab?';
    return 'Close Terminal?';
  }

  private closeConfirmAction(): string {
    if (this.closeConfirmKind === 'quit') return 'Quit';
    return 'Close';
  }

  private openRename(kind: string, current: string): void {
    this.renameKind = kind;
    this.renameValue = current;
    this.renameVisible = true;
    setTimeout(() => focusControl.requestFocus('renameInput'), 40);
  }

  private applyRename(): void {
    const value = this.renameValue;
    if (this.renameKind === 'tab') {
      terminal.bindingAction('set_tab_title:' + value);
    } else if (this.renameKind === 'window') {
      terminal.bindingAction('set_window_title:' + value);
    } else {
      terminal.bindingAction('set_surface_title:' + value);
    }
    this.renameVisible = false;
    this.focusTerminal();
  }

  private openConfigErrors(): void {
    if (this.configErrorCount <= 0 && this.configErrorsText.length === 0) {
      this.showToast('No configuration errors');
      return;
    }
    this.menuVisible = false;
    this.paletteVisible = false;
    this.contextMenuVisible = false;
    this.tabColorMenuVisible = false;
    this.inspectorVisible = false;
    this.configErrorsVisible = true;
  }

  private closeConfigErrors(): void {
    this.configErrorsVisible = false;
    this.focusTerminal();
  }

  private openConfigEditor(): void {
    let path = this.configPath;
    if (!path || path.length === 0) {
      path = terminal.configPath();
      this.configPath = path;
    }
    try {
      this.configText = fs.readTextSync(path);
    } catch (error) {
      this.configText = '';
    }
    this.configEditorVisible = true;
  }

  private uriDecode(value: string): string {
    try {
      return decodeURIComponent(value);
    } catch (error) {
      return value;
    }
  }

  private uriParam(query: string, names: string[]): string {
    if (query.length === 0) {
      return '';
    }
    const pairs = query.split('&');
    for (let i = 0; i < pairs.length; i++) {
      const pair = pairs[i];
      if (pair.length === 0) {
        continue;
      }
      const eq = pair.indexOf('=');
      const rawKey = eq >= 0 ? pair.substring(0, eq) : pair;
      const key = this.uriDecode(rawKey).toLowerCase();
      for (let j = 0; j < names.length; j++) {
        if (key === names[j]) {
          return eq >= 0 ? this.uriDecode(pair.substring(eq + 1)) : '';
        }
      }
    }
    return '';
  }

  private handleGhosttyUri(raw: string): void {
    const uri = raw.trim();
    const lower = uri.toLowerCase();
    let rest = '';
    if (lower.startsWith('ghostty://')) {
      rest = uri.substring(10);
    } else if (lower.startsWith('ghostty-desktop://')) {
      rest = uri.substring(18);
    } else {
      return;
    }
    let query = '';
    const queryIndex = rest.indexOf('?');
    if (queryIndex >= 0) {
      query = rest.substring(queryIndex + 1);
      rest = rest.substring(0, queryIndex);
    }
    while (rest.endsWith('/')) {
      rest = rest.substring(0, rest.length - 1);
    }
    const rawSegments = rest.split('/');
    const segments: string[] = [];
    for (let i = 0; i < rawSegments.length; i++) {
      const segment = this.uriDecode(rawSegments[i]);
      if (segment.length > 0) {
        segments.push(segment);
      }
    }
    const command = segments.length > 0 ? segments[0].toLowerCase().split('_').join('-') : '';
    const arg = segments.length > 1 ? segments[1] : '';
    if (command.length === 0) {
      return;
    }
    this.refreshState();
    if (command === 'tab-color') {
      const color = (arg.length > 0 ? arg : this.uriParam(query, ['color', 'name', 'value'])).toLowerCase();
      const indexRaw = this.uriParam(query, ['index', 'tab']);
      const parsedIndex = indexRaw.length > 0 ? parseInt(indexRaw, 10) : this.activeTab;
      const targetIndex = Number.isFinite(parsedIndex) ? parsedIndex : this.activeTab;
      if (color.length === 0) {
        this.openTabColorMenu(targetIndex);
      } else {
        this.applyTabColor(targetIndex, color);
      }
    } else if (command === 'new-tab') {
      this.executeCommand('new-tab');
    } else if (command === 'new-window') {
      this.openNewWindow();
    } else if (command === 'show-config' || command === 'open-config' || command === 'config') {
      this.openConfigEditor();
    } else if (command === 'reload-config') {
      this.executeCommand('reload-config');
    } else if (command === 'focus') {
      this.focusTerminal();
    } else if (command === 'close-tab') {
      this.executeCommand('close-tab');
    } else if (command === 'close-pane' || command === 'close-split' || command === 'close-surface') {
      this.executeCommand('close-pane');
    } else if (command === 'next-tab') {
      this.executeCommand('next-tab');
    } else if (command === 'previous-tab' || command === 'prev-tab') {
      this.executeCommand('previous-tab');
    } else if (command === 'last-tab') {
      this.runNative(terminal.bindingAction('last_tab'));
    } else if (command === 'goto-tab' || command === 'tab') {
      const tabRaw = arg.length > 0 ? arg : this.uriParam(query, ['index', 'tab', 'n', 'value']);
      const tabNumber = parseInt(tabRaw, 10);
      if (!Number.isFinite(tabNumber) || tabNumber < 1 || tabNumber > this.tabCount) {
        this.showToast('Expected a tab index between 1 and ' + Math.max(1, this.tabCount));
      } else {
        this.runNative(terminal.switchTab(tabNumber - 1));
        this.focusTerminal();
      }
    } else if (command === 'split' || command === 'new-split') {
      let direction = (arg.length > 0 ? arg : this.uriParam(query, ['direction', 'dir'])).toLowerCase();
      if (direction.length === 0) {
        direction = 'right';
      }
      if (direction === 'left' || direction === 'right' || direction === 'up' || direction === 'down') {
        this.executeCommand('new-split-' + direction);
      } else {
        this.showToast('Expected split direction: left, right, up, or down');
      }
    } else if (command === 'split-left' || command === 'split-right' || command === 'split-up' || command === 'split-down') {
      this.executeCommand('new-' + command);
    } else if (command === 'goto-split') {
      const target = (arg.length > 0 ? arg : this.uriParam(query, ['direction', 'target', 'dir'])).toLowerCase();
      if (target === 'previous' || target === 'next' || target === 'left' || target === 'right' ||
        target === 'up' || target === 'down') {
        this.executeCommand('goto-split-' + target);
      } else {
        this.showToast('Expected split target: previous, next, left, right, up, or down');
      }
    } else if (command === 'goto-split-previous' || command === 'goto-split-next' ||
      command === 'goto-split-left' || command === 'goto-split-right' ||
      command === 'goto-split-up' || command === 'goto-split-down') {
      this.executeCommand(command);
    } else if (command === 'resize-split') {
      let direction = (arg.length > 0 ? arg : this.uriParam(query, ['direction', 'dir'])).toLowerCase();
      const amountRaw = this.uriParam(query, ['amount', 'delta', 'value']);
      const amount = parseInt(amountRaw.length > 0 ? amountRaw : '10', 10);
      if ((direction === 'left' || direction === 'right' || direction === 'up' || direction === 'down') &&
        Number.isFinite(amount)) {
        const clamped = Math.max(1, Math.min(100, amount));
        this.runNative(terminal.bindingAction(`resize_split:${direction},${clamped}`));
      } else {
        this.showToast('Expected resize-split/<left|right|up|down>?amount=N');
      }
    } else if (command === 'resize-split-left' || command === 'resize-split-right' ||
      command === 'resize-split-up' || command === 'resize-split-down') {
      this.executeCommand(command);
    } else if (command === 'toggle-split-zoom' || command === 'equalize-splits' ||
      command === 'toggle-quick-terminal' || command === 'quick-terminal' ||
      command === 'toggle-window-decorations' || command === 'toggle-tab-overview' ||
      command === 'tab-overview' || command === 'reset-window-size' ||
      command === 'toggle-background-opacity' ||
      command === 'move-tab-left' || command === 'move-tab-right') {
      const mapped = command === 'quick-terminal' ? 'toggle-quick-terminal' :
        (command === 'tab-overview' ? 'toggle-tab-overview' : command);
      this.executeCommand(mapped);
    } else if (command === 'action' || command === 'binding-action') {
      const action = arg.length > 0 ? arg : this.uriParam(query, ['name', 'action', 'value']);
      if (action.length === 0) {
        this.showToast('Expected a Ghostty action name');
      } else {
        this.runNative(terminal.bindingAction(action));
      }
    } else if (command === 'font-size' || command === 'set-font-size') {
      const sizeRaw = arg.length > 0 ? arg : this.uriParam(query, ['size', 'value', 'points']);
      const size = parseFloat(sizeRaw);
      if (!Number.isFinite(size) || size < 8 || size > 80) {
        this.showToast('Expected a font size between 8 and 80');
      } else {
        this.runNative(terminal.setFontSize(size));
      }
    } else if (command === 'increase-font' || command === 'decrease-font' || command === 'reset-font') {
      this.executeCommand(command);
    } else if (command === 'find' || command === 'start-search' || command === 'search') {
      const needle = arg.length > 0 ? arg : this.uriParam(query, ['query', 'q', 'text', 'needle']);
      if (needle.length > 0) {
        this.runNative(terminal.search(needle));
      } else {
        this.executeCommand('find');
      }
    } else if (command === 'find-next' || command === 'find-previous' || command === 'end-search') {
      if (command === 'end-search') {
        this.closeSearch();
      } else {
        this.executeCommand(command);
      }
    } else if (command === 'copy' || command === 'paste' || command === 'select-all' ||
      command === 'clear-screen' || command === 'reset-terminal' || command === 'toggle-readonly' ||
      command === 'toggle-fullscreen' || command === 'toggle-maximize' || command === 'toggle-ime' ||
      command === 'command-palette' || command === 'inspector' || command === 'prompt-surface-title' ||
      command === 'prompt-tab-title' || command === 'prompt-window-title' ||
      command === 'copy-title' || command === 'about' || command === 'toggle-secure-input' ||
      command === 'toggle-float-on-top' || command === 'config-errors') {
      this.executeCommand(command);
    } else {
      this.showToast('Unknown Ghostty URI: ' + raw);
    }
  }

  private openConfigExternally(): void {
    let path = this.configPath;
    if (!path || path.length === 0) {
      path = terminal.configPath();
      this.configPath = path;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const uri = fileUri.getUriFromPath(path);
      ctx.startAbility({
        action: 'ohos.want.action.viewData',
        uri: uri,
        type: 'text/plain',
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
      }).then(() => {
        this.showToast('Opening configuration in an external app');
      }).catch(() => {
        this.showToast('Unable to open configuration externally: ' + path);
      });
    } catch (error) {
      this.showToast('Unable to open configuration externally: ' + path);
    }
  }

  private openConfigInNewWindow(): void {
    this.openNewWindow(true);
  }

  private saveConfig(): void {
    let path = this.configPath;
    if (!path || path.length === 0) {
      path = terminal.configPath();
    }
    try {
      const file = fs.openSync(path, fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, this.configText);
      fs.closeSync(file);
      terminal.reloadConfig();
      this.configEditorVisible = false;
      this.showToast('Configuration saved and reloaded');
      this.focusTerminal();
    } catch (error) {
      this.showToast('Unable to save configuration: ' + path);
    }
  }

  private recomputeTheme(): void {
    const bg = this.parseHex(this.bgMain);
    const fg = this.parseHex(this.foreground);
    const luma = bg.r * 0.299 + bg.g * 0.587 + bg.b * 0.114;
    if (this.windowTheme === 'light') {
      this.isLight = true;
    } else if (this.windowTheme === 'dark') {
      this.isLight = false;
    } else if (this.windowTheme === 'system') {
      this.isLight = !this.systemDark;
    } else {
      this.isLight = luma > 140;
    }
    const baseChrome = (this.windowTheme === 'ghostty' && this.titlebarBackground.length > 0)
      ? this.parseHex(this.titlebarBackground) : bg;
    this.chromeBg = this.toHex(this.shift(baseChrome, this.isLight ? -14 : 14));
    if (this.windowTheme === 'ghostty' && this.titlebarBackground.length > 0) {
      this.chromeBg = this.toHex(baseChrome);
    }
    this.chromeActive = this.toHex(this.shift(baseChrome, this.isLight ? -30 : 32));
    const uiBg = this.parseHex(this.chromeBg);
    this.overlayBg = this.toHex(this.shift(uiBg, this.isLight ? -10 : 22));
    this.hoverBg = this.toHex(this.shift(uiBg, this.isLight ? -24 : 38));
    this.edgeColor = this.toHex(this.blend(fg, uiBg, 0.72));
    this.mutedColor = this.toHex(this.blend(fg, uiBg, 0.42));
    this.accent = this.isLight ? '#0a66d8' : '#5aa7ff';
    this.chromeForeground = (this.windowTheme === 'ghostty' && this.titlebarForeground.length > 0)
      ? this.titlebarForeground : this.foreground;
  }

  private headerBarVisible(): boolean {
    if (!this.windowChromeVisible || this.isFullscreen) {
      return false;
    }
    return this.gtkTitlebarStyle !== 'tabs';
  }

  private tabBarVisible(): boolean {
    if (!this.windowChromeVisible || this.isFullscreen) {
      return false;
    }
    if (this.gtkTitlebarStyle === 'tabs') {
      return true;
    }
    if (this.tabBarMode === 'never') {
      return false;
    }
    if (this.tabBarMode === 'auto') {
      return this.tabCount > 1;
    }
    return true;
  }

  private parseHex(hex: string): Rgb {
    let s = hex;
    if (s.startsWith('#')) {
      s = s.substring(1);
    }
    if (s.length >= 6) {
      const r = parseInt(s.substring(0, 2), 16);
      const g = parseInt(s.substring(2, 4), 16);
      const b = parseInt(s.substring(4, 6), 16);
      if (!isNaN(r) && !isNaN(g) && !isNaN(b)) {
        return { r: r, g: g, b: b };
      }
    }
    return { r: 40, g: 44, b: 52 };
  }

  private shift(c: Rgb, delta: number): Rgb {
    const r = Math.max(0, Math.min(255, c.r + delta));
    const g = Math.max(0, Math.min(255, c.g + delta));
    const b = Math.max(0, Math.min(255, c.b + delta));
    return { r: r, g: g, b: b };
  }

  private blend(a: Rgb, b: Rgb, amount: number): Rgb {
    const inv = 1.0 - amount;
    return {
      r: Math.round(a.r * inv + b.r * amount),
      g: Math.round(a.g * inv + b.g * amount),
      b: Math.round(a.b * inv + b.b * amount)
    };
  }

  private toHex(c: Rgb): string {
    const r = Math.max(0, Math.min(255, Math.round(c.r))).toString(16).padStart(2, '0');
    const g = Math.max(0, Math.min(255, Math.round(c.g))).toString(16).padStart(2, '0');
    const b = Math.max(0, Math.min(255, Math.round(c.b))).toString(16).padStart(2, '0');
    return `#${r}${g}${b}`;
  }

  private showToast(message: string): void {
    if (!message) {
      return;
    }
    this.toastText = message;
    this.toastVisible = true;
    if (this.toastTimer >= 0) {
      clearTimeout(this.toastTimer);
    }
    this.toastTimer = setTimeout(() => {
      this.toastVisible = false;
      this.toastTimer = -1;
    }, 3200);
  }

  private publishSystemNotification(title: string, body: string): void {
    const id = this.notificationId++;
    const content: notificationManager.NotificationContent = {
      notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
      normal: {
        title: title.length > 0 ? title : 'Ghostty',
        text: body.length > 0 ? body : ' '
      }
    };
    const publish = (agent?: WantAgent): void => {
      try {
        const request: notificationManager.NotificationRequest = {
          id: id,
          content: content,
          tapDismissed: true
        };
        if (agent) {
          request.wantAgent = agent;
        }
        notificationManager.publish(request).catch(() => {
        });
      } catch (error) {
      }
    };
    try {
      wantAgent.getWantAgent({
        wants: [{
          bundleName: 'com.social4hyq.ghostty',
          abilityName: 'EntryAbility',
          uri: 'ghostty://focus'
        }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      }).then((agent: WantAgent) => {
        publish(agent);
      }).catch(() => {
        publish();
      });
    } catch (error) {
      publish();
    }
  }

  private triggerBellFlash(): void {
    this.bellFlash = true;
    if (this.bellTimer >= 0) {
      clearTimeout(this.bellTimer);
    }
    this.bellTimer = setTimeout(() => {
      this.bellFlash = false;
      this.bellTimer = -1;
    }, 180);
  }

  private showNotification(title: string, body: string): void {
    this.notificationTitle = title;
    this.notificationBody = body;
    this.notificationVisible = true;
    this.publishSystemNotification(title, body);
    if (this.notificationTimer >= 0) {
      clearTimeout(this.notificationTimer);
    }
    this.notificationTimer = setTimeout(() => {
      this.notificationVisible = false;
      this.notificationTimer = -1;
    }, 4500);
  }

  private focusTerminal(): void {
    focusControl.requestFocus('terminalFocus');
  }

  private focusSearchInput(): void {
    focusControl.requestFocus('searchInput');
  }

  private updateImePoint(): void {
    try {
      const raw = terminal.imePoint();
      if (!raw || raw === '{}') {
        return;
      }
      const pt = JSON.parse(raw) as ImePoint;
      const nx = Number(pt.x ?? 0);
      const ny = Number(pt.y ?? 0);
      const nw = Number(pt.width ?? 0);
      const nh = Number(pt.height ?? 0);
      if (nx !== this.imeX) this.imeX = nx;
      if (ny !== this.imeY) this.imeY = ny;
      if (nw !== this.imeW) this.imeW = nw;
      if (nh !== this.imeH) this.imeH = nh;
    } catch (error) {
    }
  }

  private toggleImeMode(): void {
    this.imeMode = !this.imeMode;
    if (this.imeMode) {
      this.updateImePoint();
      setTimeout(() => {
        this.updateImePoint();
        focusControl.requestFocus('imeInput');
      }, 40);
    } else {
      terminal.preedit('');
      this.imeText = '';
      this.focusTerminal();
    }
  }

  private toggleFullscreen(): void {
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.isFullscreen = !this.isFullscreen;
      win.setWindowLayoutFullScreen(this.isFullscreen).catch(() => {
        this.showToast('Unable to toggle fullscreen');
      });
      try {
        win.setWindowDecorVisible(false);
      } catch (error) {
      }
      this.hideSystemWindowDecorations();
    }).catch(() => {
      this.showToast('Unable to access the window');
    });
  }

  private applyWindowButtonsVisible(visible: boolean): void {
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        try {
          win.setWindowTitleButtonVisible(visible, visible, visible);
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private applyWindowDecorations(visible: boolean): void {
    this.windowChromeVisible = visible;
    this.hideSystemWindowDecorations();
  }

  private minimizeWindow(): void {
    if (this.isFullscreen) {
      return;
    }
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        win.minimize().catch(() => {});
      }).catch(() => {});
    } catch (error) {
    }
  }

  private bindStepResizeWindow(): void {
    if (this.stepWindowBound) {
      return;
    }
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        if (this.stepWindowBound || this.windowSlot.length > 0) {
          return;
        }
        try {
          this.stepWindow = win;
          win.on('windowSizeChange', this.windowSizeListener);
          this.stepWindowBound = true;
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private applyWindowStepResize(): void {
    this.stepResizeTimer = -1;
    if (!this.windowStepResize || this.stepResizing || this.isFullscreen || this.isMaximized) {
      return;
    }
    const win = this.stepWindow;
    const cellW = this.stepCellWidth;
    const cellH = this.stepCellHeight;
    if (!win || cellW <= 0 || cellH <= 0) {
      return;
    }
    try {
      const rect = win.getWindowProperties().windowRect;
      if (!rect || rect.width < 400 || rect.height < 300) {
        return;
      }
      const width = Math.round(rect.width);
      const height = Math.round(rect.height);
      const extraW = Math.max(0, width - Math.round(this.stepSurfaceWidth));
      const extraH = Math.max(0, height - Math.round(this.stepSurfaceHeight));
      const cols = Math.max(10, Math.round((width - extraW) / cellW));
      const rows = Math.max(4, Math.round((height - extraH) / cellH));
      const targetW = Math.round(cols * cellW + extraW);
      const targetH = Math.round(rows * cellH + extraH);
      if (Math.abs(targetW - width) < 1 && Math.abs(targetH - height) < 1) {
        return;
      }
      this.stepResizing = true;
      win.resize(targetW, targetH).then(() => {
        setTimeout(() => {
          this.stepResizing = false;
        }, 100);
      }).catch(() => {
        this.stepResizing = false;
      });
    } catch (error) {
      this.stepResizing = false;
    }
  }

  private updateBackgroundOpacityView(force: boolean = false): void {
    const transparent = this.backgroundOpacity < 0.999 && !this.backgroundOpacityForcedOpaque;
    if (force || transparent !== this.transparentBackground) {
      this.transparentBackground = transparent;
      this.applyWindowTransparency(transparent);
    }
  }

  private applyWindowTopmost(enabled: boolean): void {
    this.appliedFloatOnTop = enabled;
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        try {
          win.setWindowTopmost(enabled).catch(() => {});
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private applyWindowShadow(enabled: boolean): void {
    this.appliedWindowShadow = enabled;
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        try {
          win.setWindowShadowEnabled(enabled).catch(() => {});
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private applyWindowTransparency(transparent: boolean): void {
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        try {
          win.setWindowBackgroundColor(transparent ? '#00000000' : this.chromeBg);
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private applyWindowColorspace(): void {
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        try {
          const space = this.windowColorspace === 'display-p3'
            ? window.ColorSpace.WIDE_GAMUT : window.ColorSpace.DEFAULT;
          win.setWindowColorSpace(space).catch(() => {});
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private applySecureInput(enabled: boolean): void {
    this.secureInputEnabled = enabled;
    this.appliedSecureInput = enabled;
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        try {
          win.setWindowPrivacyMode(enabled).catch(() => {});
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private refreshInspectorText(): void {
    try {
      const st = JSON.parse(terminal.state()) as GhosttyState;
      const fontPoints = ((st.fontPoints ?? 1600) / 100).toFixed(1);
      const lines: string[] = [
        `Window: ${st.windowTitle || 'Ghostty'}`,
        `Surface: ${st.paneTitle || 'Shell'}`,
        `Working directory: ${st.pwd || '(unknown)'}`,
        `Tabs: ${st.tabCount} · Panes: ${st.paneCount} · Active tab: ${st.activeTab + 1}`,
        `Grid: ${st.cells.columns} × ${st.cells.rows} cells (${st.cells.width}×${st.cells.height}px)`,
        `Cell size: ${st.cells.cellWidth}×${st.cells.cellHeight}px`,
        `Theme: ${this.windowTheme} · Colorspace: ${this.windowColorspace}`,
        `Background: ${st.background} · Foreground: ${st.foreground}`,
        `Font size: ${fontPoints} pt`,
        `Window slot: ${this.windowSlot.length > 0 ? this.windowSlot : 'main'}`,
        `Tab bar: ${this.tabBarMode} · Quick Terminal autohide: ${this.quickTerminalAutohide ? 'on' : 'off'}`,
        `Secure input: ${this.secureInputEnabled ? 'on' : 'off'}`,
        `Title font: ${st.windowTitleFontFamily || 'system'} · Focus follows mouse: ${st.focusFollowsMouse === true ? 'on' : 'off'}`,
        `Command finish: ${st.notifyOnCommandFinish || 'never'} · bell ${st.notifyOnCommandFinishBell === true ? 'on' : 'off'} · notify ${st.notifyOnCommandFinishNotify === true ? 'on' : 'off'} · after ${st.notifyOnCommandFinishAfterMs ?? 5000}ms`,
        `Initial window: ${st.initialWindow === false ? 'off' : 'on'} · Quit after last closed: ${st.quitAfterLastWindowClosed === true ? 'on' : 'off'}`,
        `Quick screen: ${st.quickTerminalScreen || 'main'} · Global hotkeys: ${this.globalHotkeyBindingCount}`,
        `Proxy icon: ${st.macosTitlebarProxyIcon || 'visible'} · Auto secure input: ${st.macosAutoSecureInput === false ? 'off' : 'on'}`,
        `Window shadow: ${this.macosWindowShadow ? 'on' : 'off'} · Vsync: ${st.windowVsync === false ? 'off' : 'on'} · Non-native fullscreen: ${st.macosNonNativeFullscreen || 'false'}`,
        `Float on top: ${this.floatOnTop ? 'on' : 'off'}`,
        `Option as alt: ${st.macosOptionAsAlt || 'auto'} · Quick space: ${st.quickTerminalSpaceBehavior || 'move'}`,
        `Undo: ${st.undoAvailable === true ? 'available' : 'none'} · Redo: ${st.redoAvailable === true ? 'available' : 'none'}`,
        `Renderer: single-pane EGL direct when available; multi-pane CPU compositor fallback`,
        `Config errors: ${st.configErrorCount ?? 0} · Config: ${st.configPath || this.configPath}`
      ];
      this.inspectorText = lines.join('\n');
    } catch (error) {
      this.inspectorText = 'Unable to read terminal state';
    }
  }

  private openInspector(): void {
    this.menuVisible = false;
    this.paletteVisible = false;
    this.contextMenuVisible = false;
    this.refreshInspectorText();
    this.inspectorVisible = true;
  }

  private closeInspector(): void {
    this.inspectorVisible = false;
    this.focusTerminal();
  }

  private handleInspectorAction(action: number): void {
    if (action === 1) {
      this.openInspector();
    } else if (action === 2) {
      this.closeInspector();
    } else if (this.inspectorVisible) {
      this.closeInspector();
    } else {
      this.openInspector();
    }
  }

  private presentWindow(): void {
    this.focusTerminal();
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        try {
          win.showWindow().catch(() => {});
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private toggleWindowDecorations(): void {
    this.windowChromeVisible = !this.windowChromeVisible;
    this.lastWindowDecorationsConfig = this.windowChromeVisible;
    this.hideSystemWindowDecorations();
  }

  private hideSystemWindowDecorations(): void {
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        try {
          win.setWindowDecorVisible(false);
        } catch (error) {
        }
        try {
          win.setWindowTitleButtonVisible(false, false, false);
        } catch (error) {
        }
        try {
          win.setResizeByDragEnabled(true).catch(() => {});
        } catch (error) {
        }
      }).catch(() => {});
    } catch (error) {
    }
  }

  private startWindowMove(): void {
    try {
      window.getLastWindow(getContext(this)).then((win: window.Window) => {
        win.startMoving().catch(() => {});
      }).catch(() => {});
    } catch (error) {
    }
  }

  private handleTitlebarMouse(event: MouseEvent): void {
    if (event.button !== MouseButton.Left || event.action !== MouseAction.Press) {
      return;
    }
    const now = Date.now();
    if (now - this.lastTitlebarClickMs < 320 &&
      Math.abs(event.windowX - this.lastTitlebarClickX) < 8 &&
      Math.abs(event.windowY - this.lastTitlebarClickY) < 8) {
      this.lastTitlebarClickMs = 0;
      this.toggleMaximize();
      return;
    }
    this.lastTitlebarClickMs = now;
    this.lastTitlebarClickX = event.windowX;
    this.lastTitlebarClickY = event.windowY;
    this.startWindowMove();
  }

  private handleTitlebarTouch(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.startWindowMove();
    }
  }

  private closeWindowFromChrome(): void {
    this.executeCommand('close-window');
  }

  private toggleMaximize(): void {
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      if (this.isMaximized) {
        this.isMaximized = false;
        win.recover().catch(() => {});
      } else {
        this.isMaximized = true;
        win.maximize().catch(() => {});
      }
    }).catch(() => {});
  }

  private urlAuthority(url: string): string {
    const lower = url.toLowerCase();
    if (lower.startsWith('mailto:')) {
      const address = lower.substring(7).split('?')[0].split(',')[0];
      const at = address.lastIndexOf('@');
      return at >= 0 ? address.substring(at + 1) : address;
    }
    const sep = lower.indexOf('://');
    if (sep < 0) {
      return '';
    }
    const rest = lower.substring(sep + 3);
    let end = rest.length;
    const slash = rest.indexOf('/');
    const query = rest.indexOf('?');
    const hash = rest.indexOf('#');
    if (slash >= 0 && slash < end) end = slash;
    if (query >= 0 && query < end) end = query;
    if (hash >= 0 && hash < end) end = hash;
    let authority = rest.substring(0, end);
    const at = authority.lastIndexOf('@');
    if (at >= 0) {
      authority = authority.substring(at + 1);
    }
    return authority;
  }

  private urlTrustKey(url: string): string {
    const lower = url.toLowerCase();
    const auth = this.urlAuthority(url);
    if (auth.length === 0) {
      return '';
    }
    if (lower.startsWith('mailto:')) {
      return 'mailto:' + auth;
    }
    const sep = lower.indexOf('://');
    return sep > 0 ? lower.substring(0, sep) + '://' + auth : auth;
  }

  private hasControlCharacters(text: string): boolean {
    for (let i = 0; i < text.length; i++) {
      const code = text.charCodeAt(i);
      if (code < 32 || code === 127) {
        return true;
      }
    }
    return false;
  }

  private launchExternalUrl(url: string): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.openLink(url).catch(() => {
      this.showToast('Unable to open URL: ' + url);
    });
  }

  private openUrl(rawUrl: string, kind: string): void {
    const url = rawUrl.trim();
    if (url.length === 0) {
      return;
    }
    const lower = url.toLowerCase();
    if (this.hasControlCharacters(url) || /\s/.test(url)) {
      this.showToast('Blocked unsafe link: ' + url);
      return;
    }
    if (lower.startsWith('file:') || lower.startsWith('/') || lower.startsWith('./') || lower.startsWith('../')) {
      this.showToast('Local file links are not opened automatically: ' + url);
      return;
    }
    const isHttp = lower.startsWith('http://') || lower.startsWith('https://');
    const isMailto = lower.startsWith('mailto:');
    if (!isHttp && !isMailto) {
      if (lower.indexOf(':') < 0 && (kind === 'unknown' || kind === 'text' || kind === 'html')) {
        this.showToast(url);
      } else {
        this.showToast('Blocked unsafe link: ' + url);
      }
      return;
    }
    const authority = this.urlAuthority(url);
    if (authority.length === 0 || authority.startsWith(':')) {
      this.showToast('Blocked malformed link: ' + url);
      return;
    }
    const trustKey = this.urlTrustKey(url);
    if (trustKey.length > 0 && this.trustedUrlOrigins.includes(trustKey)) {
      this.launchExternalUrl(url);
      return;
    }
    this.menuVisible = false;
    this.paletteVisible = false;
    this.contextMenuVisible = false;
    this.urlConfirmUrl = url;
    this.urlConfirmKind = kind;
    this.urlConfirmVisible = true;
  }

  private finishUrlConfirm(allow: boolean): void {
    const url = this.urlConfirmUrl;
    const trustKey = this.urlTrustKey(url);
    this.urlConfirmVisible = false;
    this.urlConfirmUrl = '';
    this.urlConfirmKind = '';
    if (allow && url.length > 0) {
      if (trustKey.length > 0 && !this.trustedUrlOrigins.includes(trustKey)) {
        this.trustedUrlOrigins.push(trustKey);
      }
      this.launchExternalUrl(url);
    }
    this.focusTerminal();
  }

  private tabColorHex(color: string): string {
    switch (color) {
      case 'blue': return '#3b82f6';
      case 'purple': return '#a855f7';
      case 'pink': return '#ec4899';
      case 'red': return '#ef4444';
      case 'orange': return '#f97316';
      case 'yellow': return '#eab308';
      case 'green': return '#22c55e';
      case 'teal': return '#14b8a6';
      case 'graphite': return '#6b7280';
      default: return this.mutedColor;
    }
  }

  private openTabColorMenu(index: number, x: number = 8, y: number = 44): void {
    if (this.tabCount === 0) {
      this.showToast('No active tab');
      return;
    }
    let target = index;
    if (target < 0 || target >= this.tabCount) {
      target = this.activeTab >= 0 ? this.activeTab : 0;
    }
    this.menuVisible = false;
    this.paletteVisible = false;
    this.contextMenuVisible = false;
    this.tabColorMenuIndex = target;
    this.tabColorMenuX = Math.max(8, Math.min(Math.max(8, this.termWidth - 238), x));
    this.tabColorMenuY = Math.max(40, Math.min(Math.max(40, this.termHeight - 150), y));
    this.tabColorMenuVisible = true;
  }

  private closeTabColorMenu(): void {
    this.tabColorMenuVisible = false;
    this.tabColorMenuIndex = -1;
  }

  private applyTabColor(index: number, color: string): void {
    const error = terminal.setTabColor(index, color);
    if (error.length > 0) {
      this.showToast(error);
    }
    this.closeTabColorMenu();
    this.refreshState();
  }

  private copyTextToClipboard(text: string, toast: string): void {
    if (!text) {
      return;
    }
    try {
      const error = terminal.copyText(text);
      this.showToast(error.length > 0 ? error : toast);
    } catch (error) {
      this.showToast('Unable to copy text');
    }
  }

  private exportTerminalIo(sourcePath: string, suggestedName: string): void {
    if (!sourcePath) {
      this.showToast('Nothing to export');
      return;
    }
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [suggestedName.length > 0 ? suggestedName : 'ghostty-terminal-io.txt'];
      const documentPicker = new picker.DocumentViewPicker(getContext(this) as common.UIAbilityContext);
      documentPicker.save(options).then((uris: string[]) => {
        if (!uris || uris.length === 0) {
          return;
        }
        try {
          const src = fs.openSync(sourcePath, fs.OpenMode.READ_ONLY);
          const dst = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
          fs.copyFileSync(src.fd, dst.fd);
          fs.closeSync(src);
          fs.closeSync(dst);
          this.showToast('Terminal I/O exported');
        } catch (error) {
          this.showToast('Unable to save terminal I/O');
        }
        try {
          fs.unlinkSync(sourcePath);
        } catch (error) {
        }
      }).catch(() => {
        this.showToast('Unable to open save dialog');
      });
    } catch (error) {
      this.showToast('Unable to open save dialog');
    }
  }

  private keyCodeForName(name: string): number {
    const key = name.toLowerCase();
    if (key.length === 1 && key >= 'a' && key <= 'z') {
      return KeyCode.KEYCODE_A + (key.charCodeAt(0) - 'a'.charCodeAt(0));
    }
    if (key.length === 1 && key >= '0' && key <= '9') {
      return KeyCode.KEYCODE_0 + (key.charCodeAt(0) - '0'.charCodeAt(0));
    }
    if (key.startsWith('f') && key.length >= 2) {
      const n = parseInt(key.substring(1), 10);
      if (Number.isFinite(n) && n >= 1 && n <= 12) {
        return KeyCode.KEYCODE_F1 + (n - 1);
      }
    }
    switch (key) {
      case 'backquote':
      case 'grave':
      case 'grave_accent':
        return KeyCode.KEYCODE_GRAVE;
      case 'minus': return KeyCode.KEYCODE_MINUS;
      case 'equal': return KeyCode.KEYCODE_EQUALS;
      case 'comma': return KeyCode.KEYCODE_COMMA;
      case 'period': return KeyCode.KEYCODE_PERIOD;
      case 'slash': return KeyCode.KEYCODE_SLASH;
      case 'backslash': return KeyCode.KEYCODE_BACKSLASH;
      case 'semicolon': return KeyCode.KEYCODE_SEMICOLON;
      case 'apostrophe': return KeyCode.KEYCODE_APOSTROPHE;
      case 'left_bracket': return KeyCode.KEYCODE_LEFT_BRACKET;
      case 'right_bracket': return KeyCode.KEYCODE_RIGHT_BRACKET;
      case 'tab': return KeyCode.KEYCODE_TAB;
      case 'space': return KeyCode.KEYCODE_SPACE;
      case 'enter':
      case 'return': return KeyCode.KEYCODE_ENTER;
      case 'escape': return KeyCode.KEYCODE_ESCAPE;
      case 'up': return KeyCode.KEYCODE_DPAD_UP;
      case 'down': return KeyCode.KEYCODE_DPAD_DOWN;
      case 'left': return KeyCode.KEYCODE_DPAD_LEFT;
      case 'right': return KeyCode.KEYCODE_DPAD_RIGHT;
      case 'home': return KeyCode.KEYCODE_MOVE_HOME;
      case 'end': return KeyCode.KEYCODE_MOVE_END;
      case 'pageup':
      case 'page_up': return KeyCode.KEYCODE_PAGE_UP;
      case 'pagedown':
      case 'page_down': return KeyCode.KEYCODE_PAGE_DOWN;
      default: return 0;
    }
  }

  private focusGhosttyMainWindow(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      ctx.startAbility({
        bundleName: 'com.social4hyq.ghostty',
        moduleName: 'entry',
        abilityName: 'EntryAbility',
        uri: 'ghostty://focus'
      }).catch(() => {});
    } catch (error) {
    }
  }

  private handleGlobalHotkeyAction(action: string): void {
    const normalized = action.trim();
    const baseAction = normalized.split(':')[0];
    if (baseAction === 'toggle_quick_terminal') {
      this.runNative(terminal.toggleQuickTerminal());
      this.focusTerminal();
      this.focusGhosttyMainWindow();
    } else if (baseAction === 'new_window') {
      this.openNewWindow(false);
      this.focusGhosttyMainWindow();
    } else if (baseAction === 'new_tab') {
      this.runNative(terminal.newTab());
      this.focusTerminal();
      this.focusGhosttyMainWindow();
    } else if (baseAction === 'toggle_fullscreen') {
      this.toggleFullscreen();
      this.focusGhosttyMainWindow();
    } else if (baseAction === 'toggle_maximize') {
      this.toggleMaximize();
      this.focusGhosttyMainWindow();
    } else if (baseAction === 'toggle_window_decorations') {
      this.toggleWindowDecorations();
      this.focusGhosttyMainWindow();
    } else if (baseAction === 'reload_config') {
      this.runNative(terminal.reloadConfig());
      this.focusGhosttyMainWindow();
    } else {
      this.runNative(terminal.bindingAction(normalized));
      this.focusGhosttyMainWindow();
    }
  }

  private parseGlobalHotkeys(): GlobalHotkeyConfig[] {
    const result: GlobalHotkeyConfig[] = [];
    const seen: string[] = [];
    let lastGlobalIndex = -1;
    let raw = '';
    try {
      const path = terminal.configPath();
      if (path && path.length > 0) {
        raw = fs.readTextSync(path);
      }
    } catch (error) {
      raw = '';
    }
    if (raw && raw.length > 0) {
      const lines = raw.split('\n');
      for (let i = 0; i < lines.length; i++) {
        const line = lines[i].trim();
        if (!line.startsWith('keybind') || line.startsWith('#')) {
          continue;
        }
        const firstEq = line.indexOf('=');
        if (firstEq < 0) {
          continue;
        }
        const keyName = line.substring(0, firstEq).trim();
        if (keyName !== 'keybind') {
          continue;
        }
        const value = line.substring(firstEq + 1).trim();
        if (value === 'clear') {
          result.length = 0;
          seen.length = 0;
          lastGlobalIndex = -1;
          continue;
        }
        if (value.startsWith('chain=')) {
          const chained = value.substring(6).trim();
          if (chained.length > 0 && lastGlobalIndex >= 0 && lastGlobalIndex < result.length) {
            result[lastGlobalIndex].actions.push(chained);
          }
          continue;
        }
        const valueEq = value.indexOf('=');
        if (valueEq < 0) {
          continue;
        }
        const action = value.substring(valueEq + 1).trim();
        if (action.length === 0) {
          continue;
        }
        let trigger = value.substring(0, valueEq).trim();
        let sawGlobal = false;
        let prefixGuard = 0;
        while (prefixGuard < 8) {
          prefixGuard++;
          const colon = trigger.indexOf(':');
          if (colon <= 0) {
            break;
          }
          const prefix = trigger.substring(0, colon).trim().toLowerCase();
          if (prefix === 'global') {
            sawGlobal = true;
            trigger = trigger.substring(colon + 1).trim();
            continue;
          }
          if (prefix === 'all' || prefix === 'unconsumed' || prefix === 'performable') {
            trigger = trigger.substring(colon + 1).trim();
            continue;
          }
          break;
        }
        if (!sawGlobal || trigger.length === 0 || trigger.includes('>')) {
          continue;
        }
        const parts = trigger.split('+');
        if (parts.length < 2) {
          continue;
        }
        const keyCode = this.keyCodeForName(parts[parts.length - 1]);
        if (keyCode <= 0) {
          continue;
        }
        const preKeys: number[] = [];
        for (let j = 0; j < parts.length - 1; j++) {
          const mod = parts[j].trim().toLowerCase();
          let code = 0;
          if (mod === 'ctrl' || mod === 'control') code = KeyCode.KEYCODE_CTRL_LEFT;
          else if (mod === 'alt' || mod === 'opt' || mod === 'option') code = KeyCode.KEYCODE_ALT_LEFT;
          else if (mod === 'shift') code = KeyCode.KEYCODE_SHIFT_LEFT;
          else if (mod === 'cmd' || mod === 'command' || mod === 'super' || mod === 'meta') code = KeyCode.KEYCODE_META_LEFT;
          if (code > 0 && !preKeys.includes(code)) {
            preKeys.push(code);
          }
        }
        if (preKeys.length === 0 || preKeys.length > 4) {
          continue;
        }
        const signature = keyCode + ':' + preKeys.slice().sort((a: number, b: number) => a - b).join(',');
        const options: inputConsumer.HotkeyOptions = {
          preKeys: preKeys,
          finalKey: keyCode,
          isRepeat: false
        };
        if (action === 'unbind') {
          const existing = seen.indexOf(signature);
          if (existing >= 0) {
            result.splice(existing, 1);
            seen.splice(existing, 1);
            if (lastGlobalIndex >= result.length) {
              lastGlobalIndex = result.length - 1;
            }
          }
          continue;
        }
        const existingIndex = seen.indexOf(signature);
        if (existingIndex >= 0) {
          result[existingIndex].options = options;
          result[existingIndex].actions = [action];
          lastGlobalIndex = existingIndex;
        } else {
          seen.push(signature);
          result.push({ options: options, actions: [action] });
          lastGlobalIndex = result.length - 1;
        }
      }
    }
    let hasQuick = false;
    for (let i = 0; i < result.length; i++) {
      if (result[i].actions.includes('toggle_quick_terminal')) {
        hasQuick = true;
      }
    }
    if (!hasQuick) {
      result.push({
        options: {
          preKeys: [KeyCode.KEYCODE_CTRL_LEFT, KeyCode.KEYCODE_ALT_LEFT],
          finalKey: KeyCode.KEYCODE_GRAVE,
          isRepeat: false
        },
        actions: ['toggle_quick_terminal']
      });
    }
    return result;
  }

  private reloadQuickTerminalHotkey(): void {
    this.unregisterQuickTerminalHotkey();
    const configs = this.parseGlobalHotkeys();
    for (let i = 0; i < configs.length; i++) {
      const config = configs[i];
      const actions = config.actions.slice();
      const callback = (_options: inputConsumer.HotkeyOptions): void => {
        for (let j = 0; j < actions.length; j++) {
          this.handleGlobalHotkeyAction(actions[j]);
        }
      };
      this.globalHotkeyBindings.push({
        options: config.options,
        actions: actions,
        callback: callback
      });
      try {
        inputConsumer.on('hotkeyChange', config.options, callback);
      } catch (error) {
      }
    }
    this.globalHotkeyBindingCount = this.globalHotkeyBindings.length;
  }

  private unregisterQuickTerminalHotkey(): void {
    for (let i = 0; i < this.globalHotkeyBindings.length; i++) {
      const binding = this.globalHotkeyBindings[i];
      try {
        inputConsumer.off('hotkeyChange', binding.options, binding.callback);
      } catch (error) {
      }
    }
    this.globalHotkeyBindings = [];
    this.globalHotkeyBindingCount = 0;
  }

  private launchWindowAbility(abilityName: string, openConfig: boolean = false): void {
    try {
      const inherited: InheritedWindowState = {
        cwd: this.pwd,
        fontPoints: this.fontPoints,
        openConfig: openConfig
      };
      this.writeTextResource(this.inheritedWindowStatePath(), JSON.stringify(inherited));
      const ctx = getContext(this) as common.UIAbilityContext;
      ctx.startAbility({
        bundleName: 'com.social4hyq.ghostty',
        moduleName: 'entry',
        abilityName: abilityName
      }).catch(() => {
        this.showToast('Unable to open a new window');
      });
    } catch (error) {
      this.showToast('Unable to open a new window');
    }
  }

  private openNewWindow(openConfig: boolean = false): void {
    try {
      const abilityName = terminal.nextWindowSlot();
      if (!abilityName || abilityName.length === 0) {
        this.showToast('Maximum of 4 additional Ghostty windows are open');
        return;
      }
      this.launchWindowAbility(abilityName, openConfig);
    } catch (error) {
      this.showToast('Unable to open a new window');
    }
  }

  private gotoNextWindow(): void {
    try {
      const abilityName = terminal.nextWindowAbility();
      if (!abilityName || abilityName.length === 0) {
        return;
      }
      const ctx = getContext(this) as common.UIAbilityContext;
      ctx.startAbility({
        bundleName: 'com.social4hyq.ghostty',
        moduleName: 'entry',
        abilityName: abilityName
      }).catch(() => {
        this.showToast('Unable to focus window');
      });
    } catch (error) {
    }
  }

  private moveTabToNewWindow(): void {
    try {
      const abilityName = terminal.nextWindowSlot();
      if (!abilityName || abilityName.length === 0) {
        this.showToast('Maximum of 4 additional Ghostty windows are open');
        return;
      }
      const result = terminal.moveActiveTabToNewWindow(abilityName);
      if (result.length > 0) {
        this.showToast(result);
        return;
      }
      this.launchWindowAbility(abilityName, false);
      this.refreshState();
    } catch (error) {
      this.showToast('Unable to move tab to a new window');
    }
  }

  private quitApp(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.terminateSelf().catch(() => {});
  }

  private openContextMenu(x: number, y: number): void {
    this.menuVisible = false;
    this.paletteVisible = false;
    const maxX = Math.max(8, this.termWidth - 230);
    const maxY = Math.max(8, this.termHeight - 340);
    this.contextX = Math.max(8, Math.min(maxX, x));
    this.contextY = Math.max(8, Math.min(maxY, y));
    this.contextMenuVisible = true;
  }

  private closeContextMenu(): void {
    this.contextMenuVisible = false;
  }

  private menuKey(action: string, fallback: string): string {
    try {
      const label = terminal.bindingLabel(action);
      if (label.length > 0) {
        return label;
      }
    } catch (error) {
    }
    if (fallback.length === 0 && action === 'toggle_quick_terminal') {
      return 'Ctrl+Alt+`';
    }
    return fallback;
  }

  private openPalette(): void {
    this.menuVisible = false;
    this.contextMenuVisible = false;
    this.paletteVisible = true;
    this.paletteQuery = '';
    this.paletteIndex = 0;
    setTimeout(() => focusControl.requestFocus('paletteInput'), 50);
  }

  private closePalette(): void {
    this.paletteVisible = false;
    this.paletteQuery = '';
    this.paletteIndex = 0;
    this.focusTerminal();
  }

  private closeMenu(): void {
    this.menuVisible = false;
    this.menuSubmenu = '';
    this.hoveredMenuItem = '';
    this.focusTerminal();
  }

  private openLinuxMenu(category: string): void {
    const same = this.menuVisible && this.menuCategory === category;
    this.menuVisible = !same;
    this.menuCategory = category;
    this.menuSubmenu = '';
    this.hoveredMenuItem = '';
    this.paletteVisible = false;
    this.contextMenuVisible = false;
  }

  private toggleMenuSubmenu(submenuId: string): void {
    this.menuSubmenu = this.menuSubmenu === submenuId ? '' : submenuId;
  }

  private menuDropdownWidth(): number {
    return this.menuCategory === 'split' ? 210 : 300;
  }

  private menuDropdownX(): number {
    const width = this.menuDropdownWidth();
    if (this.menuCategory === 'split') {
      return 8;
    }
    return Math.max(8, this.termWidth - width - 8);
  }

  private submenuX(width: number): number {
    const mainX = this.menuDropdownX();
    return Math.max(8, mainX - width + 4);
  }

  private chromeTopOffset(): number {
    let height = 0;
    if (this.headerBarVisible()) height += 38;
    if (this.tabBarVisible()) height += 38;
    return height;
  }

  private initCommands(): void {
    this.commands = [
      { id: 'new-tab', category: 'File', title: 'New Tab', detail: 'Open a new terminal tab', shortcut: 'Ctrl+Shift+T  ⌘T' },
      { id: 'new-window', category: 'File', title: 'New Window', detail: 'Open a new terminal window', shortcut: 'Ctrl+Shift+N  ⌘N' },
      { id: 'close-pane', category: 'File', title: 'Close Terminal Pane', detail: 'Close the focused split or terminal', shortcut: 'Ctrl+Shift+W  ⌘W' },
      { id: 'close-tab', category: 'File', title: 'Close Tab', detail: 'Close the current tab and its splits', shortcut: '⌘⌥W' },
      { id: 'close-window', category: 'File', title: 'Close Window', detail: 'Close all tabs and quit', shortcut: '⌘⇧W' },
      { id: 'undo', category: 'Edit', title: 'Undo', detail: 'Undo the last undoable terminal action', shortcut: '⌘Z' },
      { id: 'redo', category: 'Edit', title: 'Redo', detail: 'Redo the last undone terminal action', shortcut: '⇧⌘Z' },
      { id: 'minimize-window', category: 'Window', title: 'Minimize', detail: 'Minimize the current window', shortcut: '⌘M' },
      { id: 'quit', category: 'Ghostty', title: 'Quit Ghostty', detail: 'Quit Ghostty', shortcut: '⌘Q' },
      { id: 'open-help', category: 'Help', title: 'Ghostty Help', detail: 'Open the Ghostty documentation', shortcut: '' },
      { id: 'close-all-windows', category: 'File', title: 'Close All Windows', detail: 'Close every Ghostty window', shortcut: '' },
      { id: 'paste-selection', category: 'Edit', title: 'Paste Selection', detail: 'Paste the selection clipboard', shortcut: '' },
      { id: 'scroll-to-selection', category: 'Edit', title: 'Jump to Selection', detail: 'Scroll to the current selection', shortcut: '' },
      { id: 'show-hide-terminals', category: 'Window', title: 'Show/Hide All Terminals', detail: 'Toggle visibility of all terminal windows', shortcut: '' },
      { id: 'bring-all-to-front', category: 'Window', title: 'Bring All to Front', detail: 'Bring Ghostty windows to the front', shortcut: '' },
      { id: 'hide-ghostty', category: 'Ghostty', title: 'Hide Ghostty', detail: 'Minimize the current Ghostty window', shortcut: '⌘H' },
      { id: 'check-updates', category: 'Ghostty', title: 'Check for Updates...', detail: 'Check for Ghostty updates', shortcut: '' },
      { id: 'default-terminal', category: 'Ghostty', title: 'Make Ghostty the Default Terminal', detail: 'Set Ghostty as the default terminal', shortcut: '' },
      { id: 'use-as-default-terminal', category: 'Window', title: 'Use as Default', detail: 'Use this window as the default terminal', shortcut: '' },
      { id: 'new-split-right', category: 'Split', title: 'New Split Right', detail: 'Split the focused terminal to the right', shortcut: 'Ctrl+Shift+O  ⌘D' },
      { id: 'new-split-down', category: 'Split', title: 'New Split Down', detail: 'Split the focused terminal downward', shortcut: 'Ctrl+Shift+E  ⌘⇧D' },
      { id: 'new-split-left', category: 'Split', title: 'New Split Left', detail: 'Split the focused terminal to the left', shortcut: '' },
      { id: 'new-split-up', category: 'Split', title: 'New Split Up', detail: 'Split the focused terminal upward', shortcut: '' },
      { id: 'goto-split-previous', category: 'Split', title: 'Focus Previous Split', detail: 'Move focus to the previous split', shortcut: 'Ctrl+Super+[' },
      { id: 'goto-split-next', category: 'Split', title: 'Focus Next Split', detail: 'Move focus to the next split', shortcut: 'Ctrl+Super+]' },
      { id: 'goto-split-left', category: 'Split', title: 'Focus Split Left', detail: 'Move focus to the split on the left', shortcut: 'Ctrl+Alt+←  ⌘⌥←' },
      { id: 'goto-split-right', category: 'Split', title: 'Focus Split Right', detail: 'Move focus to the split on the right', shortcut: 'Ctrl+Alt+→  ⌘⌥→' },
      { id: 'goto-split-up', category: 'Split', title: 'Focus Split Up', detail: 'Move focus to the split above', shortcut: 'Ctrl+Alt+↑  ⌘⌥↑' },
      { id: 'goto-split-down', category: 'Split', title: 'Focus Split Down', detail: 'Move focus to the split below', shortcut: 'Ctrl+Alt+↓  ⌘⌥↓' },
      { id: 'toggle-split-zoom', category: 'Split', title: 'Toggle Split Zoom', detail: 'Zoom the focused split to fill the tab', shortcut: '⌘⏎' },
      { id: 'toggle-quick-terminal', category: 'View', title: 'Toggle Quick Terminal', detail: 'Show or hide the drop-down quick terminal', shortcut: 'Ctrl+Alt+`' },
      { id: 'toggle-window-decorations', category: 'View', title: 'Toggle Window Decorations', detail: 'Show or hide the system window title bar', shortcut: '' },
      { id: 'toggle-tab-overview', category: 'View', title: 'Toggle Tab Overview', detail: 'Show or hide the tab overview', shortcut: '' },
      { id: 'set-tab-color', category: 'Tab', title: 'Tab Color…', detail: 'Choose a color for the current tab', shortcut: '' },
      { id: 'reset-window-size', category: 'View', title: 'Reset Window Size', detail: 'Reset the window to its default size', shortcut: '' },
      { id: 'toggle-background-opacity', category: 'View', title: 'Toggle Background Opacity', detail: 'Toggle the window between transparent and opaque', shortcut: '' },
      { id: 'equalize-splits', category: 'Split', title: 'Equalize Splits', detail: 'Give every split an equal size', shortcut: '⌘⌃=' },
      { id: 'resize-split-left', category: 'Split', title: 'Resize Split Left', detail: 'Move the nearest divider left', shortcut: '⌘⌃←' },
      { id: 'resize-split-right', category: 'Split', title: 'Resize Split Right', detail: 'Move the nearest divider right', shortcut: '⌘⌃→' },
      { id: 'resize-split-up', category: 'Split', title: 'Resize Split Up', detail: 'Move the nearest divider up', shortcut: '⌘⌃↑' },
      { id: 'resize-split-down', category: 'Split', title: 'Resize Split Down', detail: 'Move the nearest divider down', shortcut: '⌘⌃↓' },
      { id: 'next-tab', category: 'Tab', title: 'Next Tab', detail: 'Switch to the next tab', shortcut: 'Ctrl+Tab  Ctrl+Shift+→' },
      { id: 'previous-tab', category: 'Tab', title: 'Previous Tab', detail: 'Switch to the previous tab', shortcut: 'Ctrl+Shift+Tab  Ctrl+Shift+←' },
      { id: 'move-tab-left', category: 'Tab', title: 'Move Tab Left', detail: 'Move the current tab one position left', shortcut: 'Ctrl+Shift+PageUp' },
      { id: 'move-tab-right', category: 'Tab', title: 'Move Tab Right', detail: 'Move the current tab one position right', shortcut: 'Ctrl+Shift+PageDown' },
      { id: 'copy', category: 'Edit', title: 'Copy', detail: 'Copy the selected text to the clipboard', shortcut: 'Ctrl+Shift+C  ⌘C' },
      { id: 'paste', category: 'Edit', title: 'Paste', detail: 'Paste clipboard contents into the terminal', shortcut: 'Ctrl+Shift+V  ⌘V' },
      { id: 'select-all', category: 'Edit', title: 'Select All', detail: 'Select all terminal output', shortcut: 'Ctrl+Shift+A  ⌘A' },
      { id: 'clear-screen', category: 'Edit', title: 'Clear Screen', detail: 'Clear the screen and scrollback', shortcut: '⌘K' },
      { id: 'reset-terminal', category: 'Edit', title: 'Reset Terminal', detail: 'Reset terminal state', shortcut: '' },
      { id: 'toggle-readonly', category: 'Terminal', title: 'Toggle Read-Only', detail: 'Prevent input from being sent to the shell', shortcut: '' },
      { id: 'increase-font', category: 'View', title: 'Increase Font Size', detail: 'Make the terminal font larger', shortcut: 'Ctrl+Shift+=  ⌘=' },
      { id: 'decrease-font', category: 'View', title: 'Decrease Font Size', detail: 'Make the terminal font smaller', shortcut: 'Ctrl+-  ⌘-' },
      { id: 'reset-font', category: 'View', title: 'Reset Font Size', detail: 'Restore the configured font size', shortcut: 'Ctrl+0  ⌘0' },
      { id: 'find', category: 'View', title: 'Find', detail: 'Search the terminal buffer', shortcut: 'Ctrl+Shift+F  ⌘F' },
      { id: 'find-selection', category: 'View', title: 'Find Selection', detail: 'Search for the current selection', shortcut: '⌘E' },
      { id: 'find-next', category: 'View', title: 'Find Next', detail: 'Jump to the next search match', shortcut: '⌘G' },
      { id: 'find-previous', category: 'View', title: 'Find Previous', detail: 'Jump to the previous search match', shortcut: '⌘⇧G' },
      { id: 'find-close', category: 'Find', title: 'Hide Find Bar', detail: 'Close the terminal search bar', shortcut: '' },
      { id: 'command-palette', category: 'View', title: 'Command Palette', detail: 'Search and run Ghostty commands', shortcut: 'Ctrl+Shift+P  ⌘⇧P' },
      { id: 'inspector', category: 'View', title: 'Terminal Inspector', detail: 'Show terminal and renderer diagnostic information', shortcut: '' },
      { id: 'toggle-secure-input', category: 'Terminal', title: 'Secure Keyboard Entry', detail: 'Toggle secure input manually', shortcut: '' },
      { id: 'toggle-float-on-top', category: 'View', title: 'Float on Top', detail: 'Keep the window above other windows', shortcut: '' },
      { id: 'config-errors', category: 'Config', title: 'Configuration Errors', detail: 'Show configuration diagnostics', shortcut: '' },
      { id: 'toggle-fullscreen', category: 'View', title: 'Toggle Fullscreen', detail: 'Enter or leave fullscreen', shortcut: 'Ctrl+Enter  ⌘⇧⏎' },
      { id: 'toggle-maximize', category: 'View', title: 'Toggle Maximize', detail: 'Maximize or restore the window', shortcut: '' },
      { id: 'toggle-ime', category: 'View', title: 'Toggle Input Method', detail: 'Show or hide the IME composition bar', shortcut: '' },
      { id: 'prompt-surface-title', category: 'Terminal', title: 'Prompt Surface Title', detail: 'Rename the focused terminal surface', shortcut: '' },
      { id: 'prompt-tab-title', category: 'Terminal', title: 'Prompt Tab Title', detail: 'Rename the current tab', shortcut: '' },
      { id: 'prompt-window-title', category: 'Terminal', title: 'Prompt Window Title', detail: 'Rename the current window', shortcut: '' },
      { id: 'copy-title', category: 'Terminal', title: 'Copy Title to Clipboard', detail: 'Copy the current terminal title', shortcut: '' },
      { id: 'open-config', category: 'Config', title: 'Open Configuration', detail: 'Edit the Ghostty configuration file', shortcut: '⌘,' },
      { id: 'reload-config', category: 'Config', title: 'Reload Configuration', detail: 'Reload the Ghostty configuration file', shortcut: '⌘⇧,' },
      { id: 'about', category: 'Help', title: 'About Ghostty', detail: 'Ghostty 1.4.0 · libghostty core', shortcut: '' }
    ];
  }

  private loadCoreCommands(): void {
    try {
      const raw = terminal.paletteCommands();
      const items = JSON.parse(raw) as CoreCommand[];
      const list: PaletteCommand[] = [];
      for (let i = 0; i < items.length; i++) {
        const item = items[i];
        if (!item.title || !item.action) {
          continue;
        }
        list.push({
          id: `core-${i}`,
          category: 'Ghostty',
          title: item.title,
          detail: item.description ?? '',
          shortcut: '',
          action: item.action,
          actionKey: item.actionKey ?? ''
        });
      }
      this.coreCommands = list;
      this.coreCommandsLoaded = true;
    } catch (error) {
      this.coreCommandsLoaded = false;
    }
  }

  private staticActionKey(id: string): string {
    if (id === 'new-tab') return 'new_tab';
    if (id === 'new-window') return 'new_window';
    if (id === 'close-pane') return 'close_surface';
    if (id === 'close-tab') return 'close_tab';
    if (id === 'close-window') return 'close_window';
    if (id === 'new-split-right' || id === 'new-split-down' || id === 'new-split-left' || id === 'new-split-up') return 'new_split';
    if (id === 'goto-split-previous' || id === 'goto-split-next' || id === 'goto-split-left' ||
      id === 'goto-split-right' || id === 'goto-split-up' || id === 'goto-split-down') return 'goto_split';
    if (id === 'toggle-split-zoom') return 'toggle_split_zoom';
    if (id === 'toggle-quick-terminal') return 'toggle_quick_terminal';
    if (id === 'toggle-window-decorations') return 'toggle_window_decorations';
    if (id === 'toggle-tab-overview') return 'toggle_tab_overview';
    if (id === 'reset-window-size') return 'reset_window_size';
    if (id === 'toggle-background-opacity') return 'toggle_background_opacity';
    if (id === 'equalize-splits') return 'equalize_splits';
    if (id === 'resize-split-left' || id === 'resize-split-right' || id === 'resize-split-up' || id === 'resize-split-down') return 'resize_split';
    if (id === 'next-tab') return 'next_tab';
    if (id === 'previous-tab') return 'previous_tab';
    if (id === 'move-tab-left' || id === 'move-tab-right') return 'move_tab';
    if (id === 'copy') return 'copy_to_clipboard';
    if (id === 'paste') return 'paste_from_clipboard';
    if (id === 'select-all') return 'select_all';
    if (id === 'clear-screen') return 'clear_screen';
    if (id === 'reset-terminal') return 'reset';
    if (id === 'toggle-readonly') return 'toggle_readonly';
    if (id === 'increase-font') return 'increase_font_size';
    if (id === 'decrease-font') return 'decrease_font_size';
    if (id === 'reset-font') return 'reset_font_size';
    if (id === 'find') return 'start_search';
    if (id === 'find-selection') return 'search_selection';
    if (id === 'find-next' || id === 'find-previous') return 'navigate_search';
    if (id === 'command-palette') return 'toggle_command_palette';
    if (id === 'inspector') return 'inspector';
    if (id === 'toggle-fullscreen') return 'toggle_fullscreen';
    if (id === 'toggle-maximize') return 'toggle_maximize';
    if (id === 'prompt-surface-title') return 'prompt_surface_title';
    if (id === 'prompt-tab-title') return 'prompt_tab_title';
    if (id === 'prompt-window-title') return 'prompt_window_title';
    if (id === 'copy-title') return 'copy_title_to_clipboard';
    if (id === 'open-config') return 'open_config';
    if (id === 'reload-config') return 'reload_config';
    return '';
  }

  private paletteCatalog(): PaletteCommand[] {
    if (!this.coreCommandsLoaded) {
      return this.commands;
    }
    const result: PaletteCommand[] = [];
    const seenKeys: string[] = [];
    for (let i = 0; i < this.coreCommands.length; i++) {
      const core = this.coreCommands[i];
      const key = core.actionKey ?? '';
      let category = 'Ghostty';
      let shortcut = '';
      for (let j = 0; j < this.commands.length; j++) {
        const meta = this.commands[j];
        if (this.staticActionKey(meta.id) === key && key.length > 0) {
          category = meta.category;
          shortcut = meta.shortcut;
          break;
        }
      }
      let dynamicShortcut = '';
      if (core.action && core.action.length > 0) {
        dynamicShortcut = this.menuKey(core.action, '');
      }
      result.push({
        id: core.id,
        category: category,
        title: core.title,
        detail: core.detail,
        shortcut: dynamicShortcut.length > 0 ? dynamicShortcut : shortcut,
        action: core.action,
        actionKey: key
      });
      if (key.length > 0) {
        seenKeys.push(key);
      }
    }
    for (let i = 0; i < this.commands.length; i++) {
      const cmd = this.commands[i];
      if (this.staticActionKey(cmd.id).length === 0) {
        result.push(cmd);
      }
    }
    return result;
  }

  private filteredCommands(): PaletteCommand[] {
    const catalog = this.paletteCatalog();
    const query = this.paletteQuery.trim().toLowerCase();
    if (query.length === 0) {
      return catalog;
    }
    const result: PaletteCommand[] = [];
    for (let i = 0; i < catalog.length; i++) {
      const cmd = catalog[i];
      const hay = (cmd.category + ' ' + cmd.title + ' ' + cmd.detail + ' ' + cmd.id + ' ' + (cmd.action ?? '')).toLowerCase();
      if (hay.includes(query)) {
        result.push(cmd);
      }
    }
    return result;
  }

  private runNative(result: string): void {
    if (result && result.length > 0) {
      this.showToast(result);
    }
  }

  private executeCommand(id: string): void {
    this.menuVisible = false;
    this.menuSubmenu = '';
    this.hoveredMenuItem = '';
    this.contextMenuVisible = false;
    this.paletteVisible = false;
    this.paletteQuery = '';
    this.paletteIndex = 0;
    if (id.startsWith('core-')) {
      for (let i = 0; i < this.coreCommands.length; i++) {
        const cmd = this.coreCommands[i];
        if (cmd.id === id && cmd.action && cmd.action.length > 0) {
          this.runNative(terminal.bindingAction(cmd.action));
          break;
        }
      }
      if (!this.imeMode && !this.configEditorVisible && !this.renameVisible &&
        !this.clipboardConfirmVisible && !this.closeConfirmVisible) {
        setTimeout(() => this.focusTerminal(), 30);
      }
      return;
    }
    if (id === 'new-tab') {
      this.runNative(terminal.newTab());
    } else if (id === 'new-window') {
      this.openNewWindow();
      return;
    } else if (id === 'undo') {
      this.runNative(terminal.bindingAction('undo'));
    } else if (id === 'redo') {
      this.runNative(terminal.bindingAction('redo'));
    } else if (id === 'minimize-window') {
      this.minimizeWindow();
      return;
    } else if (id === 'quit') {
      this.runNative(terminal.bindingAction('quit'));
    } else if (id === 'open-help') {
      this.launchExternalUrl('https://ghostty.org/docs');
      return;
    } else if (id === 'close-pane') {
      this.runNative(terminal.closePane());
    } else if (id === 'close-tab') {
      this.runNative(terminal.closeTab());
    } else if (id === 'close-window') {
      this.runNative(terminal.bindingAction('close_window'));
    } else if (id === 'close-all-windows') {
      this.runNative(terminal.bindingAction('close_all_windows'));
    } else if (id === 'paste-selection') {
      this.runNative(terminal.bindingAction('paste_from_selection'));
    } else if (id === 'scroll-to-selection') {
      this.runNative(terminal.bindingAction('scroll_to_selection'));
    } else if (id === 'show-hide-terminals') {
      this.runNative(terminal.bindingAction('toggle_visibility'));
    } else if (id === 'hide-ghostty') {
      this.minimizeWindow();
      return;
    } else if (id === 'bring-all-to-front') {
      this.presentWindow();
      return;
    } else if (id === 'check-updates') {
      this.showToast('Automatic updates are not available on OHOS');
      return;
    } else if (id === 'default-terminal' || id === 'use-as-default-terminal') {
      this.showToast('Default terminal integration is not available on OHOS');
      return;
    } else if (id === 'new-split-right') {
      this.runNative(terminal.splitPane('right'));
    } else if (id === 'new-split-down') {
      this.runNative(terminal.splitPane('down'));
    } else if (id === 'new-split-left') {
      this.runNative(terminal.splitPane('left'));
    } else if (id === 'new-split-up') {
      this.runNative(terminal.splitPane('up'));
    } else if (id === 'goto-split-previous') {
      this.runNative(terminal.bindingAction('goto_split:previous'));
    } else if (id === 'goto-split-next') {
      this.runNative(terminal.bindingAction('goto_split:next'));
    } else if (id === 'goto-split-left') {
      this.runNative(terminal.bindingAction('goto_split:left'));
    } else if (id === 'goto-split-right') {
      this.runNative(terminal.bindingAction('goto_split:right'));
    } else if (id === 'goto-split-up') {
      this.runNative(terminal.bindingAction('goto_split:up'));
    } else if (id === 'goto-split-down') {
      this.runNative(terminal.bindingAction('goto_split:down'));
    } else if (id === 'toggle-split-zoom') {
      this.runNative(terminal.toggleSplitZoom());
    } else if (id === 'equalize-splits') {
      this.runNative(terminal.equalizeSplits());
    } else if (id === 'resize-split-left') {
      this.runNative(terminal.bindingAction('resize_split:left,10'));
    } else if (id === 'resize-split-right') {
      this.runNative(terminal.bindingAction('resize_split:right,10'));
    } else if (id === 'resize-split-up') {
      this.runNative(terminal.bindingAction('resize_split:up,10'));
    } else if (id === 'resize-split-down') {
      this.runNative(terminal.bindingAction('resize_split:down,10'));
    } else if (id === 'next-tab') {
      this.runNative(terminal.bindingAction('next_tab'));
    } else if (id === 'previous-tab') {
      this.runNative(terminal.bindingAction('previous_tab'));
    } else if (id === 'move-tab-left') {
      this.runNative(terminal.moveTab(-1));
    } else if (id === 'move-tab-right') {
      this.runNative(terminal.moveTab(1));
    } else if (id === 'copy') {
      const res = terminal.bindingAction('copy_to_clipboard');
      if (res.length > 0) {
        const fallback = terminal.copy();
        if (fallback.length > 0 && fallback !== 'No active selection') {
          this.showToast(fallback);
        }
      }
    } else if (id === 'paste') {
      this.runNative(terminal.paste());
    } else if (id === 'select-all') {
      this.runNative(terminal.selectAll());
    } else if (id === 'clear-screen') {
      this.runNative(terminal.bindingAction('clear_screen'));
    } else if (id === 'reset-terminal') {
      this.runNative(terminal.bindingAction('reset'));
    } else if (id === 'toggle-readonly') {
      this.runNative(terminal.bindingAction('toggle_readonly'));
    } else if (id === 'increase-font') {
      this.runNative(terminal.bindingAction('increase_font_size:1'));
    } else if (id === 'decrease-font') {
      this.runNative(terminal.bindingAction('decrease_font_size:1'));
    } else if (id === 'reset-font') {
      this.runNative(terminal.bindingAction('reset_font_size'));
    } else if (id === 'find') {
      this.runNative(terminal.bindingAction('start_search'));
    } else if (id === 'find-selection') {
      this.runNative(terminal.bindingAction('search_selection'));
    } else if (id === 'find-next') {
      this.runNative(terminal.navigateSearch(true));
    } else if (id === 'find-previous') {
      this.runNative(terminal.navigateSearch(false));
    } else if (id === 'find-close') {
      this.closeSearch();
      return;
    } else if (id === 'command-palette') {
      this.openPalette();
      return;
    } else if (id === 'inspector') {
      this.runNative(terminal.bindingAction('inspector:toggle'));
      return;
    } else if (id === 'toggle-secure-input') {
      this.runNative(terminal.toggleSecureInput());
      return;
    } else if (id === 'toggle-float-on-top') {
      this.runNative(terminal.bindingAction('toggle_window_float_on_top'));
      return;
    } else if (id === 'config-errors') {
      this.openConfigErrors();
      return;
    } else if (id === 'toggle-fullscreen') {
      this.runNative(terminal.bindingAction('toggle_fullscreen'));
    } else if (id === 'toggle-quick-terminal') {
      this.runNative(terminal.toggleQuickTerminal());
    } else if (id === 'toggle-window-decorations') {
      this.toggleWindowDecorations();
      return;
    } else if (id === 'toggle-tab-overview') {
      this.toggleTabOverview();
      return;
    } else if (id === 'set-tab-color') {
      this.openTabColorMenu(this.activeTab);
      return;
    } else if (id === 'reset-window-size') {
      this.runNative(terminal.bindingAction('reset_window_size'));
    } else if (id === 'toggle-background-opacity') {
      this.runNative(terminal.bindingAction('toggle_background_opacity'));
    } else if (id === 'toggle-maximize') {
      this.toggleMaximize();
    } else if (id === 'toggle-ime') {
      this.toggleImeMode();
      return;
    } else if (id === 'prompt-surface-title') {
      this.runNative(terminal.bindingAction('prompt_surface_title'));
    } else if (id === 'prompt-tab-title') {
      this.runNative(terminal.bindingAction('prompt_tab_title'));
    } else if (id === 'prompt-window-title') {
      this.runNative(terminal.bindingAction('prompt_window_title'));
    } else if (id === 'copy-title') {
      this.runNative(terminal.bindingAction('copy_title_to_clipboard'));
    } else if (id === 'open-config') {
      this.openConfigEditor();
      return;
    } else if (id === 'open-config-os') {
      this.openConfigExternally();
      return;
    } else if (id === 'open-config-new-window') {
      this.openConfigInNewWindow();
      return;
    } else if (id === 'reload-config') {
      this.runNative(terminal.reloadConfig());
      this.showToast('Configuration reloaded');
    } else if (id === 'about') {
      this.showToast('Ghostty 1.4.0 · full libghostty core · OpenHarmony');
    }
    this.contextMenuVisible = false;
    if (!this.imeMode && !this.configEditorVisible && !this.renameVisible && !this.clipboardConfirmVisible) {
      setTimeout(() => this.focusTerminal(), 30);
    }
  }

  private handlePaletteKey(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    const list = this.filteredCommands();
    if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
      this.closePalette();
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_DPAD_DOWN) {
      if (list.length > 0) {
        this.paletteIndex = (this.paletteIndex + 1) % list.length;
        this.paletteScroller.scrollToIndex(this.paletteIndex);
      }
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_DPAD_UP) {
      if (list.length > 0) {
        this.paletteIndex = (this.paletteIndex - 1 + list.length) % list.length;
        this.paletteScroller.scrollToIndex(this.paletteIndex);
      }
      return true;
    }
    return false;
  }

  private runPaletteSelection(): void {
    const list = this.filteredCommands();
    if (list.length === 0) {
      return;
    }
    const idx = Math.max(0, Math.min(list.length - 1, this.paletteIndex));
    this.executeCommand(list[idx].id);
  }

  private keyName(keyCode: number): string {
    if (keyCode >= KeyCode.KEYCODE_A && keyCode <= KeyCode.KEYCODE_Z) {
      return String.fromCharCode(97 + keyCode - KeyCode.KEYCODE_A);
    }
    if (keyCode >= KeyCode.KEYCODE_0 && keyCode <= KeyCode.KEYCODE_9) {
      return String.fromCharCode(48 + keyCode - KeyCode.KEYCODE_0);
    }
    if (keyCode >= KeyCode.KEYCODE_F1 && keyCode <= KeyCode.KEYCODE_F12) {
      return `f${keyCode - KeyCode.KEYCODE_F1 + 1}`;
    }
    if (keyCode >= KeyCode.KEYCODE_F13 && keyCode <= KeyCode.KEYCODE_F24) {
      return `f${keyCode - KeyCode.KEYCODE_F13 + 13}`;
    }
    if (keyCode >= KeyCode.KEYCODE_NUMPAD_0 && keyCode <= KeyCode.KEYCODE_NUMPAD_9) {
      return `numpad_${keyCode - KeyCode.KEYCODE_NUMPAD_0}`;
    }
    switch (keyCode) {
      case KeyCode.KEYCODE_DPAD_UP: return 'up';
      case KeyCode.KEYCODE_DPAD_DOWN: return 'down';
      case KeyCode.KEYCODE_DPAD_LEFT: return 'left';
      case KeyCode.KEYCODE_DPAD_RIGHT: return 'right';
      case KeyCode.KEYCODE_TAB: return 'tab';
      case KeyCode.KEYCODE_ESCAPE: return 'escape';
      case KeyCode.KEYCODE_DEL: return 'backspace';
      case KeyCode.KEYCODE_FORWARD_DEL: return 'delete';
      case KeyCode.KEYCODE_ENTER: return 'enter';
      case KeyCode.KEYCODE_SPACE: return 'space';
      case KeyCode.KEYCODE_COMMA: return 'comma';
      case KeyCode.KEYCODE_PERIOD: return 'period';
      case KeyCode.KEYCODE_GRAVE: return 'grave';
      case KeyCode.KEYCODE_MINUS: return 'minus';
      case KeyCode.KEYCODE_EQUALS: return 'equals';
      case KeyCode.KEYCODE_LEFT_BRACKET: return 'left_bracket';
      case KeyCode.KEYCODE_RIGHT_BRACKET: return 'right_bracket';
      case KeyCode.KEYCODE_BACKSLASH: return 'backslash';
      case KeyCode.KEYCODE_SEMICOLON: return 'semicolon';
      case KeyCode.KEYCODE_APOSTROPHE: return 'apostrophe';
      case KeyCode.KEYCODE_SLASH: return 'slash';
      case KeyCode.KEYCODE_AT: return '2';
      case KeyCode.KEYCODE_PLUS: return 'equals';
      case KeyCode.KEYCODE_MOVE_HOME: return 'home';
      case KeyCode.KEYCODE_MOVE_END: return 'end';
      case KeyCode.KEYCODE_PAGE_UP: return 'page_up';
      case KeyCode.KEYCODE_PAGE_DOWN: return 'page_down';
      case KeyCode.KEYCODE_INSERT: return 'insert';
      case KeyCode.KEYCODE_NUMPAD_DIVIDE: return 'numpad_divide';
      case KeyCode.KEYCODE_NUMPAD_MULTIPLY: return 'numpad_multiply';
      case KeyCode.KEYCODE_NUMPAD_SUBTRACT: return 'numpad_subtract';
      case KeyCode.KEYCODE_NUMPAD_ADD: return 'numpad_add';
      case KeyCode.KEYCODE_NUMPAD_DOT: return 'numpad_decimal';
      case KeyCode.KEYCODE_NUMPAD_ENTER: return 'numpad_enter';
      case KeyCode.KEYCODE_NUMPAD_EQUALS: return 'numpad_equal';
      case KeyCode.KEYCODE_NUMPAD_COMMA: return 'numpad_comma';
      case KeyCode.KEYCODE_NUMPAD_LEFT_PAREN: return 'numpad_paren_left';
      case KeyCode.KEYCODE_NUMPAD_RIGHT_PAREN: return 'numpad_paren_right';
      case KeyCode.KEYCODE_MEDIA_PLAY_PAUSE:
      case KeyCode.KEYCODE_PLAYPAUSE:
      case KeyCode.KEYCODE_MEDIA_PLAY:
      case KeyCode.KEYCODE_MEDIA_PAUSE: return 'media_play_pause';
      case KeyCode.KEYCODE_MEDIA_STOP: return 'media_stop';
      case KeyCode.KEYCODE_MEDIA_NEXT: return 'media_track_next';
      case KeyCode.KEYCODE_MEDIA_PREVIOUS: return 'media_track_previous';
      case KeyCode.KEYCODE_MEDIA_EJECT: return 'eject';
      case KeyCode.KEYCODE_VOLUME_UP: return 'audio_volume_up';
      case KeyCode.KEYCODE_VOLUME_DOWN: return 'audio_volume_down';
      case KeyCode.KEYCODE_VOLUME_MUTE: return 'audio_volume_mute';
      case KeyCode.KEYCODE_POWER: return 'power';
      case KeyCode.KEYCODE_SLEEP: return 'sleep';
      case KeyCode.KEYCODE_WAKEUP: return 'wake_up';
      case KeyCode.KEYCODE_PRINT: return 'print_screen';
      case KeyCode.KEYCODE_SCROLL_LOCK: return 'scroll_lock';
      default: return '';
    }
  }

  private modifierOnly(keyCode: number): boolean {
    return keyCode === KeyCode.KEYCODE_CTRL_LEFT || keyCode === KeyCode.KEYCODE_CTRL_RIGHT ||
      keyCode === KeyCode.KEYCODE_SHIFT_LEFT || keyCode === KeyCode.KEYCODE_SHIFT_RIGHT ||
      keyCode === KeyCode.KEYCODE_ALT_LEFT || keyCode === KeyCode.KEYCODE_ALT_RIGHT ||
      keyCode === KeyCode.KEYCODE_META_LEFT || keyCode === KeyCode.KEYCODE_META_RIGHT ||
      keyCode === KeyCode.KEYCODE_CAPS_LOCK || keyCode === KeyCode.KEYCODE_FUNCTION ||
      keyCode === KeyCode.KEYCODE_FN;
  }

  private updateModifierSides(event: KeyEvent): void {
    const down = event.type === KeyType.Down;
    const up = event.type === KeyType.Up;
    if (!down && !up) {
      return;
    }
    if (event.keyCode === KeyCode.KEYCODE_SHIFT_RIGHT) {
      this.rightShiftDown = down;
    } else if (event.keyCode === KeyCode.KEYCODE_CTRL_RIGHT) {
      this.rightCtrlDown = down;
    } else if (event.keyCode === KeyCode.KEYCODE_ALT_RIGHT) {
      this.rightAltDown = down;
    } else if (event.keyCode === KeyCode.KEYCODE_META_RIGHT) {
      this.rightMetaDown = down;
    }
  }

  private modsFromEvent(event: KeyEvent): number {
    let mods = 0;
    if (event.getModifierKeyState !== undefined) {
      try {
        if (event.getModifierKeyState(['Shift'])) mods += 1;
        if (event.getModifierKeyState(['Ctrl'])) mods += 2;
        if (event.getModifierKeyState(['Alt'])) mods += 4;
      } catch (error) {
      }
    }
    if (event.metaKey !== undefined && event.metaKey > 0) {
      mods += 8;
    }
    if (event.isCapsLockOn === true) {
      mods += 16;
    }
    if (event.isNumLockOn === true) {
      mods += 32;
    }
    if (this.rightShiftDown) mods += 64;
    if (this.rightCtrlDown) mods += 128;
    if (this.rightAltDown) mods += 256;
    if (this.rightMetaDown) mods += 512;
    return mods;
  }

  private handleKey(event: KeyEvent): boolean {
    this.updateModifierSides(event);
    const mods = this.modsFromEvent(event);
    this.currentMods = mods;
    terminal.setModifiers(mods);
    if (event.type === KeyType.Up) {
      if (this.modifierOnly(event.keyCode)) {
        return true;
      }
      const pressedIndex = this.pressedKeys.indexOf(event.keyCode);
      if (pressedIndex < 0) {
        return false;
      }
      this.pressedKeys.splice(pressedIndex, 1);
      const releaseName = this.keyName(event.keyCode);
      if (releaseName.length > 0) {
        terminal.keyEvent(releaseName, '', mods, 0);
      }
      return false;
    }
    if (event.type !== KeyType.Down) {
      return false;
    }
    if (this.modifierOnly(event.keyCode)) {
      return true;
    }
    if (this.menuVisible && event.keyCode === KeyCode.KEYCODE_ESCAPE) {
      this.menuVisible = false;
      this.menuSubmenu = '';
      this.focusTerminal();
      return true;
    }
    if (this.paletteVisible || this.menuVisible || this.contextMenuVisible ||
      this.tabOverviewVisible || this.clipboardConfirmVisible || this.closeConfirmVisible ||
      this.renameVisible || this.configEditorVisible || this.inspectorVisible) {
      return false;
    }
    let name = this.keyName(event.keyCode);
    const unicode = event.unicode ?? 0;
    let utf8 = unicode >= 32 && unicode !== 127 ? String.fromCodePoint(unicode) : '';
    if (utf8.length === 0) {
      const shifted = (mods & 1) !== 0;
      switch (event.keyCode) {
        case KeyCode.KEYCODE_SPACE: utf8 = ' '; break;
        case KeyCode.KEYCODE_COMMA: utf8 = shifted ? '<' : ','; break;
        case KeyCode.KEYCODE_PERIOD: utf8 = shifted ? '>' : '.'; break;
        case KeyCode.KEYCODE_GRAVE: utf8 = shifted ? '~' : '`'; break;
        case KeyCode.KEYCODE_MINUS: utf8 = shifted ? '_' : '-'; break;
        case KeyCode.KEYCODE_EQUALS: utf8 = shifted ? '+' : '='; break;
        case KeyCode.KEYCODE_LEFT_BRACKET: utf8 = shifted ? '{' : '['; break;
        case KeyCode.KEYCODE_RIGHT_BRACKET: utf8 = shifted ? '}' : ']'; break;
        case KeyCode.KEYCODE_BACKSLASH: utf8 = shifted ? '|' : '\\'; break;
        case KeyCode.KEYCODE_SEMICOLON: utf8 = shifted ? ':' : ';'; break;
        case KeyCode.KEYCODE_APOSTROPHE: utf8 = shifted ? '"' : '\''; break;
        case KeyCode.KEYCODE_SLASH: utf8 = shifted ? '?' : '/'; break;
        case KeyCode.KEYCODE_AT: utf8 = '@'; break;
        case KeyCode.KEYCODE_PLUS: utf8 = '+'; break;
      }
    }
    if (utf8.length === 0 && name.length === 1) {
      utf8 = (mods & 1) !== 0 && name >= 'a' && name <= 'z' ? name.toUpperCase() : name;
    }
    if (name.length === 0 && utf8.length === 0) {
      return false;
    }
    let action = 1;
    if (this.pressedKeys.indexOf(event.keyCode) >= 0) {
      action = 2;
    } else {
      this.pressedKeys.push(event.keyCode);
    }
    const err = terminal.keyEvent(name, utf8, mods, action);
    if (err.length > 0) {
      this.showToast(err);
    }
    return true;
  }

  private exitMessage(): string {
    const suffix = ' Press any key to close the terminal.';
    if (this.paneExitCode !== 0) {
      if (this.paneExitRuntimeMs > 0) {
        const secs = (this.paneExitRuntimeMs / 1000).toFixed(1);
        return `Process exited after ${secs}s (code ${this.paneExitCode}).` + suffix;
      }
      return `Process exited (code ${this.paneExitCode}).` + suffix;
    }
    if (this.paneExitRuntimeMs > 0 && this.paneExitRuntimeMs < 1000) {
      return 'Process exited.' + suffix;
    }
    return 'Process exited.' + suffix;
  }

  private handleTabTouch(event: TouchEvent, index: number): void {
    if (event.type === TouchType.Down) {
      const list = event.touches.length > 0 ? event.touches : event.changedTouches;
      this.tabTouchIndex = index;
      this.tabTouchStartX = list.length > 0 ? list[0].windowX : 0;
      this.tabTouchStartMs = Date.now();
      return;
    }
    if (event.type === TouchType.Move) {
      if (this.tabTouchIndex < 0 || Date.now() - this.tabTouchStartMs < 250) {
        return;
      }
      const list = event.touches.length > 0 ? event.touches : event.changedTouches;
      if (list.length === 0) {
        return;
      }
      const dx = list[0].windowX - this.tabTouchStartX;
      if (Math.abs(dx) >= 48) {
        const dir = dx > 0 ? 1 : -1;
        const target = this.tabTouchIndex + dir;
        if (target >= 0 && target < this.tabCount) {
          const from = this.tabTouchIndex;
          this.runNative(terminal.moveTabTo(from, target));
          this.tabTouchIndex = target;
          this.tabTouchStartX = list[0].windowX;
          this.tabClickSuppressed = true;
          setTimeout(() => {
            this.tabClickSuppressed = false;
          }, 260);
          this.refreshState();
        }
      }
      return;
    }
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (this.tabClickSuppressed) {
        setTimeout(() => {
          this.tabClickSuppressed = false;
        }, 260);
      }
      this.tabTouchIndex = -1;
    }
  }

  private selectTab(index: number): void {
    if (this.tabClickSuppressed) {
      this.tabClickSuppressed = false;
      return;
    }
    this.runNative(terminal.switchTab(index));
    this.focusTerminal();
  }

  private quotePath(path: string): string {
    if (path.length > 0 && /^[A-Za-z0-9_./~:@%+,-]+$/.test(path)) {
      return path;
    }
    return "'" + path.replace(/'/g, "'\\''") + "'";
  }

  private handleDrop(event: DragEvent): void {
    try {
      const data = event.getData();
      const records = data.getRecords();
      const chunks: string[] = [];
      for (let i = 0; i < records.length; i++) {
        const record = records[i];
        if (record instanceof unifiedDataChannel.PlainText) {
          const text = (record as unifiedDataChannel.PlainText).textContent;
          if (text.length > 0) {
            chunks.push(text);
          }
        } else if (record instanceof unifiedDataChannel.Hyperlink) {
          const url = (record as unifiedDataChannel.Hyperlink).url;
          if (url.length > 0) {
            chunks.push(url);
          }
        } else if (record instanceof unifiedDataChannel.File) {
          let uri = (record as unifiedDataChannel.File).uri;
          if (uri.startsWith('file://')) {
            uri = uri.substring(7);
          }
          if (uri.length > 0) {
            chunks.push(this.quotePath(uri));
          }
        }
      }
      if (chunks.length === 0) {
        event.setResult(DragResult.DRAG_FAILED);
        return;
      }
      const dropped = chunks.join(' ');
      if (this.imeMode) {
        this.imeText += dropped;
      } else {
        terminal.write(dropped);
        this.focusTerminal();
      }
      event.setResult(DragResult.DRAG_SUCCESSFUL);
    } catch (error) {
      event.setResult(DragResult.DRAG_FAILED);
    }
  }

  private submitSearch(): void {
    if (this.searchText.length > 0) {
      terminal.search(this.searchText);
    }
  }

  private closeSearch(): void {
    terminal.endSearch();
    this.searchActive = false;
    this.searchText = '';
    this.focusTerminal();
  }

  private submitIme(): void {
    const text = this.imeText;
    this.imeText = '';
    terminal.preedit('');
    if (text.length > 0) {
      this.runNative(terminal.write(text + '\n'));
    }
    if (this.imeMode) {
      this.updateImePoint();
      setTimeout(() => {
        this.updateImePoint();
        focusControl.requestFocus('imeInput');
      }, 60);
    } else {
      this.focusTerminal();
    }
  }

  @Builder
  TabChip(tab: TabInfo, index: number) {
    Row() {
      if (tab.color && tab.color !== 'none') {
        Text('●')
          .fontSize(9)
          .fontColor(this.tabColorHex(tab.color))
          .margin({ right: 5 })
      }
      if (tab.bell) {
        Text('●')
          .fontSize(8)
          .fontColor(this.accent)
          .margin({ right: 5 })
      }
      if (tab.progressState !== 0) {
        Text(tab.progress >= 0 ? `${tab.progress}%` : '…')
          .fontSize(9)
          .fontColor(this.accent)
          .margin({ right: 5 })
      }
      Text(tab.title.length > 0 ? tab.title : 'Shell')
        .fontSize(12)
        .fontColor(this.chromeForeground)
        .fontFamily(this.titlebarFontFamily.length > 0 ? this.titlebarFontFamily : 'HarmonyOS Sans')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 150 })
      if (tab.zoomed) {
        Text('⤢')
          .fontSize(10)
          .fontColor(this.mutedColor)
          .margin({ left: 5 })
      }
      Text('×')
        .fontSize(14)
        .fontColor(this.mutedColor)
        .margin({ left: 8 })
        .onClick(() => {
          this.runNative(terminal.closeTabAt(index));
          this.refreshState();
        })
    }
    .height(30)
    .padding({ left: 10, right: 8 })
    .margin({ left: 4, right: 2, top: 4, bottom: 4 })
    .borderRadius(7)
    .backgroundColor(index === this.activeTab ? this.chromeActive : this.chromeBg)
    .onTouch((event: TouchEvent) => this.handleTabTouch(event, index))
    .onMouse((event: MouseEvent) => {
      if (event.button === MouseButton.Right && event.action === MouseAction.Press) {
        event.stopPropagation();
        this.openTabColorMenu(index, event.windowX, event.windowY);
      }
    })
    .onClick(() => this.selectTab(index))
  }

  @Builder
  TabColorSwatch(color: string) {
    Stack({ alignContent: Alignment.Center }) {
      if (color === 'none') {
        Text('∅')
          .fontSize(13)
          .fontColor(this.mutedColor)
      }
    }
    .width(30)
    .height(30)
    .borderRadius(15)
    .backgroundColor(color === 'none' ? Color.Transparent : this.tabColorHex(color))
    .border({ width: 1, color: this.edgeColor })
    .onClick(() => this.applyTabColor(this.tabColorMenuIndex, color))
  }

  @Builder
  MenuRow(label: string, shortcut: string, commandId: string) {
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor(this.foreground)
        .layoutWeight(1)
      if (shortcut.length > 0) {
        Text(shortcut)
          .fontSize(10)
          .fontColor(this.mutedColor)
          .margin({ left: 12 })
      }
    }
    .width('100%')
    .height(30)
    .padding({ left: 10, right: 10 })
    .borderRadius(6)
    .backgroundColor(this.hoveredMenuItem === commandId ? this.hoverBg : Color.Transparent)
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoveredMenuItem = commandId;
        if (this.menuSubmenu.length > 0) {
          this.menuSubmenu = '';
        }
      } else if (this.hoveredMenuItem === commandId) {
        this.hoveredMenuItem = '';
      }
    })
    .onClick(() => this.executeCommand(commandId))
  }

  @Builder
  MenuSubmenuRow(label: string, submenuId: string) {
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor(this.foreground)
        .layoutWeight(1)
      Text('▸')
        .fontSize(11)
        .fontColor(this.mutedColor)
    }
    .width('100%')
    .height(30)
    .padding({ left: 10, right: 10 })
    .borderRadius(6)
    .backgroundColor(this.menuSubmenu === submenuId ? this.hoverBg : Color.Transparent)
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoveredMenuItem = 'submenu:' + submenuId;
        if (this.menuSubmenu !== submenuId) {
          this.menuSubmenu = submenuId;
        }
      } else if (this.hoveredMenuItem === 'submenu:' + submenuId &&
        this.menuSubmenu !== submenuId) {
        this.hoveredMenuItem = '';
      }
    })
    .onClick(() => {
      this.menuSubmenu = submenuId;
    })
  }

  @Builder
  SubMenuRow(label: string, shortcut: string, commandId: string) {
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor(this.foreground)
        .layoutWeight(1)
      if (shortcut.length > 0) {
        Text(shortcut)
          .fontSize(10)
          .fontColor(this.mutedColor)
          .margin({ left: 12 })
      }
    }
    .width('100%')
    .height(30)
    .padding({ left: 10, right: 10 })
    .borderRadius(6)
    .backgroundColor(this.hoveredMenuItem === 'sub:' + commandId ? this.hoverBg : Color.Transparent)
    .onHover((isHover: boolean) => {
      if (isHover) {
        this.hoveredMenuItem = 'sub:' + commandId;
      } else if (this.hoveredMenuItem === 'sub:' + commandId) {
        this.hoveredMenuItem = '';
      }
    })
    .onClick(() => this.executeCommand(commandId))
  }

  @Builder
  MenuRowDisabled(label: string) {
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor(this.mutedColor)
    }
    .width('100%')
    .height(30)
    .padding({ left: 10, right: 10 })
  }

  @Builder
  MenuSeparator() {
    Row() {
      Divider()
        .color(this.edgeColor)
        .strokeWidth(1)
    }
    .width('100%')
    .height(9)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  NewTabControls() {
    Row() {
      Text('+')
        .id('newTabButton')
        .fontSize(20)
        .fontColor(this.chromeForeground)
        .width(30)
        .height(30)
        .textAlign(TextAlign.Center)
        .borderRadius(6)
        .onClick(() => {
          this.runNative(terminal.newTab());
          this.focusTerminal();
        })
      Text('▾')
        .id('splitMenuButton')
        .fontSize(11)
        .fontColor(this.mutedColor)
        .width(18)
        .height(30)
        .textAlign(TextAlign.Center)
        .onClick(() => this.openLinuxMenu('split'))
    }
    .width(50)
    .height('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  RightChromeControls(includeWindowControls: boolean) {
    Row() {
      Text('▦')
        .id('tabOverviewButton')
        .fontSize(15)
        .fontColor(this.chromeForeground)
        .width(30)
        .height(30)
        .textAlign(TextAlign.Center)
        .borderRadius(6)
        .backgroundColor(this.tabOverviewVisible ? this.chromeActive : Color.Transparent)
        .onClick(() => this.toggleTabOverview())
      Text('☰')
        .id('menuButton')
        .fontSize(19)
        .fontColor(this.chromeForeground)
        .width(32)
        .height(30)
        .textAlign(TextAlign.Center)
        .borderRadius(6)
        .backgroundColor(this.menuVisible && this.menuCategory === 'all' ? this.chromeActive : Color.Transparent)
        .onClick(() => this.openLinuxMenu('all'))
      if (includeWindowControls) {
        Text('─')
          .id('minimizeButton')
          .fontSize(14)
          .fontColor(this.chromeForeground)
          .width(30)
          .height(30)
          .textAlign(TextAlign.Center)
          .borderRadius(6)
          .onClick(() => this.minimizeWindow())
        Text(this.isMaximized ? '❐' : '□')
          .id('maximizeButton')
          .fontSize(16)
          .fontColor(this.chromeForeground)
          .width(30)
          .height(30)
          .textAlign(TextAlign.Center)
          .borderRadius(6)
          .onClick(() => this.toggleMaximize())
        Text('×')
          .id('closeWindowButton')
          .fontSize(18)
          .fontColor(this.chromeForeground)
          .width(30)
          .height(30)
          .textAlign(TextAlign.Center)
          .borderRadius(6)
          .onClick(() => this.closeWindowFromChrome())
      }
    }
    .width(includeWindowControls ? 156 : 64)
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .justifyContent(FlexAlign.End)
  }

  @Builder
  LinuxHeaderBar() {
    Row() {
      this.NewTabControls()
      Row() {
        Column() {
          Text(this.windowTitle.length > 0 ? this.windowTitle : 'Ghostty')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.chromeForeground)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 360 })
          if (this.pwd.length > 0) {
            Text(this.pwd)
              .id('titlebarProxyIcon')
              .fontSize(9)
              .fontColor(this.mutedColor)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 420 })
          }
        }
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.None)
      }
      .layoutWeight(1)
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .onMouse((event: MouseEvent) => this.handleTitlebarMouse(event))
      .onTouch((event: TouchEvent) => this.handleTitlebarTouch(event))
      this.RightChromeControls(true)
    }
    .width('100%')
    .height(38)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 6, right: 6 })
    .backgroundColor(this.chromeBg)
    .border({ width: { bottom: 1 }, color: this.edgeColor })
    .id('headerBar')
  }

  @Builder
  LinuxTabBar(showWindowControls: boolean) {
    Row() {
      if (showWindowControls) {
        this.NewTabControls()
      }
      Scroll() {
        Row() {
          ForEach(this.tabs, (tab: TabInfo, index: number) => {
            this.TabChip(tab, index)
          }, (tab: TabInfo, index: number) => `${index}-${tab.title}-${tab.color || 'none'}-${tab.bell ? 1 : 0}-${tab.progressState}-${tab.zoomed ? 1 : 0}`)
        }
        .width('100%')
        .justifyContent(FlexAlign.Start)
        .alignItems(VerticalAlign.Center)
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .layoutWeight(1)
      .height('100%')
      if (showWindowControls) {
        this.RightChromeControls(true)
      }
    }
    .width('100%')
    .height(38)
    .alignItems(VerticalAlign.Center)
    .padding({ left: showWindowControls ? 6 : 4, right: showWindowControls ? 6 : 8 })
    .backgroundColor(this.chromeBg)
    .border({ width: { bottom: 1 }, color: this.edgeColor })
    .id('tabBarRow')
  }

  @Builder
  ContextRow(label: string, commandId: string) {
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor(this.foreground)
    }
    .width('100%')
    .height(30)
    .padding({ left: 12, right: 12 })
    .onClick(() => this.executeCommand(commandId))
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        if (this.headerBarVisible()) {
          this.LinuxHeaderBar()
        }
        if (this.tabBarVisible()) {
          this.LinuxTabBar(this.gtkTitlebarStyle === 'tabs')
        }

        Stack() {
          XComponent({ id: 'terminalOutput', type: XComponentType.SURFACE, libraryname: 'ghostty_prototype' })
            .width('100%')
            .height('100%')
            .focusable(false)
            .accessibilityText(this.outputText)

          ForEach(this.resizeOverlays, (o: ResizeOverlayPane) => {
            Stack({ alignContent: Alignment.Center }) {
              Text(`${o.columns} ⨯ ${o.rows}`)
                .fontSize(13)
                .fontWeight(FontWeight.Normal)
                .fontColor(this.isLight ? '#000000' : '#ffffff')
                .padding(5)
                .backgroundColor(this.isLight ? '#f2f2f2' : '#1e1e1e')
                .borderRadius(4)
                .shadow({ radius: 3, color: '#55000000', offsetX: 0, offsetY: 0 })
            }
            .position({ x: o.x, y: o.y })
            .width(o.width)
            .height(o.height)
            .hitTestBehavior(HitTestMode.None)
          }, (o: ResizeOverlayPane) => `${o.x}-${o.y}-${o.width}-${o.height}-${o.columns}-${o.rows}`)

          if (this.imeMode) {
            TextInput({ text: this.imeText })
              .id('imeInput')
              .width(Math.max(2, this.imeW))
              .height(Math.max(14, this.imeH))
              .position({
                x: Math.max(0, this.imeX - 1),
                y: Math.max(0, this.imeY - Math.max(14, this.imeH))
              })
              .padding(0)
              .fontSize(1)
              .fontColor(Color.Transparent)
              .caretColor(Color.Transparent)
              .backgroundColor('#01000000')
              .border({ width: 0 })
              .onChange((value: string) => {
                this.imeText = value;
                terminal.preedit(value);
              })
              .onSubmit(() => this.submitIme())
              .onKeyEvent((event: KeyEvent): boolean => {
                if (event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE) {
                  this.toggleImeMode();
                  return true;
                }
                return false;
              })
          }

          if (this.tabCount === 0) {
            Column() {
              Text('Ghostty')
                .fontSize(26)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.foreground)
              Text('No open terminals')
                .fontSize(13)
                .fontColor(this.mutedColor)
                .margin({ top: 8 })
              Button('New Tab')
                .id('emptyNewTabButton')
                .fontSize(13)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .margin({ top: 18 })
                .onClick(() => {
                  this.runNative(terminal.newTab());
                  this.focusTerminal();
                })
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .backgroundColor(this.bgMain)
          }

          if (this.searchActive) {
            Row({ space: 6 }) {
              TextInput({ text: this.searchText, placeholder: 'Find…' })
                .id('searchInput')
                .fontSize(13)
                .fontColor(this.foreground)
                .placeholderColor(this.mutedColor)
                .backgroundColor(Color.Transparent)
                .layoutWeight(1)
                .height(30)
                .padding({ left: 8, right: 8 })
                .onChange((value: string) => {
                  this.searchText = value;
                  this.submitSearch();
                })
                .onSubmit(() => {
                  this.submitSearch();
                })
                .onKeyEvent((event: KeyEvent): boolean => {
                  if (event.type !== KeyType.Down) {
                    return false;
                  }
                  if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
                    this.closeSearch();
                    return true;
                  }
                  if (event.keyCode === KeyCode.KEYCODE_ENTER) {
                    if (event.getModifierKeyState !== undefined && event.getModifierKeyState(['Shift'])) {
                      terminal.navigateSearch(false);
                    } else {
                      terminal.navigateSearch(true);
                    }
                    return true;
                  }
                  return false;
                })
              Text(this.searchTotal > 0 ? `${Math.max(0, this.searchSelected + 1)}/${this.searchTotal}` : '0/0')
                .fontSize(11)
                .fontColor(this.mutedColor)
                .width(42)
                .textAlign(TextAlign.Center)
              Button('‹')
                .fontSize(14)
                .fontColor(this.foreground)
                .backgroundColor(Color.Transparent)
                .width(26)
                .height(26)
                .padding(0)
                .onClick(() => terminal.navigateSearch(false))
              Button('›')
                .fontSize(14)
                .fontColor(this.foreground)
                .backgroundColor(Color.Transparent)
                .width(26)
                .height(26)
                .padding(0)
                .onClick(() => terminal.navigateSearch(true))
              Button('×')
                .id('searchCloseButton')
                .fontSize(15)
                .fontColor(this.mutedColor)
                .backgroundColor(Color.Transparent)
                .width(26)
                .height(26)
                .padding(0)
                .onClick(() => this.closeSearch())
            }
            .width(360)
            .height(38)
            .padding({ left: 6, right: 4 })
            .backgroundColor(this.overlayBg)
            .borderRadius(9)
            .border({ width: 1, color: this.edgeColor })
            .shadow({ radius: 16, color: '#55000000', offsetY: 4 })
            .position({ x: Math.max(8, this.termWidth - 372), y: 10 })
          }

          if (this.hoverUrl.length > 0) {
            Row() {
              Text(this.hoverUrl)
                .fontSize(11)
                .fontColor(this.foreground)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 520 })
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .backgroundColor(this.overlayBg)
            .borderRadius(6)
            .border({ width: 1, color: this.edgeColor })
            .position({ x: 12, y: Math.max(8, this.termHeight - 34) })
          }

          if (this.keySequenceActive) {
            Row() {
              Text('Key sequence active…')
                .fontSize(11)
                .fontColor(this.foreground)
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .backgroundColor(this.overlayBg)
            .borderRadius(6)
            .position({ x: 12, y: 12 })
          }

          if (this.keyTableName.length > 0) {
            Row() {
              Text('Key table · ' + this.keyTableName)
                .fontSize(11)
                .fontColor(this.foreground)
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .backgroundColor(this.overlayBg)
            .borderRadius(6)
            .border({ width: 1, color: this.edgeColor })
            .position({ x: 12, y: this.keySequenceActive ? 46 : 12 })
          }

          if (this.secureInputEnabled && this.secureInputIndication) {
            Row() {
              Text('Secure input')
                .fontSize(11)
                .fontColor(this.foreground)
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .backgroundColor(this.overlayBg)
            .borderRadius(6)
            .border({ width: 1, color: this.accent })
            .position({
              x: 12,
              y: this.keySequenceActive ? (this.keyTableName.length > 0 ? 80 : 46) :
                (this.keyTableName.length > 0 ? 46 : 12)
            })
          }

          if (this.scrollVisible) {
            Column()
              .width(4)
              .height(this.scrollThumbH)
              .backgroundColor(this.edgeColor)
              .borderRadius(2)
              .position({ x: Math.max(4, this.termWidth - 8), y: this.scrollThumbY })
            Column()
              .width(18)
              .height('100%')
              .backgroundColor('#01000000')
              .position({ x: Math.max(0, this.termWidth - 18), y: 0 })
              .onTouch((event: TouchEvent) => this.handleScrollbarTouch(event))
          }

          if (this.notificationVisible) {
            Column() {
              Text(this.notificationTitle)
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.foreground)
              if (this.notificationBody.length > 0) {
                Text(this.notificationBody)
                  .fontSize(11)
                  .fontColor(this.mutedColor)
                  .margin({ top: 3 })
                  .maxLines(3)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }
            .alignItems(HorizontalAlign.Start)
            .width(360)
            .padding(10)
            .backgroundColor(this.overlayBg)
            .borderRadius(9)
            .border({ width: 1, color: this.edgeColor })
            .shadow({ radius: 14, color: '#55000000', offsetY: 4 })
            .position({ x: Math.max(8, (this.termWidth - 360) / 2), y: 12 })
            .onClick(() => {
              this.notificationVisible = false;
            })
          }

          if (this.paneExited) {
            Row() {
              Text(this.exitMessage())
                .fontSize(12)
                .fontColor(this.paneExitCode !== 0 ? '#ffd6d6' : this.foreground)
                .layoutWeight(1)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Button('Close')
                .id('childExitCloseButton')
                .fontSize(12)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .height(28)
                .margin({ left: 10 })
                .onClick(() => {
                  this.runNative(terminal.closePane());
                  this.refreshState();
                  this.focusTerminal();
                })
            }
            .width('100%')
            .height(40)
            .padding({ left: 14, right: 12 })
            .backgroundColor(this.paneExitCode !== 0 ? '#4a2020' : this.overlayBg)
            .border({ width: { top: 1 }, color: this.edgeColor })
            .position({ x: 0, y: Math.max(0, this.termHeight - 40) })
          }

          if (this.bellFlash) {
            Row()
              .width('100%')
              .height('100%')
              .border({ width: 3, color: this.accent })
              .position({ x: 0, y: 0 })
              .hitTestBehavior(HitTestMode.None)
          }

          if (this.toastVisible) {
            Row() {
              Text(this.toastText)
                .fontSize(12)
                .fontColor(this.foreground)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .padding({ left: 12, right: 12, top: 7, bottom: 7 })
            .backgroundColor(this.overlayBg)
            .borderRadius(8)
            .border({ width: 1, color: this.edgeColor })
            .shadow({ radius: 12, color: '#44000000', offsetY: 3 })
            .constraintSize({ maxWidth: 480 })
            .position({ x: 14, y: Math.max(8, this.termHeight - 46) })
            .onClick(() => {
              this.toastVisible = false;
            })
          }
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(this.transparentBackground ? Color.Transparent : this.bgMain)
        .onAreaChange((_oldValue: Area, newValue: Area) => {
          this.termWidth = Number(newValue.width);
          this.termHeight = Number(newValue.height);
          this.updateScrollbarFromState();
        })

        if (this.imeMode) {
          Row({ space: 8 }) {
            Text('Inline IME · composition appears at the cursor')
              .fontSize(11)
              .fontColor(this.mutedColor)
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Button('Send')
              .id('imeSendButton')
              .fontSize(12)
              .fontColor(this.foreground)
              .backgroundColor(this.chromeActive)
              .height(30)
              .onClick(() => this.submitIme())
            Button('×')
              .id('imeCloseButton')
              .fontSize(15)
              .fontColor(this.mutedColor)
              .backgroundColor(Color.Transparent)
              .height(30)
              .width(30)
              .onClick(() => this.toggleImeMode())
          }
          .width('100%')
          .padding({ left: 10, right: 8, top: 4, bottom: 4 })
          .backgroundColor(this.chromeBg)
          .border({ width: { top: 1 }, color: this.edgeColor })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.transparentBackground ? Color.Transparent : this.bgMain)
      .id('terminalFocus')
      .focusable(true)
      .defaultFocus(true)
      .onKeyEvent((event: KeyEvent): boolean => {
        if (this.imeMode) {
          return false;
        }
        return this.handleKey(event);
      })
      .onDrop((event: DragEvent, _extraParams?: string) => this.handleDrop(event))
      .onClick(() => {
        if (!this.menuVisible && !this.paletteVisible && !this.contextMenuVisible &&
          !this.configEditorVisible && !this.clipboardConfirmVisible && !this.closeConfirmVisible &&
          !this.urlConfirmVisible && !this.renameVisible && !this.imeMode) {
          this.focusTerminal();
        }
      })

      if (this.menuVisible) {
        Stack({ alignContent: Alignment.TopStart }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(Color.Transparent)
            .onClick(() => this.closeMenu())
          Column() {
            Scroll() {
              Column() {
                if (this.menuCategory === 'split') {
                  this.MenuRow('Split Up', this.menuKey('new_split:up', ''), 'new-split-up')
                  this.MenuRow('Split Down', this.menuKey('new_split:down', '⌘⇧D'), 'new-split-down')
                  this.MenuRow('Split Left', this.menuKey('new_split:left', ''), 'new-split-left')
                  this.MenuRow('Split Right', this.menuKey('new_split:right', '⌘D'), 'new-split-right')
                } else {
                  this.MenuRow('Copy', this.menuKey('copy_to_clipboard:mixed', '⌘C'), 'copy')
                  this.MenuRow('Paste', this.menuKey('paste_from_clipboard', '⌘V'), 'paste')
                  this.MenuSeparator()
                  this.MenuRow('Change Window Title…', this.menuKey('prompt_window_title', ''), 'prompt-window-title')
                  this.MenuRow('New Window', this.menuKey('new_window', '⌘N'), 'new-window')
                  this.MenuRow('Close Window', this.menuKey('close_window', ''), 'close-window')
                  this.MenuSeparator()
                  this.MenuRow('Change Tab Title…', this.menuKey('prompt_tab_title', ''), 'prompt-tab-title')
                  this.MenuRow('New Tab', this.menuKey('new_tab', '⌘T'), 'new-tab')
                  this.MenuRow('Close Tab', this.menuKey('close_tab:this', ''), 'close-tab')
                  this.MenuSeparator()
                  this.MenuSubmenuRow('Split', 'split')
                  this.MenuSeparator()
                  this.MenuRow('Clear', this.menuKey('clear_screen', ''), 'clear-screen')
                  this.MenuRow('Reset', this.menuKey('reset', ''), 'reset-terminal')
                  this.MenuSeparator()
                  this.MenuRow('Command Palette', this.menuKey('toggle_command_palette', '⌘⇧P'), 'command-palette')
                  this.MenuRow('Terminal Inspector', this.menuKey('inspector', ''), 'inspector')
                  this.MenuSubmenuRow('Config', 'config')
                  this.MenuSeparator()
                  this.MenuRow('About Ghostty', '', 'about')
                  this.MenuRow('Quit', this.menuKey('quit', ''), 'quit')
                }
              }
              .width('100%')
              .padding({ top: 4, bottom: 4 })
            }
            .scrollBar(BarState.Off)
            .constraintSize({ maxHeight: Math.max(240, this.termHeight - 96) })
          }
          .width(this.menuDropdownWidth())
          .backgroundColor(this.overlayBg)
          .borderRadius(10)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 24, color: '#66000000', offsetY: 8 })
          .position({ x: this.menuDropdownX(), y: 2 })
          .id('appMenuDropdown')

          if (this.menuCategory !== 'split' && this.menuSubmenu === 'split') {
            Column() {
              this.SubMenuRow('Change Title…', this.menuKey('prompt_surface_title', ''), 'prompt-surface-title')
              this.SubMenuRow('Split Up', this.menuKey('new_split:up', ''), 'new-split-up')
              this.SubMenuRow('Split Down', this.menuKey('new_split:down', '⌘⇧D'), 'new-split-down')
              this.SubMenuRow('Split Left', this.menuKey('new_split:left', ''), 'new-split-left')
              this.SubMenuRow('Split Right', this.menuKey('new_split:right', '⌘D'), 'new-split-right')
            }
            .width(170)
            .padding({ top: 4, bottom: 4 })
            .backgroundColor(this.overlayBg)
            .borderRadius(10)
            .border({ width: 1, color: this.edgeColor })
            .shadow({ radius: 24, color: '#66000000', offsetY: 8 })
            .position({ x: this.submenuX(170), y: 273 })
          }

          if (this.menuCategory !== 'split' && this.menuSubmenu === 'config') {
            Column() {
              this.SubMenuRow('Open Configuration in OS Editor', this.menuKey('open_config', '⌘,'), 'open-config-os')
              this.SubMenuRow('Open Configuration in New Window', '', 'open-config-new-window')
              this.SubMenuRow('Reload Configuration', this.menuKey('reload_config', '⌘⇧,'), 'reload-config')
            }
            .width(300)
            .padding({ top: 4, bottom: 4 })
            .backgroundColor(this.overlayBg)
            .borderRadius(10)
            .border({ width: 1, color: this.edgeColor })
            .shadow({ radius: 24, color: '#66000000', offsetY: 8 })
            .position({ x: this.submenuX(300), y: 441 })
          }
        }
        .width('100%')
        .height('100%')
        .position({ x: 0, y: (this.headerBarVisible() || this.tabBarVisible()) ? 38 : 0 })
      }

      if (this.tabColorMenuVisible) {
        Stack({ alignContent: Alignment.TopStart }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(Color.Transparent)
            .onClick(() => this.closeTabColorMenu())
          Column() {
            Text('Tab Color')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.foreground)
              .margin({ bottom: 8 })
            Row({ space: 6 }) {
              this.TabColorSwatch('none')
              this.TabColorSwatch('blue')
              this.TabColorSwatch('purple')
              this.TabColorSwatch('pink')
              this.TabColorSwatch('red')
            }
            Row({ space: 6 }) {
              this.TabColorSwatch('orange')
              this.TabColorSwatch('yellow')
              this.TabColorSwatch('green')
              this.TabColorSwatch('teal')
              this.TabColorSwatch('graphite')
            }
            .margin({ top: 6 })
          }
          .padding({ left: 12, right: 12, top: 10, bottom: 12 })
          .width(222)
          .backgroundColor(this.overlayBg)
          .borderRadius(11)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 20, color: '#55000000', offsetY: 6 })
          .position({ x: this.tabColorMenuX, y: this.tabColorMenuY })
        }
        .width('100%')
        .height('100%')
        .id('tabColorMenu')
      }

      if (this.paletteVisible) {
        Stack({ alignContent: Alignment.Top }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#66000000')
            .onClick(() => this.closePalette())
          Column() {
            TextInput({ text: this.paletteQuery, placeholder: 'Type a command…' })
              .id('paletteInput')
              .fontSize(15)
              .fontColor(this.foreground)
              .placeholderColor(this.mutedColor)
              .backgroundColor(Color.Transparent)
              .width('100%')
              .height(46)
              .padding({ left: 16, right: 16 })
              .onChange((value: string) => {
                this.paletteQuery = value;
                this.paletteIndex = 0;
              })
              .onSubmit(() => this.runPaletteSelection())
              .onKeyEvent((event: KeyEvent): boolean => this.handlePaletteKey(event))
            Divider().color(this.edgeColor).strokeWidth(1)
            List({ scroller: this.paletteScroller }) {
              ForEach(this.filteredCommands(), (cmd: PaletteCommand, index: number) => {
                ListItem() {
                  Row() {
                    Text(cmd.category)
                      .fontSize(10)
                      .fontColor(this.mutedColor)
                      .width(62)
                    Column() {
                      Text(cmd.title)
                        .fontSize(13)
                        .fontColor(this.foreground)
                      if (cmd.detail.length > 0) {
                        Text(cmd.detail)
                          .fontSize(10)
                          .fontColor(this.mutedColor)
                          .margin({ top: 1 })
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    if (cmd.shortcut.length > 0) {
                      Text(cmd.shortcut)
                        .fontSize(10)
                        .fontColor(this.mutedColor)
                        .margin({ left: 10 })
                    }
                  }
                  .width('100%')
                  .height(46)
                  .padding({ left: 14, right: 14 })
                  .backgroundColor(index === this.paletteIndex ? this.chromeActive : Color.Transparent)
                  .onClick(() => {
                    this.paletteIndex = index;
                    this.runPaletteSelection();
                  })
                }
              }, (cmd: PaletteCommand) => cmd.id)
            }
            .width('100%')
            .height(360)
            .scrollBar(BarState.Auto)
            .edgeEffect(EdgeEffect.Spring)
          }
          .width(620)
          .backgroundColor(this.overlayBg)
          .borderRadius(12)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 28, color: '#77000000', offsetY: 10 })
          .margin({ top: this.chromeTopOffset() + 20 })
        }
        .width('100%')
        .height('100%')
      }

      if (this.configErrorsVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#77000000')
            .onClick(() => this.closeConfigErrors())
          Column() {
            Row() {
              Text('Configuration Errors')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.foreground)
              Blank()
              Text(`${this.configErrorCount}`)
                .fontSize(11)
                .fontColor(this.mutedColor)
                .margin({ right: 10 })
              Button('×')
                .id('configErrorsCloseButton')
                .fontSize(17)
                .fontColor(this.mutedColor)
                .backgroundColor(Color.Transparent)
                .width(32)
                .height(30)
                .padding(0)
                .onClick(() => this.closeConfigErrors())
            }
            .width('100%')
            .padding({ left: 18, right: 10, top: 12, bottom: 8 })
            Divider().color(this.edgeColor).strokeWidth(1)
            Scroll() {
              Text(this.configErrorsText.length > 0 ? this.configErrorsText : 'Configuration error')
                .fontSize(12)
                .fontColor(this.foreground)
                .width('100%')
                .padding(14)
            }
            .width('100%')
            .constraintSize({ maxHeight: Math.max(220, this.termHeight - 240) })
            .scrollBar(BarState.Auto)
            Row({ space: 8 }) {
              Blank()
              Button('Open Configuration…')
                .fontSize(12)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .height(32)
                .onClick(() => {
                  this.closeConfigErrors();
                  this.openConfigEditor();
                })
              Button('Close')
                .fontSize(12)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .height(32)
                .onClick(() => this.closeConfigErrors())
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 8, bottom: 12 })
          }
          .width(620)
          .constraintSize({ maxWidth: '90%' })
          .backgroundColor(this.overlayBg)
          .borderRadius(14)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 28, color: '#77000000', offsetY: 10 })
        }
        .width('100%')
        .height('100%')
        .id('configErrorsOverlay')
        .focusable(true)
        .onKeyEvent((event: KeyEvent): boolean => {
          if (event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE) {
            this.closeConfigErrors();
            return true;
          }
          return false;
        })
      }

      if (this.inspectorVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#77000000')
            .onClick(() => this.closeInspector())
          Column() {
            Row() {
              Text('Terminal Inspector')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.foreground)
              Blank()
              Button('×')
                .id('inspectorCloseButton')
                .fontSize(17)
                .fontColor(this.mutedColor)
                .backgroundColor(Color.Transparent)
                .width(32)
                .height(30)
                .padding(0)
                .onClick(() => this.closeInspector())
            }
            .width('100%')
            .padding({ left: 18, right: 10, top: 12, bottom: 8 })
            Divider().color(this.edgeColor).strokeWidth(1)
            Scroll() {
              Text(this.inspectorText)
                .fontSize(12)
                .fontColor(this.foreground)
                .width('100%')
                .padding(14)
            }
            .width('100%')
            .constraintSize({ maxHeight: Math.max(260, this.termHeight - 200) })
            .scrollBar(BarState.Auto)
          }
          .width(580)
          .constraintSize({ maxWidth: '88%' })
          .backgroundColor(this.overlayBg)
          .borderRadius(14)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 28, color: '#77000000', offsetY: 10 })
        }
        .width('100%')
        .height('100%')
        .id('inspectorOverlay')
        .focusable(true)
        .onKeyEvent((event: KeyEvent): boolean => {
          if (event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE) {
            this.closeInspector();
            return true;
          }
          return false;
        })
      }

      if (this.tabOverviewVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#77000000')
            .onClick(() => this.closeTabOverview())
          Column() {
            Row() {
              Text('Tab Overview')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.foreground)
              Blank()
              Text(`${this.tabCount} ${this.tabCount === 1 ? 'tab' : 'tabs'}`)
                .fontSize(11)
                .fontColor(this.mutedColor)
                .margin({ right: 12 })
              Button('×')
                .id('tabOverviewCloseButton')
                .fontSize(17)
                .fontColor(this.mutedColor)
                .backgroundColor(Color.Transparent)
                .width(32)
                .height(30)
                .padding(0)
                .onClick(() => this.closeTabOverview())
            }
            .width('100%')
            .padding({ left: 18, right: 10, top: 12, bottom: 8 })
            Divider().color(this.edgeColor).strokeWidth(1)
            if (this.tabCount === 0) {
              Text('No open tabs')
                .fontSize(13)
                .fontColor(this.mutedColor)
                .margin(40)
            } else {
              Scroll() {
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.tabs, (tab: TabInfo, index: number) => {
                    Column() {
                      Row() {
                        Text(`${index + 1}`)
                          .fontSize(10)
                          .fontColor(this.mutedColor)
                          .width(20)
                        Text(tab.title.length > 0 ? tab.title : 'Shell')
                          .fontSize(14)
                          .fontColor(this.foreground)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                        if (tab.bell) {
                          Text('●')
                            .fontSize(9)
                            .fontColor(this.accent)
                            .margin({ left: 4 })
                        }
                      }
                      .width('100%')
                      Text(tab.pwd.length > 0 ? tab.pwd : '~')
                        .fontSize(11)
                        .fontColor(this.mutedColor)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width('100%')
                        .margin({ top: 7 })
                      Row() {
                        Text(`${tab.panes} ${tab.panes === 1 ? 'pane' : 'panes'}`)
                          .fontSize(10)
                          .fontColor(this.mutedColor)
                        if (tab.zoomed) {
                          Text(' · Zoomed')
                            .fontSize(10)
                            .fontColor(this.mutedColor)
                        }
                        if (tab.progressState !== 0) {
                          Text(tab.progress >= 0 ? ` · ${tab.progress}%` : ' · …')
                            .fontSize(10)
                            .fontColor(this.accent)
                        }
                      }
                      .width('100%')
                      .margin({ top: 8 })
                    }
                    .width(220)
                    .height(116)
                    .padding(12)
                    .margin(6)
                    .alignItems(HorizontalAlign.Start)
                    .backgroundColor(index === this.activeTab ? this.chromeActive : this.chromeBg)
                    .borderRadius(10)
                    .border({
                      width: index === this.activeTab ? 2 : 1,
                      color: index === this.activeTab ? this.accent : this.edgeColor
                    })
                    .onClick(() => this.selectTabFromOverview(index))
                  }, (tab: TabInfo, index: number) => `${index}-${tab.title}-${tab.bell ? 1 : 0}-${tab.progressState}-${tab.progress}-${tab.zoomed ? 1 : 0}-${tab.panes}`)
                }
                .padding(10)
                .width('100%')
              }
              .width('100%')
              .constraintSize({ maxHeight: Math.max(220, this.termHeight - 170) })
              .scrollBar(BarState.Auto)
            }
          }
          .width('80%')
          .constraintSize({ maxWidth: 760, maxHeight: Math.max(280, this.termHeight - 80) })
          .backgroundColor(this.overlayBg)
          .borderRadius(14)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 28, color: '#77000000', offsetY: 10 })
        }
        .width('100%')
        .height('100%')
        .id('tabOverviewOverlay')
        .focusable(true)
        .onKeyEvent((event: KeyEvent): boolean => {
          if (event.type === KeyType.Down && event.keyCode === KeyCode.KEYCODE_ESCAPE) {
            this.closeTabOverview();
            return true;
          }
          return false;
        })
      }

      if (this.contextMenuVisible) {
        Stack({ alignContent: Alignment.TopStart }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#01000000')
            .onClick(() => {
              this.closeContextMenu();
              this.focusTerminal();
            })
          Column() {
            this.ContextRow('Copy', 'copy')
            this.ContextRow('Paste', 'paste')
            this.ContextRow('Select All', 'select-all')
            this.ContextRow('Find Selection', 'find-selection')
            this.MenuSeparator()
            this.ContextRow('New Split Right', 'new-split-right')
            this.ContextRow('New Split Down', 'new-split-down')
            this.ContextRow('Toggle Split Zoom', 'toggle-split-zoom')
            this.ContextRow('Close Split', 'close-pane')
            this.MenuSeparator()
            this.ContextRow('Clear Screen', 'clear-screen')
            this.ContextRow('Reset Terminal', 'reset-terminal')
            this.ContextRow('Reload Configuration', 'reload-config')
          }
          .width(230)
          .backgroundColor(this.overlayBg)
          .borderRadius(9)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 18, color: '#66000000', offsetY: 6 })
          .position({ x: this.contextX, y: this.chromeTopOffset() + this.contextY })
        }
        .width('100%')
        .height('100%')
      }

      if (this.clipboardConfirmVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#77000000')
          Column() {
            Text(this.clipboardHeading())
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.foreground)
            if (this.clipboardDetail().length > 0) {
              Text(this.clipboardDetail())
                .fontSize(12)
                .fontColor(this.mutedColor)
                .margin({ top: 8 })
                .width('100%')
            }
            Text(this.clipboardPreview.length > 0 ? this.clipboardPreview : '(empty clipboard)')
              .fontSize(12)
              .fontColor(this.mutedColor)
              .margin({ top: 12 })
              .maxLines(8)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .padding(10)
              .backgroundColor(this.chromeBg)
              .borderRadius(6)
              .border({ width: 1, color: this.edgeColor })
            if (this.clipboardCanRemember) {
              Button(this.clipboardRemember ? 'Remember: On' : 'Remember')
                .id('clipboardRememberButton')
                .fontSize(12)
                .fontColor(this.clipboardRemember ? '#ffffff' : this.foreground)
                .backgroundColor(this.clipboardRemember ? this.accent : this.chromeActive)
                .margin({ top: 10 })
                .onClick(() => {
                  this.clipboardRemember = !this.clipboardRemember;
                })
            }
            Row({ space: 10 }) {
              Blank()
              Button('Deny')
                .id('clipboardDenyButton')
                .fontSize(13)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .onClick(() => this.finishClipboard(false))
              Button('Allow')
                .id('clipboardAllowButton')
                .fontSize(13)
                .fontColor('#ffffff')
                .backgroundColor(this.accent)
                .onClick(() => this.finishClipboard(true))
            }
            .width('100%')
            .margin({ top: 16 })
          }
          .width(460)
          .padding(18)
          .backgroundColor(this.overlayBg)
          .borderRadius(12)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 26, color: '#77000000', offsetY: 10 })
        }
        .width('100%')
        .height('100%')
      }

      if (this.closeConfirmVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#77000000')
          Column() {
            Text(this.closeConfirmHeading())
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.foreground)
            Text(this.closeConfirmTitle.length > 0
              ? `"${this.closeConfirmTitle}" is still running.`
              : 'A process is still running.')
              .fontSize(12)
              .fontColor(this.mutedColor)
              .margin({ top: 12 })
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('Closing will terminate the running process.')
              .fontSize(12)
              .fontColor(this.mutedColor)
              .margin({ top: 6 })
            Row({ space: 10 }) {
              Blank()
              Button('Cancel')
                .id('closeConfirmDenyButton')
                .fontSize(13)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .onClick(() => this.finishCloseConfirm(false))
              Button(this.closeConfirmAction())
                .id('closeConfirmAllowButton')
                .fontSize(13)
                .fontColor('#ffffff')
                .backgroundColor('#d9534f')
                .onClick(() => this.finishCloseConfirm(true))
            }
            .width('100%')
            .margin({ top: 18 })
          }
          .width(400)
          .padding(18)
          .backgroundColor(this.overlayBg)
          .borderRadius(12)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 26, color: '#77000000', offsetY: 10 })
        }
        .width('100%')
        .height('100%')
      }

      if (this.urlConfirmVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#77000000')
            .onClick(() => this.finishUrlConfirm(false))
          Column() {
            Text('Open External Link?')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.foreground)
            Text(this.urlConfirmUrl)
              .id('urlConfirmText')
              .fontSize(12)
              .fontColor(this.mutedColor)
              .margin({ top: 12 })
              .maxLines(4)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .padding(10)
              .backgroundColor(this.chromeBg)
              .borderRadius(6)
              .border({ width: 1, color: this.edgeColor })
            Text('This link will open outside Ghostty. The origin will be remembered for this session.')
              .fontSize(11)
              .fontColor(this.mutedColor)
              .margin({ top: 10 })
              .width('100%')
            Row({ space: 10 }) {
              Blank()
              Button('Cancel')
                .id('urlConfirmCancelButton')
                .fontSize(13)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .onClick(() => this.finishUrlConfirm(false))
              Button('Open Link')
                .id('urlConfirmOpenButton')
                .fontSize(13)
                .fontColor('#ffffff')
                .backgroundColor(this.accent)
                .onClick(() => this.finishUrlConfirm(true))
            }
            .width('100%')
            .margin({ top: 16 })
          }
          .width(480)
          .padding(18)
          .backgroundColor(this.overlayBg)
          .borderRadius(12)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 26, color: '#77000000', offsetY: 10 })
        }
        .width('100%')
        .height('100%')
      }

      if (this.renameVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#77000000')
            .onClick(() => {
              this.renameVisible = false;
              this.focusTerminal();
            })
          Column() {
            Text(this.renameKind === 'tab' ? 'Set Tab Title' : this.renameKind === 'window' ? 'Set Window Title' : 'Set Surface Title')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.foreground)
              .width('100%')
            TextInput({ text: this.renameValue, placeholder: 'Title' })
              .id('renameInput')
              .fontSize(13)
              .fontColor(this.foreground)
              .placeholderColor(this.mutedColor)
              .backgroundColor(this.chromeBg)
              .borderRadius(6)
              .margin({ top: 12 })
              .onChange((value: string) => {
                this.renameValue = value;
              })
              .onSubmit(() => this.applyRename())
            Row({ space: 10 }) {
              Blank()
              Button('Cancel')
                .fontSize(13)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .onClick(() => {
                  this.renameVisible = false;
                  this.focusTerminal();
                })
              Button('Save')
                .id('renameSaveButton')
                .fontSize(13)
                .fontColor('#ffffff')
                .backgroundColor(this.accent)
                .onClick(() => this.applyRename())
            }
            .width('100%')
            .margin({ top: 14 })
          }
          .width(380)
          .padding(18)
          .backgroundColor(this.overlayBg)
          .borderRadius(12)
          .border({ width: 1, color: this.edgeColor })
        }
        .width('100%')
        .height('100%')
      }

      if (this.configEditorVisible) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#77000000')
          Column() {
            Row() {
              Text('Ghostty Configuration')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.foreground)
              Blank()
              Text(this.configPath)
                .fontSize(10)
                .fontColor(this.mutedColor)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 380 })
            }
            .width('100%')
            TextArea({ text: this.configText, placeholder: '# Ghostty config' })
              .id('configTextArea')
              .fontSize(12)
              .fontColor(this.foreground)
              .placeholderColor(this.mutedColor)
              .backgroundColor(this.chromeBg)
              .borderRadius(7)
              .layoutWeight(1)
              .width('100%')
              .margin({ top: 12, bottom: 12 })
              .onChange((value: string) => {
                this.configText = value;
              })
            Row({ space: 10 }) {
              Text('Saving reloads the running terminal.')
                .fontSize(10)
                .fontColor(this.mutedColor)
              Blank()
              Button('Open Externally')
                .id('configOpenExternalButton')
                .fontSize(13)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .onClick(() => this.openConfigExternally())
              Button('Cancel')
                .fontSize(13)
                .fontColor(this.foreground)
                .backgroundColor(this.chromeActive)
                .onClick(() => {
                  this.configEditorVisible = false;
                  this.focusTerminal();
                })
              Button('Save & Reload')
                .id('configSaveButton')
                .fontSize(13)
                .fontColor('#ffffff')
                .backgroundColor(this.accent)
                .onClick(() => this.saveConfig())
            }
            .width('100%')
          }
          .width('86%')
          .height('84%')
          .padding(18)
          .backgroundColor(this.overlayBg)
          .borderRadius(12)
          .border({ width: 1, color: this.edgeColor })
          .shadow({ radius: 26, color: '#77000000', offsetY: 10 })
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.transparentBackground ? Color.Transparent : this.bgMain)
  }

  private updateScrollbarFromState(): void {
    try {
      const raw = terminal.state();
      if (raw.length === 0) {
        return;
      }
      const st = JSON.parse(raw) as GhosttyState;
      this.updateScrollbar(st.scrollbar);
    } catch (error) {
    }
  }
}
