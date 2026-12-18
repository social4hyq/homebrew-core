'use strict';

// Electron OHOS's nativeTheme bridge does not forward system color changes.
// Read the ArkTS color mode and mirror it through Electron's forced theme
// source while keeping the application's requested mode (system/light/dark).

const COLOR_MODE_DARK = 0;
const COLOR_MODE_LIGHT = 1;

function findPropertyDescriptor(object, name) {
  let current = object;
  while (current) {
    const descriptor = Object.getOwnPropertyDescriptor(current, name);
    if (descriptor) return descriptor;
    current = Object.getPrototypeOf(current);
  }
  return undefined;
}

function parseColorMode(result) {
  const value = result && typeof result === 'object' && 'value' in result ? result.value : result;
  if (value === COLOR_MODE_DARK || value === '0' || value === 'dark') return 'dark';
  if (value === COLOR_MODE_LIGHT || value === '1' || value === 'light') return 'light';
  return null;
}

function installSystemThemeBridge(options = {}) {
  let electron = options.electron;
  if (!electron) {
    try { electron = require('electron'); } catch { electron = {}; }
  }
  const nativeTheme = options.nativeTheme || electron?.nativeTheme;
  const systemPreferences = options.systemPreferences || electron?.systemPreferences;
  if (!nativeTheme) return () => {};

  const log = typeof options.log === 'function' ? options.log : () => {};
  const intervalMs = Number.isFinite(options.intervalMs) ? options.intervalMs : 500;
  const retryMs = Number.isFinite(options.retryMs) ? options.retryMs : 100;
  const timeoutMs = Number.isFinite(options.timeoutMs) ? options.timeoutMs : 300;
  const setTimeoutFn = options.setTimeout || setTimeout;
  const clearTimeoutFn = options.clearTimeout || clearTimeout;

  const querySystemColorMode = typeof options.querySystemColorMode === 'function'
    ? options.querySystemColorMode
    : () => {
      if (!systemPreferences || typeof systemPreferences.callArkTSFunction !== 'function') {
        return Promise.resolve(null);
      }
      return systemPreferences.callArkTSFunction(
        'NativeThemeAdapter.GetSystemColorMode', 'number', [],
      );
    };

  const descriptor = findPropertyDescriptor(nativeTheme, 'themeSource');
  const nativeGet = typeof descriptor?.get === 'function' ? descriptor.get : null;
  const nativeSet = typeof descriptor?.set === 'function' ? descriptor.set : null;

  let requested = 'system';
  try {
    const initial = nativeGet ? nativeGet.call(nativeTheme) : nativeTheme.themeSource;
    if (initial === 'system' || initial === 'light' || initial === 'dark') requested = initial;
  } catch {}

  let systemMode = null;
  let lastApplied = null;
  let wrapped = false;
  let disposed = false;

  const readNative = () => {
    try {
      return nativeGet ? nativeGet.call(nativeTheme) : nativeTheme.themeSource;
    } catch {
      return null;
    }
  };

  const writeNative = (value) => {
    if (nativeSet) {
      nativeSet.call(nativeTheme, value);
    } else {
      nativeTheme.themeSource = value;
    }
  };

  const effectiveMode = () => {
    if (requested !== 'system') return requested;
    return systemMode || 'light';
  };

  const apply = () => {
    if (disposed) return;
    if (!wrapped) {
      const current = readNative();
      if (current === 'light' || current === 'dark') {
        if (current !== lastApplied) requested = current;
      } else if (current === 'system') {
        requested = 'system';
      }
    }
    const effective = effectiveMode();
    if (effective === lastApplied) return;
    lastApplied = effective;
    try {
      writeNative(effective);
    } catch (error) {
      log('failed to apply ' + effective + ': ' + String(error && error.message ? error.message : error));
    }
  };

  try {
    Object.defineProperty(nativeTheme, 'themeSource', {
      configurable: true,
      enumerable: descriptor?.enumerable ?? true,
      get() { return requested; },
      set(value) {
        if (value !== 'system' && value !== 'light' && value !== 'dark') return;
        requested = value;
        apply();
      },
    });
    wrapped = true;
  } catch (error) {
    log('themeSource wrap failed: ' + String(error && error.message ? error.message : error));
  }

  let timer = null;
  let inFlight = false;
  const schedule = (delay) => {
    if (disposed) return;
    timer = setTimeoutFn(() => { void poll(); }, delay);
    timer?.unref?.();
  };
  const poll = async () => {
    if (disposed || inFlight) return;
    inFlight = true;
    try {
      const result = await Promise.race([
        Promise.resolve().then(querySystemColorMode),
        new Promise((resolve) => setTimeoutFn(() => resolve(null), timeoutMs)),
      ]);
      if (disposed) return;
      const mode = parseColorMode(result);
      if (mode && mode !== systemMode) {
        systemMode = mode;
        apply();
      }
    } catch {
      // The ArkTS bridge may not be bound yet; keep polling.
    } finally {
      inFlight = false;
    }
    schedule(systemMode ? intervalMs : retryMs);
  };

  void poll();

  return () => {
    disposed = true;
    if (timer !== null) clearTimeoutFn(timer);
  };
}

module.exports = { installSystemThemeBridge, parseColorMode };
