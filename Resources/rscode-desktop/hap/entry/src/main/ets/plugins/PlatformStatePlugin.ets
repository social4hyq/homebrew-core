import accessibility from "@ohos.accessibility";
import batteryInfo from "@ohos.batteryInfo";
import commonEventManager from "@ohos.commonEventManager";
import connection from "@ohos.net.connection";
import screenLock from "@ohos.screenLock";
import settings from "@ohos.settings";
import thermal from "@ohos.thermal";
import { BusinessError } from "@kit.BasicServicesKit";
import {
  AsyncPluginBase,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgePluginHookContext,
  BridgeTypedValue,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "rscode.platform-state";
const SNAPSHOT_REQUEST_TYPE = "rscode.platform-state.SnapshotRequest";
const SNAPSHOT_RESPONSE_TYPE = "rscode.platform-state.SnapshotResponse";
const CHANGED_EVENT_TYPE = "rscode.platform-state.ChangedEvent";

class SnapshotResponse {
  readonly onBattery: boolean;
  readonly thermalLevel: number;
  readonly screenLocked: boolean;
  readonly screenReader: boolean;
  readonly animationsDisabled: boolean;
  readonly metered: boolean;

  constructor(
    onBattery: boolean,
    thermalLevel: number,
    screenLocked: boolean,
    screenReader: boolean,
    animationsDisabled: boolean,
    metered: boolean,
  ) {
    this.onBattery = onBattery;
    this.thermalLevel = thermalLevel;
    this.screenLocked = screenLocked;
    this.screenReader = screenReader;
    this.animationsDisabled = animationsDisabled;
    this.metered = metered;
  }
}

export class PlatformStatePlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ability"];

  private active = false;
  private subscriber: commonEventManager.CommonEventSubscriber | null = null;
  private netConnection: connection.NetConnection | null = null;
  private onBattery = false;
  private thermalLevel = 1;
  private screenLocked = false;
  private screenReader = false;
  private animationsDisabled = false;
  private metered = false;

  private readonly onScreenReaderChange = (_enabled: boolean): void => {
    this.refreshScreenReader();
  };

  private readonly onAccessibilityChange = (_enabled: boolean): void => {
    this.refreshScreenReader();
  };

  private readonly onAnimationReduceChange = (enabled: boolean): void => {
    if (this.animationsDisabled === enabled) {
      return;
    }
    this.animationsDisabled = enabled;
    this.emitAccessibility();
  };

  private readonly onNetCapabilitiesChange = (info: connection.NetCapabilityInfo): void => {
    this.applyNetCapabilities(info.netCap);
  };

  private readonly onNetAvailable = (_handle: connection.NetHandle): void => {
    this.refreshNetwork();
  };

  private readonly onNetLost = (_handle: connection.NetHandle): void => {
    this.refreshNetwork();
  };

  private readonly onNetUnavailable = (): void => {
    this.setMetered(false);
  };

  onInstall(_context: BridgePluginHookContext): void {
    if (this.active) {
      return;
    }
    this.active = true;
    this.refreshBattery();
    this.refreshThermal();
    this.refreshScreenReader();
    this.refreshAnimations();
    this.refreshNetwork();
    this.subscribeCommonEvents();
    this.subscribeAccessibility();
    this.subscribeNetwork();
    this.refreshScreenLock();
    this.emitSnapshot();
  }

  async onDispose(): Promise<void> {
    this.active = false;
    try {
      accessibility.off("screenReaderStateChange", this.onScreenReaderChange);
      accessibility.off("accessibilityStateChange", this.onAccessibilityChange);
      accessibility.offAnimationReduceStateChange(this.onAnimationReduceChange);
    } catch (error) {
      console.warn(`[PlatformState] accessibility unregister failed: ${String(error)}`);
    }
    if (this.netConnection !== null) {
      const net = this.netConnection;
      this.netConnection = null;
      try {
        net.unregister((error: BusinessError): void => {
          if (error) {
            console.warn(`[PlatformState] network unregister failed: ${String(error)}`);
          }
        });
      } catch (error) {
        console.warn(`[PlatformState] network unregister failed: ${String(error)}`);
      }
    }
    if (this.subscriber !== null) {
      const subscriber = this.subscriber;
      this.subscriber = null;
      await new Promise<void>((resolve) => {
        try {
          commonEventManager.unsubscribe(subscriber, (error): void => {
            if (error) {
              console.warn(`[PlatformState] common event unregister failed: ${String(error)}`);
            }
            resolve();
          });
        } catch (error) {
          console.warn(`[PlatformState] common event unregister failed: ${String(error)}`);
          resolve();
        }
      });
    }
  }

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("Platform state bridge session is no longer active");
    }
    if (action === "snapshot") {
      expectBridgeRequestType(payload, this.id, action, SNAPSHOT_REQUEST_TYPE);
      this.refreshBattery();
      this.refreshThermal();
      this.refreshScreenReader();
      this.refreshAnimations();
      this.refreshNetwork();
      try {
        this.screenLocked = await screenLock.isScreenLocked();
      } catch (error) {
        console.warn(`[PlatformState] screen lock query failed: ${String(error)}`);
      }
      return {
        typeName: SNAPSHOT_RESPONSE_TYPE,
        value: new SnapshotResponse(
          this.onBattery,
          this.thermalLevel,
          this.screenLocked,
          this.screenReader,
          this.animationsDisabled,
          this.metered,
        ),
      };
    }
    throw new Error(`Unsupported ${this.id} action '${action}'`);
  }

  private subscribeCommonEvents(): void {
    const info: commonEventManager.CommonEventSubscribeInfo = {
      events: [
        commonEventManager.Support.COMMON_EVENT_SCREEN_OFF,
        commonEventManager.Support.COMMON_EVENT_SCREEN_ON,
        commonEventManager.Support.COMMON_EVENT_ENTER_FORCE_SLEEP,
        commonEventManager.Support.COMMON_EVENT_EXIT_FORCE_SLEEP,
        commonEventManager.Support.COMMON_EVENT_SCREEN_LOCKED,
        commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED,
        commonEventManager.Support.COMMON_EVENT_SHUTDOWN,
        commonEventManager.Support.COMMON_EVENT_BATTERY_CHANGED,
        commonEventManager.Support.COMMON_EVENT_POWER_CONNECTED,
        commonEventManager.Support.COMMON_EVENT_POWER_DISCONNECTED,
        commonEventManager.Support.COMMON_EVENT_THERMAL_LEVEL_CHANGED,
      ],
    };
    commonEventManager
      .createSubscriber(info)
      .then(async (subscriber): Promise<void> => {
        if (!this.active) {
          await this.unsubscribeSubscriber(subscriber);
          return;
        }
        this.subscriber = subscriber;
        commonEventManager.subscribe(subscriber, (error, data) => {
          if (error) {
            console.warn(`[PlatformState] common event failed: ${String(error)}`);
            return;
          }
          const event = data.event;
          if (
            event === commonEventManager.Support.COMMON_EVENT_SCREEN_OFF ||
            event === commonEventManager.Support.COMMON_EVENT_ENTER_FORCE_SLEEP
          ) {
            this.emit("suspend");
          } else if (
            event === commonEventManager.Support.COMMON_EVENT_SCREEN_ON ||
            event === commonEventManager.Support.COMMON_EVENT_EXIT_FORCE_SLEEP
          ) {
            this.emit("resume");
            this.refreshScreenLock();
          } else if (event === commonEventManager.Support.COMMON_EVENT_SHUTDOWN) {
            this.emit("shutdown");
          } else if (event === commonEventManager.Support.COMMON_EVENT_SCREEN_LOCKED) {
            this.setScreenLocked(true);
          } else if (
            event === commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED ||
            event === commonEventManager.Support.COMMON_EVENT_USER_PRESENT
          ) {
            this.setScreenLocked(false);
          } else if (
            event === commonEventManager.Support.COMMON_EVENT_BATTERY_CHANGED ||
            event === commonEventManager.Support.COMMON_EVENT_POWER_CONNECTED ||
            event === commonEventManager.Support.COMMON_EVENT_POWER_DISCONNECTED
          ) {
            this.refreshBattery();
          } else if (event === commonEventManager.Support.COMMON_EVENT_THERMAL_LEVEL_CHANGED) {
            this.refreshThermal();
          }
        });
      })
      .catch((error: Error) => {
        console.warn(`[PlatformState] common event registration failed: ${String(error)}`);
      });
  }

  private unsubscribeSubscriber(subscriber: commonEventManager.CommonEventSubscriber): Promise<void> {
    return new Promise<void>((resolve) => {
      try {
        commonEventManager.unsubscribe(subscriber, (error): void => {
          if (error) {
            console.warn(`[PlatformState] common event unregister failed: ${String(error)}`);
          }
          resolve();
        });
      } catch (error) {
        console.warn(`[PlatformState] common event unregister failed: ${String(error)}`);
        resolve();
      }
    });
  }

  private subscribeAccessibility(): void {
    try {
      accessibility.on("screenReaderStateChange", this.onScreenReaderChange);
    } catch (error) {
      console.warn(`[PlatformState] screen reader listener failed: ${String(error)}`);
    }
    try {
      accessibility.on("accessibilityStateChange", this.onAccessibilityChange);
    } catch (error) {
      console.warn(`[PlatformState] accessibility listener failed: ${String(error)}`);
    }
    try {
      accessibility.onAnimationReduceStateChange(this.onAnimationReduceChange);
    } catch (error) {
      console.warn(`[PlatformState] animation reduce listener failed: ${String(error)}`);
    }
  }

  private subscribeNetwork(): void {
    try {
      const net = connection.createNetConnection();
      this.netConnection = net;
      net.on("netCapabilitiesChange", this.onNetCapabilitiesChange);
      net.on("netAvailable", this.onNetAvailable);
      net.on("netLost", this.onNetLost);
      net.on("netUnavailable", this.onNetUnavailable);
      net.register((error: BusinessError): void => {
        if (error) {
          console.warn(`[PlatformState] network registration failed: ${String(error)}`);
          return;
        }
        this.refreshNetwork();
      });
    } catch (error) {
      console.warn(`[PlatformState] network listener failed: ${String(error)}`);
    }
  }

  private refreshBattery(): void {
    let value = false;
    try {
      if (batteryInfo.isBatteryPresent) {
        value = batteryInfo.pluggedType === batteryInfo.BatteryPluggedType.NONE;
      }
    } catch (error) {
      console.warn(`[PlatformState] battery query failed: ${String(error)}`);
      return;
    }
    if (this.onBattery === value) {
      return;
    }
    this.onBattery = value;
    this.emit("battery", value);
  }

  private refreshThermal(): void {
    let level = this.thermalLevel;
    try {
      level = thermal.getLevel();
    } catch (error) {
      console.warn(`[PlatformState] thermal query failed: ${String(error)}`);
      return;
    }
    if (this.thermalLevel === level) {
      return;
    }
    this.thermalLevel = level;
    this.emit("thermal", undefined, level);
  }

  private refreshScreenReader(): void {
    let value = this.screenReader;
    try {
      value = accessibility.isScreenReaderOpenSync();
    } catch (error) {
      try {
        value = accessibility.isOpenAccessibilitySync();
      } catch (inner) {
        console.warn(`[PlatformState] accessibility query failed: ${String(inner)}`);
        return;
      }
    }
    if (this.screenReader === value) {
      return;
    }
    this.screenReader = value;
    this.emitAccessibility();
  }

  private refreshAnimations(): void {
    let value = this.animationsDisabled;
    try {
      value = accessibility.isAnimationReduceEnabledSync();
    } catch (error) {
      try {
        const context = this.getContext().abilityContext;
        const scale = settings.getValueSync(context, settings.display.ANIMATOR_DURATION_SCALE, "1");
        value = scale === "0";
      } catch (inner) {
        console.warn(`[PlatformState] animation reduce query failed: ${String(inner)}`);
        return;
      }
    }
    if (this.animationsDisabled === value) {
      return;
    }
    this.animationsDisabled = value;
    this.emitAccessibility();
  }

  private refreshScreenLock(): void {
    try {
      screenLock
        .isScreenLocked()
        .then((locked: boolean): void => {
          this.setScreenLocked(locked);
        })
        .catch((error: BusinessError): void => {
          console.warn(`[PlatformState] screen lock query failed: ${String(error)}`);
        });
    } catch (error) {
      console.warn(`[PlatformState] screen lock query failed: ${String(error)}`);
    }
  }

  private setScreenLocked(locked: boolean): void {
    if (!this.active || this.screenLocked === locked) {
      return;
    }
    this.screenLocked = locked;
    this.emit(locked ? "screen-locked" : "screen-unlocked", undefined, undefined, locked);
  }

  private refreshNetwork(): void {
    try {
      const handle = connection.getDefaultNetSync();
      if (!handle || handle.netId === 0) {
        this.setMetered(false);
        return;
      }
      const capabilities = connection.getNetCapabilitiesSync(handle);
      this.applyNetCapabilities(capabilities);
    } catch (error) {
      console.warn(`[PlatformState] network query failed: ${String(error)}`);
    }
  }

  private applyNetCapabilities(capabilities: connection.NetCapabilities | undefined): void {
    if (!capabilities) {
      return;
    }
    const caps = capabilities.networkCap ?? [];
    let metered = false;
    if (!caps.includes(connection.NetCap.NET_CAPABILITY_NOT_METERED)) {
      metered =
        capabilities.bearerTypes !== undefined &&
        capabilities.bearerTypes.includes(connection.NetBearType.BEARER_CELLULAR);
    }
    this.setMetered(metered);
  }

  private setMetered(metered: boolean): void {
    if (!this.active || this.metered === metered) {
      return;
    }
    this.metered = metered;
    this.emit("network", undefined, undefined, undefined, undefined, undefined, metered);
  }

  private emitAccessibility(): void {
    this.emit(
      "accessibility",
      undefined,
      undefined,
      undefined,
      this.screenReader,
      this.animationsDisabled,
    );
  }

  private emitSnapshot(): void {
    this.emit(
      "snapshot",
      this.onBattery,
      this.thermalLevel,
      this.screenLocked,
      this.screenReader,
      this.animationsDisabled,
      this.metered,
    );
  }

  private emit(
    kind: string,
    onBattery?: boolean,
    thermalLevel?: number,
    screenLocked?: boolean,
    screenReader?: boolean,
    animationsDisabled?: boolean,
    metered?: boolean,
  ): void {
    if (!this.active) {
      return;
    }
    try {
      const context = this.getContext();
      if (!context.isActive()) {
        return;
      }
      context.invokeNativeSync("state-changed", CHANGED_EVENT_TYPE, "std.bool", {
        kind,
        onBattery,
        thermalLevel,
        screenLocked,
        screenReader,
        animationsDisabled,
        metered,
      });
    } catch (error) {
      console.warn(`[PlatformState] state dispatch failed: ${String(error)}`);
    }
  }
}
