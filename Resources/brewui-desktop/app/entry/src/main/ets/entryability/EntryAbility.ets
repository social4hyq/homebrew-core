import { AbilityConstant, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { certificateManager } from '@kit.DeviceCertificateKit';
import { util } from '@kit.ArkTS';
import connection from '@ohos.net.connection';
import fs from '@ohos.file.fs';
import hilog from '@ohos.hilog';
import { LazyPlugin, NativeAbility } from '@ohos-rs/ability';
import { AppControlPlugin } from '@ohos-rs/ability-plugin-app-control';
import { ClipboardPlugin } from '@ohos-rs/ability-plugin-clipboard';
import { FilesPlugin } from '@ohos-rs/ability-plugin-files';
import { MenuPlugin } from '@ohos-rs/ability-plugin-menu';
import { NotificationPlugin } from '@ohos-rs/ability-plugin-notification';
import { PermissionPlugin } from '@ohos-rs/ability-plugin-permission';
import { SystemStatePlugin } from '@ohos-rs/ability-plugin-system-state';
import { UrlPlugin } from '@ohos-rs/ability-plugin-url';
import { WindowPlugin } from '@ohos-rs/ability-plugin-window';
import brewuiBridge from 'libbrewui_bridge.so';

const TAG = 'BrewUI';

const HOST_HOME = '/storage/Users/currentUser';
const HOST_STATE_DIR = HOST_HOME + '/.local/state/brewui';
const HOST_RUNTIME_PATH = HOST_STATE_DIR + '/brewui-host';
const HOST_PID_FILE = HOST_STATE_DIR + '/brewui-host.pid';
const HOST_LOG_FILE = HOST_STATE_DIR + '/brewui-host.log';

interface BrewUiHostEnv {
  home: string;
  prefix: string;
  filesDir: string;
  cacheDir: string;
  resourceDir: string;
  proxyFile: string;
  caCertFile: string;
  token: string;
}

interface SystemProxyConfig {
  host: string;
  port: number;
  username: string;
  password: string;
  exclusionList: string[];
  ca_cert_file: string;
}

export default class EntryAbility extends NativeAbility {
  public moduleName: string = 'openharmony_ability';
  public defaultPage: boolean = true;
  public bridgePlugins = [
    new LazyPlugin(() => new AppControlPlugin()),
    new LazyPlugin(() => new ClipboardPlugin()),
    new LazyPlugin(() => new PermissionPlugin()),
    new LazyPlugin(() => new FilesPlugin()),
    new LazyPlugin(() => new MenuPlugin({ showMenuBar: false })),
    new LazyPlugin(() => new NotificationPlugin({ scheme: 'brewui' })),
    new LazyPlugin(() => new SystemStatePlugin()),
    new LazyPlugin(() => new UrlPlugin()),
    new LazyPlugin(() => new WindowPlugin()),
  ];

  private tokenPaths: string[] = [];
  private embeddedHostStarted: boolean = false;
  private proxyRefreshGeneration: number = 0;
  private userCaRefreshGeneration: number = 0;

  private configureTokenPaths(): void {
    this.tokenPaths = [
      `${this.context.resourceDir}/resources/app/brewui-host-token`,
      `${this.context.filesDir}/brewui-host-token`,
    ];
  }

  private currentHostToken(): string {
    for (const file of this.tokenPaths) {
      try {
        const token = fs.readTextSync(file).trim();
        if (/^[0-9a-f]{64}$/.test(token)) {
          return token;
        }
      } catch (error) {
        // Try the next token location.
      }
    }
    throw new Error('BrewUI 尚未与本机宿主配对。');
  }

  private resolveBrewPrefix(): string {
    const candidates: string[] = [HOST_HOME + '/.harmonybrew', '/opt/harmonybrew'];
    for (const prefix of candidates) {
      try {
        if (fs.accessSync(prefix)) {
          return prefix;
        }
      } catch (error) {
        // Try the next prefix.
      }
    }
    return HOST_HOME + '/.harmonybrew';
  }

  private writeSandboxFile(path: string, content: string): void {
    const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, content);
    } finally {
      fs.closeSync(file.fd);
    }
  }

  private proxyFilePath(): string {
    return `${this.context.filesDir}/brewui-proxy.json`;
  }

  private caCertFilePath(): string {
    return `${this.context.filesDir}/user-ca-bundle.pem`;
  }

  private removeIfPresent(path: string): void {
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (error) {
      // Nothing to remove.
    }
  }

  private writeSandboxFileAtomic(path: string, content: string): boolean {
    const tempPath = `${path}.tmp`;
    try {
      this.writeSandboxFile(tempPath, content);
      fs.renameSync(tempPath, path);
      return true;
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(0x0000, TAG, 'write %{public}s failed: %{public}s', path, JSON.stringify(failure));
      this.removeIfPresent(tempPath);
      return false;
    }
  }

  private certificateToPem(cert: Object): string {
    if (typeof cert === 'string') {
      return cert as string;
    }
    if (cert instanceof Uint8Array) {
      const decoded = util.TextDecoder.create('utf-8').decodeToString(cert);
      if (decoded.includes('-----BEGIN CERTIFICATE-----')) {
        return decoded;
      }
      const encoded = new util.Base64Helper().encodeToStringSync(cert);
      return `-----BEGIN CERTIFICATE-----\n${encoded}\n-----END CERTIFICATE-----\n`;
    }
    return '';
  }

  private async rebuildUserCaBundle(): Promise<string> {
    const result = await certificateManager.getAllUserTrustedCertificates();
    const certList = result?.certList ?? [];
    const pems: string[] = [];
    for (let index = 0; index < certList.length; index++) {
      try {
        const detail = await certificateManager.getUserTrustedCertificate(certList[index].uri);
        const rawCert = detail?.certInfo?.cert;
        if (!rawCert) {
          continue;
        }
        const pem = this.certificateToPem(rawCert as Object)
          .split('\r\n').join('\n').trim();
        if (pem.length > 0) {
          pems.push(pem + '\n');
        }
      } catch (error) {
        const failure = error as BusinessError;
        hilog.warn(0x0000, TAG, 'read user CA failed: %{public}s', JSON.stringify(failure));
      }
    }
    return pems.join('');
  }

  /**
   * Exports all user-installed CA certificates (including enterprise gateway
   * CAs installed through system settings or MDM) into a sandbox PEM bundle.
   * Consumers only use it when the file exists and is non-empty.
   */
  private refreshUserCaBundle(): void {
    this.userCaRefreshGeneration += 1;
    const generation = this.userCaRefreshGeneration;
    this.rebuildUserCaBundle().then((content: string) => {
      if (generation !== this.userCaRefreshGeneration) {
        return;
      }
      const bundlePath = this.caCertFilePath();
      const count = content.split('-----BEGIN CERTIFICATE-----').length - 1;
      if (count <= 0 || content.trim().length === 0) {
        this.removeIfPresent(bundlePath);
        hilog.info(0x0000, TAG, 'user CA bundle refreshed: 0 certs');
        return;
      }
      if (this.writeSandboxFileAtomic(bundlePath, content)) {
        hilog.info(0x0000, TAG, 'user CA bundle refreshed: %{public}d certs', count);
      }
    }).catch((error: BusinessError) => {
      if (generation !== this.userCaRefreshGeneration) {
        return;
      }
      hilog.warn(0x0000, TAG, 'refresh user CA bundle failed: %{public}s', JSON.stringify(error));
      this.removeIfPresent(this.caCertFilePath());
    });
  }

  private writeProxyConfig(config: SystemProxyConfig): void {
    try {
      this.writeSandboxFile(this.proxyFilePath(), JSON.stringify(config));
    } catch (error) {
      hilog.warn(0x0000, TAG, 'write system proxy config failed: %{public}s', JSON.stringify(error));
    }
  }

  /**
   * Reads the OHOS system HTTP proxy and publishes it to the GPUI UI and the
   * embedded host. Both consumers re-read this file per network operation, so
   * proxy changes picked up on foreground apply without restarting the app.
   */
  private refreshSystemProxy(): void {
    this.proxyRefreshGeneration += 1;
    const generation = this.proxyRefreshGeneration;
    const file = this.proxyFilePath();
    try {
      if (fs.accessSync(file)) {
        fs.unlinkSync(file);
      }
    } catch (error) {
      // No previous proxy file to remove.
    }
    const direct: SystemProxyConfig = {
      host: '',
      port: 0,
      username: '',
      password: '',
      exclusionList: [],
      ca_cert_file: this.caCertFilePath(),
    };
    try {
      connection.getDefaultHttpProxy().then((proxy) => {
        if (generation !== this.proxyRefreshGeneration) {
          return;
        }
        if (proxy && proxy.host && proxy.port > 0) {
          this.writeProxyConfig({
            host: proxy.host,
            port: proxy.port,
            username: proxy.username ?? '',
            password: proxy.password ?? '',
            exclusionList: proxy.exclusionList ?? [],
            ca_cert_file: this.caCertFilePath(),
          });
        } else {
          this.writeProxyConfig(direct);
        }
      }).catch(() => {
        if (generation !== this.proxyRefreshGeneration) {
          return;
        }
        hilog.warn(0x0000, TAG, 'read system proxy failed');
        this.writeProxyConfig(direct);
      });
    } catch (error) {
      if (generation === this.proxyRefreshGeneration) {
        hilog.warn(0x0000, TAG, 'query system proxy failed: %{public}s', JSON.stringify(error));
        this.writeProxyConfig(direct);
      }
    }
  }

  private publishHostEnv(token: string): void {
    const prefix = this.resolveBrewPrefix();
    const payload: BrewUiHostEnv = {
      home: HOST_HOME,
      prefix: prefix,
      filesDir: this.context.filesDir,
      cacheDir: this.context.cacheDir,
      resourceDir: this.context.resourceDir,
      proxyFile: this.proxyFilePath(),
      caCertFile: this.caCertFilePath(),
      token: token,
    };
    this.writeSandboxFile(`${this.context.filesDir}/brewui-env.json`, JSON.stringify(payload));
  }

  private ensureEmbeddedHost(token: string): void {
    if (this.embeddedHostStarted) {
      return;
    }
    try {
      const bytes = this.context.resourceManager.getRawFileContentSync('brewui-host');
      const installed = brewuiBridge.installRuntime(HOST_RUNTIME_PATH, bytes.buffer as ArrayBuffer);
      if (installed !== 0) {
        throw new Error('installRuntime failed: ' + installed);
      }
      const oldPid = brewuiBridge.pidFromPidfile(HOST_PID_FILE);
      if (oldPid > 0) {
        brewuiBridge.killAndWait(oldPid, 15, 1500);
      }
      const prefix = this.resolveBrewPrefix();
      const env: Record<string, string> = {};
      env['HOME'] = HOST_HOME;
      env['USER'] = 'currentUser';
      env['LOGNAME'] = 'currentUser';
      env['HOMEBREW_PREFIX'] = prefix;
      env['PATH'] = prefix + '/bin:' + prefix + '/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin';
      env['HOMEBREW_XDG_CONFIG_HOME'] = this.context.getApplicationContext().filesDir + '/homebrew';
      env['XDG_CACHE_HOME'] = HOST_HOME + '/.cache';
      env['XDG_DATA_HOME'] = HOST_HOME + '/.local/share';
      env['TMPDIR'] = this.context.cacheDir;
      env['LANG'] = 'zh_CN.UTF-8';
      env['BREWUI_HOST_EMBEDDED'] = '1';
      env['BREWUI_HOST_TOKEN'] = token;
      env['BREWUI_PROXY_FILE'] = this.proxyFilePath();
      const result = brewuiBridge.spawn(HOST_RUNTIME_PATH, '[]', HOST_LOG_FILE, HOST_PID_FILE,
        JSON.stringify(env));
      hilog.info(0x0000, TAG, 'embedded brewui-host spawn result=%{public}d', result);
      this.embeddedHostStarted = true;
    } catch (error) {
      hilog.error(0x0000, TAG, 'start embedded brewui-host failed: %{public}s', JSON.stringify(error));
    }
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.refreshSystemProxy();
    this.refreshUserCaBundle();
    this.configureTokenPaths();
    try {
      const token = this.currentHostToken();
      this.writeSandboxFile(`${this.context.filesDir}/brewui-host-token`, token + '\n');
      this.publishHostEnv(token);
      this.ensureEmbeddedHost(token);
    } catch (error) {
      hilog.error(0x0000, TAG, 'prepare host env failed: %{public}s', JSON.stringify(error));
    }
    hilog.info(0x0000, TAG, 'BrewUI GPUI onCreate');
    super.onCreate(want, launchParam);
  }

  override onForeground(): void {
    super.onForeground();
    this.refreshSystemProxy();
    this.refreshUserCaBundle();
  }
}
