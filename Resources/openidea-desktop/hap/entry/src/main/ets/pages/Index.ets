import common from '@ohos.app.ability.common';
import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import process from '@ohos.process';
import window from '@ohos.window';
import pasteboard from '@ohos.pasteboard';
import image from '@ohos.multimedia.image';
import util from '@ohos.util';
import notificationManager from '@ohos.notificationManager';
import { picker, fileUri, fileShare } from '@kit.CoreFileKit';
import { NodeContent, promptAction } from '@kit.ArkUI';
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

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const helper = buildHelper(context, this.webviewController, this.embeddedWebviewManager);
    nativeModule.render(helper, this.rootSlot);
  }

  onBackPress(): boolean {
    if (typeof nativeModule.onBackPressIntercept === 'function') {
      return nativeModule.onBackPressIntercept();
    }
    return false;
  }

  build() {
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
  }
}
