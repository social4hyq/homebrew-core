import { notificationManager } from "@kit.NotificationKit";
import {
  AsyncPluginBase,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
} from "@ohos-rs/ability";

const BADGE_REQUEST_TYPE = "std.string";
const ACKNOWLEDGEMENT_TYPE = "std.bool";

/**
 * Applies Herdr's `setBadge(text)` to the HarmonyOS app icon badge. The badge
 * is numeric on HarmonyOS, so a numeric label is used as-is and any other
 * non-empty label shows a one-item dot badge.
 */
export class BadgePlugin extends AsyncPluginBase {
  readonly id = "ohos.badge";
  readonly requires: BridgeContextRequirement[] = [];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (action !== "set") {
      throw new Error(`Unsupported ${this.id} action '${action}'`);
    }
    if (payload.typeName !== BADGE_REQUEST_TYPE) {
      throw new Error(`${this.id}.${action} requires bridge type ${BADGE_REQUEST_TYPE}`);
    }
    const text = payload.value as string;
    if (typeof text !== "string") {
      throw new Error(`${this.id}.${action} requires badge text`);
    }
    const trimmed = text.trim();
    let count = 0;
    if (trimmed.length > 0) {
      const digits = trimmed.match(/\d+/);
      count = digits ? Number.parseInt(digits[0], 10) : 1;
      if (!Number.isFinite(count) || count < 0) {
        count = 0;
      }
    }
    await notificationManager.setBadgeNumber(count);
    return { typeName: ACKNOWLEDGEMENT_TYPE, value: true };
  }
}
