import { BusinessError } from "@kit.BasicServicesKit";
import { media } from "@kit.MediaKit";
import {
  AsyncPluginBase,
  BridgeCallContext,
  BridgeContextRequirement,
  BridgePluginHookContext,
  BridgeTypedValue,
} from "@ohos-rs/ability";

const PLAY_REQUEST_TYPE = "std.bytes";
const ACKNOWLEDGEMENT_TYPE = "std.bool";

/**
 * Plays the app's attention sounds. The HAP sandbox cannot run a command-line
 * player, so playback stays in-process through an AVPlayer; Rust sends the
 * file bytes because the sound may live outside the app sandbox.
 */
export class AudioPlugin extends AsyncPluginBase {
  readonly id = "ohos.audio";
  readonly requires: BridgeContextRequirement[] = [];
  private readonly players: Set<media.AVPlayer> = new Set();

  async invokeAsync(
    action: string,
    payload: BridgeTypedValue,
    _context: BridgeCallContext,
  ): Promise<BridgeTypedValue> {
    if (action !== "play") {
      throw new Error(`Unsupported ${this.id} action '${action}'`);
    }
    if (payload.typeName !== PLAY_REQUEST_TYPE) {
      throw new Error(`${this.id}.${action} requires bridge type ${PLAY_REQUEST_TYPE}`);
    }
    const bytes = payload.value as Uint8Array;
    if (bytes === undefined || bytes === null || bytes.length === 0) {
      throw new Error(`${this.id}.${action} requires non-empty sound data`);
    }
    await this.play(bytes);
    return { typeName: ACKNOWLEDGEMENT_TYPE, value: true };
  }

  private async play(bytes: Uint8Array): Promise<void> {
    const player = await media.createAVPlayer();
    this.players.add(player);
    let released = false;
    const release = () => {
      if (released) {
        return;
      }
      released = true;
      this.players.delete(player);
      player.release().catch((_error: BusinessError): void => {});
    };
    player.on("error", (_error: BusinessError): void => release());
    player.on("stateChange", (state: media.AVPlayerState) => {
      if (state === "initialized") {
        player.prepare().catch((_error: BusinessError): void => { release(); });
      } else if (state === "prepared") {
        player.play().catch((_error: BusinessError): void => { release(); });
      } else if (state === "completed") {
        release();
      }
    });
    const size = bytes.length;
    player.dataSrc = {
      fileSize: size,
      callback: (buffer: ArrayBuffer, length: number, pos?: number): number => {
        const start = pos ?? 0;
        if (start >= size) {
          return -1;
        }
        const count = Math.min(length, size - start);
        new Uint8Array(buffer).set(bytes.subarray(start, start + count));
        return count;
      },
    };
  }

  onDispose(_context: BridgePluginHookContext): void {
    for (const player of this.players) {
      player.release().catch((_error: BusinessError): void => {});
    }
    this.players.clear();
  }
}
