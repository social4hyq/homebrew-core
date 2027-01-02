#!/usr/bin/env python3
"""Assemble the VSCodium Electron payload into the CPF-Electron HAP shell."""

import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import struct
import tarfile
import tempfile


EXPECTED_COMMIT = "c072cf642cbbadabefa22f39c58cc902a8b7427f"
BUNDLE_NAME = "com.social4hyq.vscodium"
BASE_PERMISSIONS = [
    {"name": "ohos.permission.INTERNET"},
    {"name": "ohos.permission.GET_NETWORK_INFO"},
    {"name": "ohos.permission.CUSTOM_SANDBOX"},
    {
        "name": "ohos.permission.ACCESS_USER_FULL_DISK",
        "reason": "$string:reason_full_disk",
        "usedScene": {"abilities": ["EntryAbility"], "when": "inuse"},
    },
    {
        "name": "ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY",
        "reason": "$string:reason_writable_code",
        "usedScene": {"abilities": ["EntryAbility"], "when": "inuse"},
    },
    {"name": "ohos.permission.ALLOW_EXTERNAL_NATIVE_CODE"},
]
SKIP_DIR_NAMES = {"linux-x64", "darwin-arm64", "darwin-x64", "win32-x64", ".git", ".DS_Store"}
SKIP_SUFFIXES = (".map", ".bak", ".orig", ".node", ".so", ".tsbuildinfo")


class AsarReader:
    def __init__(self, path: Path):
        self.f = open(path, "rb")
        header = self.f.read(16)
        if len(header) != 16:
            raise ValueError("ASAR header is truncated")
        self.data_offset = 8 + struct.unpack("<I", header[4:8])[0]
        json_len = struct.unpack("<I", header[12:16])[0]
        self.f.seek(16)
        self.tree = json.loads(self.f.read(json_len).decode("utf-8"))

    def close(self):
        self.f.close()

    def walk(self, node=None, prefix=""):
        node = self.tree if node is None else node
        for name, meta in node.get("files", {}).items():
            rel = f"{prefix}/{name}" if prefix else name
            if Path(rel).is_absolute() or ".." in Path(rel).parts:
                raise ValueError(f"Unsafe ASAR path: {rel}")
            if "files" in meta:
                yield from self.walk(meta, rel)
            else:
                yield rel, meta

    def read(self, meta):
        seen = 0
        while "link" in meta:
            target = meta["link"]
            node = self.tree
            for part in target.split("/"):
                if part in ("", "."):
                    continue
                if part == "..":
                    raise ValueError(f"Unsafe ASAR link target: {target}")
                node = node["files"][part]
            meta = node
            seen += 1
            if seen > 32:
                raise ValueError("ASAR link loop detected")
        if meta.get("unpacked"):
            return None
        self.f.seek(self.data_offset + int(meta.get("offset", 0)))
        return self.f.read(meta["size"])


def loads_json5(text: str):
    tokens = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c.isspace():
            i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        if c in ('"', "'"):
            q = c
            j = i + 1
            buf = []
            while j < n:
                ch = text[j]
                if ch == "\\":
                    buf.append(text[j:j + 2])
                    j += 2
                    continue
                if ch == q:
                    break
                buf.append(ch)
                j += 1
            content = "".join(buf)
            if q == "'":
                content = content.replace("\\'", "'").replace('"', '\\"')
                content = re.sub(r'\\(?!["\\/bfnrtu])', r"\\\\", content)
            tokens.append('"' + content + '"')
            i = j + 1
            continue
        m = re.match(r"[A-Za-z_$][A-Za-z0-9_$]*", text[i:])
        if m:
            word = m.group(0)
            k = i + m.end()
            while k < n and text[k].isspace():
                k += 1
            if word in ("true", "false", "null"):
                tokens.append(word)
            elif k < n and text[k] == ":":
                tokens.append('"' + word + '"')
            else:
                tokens.append(word)
            i += m.end()
            continue
        tokens.append(c)
        i += 1
    s = re.sub(r",\s*([}\]])", r"\1", "".join(tokens))
    return json.loads(s)


def write_json(path: Path, data):
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")


def ignored_names(directory, names):
    skipped = []
    for name in names:
        if name in SKIP_DIR_NAMES or name.endswith(SKIP_SUFFIXES) or ".so." in name:
            skipped.append(name)
    return skipped


def copy_filtered(src: Path, dst: Path):
    if not src.is_dir():
        raise FileNotFoundError(f"Missing source directory: {src}")
    shutil.copytree(src, dst, dirs_exist_ok=True, symlinks=False, ignore=ignored_names)


def extract_deb_data(deb_path: Path, dest: Path) -> Path:
    data = deb_path.read_bytes()
    if not data.startswith(b"!<arch>\n"):
        raise ValueError(f"Not an ar archive: {deb_path}")
    offset = 8
    member_name = None
    member_data = None
    while offset + 60 <= len(data):
        header = data[offset:offset + 60]
        if header[58:60] != b"`\n":
            raise ValueError("Corrupt ar entry header")
        name = header[0:16].decode("ascii").strip().rstrip("/")
        size = int(header[48:58].decode("ascii").strip())
        start = offset + 60
        if name in ("data.tar.xz", "data.tar.zst"):
            member_name = name
            member_data = data[start:start + size]
            break
        offset = start + size + (size % 2)
    if member_name != "data.tar.xz" or member_data is None:
        raise ValueError(f"Expected data.tar.xz in {deb_path}, found {member_name}")

    archive_file = dest / "data.tar.xz"
    archive_file.write_bytes(member_data)
    stage = dest / "stage"
    stage.mkdir()
    with tarfile.open(archive_file, mode="r:xz") as tf:
        tf.extractall(stage, filter="data")
    app = stage / "usr/share/codium/resources/app"
    if not (app / "product.json").is_file():
        raise FileNotFoundError(f"VSCodium app missing in {deb_path}")
    return app


def stage_asar(asar_path: Path, target: Path):
    reader = AsarReader(asar_path)
    count = 0
    try:
        for rel, meta in reader.walk():
            rel_path = Path(rel)
            if any(part in SKIP_DIR_NAMES for part in rel_path.parts):
                continue
            if rel.endswith(SKIP_SUFFIXES) or ".so." in rel:
                continue
            content = reader.read(meta)
            if content is None:
                continue
            out = target / rel
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_bytes(content)
            out.chmod(0o755 if meta.get("executable") else 0o644)
            count += 1
    finally:
        reader.close()
    return count


def strip_elfs(root: Path):
    removed = []
    for p in sorted(root.rglob("*")):
        if p.is_file() and not p.is_symlink():
            with open(p, "rb") as f:
                magic = f.read(4)
            if magic == b"\x7fELF":
                removed.append(str(p.relative_to(root)))
                p.unlink()
    return removed


def replace_once(text: str, old: str, new: str, label: str) -> str:
    if text.count(old) != 1:
        raise RuntimeError(f"{label}: expected one match for {old!r}, got {text.count(old)}")
    return text.replace(old, new, 1)


LS_NODE_RUNTIME_FILES = [
    "json-language-features/client/dist/node/jsonClientMain.js",
    "css-language-features/client/dist/node/cssClientMain.js",
    "html-language-features/client/dist/node/htmlClientMain.js",
    "markdown-language-features/dist/extension.js",
]

LS_OPTIONS_RE = re.compile(
    r"\{run:\{module:(?P<m>[A-Za-z_$][\w$]*),transport:(?P<t>[A-Za-z_$][\w$]*)\.TransportKind\.ipc\},"
    r"debug:\{module:(?P=m),transport:(?P=t)\.TransportKind\.ipc,options:(?P<o>[A-Za-z_$][\w$]*)\}\}"
)


def patch_ls_node_runtime(app: Path) -> None:
    for rel in LS_NODE_RUNTIME_FILES:
        path = app / "extensions" / rel
        text = path.read_text(encoding="utf-8")

        def repl(match):
            m, t, o = match.group("m"), match.group("t"), match.group("o")
            return (
                '(()=>{const fs=require("fs"),cp=require("child_process");let rt;try{'
                'const h=(process.env.HOME||"")+"/.harmonybrew/bin/node";'
                'rt=fs.existsSync(h)?h:cp.execFileSync("node",["-p","process.execPath"],{encoding:"utf8",timeout:5000,cwd:process.env.HOME||"/"}).trim();'
                'if(!fs.existsSync(rt))rt=void 0}catch{}const x=rt?{runtime:rt}:{};'
                f"return {{run:{{module:{m},transport:{t}.TransportKind.ipc,...x}},"
                f"debug:{{module:{m},transport:{t}.TransportKind.ipc,options:{o},...x}}}}}})()"
            )

        patched, count = LS_OPTIONS_RE.subn(repl, text, count=1)
        if count != 1:
            raise RuntimeError(f"Expected one language client options block in {rel}, found {count}")
        path.write_text(patched, encoding="utf-8")


PERMISSION_INDEX_ETS = """// Copyright (c) 2024 Huawei Device Co., Ltd. All rights reserved.
// Permission-gated VSCodium entry page for OpenHarmony sideload builds.

import { WebWindow } from 'web_engine';
import CustomChildProcess from '../process/CustomChildProcess';
import { KeyCode } from '@kit.InputKit';
import LogUtil from 'web_engine/src/main/ets/utils/LogUtil';
import { uiObserver } from '@kit.ArkUI';
import { NativeContext } from 'web_engine/src/main/ets/interface/CommonInterface';
import JsBindingUtils from 'web_engine/src/main/ets/utils/JsBindingUtils';
import { ContextType } from 'web_engine/src/main/ets/common/Constants';
import { common } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG: string = 'Index';

CustomChildProcess.toString();
let storage = LocalStorage.getShared();
@Entry(storage)
@Component
struct Index {
  @LocalStorageLink('xcomponentId') xComponentId: string = '';
  @LocalStorageProp('statusBarHeight') statusBarHeight: number = 0;
  @State density: number = 0;
  @State permissionGranted: boolean = false;
  @State waitingForGrant: boolean = false;
  @State permissionBusy: boolean = false;
  @State permissionError: string = '';
  private permissionTimer: number = -1;
  private nativeContext: NativeContext =
    JsBindingUtils.getNativeContext(ContextType.kMainProcess);

  private hasFullDiskAccess(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const manager = abilityAccessCtrl.createAtManager();
      const tokenId = bundle.appInfo.accessTokenId;
      if (manager.checkAccessTokenSync(tokenId, 'ohos.permission.CUSTOM_SANDBOX') !==
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
      return manager.checkAccessTokenSync(tokenId, 'ohos.permission.ACCESS_USER_FULL_DISK') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (_) {
      return false;
    }
  }

  private stopPermissionPolling(): void {
    if (this.permissionTimer >= 0) {
      clearInterval(this.permissionTimer);
      this.permissionTimer = -1;
    }
  }

  private startPermissionPolling(): void {
    if (this.permissionTimer >= 0) {
      return;
    }
    this.permissionTimer = setInterval(() => {
      if (this.hasFullDiskAccess()) {
        this.stopPermissionPolling();
        this.waitingForGrant = false;
        this.permissionGranted = true;
      }
    }, 1000);
  }

  private async requestFullDiskPermission(): Promise<void> {
    if (this.permissionBusy) {
      return;
    }
    this.permissionBusy = true;
    this.permissionError = '';
    const context = getContext(this) as common.UIAbilityContext;
    try {
      const result = await abilityAccessCtrl.createAtManager()
        .openPermissionOnSetting(context, 'ohos.permission.ACCESS_USER_FULL_DISK');
      if (result === abilityAccessCtrl.SelectedResult.GRANTED || this.hasFullDiskAccess()) {
        this.stopPermissionPolling();
        this.waitingForGrant = false;
        this.permissionGranted = true;
      } else if (result === abilityAccessCtrl.SelectedResult.OPENED) {
        this.waitingForGrant = true;
        this.startPermissionPolling();
      }
    } catch (error) {
      const failure = error as BusinessError;
      this.permissionError = '无法打开权限设置：' + (failure.message ? failure.message : JSON.stringify(error));
    } finally {
      this.permissionBusy = false;
    }
  }

  aboutToAppear(): void {
    uiObserver.on('densityUpdate', this.getUIContext(), (info: uiObserver.DensityInfo) => {
      this.density = info.density;
    });
    if (this.hasFullDiskAccess()) {
      this.permissionGranted = true;
    } else {
      this.requestFullDiskPermission();
    }
  }

  aboutToDisappear(): void {
    this.stopPermissionPolling();
    uiObserver.off('densityUpdate', this.getUIContext());
  }

  onPageShow(): void {
    if (!this.permissionGranted && this.hasFullDiskAccess()) {
      this.stopPermissionPolling();
      this.permissionGranted = true;
    }
  }

  onBackPress(): boolean {
    if (this.permissionGranted) {
      this.nativeContext.OnBackToLastPage(this.xComponentId);
      return true;
    }
    return false;
  }

  build() {
    if (this.permissionGranted) {
      Row() {
        WebWindow()
      }.onKeyEvent((event?: KeyEvent) => {
        if (event) {
          if (event.type == KeyType.Down && event.keyCode == KeyCode.KEYCODE_ESCAPE) {
            event.stopPropagation();
          }
        }
      })
      .width('100%')
      .height('100%')
      .padding({
        top: this.getStatusBarHeight(),
      })
    } else {
      Column({ space: 16 }) {
        Text('允许 VSCodium 访问本机文件')
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .fontColor('#eeeeee')
          .textAlign(TextAlign.Center)
        Text(this.waitingForGrant
          ? '请在系统设置中开启“允许访问全盘文件”。开启后会自动进入 VSCodium。'
          : 'VSCodium 需要访问用户目录以打开项目、保存文件并启动终端工具。仅需在首次启动时开启一次“允许访问全盘文件”。')
          .fontSize(14)
          .lineHeight(22)
          .fontColor('#a0a8b0')
          .textAlign(TextAlign.Center)
        Button(this.permissionBusy ? '正在打开设置…' : '前往系统设置开启')
          .height(40)
          .backgroundColor('#0a59f7')
          .fontColor('#ffffff')
          .enabled(!this.permissionBusy)
          .onClick(() => { this.requestFullDiskPermission(); })
        if (this.permissionError.length > 0) {
          Text(this.permissionError)
            .fontSize(13)
            .fontColor('#ff6b6b')
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .height('100%')
      .padding(24)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor('#121820')
    }
  }

  getStatusBarHeight(): number {
    LogUtil.info(TAG, 'Avoidance function, statusBarHeight:' + this.statusBarHeight + ',density:' + this.density);
    return this.getUIContext().px2vp(this.statusBarHeight);
  }
}
"""

PERMISSION_NODE_HANDLE_ETS = """// Copyright (c) 2024 Huawei Device Co., Ltd. All rights reserved.
// Permission-gated VSCodium entry page for OpenHarmony sideload builds.

import { WebNodeHandleWindow } from 'web_engine';
import CustomChildProcess from '../process/CustomChildProcess';
import { KeyCode } from '@kit.InputKit';
import LogUtil from 'web_engine/src/main/ets/utils/LogUtil';
import { uiObserver } from '@kit.ArkUI';
import { NativeContext } from 'web_engine/src/main/ets/interface/CommonInterface';
import JsBindingUtils from 'web_engine/src/main/ets/utils/JsBindingUtils';
import { ContextType } from 'web_engine/src/main/ets/common/Constants';
import { common } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG: string = 'NodeHandleWindow';

interface IStyleData {
  backgroundColor: string,
  opacity: number
};

interface IUpdateStyle {
  registerUpdateStyleFunction: Function,
  removeUpdateStyleFunction: Function
};

CustomChildProcess.toString();
let storage = LocalStorage.getShared();
@Entry(storage)
@Component
struct NodeHandleWindow {
  @LocalStorageLink('updateStyle') updateStyle: IUpdateStyle = {
    registerUpdateStyleFunction: (id: string, initStyle: IStyleData,
      func: (style: IStyleData) => void) => {},
    removeUpdateStyleFunction: (id: string) => {}
  };
  @LocalStorageLink('xcomponentId') xComponentId: string = '';
  @LocalStorageProp('statusBarHeight') statusBarHeight: number = 0;
  @State density: number = 0;
  private initStyle: IStyleData = { backgroundColor: 'ffffffff', opacity: 1 };
  @State private backgroundColor_: string = `#${this.initStyle.backgroundColor}`;
  @State private opacity_: number = this.initStyle.opacity;
  @State permissionGranted: boolean = false;
  @State waitingForGrant: boolean = false;
  @State permissionBusy: boolean = false;
  @State permissionError: string = '';
  private permissionTimer: number = -1;
  private nativeContext: NativeContext =
    JsBindingUtils.getNativeContext(ContextType.kMainProcess);

  private hasFullDiskAccess(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const manager = abilityAccessCtrl.createAtManager();
      const tokenId = bundle.appInfo.accessTokenId;
      if (manager.checkAccessTokenSync(tokenId, 'ohos.permission.CUSTOM_SANDBOX') !==
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
      return manager.checkAccessTokenSync(tokenId, 'ohos.permission.ACCESS_USER_FULL_DISK') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (_) {
      return false;
    }
  }

  private stopPermissionPolling(): void {
    if (this.permissionTimer >= 0) {
      clearInterval(this.permissionTimer);
      this.permissionTimer = -1;
    }
  }

  private startPermissionPolling(): void {
    if (this.permissionTimer >= 0) {
      return;
    }
    this.permissionTimer = setInterval(() => {
      if (this.hasFullDiskAccess()) {
        this.stopPermissionPolling();
        this.waitingForGrant = false;
        this.permissionGranted = true;
      }
    }, 1000);
  }

  private async requestFullDiskPermission(): Promise<void> {
    if (this.permissionBusy) {
      return;
    }
    this.permissionBusy = true;
    this.permissionError = '';
    const context = getContext(this) as common.UIAbilityContext;
    try {
      const result = await abilityAccessCtrl.createAtManager()
        .openPermissionOnSetting(context, 'ohos.permission.ACCESS_USER_FULL_DISK');
      if (result === abilityAccessCtrl.SelectedResult.GRANTED || this.hasFullDiskAccess()) {
        this.stopPermissionPolling();
        this.waitingForGrant = false;
        this.permissionGranted = true;
      } else if (result === abilityAccessCtrl.SelectedResult.OPENED) {
        this.waitingForGrant = true;
        this.startPermissionPolling();
      }
    } catch (error) {
      const failure = error as BusinessError;
      this.permissionError = '无法打开权限设置：' + (failure.message ? failure.message : JSON.stringify(error));
    } finally {
      this.permissionBusy = false;
    }
  }

  aboutToAppear(): void {
    this.updateStyle.registerUpdateStyleFunction(
      this.xComponentId, this.initStyle, (style: IStyleData) => {
        this.backgroundColor_ = `#${style.backgroundColor}`;
        this.opacity_ = style.opacity;
      });
    uiObserver.on('densityUpdate', this.getUIContext(), (info: uiObserver.DensityInfo) => {
      this.density = info.density;
    });
    if (this.hasFullDiskAccess()) {
      this.permissionGranted = true;
    } else {
      this.requestFullDiskPermission();
    }
  }

  aboutToDisappear(): void {
    this.stopPermissionPolling();
    this.updateStyle.removeUpdateStyleFunction(this.xComponentId);
    uiObserver.off('densityUpdate', this.getUIContext());
  }

  onPageShow(): void {
    if (!this.permissionGranted && this.hasFullDiskAccess()) {
      this.stopPermissionPolling();
      this.permissionGranted = true;
    }
  }

  onBackPress(): boolean {
    if (this.permissionGranted) {
      this.nativeContext.OnBackToLastPage(this.xComponentId);
      return true;
    }
    return false;
  }

  build() {
    if (this.permissionGranted) {
      Row() {
        WebNodeHandleWindow()
      }.onKeyEvent((event?: KeyEvent) => {
        if (event) {
          if (event.type == KeyType.Down && event.keyCode == KeyCode.KEYCODE_ESCAPE) {
            event.stopPropagation();
          }
        }
      })
      .backgroundColor(this.backgroundColor_)
      .opacity(this.opacity_)
      .width('100%')
      .height('100%')
      .padding({
        top: this.getStatusBarHeight(),
      })
    } else {
      Column({ space: 16 }) {
        Text('允许 VSCodium 访问本机文件')
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .fontColor('#eeeeee')
          .textAlign(TextAlign.Center)
        Text(this.waitingForGrant
          ? '请在系统设置中开启“允许访问全盘文件”。开启后会自动进入 VSCodium。'
          : 'VSCodium 需要访问用户目录以打开项目、保存文件并启动终端工具。仅需在首次启动时开启一次“允许访问全盘文件”。')
          .fontSize(14)
          .lineHeight(22)
          .fontColor('#a0a8b0')
          .textAlign(TextAlign.Center)
        Button(this.permissionBusy ? '正在打开设置…' : '前往系统设置开启')
          .height(40)
          .backgroundColor('#0a59f7')
          .fontColor('#ffffff')
          .enabled(!this.permissionBusy)
          .onClick(() => { this.requestFullDiskPermission(); })
        if (this.permissionError.length > 0) {
          Text(this.permissionError)
            .fontSize(13)
            .fontColor('#ff6b6b')
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .height('100%')
      .padding(24)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor('#121820')
    }
  }

  getStatusBarHeight(): number {
    LogUtil.info(TAG, 'Avoidance function, statusBarHeight:' + this.statusBarHeight + ',density:' + this.density);
    return this.getUIContext().px2vp(this.statusBarHeight);
  }
}
"""

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--shell", type=Path, required=True)
    parser.add_argument("--out-min", type=Path, required=True)
    parser.add_argument("--deb", type=Path, required=True)
    parser.add_argument("--icon", type=Path, required=True)
    parser.add_argument("--native-dir", type=Path, required=True)
    parser.add_argument("--libcxx", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--version-code", type=int, required=True)
    parser.add_argument("--revision", type=int, default=0)
    args = parser.parse_args()

    shell = args.shell
    app = shell / "web_engine/src/main/resources/resfile/resources/app"
    if app.exists():
        shutil.rmtree(app)
    app.mkdir(parents=True)

    with tempfile.TemporaryDirectory(prefix="vscodium-stage-", dir=shell.parent) as tmp:
        deb_app = extract_deb_data(args.deb, Path(tmp))

        asar_count = stage_asar(deb_app / "node_modules.asar", app / "node_modules")
        copy_filtered(deb_app / "node_modules", app / "node_modules")
        copy_filtered(deb_app / "node_modules.asar.unpacked", app / "node_modules")
        copy_filtered(deb_app / "extensions", app / "extensions")
        ts_ext_js = app / "extensions/typescript-language-features/dist/extension.js"
        ts_text = ts_ext_js.read_text(encoding="utf-8")
        old_ts_spawn = "let l=s.currentVersion,u=RK(process.env,c,!!l),"
        new_ts_spawn = (
            'let l=s.currentVersion||(process.platform==="openharmony"?(()=>{try{'
            'const c=(process.env.HOME||"")+"/.harmonybrew/bin/node";if(DL.existsSync(c))return c;'
            'const p=IS.execFileSync("node",["-p","process.execPath"],{encoding:"utf8",timeout:5000,cwd:process.env.HOME||"/"}).trim();'
            'return p&&DL.existsSync(p)?p:void 0}catch{return void 0}})():void 0),u=RK(process.env,c,!!l),'
        )
        if ts_text.count(old_ts_spawn) != 1:
            raise RuntimeError(f"Expected one TS server spawn block, found {ts_text.count(old_ts_spawn)}")
        ts_ext_js.write_text(ts_text.replace(old_ts_spawn, new_ts_spawn, 1), encoding="utf-8")
        patch_ls_node_runtime(app)
        if (deb_app / "policies").is_dir():
            copy_filtered(deb_app / "policies", app / "policies")
        if (deb_app / "resources").is_dir():
            copy_filtered(deb_app / "resources", app / "resources")
        copy_filtered(args.out_min, app / "out")

        for name in ("LICENSE.txt", "ThirdPartyNotices.txt", "package.json", "product.json"):
            shutil.copy2(deb_app / name, app / name)

        removed_elfs = strip_elfs(app)
        print(f"ASAR files staged: {asar_count}; ELF files removed from app payload: {removed_elfs}")

        rg_index = app / "node_modules/@vscode/ripgrep-universal/lib/index.js"
        rg_text = rg_index.read_text()
        rg_new = (
            "export function binPathFor({ os, arch }) {\n"
            "    if (os === 'openharmony' || os === 'ohos') return path.join(process.env.HOME || '', '.harmonybrew', 'bin', 'rg');\n"
        )
        rg_index.write_text(replace_once(
            rg_text, "export function binPathFor({ os, arch }) {\n", rg_new, "ripgrep path"
        ))

        dev_dir = app / "node_modules/@vscode/deviceid/dist"
        dev_idx = dev_dir / "index.js"
        dev_idx.write_text(replace_once(
            dev_idx.read_text(),
            '    process.platform !== "freebsd") {',
            '    process.platform !== "freebsd" &&\n    process.platform !== "openharmony") {',
            "deviceid index platform",
        ))
        dev_st = dev_dir / "storage.js"
        dev_st.write_text(replace_once(
            dev_st.read_text(),
            'process.platform === "linux" || process.platform === "freebsd"',
            'process.platform === "linux" || process.platform === "freebsd" || process.platform === "openharmony"',
            "deviceid storage platform",
        ))

        ts_patched = 0
        for ts_file in app.rglob("_tsserver.js"):
            text = ts_file.read_text()
            if "function startNodeSession" in text and '      case "linux":' in text:
                ts_file.write_text(replace_once(
                    text, '      case "linux":',
                    '      case "linux":\n      case "openharmony":', str(ts_file)
                ))
                ts_patched += 1
        if ts_patched == 0:
            raise RuntimeError("Failed to patch _tsserver.js platform cache switch")

    cxx_dst = shell / "electron/libs/arm64-v8a/libc++_shared.so"
    cxx_dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(args.libcxx, cxx_dst)

    for native_file in sorted(args.native_dir.rglob("*.node")):
        rel = native_file.relative_to(args.native_dir)
        dst = shell / "electron/libs/arm64-v8a/node_modules" / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(native_file, dst)
        dst.chmod(0o755)

    product = json.loads((app / "product.json").read_text())
    package = json.loads((app / "package.json").read_text())
    if product.get("nameShort") != "VSCodium" or product.get("commit") != EXPECTED_COMMIT:
        raise RuntimeError(f"Unexpected VSCodium product identity: {product.get('nameShort')} {product.get('commit')}")
    gallery = (product.get("extensionsGallery") or {}).get("serviceUrl", "")
    if not gallery.startswith("https://open-vsx.org/"):
        raise RuntimeError(f"Expected Open VSX gallery in product.json, got {gallery}")

    product["version"] = args.version
    product["ohosRevision"] = args.revision
    package["version"] = args.version
    product.pop("updateUrl", None)
    for key in list(product.get("checksums", {})):
        target = app / "out" / key
        if not target.is_file():
            raise FileNotFoundError(f"Missing checksum target: {target}")
        digest = hashlib.sha256(target.read_bytes()).digest()
        product["checksums"][key] = base64.b64encode(digest).decode().rstrip("=")
    product["nlsMetadataHash"] = hashlib.sha256(
        product["commit"].encode()
        + b"\0" + (app / "out/nls.keys.json").read_bytes()
        + b"\0" + (app / "out/nls.messages.json").read_bytes()
    ).hexdigest()
    product["date"] = (app / "out/date").read_text().strip()
    write_json(app / "product.json", product)
    write_json(app / "package.json", package)

    app_json_path = shell / "AppScope/app.json5"
    app_json = loads_json5(app_json_path.read_text())
    app_json["app"].update({
        "bundleName": BUNDLE_NAME,
        "vendor": "social4hyq",
        "versionCode": args.version_code,
        "versionName": args.version,
        "icon": "$media:app_icon",
        "label": "$string:app_name",
    })
    write_json(app_json_path, app_json)
    for name in ("app_icon.png", "icon.png"):
        icon_dst = shell / "AppScope/resources/base/media" / name
        if icon_dst.exists():
            shutil.copy2(args.icon, icon_dst)

    string_files = list(shell.glob("AppScope/resources/*/element/string.json")) + list(
        shell.glob("electron/src/main/resources/*/element/string.json")
    ) + list(shell.glob("web_engine/src/main/resources/*/element/string.json"))
    for string_file in string_files:
        data = json.loads(string_file.read_text())
        entries = data.setdefault("string", [])
        for entry in entries:
            if entry.get("name") in ("app_name", "EntryAbility_label"):
                entry["value"] = "VSCodium"
        if not any(entry.get("name") == "reason_full_disk" for entry in entries):
            entries.append({
                "name": "reason_full_disk",
                "value": "Read and write project files and settings in user directories",
            })
        if not any(entry.get("name") == "reason_writable_code" for entry in entries):
            entries.append({
                "name": "reason_writable_code",
                "value": "Run VSCodium extensions and language services",
            })
        write_json(string_file, data)

    profile_path = shell / "build-profile.json5"
    profile = loads_json5(profile_path.read_text())
    for prod in profile["app"]["products"]:
        prod.pop("signingConfig", None)
        prod["compatibleSdkVersion"] = "6.0.0(20)"
    profile["app"].pop("signingConfigs", None)
    write_json(profile_path, profile)

    for module_name in ("electron", "web_engine", "account_quick_login"):
        bp = shell / module_name / "build-profile.json5"
        if not bp.is_file():
            continue
        bd = loads_json5(bp.read_text())
        bo = bd.get("buildOption")
        if isinstance(bo, dict):
            bo.setdefault("arkOptions", {}).setdefault("obfuscation", {}).setdefault("ruleOptions", {})["enable"] = False
        for opt in bd.get("buildOptionSet", []):
            if isinstance(opt, dict):
                opt.setdefault("arkOptions", {}).setdefault("obfuscation", {}).setdefault("ruleOptions", {})["enable"] = False
        write_json(bp, bd)

    module_path = shell / "electron/src/main/module.json5"
    mod = loads_json5(module_path.read_text())["module"]
    mod["extractNativeLibs"] = True
    mod.pop("hnpPackages", None)
    metadata = mod.setdefault("metadata", [])
    for item in metadata:
        if item.get("name") == "electron_exec_path_ohos":
            item["value"] = "/data/storage/el1/bundle/libs/arm64/electron"
            break
    else:
        metadata.append({"name": "electron_exec_path_ohos", "value": "/data/storage/el1/bundle/libs/arm64/electron"})
    code_file_types = [
        "text/plain", "text/markdown", "application/json", "application/xml",
        "text/css", "application/javascript", "text/javascript",
        "application/typescript", "text/typescript", "application/x-sh",
        "application/x-shellscript", "text/x-python", "application/x-python",
        "text/x-c", "text/x-c++", "text/x-java-source", "application/x-yaml",
        "text/yaml", "application/toml", "text/x-toml", "application/x-php",
        "text/x-go", "text/x-rust",
    ]
    for ability in mod.get("abilities", []):
        for skill in ability.get("skills", []):
            uris = skill.get("uris", [])
            for uri in uris:
                if uri.get("scheme") == "electron":
                    uri["scheme"] = "vscodium"
            if any(u.get("scheme") == "vscodium" for u in uris):
                existing = {(u.get("scheme"), u.get("type")) for u in uris}
                for mime in code_file_types:
                    if ("file", mime) not in existing:
                        uris.append({"type": mime, "scheme": "file", "linkFeature": "FileOpen"})
                        existing.add(("file", mime))
    write_json(module_path, {"module": mod})

    theme_adapter = shell / "web_engine/src/main/ets/adapter/NativeThemeAdapter.ets"
    ta_text = theme_adapter.read_text(encoding="utf-8")
    ta_text = "import fs from '@ohos.file.fs';\n" + ta_text
    ta_text = replace_once(
        ta_text,
        "  @LogMethod\n  getSystemNativeTheme(): ConfigurationConstant.ColorMode {",
        "  public writeSystemColorModeFile(mode?: ConfigurationConstant.ColorMode): void {\n"
        "    try {\n"
        "      const ctx = this.ctxAdapter.getActiveContext() as common.UIAbilityContext;\n"
        "      const resolved = mode !== undefined ? mode : (ctx && ctx.config && ctx.config.colorMode !== undefined ? ctx.config.colorMode : this.themeSource);\n"
        "      if (resolved === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ||\n"
        "          resolved === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {\n"
        "        const filePath = '/data/storage/el2/base/files/.ohos-system-color-mode';\n"
        "        const f = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);\n"
        "        try {\n"
        "          fs.writeSync(f.fd, resolved === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ? 'dark' : 'light');\n"
        "        } finally {\n"
        "          fs.closeSync(f);\n"
        "        }\n"
        "      }\n"
        "    } catch (e) {}\n"
        "  }\n\n"
        "  @LogMethod\n  getSystemNativeTheme(): ConfigurationConstant.ColorMode {",
        "NativeThemeAdapter writeSystemColorModeFile helper",
    )
    ta_text = replace_once(
        ta_text,
        "    this.themeSource = themeSource;\n    this.nativeContext.SetThemeSource(themeSource);",
        "    this.themeSource = themeSource;\n    this.nativeContext.SetThemeSource(themeSource);\n    this.writeSystemColorModeFile(themeSource);",
        "NativeThemeAdapter setSystemNativeTheme persistence",
    )
    ta_text = replace_once(
        ta_text,
        "    this.themeSource = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;\n  }",
        "    this.themeSource = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;\n    setTimeout(() => this.writeSystemColorModeFile(), 1000);\n  }",
        "NativeThemeAdapter constructor initial write",
    )
    theme_adapter.write_text(ta_text, encoding="utf-8")

    web_ability = shell / "web_engine/src/main/ets/ability/WebAbility.ets"
    wa_text = web_ability.read_text(encoding="utf-8")
    wa_text = replace_once(
        wa_text,
        '      if (uri.startsWith("file://docs/")) {\n'
        '        this.openNewWindow(uri.replace("file://docs/", "file:///"));\n'
        '      } else if (uri.startsWith("file:///")) {\n'
        '        this.openNewWindow(uri);\n',
        '      if (uri.startsWith("file://docs/")) {\n'
        '        this.openURL("vscodium://ohos-open?p=" + encodeURIComponent(uri.replace("file://docs/", "file:///")));\n'
        '      } else if (uri.startsWith("file:///")) {\n'
        '        this.openURL("vscodium://ohos-open?p=" + encodeURIComponent(uri));\n',
        "WebAbility onNewWant file URI open bridge",
    )
    wa_text = replace_once(
        wa_text,
        "    if (config.colorMode !== undefined) {\n      this.nativeThemeAdapter?.setSystemNativeTheme(config.colorMode);\n    }",
        "    if (config.colorMode !== undefined) {\n      this.nativeThemeAdapter?.setSystemNativeTheme(config.colorMode);\n      this.nativeThemeAdapter?.writeSystemColorModeFile(config.colorMode);\n    }",
        "WebAbility onConfigurationUpdate write color mode",
    )
    wa_text = replace_once(
        wa_text,
        "    this.nativeContext.OnAbilityCreated(this.abilityId);",
        "    this.nativeContext.OnAbilityCreated(this.abilityId);\n    setTimeout(() => this.nativeThemeAdapter?.writeSystemColorModeFile(), 500);",
        "WebAbility onCreate initial color mode write",
    )
    web_ability.write_text(wa_text, encoding="utf-8")

    index_path = shell / "electron/src/main/ets/pages/Index.ets"
    index_path.write_text(PERMISSION_INDEX_ETS, encoding="utf-8")
    node_handle_path = shell / "electron/src/main/ets/pages/NodeHandleWindow.ets"
    node_handle_path.write_text(PERMISSION_NODE_HANDLE_ETS, encoding="utf-8")

    web_mod_path = shell / "web_engine/src/main/module.json5"
    web_mod = loads_json5(web_mod_path.read_text())
    web_mod["module"]["requestPermissions"] = BASE_PERMISSIONS
    write_json(web_mod_path, web_mod)

    cmd_args_path = shell / "web_engine/src/main/ets/utils/CmdArgsHelper.ets"
    ca_text = cmd_args_path.read_text(encoding="utf-8")
    ca_text = replace_once(
        ca_text,
        '    "--inspect",\n',
        '',
        "remove default Node inspector flag from CmdArgsHelper DEFAULT_ARGS",
    )
    cmd_args_path.write_text(ca_text, encoding="utf-8")


if __name__ == "__main__":
    main()
