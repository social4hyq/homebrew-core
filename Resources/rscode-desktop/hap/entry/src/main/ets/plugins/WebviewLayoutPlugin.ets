import {
  AsyncPluginBase,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgeTypedValue,
  expectBridgeRequestType,
} from "@ohos-rs/ability";

const PLUGIN_ID = "rscode.webview-layout";
const BOUNDS_REQUEST_TYPE = "rscode.webview-layout.BoundsRequest";
const EMPTY_REQUEST_TYPE = "rscode.webview-layout.EmptyRequest";
const ACKNOWLEDGEMENT_TYPE = "rscode.webview-layout.Acknowledgement";

interface BoundsRequest {
  handle: number;
  x: number;
  y: number;
  width: number;
  height: number;
  visible: boolean;
  interactive: boolean;
}

class LayoutAcknowledgement {
  readonly accepted: boolean;

  constructor(accepted: boolean) {
    this.accepted = accepted;
  }
}

/**
 * Sizes and clips the `ohos.node` container that hosts a WebView FrameNode. The webview
 * plugin always lays its Web out at 100% of its parent, so the container's bounds are
 * the viewport in GPUI window coordinates (vp).
 */
export class WebviewLayoutPlugin extends AsyncPluginBase {
  readonly id = PLUGIN_ID;
  readonly requires: BridgeContextRequirement[] = ["ui-context"];

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (!context.isActive()) {
      throw new Error("WebView layout bridge session is no longer active");
    }
    if (action === "set-bounds") {
      expectBridgeRequestType(payload, this.id, action, BOUNDS_REQUEST_TYPE);
      const request = payload.value as BoundsRequest;
      try {
        const node = context.getFrameNode(request.handle);
        const attribute = node.commonAttribute;
        attribute.width(Math.max(1, request.width));
        attribute.height(Math.max(1, request.height));
        attribute.position({ x: request.x, y: request.y });
        attribute.clip(true);
        attribute.hitTestBehavior(request.visible && request.interactive ? HitTestMode.Default : HitTestMode.BLOCK_DESCENDANTS);
        attribute.visibility(request.visible ? Visibility.Visible : Visibility.Hidden);
        return {
          typeName: ACKNOWLEDGEMENT_TYPE,
          value: new LayoutAcknowledgement(true),
        };
      } catch (error) {
        console.warn(`[WebviewLayout] set-bounds failed: ${String(error)}`);
        return {
          typeName: ACKNOWLEDGEMENT_TYPE,
          value: new LayoutAcknowledgement(false),
        };
      }
    }
    if (action === "clear-focus") {
      expectBridgeRequestType(payload, this.id, action, EMPTY_REQUEST_TYPE);
      try {
        context.getUIContext().getFocusController().clearFocus();
        return {
          typeName: ACKNOWLEDGEMENT_TYPE,
          value: new LayoutAcknowledgement(true),
        };
      } catch (error) {
        console.warn(`[WebviewLayout] clear-focus failed: ${String(error)}`);
        return {
          typeName: ACKNOWLEDGEMENT_TYPE,
          value: new LayoutAcknowledgement(false),
        };
      }
    }
    throw new Error(`Unsupported ${this.id} action '${action}'`);
  }
}
