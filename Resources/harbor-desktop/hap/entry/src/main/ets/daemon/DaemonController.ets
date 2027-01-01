import fileIo from '@ohos.file.fs';
import hilog from '@ohos.hilog';
import systemdBridge from 'libsystemd_bridge.so';

const TAG = 'HarborDaemon';

export const HOME = '/storage/Users/currentUser';
export const STATE_DIR = HOME + '/.local/state/ohos-systemd';
export const RUNTIME_BIN_PATH = STATE_DIR + '/ohos-systemd.bin';
const PID_FILE = STATE_DIR + '/systemd-userd.pid';
const OWNER_FILE = STATE_DIR + '/systemd-userd.owner';
const LOG_FILE = STATE_DIR + '/systemd-userd.log';
const USER_UNITS_DIR = HOME + '/.config/systemd/user';
const ENV_DIR = HOME + '/.config/environment.d';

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

export interface CommandResult {
  code: number;
  output: string;
}

export interface FailureDiagnosis {
  category: string;
  title: string;
  explanation: string;
  suggestion: string;
}

interface DaemonOwner {
  pid?: number;
  owner?: string;
}

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => setTimeout(resolve, ms));
}

function exists(path: string): boolean {
  try {
    return fileIo.accessSync(path);
  } catch (e) {
    return false;
  }
}

function readText(path: string): string {
  try {
    return fileIo.readTextSync(path);
  } catch (e) {
    return '';
  }
}

export function resolvePrefix(): string {
  const candidates: string[] = [HOME + '/.harmonybrew', '/opt/harmonybrew', '/opt/homebrew'];
  for (const p of candidates) {
    if (exists(p)) {
      return p;
    }
  }
  return HOME + '/.harmonybrew';
}

export class DaemonController {
  private readonly prefix: string = resolvePrefix();
  private runtimePath: string = RUNTIME_BIN_PATH;
  private stopping: boolean = false;
  private busy: boolean = false;
  private lastSpawnAt: number = 0;
  private lastError: string = '';

  setRuntimePath(path: string): void {
    this.runtimePath = path;
  }

  pid(): number {
    return systemdBridge.pidFromPidfile(PID_FILE);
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
      return info.pid === pid && info.owner !== undefined ? info.owner : '';
    } catch (e) {
      return '';
    }
  }

  private buildEnvs(): string[] {
    return [
      'HOME=' + HOME,
      'USER=currentUser',
      'LOGNAME=currentUser',
      'PATH=' + this.prefix + '/bin:' + this.prefix + '/sbin:' + HOME +
        '/.local/bin:/usr/local/bin:/usr/bin:/bin:/data/app/bin:/data/service/hnp/bin:/system/bin:/vendor/bin',
      'HOMEBREW_PREFIX=' + this.prefix,
      'XDG_CONFIG_HOME=' + HOME + '/.config',
      'XDG_STATE_HOME=' + HOME + '/.local/state',
      'XDG_RUNTIME_DIR=' + HOME + '/.local/state',
      'OHOS_SYSTEMD_CHILD_RUNTIME_DIR=/data/storage/el2/base/cache/harbor-runtime',
      'TMPDIR=/data/storage/el2/base/cache/harbor-tmp',
      'OHOS_SYSTEMD_OWNER=hap',
      'LANG=C.UTF-8',
      'HARBOR_PROVIDER_PRIVATE=/data/storage/el2/base/files/providers',
      'HARBOR_PROVIDER_EXEC_ROOT=' + HOME + '/.local/share/harbor/providers',
      'HARBOR_PROVIDER_SHARED=' + HOME + '/.config/harbor'
    ];
  }

  async ensureDaemon(): Promise<void> {
    if (this.busy || this.stopping) {
      return;
    }
    if (Date.now() - this.lastSpawnAt < 1500 && this.pid() > 0) {
      return;
    }
    this.busy = true;
    try {
      const cur = this.pid();
      if (cur > 0) {
        if (this.ownerForPid(cur) === 'hap') {
          this.lastError = '';
          return;
        }
        if (systemdBridge.killAndWait(cur, 15, 5000) !== 0) {
          this.runSystemctl(['shutdown'], 4000);
          await delay(500);
          if (this.pid() > 0) {
            systemdBridge.killAndWait(this.pid(), 9, 1000);
          }
        }
        if (this.stopping || this.pid() > 0) {
          if (this.pid() > 0) {
            this.lastError = 'Foreign daemon active (PID ' + this.pid() + '); run systemctl --user migrate-hap';
          }
          return;
        }
      }
      if (!exists(this.runtimePath)) {
        this.lastError = 'Missing bundled runtime: ' + this.runtimePath;
        return;
      }
      this.lastSpawnAt = Date.now();
      const rc: number = systemdBridge.spawn(this.runtimePath, ['daemon', '--autostart'], LOG_FILE, '', this.buildEnvs());
      if (rc < 0) {
        this.lastError = 'Spawn failed (errno ' + (-rc) + ')';
        return;
      }
      for (let i = 0; i < 20; i++) {
        await delay(100);
        const p = this.pid();
        if (p > 0 && this.ownerForPid(p) === 'hap') {
          this.lastError = '';
          return;
        }
      }
      this.lastError = this.pid() > 0 ? '' : ('systemd-userd failed to stay alive; see ' + LOG_FILE);
    } catch (e) {
      this.lastError = JSON.stringify(e);
      hilog.error(0, TAG, 'ensureDaemon failed: %{public}s', this.lastError);
    } finally {
      this.busy = false;
    }
  }

  stopDaemon(): void {
    this.stopping = true;
    const p = this.pid();
    if (p > 0 && systemdBridge.killAndWait(p, 15, 5000) !== 0) {
      systemdBridge.killAndWait(p, 9, 1000);
    }
  }

  runSystemctl(args: string[], timeoutMs: number = 6000): CommandResult {
    if (!exists(this.runtimePath)) {
      return { code: -1, output: 'Missing bundled ohos-systemd runtime' };
    }
    try {
      const fullArgs: string[] = ['systemctl', '--user'].concat(args);
      const raw: string = systemdBridge.runCapture(this.runtimePath, fullArgs, this.buildEnvs(), timeoutMs);
      const nl: number = raw.indexOf('\n');
      return nl < 0
        ? { code: parseInt(raw), output: '' }
        : { code: parseInt(raw.substring(0, nl)), output: raw.substring(nl + 1).trim() };
    } catch (e) {
      return { code: -1, output: JSON.stringify(e) };
    }
  }

  listUnits(): ServiceUnit[] {
    const res = this.runSystemctl(['list-unit-files', '--json'], 4000);
    if (res.code !== 0 || res.output.length === 0) {
      return [];
    }
    try {
      return JSON.parse(res.output) as ServiceUnit[];
    } catch (e) {
      return [];
    }
  }

  action(cmd: string, name: string): CommandResult {
    return this.runSystemctl([cmd, name], cmd === 'restart' || cmd === 'stop' ? 12000 : 8000);
  }

  startEnabled(): CommandResult {
    return this.runSystemctl(['start-enabled'], 12000);
  }

  reloadUnits(): CommandResult {
    return this.runSystemctl(['daemon-reload'], 4000);
  }

  isUnitEditable(unit: ServiceUnit): boolean {
    return unit.source.startsWith(USER_UNITS_DIR + '/') && unit.source.endsWith('.service');
  }

  readUnitFile(unit: ServiceUnit): string {
    return unit.source.length > 0 && exists(unit.source) ? readText(unit.source).substring(0, 65536) : '';
  }

  saveUnitFile(unit: ServiceUnit, content: string): CommandResult {
    if (!this.isUnitEditable(unit)) {
      return { code: 1, output: 'Read-only unit' };
    }
    if (content.indexOf('ExecStart=') < 0) {
      return { code: 1, output: 'Missing ExecStart=' };
    }
    const rc: number = systemdBridge.writeTextFile(unit.source, content, 0o644);
    return rc === 0 ? { code: 0, output: '' } : { code: 1, output: 'errno ' + (-rc) };
  }

  createUnitFile(rawName: string, content: string): CommandResult {
    let name = rawName.trim();
    if (name.length === 0 || name.indexOf('/') >= 0 || name.indexOf(' ') >= 0 || name.startsWith('.')) {
      return { code: 1, output: 'Invalid service name' };
    }
    if (!name.endsWith('.service')) {
      name += '.service';
    }
    if (content.indexOf('ExecStart=') < 0) {
      return { code: 1, output: 'Missing ExecStart=' };
    }
    const path = USER_UNITS_DIR + '/' + name;
    if (exists(path)) {
      return { code: 1, output: 'Already exists: ' + name };
    }
    const rc: number = systemdBridge.writeTextFile(path, content, 0o644);
    return rc === 0 ? { code: 0, output: name } : { code: 1, output: 'errno ' + (-rc) };
  }

  deleteUnitFile(unit: ServiceUnit): CommandResult {
    if (!this.isUnitEditable(unit)) {
      return { code: 1, output: 'Read-only unit' };
    }
    try {
      if (exists(unit.source)) {
        fileIo.unlinkSync(unit.source);
      }
      return { code: 0, output: '' };
    } catch (e) {
      return { code: 1, output: JSON.stringify(e) };
    }
  }

  overrideFilePath(unit: ServiceUnit): string {
    return USER_UNITS_DIR + '/' + unit.name + '.d/override.conf';
  }

  hasOverrideFile(unit: ServiceUnit): boolean {
    return (unit.override_path !== undefined && unit.override_path !== null && unit.override_path.length > 0) ||
      exists(this.overrideFilePath(unit));
  }

  readOverrideFile(unit: ServiceUnit, isZh: boolean = true): string {
    const path = unit.override_path && unit.override_path.length > 0 ? unit.override_path : this.overrideFilePath(unit);
    const raw = exists(path) ? readText(path) : '';
    if (raw.length > 0) {
      return raw;
    }
    const cmd = unit.exec_start.length > 0 ? unit.exec_start.join(' ') : '/path/to/binary';
    const tip = isZh
      ? '# 提示：覆写 ExecStart 前先写一行空的 ExecStart='
      : '# Tip: add an empty ExecStart= line before overriding ExecStart';
    return '# Drop-in override for ' + unit.name + '\n' + tip + '\n[Service]\n# ExecStart=\n# ExecStart=' + cmd + '\n# Environment="KEY=VALUE"\n';
  }

  saveOverrideFile(unit: ServiceUnit, content: string): CommandResult {
    if (content.trim().length === 0) {
      return { code: 1, output: 'Empty override' };
    }
    const rc: number = systemdBridge.writeTextFile(this.overrideFilePath(unit), content, 0o644);
    return rc === 0 ? { code: 0, output: '' } : { code: 1, output: 'errno ' + (-rc) };
  }

  deleteOverrideFile(unit: ServiceUnit): CommandResult {
    const path = this.overrideFilePath(unit);
    try {
      if (exists(path)) {
        fileIo.unlinkSync(path);
      }
      return { code: 0, output: '' };
    } catch (e) {
      return { code: 1, output: JSON.stringify(e) };
    }
  }

  listEnvFiles(): string[] {
    try {
      return fileIo.listFileSync(ENV_DIR).filter((n: string) => n.endsWith('.conf')).sort();
    } catch (e) {
      return [];
    }
  }

  readEnvFile(name: string): string {
    if (!name.endsWith('.conf') || name.indexOf('/') >= 0) {
      return '';
    }
    return readText(ENV_DIR + '/' + name).substring(0, 65536);
  }

  saveEnvFile(name: string, content: string): CommandResult {
    if (name.length <= 5 || !name.endsWith('.conf') || name.indexOf('/') >= 0) {
      return { code: 1, output: 'Invalid filename (use *.conf)' };
    }
    const rc: number = systemdBridge.writeTextFile(ENV_DIR + '/' + name, content, 0o640);
    return rc === 0 ? { code: 0, output: '' } : { code: 1, output: 'errno ' + (-rc) };
  }

  readLogTail(unit: ServiceUnit, maxLines: number = 120): string {
    if (!unit.log_path || !exists(unit.log_path)) {
      return '';
    }
    const raw = readText(unit.log_path);
    const sliced = raw.length > 262144 ? raw.substring(raw.length - 262144) : raw;
    const lines = sliced.split('\n');
    return lines.slice(Math.max(0, lines.length - maxLines)).join('\n');
  }

  clearUnitLog(unit: ServiceUnit): CommandResult {
    if (!unit.log_path || !exists(unit.log_path)) {
      return { code: 0, output: '' };
    }
    try {
      const f = fileIo.openSync(unit.log_path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      fileIo.closeSync(f);
      return { code: 0, output: '' };
    } catch (e) {
      return { code: 1, output: JSON.stringify(e) };
    }
  }

  isAbnormalUnit(unit: ServiceUnit): boolean {
    return unit.active_state === 'failed' || unit.start_limit_hit === true ||
      (unit.active_state === 'activating' && unit.sub_state === 'auto-restart' && unit.restarts >= 3);
  }

  diagnoseFailure(unit: ServiceUnit, logTail: string, isZh: boolean = true): FailureDiagnosis | undefined {
    if (!this.isAbnormalUnit(unit)) {
      return undefined;
    }
    const s = ((unit.last_error ?? '') + '\n' + logTail).toLowerCase();
    if (s.indexOf('listen unix') >= 0 && s.indexOf('operation not permitted') >= 0) {
      return {
        category: 'hmdfs-socket',
        title: isZh ? 'HMDFS 文件系统禁止创建 Unix Socket' : 'HMDFS forbids Unix Domain Sockets',
        explanation: isZh ? '用户共享目录不支持 bind Unix Socket。' : '/storage/Users/currentUser does not allow binding Unix sockets.',
        suggestion: isZh ? '在「配置」页添加 Override，改为原生目录或 userspace / TCP 模式。' : 'Use Config -> Override to move socket path or enable userspace/TCP mode.'
      };
    }
    if (s.indexOf('iptables') >= 0 || s.indexOf('/dev/net/tun') >= 0 || s.indexOf('cap_net_admin') >= 0) {
      return {
        category: 'sandbox-priv',
        title: isZh ? '需要 root 或内核 TUN 权限（沙箱受限）' : 'Requires root or kernel TUN privileges',
        explanation: isZh ? 'Harbor 托管服务运行在普通应用沙箱内，无法操作内核 TUN / iptables。' : 'Hosted services run without root, /dev/net/tun, or iptables.',
        suggestion: isZh ? '通过 Override 切换为用户态模式（如 tailscaled --tun=userspace-networking）。' : 'Switch to userspace mode via Override (e.g. --tun=userspace-networking).'
      };
    }
    if (s.indexOf('cannot create lock') >= 0 || s.indexOf('permission denied') >= 0) {
      return {
        category: 'permission',
        title: isZh ? '文件锁或目录权限被拒绝' : 'Lock or path permission denied',
        explanation: isZh ? '服务尝试写入无权限路径或绑定特权端口（<1024）。' : 'Service wrote to a restricted path or privileged port (<1024).',
        suggestion: isZh ? '通过 Override 调整 WorkingDirectory、端口或 pid/lock 路径。' : 'Adjust WorkingDirectory, port, or pid/lock path via Override.'
      };
    }
    if (s.indexOf('address already in use') >= 0 || s.indexOf('eaddrinuse') >= 0) {
      return {
        category: 'port-conflict',
        title: isZh ? '监听端口或地址已被占用' : 'Address already in use',
        explanation: isZh ? '目标端口正被其他进程占用。' : 'Another process is already listening on this port.',
        suggestion: isZh ? '检查冲突进程或在 Override 中更换端口。' : 'Stop the conflicting process or change the port in Override.'
      };
    }
    if (unit.start_limit_hit === true || unit.sub_state === 'start-limit-hit') {
      return {
        category: 'start-limit',
        title: isZh ? '连续崩溃已触发重启熔断' : 'Start-limit circuit breaker tripped',
        explanation: isZh ? '短时间内多次退出，Harbor 已暂停自动重试。' : 'Exited repeatedly; Harbor paused retries.',
        suggestion: isZh ? '查看日志并调整配置后点击「重置并重启」。' : 'Check logs, adjust config, then click Reset & Restart.'
      };
    }
    return {
      category: 'generic',
      title: unit.sub_state === 'auto-restart'
        ? (isZh ? '服务正在频繁崩溃重启' : 'Service is crash-looping')
        : (isZh ? '服务异常退出' : 'Service exited unexpectedly'),
      explanation: isZh
        ? ('退出码 ' + (unit.exit_code ?? '未知') + ' · 已重启 ' + unit.restarts + ' 次')
        : ('Exit code ' + (unit.exit_code ?? 'unknown') + ' · Restarts: ' + unit.restarts),
      suggestion: isZh ? '请查看实时日志或添加 Override 调整启动参数。' : 'Inspect Live Logs or add an Override.'
    };
  }
}
