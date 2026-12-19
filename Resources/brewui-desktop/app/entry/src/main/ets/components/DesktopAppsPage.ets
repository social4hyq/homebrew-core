import { C, L, F } from '../theme/Tokens';
import { StatusPill } from './PageChrome';
import { T } from '../data/I18n';
import { copyText } from './Shell';

export interface DesktopAppVersion {
  versionName: string;
  versionCode: number;
}

export interface DesktopAppError {
  detail: string;
}

export interface DesktopApp {
  id: string;
  bundleId: string;
  delivered: DesktopAppVersion | null;
  installed: boolean | null;
  device: DesktopAppVersion | null;
  running: boolean | null;
  variant: string;
  state: string;
  error: DesktopAppError | null;
}

export interface DesktopAppsState {
  pending: number;
  apps: DesktopApp[];
}

interface DesktopAppVersionRaw { version_name?: string; version_code?: number; }
interface DesktopAppErrorRaw { detail?: string; }
interface DesktopAppRaw {
  id?: string;
  bundle_id?: string;
  delivered?: DesktopAppVersionRaw | null;
  installed?: boolean | null;
  device?: DesktopAppVersionRaw | null;
  running?: boolean | null;
  variant?: string;
  state?: string;
  error?: DesktopAppErrorRaw | null;
}
interface DesktopAppsJson { pending?: number; apps?: DesktopAppRaw[]; }

interface DoctorFixRaw {
  kind?: string;
  command?: string;
  steps?: string[];
}

interface DoctorCheckRaw {
  id?: string;
  title?: string;
  status?: string;
  summary?: string;
  detail?: string;
  fix?: DoctorFixRaw | null;
}

interface DoctorErrorRaw {
  code?: string;
  detail?: string;
  fix?: DoctorFixRaw | null;
}

interface DoctorOutputRaw {
  ready?: boolean;
  checks?: DoctorCheckRaw[];
  error?: DoctorErrorRaw;
}

function appendDoctorFix(out: string[], fix: DoctorFixRaw | null | undefined): void {
  if (!fix) return;
  if (fix.command && fix.command.length > 0) out.push('    执行: ' + fix.command);
  const steps: string[] = fix.steps ?? [];
  for (let index = 0; index < steps.length; index++) {
    out.push('    ' + (index + 1) + '. ' + steps[index]);
  }
}

export function formatOhosDoctor(json: string): string {
  const text = json.trim();
  if (text.length === 0) return T('诊断没有返回内容。');
  const lines: string[] = text.split('\n').map((line: string) => line.trim()).filter((line: string) => line.length > 0);
  let raw: string | undefined = undefined;
  for (let index = lines.length - 1; index >= 0; index--) {
    if (lines[index].startsWith('{')) {
      raw = lines[index];
      break;
    }
  }
  const rawText: string = raw ?? '';
  if (rawText.length === 0) return text;
  try {
    const data = JSON.parse(rawText) as DoctorOutputRaw;
    if (data.error) {
      const out: string[] = ['✗ ' + (data.error.detail ?? data.error.code ?? T('诊断失败'))];
      appendDoctorFix(out, data.error.fix);
      return out.join('\n');
    }
    if (!Array.isArray(data.checks)) return text;
    const out: string[] = [];
    for (const check of data.checks) {
      const status = check.status ?? '';
      const icon = status === 'ok' ? '✓' : status === 'warn' ? '!' : status === 'skipped' ? '-' : '✗';
      out.push('[' + icon + '] ' + (check.title ?? check.id ?? '') + (check.summary ? '：' + check.summary : ''));
      if (status !== 'ok') {
        if (check.detail) out.push('    ' + check.detail);
        appendDoctorFix(out, check.fix);
      }
    }
    out.push(data.ready === true ? T('全部就绪') : T('存在需要处理的问题，请按提示操作后重试。'));
    return out.join('\n');
  } catch (error) {
    return text;
  }
}

function parseVersion(version: DesktopAppVersionRaw | null | undefined): DesktopAppVersion | null {
  if (!version) return null;
  return { versionName: version.version_name ?? '', versionCode: version.version_code ?? 0 };
}

export function parseDesktopAppsState(json: string): DesktopAppsState | undefined {
  if (json.length === 0) return undefined;
  try {
    const data = JSON.parse(json) as DesktopAppsJson;
    if (!Array.isArray(data.apps) || typeof data.pending !== 'number') return undefined;
    const apps: DesktopApp[] = [];
    for (const app of data.apps) {
      apps.push({
        id: app.id ?? '',
        bundleId: app.bundle_id ?? '',
        delivered: parseVersion(app.delivered),
        installed: app.installed ?? null,
        device: parseVersion(app.device),
        running: app.running ?? null,
        variant: app.variant ?? '',
        state: app.state ?? 'unknown',
        error: app.error ? { detail: app.error.detail ?? '' } : null,
      });
    }
    return { pending: data.pending, apps: apps };
  } catch (error) {
    return undefined;
  }
}

function shortName(id: string): string {
  const prefix = 'social4hyq/core/';
  return id.startsWith(prefix) ? id.substring(prefix.length) : id;
}

function terminalManaged(id: string): boolean {
  const name = id.split('/').pop() ?? '';
  return name === 'brewui-desktop' || name === 'harbor-desktop';
}

function formatVersion(version: DesktopAppVersion | null): string {
  if (!version) return '—';
  const name = version.versionName || '—';
  return version.versionCode > 0 ? name + ' (' + version.versionCode + ')' : name;
}

@Component
export struct DesktopAppsPage {
  @Prop apps: DesktopApp[] = [];
  @Prop pending: number = 0;
  @Prop loaded: boolean = false;
  @Prop loading: boolean = false;
  @Prop errorHint: string = '';
  @Prop actionError: string = '';
  @Prop taskPhase: string = '';
  @Prop diagnosis: string = '';
  @Prop diagnosisTarget: string = '';
  @State startAfterInstall: boolean = false;
  @State basicVariants: string[] = [];
  onRefresh: () => void = () => {};
  onInstall: (app: DesktopApp, basic: boolean, start: boolean) => void =
    (_app: DesktopApp, _basic: boolean, _start: boolean) => {};
  onDiagnose: (app: DesktopApp) => void = (_app: DesktopApp) => {};

  aboutToAppear(): void { this.onRefresh(); }

  private busy(): boolean { return this.loading || this.taskPhase === 'running'; }

  private stateLabel(state: string): string {
    if (state === 'terminal') return T('终端查询/部署');
    if (state === 'not_installed') return T('未安装');
    if (state === 'update_available') return T('可更新');
    if (state === 'installed') return T('已部署');
    return T('状态未知');
  }

  private stateColor(state: string): ResourceColor {
    if (state === 'terminal') return C.textLink;
    if (state === 'installed') return C.statusSuccess;
    if (state === 'not_installed') return C.textSecondary;
    return C.statusWarning;
  }

  private stateBackground(state: string): ResourceColor {
    if (state === 'terminal') return C.brandTint;
    if (state === 'installed') return C.statusSuccessSubtle;
    if (state === 'not_installed') return C.surfaceRecessed;
    return C.statusWarningSubtle;
  }

  private deviceVersion(app: DesktopApp): string {
    if (app.state === 'terminal') return T('需终端查询');
    if (app.state === 'unknown' || app.installed === null) return T('无法查询');
    if (app.installed === false) return T('未安装');
    return formatVersion(app.device);
  }

  private errorDetail(app: DesktopApp): string { return app.error?.detail ?? ''; }

  private canInstall(app: DesktopApp): boolean {
    return !terminalManaged(app.id) && (app.state === 'not_installed' || app.state === 'update_available');
  }

  private deployCommand(app: DesktopApp): string {
    let command = 'ohos-app install ' + shortName(app.id);
    if (this.basicVariants.includes(app.id)) {
      command += ' --variant basic';
    } else {
      command += ' --ensure-acl';
    }
    if (this.startAfterInstall) command += ' --start';
    return command;
  }

  private copyDeployCommand(app: DesktopApp): void {
    copyText(this.deployCommand(app)).then(() => {
      this.getUIContext().getPromptAction().showToast({ message: T('已复制') });
    }).catch(() => {
      this.getUIContext().getPromptAction().showToast({ message: T('复制失败') });
    });
  }

  private toggleBasic(id: string, checked: boolean): void {
    if (checked && !this.basicVariants.includes(id)) this.basicVariants = this.basicVariants.concat(id);
    if (!checked) this.basicVariants = this.basicVariants.filter((item: string) => item !== id);
  }

  @Builder
  AppRow(app: DesktopApp) {
    Column({ space: L.sm }) {
      Row({ space: L.md }) {
        Column() {
          SymbolGlyph($r('sys.symbol.grid')).fontSize(18).fontColor([C.selectionInk])
        }.width(38).height(38).justifyContent(FlexAlign.Center)
          .backgroundColor(C.selectionFill).borderRadius(L.radiusMd)

        Column({ space: L.xs }) {
          Row({ space: L.sm }) {
            Text(shortName(app.id)).fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            StatusPill({
              label: this.stateLabel(app.state),
              fg: this.stateColor(app.state),
              bg: this.stateBackground(app.state)
            })
            if (app.running === true) {
              Row({ space: L.xs }) {
                Circle({ width: 6, height: 6 }).fill(C.statusSuccess)
                Text(T('正在运行')).fontSize(F.caption).fontColor(C.statusSuccess)
              }
            }
          }.width('100%')
          Text(T('交付 ') + formatVersion(app.delivered) + T(' · 设备 ') + this.deviceVersion(app))
            .fontSize(F.caption).fontFamily('monospace').fontColor(C.textSecondary)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        if (app.state === 'terminal') {
          Row({ space: L.sm }) {
            Text(this.deployCommand(app)).fontSize(F.codeSmall).fontFamily('monospace').fontColor(C.textPrimary)
              .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              .copyOption(CopyOptions.LocalDevice)
            Button(T('复制'), { type: ButtonType.Normal }).height(28).borderRadius(L.radiusSm)
              .fontSize(F.caption).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
              .accessibilityText(T('复制部署命令') + ' ' + shortName(app.id))
              .onClick(() => { this.copyDeployCommand(app); })
          }.width('100%')
        } else if (terminalManaged(app.id)) {
          Text(T('请在终端执行 ohos-app install')).fontSize(F.callout).fontColor(C.textSecondary)
        } else if (this.canInstall(app)) {
          Row({ space: L.sm }) {
            Button(T('安装到桌面'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
              .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
              .enabled(!this.busy())
              .accessibilityText(T('安装到桌面') + ' ' + shortName(app.id))
              .onClick(() => {
                this.onInstall(app, this.basicVariants.includes(app.id), this.startAfterInstall);
              })
            Row({ space: L.xs }) {
              Checkbox().select(this.basicVariants.includes(app.id)).selectedColor(C.ctaBlue)
                .width(20).height(20).enabled(!this.busy()).accessibilityText(T('使用 basic 变体安装 ') + shortName(app.id))
                .onChange((value: boolean) => { this.toggleBasic(app.id, value); })
              Text(T('basic 变体（无 ACL 权限）')).fontSize(F.caption).fontColor(C.textSecondary)
            }
          }
        }
        Button(T('环境诊断'), { type: ButtonType.Normal }).height(28).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
          .padding({ left: L.md, right: L.md }).enabled(!this.busy())
          .accessibilityText(T('环境诊断') + ' ' + shortName(app.id))
          .onClick(() => { this.onDiagnose(app); })
      }.width('100%')
      .accessibilityText(shortName(app.id) + ' ' + this.stateLabel(app.state) + ' ' +
        T('交付 ') + formatVersion(app.delivered) + ' ' + T('设备 ') + this.deviceVersion(app))
      if (app.state === 'unknown' && this.errorDetail(app).length > 0) {
        Text(this.errorDetail(app)).fontSize(F.callout).fontColor(C.statusWarning).width('100%')
          .copyOption(CopyOptions.LocalDevice)
      }
    }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 0 }) {
      Column({ space: L.xs }) {
        Row({ space: L.sm }) {
          Column({ space: 2 }) {
            Text(T('已交付桌面应用')).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Text(this.loaded ? this.apps.length + T(' 个已交付桌面应用') : T('正在读取桌面应用状态…'))
              .fontSize(F.caption).fontColor(C.textSecondary)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Row({ space: L.xs }) {
            Checkbox().select(this.startAfterInstall).selectedColor(C.ctaBlue).width(18).height(18)
              .accessibilityText(T('安装后启动')).onChange((value: boolean) => { this.startAfterInstall = value; })
            Text(T('安装后启动')).fontSize(F.callout).fontColor(C.textPrimary)
          }
          Button(T('刷新'), { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
            .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
            .padding({ left: L.md, right: L.md })
            .enabled(!this.busy()).onClick(() => { this.onRefresh(); })
        }.width('100%')
        Text(T('默认变体可能需要 ACL 签名描述文件；勾选 basic 变体后不申请 ACL 权限。'))
          .fontSize(F.caption).fontColor(C.textTertiary).width('100%')
        Text(T('以下为已通过 Homebrew 交付的桌面应用；是否已安装或需要更新需在终端用 ohos-app state 查询。'))
          .fontSize(F.caption).fontColor(C.textSecondary).width('100%')
        Text(T('设备部署需要终端 hdc/UDID 与 debug 证书，请复制命令在终端执行。'))
          .fontSize(F.caption).fontColor(C.textSecondary).width('100%')
      }.width('100%').padding({ left: L.lg, right: L.lg, top: L.md, bottom: L.md })
      .backgroundColor(C.surface).border({ width: { bottom: 1 }, color: C.borderSeparator })

      Column({ space: L.md }) {
        if (this.actionError.length > 0) {
          Text(this.actionError).fontSize(F.callout).fontColor(C.statusError).width('100%')
            .padding(L.sm).backgroundColor(C.statusErrorSubtle).borderRadius(L.radiusSm)
        }
        if (this.errorHint.length > 0) {
          Text(this.errorHint).fontSize(F.callout).fontColor(C.statusWarning).width('100%')
            .padding(L.sm).backgroundColor(C.statusWarningSubtle).borderRadius(L.radiusSm)
            .copyOption(CopyOptions.LocalDevice)
        }
        if (this.diagnosis.length > 0) {
          Column({ space: L.xs }) {
            Text(T('环境诊断') + (this.diagnosisTarget.length > 0 ? ' · ' + shortName(this.diagnosisTarget) : ''))
              .fontSize(F.callout).fontWeight(FontWeight.Bold).fontColor(C.textPrimary).width('100%')
            Text(this.diagnosis).fontSize(F.caption).fontFamily('monospace').fontColor(C.textPrimary)
              .width('100%').copyOption(CopyOptions.LocalDevice)
          }.width('100%').padding(L.md).backgroundColor(C.surfaceRecessed)
          .borderRadius(L.radiusSm).alignItems(HorizontalAlign.Start)
        }
        if (this.loading && !this.loaded) {
          Text(T('正在读取已交付的桌面应用…')).fontSize(F.body).fontColor(C.textSecondary).padding({ top: L.md })
        } else if (this.loaded && this.apps.length === 0 && this.errorHint.length === 0) {
          Column({ space: L.sm }) {
            SymbolGlyph($r('sys.symbol.grid')).fontSize(36).fontColor([C.textTertiary])
            Text(T('没有已交付的桌面应用')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          List() {
            ForEach(this.apps, (app: DesktopApp) => {
              ListItem() { this.AppRow(app) }
            }, (app: DesktopApp) => app.id)
          }.width('100%').layoutWeight(1).divider({ strokeWidth: 1, color: C.borderSeparator })
        }
      }.width('100%').layoutWeight(1).padding(L.md).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').backgroundColor(C.surface)
    .border({ width: 1, color: C.borderDefault, radius: L.radiusLg }).clip(true)
  }
}
