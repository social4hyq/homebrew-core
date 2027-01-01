import { common } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import pasteboard from '@ohos.pasteboard';
import preferences from '@ohos.data.preferences';
import { DaemonController, FailureDiagnosis, HOME, ServiceUnit } from '../daemon/DaemonController';
import { detectSystemChinese, pickText, resolveChinese } from '../i18n/Locale';

function emptyUnit(): ServiceUnit {
  return {
    name: '', description: '', source: '', active_state: 'inactive', sub_state: 'dead',
    pid: 0, restarts: 0, enabled: 'disabled', exec_start: [], log_path: ''
  };
}

@Entry
@Component
struct Index {
  @State units: ServiceUnit[] = [];
  @State selectedName: string = '';
  @State filter: string = 'all';
  @State query: string = '';
  @State tab: string = 'logs';
  @State logText: string = '';
  @State logQuery: string = '';
  @State logLevel: string = 'all';
  @State overrideContent: string = '';
  @State unitContent: string = '';
  @State deleteConfirm: boolean = false;
  @State modal: string = '';
  @State newName: string = '';
  @State newMode: string = 'form';
  @State newDesc: string = '';
  @State newExec: string = '';
  @State newWorkDir: string = '';
  @State newRestart: boolean = true;
  @State newIni: string = '';
  @State envFiles: string[] = [];
  @State envName: string = '99-custom.conf';
  @State envContent: string = '';
  @State statusMsg: string = '';
  @State daemonPid: number = 0;
  @State permGranted: boolean = false;
  @State needsRestart: boolean = false;
  @StorageLink('harborAutoStartupState') autoStartup: string = 'unknown';
  @StorageLink('harborDaemonError') daemonErr: string = '';
  @StorageLink('harborSystemZh') systemZh: boolean = true;
  @StorageLink('harborLanguageMode') langMode: string = 'system';

  private daemon: DaemonController = new DaemonController();
  private localePrefs: preferences.Preferences | undefined = undefined;
  private refreshTimer: number = -1;
  private permTimer: number = -1;
  private monitoring: boolean = false;

  private isZh(): boolean {
    return resolveChinese(this.langMode, this.systemZh);
  }

  private t(zh: string, en: string): string {
    return pickText(this.isZh(), zh, en);
  }

  private readonly onRestartReq = (): void => {
    this.permGranted = true;
    this.needsRestart = true;
    this.stopPermPoll();
  };

  private readonly onPermAct = (): void => {
    this.permGranted = true;
    this.needsRestart = false;
    this.stopPermPoll();
    this.startMonitoring();
  };

  aboutToAppear(): void {
    this.systemZh = detectSystemChinese();
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      this.localePrefs = preferences.getPreferencesSync(ctx, { name: 'harbor_locale' });
      const saved = this.localePrefs.getSync('mode', 'system') as string;
      if (saved === 'system' || saved === 'zh' || saved === 'en') this.langMode = saved;
      ctx.eventHub.on('harborRestartRequired', this.onRestartReq);
      ctx.eventHub.on('harborPermissionActivated', this.onPermAct);
    } catch (e) { /* ignore */ }
    if (AppStorage.get<boolean>('harborPermissionActivated') === true) {
      this.onPermAct();
    } else if (AppStorage.get<boolean>('harborNeedsRestart') === true) {
      this.onRestartReq();
    } else if (this.hasWeakSandboxAccess()) {
      this.permGranted = true;
      (getContext(this) as common.UIAbilityContext).eventHub.emit('harborPermissionGranted');
      this.startMonitoring();
    }
  }

  aboutToDisappear(): void {
    this.stopPermPoll();
    if (this.refreshTimer >= 0) { clearInterval(this.refreshTimer); this.refreshTimer = -1; }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      ctx.eventHub.off('harborRestartRequired', this.onRestartReq);
      ctx.eventHub.off('harborPermissionActivated', this.onPermAct);
    } catch (e) { /* ignore */ }
  }

  private hasWeakSandboxAccess(): boolean {
    try {
      const tokenId = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
      ).appInfo.accessTokenId;
      const mgr = abilityAccessCtrl.createAtManager();
      return mgr.checkAccessTokenSync(tokenId, 'ohos.permission.CUSTOM_SANDBOX') === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED &&
        (mgr.checkAccessTokenSync(tokenId, 'ohos.permission.ACCESS_USER_FULL_DISK') === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
          mgr.checkAccessTokenSync(tokenId, 'ohos.permission.READ_WRITE_USER_FILE') === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED);
    } catch (e) {
      return false;
    }
  }

  private stopPermPoll(): void {
    if (this.permTimer >= 0) { clearInterval(this.permTimer); this.permTimer = -1; }
  }

  private requestFullDisk(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      abilityAccessCtrl.createAtManager().openPermissionOnSetting(ctx, 'ohos.permission.ACCESS_USER_FULL_DISK').catch(() => {});
      if (this.permTimer < 0) {
        this.permTimer = setInterval(() => {
          if (this.hasWeakSandboxAccess()) {
            this.stopPermPoll();
            ctx.eventHub.emit('harborPermissionGranted');
          }
        }, 1200);
      }
    } catch (e) { /* ignore */ }
  }

  private startMonitoring(): void {
    if (this.monitoring) return;
    this.monitoring = true;
    this.refresh();
    this.refreshTimer = setInterval(() => this.refresh(), 3000);
  }

  private refresh(): void {
    this.daemonPid = this.daemon.pid();
    const list = this.daemon.listUnits();
    this.units = list;
    if (this.selectedName.length === 0 && list.length > 0) {
      this.selectUnit(list[0]);
    } else if (this.selectedName.length > 0) {
      const cur = this.findUnit(this.selectedName);
      if (cur !== undefined) {
        this.logText = this.daemon.readLogTail(cur, 150);
      }
    }
  }

  private findUnit(name: string): ServiceUnit | undefined {
    return this.units.find((u: ServiceUnit) => u.name === name);
  }

  private currentUnit(): ServiceUnit {
    return this.findUnit(this.selectedName) ?? emptyUnit();
  }

  private selectUnit(u: ServiceUnit): void {
    this.selectedName = u.name;
    this.deleteConfirm = false;
    this.logText = this.daemon.readLogTail(u, 150);
    this.overrideContent = this.daemon.readOverrideFile(u, this.isZh());
    this.unitContent = this.daemon.readUnitFile(u);
  }

  private filteredUnits(): ServiceUnit[] {
    const kw = this.query.trim().toLowerCase();
    return this.units.filter((u: ServiceUnit) => {
      if (this.filter === 'active' && u.active_state !== 'active') return false;
      if (this.filter === 'failed' && !this.daemon.isAbnormalUnit(u)) return false;
      if (kw.length === 0) return true;
      return u.name.toLowerCase().includes(kw) || u.description.toLowerCase().includes(kw);
    });
  }

  private abnormalCount(): number {
    return this.units.filter((u: ServiceUnit) => this.daemon.isAbnormalUnit(u)).length;
  }

  private activeCount(): number {
    return this.units.filter((u: ServiceUnit) => u.active_state === 'active').length;
  }

  private shortName(name: string): string {
    return name.endsWith('.service') ? name.substring(0, name.length - 8) : name;
  }

  private statusLabel(u: ServiceUnit): string {
    if (u.start_limit_hit === true || u.sub_state === 'start-limit-hit') return this.t('已熔断', 'Tripped');
    if (u.active_state === 'active') return u.sub_state === 'exited' ? this.t('已完成', 'Exited') : this.t('运行中', 'Running');
    if (u.active_state === 'activating') return u.restarts >= 3 ? this.t('崩溃重启中', 'Crash-loop') : this.t('启动中', 'Starting');
    if (u.active_state === 'failed') return this.t('失败', 'Failed');
    return this.t('已停止', 'Stopped');
  }

  private statusColor(u: ServiceUnit): Resource {
    if (u.active_state === 'active') return $r('app.color.running');
    if (this.daemon.isAbnormalUnit(u)) return $r('app.color.danger');
    if (u.active_state === 'activating' || u.active_state === 'deactivating') return $r('app.color.warning');
    return $r('app.color.muted');
  }

  private formatMeta(u: ServiceUnit): string {
    const parts: string[] = [this.statusLabel(u)];
    if (u.pid > 0) parts.push('PID ' + u.pid);
    if (u.memory_bytes !== undefined && u.memory_bytes !== null && u.memory_bytes > 0) {
      parts.push((u.memory_bytes / 1048576).toFixed(1) + ' MB');
    }
    if (u.uptime_seconds !== undefined && u.uptime_seconds !== null && u.uptime_seconds > 0) {
      const s = u.uptime_seconds;
      parts.push(s >= 3600 ? Math.floor(s / 3600) + 'h' : (s >= 60 ? Math.floor(s / 60) + 'm' : s + 's'));
    }
    if (u.restarts > 0) parts.push(this.t('重启 ', 'Restarts ') + u.restarts);
    return parts.join(' · ');
  }

  private runCmd(cmd: string, name: string): void {
    const res = this.daemon.action(cmd, name);
    this.statusMsg = res.code === 0 ? (cmd + ': ' + this.shortName(name)) : (res.output || ('error ' + res.code));
    this.refresh();
  }

  private copy(text: string): void {
    pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text)).then(() => {
      this.statusMsg = this.t('已复制', 'Copied');
    }).catch(() => {});
  }

  private cycleLang(): void {
    const next = this.langMode === 'system' ? 'zh' : (this.langMode === 'zh' ? 'en' : 'system');
    this.langMode = next;
    try {
      if (this.localePrefs !== undefined) {
        this.localePrefs.putSync('mode', next);
        this.localePrefs.flushSync();
      }
      (getContext(this) as common.UIAbilityContext).eventHub.emit('harborLocaleChanged', next);
    } catch (e) { /* ignore */ }
  }

  private filteredLogText(): string {
    if (this.logText.length === 0) return this.t('暂无日志输出', 'No log output yet');
    const q = this.logQuery.trim().toLowerCase();
    const lines = this.logText.split('\n').filter((line: string) => {
      const low = line.toLowerCase();
      if (this.logLevel === 'error' && low.indexOf('err') < 0 && low.indexOf('fail') < 0 && low.indexOf('denied') < 0 && low.indexOf('not permitted') < 0) return false;
      if (this.logLevel === 'warn' && low.indexOf('warn') < 0) return false;
      return q.length === 0 || low.includes(q);
    });
    return lines.length > 0 ? lines.join('\n') : this.t('没有匹配的日志行', 'No matching log lines');
  }

  private syncNewIni(): void {
    const desc = this.newDesc.trim() || this.newName.trim() || 'Custom Service';
    const exec = this.newExec.trim() || '/bin/sh -c "echo hello; sleep 30"';
    const lines: string[] = ['[Unit]', 'Description=' + desc, '', '[Service]', 'ExecStart=' + exec];
    if (this.newWorkDir.trim().length > 0) lines.push('WorkingDirectory=' + this.newWorkDir.trim());
    lines.push('Restart=' + (this.newRestart ? 'on-failure' : 'no'));
    if (this.newRestart) lines.push('RestartSec=2');
    lines.push('', '[Install]', 'WantedBy=default.target', '');
    this.newIni = lines.join('\n');
  }

  private openNewModal(): void {
    this.newName = ''; this.newMode = 'form'; this.newDesc = ''; this.newExec = ''; this.newWorkDir = ''; this.newRestart = true;
    this.syncNewIni();
    this.modal = 'new';
  }

  private openEnvModal(): void {
    this.envFiles = this.daemon.listEnvFiles();
    this.envName = this.envFiles.length > 0 ? this.envFiles[0] : '99-custom.conf';
    this.envContent = this.envFiles.length > 0 ? this.daemon.readEnvFile(this.envName) : '# KEY=VALUE\n';
    this.modal = 'env';
  }

  private openAutoStartSettings(): void {
    try {
      (getContext(this) as common.UIAbilityContext).startAbility({
        bundleName: 'com.huawei.hmos.settings', abilityName: 'com.huawei.hmos.settings.MainAbility', uri: 'application_settings'
      }).catch(() => {});
    } catch (e) { /* ignore */ }
  }

  @Builder
  permissionView() {
    Column({ space: 14 }) {
      Text(this.t('服务坞 Harbor', 'Harbor'))
        .fontSize(22).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
      Text(this.needsRestart
        ? this.t('已获得全盘访问权限，请重启服务坞以生效。', 'Full-disk access granted. Please restart Harbor to apply.')
        : this.t('需要开启「访问用户目录」权限以托管 Harmonybrew 服务与日志。', 'Full-disk access is required to manage Harmonybrew services and logs.'))
        .fontSize(13).fontColor($r('app.color.muted'))
      Button(this.needsRestart ? this.t('立即重启', 'Restart Now') : this.t('前往系统设置授权', 'Open Settings'))
        .height(36).padding({ left: 18, right: 18 }).fontSize(13).fontColor('#FFFFFF')
        .backgroundColor($r('app.color.accent')).borderRadius(8)
        .onClick(() => {
          if (this.needsRestart) {
            (getContext(this) as common.UIAbilityContext).eventHub.emit('harborRestartApp');
          } else {
            this.requestFullDisk();
          }
        })
    }
    .width('100%').height('100%').justifyContent(FlexAlign.Center).backgroundColor($r('app.color.bg_canvas'))
  }

  @Builder
  diagnosisCard(u: ServiceUnit, d: FailureDiagnosis) {
    Column({ space: 6 }) {
      Text('! ' + d.title).fontSize(12.5).fontWeight(FontWeight.Bold).fontColor($r('app.color.danger')).width('100%')
      Text(d.explanation + ' ' + d.suggestion).fontSize(11.5).fontColor($r('app.color.ink')).width('100%')
      Row({ space: 8 }) {
        Button(this.t('查看日志', 'Logs')).height(26).fontSize(11).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.bg_surface')).border({ width: 1, color: $r('app.color.border') }).borderRadius(6)
          .onClick(() => { this.tab = 'logs'; })
        Button(this.t('编辑覆写', 'Override')).height(26).fontSize(11).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.bg_surface')).border({ width: 1, color: $r('app.color.border') }).borderRadius(6)
          .onClick(() => { this.tab = 'config'; })
        Button(this.t('重置并重启', 'Reset & Restart')).height(26).fontSize(11).fontColor('#FFFFFF')
          .backgroundColor($r('app.color.danger')).borderRadius(6)
          .onClick(() => { this.daemon.action('reset-failed', u.name); this.runCmd('restart', u.name); })
      }.width('100%')
    }
    .width('100%').padding(12).borderRadius(9)
    .backgroundColor($r('app.color.danger_soft')).border({ width: 1, color: $r('app.color.danger') })
  }

  @Builder
  leftPane() {
    Column({ space: 10 }) {
      Row({ space: 6 }) {
        TextInput({ placeholder: this.t('搜索服务…', 'Search…'), text: this.query })
          .height(30).fontSize(12).fontColor($r('app.color.ink')).placeholderColor($r('app.color.muted'))
          .backgroundColor($r('app.color.bg_surface')).border({ width: 1, color: $r('app.color.border') }).borderRadius(6)
          .layoutWeight(1).onChange((v: string) => { this.query = v; })
        Button('+').width(30).height(30).padding(0).fontSize(15).fontColor('#FFFFFF')
          .backgroundColor($r('app.color.accent')).borderRadius(6).onClick(() => this.openNewModal())
        Button('Env').height(30).padding({ left: 8, right: 8 }).fontSize(11).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.bg_subtle')).borderRadius(6).onClick(() => this.openEnvModal())
        Button('↻').width(30).height(30).padding(0).fontSize(13).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.bg_subtle')).borderRadius(6)
          .onClick(() => { this.daemon.reloadUnits(); this.refresh(); this.statusMsg = this.t('已刷新', 'Refreshed'); })
      }.width('100%')

      Row({ space: 4 }) {
        ForEach(['all', 'active', 'failed'], (k: string) => {
          Button(k === 'all' ? this.t('全部 ', 'All ') + this.units.length
            : (k === 'active' ? this.t('运行 ', 'Run ') + this.activeCount() : this.t('异常 ', 'Err ') + this.abnormalCount()))
            .height(26).layoutWeight(1).padding(0).fontSize(11.5)
            .fontColor(this.filter === k ? '#FFFFFF' : (k === 'failed' && this.abnormalCount() > 0 ? $r('app.color.danger') : $r('app.color.ink')))
            .backgroundColor(this.filter === k ? $r('app.color.accent') : $r('app.color.bg_subtle')).borderRadius(6)
            .onClick(() => { this.filter = k; })
        }, (k: string) => k)
      }.width('100%')

      List({ space: 2 }) {
        ForEach(this.filteredUnits(), (u: ServiceUnit) => {
          ListItem() {
            Row({ space: 8 }) {
              Circle().width(7).height(7).fill(this.statusColor(u))
              Column({ space: 2 }) {
                Row({ space: 5 }) {
                  Text(this.shortName(u.name)).fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                  if (this.daemon.hasOverrideFile(u)) {
                    Text(this.t('覆写', 'Ov')).fontSize(9.5).fontColor($r('app.color.accent'))
                      .backgroundColor($r('app.color.bg_selected')).padding({ left: 5, right: 5, top: 1, bottom: 1 }).borderRadius(4)
                  }
                }.width('100%')
                Text(this.formatMeta(u)).fontSize(10.5).fontColor($r('app.color.muted'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            }
            .width('100%').padding({ left: 10, right: 10, top: 8, bottom: 8 }).borderRadius(7)
            .backgroundColor(this.selectedName === u.name ? $r('app.color.bg_selected') : Color.Transparent)
            .onClick(() => this.selectUnit(u))
          }
        }, (u: ServiceUnit) => u.name + ':' + u.active_state + ':' + u.pid + ':' + u.restarts)
      }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)

      if (this.autoStartup === 'disabled') {
        Row() {
          Text(this.t('开机自启未开启', 'Auto-start off')).fontSize(11).fontColor($r('app.color.warning'))
          Blank()
          Text(this.t('去设置', 'Settings')).fontSize(11).fontColor($r('app.color.accent'))
        }
        .width('100%').padding({ left: 10, right: 10, top: 6, bottom: 6 }).borderRadius(7)
        .backgroundColor($r('app.color.warning_soft')).onClick(() => this.openAutoStartSettings())
      }

      Row({ space: 6 }) {
        Circle().width(6).height(6).fill(this.daemonPid > 0 ? $r('app.color.running') : $r('app.color.danger'))
        Text(this.daemonPid > 0 ? ('PID ' + this.daemonPid) : (this.daemonErr || this.t('守护未连接', 'Disconnected')))
          .fontSize(10.5).fontColor($r('app.color.muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        Text(this.langMode === 'system' ? this.t('语言:系统', 'Lang:Sys') : (this.langMode === 'zh' ? '中文' : 'EN'))
          .fontSize(10.5).fontColor($r('app.color.accent')).onClick(() => this.cycleLang())
      }.width('100%').padding({ left: 4, right: 4 })
    }
    .width(308).height('100%').padding(12).backgroundColor($r('app.color.bg_panel'))
    .border({ width: { right: 1 }, color: $r('app.color.border') })
  }

  @Builder
  rightPane() {
    if (this.selectedName.length === 0 || this.findUnit(this.selectedName) === undefined) {
      Column() {
        Text(this.t('选择一个服务查看日志与配置', 'Select a service to inspect logs & config'))
          .fontSize(13).fontColor($r('app.color.muted'))
      }.layoutWeight(1).height('100%').justifyContent(FlexAlign.Center).backgroundColor($r('app.color.bg_canvas'))
    } else {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Column({ space: 3 }) {
            Text(this.currentUnit().name).fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
            Text(this.formatMeta(this.currentUnit())).fontSize(11.5).fontColor($r('app.color.muted'))
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)

          Button(this.currentUnit().active_state === 'active' ? this.t('停止', 'Stop') : this.t('启动', 'Start'))
            .height(30).padding({ left: 12, right: 12 }).fontSize(12).fontColor('#FFFFFF')
            .backgroundColor(this.currentUnit().active_state === 'active' ? $r('app.color.danger') : $r('app.color.accent')).borderRadius(6)
            .onClick(() => this.runCmd(this.currentUnit().active_state === 'active' ? 'stop' : 'start', this.currentUnit().name))
          Button(this.t('重启', 'Restart'))
            .height(30).padding({ left: 12, right: 12 }).fontSize(12).fontColor($r('app.color.ink'))
            .backgroundColor($r('app.color.bg_subtle')).borderRadius(6)
            .onClick(() => this.runCmd('restart', this.currentUnit().name))
          Row({ space: 4 }) {
            Text(this.t('自启', 'Auto')).fontSize(11.5).fontColor($r('app.color.muted'))
            Toggle({ type: ToggleType.Switch, isOn: this.currentUnit().enabled === 'enabled' })
              .selectedColor($r('app.color.accent'))
              .onChange((isOn: boolean) => {
                if (isOn !== (this.currentUnit().enabled === 'enabled')) {
                  this.runCmd(isOn ? 'enable' : 'disable', this.currentUnit().name);
                }
              })
          }
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.daemon.diagnoseFailure(this.currentUnit(), this.logText, this.isZh()) !== undefined) {
          this.diagnosisCard(this.currentUnit(), this.daemon.diagnoseFailure(this.currentUnit(), this.logText, this.isZh())!)
        }

        Row({ space: 6 }) {
          Button(this.t('实时日志', 'Live Logs')).height(28).padding({ left: 12, right: 12 }).fontSize(12)
            .fontColor(this.tab === 'logs' ? '#FFFFFF' : $r('app.color.ink'))
            .backgroundColor(this.tab === 'logs' ? $r('app.color.accent') : $r('app.color.bg_subtle')).borderRadius(6)
            .onClick(() => { this.tab = 'logs'; })
          Button(this.t('配置与覆写', 'Config & Override')).height(28).padding({ left: 12, right: 12 }).fontSize(12)
            .fontColor(this.tab === 'config' ? '#FFFFFF' : $r('app.color.ink'))
            .backgroundColor(this.tab === 'config' ? $r('app.color.accent') : $r('app.color.bg_subtle')).borderRadius(6)
            .onClick(() => {
              this.overrideContent = this.daemon.readOverrideFile(this.currentUnit(), this.isZh());
              this.unitContent = this.daemon.readUnitFile(this.currentUnit());
              this.tab = 'config';
            })
          Blank()
          if (this.statusMsg.length > 0) {
            Text(this.statusMsg).fontSize(11).fontColor($r('app.color.muted')).maxLines(1)
          }
        }.width('100%')

        if (this.tab === 'logs') {
          Row({ space: 6 }) {
            TextInput({ placeholder: this.t('过滤日志…', 'Filter logs…'), text: this.logQuery })
              .height(28).fontSize(11.5).fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_surface'))
              .border({ width: 1, color: $r('app.color.border') }).borderRadius(6).layoutWeight(1)
              .onChange((v: string) => { this.logQuery = v; })
            ForEach(['all', 'error', 'warn'], (lv: string) => {
              Button(lv === 'all' ? this.t('全部', 'All') : (lv === 'error' ? this.t('错误', 'Err') : this.t('警告', 'Warn')))
                .height(28).padding({ left: 8, right: 8 }).fontSize(11)
                .fontColor(this.logLevel === lv ? '#FFFFFF' : $r('app.color.ink'))
                .backgroundColor(this.logLevel === lv ? $r('app.color.accent') : $r('app.color.bg_subtle')).borderRadius(6)
                .onClick(() => { this.logLevel = lv; })
            }, (lv: string) => lv)
            Button(this.t('复制', 'Copy')).height(28).padding({ left: 8, right: 8 }).fontSize(11)
              .fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_subtle')).borderRadius(6)
              .onClick(() => this.copy(this.filteredLogText()))
            Button(this.t('清空', 'Clear')).height(28).padding({ left: 8, right: 8 }).fontSize(11)
              .fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_subtle')).borderRadius(6)
              .onClick(() => { this.daemon.clearUnitLog(this.currentUnit()); this.refresh(); })
          }.width('100%')

          Scroll() {
            Text(this.filteredLogText())
              .fontSize(11.5).lineHeight(17).fontFamily('monospace').fontColor('#D8DEE9')
              .width('100%').copyOption(CopyOptions.LocalDevice).textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
          }
          .width('100%').layoutWeight(1).padding(12).borderRadius(9).backgroundColor('#141619')
          .align(Alignment.TopStart).scrollBar(BarState.Auto)
        } else {
          Scroll() {
            Column({ space: 12 }) {
              Column({ space: 4 }) {
                Text('ExecStart: ' + this.currentUnit().exec_start.join(' ')).fontSize(11).fontFamily('monospace').fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice)
                Text('Unit: ' + this.currentUnit().source).fontSize(10.5).fontFamily('monospace').fontColor($r('app.color.muted')).copyOption(CopyOptions.LocalDevice)
                Text('Log: ' + this.currentUnit().log_path).fontSize(10.5).fontFamily('monospace').fontColor($r('app.color.muted')).copyOption(CopyOptions.LocalDevice)
              }.width('100%').padding(12).borderRadius(9).backgroundColor($r('app.color.bg_surface')).alignItems(HorizontalAlign.Start)

              Column({ space: 8 }) {
                Row() {
                  Text(this.t('Drop-in 覆写配置', 'Drop-in Override')).fontSize(12.5).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
                  Blank()
                  if (this.daemon.hasOverrideFile(this.currentUnit())) {
                    Button(this.t('移除覆写', 'Remove')).height(26).fontSize(11).fontColor($r('app.color.danger'))
                      .backgroundColor($r('app.color.danger_soft')).borderRadius(6).margin({ right: 6 })
                      .onClick(() => {
                        this.daemon.deleteOverrideFile(this.currentUnit());
                        this.daemon.reloadUnits();
                        this.overrideContent = this.daemon.readOverrideFile(this.currentUnit(), this.isZh());
                        this.refresh();
                        this.statusMsg = this.t('已移除覆写', 'Override removed');
                      })
                  }
                  Button(this.t('保存并重载', 'Save & Reload')).height(26).fontSize(11).fontColor('#FFFFFF')
                    .backgroundColor($r('app.color.accent')).borderRadius(6)
                    .onClick(() => {
                      const r = this.daemon.saveOverrideFile(this.currentUnit(), this.overrideContent);
                      if (r.code === 0) { this.daemon.reloadUnits(); this.refresh(); }
                      this.statusMsg = r.code === 0 ? this.t('覆写已保存并重载', 'Override saved & reloaded') : r.output;
                    })
                }.width('100%')

                TextArea({ text: this.overrideContent })
                  .height(140).width('100%').fontSize(11.5).fontFamily('monospace').fontColor($r('app.color.ink'))
                  .backgroundColor($r('app.color.bg_panel')).border({ width: 1, color: $r('app.color.border') }).borderRadius(7)
                  .onChange((v: string) => { this.overrideContent = v; })
              }.width('100%').padding(12).borderRadius(9).backgroundColor($r('app.color.bg_surface'))

              Column({ space: 8 }) {
                Row() {
                  Text(this.t('原始 Unit 文件', 'Base Unit File')).fontSize(12.5).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
                  Blank()
                  if (this.daemon.isUnitEditable(this.currentUnit())) {
                    Button(this.deleteConfirm ? this.t('确认删除', 'Confirm Delete') : this.t('删除', 'Delete'))
                      .height(26).fontSize(11).fontColor($r('app.color.danger')).backgroundColor($r('app.color.danger_soft')).borderRadius(6).margin({ right: 6 })
                      .onClick(() => {
                        if (!this.deleteConfirm) { this.deleteConfirm = true; return; }
                        this.daemon.action('disable', this.currentUnit().name);
                        this.daemon.deleteUnitFile(this.currentUnit());
                        this.daemon.reloadUnits();
                        this.selectedName = '';
                        this.refresh();
                      })
                    Button(this.t('保存 Unit', 'Save Unit')).height(26).fontSize(11).fontColor('#FFFFFF')
                      .backgroundColor($r('app.color.accent')).borderRadius(6)
                      .onClick(() => {
                        const r = this.daemon.saveUnitFile(this.currentUnit(), this.unitContent);
                        if (r.code === 0) { this.daemon.reloadUnits(); this.refresh(); }
                        this.statusMsg = r.code === 0 ? this.t('Unit 已保存', 'Unit saved') : r.output;
                      })
                  }
                }.width('100%')

                TextArea({ text: this.unitContent })
                  .height(150).width('100%').fontSize(11.5).fontFamily('monospace').fontColor($r('app.color.ink'))
                  .backgroundColor($r('app.color.bg_panel')).border({ width: 1, color: $r('app.color.border') }).borderRadius(7)
                  .enabled(this.daemon.isUnitEditable(this.currentUnit()))
                  .onChange((v: string) => { this.unitContent = v; })
              }.width('100%').padding(12).borderRadius(9).backgroundColor($r('app.color.bg_surface'))
            }.width('100%')
          }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
        }
      }.layoutWeight(1).height('100%').padding(16).backgroundColor($r('app.color.bg_canvas'))
    }
  }

  @Builder
  modalOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column().width('100%').height('100%').backgroundColor('#66000000').onClick(() => { this.modal = ''; })
      if (this.modal === 'new') {
        Column({ space: 10 }) {
          Row() {
            Text(this.t('新建服务', 'New Service')).fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
            Blank()
            Button(this.t('关闭', 'Close')).height(28).fontSize(11.5).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.bg_subtle')).borderRadius(6).onClick(() => { this.modal = ''; })
          }.width('100%')

          Row({ space: 6 }) {
            Button(this.t('表单向导', 'Form')).height(26).fontSize(11.5)
              .fontColor(this.newMode === 'form' ? '#FFFFFF' : $r('app.color.ink'))
              .backgroundColor(this.newMode === 'form' ? $r('app.color.accent') : $r('app.color.bg_subtle')).borderRadius(6)
              .onClick(() => { this.newMode = 'form'; })
            Button(this.t('INI 源码', 'INI')).height(26).fontSize(11.5)
              .fontColor(this.newMode === 'ini' ? '#FFFFFF' : $r('app.color.ink'))
              .backgroundColor(this.newMode === 'ini' ? $r('app.color.accent') : $r('app.color.bg_subtle')).borderRadius(6)
              .onClick(() => { if (this.newMode === 'form') this.syncNewIni(); this.newMode = 'ini'; })
          }.width('100%')

          TextInput({ placeholder: this.t('服务名称（如 my-app.service）', 'Service name (e.g. my-app.service)'), text: this.newName })
            .height(34).fontSize(12).fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_panel')).borderRadius(7)
            .onChange((v: string) => { this.newName = v; })

          if (this.newMode === 'form') {
            TextInput({ placeholder: this.t('描述（可选）', 'Description (optional)'), text: this.newDesc })
              .height(34).fontSize(12).fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_panel')).borderRadius(7)
              .onChange((v: string) => { this.newDesc = v; })
            TextInput({ placeholder: 'ExecStart (/path/to/bin --arg)', text: this.newExec })
              .height(34).fontSize(12).fontFamily('monospace').fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_panel')).borderRadius(7)
              .onChange((v: string) => { this.newExec = v; })
            TextInput({ placeholder: 'WorkingDirectory (' + HOME + ')', text: this.newWorkDir })
              .height(34).fontSize(12).fontFamily('monospace').fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_panel')).borderRadius(7)
              .onChange((v: string) => { this.newWorkDir = v; })
            Row() {
              Text(this.t('失败自动重启 (Restart=on-failure)', 'Restart on failure')).fontSize(12).fontColor($r('app.color.ink'))
              Blank()
              Toggle({ type: ToggleType.Switch, isOn: this.newRestart }).selectedColor($r('app.color.accent'))
                .onChange((v: boolean) => { this.newRestart = v; })
            }.width('100%')
          } else {
            TextArea({ text: this.newIni }).height(200).width('100%').fontSize(11.5).fontFamily('monospace')
              .fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_panel')).borderRadius(7)
              .onChange((v: string) => { this.newIni = v; })
          }

          Row({ space: 8 }) {
            Blank()
            Button(this.t('仅创建', 'Create')).height(32).fontSize(12).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.bg_subtle')).borderRadius(6)
              .onClick(() => this.submitNew(false))
            Button(this.t('创建并自启', 'Create & Enable')).height(32).fontSize(12).fontColor('#FFFFFF')
              .backgroundColor($r('app.color.accent')).borderRadius(6)
              .onClick(() => this.submitNew(true))
          }.width('100%')
        }.width(520).padding(18).borderRadius(12).backgroundColor($r('app.color.bg_surface'))
      } else if (this.modal === 'env') {
        Column({ space: 10 }) {
          Row() {
            Text(this.t('环境变量 (environment.d)', 'Environment (environment.d)')).fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
            Blank()
            Button(this.t('关闭', 'Close')).height(28).fontSize(11.5).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.bg_subtle')).borderRadius(6).onClick(() => { this.modal = ''; })
          }.width('100%')
          Row({ space: 6 }) {
            TextInput({ placeholder: '99-custom.conf', text: this.envName })
              .height(32).fontSize(12).fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_panel')).borderRadius(6).layoutWeight(1)
              .onChange((v: string) => { this.envName = v; })
            Button(this.t('保存并重载', 'Save & Reload')).height(32).fontSize(12).fontColor('#FFFFFF')
              .backgroundColor($r('app.color.accent')).borderRadius(6)
              .onClick(() => {
                const r = this.daemon.saveEnvFile(this.envName.trim(), this.envContent);
                if (r.code === 0) { this.daemon.reloadUnits(); this.modal = ''; }
                this.statusMsg = r.code === 0 ? this.t('环境变量已重载', 'Environment reloaded') : r.output;
              })
          }.width('100%')
          TextArea({ placeholder: '# KEY=VALUE', text: this.envContent })
            .height(220).width('100%').fontSize(12).fontFamily('monospace').fontColor($r('app.color.ink'))
            .backgroundColor($r('app.color.bg_panel')).borderRadius(7)
            .onChange((v: string) => { this.envContent = v; })
        }.width(560).padding(18).borderRadius(12).backgroundColor($r('app.color.bg_surface'))
      }
    }.width('100%').height('100%')
  }

  private submitNew(enable: boolean): void {
    if (this.newMode === 'form') this.syncNewIni();
    const res = this.daemon.createUnitFile(this.newName, this.newIni);
    if (res.code !== 0) { this.statusMsg = res.output; return; }
    this.daemon.reloadUnits();
    if (enable) this.daemon.action('enable', res.output);
    this.modal = '';
    this.selectedName = res.output;
    this.refresh();
    this.statusMsg = this.t('已创建：', 'Created: ') + res.output;
  }

  build() {
    Stack() {
      if (!this.permGranted || this.needsRestart) {
        this.permissionView()
      } else {
        Row() {
          this.leftPane()
          this.rightPane()
        }.width('100%').height('100%').backgroundColor($r('app.color.bg_canvas'))

        if (this.modal.length > 0) {
          this.modalOverlay()
        }
      }
    }.width('100%').height('100%')
  }
}
