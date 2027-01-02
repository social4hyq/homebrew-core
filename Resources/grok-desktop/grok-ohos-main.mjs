// OHOS ESM bootstrap for Grok Build (no ArkTS shell UI, no Harmonybrew runtime dependency).
import childProcess from "node:child_process";
import fs from "node:fs";
import Module, { syncBuiltinESMExports } from "node:module";
import os from "node:os";
import path from "node:path";

const BUNDLE_NATIVE_MODULES = "/data/storage/el1/bundle/libs/arm64/node_modules";
const SANDBOX_HOME = "/data/storage/el2/base/files";

// Cursor/Grok Build main.js only registers platform services (such as updateService) and
// desktop menu branches for win32/darwin/linux. Expose "linux" on process.platform while keeping
// native addon resolution explicitly pinned to the OHOS arm64 bundle libs directory.
if (process.platform === "openharmony") {
  Object.defineProperty(process, "platform", {
    value: "linux",
    configurable: true,
    enumerable: true,
  });
}

// OHOS HAP sandboxes cannot spawn arbitrary shell commands via execSync (libuv sig_lock EACCES).
// Intercept the Linux machine-id probe so abuseService/telemetryService never hang during startup.
const origExecSync = childProcess.execSync;
childProcess.execSync = function (cmd, opts) {
  const s = String(cmd || "");
  if (s.includes("machine-id") || s.includes("hostname")) {
    return Buffer.from("openharmony-grok-build\n");
  }
  return origExecSync.call(this, cmd, opts);
};
syncBuiltinESMExports();

// Redirect HOME and XDG dirs to the writable HAP sandbox root.
const appHome = fs.existsSync(SANDBOX_HOME) ? SANDBOX_HOME : os.homedir();
const existingUserDataArg = process.argv.find((a) => a.startsWith("--user-data-dir="));
const userDataDir = existingUserDataArg
  ? existingUserDataArg.slice("--user-data-dir=".length).replace(/\/+$/, "")
  : path.join(appHome, "Cursor");
const extensionsDir = path.join(appHome, ".cursor", "extensions");
if (appHome === SANDBOX_HOME) {
  process.env.HOME = SANDBOX_HOME;
  process.env.XDG_CONFIG_HOME = path.join(SANDBOX_HOME, ".config");
  process.env.XDG_DATA_HOME = path.join(SANDBOX_HOME, ".local", "share");
  process.env.XDG_CACHE_HOME = path.join(SANDBOX_HOME, ".cache");
  process.env.XDG_STATE_HOME = path.join(SANDBOX_HOME, ".local", "state");
  fs.mkdirSync(userDataDir, { recursive: true });
  fs.mkdirSync(extensionsDir, { recursive: true });
  if (!existingUserDataArg) {
    process.argv.push(`--user-data-dir=${userDataDir}`);
  }
  if (!process.argv.some((a) => a.startsWith("--extensions-dir"))) {
    process.argv.push(`--extensions-dir=${extensionsDir}`);
  }
}

// Ensure Node-API (.node) addons staged into libs/arm64-v8a/node_modules are discoverable
// by both CommonJS require() and dynamic import() inside Electron on OpenHarmony.
const currentNodePath = process.env.NODE_PATH ? process.env.NODE_PATH.split(path.delimiter) : [];
if (!currentNodePath.includes(BUNDLE_NATIVE_MODULES)) {
  currentNodePath.unshift(BUNDLE_NATIVE_MODULES);
  process.env.NODE_PATH = currentNodePath.join(path.delimiter);
  if (typeof Module._initPaths === "function") {
    Module._initPaths();
  }
}

// Seed Windows-style classic menu bar defaults on first launch without overwriting user preferences.
function seedDefaultSettings(targetUserDataDir) {
  try {
    const settingsDir = path.join(targetUserDataDir, "User");
    const settingsPath = path.join(settingsDir, "settings.json");
    let settings = {};
    if (fs.existsSync(settingsPath)) {
      const raw = fs.readFileSync(settingsPath, "utf8").trim();
      if (raw) settings = JSON.parse(raw);
    }
    let changed = false;
    if (settings["window.menuBarVisibility"] === undefined) {
      settings["window.menuBarVisibility"] = "classic";
      changed = true;
    }
    if (settings["window.titleBarStyle"] === undefined) {
      settings["window.titleBarStyle"] = "custom";
      changed = true;
    }
    if (changed) {
      fs.mkdirSync(settingsDir, { recursive: true });
      fs.writeFileSync(settingsPath, JSON.stringify(settings, null, 2) + "\n", "utf8");
    }
  } catch (err) {
    console.warn("[grok-ohos] failed to seed default menu settings:", err?.message || err);
  }
}

// Resolve bare native module names (and scoped native packages) to the signed bundle libs directory.
const NATIVE_ADDON_MAP = new Map([
  ["@parcel/watcher", path.join(BUNDLE_NATIVE_MODULES, "@parcel/watcher/build/Release/watcher.node")],
  ["native-watchdog", path.join(BUNDLE_NATIVE_MODULES, "native-watchdog/build/Release/watchdog.node")],
  ["@vscode/spdlog", path.join(BUNDLE_NATIVE_MODULES, "@vscode/spdlog/build/Release/spdlog.node")],
  ["@vscode/sqlite3", path.join(BUNDLE_NATIVE_MODULES, "@vscode/sqlite3/build/Release/vscode-sqlite3.node")],
  ["@anysphere/policy-watcher", path.join(BUNDLE_NATIVE_MODULES, "@anysphere/policy-watcher/build/Release/vscode-policy-watcher.node")],
  ["native-is-elevated", path.join(BUNDLE_NATIVE_MODULES, "native-is-elevated/build/Release/iselevated.node")],
  ["node-pty", path.join(BUNDLE_NATIVE_MODULES, "node-pty/build/Release/pty.node")],
]);

const origResolveFilename = Module._resolveFilename;
Module._resolveFilename = function (request, parent, isMain, options) {
  if (typeof request === "string" && request.endsWith(".node")) {
    const abs = (path.isAbsolute(request) || !parent?.filename)
      ? request
      : path.resolve(path.dirname(parent.filename), request);
    const marker = "/node_modules/";
    const idx = abs.indexOf(marker);
    if (idx !== -1) {
      const candidate = path.join(BUNDLE_NATIVE_MODULES, abs.slice(idx + marker.length));
      if (fs.existsSync(candidate)) {
        return candidate;
      }
    }
  }
  const mapped = NATIVE_ADDON_MAP.get(request);
  if (mapped && fs.existsSync(mapped)) {
    return mapped;
  }
  return origResolveFilename.call(this, request, parent, isMain, options);
};

// CPF-Electron on OHOS omits Linux safeStorage.getSelectedStorageBackend(), which Cursor calls
// during initServices when process.platform === "linux".
try {
  const { safeStorage } = await import("electron");
  if (safeStorage && typeof safeStorage.getSelectedStorageBackend !== "function") {
    safeStorage.getSelectedStorageBackend = () => "basic_text";
  }
} catch {}

// Keep runtime free of Harmonybrew paths and expose Electron itself as a Node runtime fallback.
process.env.ELECTRON_RUN_AS_NODE_FALLBACK = process.execPath;

seedDefaultSettings(userDataDir);

await import("./out/main.js");
