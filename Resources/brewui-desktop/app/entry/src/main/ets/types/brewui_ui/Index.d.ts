/* brewui-ui OHOS napi module */
export interface BrewUiModule {
  init(...args: unknown[]): unknown
  render(...args: unknown[]): unknown
  dispose(...args: unknown[]): unknown
}
export const init: (...args: unknown[]) => unknown
export function render(...args: unknown[]): unknown
export function dispose(...args: unknown[]): unknown
