import { AbilityConstant, Configuration, Permissions, Want } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import cryptoFramework from '@ohos.security.cryptoFramework';
import { BusinessError } from '@kit.BasicServicesKit';
import { certificateManager } from '@kit.DeviceCertificateKit';
import { util } from '@kit.ArkTS';
import { window } from '@kit.ArkUI';
import connection from '@ohos.net.connection';
import fs from '@ohos.file.fs';
import hilog from '@ohos.hilog';
import i18n from '@ohos.i18n';
import { LazyPlugin, NativeAbility } from '@ohos-rs/ability';
import { AppControlPlugin } from '@ohos-rs/ability-plugin-app-control';
import { ClipboardPlugin } from '@ohos-rs/ability-plugin-clipboard';
import { FilesPlugin } from '@ohos-rs/ability-plugin-files';
import { HmsFilesProvider } from '@ohos-rs/ability-plugin-files-hms';
import { NotificationPlugin } from '@ohos-rs/ability-plugin-notification';
import { PermissionPlugin } from '@ohos-rs/ability-plugin-permission';
import { SystemStatePlugin } from '@ohos-rs/ability-plugin-system-state';
import { UrlPlugin } from '@ohos-rs/ability-plugin-url';
import { WindowPlugin } from '@ohos-rs/ability-plugin-window';
import brewuiBridge from 'libbrewui_bridge.so';
import { BrewUiMenuPlugin } from './BrewUiMenuBar';

const TAG = 'BrewUI';

const HOST_HOME = '/storage/Users/currentUser';
const FULL_DISK_PERMISSION: Permissions = 'ohos.permission.ACCESS_USER_FULL_DISK';
const WATCHED_PERMISSIONS: Array<Permissions> = [FULL_DISK_PERMISSION];

interface BrewUiHostEnv {
  home: string;
  prefix: string;
  filesDir: string;
  cacheDir: string;
  resourceDir: string;
  proxyFile: string;
  caCertFile: string;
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
    new LazyPlugin(() => new FilesPlugin(new HmsFilesProvider())),
    new LazyPlugin(() => new BrewUiMenuPlugin({ showMenuBar: false, handleKeyboardShortcuts: false })),
    new LazyPlugin(() => new NotificationPlugin({ scheme: 'brewui' })),
    new LazyPlugin(() => new SystemStatePlugin()),
    new LazyPlugin(() => new UrlPlugin()),
    new LazyPlugin(() => new WindowPlugin()),
  ];

  private nativeCreated: boolean = false;
  private windowStageStarted: boolean = false;
  private grantedAtLaunch: boolean = false;
  private restartRequested: boolean = false;
  private pendingWant: Want | null = null;
  private pendingLaunchParam: AbilityConstant.LaunchParam | null = null;
  private windowStage: window.WindowStage | null = null;
  private permissionWatcherRegistered: boolean = false;
  private windowStageEventWatched: boolean = false;
  private proxyRefreshGeneration: number = 0;
  private userCaRefreshGeneration: number = 0;

  private readonly onPermissionGrantedEvent = (): void => {
    this.activateNative(true);
  };

  private readonly onRestartAppEvent = (): void => {
    this.restartForFreshSandbox();
  };

  private readonly onPermissionStateChange = (info: abilityAccessCtrl.PermissionStateChangeInfo): void => {
    if (info.change === abilityAccessCtrl.PermissionStateChangeType.PERMISSION_GRANTED_OPER) {
      hilog.info(0x0000, TAG, 'full-disk permission state changed to granted');
      this.activateNative(true);
    }
  };

  private readonly handlePermissionWindowStageEvent = (event: window.WindowStageEventType): void => {
    if (event === window.WindowStageEventType.ACTIVE || event === window.WindowStageEventType.SHOWN) {
      this.activateNative(true);
    }
  };

  private injectedHostToken(): string {
    try {
      const token = fs.readTextSync(`${this.context.resourceDir}/resources/app/brewui-host-token`).trim();
      return /^[0-9a-f]{64}$/.test(token) ? token : '';
    } catch (error) {
      return '';
    }
  }

  private hasWeakSandboxAccess(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      // Developer ID release profiles have an empty allowed-acls list, so
      // READ_WRITE_USER_FILE is unavailable there. ACCESS_USER_FULL_DISK is a
      // manual_settings permission that local-install apps may declare and the
      // user enables once in Settings; debug ACL HAPs keep READ_WRITE_USER_FILE.
      const tokenId = bundle.appInfo.accessTokenId;
      const manager = abilityAccessCtrl.createAtManager();
      if (manager.checkAccessTokenSync(tokenId, 'ohos.permission.CUSTOM_SANDBOX') !==
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
      return manager.checkAccessTokenSync(tokenId, FULL_DISK_PERMISSION) ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        manager.checkAccessTokenSync(tokenId, 'ohos.permission.READ_WRITE_USER_FILE') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  private hasHostDirectoryAccess(): boolean {
    try {
      if (fs.accessSync(`${HOST_HOME}/.harmonybrew/bin/brew`) || fs.accessSync('/opt/harmonybrew/bin/brew')) {
        return true;
      }
    } catch (error) {
      // Fall through to check home directory visibility.
    }
    try {
      return fs.listFileSync(HOST_HOME, { listNum: 1 }).length > 0;
    } catch (error) {
      return false;
    }
  }

  private localHostToken(): string {
    const path = `${this.context.filesDir}/brewui-direct-token`;
    try {
      const existing = fs.readTextSync(path).trim();
      if (/^[0-9a-f]{64}$/.test(existing)) {
        return existing;
      }
    } catch (error) {
      // A clean install has no token yet.
    }
    const bytes = cryptoFramework.createRandom().generateRandomSync(32).data;
    let token = '';
    for (let i = 0; i < bytes.length; i++) {
      token += bytes[i].toString(16).padStart(2, '0');
    }
    this.writeSandboxFile(path, token);
    return token;
  }

  private embeddedHostPath(): string {
    try {
      const nativeLibraryPath = this.context.applicationInfo?.nativeLibraryPath ?? '';
      const directories: string[] = [];
      if (nativeLibraryPath.startsWith('/')) {
        directories.push(nativeLibraryPath);
      } else if (nativeLibraryPath.length > 0) {
        directories.push(`${this.context.bundleCodeDir}/${nativeLibraryPath}`);
      }
      directories.push(`${this.context.bundleCodeDir}/libs/arm64`);
      directories.push(`${this.context.bundleCodeDir}/libs/arm64-v8a`);
      for (const directory of directories) {
        const candidate = `${directory}/brewui-host.bin`;
        try {
          if (fs.accessSync(candidate)) {
            return candidate;
          }
        } catch (error) {
          // Try the next native library directory.
        }
      }
    } catch (error) {
      // Debug HAPs built without the embedded host fall back to the formula.
    }
    return '';
  }

  private resolveBrewPrefix(): string {
    const candidates: string[] = [HOST_HOME + '/.harmonybrew', '/opt/harmonybrew'];
    for (const prefix of candidates) {
      try {
        if (fs.accessSync(`${prefix}/bin/brew`)) {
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

  private systemLocaleFilePath(): string {
    return `${this.context.filesDir}/brewui-system-locale`;
  }

  private refreshSystemLocale(configLanguage?: string): void {
    let locale = (configLanguage ?? this.context.config?.language ?? '').trim();
    if (locale.length === 0) {
      try {
        locale = i18n.System.getSystemLanguage().trim();
      } catch (error) {
        locale = '';
      }
    }
    if (locale.length > 0) {
      this.writeSandboxFileAtomic(this.systemLocaleFilePath(), locale);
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

  private publishHostEnv(prefix: string): void {
    const payload: BrewUiHostEnv = {
      home: HOST_HOME,
      prefix: prefix,
      filesDir: this.context.filesDir,
      cacheDir: this.context.cacheDir,
      resourceDir: this.context.resourceDir,
      proxyFile: this.proxyFilePath(),
      caCertFile: this.caCertFilePath(),
    };
    this.writeSandboxFile(`${this.context.filesDir}/brewui-env.json`, JSON.stringify(payload));
  }

  private startLocalHost(hostPath: string, prefix: string, token: string): void {
    try {
      const env: Record<string, string> = {};
      env['HOME'] = HOST_HOME;
      env['USER'] = 'currentUser';
      env['LOGNAME'] = 'currentUser';
      env['HOMEBREW_PREFIX'] = prefix;
      env['PATH'] = prefix + '/bin:' + prefix + '/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin';
      env['XDG_CONFIG_HOME'] = this.context.filesDir + '/.config';
      env['XDG_CACHE_HOME'] = HOST_HOME + '/.cache';
      env['XDG_DATA_HOME'] = HOST_HOME + '/.local/share';
      env['TMPDIR'] = this.context.cacheDir;
      env['LANG'] = 'zh_CN.UTF-8';
      env['BREWUI_HOST_TOKEN'] = token;
      env['BREWUI_PROXY_FILE'] = this.proxyFilePath();
      const result = brewuiBridge.spawn(hostPath, '[]',
        `${this.context.cacheDir}/brewui-host.log`, '',
        JSON.stringify(env));
      hilog.info(0x0000, TAG, 'local brewui-host spawn host=%{public}s result=%{public}d', hostPath, result);
    } catch (error) {
      const failure = error as BusinessError;
      hilog.error(0x0000, TAG, 'start local brewui-host failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
    }
  }

  private registerPermissionWatcher(): void {
    if (this.permissionWatcherRegistered) {
      return;
    }
    try {
      abilityAccessCtrl.createAtManager().on(
        'selfPermissionStateChange',
        WATCHED_PERMISSIONS,
        this.onPermissionStateChange,
      );
      this.permissionWatcherRegistered = true;
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(0x0000, TAG, 'watch full-disk permission failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
    }
  }

  private unregisterPermissionWatcher(): void {
    if (!this.permissionWatcherRegistered) {
      return;
    }
    this.permissionWatcherRegistered = false;
    try {
      abilityAccessCtrl.createAtManager().off(
        'selfPermissionStateChange',
        WATCHED_PERMISSIONS,
        this.onPermissionStateChange,
      );
    } catch (error) {
      // Ignore cleanup failures.
    }
  }

  private unregisterWindowStageWatcher(): void {
    if (!this.windowStageEventWatched || this.windowStage === null) {
      this.windowStageEventWatched = false;
      return;
    }
    this.windowStageEventWatched = false;
    try {
      this.windowStage.off('windowStageEvent', this.handlePermissionWindowStageEvent);
    } catch (error) {
      // Ignore cleanup failures.
    }
  }

  private restartForFreshSandbox(): boolean {
    if (this.restartRequested) {
      return true;
    }
    try {
      const restartWant: Want = {
        bundleName: this.context.abilityInfo.bundleName,
        abilityName: this.context.abilityInfo.name,
      };
      this.restartRequested = true;
      this.context.getApplicationContext().restartApp(restartWant);
      return true;
    } catch (error) {
      this.restartRequested = false;
      const failure = error as BusinessError;
      hilog.warn(0x0000, TAG, 'restartApp deferred: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
      this.context.eventHub.emit('brewuiRestartRequired');
      return false;
    }
  }

  private ensureNativeCreated(allowRestart: boolean): boolean {
    if (this.nativeCreated) {
      return true;
    }
    const token = this.injectedHostToken();
    if (token.length === 0 && !this.hasWeakSandboxAccess()) {
      return false;
    }
    if (!this.grantedAtLaunch && token.length === 0 && !this.hasHostDirectoryAccess()) {
      hilog.info(0x0000, TAG, 'full-disk permission granted mid-session but host directory is not yet mounted');
      if (allowRestart) {
        this.restartForFreshSandbox();
      } else {
        this.context.eventHub.emit('brewuiRestartRequired');
      }
      return false;
    }
    const want = this.pendingWant;
    const launchParam = this.pendingLaunchParam;
    if (want === null || launchParam === null) {
      return false;
    }
    this.nativeCreated = true;
    this.unregisterPermissionWatcher();
    try {
      const prefix = this.resolveBrewPrefix();
      const embeddedHost = this.embeddedHostPath();
      const hostPath = embeddedHost.length > 0 ? embeddedHost : `${prefix}/opt/brewui-desktop/bin/brewui-host`;
      this.publishHostEnv(prefix);
      this.startLocalHost(hostPath, prefix, token.length > 0 ? token : this.localHostToken());
    } catch (error) {
      const failure = error as BusinessError;
      hilog.error(0x0000, TAG, 'prepare host env failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
    }
    hilog.info(0x0000, TAG, 'BrewUI GPUI native start');
    super.onCreate(want, launchParam);
    return true;
  }

  private activateNative(allowRestart: boolean): boolean {
    if (!this.ensureNativeCreated(allowRestart)) {
      return false;
    }
    const windowStage = this.windowStage;
    if (windowStage !== null && !this.windowStageStarted) {
      this.windowStageStarted = true;
      this.unregisterWindowStageWatcher();
      super.onWindowStageCreate(windowStage);
    }
    return true;
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.pendingWant = want;
    this.pendingLaunchParam = launchParam;
    this.grantedAtLaunch = this.injectedHostToken().length > 0 || this.hasWeakSandboxAccess();
    this.refreshSystemLocale();
    this.refreshSystemProxy();
    this.refreshUserCaBundle();
    this.context.eventHub.on('brewuiPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.on('brewuiRestartApp', this.onRestartAppEvent);
    if (!this.ensureNativeCreated(false)) {
      this.registerPermissionWatcher();
    }
  }

  override onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (!this.nativeCreated) {
      this.pendingWant = want;
      this.pendingLaunchParam = launchParam;
      this.activateNative(true);
      return;
    }
    super.onNewWant(want, launchParam);
  }

  override onWindowStageCreate(windowStage: window.WindowStage): void {
    this.windowStage = windowStage;
    if (this.activateNative(false)) {
      return;
    }
    try {
      windowStage.on('windowStageEvent', this.handlePermissionWindowStageEvent);
      this.windowStageEventWatched = true;
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(0x0000, TAG, 'watch windowStageEvent failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
    }
    windowStage.loadContent('pages/Index').catch((error: BusinessError) => {
      hilog.error(0x0000, TAG, 'load permission guide failed: %{public}s', JSON.stringify(error));
    });
  }

  override onWindowStageDestroy(): void {
    this.unregisterWindowStageWatcher();
    if (this.windowStageStarted) {
      super.onWindowStageDestroy();
    }
    this.windowStage = null;
    this.windowStageStarted = false;
  }

  override onConfigurationUpdate(newConfig: Configuration): void {
    this.refreshSystemLocale(newConfig.language);
    if (this.nativeCreated) {
      super.onConfigurationUpdate(newConfig);
    }
  }

  override onForeground(): void {
    if (this.nativeCreated) {
      super.onForeground();
    }
    this.refreshSystemLocale();
    this.refreshSystemProxy();
    this.refreshUserCaBundle();
    this.activateNative(true);
  }

  override onDestroy(): Promise<void> {
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
    this.context.eventHub.off('brewuiPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.off('brewuiRestartApp', this.onRestartAppEvent);
    if (this.nativeCreated) {
      return super.onDestroy();
    }
    return Promise.resolve();
  }
}
