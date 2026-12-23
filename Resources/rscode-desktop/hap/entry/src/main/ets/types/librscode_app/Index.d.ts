/* RSCode OHOS napi module */
export declare function init(bindings: object, bridgeOwner: string, context?: AbilityInitContext): ApplicationLifecycle;
export declare function startDesktop(): void;
export declare function onBridgeLifecycle(kind: string): void;
export declare function setLaunchWant(json: string): void;
export declare function handleNewWant(json: string): void;
export interface AbilityInitContext {
  basePath?: string
  prefPath?: string
  preferredLocales?: string
  moduleName?: string
  sdkApiVersion?: number
  distributionOSApiVersion?: number
}
export interface ApplicationLifecycle {
  bridgePlugins: Array<object>
  environmentCallback: object
  windowStageEventCallback: object
  keyboardEventCallback: object
}
