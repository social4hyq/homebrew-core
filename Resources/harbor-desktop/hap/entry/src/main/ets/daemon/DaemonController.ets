import fileIo from '@ohos.file.fs';
import hilog from '@ohos.hilog';
import systemdBridge from 'libsystemd_bridge.so';

const DOMAIN = 0x0000;
const TAG = 'OhosSystemdDaemon';

export const HOME = '/storage/Users/currentUser';
export const STATE_DIR = HOME + '/.local/state/ohos-systemd';
export const RUNTIME_DIR = STATE_DIR;
export const RUNTIME_BIN_PATH = RUNTIME_DIR + '/ohos-systemd.bin';
const PID_FILE = RUNTIME_DIR + '/systemd-userd.pid';
const OWNER_FILE = RUNTIME_DIR + '/systemd-userd.owner';
const LOG_FILE = STATE_DIR + '/systemd-userd.log';

export interface ServiceUnit {
  name: string;
  description: string;
  source: string;
  override_path?: string | null;
  service_type?: string;
  active_state: string;
  sub_state: string;
  pid: number;
  exit_code?: number;
  restarts: number;
  start_limit_hit?: boolean;
  last_error?: string | null;
  enabled: string;
  exec_start: string[];
  log_path: string;
  error_log_path?: string;
  uptime_seconds?: number | null;
  memory_bytes?: number | null;
  after?: string[];
  requires?: string[];
  template?: boolean;
  kind?: string;
  timer_unit?: string | null;
  timer_next_seconds?: number | null;
}

export interface FailureDiagnosis {
  category: string;
  title: string;
  explanation: string;
  suggestion: string;
}

export interface CommandResult {
  code: number;
  output: string;
}

interface DaemonOwner {
  pid?: number;
  owner?: string;
}

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms);
  });
}

function pathExists(path: string): boolean {
  try {
    return fileIo.accessSync(path);
  } catch (error) {
    return false;
  }
}

function readText(path: string): string {
  try {
    return fileIo.readTextSync(path);
  } catch (error) {
    return '';
  }
}

export function resolveHarmonybrewPrefix(): string {
  const candidates: string[] = [
    HOME + '/.harmonybrew',
    '/opt/harmonybrew',
    '/opt/homebrew'
  ];
  for (const prefix of candidates) {
    if (pathExists(prefix)) {
      return prefix;
    }
  }
  return HOME + '/.harmonybrew';
}

export class DaemonController {
  private readonly prefix: string;
  private runtimePath: string = RUNTIME_BIN_PATH;
  private stopping: boolean = false;
  private busy: boolean = false;
  private lastSpawnAt: number = 0;
  private lastError: string = '';

  constructor() {
    this.prefix = resolveHarmonybrewPrefix();
  }

  setRuntimePath(path: string): void {
    this.runtimePath = path;
  }

  pid(): number {
    const pid: number = systemdBridge.pidFromPidfile(PID_FILE);
    return pid;
  }

  runProvider(args: string[]): string {
    const fullArgs: string[] = ['provider', ...args];
    return systemdBridge.runCapture(this.runtimePath, JSON.stringify(fullArgs) as string, this.buildEnvJson(), 10000);
  }

  errorText(): string {
    return this.lastError;
  }

  private ownerForPid(pid: number): string {
    const raw = readText(OWNER_FILE);
    if (raw.length === 0) {
      return '';
    }
    try {
      const info = JSON.parse(raw) as DaemonOwner;
      if (info.pid === pid && info.owner !== undefined) {
        return info.owner;
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'invalid daemon owner file: %{public}s', JSON.stringify(error));
    }
    return '';
  }

  private buildEnvJson(): string {
    const env: Record<string, string> = {};
    env['HOME'] = HOME;
    env['USER'] = 'currentUser';
    env['LOGNAME'] = 'currentUser';
    env['PATH'] = this.prefix + '/bin:' + this.prefix + '/sbin:' + HOME +
      '/.local/bin:/usr/local/bin:/usr/bin:/bin:/data/app/bin:/data/service/hnp/bin:/system/bin:/vendor/bin';
    env['HOMEBREW_PREFIX'] = this.prefix;
    env['XDG_CONFIG_HOME'] = HOME + '/.config';
    env['XDG_STATE_HOME'] = HOME + '/.local/state';
    env['XDG_RUNTIME_DIR'] = HOME + '/.local/state';
    env['OHOS_SYSTEMD_CHILD_RUNTIME_DIR'] = '/data/storage/el2/base/cache/harbor-runtime';
    env['TMPDIR'] = '/data/storage/el2/base/cache/harbor-tmp';
    env['OHOS_SYSTEMD_OWNER'] = 'hap';
    env['LANG'] = 'C.UTF-8';
    env['HARBOR_PROVIDER_PRIVATE'] = '/data/storage/el2/base/files/providers';
    env['HARBOR_PROVIDER_EXEC_ROOT'] = HOME + '/.local/share/harbor/providers';
    env['HARBOR_PROVIDER_SHARED'] = HOME + '/.config/harbor';
    return JSON.stringify(env) as string;
  }

  private spawnDaemon(): number {
    if (!pathExists(this.runtimePath)) {
      this.lastError = '找不到内置服务管理器：' + this.runtimePath;
      hilog.error(DOMAIN, TAG, 'bundled runtime not found: %{public}s', this.runtimePath);
      return -1;
    }
    try {
      const args: string[] = ['daemon', '--autostart'];
      const argsJson = JSON.stringify(args) as string;
      // Let systemd-userd publish its own pidfile only after the socket bind
      // succeeds; passing PID_FILE to the bridge would let a losing child
      // clobber the live daemon's pidfile.
      const result: number = systemdBridge.spawn(
        this.runtimePath,
        argsJson,
        LOG_FILE,
        '',
        this.buildEnvJson()
      );
      if (result < 0) {
        this.lastError = '内置服务管理器执行失败（errno ' + (-result) + '）';
        hilog.error(DOMAIN, TAG, 'spawn systemd-userd failed: %{public}d', result);
        return -1;
      }
      this.lastError = '';
      hilog.info(DOMAIN, TAG, 'spawn systemd-userd -> %{public}d', result);
      return result;
    } catch (error) {
      const raw = JSON.stringify(error);
      if (raw.indexOf('not executable') >= 0) {
        this.lastError = '内置服务管理器没有执行权限，请重新安装 harbor-desktop';
      } else {
        this.lastError = '无法启动 systemd-userd：' + raw;
      }
      hilog.error(DOMAIN, TAG, 'spawn systemd-userd failed: %{public}s', raw);
      return -1;
    }
  }

  private async requestForeignShutdown(pid: number): Promise<boolean> {
    // Prefer a direct SIGTERM (works when the daemon shares our uid, e.g. a
    // previous HAP-hosted instance). A legacy HiShell daemon lives in a
    // different SELinux domain and may reject both signals and abstract-socket
    // RPC from this HAP; the shell CLI migrates that daemon to the HAP.
    const sent: number = systemdBridge.killPid(pid, 15);
    if (sent === 0) {
      const _waited: number = systemdBridge.killAndWait(pid, 15, 5000);
    } else {
      hilog.warn(DOMAIN, TAG, 'cannot signal foreign daemon %{public}d directly; trying RPC shutdown', pid);
      try {
        const helperArgs: string[] = ['systemctl', '--user', 'shutdown'];
        systemdBridge.spawn(
          this.runtimePath,
          JSON.stringify(helperArgs) as string,
          LOG_FILE,
          '',
          this.buildEnvJson()
        );
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'RPC shutdown helper failed: %{public}s', JSON.stringify(error));
      }
    }

    const deadline = Date.now() + 12000;
    let current: number = systemdBridge.pidFromPidfile(PID_FILE);
    while (Date.now() < deadline && current > 0) {
      await delay(100);
      current = systemdBridge.pidFromPidfile(PID_FILE);
    }
    const left: number = systemdBridge.pidFromPidfile(PID_FILE);
    if (left > 0) {
      const _killed: number = systemdBridge.killPid(left, 9);
      await delay(200);
      return systemdBridge.pidFromPidfile(PID_FILE) <= 0;
    }
    return true;
  }

  async ensureDaemon(): Promise<void> {
    if (this.busy || this.stopping) {
      return;
    }
    const now = Date.now();
    if (now - this.lastSpawnAt < 1500 && systemdBridge.pidFromPidfile(PID_FILE) > 0) {
      return;
    }
    this.busy = true;
    try {
      const pid: number = systemdBridge.pidFromPidfile(PID_FILE);
      if (pid > 0) {
        const owner = this.ownerForPid(pid);
        if (owner === 'hap') {
          this.lastError = '';
          hilog.info(DOMAIN, TAG, 'daemon already hosted by HAP (pid %{public}d)', pid);
          return;
        }
        hilog.info(DOMAIN, TAG, 'taking over daemon %{public}d from owner=%{public}s', pid, owner);
        const stopped = await this.requestForeignShutdown(pid);
        if (this.stopping) {
          return;
        }
        if (!stopped) {
          this.lastError = '外部守护进程占用（PID ' + pid + '），请执行 systemctl --user migrate-hap';
          hilog.error(DOMAIN, TAG,
            'foreign daemon pid %{public}d still owns the socket; run systemctl --user migrate-hap from a shell', pid);
          return;
        }
      }
      this.lastSpawnAt = Date.now();
      const spawned: number = this.spawnDaemon();
      if (spawned < 0) {
        return;
      }
      let started: number = 0;
      for (let attempt = 0; attempt < 20; attempt++) {
        await delay(100);
        started = systemdBridge.pidFromPidfile(PID_FILE);
        if (started > 0 && this.ownerForPid(started) === 'hap') {
          break;
        }
      }
      if (started > 0) {
        this.lastError = '';
        hilog.info(DOMAIN, TAG, 'daemon ready (pid %{public}d)', started);
      } else {
        this.lastError = 'systemd-userd 启动失败，请查看 ' + LOG_FILE;
        hilog.error(DOMAIN, TAG, 'daemon did not stay alive; see %{public}s', LOG_FILE);
      }
    } finally {
      this.busy = false;
    }
  }

  stopDaemon(): void {
    this.stopping = true;
    const pid: number = systemdBridge.pidFromPidfile(PID_FILE);
    if (pid <= 0) {
      return;
    }
    hilog.info(DOMAIN, TAG, 'stopping daemon (pid %{public}d)', pid);
    const result: number = systemdBridge.killAndWait(pid, 15, 5000);
    if (result !== 0) {
      const _killed: number = systemdBridge.killAndWait(pid, 9, 1000);
    }
  }

  statusText(): string {
    const pid: number = systemdBridge.pidFromPidfile(PID_FILE);
    if (pid <= 0) {
      return '服务管理器未运行';
    }
    const owner = this.ownerForPid(pid);
    return '服务管理器运行中 · PID ' + pid + (owner.length > 0 ? ' · ' + owner : '');
  }

  ownerText(): string {
    const pid: number = systemdBridge.pidFromPidfile(PID_FILE);
    if (pid <= 0) {
      return '';
    }
    return this.ownerForPid(pid);
  }

  prefixPath(): string {
    return this.prefix;
  }

  private runSystemctl(args: string[], timeoutMs: number): CommandResult {
    if (!pathExists(this.runtimePath)) {
      return { code: -1, output: '找不到内置 ohos-systemd 运行时' };
    }
    try {
      const fullArgs: string[] = ['systemctl', '--user'];
      for (const arg of args) {
        fullArgs.push(arg);
      }
      const raw: string = systemdBridge.runCapture(
        this.runtimePath,
        JSON.stringify(fullArgs) as string,
        this.buildEnvJson(),
        timeoutMs
      );
      const newline = raw.indexOf('\n');
      if (newline < 0) {
        return { code: parseInt(raw), output: '' };
      }
      const codeText = raw.substring(0, newline);
      const output = raw.substring(newline + 1).trim();
      return { code: parseInt(codeText), output: output };
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'runSystemctl failed: %{public}s', JSON.stringify(error));
      return { code: -1, output: JSON.stringify(error) };
    }
  }

  listUnits(): ServiceUnit[] {
    const result = this.runSystemctl(['list-unit-files', '--json'], 4000);
    if (result.code !== 0 || result.output.length === 0) {
      return [];
    }
    try {
      return JSON.parse(result.output) as ServiceUnit[];
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'parse units failed: %{public}s', JSON.stringify(error));
      return [];
    }
  }

  unitStatus(name: string): CommandResult {
    return this.runSystemctl(['status', name], 5000);
  }

  startUnit(name: string): CommandResult {
    return this.runSystemctl(['start', name], 8000);
  }

  stopUnit(name: string): CommandResult {
    return this.runSystemctl(['stop', name], 10000);
  }

  restartUnit(name: string): CommandResult {
    return this.runSystemctl(['restart', name], 12000);
  }

  enableUnit(name: string): CommandResult {
    return this.runSystemctl(['enable', name], 6000);
  }

  disableUnit(name: string): CommandResult {
    return this.runSystemctl(['disable', name], 6000);
  }

  toggleUnit(name: string): CommandResult {
    const units = this.listUnits();
    for (const unit of units) {
      if (unit.name === name) {
        if (unit.enabled === 'enabled') {
          return this.disableUnit(name);
        }
        return this.enableUnit(name);
      }
    }
    return { code: 4, output: '找不到服务: ' + name };
  }

  startEnabled(): CommandResult {
    return this.runSystemctl(['start-enabled'], 12000);
  }

  reloadUnits(): CommandResult {
    return this.runSystemctl(['daemon-reload'], 4000);
  }

  resetFailed(name: string): CommandResult {
    return this.runSystemctl(['reset-failed', name], 5000);
  }

  overrideFilePath(unit: ServiceUnit): string {
    return HOME + '/.config/systemd/user/' + unit.name + '.d/override.conf';
  }

  hasOverrideFile(unit: ServiceUnit): boolean {
    if (unit.override_path !== undefined && unit.override_path !== null && unit.override_path.length > 0) {
      return true;
    }
    return pathExists(this.overrideFilePath(unit));
  }

  defaultOverrideTemplate(unit: ServiceUnit, isZh: boolean = true): string {
    const cmd = unit.exec_start.length > 0 ? unit.exec_start.join(' ') : '/path/to/binary';
    const hint = isZh
      ? '# 提示：覆写 ExecStart 前须先写一行空的 ExecStart= 清空原命令'
      : '# Tip: write an empty ExecStart= line first to clear the original command';
    return '# Drop-in override for ' + unit.name + '\n' +
      hint + '\n' +
      '[Service]\n' +
      '# ExecStart=\n' +
      '# ExecStart=' + cmd + '\n' +
      '# WorkingDirectory=' + HOME + '\n' +
      '# Environment="KEY=VALUE"\n';
  }

  readOverrideFile(unit: ServiceUnit, isZh: boolean = true): string {
    const path = (unit.override_path !== undefined && unit.override_path !== null && unit.override_path.length > 0)
      ? unit.override_path
      : this.overrideFilePath(unit);
    if (!pathExists(path)) {
      return this.defaultOverrideTemplate(unit, isZh);
    }
    const raw = readText(path);
    return raw.length > 0 ? raw : this.defaultOverrideTemplate(unit, isZh);
  }

  saveOverrideFile(unit: ServiceUnit, content: string): CommandResult {
    if (content.trim().length === 0) {
      return { code: 1, output: 'Override 内容不能为空（如需清除请点击删除覆写）' };
    }
    const path = this.overrideFilePath(unit);
    try {
      const result: number = systemdBridge.writeTextFile(path, content, 0o644);
      if (result !== 0) {
        return { code: 1, output: '写入覆写文件失败（errno ' + (-result) + '）' };
      }
      return { code: 0, output: path };
    } catch (error) {
      return { code: 1, output: JSON.stringify(error) };
    }
  }

  deleteOverrideFile(unit: ServiceUnit): CommandResult {
    const path = this.overrideFilePath(unit);
    if (!pathExists(path)) {
      return { code: 0, output: '' };
    }
    try {
      fileIo.unlinkSync(path);
      return { code: 0, output: '' };
    } catch (error) {
      return { code: 1, output: JSON.stringify(error) };
    }
  }

  isAbnormalUnit(unit: ServiceUnit): boolean {
    if (unit.active_state === 'failed' || unit.start_limit_hit === true) {
      return true;
    }
    if (unit.active_state === 'activating' && unit.sub_state === 'auto-restart' && unit.restarts >= 3) {
      return true;
    }
    return false;
  }

  diagnoseFailure(unit: ServiceUnit, logTail: string, isZh: boolean = true): FailureDiagnosis | undefined {
    if (!this.isAbnormalUnit(unit)) {
      return undefined;
    }
    const sample = ((unit.last_error ?? '') + '\n' + logTail).toLowerCase();
    if (sample.indexOf('listen unix') >= 0 && sample.indexOf('operation not permitted') >= 0) {
      return {
        category: 'hmdfs-socket',
        title: isZh ? 'HMDFS 文件系统禁止创建 Unix Socket' : 'HMDFS forbids Unix Domain Sockets',
        explanation: isZh
          ? '鸿蒙用户存储目录（/storage/Users/currentUser）不支持 bind Unix Domain Socket。'
          : 'The HarmonyOS shared storage (/storage/Users/currentUser) does not allow binding Unix sockets.',
        suggestion: isZh
          ? '点击「编辑 Override」将 socket 路径改到原生目录或切换为 userspace / TCP 模式。'
          : 'Use Edit Override to move the socket path to native storage or switch to userspace / TCP mode.'
      };
    }
    if (sample.indexOf('iptables') >= 0 || sample.indexOf('/dev/net/tun') >= 0 ||
      sample.indexOf('cap_net_admin') >= 0) {
      return {
        category: 'sandbox-priv',
        title: isZh ? '需要 root 或内核网络权限（HAP 沙箱受限）' : 'Requires root or kernel TUN privileges',
        explanation: isZh
          ? 'Harbor 托管的服务运行在普通应用沙箱内，无法访问内核 TUN 设备或 iptables。'
          : 'Services hosted by Harbor run in a non-root app sandbox without /dev/net/tun or iptables access.',
        suggestion: isZh
          ? '请通过「编辑 Override」切换为用户态模式（如 tailscaled --tun=userspace-networking）。'
          : 'Use Edit Override to switch to userspace mode (e.g. tailscaled --tun=userspace-networking).'
      };
    }
    if (sample.indexOf('cannot create lock') >= 0 || sample.indexOf('permission denied') >= 0) {
      return {
        category: 'permission',
        title: isZh ? '文件锁或目录权限被拒绝' : 'File lock or path permission denied',
        explanation: isZh
          ? '服务尝试写入无权限的运行目录、锁文件或特权端口（<1024）。'
          : 'The service tried to write to a restricted runtime/lock path or bind a privileged port (<1024).',
        suggestion: isZh
          ? '请通过「编辑 Override」调整 WorkingDirectory、监听端口或配置文件中的 pid/lock 路径。'
          : 'Use Edit Override to adjust WorkingDirectory, listen port, or pid/lock paths in config.'
      };
    }
    if (sample.indexOf('address already in use') >= 0 || sample.indexOf('eaddrinuse') >= 0) {
      return {
        category: 'port-conflict',
        title: isZh ? '端口或监听地址已被占用' : 'Port or address already in use',
        explanation: isZh
          ? '另一个进程正在占用该服务配置的监听端口或地址。'
          : 'Another process is already listening on the configured port or address.',
        suggestion: isZh
          ? '请检查冲突进程，或通过「编辑 Override」修改监听端口后重启。'
          : 'Check for conflicting processes or change the listen port via Edit Override.'
      };
    }
    if (sample.indexOf('no such file or directory') >= 0 || sample.indexOf('executable file not found') >= 0) {
      return {
        category: 'missing-path',
        title: isZh ? '可执行文件或配置路径不存在' : 'Executable or config path not found',
        explanation: isZh
          ? 'Unit 中引用的二进制程序或配置文件路径缺失。'
          : 'A binary or configuration path referenced by this unit does not exist.',
        suggestion: isZh
          ? '请确认对应 Homebrew 软件包已完整安装，或检查配置路径是否正确。'
          : 'Verify the Homebrew package is installed and check the paths in the unit configuration.'
      };
    }
    if (unit.start_limit_hit === true || unit.sub_state === 'start-limit-hit') {
      return {
        category: 'start-limit',
        title: isZh ? '连续崩溃已触发重启熔断' : 'Start-limit circuit breaker tripped',
        explanation: isZh
          ? '服务在短时间内多次异常退出，Harbor 已自动停止无限重试以保护系统资源。'
          : 'The service exited repeatedly within the start window; Harbor paused retries to save resources.',
        suggestion: isZh
          ? '请先在「日志」页排查报错并调整配置，随后点击「重置并重启」。'
          : 'Inspect the Live Logs tab, adjust configuration if needed, then click Reset & Restart.'
      };
    }
    return {
      category: 'generic',
      title: unit.sub_state === 'auto-restart'
        ? (isZh ? '服务正在频繁崩溃重启' : 'Service is crash-looping')
        : (isZh ? '服务异常退出' : 'Service exited unexpectedly'),
      explanation: isZh
        ? ('退出码：' + (unit.exit_code !== undefined && unit.exit_code !== null ? '' + unit.exit_code : '未知') +
          ' · 已重启 ' + unit.restarts + ' 次。')
        : ('Exit code: ' + (unit.exit_code !== undefined && unit.exit_code !== null ? '' + unit.exit_code : 'unknown') +
          ' · Restarts: ' + unit.restarts),
      suggestion: isZh
        ? '请切换到「日志」页查看详细报错，或通过「编辑 Override」调整启动参数。'
        : 'Switch to Live Logs to inspect the error, or use Edit Override to adjust startup options.'
    };
  }

  deleteUnitFile(unit: ServiceUnit): CommandResult {
    if (!this.isUnitEditable(unit)) {
      return { code: 1, output: '仅支持删除 ~/.config/systemd/user 下的 .service 文件' };
    }
    if (!pathExists(unit.source)) {
      return { code: 0, output: '' };
    }
    try {
      fileIo.unlinkSync(unit.source);
      return { code: 0, output: '' };
    } catch (error) {
      return { code: 1, output: JSON.stringify(error) };
    }
  }

  createUnitFile(rawName: string, content: string): CommandResult {
    let name = rawName.trim();
    if (name.length === 0) {
      return { code: 1, output: '请输入服务名称' };
    }
    if (!name.endsWith('.service')) {
      name += '.service';
    }
    if (name === '.service' || name.indexOf('/') >= 0 || name.indexOf('\\') >= 0 ||
      name.indexOf(' ') >= 0 || name.startsWith('.')) {
      return { code: 1, output: '服务名称不合法' };
    }
    if (content.trim().length === 0) {
      return { code: 1, output: 'Unit 内容不能为空' };
    }
    if (content.indexOf('ExecStart=') < 0) {
      return { code: 1, output: '缺少 ExecStart= 配置' };
    }
    const path = HOME + '/.config/systemd/user/' + name;
    if (pathExists(path)) {
      return { code: 1, output: '服务已存在：' + name };
    }
    try {
      const result: number = systemdBridge.writeTextFile(path, content, 0o644);
      if (result !== 0) {
        return { code: 1, output: '写入失败（errno ' + (-result) + '）' };
      }
      return { code: 0, output: name };
    } catch (error) {
      return { code: 1, output: JSON.stringify(error) };
    }
  }

  isUnitEditable(unit: ServiceUnit): boolean {
    const dir = HOME + '/.config/systemd/user/';
    return unit.source.startsWith(dir) && unit.source.endsWith('.service');
  }

  saveUnitFile(unit: ServiceUnit, content: string): CommandResult {
    if (!this.isUnitEditable(unit)) {
      return { code: 1, output: '仅支持编辑 ~/.config/systemd/user 下的 .service 文件' };
    }
    if (content.trim().length === 0) {
      return { code: 1, output: 'Unit 内容不能为空' };
    }
    if (content.indexOf('ExecStart=') < 0) {
      return { code: 1, output: '缺少 ExecStart= 配置' };
    }
    try {
      const result: number = systemdBridge.writeTextFile(unit.source, content, 0o644);
      if (result !== 0) {
        return { code: 1, output: '写入失败（errno ' + (-result) + '）' };
      }
      return { code: 0, output: '' };
    } catch (error) {
      return { code: 1, output: JSON.stringify(error) };
    }
  }

  clearUnitLog(unit: ServiceUnit): CommandResult {
    if (unit.log_path.length === 0) {
      return { code: 1, output: '该服务没有日志文件' };
    }
    if (!pathExists(unit.log_path)) {
      return { code: 0, output: '' };
    }
    try {
      const file = fileIo.openSync(unit.log_path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      fileIo.closeSync(file);
      return { code: 0, output: '' };
    } catch (error) {
      return { code: 1, output: JSON.stringify(error) };
    }
  }

  readUnitFile(unit: ServiceUnit): string {
    if (unit.source.length === 0) {
      return '该服务没有 Unit 文件路径。';
    }
    if (!pathExists(unit.source)) {
      return '找不到 Unit 文件：' + unit.source;
    }
    const raw = readText(unit.source);
    if (raw.length === 0) {
      return '（Unit 文件为空或无法读取）\n' + unit.source;
    }
    if (raw.length > 65536) {
      return raw.substring(0, 65536) + '\n…（已截断）';
    }
    return raw;
  }

  private environmentConfigText(): string {
    const dir = HOME + '/.config/environment.d';
    let files: string[] = [];
    try {
      files = fileIo.listFileSync(dir);
    } catch (error) {
      files = [];
    }
    const confFiles: string[] = [];
    for (const name of files) {
      if (name.endsWith('.conf')) {
        confFiles.push(name);
      }
    }
    confFiles.sort();
    let out = '# 环境配置目录: ' + dir + '\n';
    if (confFiles.length === 0) {
      out += '（暂无 environment.d/*.conf 文件）\n';
    } else {
      for (const name of confFiles) {
        out += '\n# ===== ' + name + ' =====\n';
        out += readText(dir + '/' + name) + '\n';
      }
    }
    return out;
  }

  private environmentDir(): string {
    return HOME + '/.config/environment.d';
  }

  private isValidEnvFileName(name: string): boolean {
    if (name.length <= 5 || name !== name.trim()) {
      return false;
    }
    if (!name.endsWith('.conf')) {
      return false;
    }
    if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) {
      return false;
    }
    return true;
  }

  listEnvironmentFiles(): string[] {
    const dir = this.environmentDir();
    let files: string[] = [];
    try {
      files = fileIo.listFileSync(dir);
    } catch (error) {
      return [];
    }
    const result: string[] = [];
    for (const name of files) {
      if (name.endsWith('.conf')) {
        result.push(name);
      }
    }
    result.sort();
    return result;
  }

  readEnvironmentFile(name: string): string {
    if (!this.isValidEnvFileName(name)) {
      return '';
    }
    const path = this.environmentDir() + '/' + name;
    if (!pathExists(path)) {
      return '';
    }
    const raw = readText(path);
    if (raw.length > 65536) {
      return raw.substring(0, 65536);
    }
    return raw;
  }

  saveEnvironmentFile(name: string, content: string): CommandResult {
    if (!this.isValidEnvFileName(name)) {
      return { code: 1, output: '文件名必须形如 99-custom.conf，且不能包含路径分隔符' };
    }
    const path = this.environmentDir() + '/' + name;
    try {
      const result: number = systemdBridge.writeTextFile(path, content, 0o640);
      if (result !== 0) {
        return { code: 1, output: '写入失败（errno ' + (-result) + '）' };
      }
      return { code: 0, output: '' };
    } catch (error) {
      return { code: 1, output: JSON.stringify(error) };
    }
  }

  reloadDaemonConfiguration(): CommandResult {
    return this.runSystemctl(['daemon-reload'], 4000);
  }

  readManagerEnvironmentInfo(): string {
    const result = this.runSystemctl(['show-environment'], 6000);
    let out = this.environmentConfigText();
    out += '\n# ===== 当前托管环境（systemctl --user show-environment）=====\n';
    if (result.code !== 0) {
      out += '读取失败：' + (result.output.length > 0 ? result.output : '未知错误');
    } else if (result.output.length === 0) {
      out += '（无环境变量）';
    } else {
      out += result.output;
    }
    return out;
  }

  readLogTail(unit: ServiceUnit, maxLines: number): string {
    if (!unit.log_path || unit.log_path.length === 0) {
      return '该服务没有配置日志路径。';
    }
    try {
      const raw = readText(unit.log_path);
      if (raw.length === 0) {
        return '暂无日志输出。\n日志文件：' + unit.log_path;
      }
      const limited = raw.length > 262144 ? raw.substring(raw.length - 262144) : raw;
      const lines = limited.split('\n');
      const start = Math.max(0, lines.length - maxLines);
      return lines.slice(start).join('\n');
    } catch (error) {
      return '读取日志失败: ' + JSON.stringify(error) + '\n日志文件：' + unit.log_path;
    }
  }
}
