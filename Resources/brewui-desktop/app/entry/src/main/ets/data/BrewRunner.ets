import hilog from '@ohos.hilog';
import fileIo from '@ohos.file.fs';

const TAG = 'BrewUIBrew';
let dataCacheDirectory: string = '';

export function configureBrewDataCache(directory: string): void {
  dataCacheDirectory = directory;
}

function inventoryCacheFile(): string {
  return dataCacheDirectory + '/brewui-installed.json';
}

interface InstalledCache { fetchedAt: number; packages: LivePkg[]; casks: InstalledCask[]; }

export interface InstalledCacheSnapshot { packages: LivePkg[]; casks: InstalledCask[]; }

export function readInstalledCache(): InstalledCacheSnapshot | undefined {
  if (dataCacheDirectory.length === 0) return undefined;
  try {
    const parsed = JSON.parse(fileIo.readTextSync(inventoryCacheFile())) as InstalledCache;
    if (!parsed || typeof parsed.fetchedAt !== 'number' || !Array.isArray(parsed.packages)) return undefined;
    const casks = Array.isArray(parsed.casks) ? parsed.casks : [];
    return { packages: parsed.packages, casks: casks };
  } catch (error) {
    return undefined;
  }
}

export function writeInstalledCache(packages: LivePkg[], casks: InstalledCask[]): void {
  if (dataCacheDirectory.length === 0) return;
  try {
    const payload: InstalledCache = { fetchedAt: Date.now(), packages: packages, casks: casks };
    const file = fileIo.openSync(inventoryCacheFile(),
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, JSON.stringify(payload));
    } finally {
      fileIo.closeSync(file);
    }
  } catch (error) {
    // The live brew inventory remains authoritative; caching is best-effort.
  }
}

export function stripAnsi(text: string): string {
  return text.replace(/\u001b\[[0-9;?]*[ -/]*[@-~]/g, '');
}

// ---- brew info --json=v2 解析 ----
interface InstRaw { version?: string; time?: number; poured_from_bottle?: boolean; installed_on_request?: boolean; }
interface VersionsRaw { stable?: string; }
interface FormulaRaw {
  name?: string; full_name?: string; tap?: string; desc?: string; license?: string; homepage?: string;
  outdated?: boolean; deprecated?: boolean; keg_only?: boolean; pinned?: boolean; caveats?: string; linked_keg?: string;
  dependencies?: string[]; versions?: VersionsRaw; installed?: InstRaw[]; revision?: number;
}
interface CaskDepsRaw { formula?: string[]; cask?: string[]; }
export interface InstalledCask {
  token?: string; full_token?: string; name?: string[]; tap?: string; desc?: string; homepage?: string;
  installed?: string; version?: string; outdated?: boolean; deprecated?: boolean;
  installed_on_request?: boolean; caveats?: string; depends_on?: CaskDepsRaw;
}
interface InfoJson { formulae?: FormulaRaw[]; casks?: InstalledCask[]; }

export function parseInstalledCasks(json: string): InstalledCask[] {
  try {
    const data = JSON.parse(json) as InfoJson;
    return Array.isArray(data.casks) ? data.casks : [];
  } catch (error) {
    return [];
  }
}

export type PkgKind = 'formula' | 'cask';

export interface LivePkg {
  kind: PkgKind;
  name: string; fullName: string; tap: string; desc: string; license: string; homepage: string;
  installedVersion: string; latestVersion: string; outdated: boolean; poured: boolean;
  installTime: number; installedOnRequest: boolean; kegOnly: boolean; pinned: boolean; deprecated: boolean;
  installedVersions: string[]; linkedKeg: string;
  caveats: string; deps: string[];
}

export function parseInfoJson(json: string): LivePkg[] | undefined {
  const out: LivePkg[] = [];
  if (json.length === 0) return undefined;
  try {
    const d = JSON.parse(json) as InfoJson;
    if (!Array.isArray(d.formulae)) return undefined;
    for (const f of d.formulae) {
      const inst = (f.installed && f.installed.length > 0) ? f.installed[0] : undefined;
      const stable = f.versions?.stable ?? '';
      const revision = f.revision ?? 0;
      out.push({
        kind: 'formula',
        name: f.name ?? '',
        fullName: f.full_name ?? '',
        tap: f.tap ?? '',
        desc: f.desc ?? '',
        license: f.license ?? '',
        homepage: f.homepage ?? '',
        installedVersion: inst?.version ?? '',
        latestVersion: stable && revision > 0 ? stable + '_' + revision : stable,
        outdated: f.outdated === true,
        deprecated: f.deprecated === true,
        installedVersions: (f.installed ?? []).map((item: InstRaw) => item.version ?? '')
          .filter((version: string) => version.length > 0),
        linkedKeg: f.linked_keg ?? '',
        poured: inst?.poured_from_bottle === true,
        installTime: inst?.time ?? 0,
        installedOnRequest: inst?.installed_on_request === true,
        kegOnly: f.keg_only === true,
        pinned: f.pinned === true,
        caveats: f.caveats ?? '',
        deps: f.dependencies ?? [],
      });
    }
    if (Array.isArray(d.casks)) {
      for (const c of d.casks) {
        const token = c.token ?? '';
        if (!token) continue;
        const deps = (c.depends_on?.formula ?? []).concat(c.depends_on?.cask ?? []);
        out.push({
          kind: 'cask',
          name: token,
          fullName: c.full_token ?? token,
          tap: c.tap ?? '',
          desc: c.desc ?? (Array.isArray(c.name) && c.name.length > 0 ? c.name[0] : ''),
          license: '',
          homepage: c.homepage ?? '',
          installedVersion: c.installed ?? '',
          latestVersion: c.version ?? '',
          outdated: c.outdated === true,
          deprecated: c.deprecated === true,
          installedVersions: c.installed ? [c.installed] : [],
          linkedKeg: '',
          poured: false,
          installTime: 0,
          installedOnRequest: c.installed_on_request !== false,
          kegOnly: false,
          pinned: false,
          caveats: c.caveats ?? '',
          deps: deps,
        });
      }
    }
  } catch (e) {
    hilog.error(0x0000, TAG, 'parseInfoJson failed');
    return undefined;
  }
  out.sort((a, b) => a.name < b.name ? -1 : (a.name > b.name ? 1 : 0));
  return out;
}

// ---- brew doctor --json 解析 ----
export interface DoctorRemediation {
  text: string;
  commands: string[];
}
export interface DoctorFinding {
  tier: number;
  text: string;
  affects: string[];
  links: string[];
  remediation: DoctorRemediation;
}
export interface DoctorResult {
  tier: number;
  findings: DoctorFinding[];
}
interface DoctorRemediationRaw { text?: string; commands?: string[]; }
interface DoctorFindingRaw {
  tier?: number | string; text?: string; affects?: string[]; links?: string[];
  remediation?: DoctorRemediationRaw;
}
interface DoctorJson { tier?: number | string; findings?: DoctorFindingRaw[]; }

function parseDoctorTier(value: number | string | undefined): number {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value === 'string') {
    if (value.toLowerCase() === 'unsupported') return 4;
    const parsed = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return 0;
}

export function parseDoctorJson(json: string): DoctorResult | undefined {
  if (json.length === 0) return undefined;
  try {
    const d = JSON.parse(json) as DoctorJson;
    if (!Array.isArray(d.findings)) return undefined;
    const findings: DoctorFinding[] = [];
    for (const f of (d.findings ?? [])) {
      const rawCommands = f.remediation?.commands ?? [];
      const commands: string[] = [];
      for (const command of rawCommands) {
        const cleaned = stripAnsi(command).trim();
        if (cleaned.length > 0) commands.push(cleaned);
      }
      findings.push({
        tier: parseDoctorTier(f.tier),
        text: stripAnsi(f.text ?? ''),
        affects: f.affects ?? [],
        links: (f.links ?? []).map((link: string) => stripAnsi(link).trim())
          .filter((link: string) => link.length > 0),
        remediation: {
          text: stripAnsi(f.remediation?.text ?? '').trim(),
          commands: commands,
        },
      });
    }
    return { tier: parseDoctorTier(d.tier), findings: findings };
  } catch (e) {
    hilog.error(0x0000, TAG, 'parseDoctorJson failed');
    return undefined;
  }
}

// ---- brew config 解析（纯文本 Key: Value）----
export interface ConfigItem { key: string; value: string; }
export function parseConfig(text: string): ConfigItem[] {
  const out: ConfigItem[] = [];
  for (const line of text.split('\n')) {
    const eq = line.indexOf(':');
    if (eq <= 0) continue;
    const key = line.substring(0, eq).trim();
    const value = line.substring(eq + 1).trim();
    if (key.length > 0 && value.length > 0) out.push({ key: key, value: value });
  }
  return out;
}

export function parseTaps(text: string): string[] {
  return text.split('\n').map((line: string) => line.trim()).filter((line: string) => line.includes('/'));
}

// ---- brew cleanup --dry-run 解析 ----
export interface CleanupRemoval {
  path: string;
  kind: string;
  size: string;
}
export interface CleanupReport {
  pruneAll: boolean;
  unneededFormulae: string[];
  removals: CleanupRemoval[];
  reclaimableSpace: string;
  unreadLines: string[];
}

export function cleanupReportIsEmpty(report: CleanupReport): boolean {
  return report.unneededFormulae.length === 0 && report.removals.length === 0 && report.unreadLines.length === 0;
}

function isFormulaName(line: string): boolean {
  return line.length > 0 && /^[A-Za-z0-9@+._/-]+$/.test(line);
}

export function parseCleanupReport(output: string, pruneAll: boolean): CleanupReport {
  const unneededFormulae: string[] = [];
  const removals: CleanupRemoval[] = [];
  const unreadLines: string[] = [];
  let reclaimableSpace = '';
  let readingFormulae = false;
  for (const rawLine of stripAnsi(output).split('\n')) {
    const line = rawLine.trim();
    if (readingFormulae) {
      if (isFormulaName(line)) {
        unneededFormulae.push(line);
        continue;
      }
      readingFormulae = false;
    }
    if (line.startsWith('==> Would autoremove ')) {
      readingFormulae = true;
      continue;
    }
    if (line.startsWith('Would remove: ')) {
      const remainder = line.substring('Would remove: '.length);
      const marker = remainder.lastIndexOf(' (');
      if (remainder.endsWith(')') && marker >= 0) {
        removals.push({
          path: remainder.substring(0, marker),
          kind: 'file',
          size: remainder.substring(marker + 2, remainder.length - 1),
        });
      } else {
        removals.push({ path: remainder, kind: 'file', size: '' });
      }
      continue;
    }
    if (line.startsWith('Would remove (broken link): ')) {
      removals.push({ path: line.substring('Would remove (broken link): '.length), kind: 'brokenLink', size: '' });
      continue;
    }
    if (line.startsWith('Would remove (empty directory): ')) {
      removals.push({
        path: line.substring('Would remove (empty directory): '.length),
        kind: 'emptyDirectory',
        size: '',
      });
      continue;
    }
    const totalPrefix = '==> This operation would free approximately ';
    const totalSuffix = ' of disk space.';
    if (line.startsWith(totalPrefix) && line.endsWith(totalSuffix)) {
      reclaimableSpace = line.substring(totalPrefix.length, line.length - totalSuffix.length);
      continue;
    }
    if (line.length > 0) unreadLines.push(line);
  }
  return {
    pruneAll: pruneAll,
    unneededFormulae: unneededFormulae,
    removals: removals,
    reclaimableSpace: reclaimableSpace,
    unreadLines: unreadLines,
  };
}
