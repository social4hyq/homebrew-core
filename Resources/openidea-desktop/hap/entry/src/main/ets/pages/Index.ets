import common from '@ohos.app.ability.common';
import { Want, wantConstant } from '@kit.AbilityKit';
import { asset } from '@kit.AssetStoreKit';
import { unifiedDataChannel, uniformTypeDescriptor } from '@kit.ArkData';
import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';
import process from '@ohos.process';
import window from '@ohos.window';
import pasteboard from '@ohos.pasteboard';
import image from '@ohos.multimedia.image';
import util from '@ohos.util';
import fs from '@ohos.file.fs';
import notificationManager from '@ohos.notificationManager';
import { picker, fileUri, fileShare } from '@kit.CoreFileKit';
import { NodeContent, promptAction } from '@kit.ArkUI';
import dragController from '@ohos.arkui.dragController';
import {
  EmbeddedWebviewManager,
  RustWebviewNodeController,
  WebviewInitData,
  WebviewStyle,
} from '@ohos-rs/ability';
import * as nativeModule from 'libopenharmony_ability.so';

interface BridgeDownloadResult {
  allow?: boolean;
  tempPath?: string;
}

interface BridgeWebviewStyle {
  x?: number | string;
  y?: number | string;
  visible?: boolean;
  backgroundColor?: string | Color;
}

interface BridgeWebviewInput {
  url?: string;
  id?: string;
  style?: BridgeWebviewStyle;
  javascriptEnable?: boolean;
  devtools?: boolean;
  transparent?: boolean;
  autoplay?: boolean;
  userAgent?: string;
  initializationScripts?: string[];
  headers?: Record<string, string>;
  html?: string;
  onDragAndDrop?: (event: string) => void;
  onDownloadStart?: (url: string, tempPath: string | undefined) => BridgeDownloadResult;
  onDownloadEnd?: (url: string, tempPath: string | undefined, success: boolean) => void;
  onNavigationRequest?: (url: string) => boolean;
  onTitleChange?: (title: string) => void;
}

interface AvoidAreaResult {
  type: number;
  area: Object;
}

interface BridgeHelper {
  exit: (code: number) => void;
  requestPermission: (permission: string | string[]) => Promise<number | number[]>;
  getWindowAvoidArea: (type: number) => AvoidAreaResult | undefined;
  createWebview: (data: BridgeWebviewInput) => object;
  createEmbeddedWebview: (data: BridgeWebviewInput) => object;
  ohosPickPaths: (json: string) => Promise<string>;
  ohosMessageDialog: (json: string) => Promise<string>;
  ohosClipboardWrite: (json: string) => Promise<string>;
  ohosClipboardRead: () => Promise<string>;
  ohosClipboardHasText: () => Promise<string>;
  ohosWindowAction: (json: string) => string;
  ohosWindowState: () => string;
  ohosWindowFocused: () => Promise<string>;
  ohosTakePendingUris: () => Promise<string>;
  ohosClipboardWriteImage: (json: string) => Promise<string>;
  ohosClipboardReadImage: () => Promise<string>;
  ohosClipboardHasImage: () => Promise<string>;
  ohosClipboardSetFiles: (json: string) => Promise<string>;
  ohosClipboardReadFiles: () => Promise<string>;
  ohosClipboardHasFiles: () => Promise<string>;
  ohosNotify: (json: string) => Promise<string>;
  ohosOpenExternal: (json: string) => string;
  ohosAsset: (json: string) => string;
  ohosStartDragOut: (json: string) => string;
  ohosTakeDragOutResults: () => string;
  ohosTakePendingDrops: () => Promise<string>;
}

interface PickFilterInput {
  name?: string;
  extensions?: string[];
}

interface PickPathsPayload {
  title?: string;
  defaultPath?: string | null;
  directory?: boolean;
  multiple?: boolean;
  save?: boolean;
  filters?: PickFilterInput[];
}

interface MessageDialogPayload {
  title?: string;
  message?: string;
  buttons?: string[];
}

interface DialogErrorInfo {
  code?: number;
}

interface ClipboardTextPayload {
  text?: string;
}

interface ImagePayload {
  data?: string;
}

interface FilesPayload {
  paths?: string[];
}

interface NotifyPayload {
  title?: string;
  body?: string;
}

interface WindowActionPayload {
  action?: string;
}

interface WindowStateResult {
  status: number;
  layoutFullScreen: boolean;
  isFullScreen: boolean;
}

interface OpenExternalPayload {
  target?: string;
  withProgram?: string | null;
  kind?: string;
}

interface AssetOpPayload {
  op?: string;
  alias?: string;
  b64?: string;
}

interface DragOutPayload {
  id?: number;
  paths?: string[];
}

function assetErrCode(e: Object): number {
  const rec = e as Record<string, Object>;
  return Number(rec['code'] ?? 0);
}

function toLocalFileUri(p: string): string {
  if (p.startsWith('file://')) {
    return p;
  }
  try {
    const u = fileUri.getUriFromPath(p);
    if (u && u.length > 0) {
      return u;
    }
  } catch (_) {
  }
  if (p.startsWith('/')) {
    const existing = toPickerDefaultUri(p);
    if (existing !== undefined) {
      return existing;
    }
  }
  return p;
}

function makeDragPreviewPixelMap(): image.PixelMap {
  const w = 120;
  const h = 48;
  const buf = new ArrayBuffer(w * h * 4);
  const px = new Uint8Array(buf);
  const r = 12;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      let inside = true;
      const cx = x < r ? r - 1 - x : (x >= w - r ? x - (w - r) : 0);
      const cy = y < r ? r - 1 - y : (y >= h - r ? y - (h - r) : 0);
      if (cx > 0 && cy > 0 && cx * cx + cy * cy > r * r) {
        inside = false;
      }
      const o = (y * w + x) * 4;
      if (inside) {
        px[o] = 0x2d;
        px[o + 1] = 0x62;
        px[o + 2] = 0xd9;
        px[o + 3] = 0xff;
      }
    }
  }
  for (let y = 12; y < 36; y++) {
    for (let x = 47; x < 73; x++) {
      if (x === 47 || x === 72 || y === 12 || y === 35 || y === 19 || y === 24 || y === 29) {
        if (x >= 50 && x <= 69 || y <= 12 || y >= 35 || x === 47 || x === 72) {
          const o = (y * w + x) * 4;
          px[o] = 0xff;
          px[o + 1] = 0xff;
          px[o + 2] = 0xff;
          px[o + 3] = 0xff;
        }
      }
    }
  }
  return image.createPixelMapSync(buf, {
    size: { width: w, height: h },
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    alphaType: image.AlphaType.PREMUL,
    editable: false,
  });
}

interface StagedOpenEntry {
  original: string;
  staged: string;
  mtimeNs: number;
  size: number;
  addedAt: number;
}

const stagedOpenMap = new Map<string, StagedOpenEntry>();
let stagedSyncTimerStarted = false;
const activeDragActions: dragController.DragAction[] = [];

function ensureStagedSyncTimer(): void {
  if (stagedSyncTimerStarted) {
    return;
  }
  stagedSyncTimerStarted = true;
  setInterval(() => {
    const now = Date.now();
    const stale: string[] = [];
    stagedOpenMap.forEach((entry: StagedOpenEntry, key: string) => {
      if (now - entry.addedAt > 30 * 60 * 1000) {
        stale.push(key);
        return;
      }
      try {
        const st = fs.statSync(entry.staged);
        if (Number(st.mtimeNs ?? 0) !== entry.mtimeNs || st.size !== entry.size) {
          fs.copyFileSync(entry.staged, entry.original, 0);
          const after = fs.statSync(entry.staged);
          entry.mtimeNs = Number(after.mtimeNs ?? 0);
          entry.size = after.size;
          console.info('OpenIdeaBridge synced external edits back: ' + entry.original);
        }
      } catch (_) {
      }
    });
    for (const k of stale) {
      const item = stagedOpenMap.get(k);
      stagedOpenMap.delete(k);
      if (item) {
        try {
          fs.unlinkSync(item.staged);
        } catch (_) {
        }
      }
    }
  }, 1500);
}

function stageFileForSystemOpen(localPath: string, context: common.UIAbilityContext): string {
  try {
    const dir = context.filesDir + '/external-open';
    try {
      fs.mkdirSync(dir, true);
    } catch (_) {
    }
    const base = localPath.substring(localPath.lastIndexOf('/') + 1);
    const subDir = dir + '/s' + Date.now().toString(36) + Math.floor(Math.random() * 1e6).toString(36);
    fs.mkdirSync(subDir, true);
    const stagedPath = subDir + '/' + base;
    fs.copyFileSync(localPath, stagedPath, 0);
    const st = fs.statSync(stagedPath);
    const u = fileUri.getUriFromPath(stagedPath);
    console.info('OpenIdeaBridge staged external file uri=' + u);
    if (u && u.length > 0) {
      if (stagedOpenMap.size > 64) {
        const oldest = Array.from(stagedOpenMap.keys())[0];
        stagedOpenMap.delete(oldest);
      }
      stagedOpenMap.set(u, { original: localPath, staged: stagedPath, mtimeNs: Number(st.mtimeNs ?? 0), size: st.size, addedAt: Date.now() });
      ensureStagedSyncTimer();
      return u;
    }
  } catch (e) {
    console.error('OpenIdeaBridge stage external file failed: ' + JSON.stringify(e));
  }
  return toLocalFileUri(localPath);
}

function pushJsonQueue(key: string, item: string): void {
  const cur: string[] = AppStorage.get<string[]>(key) ?? [];
  AppStorage.setOrCreate(key, [...cur, item]);
}

function bridgeErr(e: Object): string {
  return (e as Error).message ?? 'operation failed';
}

function defaultDirAndName(defaultPath: string | null | undefined): string[] {
  if (defaultPath === null || defaultPath === undefined || defaultPath.length === 0) {
    return [];
  }
  const clean = defaultPath.split('\\').join('/');
  const idx = clean.lastIndexOf('/');
  if (idx < 0) {
    return ['', clean];
  }
  return [clean.substring(0, idx), clean.substring(idx + 1)];
}

function toPickerDefaultUri(localPath: string): string | undefined {
  if (localPath.length === 0) {
    return undefined;
  }
  if (localPath.startsWith('/storage/Users/currentUser/')) {
    const rest = localPath.substring('/storage/Users/currentUser/'.length);
    return 'file://docs/storage/Users/currentUser/' + encodeURIComponent(rest).split('%2F').join('/');
  }
  if (localPath.startsWith('/storage/media/100/local/files/')) {
    const rest = localPath.substring('/storage/media/100/local/files/'.length);
    return 'file://docs/storage/Users/currentUser/' + encodeURIComponent(rest).split('%2F').join('/');
  }
  if (localPath.startsWith('/data/storage/')) {
    try {
      return fileUri.getUriFromPath(localPath);
    } catch (_) {
      return undefined;
    }
  }
  return undefined;
}

function buildSuffixFilters(filters: PickFilterInput[] | undefined): string[] | undefined {
  if (!filters || filters.length === 0) {
    return undefined;
  }
  const out: string[] = [];
  for (const f of filters) {
    const exts = (f.extensions ?? []).filter((e: string) => e.trim().length > 0).map((e: string) => {
      const t = e.trim();
      return t.startsWith('.') ? t : '.' + t;
    });
    if (exts.length === 0 || exts.indexOf('.*') >= 0 || exts.indexOf('.') >= 0) {
      continue;
    }
    const desc = f.name && f.name.length > 0 ? f.name : exts.join(',');
    const entry = desc + '|' + exts.join(',');
    if (entry.length <= 100) {
      out.push(entry);
    }
  }
  return out.length > 0 ? out : undefined;
}

function copyStyle(target: Record<string, Object>, source: BridgeWebviewStyle): Record<string, Object> {
  const s = source as Record<string, Object>;
  for (const key of Object.keys(s)) {
    target[key] = s[key];
  }
  return target;
}

async function persistPickedUris(uris: string[]): Promise<void> {
  if (uris.length === 0) {
    return;
  }
  try {
    const policies: fileShare.PolicyInfo[] = uris.map((u: string): fileShare.PolicyInfo => {
      return { uri: u, operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE };
    });
    await fileShare.persistPermission(policies);
  } catch (e) {
    console.info('OpenIdeaBridge persistent URI grant unavailable (session grant): ' + bridgeErr(e as Object));
  }
}

function buildHelper(
  context: common.UIAbilityContext,
  webviewController: RustWebviewNodeController,
  embeddedWebviewManager: EmbeddedWebviewManager,
): BridgeHelper {
  const createOne = (data: BridgeWebviewInput, isMain: boolean): object => {
    const initScripts: ScriptItem[] = (data.initializationScripts ?? []).map((s: string) => {
      return { script: s, scriptRules: ['*'] } as ScriptItem;
    });
    const styleInit: WebviewStyle = {};
    if (data.style) {
      copyStyle(styleInit as Record<string, Object>, data.style);
    }
    const init: WebviewInitData = {
      webTag: data.id,
      url: data.url ?? '',
      html: data.html,
      headers: data.headers,
      style: styleInit,
      javascriptEnable: data.javascriptEnable ?? true,
      userAgent: data.userAgent,
      devtools: data.devtools ?? true,
      autoplay: data.autoplay ?? false,
      initializationScripts: initScripts,
      onDragAndDrop: data.onDragAndDrop,
      onDownloadStart: data.onDownloadStart,
      onDownloadEnd: data.onDownloadEnd,
      onNavigationRequest: data.onNavigationRequest,
      onTitleChange: data.onTitleChange,
    };
    if (data.transparent && !init.style?.backgroundColor) {
      styleInit.backgroundColor = Color.Transparent;
    }
    const ret = isMain ? webviewController.addWebview(init) : embeddedWebviewManager.createWebview(init);
    console.info(`OpenIdeaView created webview tag=${ret.webTag} url=${init.url}`);
    const applyStyle = (style: BridgeWebviewStyle): void => {
      if (!init.style) {
        init.style = {};
      }
      copyStyle(init.style as Record<string, Object>, style);
      if (isMain) {
        webviewController.updateWebviewStyle(ret.webTag, init.style as WebviewStyle);
      } else {
        embeddedWebviewManager.updateWebviewStyle(ret.webTag, init.style as WebviewStyle);
      }
    };
    const ctrl = ret.controller;
    ctrl.setBackgroundColor = (color: string): void => {
      const s: BridgeWebviewStyle = { backgroundColor: color };
      applyStyle(s);
    };
    ctrl.setVisible = (visible: boolean): void => {
      const s: BridgeWebviewStyle = { visible: visible };
      applyStyle(s);
    };
    ctrl.dispose = (): void => {
      const tag = ret.webTag;
      applyStyle({ visible: false });
      setTimeout((): void => {
        if (isMain) {
          webviewController.removeWebview(tag);
        } else {
          embeddedWebviewManager.removeWebview(tag);
        }
      }, 150);
    };
    return ctrl;
  };

  return {
    exit: (code: number): void => {
      const pm = new process.ProcessManager();
      pm.exit(code);
    },
    requestPermission: async (permission: string | string[]): Promise<number | number[]> => {
      const isArray = Array.isArray(permission);
      const list = (isArray ? permission : [permission]) as Permissions[];
      try {
        const atManager = abilityAccessCtrl.createAtManager();
        const res = await atManager.requestPermissionsFromUser(context, list);
        const codes = (res.authResults ?? []) as number[];
        return isArray ? codes : (codes[0] ?? -1);
      } catch (e) {
        return isArray ? [] : -1;
      }
    },
    getWindowAvoidArea: (type: number): AvoidAreaResult | undefined => {
      try {
        const win = context.windowStage.getMainWindowSync();
        const area = win.getWindowAvoidArea(type as window.AvoidAreaType);
        const out: AvoidAreaResult = { type: type, area: area };
        return out;
      } catch (e) {
        return undefined;
      }
    },
    createWebview: (data: BridgeWebviewInput): object => createOne(data, true),
    createEmbeddedWebview: (data: BridgeWebviewInput): object => createOne(data, false),
    ohosPickPaths: async (json: string): Promise<string> => {
      try {
        const opts = JSON.parse(json) as PickPathsPayload;
        const docPicker = new picker.DocumentViewPicker(context);
        const suffixFilters = buildSuffixFilters(opts.filters);
        const dirAndName = defaultDirAndName(opts.defaultPath);
        if (opts.save ?? false) {
          const so = new picker.DocumentSaveOptions();
          if (dirAndName.length === 2 && dirAndName[1].length > 0) {
            so.newFileNames = [dirAndName[1]];
          }
          if (dirAndName.length > 0) {
            const dirUri = toPickerDefaultUri(dirAndName[0]);
            if (dirUri !== undefined) {
              so.defaultFilePathUri = dirUri;
            }
          }
          if (suffixFilters !== undefined) {
            so.fileSuffixChoices = suffixFilters;
          }
          const uris = await docPicker.save(so);
          await persistPickedUris(uris);
          return JSON.stringify(uris);
        }
        const sel = new picker.DocumentSelectOptions();
        sel.selectMode = (opts.directory ?? false) ? picker.DocumentSelectMode.FOLDER : picker.DocumentSelectMode.FILE;
        sel.maxSelectNumber = (opts.multiple ?? false) ? 20 : 1;
        if (dirAndName.length > 0 && dirAndName[0].length > 0) {
          const dirUri = toPickerDefaultUri(dirAndName[0]);
          if (dirUri !== undefined) {
            sel.defaultFilePathUri = dirUri;
          }
        }
        if (suffixFilters !== undefined && !(opts.directory ?? false)) {
          sel.fileSuffixFilters = suffixFilters;
        }
        const uris = await docPicker.select(sel);
        await persistPickedUris(uris);
        return JSON.stringify(uris);
      } catch (e) {
        console.error('OpenIdeaBridge pickPaths failed: ' + bridgeErr(e as Object));
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
    ohosMessageDialog: async (json: string): Promise<string> => {
      try {
        const payload = JSON.parse(json) as MessageDialogPayload;
        const labels = payload.buttons && payload.buttons.length > 0 ? payload.buttons : ['OK'];
        const buttonModels: promptAction.Button[] = labels.map((label: string): promptAction.Button => {
          return { text: label, color: '#ff0a59f7' };
        });
        const options: promptAction.ShowDialogOptions = {
          title: payload.title ?? '',
          message: payload.message ?? '',
          buttons: buttonModels,
        };
        const win = context.windowStage.getMainWindowSync();
        const uiContext = win.getUIContext();
        const resp = await uiContext.getPromptAction().showDialog(options);
        return String(resp.index);
      } catch (e) {
        console.info('OpenIdeaBridge messageDialog dismissed/closed: ' + bridgeErr(e as Object));
        return '-1';
      }
    },
    ohosClipboardWrite: async (json: string): Promise<string> => {
      try {
        const payload = JSON.parse(json) as ClipboardTextPayload;
        const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, payload.text ?? '');
        await pasteboard.getSystemPasteboard().setData(data);
        return 'ok';
      } catch (e) {
        console.info('OpenIdeaBridge clip write ERR: ' + bridgeErr(e as Object));
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
    ohosClipboardRead: async (): Promise<string> => {
      try {
        const data = await pasteboard.getSystemPasteboard().getData();
        const rawText = data.getPrimaryText();
        const text: string = rawText ?? '';
        return JSON.stringify(text.length > 0 || data.hasType(pasteboard.MIMETYPE_TEXT_PLAIN) ? text : null);
      } catch (e) {
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
    ohosClipboardHasText: async (): Promise<string> => {
      try {
        const data = await pasteboard.getSystemPasteboard().getData();
        const rawText = data.getPrimaryText();
        const text: string = rawText ?? '';
        return text.length > 0 || data.hasType(pasteboard.MIMETYPE_TEXT_PLAIN) ? 'true' : 'false';
      } catch (e) {
        return 'false';
      }
    },
    ohosWindowAction: (json: string): string => {
      try {
        const payload = JSON.parse(json) as WindowActionPayload;
        const win = context.windowStage.getMainWindowSync();
        const onErr = (err: Error): void => {
          console.info('OpenIdeaBridge window action failed: ' + (err.message ?? 'unknown'));
        };
        switch (payload.action ?? '') {
          case 'minimize':
            win.minimize().catch(onErr);
            break;
          case 'restore': {
            const st = Number(win.getWindowStatus());
            if (st === 3) {
              win.restore().catch(onErr);
            } else {
              win.recover().catch(onErr);
            }
            break;
          }
          case 'maximize':
            win.maximize(window.MaximizePresentation.FOLLOW_APP_IMMERSIVE_SETTING).catch(onErr);
            break;
          case 'startDrag':
            win.startMoving().catch(onErr);
            break;
          case 'close':
            context.terminateSelf().catch(onErr);
            break;
          case 'fullscreenOn':
            win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE).catch(onErr);
            break;
          case 'fullscreenOff':
            win.recover().catch(onErr);
            break;
          default:
            return 'ERR:unknown window action';
        }
        return 'ok';
      } catch (e) {
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
    ohosWindowState: (): string => {
      try {
        const win = context.windowStage.getMainWindowSync();
        const props = win.getWindowProperties();
        const out: WindowStateResult = {
          status: Number(win.getWindowStatus()),
          layoutFullScreen: props.isLayoutFullScreen,
          isFullScreen: props.isFullScreen,
        };
        return JSON.stringify(out);
      } catch (e) {
        return '{"status":0,"layoutFullScreen":false,"isFullScreen":false}';
      }
    },
    ohosWindowFocused: async (): Promise<string> => {
      try {
        const w = context.windowStage.getMainWindowSync();
        return w.isFocused() ? 'true' : 'false';
      } catch (_) {
        return 'false';
      }
    },
    ohosTakePendingUris: async (): Promise<string> => {
      const cur: string[] = AppStorage.get<string[]>('openideaPendingUris') ?? [];
      AppStorage.setOrCreate('openideaPendingUris', []);
      return JSON.stringify(cur);
    },
    ohosOpenExternal: (json: string): string => {
      try {
        const p = JSON.parse(json) as OpenExternalPayload;
        const target = p.target ?? '';
        if (target.length === 0) {
          return 'ERR:empty target';
        }
        const isUrl = (p.kind ?? '') === 'url' || target.startsWith('http://') || target.startsWith('https://') ||
          target.startsWith('mailto:') || target.startsWith('tel:');
        const isReveal = (p.kind ?? '') === 'reveal';
        let uri = target;
        if (!isUrl && !isReveal) {
          uri = stageFileForSystemOpen(target, context);
        }
        const want: Want = {
          action: 'ohos.want.action.viewData',
          uri: uri,
          flags: isUrl
            ? wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
            : (wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION | wantConstant.Flags.FLAG_AUTH_WRITE_URI_PERMISSION),
        };
        if (isReveal) {
          let dir = target;
          if (!dir.endsWith('/')) {
            const idx = dir.lastIndexOf('/');
            dir = idx > 0 ? dir.substring(0, idx) : '/';
          }
          uri = 'filemanager://openDirectory';
          want.uri = uri;
          want.bundleName = 'com.huawei.hmos.filemanager';
          want.parameters = { fileUri: toLocalFileUri(dir) };
        } else if (!isUrl) {
          const seg = target.split('/').pop() ?? '';
          const dot = seg.lastIndexOf('.');
          const ext = dot > 0 && dot < seg.length - 1 ? seg.substring(dot + 1).toLowerCase() : '';
          if (ext.length > 0) {
            try {
              want.type = uniformTypeDescriptor.getUniformDataTypeByFilenameExtension(ext);
            } catch (_) {
            }
          }
          if (['md', 'markdown'].indexOf(ext) >= 0) {
            want.type = 'text/markdown';
          }
        }
        console.info('OpenIdeaBridge openExternal want action=' + (want.action ?? '') + ' uri=' + (want.uri ?? '') + ' type=' + (want.type ?? '') + ' flags=' + String(want.flags ?? 0));
        const prog = p.withProgram;
        if (prog && prog.indexOf('/') < 0 && prog.indexOf('.') > 0) {
          want.bundleName = prog;
        }
        context.startAbility(want).catch((e: Object) => {
          console.error('OpenIdeaBridge startAbility failed uri=' + uri + ' err=' + bridgeErr(e));
        });
        return 'ok';
      } catch (e) {
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
    ohosAsset: (json: string): string => {
      try {
        const p = JSON.parse(json) as AssetOpPayload;
        const op = p.op ?? '';
        const aliasStr = p.alias ?? '';
        if (aliasStr.length === 0) {
          return 'ERR:empty asset alias';
        }
        const aliasBytes = new util.TextEncoder().encodeInto(aliasStr);
        const q = new Map<asset.Tag, asset.Value>();
        q.set(asset.Tag.ALIAS, aliasBytes);
        if (op === 'set') {
          const valueBytes = new util.Base64Helper().decodeSync(p.b64 ?? '');
          const copy = new Uint8Array(valueBytes.length);
          copy.set(valueBytes);
          const m = new Map<asset.Tag, asset.Value>();
          m.set(asset.Tag.ALIAS, aliasBytes);
          m.set(asset.Tag.SECRET, copy);
          m.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_UNLOCKED);
          m.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
          m.set(asset.Tag.DATA_LABEL_NORMAL_1, new util.TextEncoder().encodeInto('openidea.secret'));
          asset.addSync(m);
          return 'ok';
        }
        if (op === 'get') {
          q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
          let rows: Array<asset.AssetMap> = [];
          try {
            rows = asset.querySync(q);
          } catch (e) {
            if (assetErrCode(e as Object) === 24000002) {
              return '{"found":false}';
            }
            throw e as Error;
          }
          if (rows.length === 0) {
            return '{"found":false}';
          }
          const v = rows[0].get(asset.Tag.SECRET);
          if (!(v instanceof Uint8Array)) {
            return '{"found":false}';
          }
          const b64 = new util.Base64Helper().encodeToStringSync(v);
          return '{"found":true,"b64":"' + b64 + '"}';
        }
        if (op === 'del') {
          try {
            asset.removeSync(q);
          } catch (e) {
            if (assetErrCode(e as Object) === 24000002) {
              return 'ok';
            }
            throw e as Error;
          }
          return 'ok';
        }
        return 'ERR:unknown asset op';
      } catch (e) {
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
    ohosStartDragOut: (json: string): string => {
      try {
        const p = JSON.parse(json) as DragOutPayload;
        const paths = p.paths ?? [];
        const dragId = p.id ?? 0;
        if (paths.length === 0) {
          return 'ERR:empty drag paths';
        }
        const records: unifiedDataChannel.File[] = [];
        const dragDir = context.filesDir + '/drag-out-files';
        try {
          fs.mkdirSync(dragDir, true);
        } catch (_) {
        }
        const batchDir = dragDir + '/b' + Date.now().toString(36) + Math.floor(Math.random() * 1e5).toString(36);
        try {
          fs.mkdirSync(batchDir, true);
        } catch (e) {
          return 'ERR:create drag batch dir failed ' + bridgeErr(e as Object);
        }
        for (const path of paths) {
          const base = path.substring(path.lastIndexOf('/') + 1);
          const stagedPath = batchDir + '/' + base;
          try {
            fs.copyFileSync(path, stagedPath, 0);
          } catch (e) {
            return 'ERR:stage drag file failed ' + base + ': ' + bridgeErr(e as Object);
          }
          const f = new unifiedDataChannel.File();
          f.uri = fileUri.getUriFromPath(stagedPath);
          records.push(f);
        }
        console.info('OpenIdeaBridge dragOut staged ' + String(records.length) + ' files uri0=' + records[0].uri);
        const ud = new unifiedDataChannel.UnifiedData(records[0]);
        for (const f of records.slice(1)) {
          ud.addRecord(f);
        }
        const preview: DragItemInfo = { pixelMap: makeDragPreviewPixelMap() };
        const win = context.windowStage.getMainWindowSync();
        const dc = win.getUIContext().getDragController();
        const da = dc.createDragAction([preview], { pointerId: 0, data: ud });
        activeDragActions.push(da);
        let finished = false;
        const finish = (dropped: boolean): void => {
          if (finished) {
            return;
          }
          finished = true;
          const idx = activeDragActions.indexOf(da);
          if (idx >= 0) {
            activeDragActions.splice(idx, 1);
          }
          try {
            da.off('statusChange');
          } catch (_) {
          }
          pushJsonQueue('openideaDragOutResults', '{"id":' + String(dragId) + ',"dropped":' + (dropped ? 'true' : 'false') + '}');
        };
        da.on('statusChange', (info: dragController.DragAndDropInfo) => {
          console.info('OpenIdeaBridge dragAction status=' + String(info.status));
          if (Number(info.status) === 1) {
            const code = Number(info.event.getResult());
            console.info('OpenIdeaBridge dragAction end result=' + String(code));
            finish(code === 0);
          }
        });
        da.startDrag().catch((e: Object) => {
          console.error('OpenIdeaBridge startDrag error: ' + bridgeErr(e as Object));
          finish(false);
        });
        return 'ok';
      } catch (e) {
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
    ohosTakeDragOutResults: (): string => {
      const cur: string[] = AppStorage.get<string[]>('openideaDragOutResults') ?? [];
      AppStorage.setOrCreate('openideaDragOutResults', []);
      return '[' + cur.join(',') + ']';
    },
    ohosTakePendingDrops: async (): Promise<string> => {
      const cur: string[] = AppStorage.get<string[]>('openideaPendingDrops') ?? [];
      AppStorage.setOrCreate('openideaPendingDrops', []);
      return '[' + cur.join(',') + ']';
    },
    ohosClipboardWriteImage: async (json: string): Promise<string> => {
      try {
        const p = JSON.parse(json) as ImagePayload;
        const bytes: Uint8Array = new util.Base64Helper().decodeSync(p.data ?? '');
        const ab: ArrayBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;
        const source = image.createImageSource(ab);
        const pm = await source.createPixelMap();
        const d = pasteboard.createData(pasteboard.MIMETYPE_PIXELMAP, pm);
        await pasteboard.getSystemPasteboard().setData(d);
        return 'ok';
      } catch (e) {
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
    ohosClipboardReadImage: async (): Promise<string> => {
      try {
        const d = await pasteboard.getSystemPasteboard().getData();
        if (!d.hasType(pasteboard.MIMETYPE_PIXELMAP)) {
          return JSON.stringify(null);
        }
        const pm = d.getPrimaryPixelMap();
        const packer = image.createImagePacker();
        const out: ArrayBuffer = await packer.packToData(pm, { format: 'image/png', quality: 100 });
        const b64 = new util.Base64Helper().encodeToStringSync(new Uint8Array(out));
        return JSON.stringify(b64);
      } catch (_) {
        return JSON.stringify(null);
      }
    },
    ohosClipboardHasImage: async (): Promise<string> => {
      try {
        const d = await pasteboard.getSystemPasteboard().getData();
        return d.hasType(pasteboard.MIMETYPE_PIXELMAP) ? 'true' : 'false';
      } catch (_) {
        return 'false';
      }
    },
    ohosClipboardSetFiles: async (json: string): Promise<string> => {
      try {
        const p = JSON.parse(json) as FilesPayload;
        const paths: string[] = p.paths ?? [];
        if (paths.length === 0) {
          return 'ERR:empty file list';
        }
        const uris: string[] = paths.map((u: string) => u.startsWith('file://') ? u : fileUri.getUriFromPath(u));
        const d = pasteboard.createData(pasteboard.MIMETYPE_TEXT_URI, uris[0]);
        for (const u of uris.slice(1)) {
          d.addUriRecord(u);
        }
        await pasteboard.getSystemPasteboard().setData(d);
        return 'ok';
      } catch (e) {
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
    ohosClipboardReadFiles: async (): Promise<string> => {
      try {
        const d = await pasteboard.getSystemPasteboard().getData();
        const out: string[] = [];
        const n = d.getRecordCount();
        for (let i = 0; i < n; i++) {
          const r = d.getRecord(i);
          if (r.uri.length > 0) {
            out.push(r.uri);
          }
        }
        return JSON.stringify(out);
      } catch (_) {
        return JSON.stringify([]);
      }
    },
    ohosClipboardHasFiles: async (): Promise<string> => {
      try {
        const d = await pasteboard.getSystemPasteboard().getData();
        return d.hasType(pasteboard.MIMETYPE_TEXT_URI) ? 'true' : 'false';
      } catch (_) {
        return 'false';
      }
    },
    ohosNotify: async (json: string): Promise<string> => {
      try {
        const p = JSON.parse(json) as NotifyPayload;
        const title = p.title ?? '';
        const body = p.body ?? '';
        try {
          const atManager = abilityAccessCtrl.createAtManager();
          await atManager.requestPermissionsFromUser(context, ['ohos.permission.NOTIFICATION' as Permissions]);
        } catch (_) {
        }
        const req: notificationManager.NotificationRequest = {
          notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
          id: Math.floor(Date.now() % 1000000) + Math.floor(Math.random() * 1000),
          content: {
            notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
            normal: { title: title, text: body },
          },
        };
        try {
          await notificationManager.publish(req);
          return 'ok';
        } catch (e1) {
          try {
            await notificationManager.requestEnableNotification(context);
            await notificationManager.publish(req);
            return 'ok';
          } catch (e2) {
            return 'ERR:' + bridgeErr(e2 as Object);
          }
        }
      } catch (e) {
        return 'ERR:' + bridgeErr(e as Object);
      }
    },
  };
}

@Entry
@Component
struct Index {
  private rootSlot: NodeContent = new NodeContent();
  private webviewController: RustWebviewNodeController = new RustWebviewNodeController(this.getUIContext());
  private embeddedWebviewManager: EmbeddedWebviewManager = new EmbeddedWebviewManager(this.getUIContext());
  @State private permissionGranted: boolean = false;
  @State private waitingForGrant: boolean = false;
  @State private permissionBusy: boolean = false;
  @State private permissionError: string = '';
  private permissionTimer: number = -1;
  private nativeStarted: boolean = false;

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

  private startPermissionPolling(): void {
    if (this.permissionTimer >= 0) {
      return;
    }
    this.permissionTimer = setInterval(() => {
      if (this.hasFullDiskAccess()) {
        this.stopPermissionPolling();
        this.waitingForGrant = false;
        this.permissionGranted = true;
        this.startNativeApp();
      }
    }, 1000);
  }

  private stopPermissionPolling(): void {
    if (this.permissionTimer >= 0) {
      clearInterval(this.permissionTimer);
      this.permissionTimer = -1;
    }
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
        this.startNativeApp();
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

  private startNativeApp(): void {
    if (this.nativeStarted) {
      return;
    }
    this.nativeStarted = true;
    const context = getContext(this) as common.UIAbilityContext;
    const helper = buildHelper(context, this.webviewController, this.embeddedWebviewManager);
    nativeModule.render(helper, this.rootSlot);
  }

  aboutToAppear(): void {
    if (this.hasFullDiskAccess()) {
      this.permissionGranted = true;
      this.startNativeApp();
    } else {
      this.requestFullDiskPermission();
    }
  }

  aboutToDisappear(): void {
    this.stopPermissionPolling();
  }

  onPageShow(): void {
    if (!this.permissionGranted && this.hasFullDiskAccess()) {
      this.stopPermissionPolling();
      this.permissionGranted = true;
      this.startNativeApp();
    }
  }

  onBackPress(): boolean {
    if (this.permissionGranted && typeof nativeModule.onBackPressIntercept === 'function') {
      return nativeModule.onBackPressIntercept();
    }
    return false;
  }

  build() {
    if (this.permissionGranted) {
      Stack() {
        ContentSlot(this.rootSlot)
        Row() {
          Column() {
            NodeContainer(this.webviewController)
              .height('100%')
              .width('100%')
          }
          .width('100%')
        }
        .height('100%')
        .hitTestBehavior(HitTestMode.Transparent)
      }
    } else {
      Column({ space: 16 }) {
        Text('允许 OpenIDEA 访问本机文件')
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .fontColor('#eeeeee')
          .textAlign(TextAlign.Center)
        Text(this.waitingForGrant
          ? '请在系统设置中开启“允许访问全盘文件”。开启后会自动进入 OpenIDEA。'
          : 'OpenIDEA 需要访问用户目录以打开项目、保存文件并启动终端工具。仅需在首次启动时开启一次“允许访问全盘文件”。')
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
}
