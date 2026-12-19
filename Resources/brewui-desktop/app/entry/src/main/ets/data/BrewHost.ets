import http from '@ohos.net.http';
import fileIo from '@ohos.file.fs';
import { T } from './I18n';

const BASE_URL = 'http://127.0.0.1:19877';
const UNAVAILABLE = T('无法连接 BrewUI 执行端。请在终端运行 brew-services start brewui-desktop，然后刷新。');
let tokenPaths: string[] = [];

export function configureBrewHost(filesDir: string, resourceDir: string): void {
  tokenPaths = [`${resourceDir}/resources/app/brewui-host-token`, `${filesDir}/brewui-host-token`];
}

export function currentHostToken(): string {
  return readToken();
}

function readToken(): string {
  for (const file of tokenPaths) {
    try {
      const token = fileIo.readTextSync(file).trim();
      if (/^[0-9a-f]{64}$/.test(token)) return token;
    } catch (error) { /* Try the legacy pairing file. */ }
  }
  throw new Error(T('BrewUI 尚未与本机宿主配对。'));
}

interface StartRequest { arguments: string[]; }
interface BrewEnvSaveRequest { content: string; }
interface HostReply { id?: string; error?: string; }
export interface BrewJobStatus { exitCode: number | null; output: string; cancelled: boolean; }
interface BrewStreamStatus extends BrewJobStatus { offset?: number; length?: number; }
export interface BrewService { name: string; pid: number; status: string; }
export interface BrewServiceInfo {
  name?: string;
  type?: string;
  enabled?: string;
  status?: string;
  pidfile?: string;
  unit?: string;
  command?: string;
  log?: string;
  env?: string;
  pid?: string;
  restarts?: string;
  controllable?: string;
}
export interface BrewServiceLog { path: string; content: string; }
export interface BrewEnvData { path: string; content: string; saved?: boolean; }

async function request(path: string, method: http.RequestMethod, bodyText?: string): Promise<string> {
  const token = readToken();
  const client = http.createHttp();
  let result: http.HttpResponse;
  try {
    result = await client.request(BASE_URL + path, {
      method: method,
      header: { 'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json' },
      extraData: bodyText,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 2000,
      readTimeout: 5000,
      usingProxy: false
    });
  } catch (error) {
    throw new Error(UNAVAILABLE);
  } finally {
    client.destroy();
  }
  const text = result.result as string;
  if (result.responseCode < 200 || result.responseCode >= 300) {
    throw new Error((JSON.parse(text) as HostReply).error ?? UNAVAILABLE);
  }
  return text;
}

export async function startJob(args: string[]): Promise<string> {
  const payload: StartRequest = { arguments: args };
  const reply = JSON.parse(await request('/jobs', http.RequestMethod.POST, JSON.stringify(payload))) as HostReply;
  if (!reply.id || !/^[0-9a-f]{32}$/.test(reply.id)) throw new Error(T('宿主返回了无效的任务编号。'));
  return reply.id;
}

export async function queryDesktopAppsState(): Promise<string> {
  return request('/desktop-apps', http.RequestMethod.GET);
}

export async function queryServices(): Promise<BrewService[]> {
  return JSON.parse(await request('/services', http.RequestMethod.GET)) as BrewService[];
}

export async function queryServiceInfo(name: string): Promise<BrewServiceInfo> {
  return JSON.parse(await request('/services/' + encodeURIComponent(name) + '/info', http.RequestMethod.GET)) as BrewServiceInfo;
}

export async function queryServiceLog(name: string): Promise<BrewServiceLog> {
  return JSON.parse(await request('/services/' + encodeURIComponent(name) + '/log', http.RequestMethod.GET)) as BrewServiceLog;
}

export async function loadBrewEnv(): Promise<BrewEnvData> {
  return JSON.parse(await request('/brew-env', http.RequestMethod.GET)) as BrewEnvData;
}

export async function saveBrewEnv(content: string): Promise<BrewEnvData> {
  const payload: BrewEnvSaveRequest = { content: content };
  return JSON.parse(await request('/brew-env', http.RequestMethod.POST, JSON.stringify(payload))) as BrewEnvData;
}

export async function waitForBrewHost(): Promise<void> {
  for (let attempt = 0; attempt < 5; attempt++) {
    try {
      await request('/ready', http.RequestMethod.GET);
      return;
    } catch (error) {
      if (attempt === 4) throw new Error((error as Error).message);
      await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 400); });
    }
  }
}

export async function jobStatus(id: string): Promise<BrewJobStatus> {
  return JSON.parse(await request('/jobs/' + id, http.RequestMethod.GET)) as BrewJobStatus;
}

export async function cancelJob(id: string): Promise<BrewJobStatus> {
  return JSON.parse(await request('/jobs/' + id, http.RequestMethod.DELETE)) as BrewJobStatus;
}

export async function waitForJob(id: string, onStatus: (status: BrewJobStatus) => void,
  timeoutMs: number = 0): Promise<BrewJobStatus> {
  let offset = 0;
  let full = '';
  let exitCode: number | null = null;
  let cancelled = false;
  const startedAt = Date.now();
  for (;;) {
    const streamed = JSON.parse(
      await request('/jobs/' + id + '?offset=' + offset, http.RequestMethod.GET)) as BrewStreamStatus;
    if (typeof streamed.offset === 'number' && streamed.offset >= 0) {
      if (streamed.offset >= offset) {
        full += streamed.output;
      } else {
        full = streamed.output;
      }
      offset = streamed.offset;
    } else {
      full = streamed.output;
    }
    exitCode = streamed.exitCode;
    cancelled = streamed.cancelled;
    onStatus({ exitCode: exitCode, output: full, cancelled: cancelled });
    if (exitCode !== null) return { exitCode: exitCode, output: full, cancelled: cancelled };
    if (timeoutMs > 0 && Date.now() - startedAt >= timeoutMs) {
      try {
        await cancelJob(id);
      } catch (error) { /* ignore cancel failure during timeout */ }
      return { exitCode: null, output: full, cancelled: true };
    }
    await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 150); });
  }
}
