#!/usr/bin/env node
"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

function fail(message) {
  process.stderr.write(`module-overlay: ${message}\n`);
  process.exit(1);
}

function argument(name) {
  const index = process.argv.indexOf(name);
  if (index < 0 || !process.argv[index + 1]) fail(`missing ${name}`);
  return process.argv[index + 1];
}

function run(command, args, options = {}) {
  const result = spawnSync(command, args, { stdio: "inherit", ...options });
  if (result.error) fail(`${command}: ${result.error.message}`);
  if (result.status !== 0) fail(`${command} exited with ${result.status}`);
}

if (argument("--protocol") !== "1") fail("unsupported protocol version");
const request = JSON.parse(fs.readFileSync(argument("--request"), "utf8"));
const overlayPath = request.variant_definition?.module_overlay;
if (overlayPath && !fs.existsSync(overlayPath)) fail("module overlay is missing");

const extracted = path.join(request.tree, "module-overlay-hap");
fs.mkdirSync(extracted, { mode: 0o700 });
run("unzip", ["-q", request.unsigned_hap, "-d", extracted]);

if (overlayPath) {
  const modulePath = path.join(extracted, "module.json");
  let base;
  let overlay;
  try {
    base = JSON.parse(fs.readFileSync(modulePath, "utf8"));
    overlay = JSON.parse(fs.readFileSync(overlayPath, "utf8"));
  } catch (error) {
    fail(`cannot parse module manifest: ${error.message}`);
  }

  if (!base.app?.bundleName || base.app.bundleName !== overlay.app?.bundleName) {
    fail("overlay bundleName does not match the HAP");
  }
  if (!base.module?.name || base.module.name !== overlay.module?.name) {
    fail("overlay module name does not match the HAP");
  }
  const permissions = overlay.module.requestPermissions;
  if (!Array.isArray(permissions) || permissions.some((item) => !item || typeof item.name !== "string" || !item.name)) {
    fail("overlay requestPermissions must be an array of named permissions");
  }
  const names = permissions.map((item) => item.name);
  if (new Set(names).size !== names.length) fail("overlay contains duplicate permissions");

  // The weak-sandbox capability is a pair: CUSTOM_SANDBOX without file access
  // (or the reverse) is a half-granted variant that installs cleanly and then
  // fails at runtime. Reject it here instead of shipping it.
  const WEAK_SANDBOX = ["ohos.permission.CUSTOM_SANDBOX", "ohos.permission.READ_WRITE_USER_FILE"];
  const missing = WEAK_SANDBOX.filter((name) => !names.includes(name));
  if (missing.length === 1) {
    fail(`weak-sandbox permissions must be requested together; missing ${missing[0]}`);
  }

  fs.copyFileSync(overlayPath, modulePath);
}

// Files produced by the personalizer mirror the archive layout and are merged
// into the HAP (for example a host-specific config next to the shell entry).
const personalized = request.personalized_tree;
const personalizedFiles = [];
if (personalized && fs.existsSync(personalized)) {
  const walk = (rel) => {
    const abs = path.join(personalized, rel);
    for (const entry of fs.readdirSync(abs, { withFileTypes: true })) {
      const child = rel ? path.join(rel, entry.name) : entry.name;
      if (entry.isDirectory()) walk(child);
      else if (entry.isFile()) personalizedFiles.push(child);
    }
  };
  walk("");
  for (const rel of personalizedFiles) {
    if (rel.startsWith("..") || path.isAbsolute(rel)) fail(`invalid personalized path: ${rel}`);
    const dest = path.join(extracted, rel);
    fs.mkdirSync(path.dirname(dest), { recursive: true, mode: 0o700 });
    fs.copyFileSync(path.join(personalized, rel), dest);
  }
}

// The shared Electron shell ships a generic Electron `icon.png` next to the
// per-app `app_icon.png`. Some surfaces resolve the former, which is why apps
// showed the generic logo. Keep both in sync with the app's own icon.
const mediaDir = path.join(extracted, "resources", "base", "media");
const appIcon = path.join(mediaDir, "app_icon.png");
const shellIcon = path.join(mediaDir, "icon.png");
let iconSynced = false;
if (fs.existsSync(appIcon) && fs.existsSync(shellIcon) &&
    !fs.readFileSync(appIcon).equals(fs.readFileSync(shellIcon))) {
  fs.copyFileSync(appIcon, shellIcon);
  iconSynced = true;
}

// Rebuilding the archive recompresses resources.index, and the system then
// fails to resolve $media/$string: apps fall back to the generic shell icon and
// the bundle name. Start from the original archive and replace only the entries
// that changed, so every other entry keeps its original bytes.
fs.rmSync(request.out_hap, { force: true });
fs.copyFileSync(request.unsigned_hap, request.out_hap);
const updated = overlayPath ? ["module.json"] : [];
if (iconSynced) updated.push("resources/base/media/icon.png");
updated.push(...personalizedFiles);
if (updated.length > 0) {
  run("zip", ["-q", "-X", request.out_hap, ...updated], { cwd: extracted });
}

// HarmonyOS rejects HAPs with ZIP directory entries during signature
// verification. Remove them without touching file entries.
const listing = spawnSync("unzip", ["-Z1", request.out_hap], { encoding: "utf8" });
if (listing.status === 0 && (listing.stdout || "").split("\n").some((entry) => entry.endsWith("/"))) {
  run("zip", ["-q", "-d", request.out_hap, "*/"], { cwd: extracted });
}
