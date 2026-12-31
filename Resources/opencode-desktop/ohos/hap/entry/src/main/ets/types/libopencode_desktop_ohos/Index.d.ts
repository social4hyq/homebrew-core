export declare function onBackPressIntercept(): boolean
export declare function init(bindings: object, bridgeOwner: string, context?: object): object
export declare function startDesktop(bundledCli: string, bundledHex: string): void
export declare function hexEnabled(): boolean
export declare function disposeBridge(bridgeOwner: string): void
export declare function onBridgeSyncEvent(pluginId: string, event: string, requestTypeName: string, responseTypeName: string, value: unknown): unknown
export declare function onBridgeLifecycle(kind: string): void
export declare function render(slot: NodeContent, renderOwner: string, nativeWindowId?: number): void
export declare function renderWindow(slot: NodeContent, renderOwner: string, windowId: number, nativeWindowId?: number): void
export declare function notifyNativeWindowClose(windowId: number): void
export declare function disposeRender(renderOwner: string): void
export declare function disposeAllRenders(): void
export declare function requestUcMenuModel(): boolean
export declare function takeUcMenuModel(): string
export declare function runUcMenuItem(id: string): boolean
export declare function requestUcTheme(): boolean
export declare function takeUcTheme(): string
export declare function setSystemDark(dark: boolean): void
