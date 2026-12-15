interface NativeHotkeyRegistration {
  portableText: string;
  preKeys: number[];
  finalKey: number;
}

interface NativeUserFileExport {
  id: number;
  sourcePath: string;
  uri: string;
}

interface NativeUserFileSavePickerRequest {
  id: number;
  suggestedName: string;
  suffixChoices: Array<string>;
}

interface NativeTrayState {
  enabled: boolean;
  leftClickAction: string;
  middleClickAction: string;
  menuVersion: number;
  iconVersion: number;
}

interface NativeTrayMenuItem {
  menuCode: string;
  title: string;
  needsForeground: boolean;
  isCapture: boolean;
}

interface NativeTrayNotification {
  id: number;
  title: string;
  body: string;
  severity: string;
}

declare const snowShotNative: {
  registerNativeWindow(id: number, present: boolean): void;
  setFocusedWindowForCapture(id: number, x: number, y: number, width: number, height: number,
    displayId: number): void;
  getTrayEnabled(): boolean;
  setTrayAvailable(available: boolean): void;
  getTrayState(): NativeTrayState;
  getTrayMenu(): Array<Array<NativeTrayMenuItem>>;
  getTrayIconPng(): ArrayBuffer | undefined;
  activateTrayClick(clickType: string, capture?: boolean): void;
  activateTrayMenu(menuCode: string, capture?: boolean): void;
  takePendingNotifications(): Array<NativeTrayNotification>;
  restoreMainWindow(): void;
  quitFromTray(): void;
  hideMainWindowForHotkey(): void;
  getRegisteredHotkeys(): Array<NativeHotkeyRegistration>;
  activateHotkey(portableText: string): void;
  parseShortcut(portableText: string): NativeHotkeyRegistration | null;
  rejectHotkeyRegistration(portableText: string, errorCode: number): void;
  takePendingUserFileExports(): Array<NativeUserFileExport>;
  completeUserFileExport(id: number, succeeded: boolean, error?: string): boolean;
  takePendingUserFileSavePickers(): Array<NativeUserFileSavePickerRequest>;
  completeUserFileSavePicker(id: number, uri: string, suffixIndex: number, error?: string): boolean;
};

export default snowShotNative;
