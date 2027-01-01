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
  @State hoveredName: string = '';
  @State filter: string = 'all';
  @State query: string = '';
  @State tab: string = 'logs';
  @State logText: string = '';
  @State logQuery: string = '';
  @State logLevel: string = 'all';
  @State logPaused: boolean = false;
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
  @State modalErr: string = '';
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
  private logScroller: Scroller = new Scroller();
  private refreshTimer: number = -1;
  private permTimer: number = -1;
  private statusTimer: number = -1;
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
    if (this.statusTimer >= 0) { clearTimeout(this.statusTimer); this.statusTimer = -1; }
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

  private scrollLogsToBottom(): void {
    setTimeout(() => {
      try { this.logScroller.scrollEdge(Edge.Bottom); } catch (e) { /* ignore */ }
    }, 30);
  }

  private refresh(): void {
    this.daemonPid = this.daemon.pid();
    const list = this.daemon.listUnits();
    this.units = list;
    if (this.selectedName.length === 0 && list.length > 0) {
      const visible = this.filteredUnits();
      this.selectUnit(visible.length > 0 ? visible[0] : list[0]);
    } else if (this.selectedName.length > 0 && !this.logPaused) {
      const cur = this.findUnit(this.selectedName);
      if (cur !== undefined) {
        const nextLog = this.daemon.readLogTail(cur, 150);
        if (nextLog !== this.logText) {
          this.logText = nextLog;
          if (this.tab === 'logs') this.scrollLogsToBottom();
        }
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
    this.logPaused = false;
    this.statusMsg = '';
    this.logText = this.daemon.readLogTail(u, 150);
    this.overrideContent = this.daemon.readOverrideFile(u, this.isZh());
    this.unitContent = this.daemon.readUnitFile(u);
    if (this.tab === 'logs') this.scrollLogsToBottom();
  }

  private filteredUnits(): ServiceUnit[] {
    const kw = this.query.trim().toLowerCase();
    const matched = this.units.filter((u: ServiceUnit) => {
      if (this.filter === 'active' && u.active_state !== 'active') return false;
      if (this.filter === 'failed' && !this.daemon.isAbnormalUnit(u)) return false;
      if (kw.length === 0) return true;
      return u.name.toLowerCase().includes(kw) || u.description.toLowerCase().includes(kw);
    });
    return matched.sort((a: ServiceUnit, b: ServiceUnit) => {
      const rank = (u: ServiceUnit): number => this.daemon.isAbnormalUnit(u) ? 0
        : (u.active_state === 'active' ? 1 : (u.enabled === 'enabled' ? 2 : 3));
      const diff = rank(a) - rank(b);
      return diff !== 0 ? diff : (a.name < b.name ? -1 : (a.name > b.name ? 1 : 0));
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

  private sourceLabel(u: ServiceUnit): string {
    if (u.source.indexOf('/.harmonybrew/') >= 0 || u.source.indexOf('/opt/harmonybrew/') >= 0) return 'Homebrew';
    if (u.source.startsWith(HOME + '/.config/systemd/user/')) return this.t('用户', 'User');
    return this.t('外部', 'Ext');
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

  private statusSoftBg(u: ServiceUnit): Resource {
    if (u.active_state === 'active') return $r('app.color.running_soft');
    if (this.daemon.isAbnormalUnit(u)) return $r('app.color.danger_soft');
    if (u.active_state === 'activating' || u.active_state === 'deactivating') return $r('app.color.warning_soft');
    return $r('app.color.bg_subtle');
  }

  private formatMetrics(u: ServiceUnit): string {
    const parts: string[] = [];
    if (u.pid > 0) parts.push('PID ' + u.pid);
    if (u.memory_bytes !== undefined && u.memory_bytes !== null && u.memory_bytes > 0) {
      parts.push((u.memory_bytes / 1048576).toFixed(1) + ' MB');
    }
    if (u.uptime_seconds !== undefined && u.uptime_seconds !== null && u.uptime_seconds > 0) {
      const s = u.uptime_seconds;
      parts.push(s >= 3600 ? Math.floor(s / 3600) + 'h ' + Math.floor((s % 3600) / 60) + 'm' : (s >= 60 ? Math.floor(s / 60) + 'm' : s + 's'));
    }
    if (u.restarts > 0) parts.push(this.t('重启 ', 'Restarts ') + u.restarts);
    if (parts.length > 0) return parts.join(' · ');
    return u.description.length > 0 ? u.description : u.name;
  }

  private setStatus(msg: string): void {
    this.statusMsg = msg;
    if (this.statusTimer >= 0) { clearTimeout(this.statusTimer); this.statusTimer = -1; }
    if (msg.length > 0) {
      this.statusTimer = setTimeout(() => {
        this.statusMsg = '';
        this.statusTimer = -1;
      }, 4000);
    }
  }

  private actionLabel(cmd: string): string {
    if (cmd === 'start') return this.t('已启动', 'Started');
    if (cmd === 'stop') return this.t('已停止', 'Stopped');
    if (cmd === 'restart') return this.t('已重启', 'Restarted');
    if (cmd === 'enable') return this.t('已启用自启', 'Enabled');
    if (cmd === 'disable') return this.t('已关闭自启', 'Disabled');
    if (cmd === 'reset-failed') return this.t('已重置', 'Reset');
    return cmd;
  }

  private runCmd(cmd: string, name: string): void {
    const res = this.daemon.action(cmd, name);
    this.setStatus(res.code === 0 ? (this.actionLabel(cmd) + ' · ' + this.shortName(name)) : (res.output || ('error ' + res.code)));
    this.refresh();
  }

  private copy(text: string): void {
    pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text)).then(() => {
      this.setStatus(this.t('已复制到剪贴板', 'Copied'));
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

  private filteredLogLines(): string[] {
    if (this.logText.length === 0) return [];
    const q = this.logQuery.trim().toLowerCase();
    return this.logText.split('\n').filter((line: string) => {
      const low = line.toLowerCase();
      if (this.logLevel === 'error' && low.indexOf('err') < 0 && low.indexOf('fail') < 0 && low.indexOf('denied') < 0 && low.indexOf('not permitted') < 0) return false;
      if (this.logLevel === 'warn' && low.indexOf('warn') < 0) return false;
      return q.length === 0 || low.includes(q);
    });
  }

  private filteredLogText(): string {
    if (this.logText.length === 0) return this.t('暂无日志输出', 'No log output yet');
    const lines = this.filteredLogLines();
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
    this.modalErr = '';
    this.syncNewIni();
    this.modal = 'new';
  }

  private openEnvModal(): void {
    this.envFiles = this.daemon.listEnvFiles();
    this.envName = this.envFiles.length > 0 ? this.envFiles[0] : '99-custom.conf';
    this.envContent = this.envFiles.length > 0 ? this.daemon.readEnvFile(this.envName) : '# KEY=VALUE\n';
    this.modalErr = '';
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
  kvLine(label: string, value: string) {
    Row({ space: 10 }) {
      Text(label).fontSize(11).fontColor($r('app.color.muted')).width(76)
      Text(value.length > 0 ? value : '—').fontSize(11).fontFamily('monospace').fontColor($r('app.color.ink'))
        .layoutWeight(1).copyOption(CopyOptions.LocalDevice).wordBreak(WordBreak.BREAK_ALL)
    }.width('100%').alignItems(VerticalAlign.Top)
  }

  @Builder
  permissionView() {
    Column({ space: 16 }) {
      Image($r('app.media.startIcon')).width(56).height(56).borderRadius(14)
      Text(this.t('服务坞 Harbor', 'Harbor'))
        .fontSize(22).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
      Text(this.needsRestart
        ? this.t('已获得全盘访问权限，请重启服务坞以生效。', 'Full-disk access granted. Please restart Harbor to apply.')
        : this.t('需要开启「访问用户目录」权限以托管 Harmonybrew 服务与日志。', 'Full-disk access is required to manage Harmonybrew services and logs.'))
        .fontSize(13).fontColor($r('app.color.muted'))
      Button(this.needsRestart ? this.t('立即重启', 'Restart Now') : this.t('前往系统设置授权', 'Open Settings'), { type: ButtonType.Normal })
        .height(36).padding({ left: 20, right: 20 }).fontSize(13).fontColor('#FFFFFF')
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
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Text('!').fontSize(11).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
          .width(18).height(18).textAlign(TextAlign.Center).borderRadius(9).backgroundColor($r('app.color.danger'))
        Text(d.title).fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.danger')).layoutWeight(1)
      }.width('100%').alignItems(VerticalAlign.Center)
      Text(d.explanation + ' ' + d.suggestion).fontSize(11.5).lineHeight(17).fontColor($r('app.color.ink')).width('100%')
      Row({ space: 8 }) {
        Button(this.t('查看日志', 'View Logs'), { type: ButtonType.Normal })
          .height(28).padding({ left: 10, right: 10 }).fontSize(11.5).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.bg_surface')).border({ width: 1, color: $r('app.color.border') }).borderRadius(6)
          .onClick(() => { this.tab = 'logs'; this.scrollLogsToBottom(); })
        Button(this.t('编辑覆写', 'Edit Override'), { type: ButtonType.Normal })
          .height(28).padding({ left: 10, right: 10 }).fontSize(11.5).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.bg_surface')).border({ width: 1, color: $r('app.color.border') }).borderRadius(6)
          .onClick(() => { this.tab = 'config'; })
        Button(this.t('重置并重启', 'Reset & Restart'), { type: ButtonType.Normal })
          .height(28).padding({ left: 10, right: 10 }).fontSize(11.5).fontColor('#FFFFFF')
          .backgroundColor($r('app.color.danger')).borderRadius(6)
          .onClick(() => { this.daemon.action('reset-failed', u.name); this.runCmd('restart', u.name); })
      }.width('100%')
    }
    .width('100%').padding(14).borderRadius(10)
    .backgroundColor($r('app.color.danger_soft')).border({ width: 1, color: $r('app.color.danger') })
  }

  @Builder
  leftPane() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(this.t('服务列表', 'Services')).fontSize(13.5).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
        Button('+', { type: ButtonType.Normal }).width(28).height(28).padding(0).fontSize(15).fontColor('#FFFFFF')
          .backgroundColor($r('app.color.accent')).borderRadius(6).onClick(() => this.openNewModal())
        Button('Env', { type: ButtonType.Normal }).height(28).padding({ left: 8, right: 8 }).fontSize(11).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.bg_subtle')).borderRadius(6).onClick(() => this.openEnvModal())
        Button('↻', { type: ButtonType.Normal }).width(28).height(28).padding(0).fontSize(13).fontColor($r('app.color.ink'))
          .backgroundColor($r('app.color.bg_subtle')).borderRadius(6)
          .onClick(() => { this.daemon.reloadUnits(); this.refresh(); this.setStatus(this.t('已刷新', 'Refreshed')); })
      }.width('100%').alignItems(VerticalAlign.Center)

      Row({ space: 6 }) {
        TextInput({ placeholder: this.t('搜索服务名称或描述…', 'Search services…'), text: this.query })
          .height(32).fontSize(12).placeholderFont({ size: 12 }).fontColor($r('app.color.ink')).placeholderColor($r('app.color.muted'))
          .backgroundColor(Color.Transparent).padding({ left: 10, right: 6, top: 0, bottom: 0 }).layoutWeight(1)
          .onChange((v: string) => { this.query = v; })
        if (this.query.length > 0) {
          Text('×').fontSize(14).fontColor($r('app.color.muted')).padding({ left: 4, right: 8 })
            .onClick(() => { this.query = ''; })
        }
      }
      .width('100%').height(32).borderRadius(7).backgroundColor($r('app.color.bg_surface'))
      .border({ width: 1, color: $r('app.color.border') }).alignItems(VerticalAlign.Center)

      Row({ space: 2 }) {
        ForEach(['all', 'active', 'failed'], (k: string) => {
          Button(k === 'all' ? this.t('全部 ', 'All ') + this.units.length
            : (k === 'active' ? this.t('运行 ', 'Run ') + this.activeCount() : this.t('异常 ', 'Err ') + this.abnormalCount()),
            { type: ButtonType.Normal })
            .height(26).layoutWeight(1).padding(0).fontSize(11.5).fontWeight(this.filter === k ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.filter === k ? '#FFFFFF' : (k === 'failed' && this.abnormalCount() > 0 ? $r('app.color.danger') : $r('app.color.ink')))
            .backgroundColor(this.filter === k ? $r('app.color.accent') : Color.Transparent).borderRadius(5)
            .onClick(() => { this.filter = k; })
        }, (k: string) => k)
      }.width('100%').padding(2).borderRadius(7).backgroundColor($r('app.color.bg_subtle'))

      if (this.filteredUnits().length === 0) {
        Column({ space: 6 }) {
          Text(this.t('没有匹配的服务', 'No matching services')).fontSize(12.5).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
          if (this.query.length > 0 || this.filter !== 'all') {
            Button(this.t('重置筛选', 'Reset filter'), { type: ButtonType.Normal })
              .height(26).padding({ left: 10, right: 10 }).fontSize(11).fontColor($r('app.color.accent'))
              .backgroundColor($r('app.color.bg_selected')).borderRadius(6)
              .onClick(() => { this.query = ''; this.filter = 'all'; })
          }
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        List({ space: 3 }) {
          ForEach(this.filteredUnits(), (u: ServiceUnit) => {
            ListItem() {
              Row({ space: 9 }) {
                Circle().width(7).height(7).fill(this.statusColor(u))
                Column({ space: 3 }) {
                  Row({ space: 5 }) {
                    Text(this.shortName(u.name)).fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                    if (this.daemon.hasOverrideFile(u)) {
                      Text(this.t('覆写', 'Ov')).fontSize(9.5).fontColor($r('app.color.accent'))
                        .backgroundColor($r('app.color.bg_selected')).padding({ left: 5, right: 5, top: 1, bottom: 1 }).borderRadius(4)
                    } else {
                      Text(this.sourceLabel(u)).fontSize(9.5).fontColor($r('app.color.muted'))
                        .backgroundColor($r('app.color.bg_subtle')).padding({ left: 5, right: 5, top: 1, bottom: 1 }).borderRadius(4)
                    }
                  }.width('100%').alignItems(VerticalAlign.Center)
                  Text(this.statusLabel(u) + (u.pid > 0 ? (' · PID ' + u.pid) : (u.restarts > 0 ? (' · ' + this.t('重启 ', 'R:') + u.restarts) : '')))
                    .fontSize(10.5).fontColor($r('app.color.muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              }
              .width('100%').padding({ left: 10, right: 10, top: 9, bottom: 9 }).borderRadius(8)
              .backgroundColor(this.selectedName === u.name ? $r('app.color.bg_selected')
                : (this.hoveredName === u.name ? $r('app.color.bg_hover') : Color.Transparent))
              .onHover((hover: boolean) => { this.hoveredName = hover ? u.name : ''; })
              .onClick(() => this.selectUnit(u))
            }
          }, (u: ServiceUnit) => u.name + ':' + u.active_state + ':' + u.pid + ':' + u.restarts + ':' + (u.override_path ?? ''))
        }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
      }

      if (this.autoStartup === 'disabled') {
        Row() {
          Text(this.t('开机自启未开启', 'Auto-start off')).fontSize(11).fontWeight(FontWeight.Medium).fontColor($r('app.color.warning'))
          Blank()
          Text(this.t('去设置 ›', 'Settings ›')).fontSize(11).fontColor($r('app.color.accent'))
        }
        .width('100%').padding({ left: 10, right: 10, top: 7, bottom: 7 }).borderRadius(7)
        .backgroundColor($r('app.color.warning_soft')).onClick(() => this.openAutoStartSettings())
      }

      Row({ space: 6 }) {
        Circle().width(6).height(6).fill(this.daemonPid > 0 ? $r('app.color.running') : $r('app.color.danger'))
        Text(this.daemonPid > 0 ? ('systemd-userd · PID ' + this.daemonPid) : (this.daemonErr || this.t('守护未连接', 'Disconnected')))
          .fontSize(10.5).fontColor($r('app.color.muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        Text(this.langMode === 'system' ? this.t('语言:系统', 'Lang:Sys') : (this.langMode === 'zh' ? '中文' : 'EN'))
          .fontSize(10.5).fontWeight(FontWeight.Medium).fontColor($r('app.color.accent'))
          .padding({ left: 6, right: 6, top: 2, bottom: 2 }).borderRadius(4).backgroundColor($r('app.color.bg_subtle'))
          .onClick(() => this.cycleLang())
      }.width('100%').padding({ top: 4 }).border({ width: { top: 1 }, color: $r('app.color.border') }).alignItems(VerticalAlign.Center)
    }
    .width(316).height('100%').padding(14).backgroundColor($r('app.color.bg_panel'))
    .border({ width: { right: 1 }, color: $r('app.color.border') })
  }

  @Builder
  rightPane() {
    if (this.selectedName.length === 0 || this.findUnit(this.selectedName) === undefined) {
      Column({ space: 8 }) {
        Text(this.t('选择一个服务', 'Select a Service')).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        Text(this.t('查看实时日志、故障诊断与覆写配置', 'Inspect live logs, failure diagnostics, and overrides'))
          .fontSize(12).fontColor($r('app.color.muted'))
      }.layoutWeight(1).height('100%').justifyContent(FlexAlign.Center).backgroundColor($r('app.color.bg_canvas'))
    } else {
      Column({ space: 12 }) {
        Row({ space: 10 }) {
          Column({ space: 5 }) {
            Row({ space: 8 }) {
              Text(this.shortName(this.currentUnit().name)).fontSize(19).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
              Text(this.statusLabel(this.currentUnit())).fontSize(10.5).fontWeight(FontWeight.Medium).flexShrink(0)
                .fontColor(this.statusColor(this.currentUnit())).backgroundColor(this.statusSoftBg(this.currentUnit()))
                .padding({ left: 8, right: 8, top: 2, bottom: 2 }).borderRadius(10)
              Text(this.sourceLabel(this.currentUnit())).fontSize(10).fontColor($r('app.color.muted')).flexShrink(0)
                .backgroundColor($r('app.color.bg_subtle')).padding({ left: 7, right: 7, top: 2, bottom: 2 }).borderRadius(4)
              if (this.daemon.hasOverrideFile(this.currentUnit())) {
                Text(this.t('覆写', 'Override')).fontSize(10).fontWeight(FontWeight.Medium).fontColor($r('app.color.accent')).flexShrink(0)
                  .backgroundColor($r('app.color.bg_selected')).padding({ left: 7, right: 7, top: 2, bottom: 2 }).borderRadius(4)
              }
            }.width('100%').alignItems(VerticalAlign.Center)
            Text(this.formatMetrics(this.currentUnit())).fontSize(11.5).fontFamily('monospace').fontColor($r('app.color.muted'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)

          Button(this.currentUnit().active_state === 'active' ? this.t('停止', 'Stop') : this.t('启动', 'Start'), { type: ButtonType.Normal })
            .height(32).padding({ left: 14, right: 14 }).fontSize(12).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
            .backgroundColor(this.currentUnit().active_state === 'active' ? $r('app.color.danger') : $r('app.color.accent')).borderRadius(7)
            .onClick(() => this.runCmd(this.currentUnit().active_state === 'active' ? 'stop' : 'start', this.currentUnit().name))
          if (this.currentUnit().active_state === 'active' || this.currentUnit().active_state === 'activating') {
            Button(this.t('重启', 'Restart'), { type: ButtonType.Normal })
              .height(32).padding({ left: 14, right: 14 }).fontSize(12).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.bg_surface')).border({ width: 1, color: $r('app.color.border') }).borderRadius(7)
              .onClick(() => this.runCmd('restart', this.currentUnit().name))
          }
          Row({ space: 6 }) {
            Text(this.t('自启', 'Auto')).fontSize(11.5).fontColor($r('app.color.muted'))
            Toggle({ type: ToggleType.Switch, isOn: this.currentUnit().enabled === 'enabled' })
              .selectedColor($r('app.color.accent'))
              .onChange((isOn: boolean) => {
                if (isOn !== (this.currentUnit().enabled === 'enabled')) {
                  this.runCmd(isOn ? 'enable' : 'disable', this.currentUnit().name);
                }
              })
          }.padding({ left: 6 }).border({ width: { left: 1 }, color: $r('app.color.border') })
        }.width('100%').padding({ bottom: 12 }).border({ width: { bottom: 1 }, color: $r('app.color.border') }).alignItems(VerticalAlign.Center)

        if (this.daemon.diagnoseFailure(this.currentUnit(), this.logText, this.isZh()) !== undefined) {
          this.diagnosisCard(this.currentUnit(), this.daemon.diagnoseFailure(this.currentUnit(), this.logText, this.isZh())!)
        }

        Row({ space: 8 }) {
          Row({ space: 2 }) {
            Button(this.t('实时日志', 'Live Logs'), { type: ButtonType.Normal }).height(26).padding({ left: 12, right: 12 }).fontSize(12)
              .fontWeight(this.tab === 'logs' ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.tab === 'logs' ? '#FFFFFF' : $r('app.color.ink'))
              .backgroundColor(this.tab === 'logs' ? $r('app.color.accent') : Color.Transparent).borderRadius(5)
              .onClick(() => { this.tab = 'logs'; this.scrollLogsToBottom(); })
            Button(this.t('配置与覆写', 'Config & Override'), { type: ButtonType.Normal }).height(26).padding({ left: 12, right: 12 }).fontSize(12)
              .fontWeight(this.tab === 'config' ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.tab === 'config' ? '#FFFFFF' : $r('app.color.ink'))
              .backgroundColor(this.tab === 'config' ? $r('app.color.accent') : Color.Transparent).borderRadius(5)
              .onClick(() => {
                this.overrideContent = this.daemon.readOverrideFile(this.currentUnit(), this.isZh());
                this.unitContent = this.daemon.readUnitFile(this.currentUnit());
                this.tab = 'config';
              })
          }.padding(2).borderRadius(7).backgroundColor($r('app.color.bg_subtle'))
          Blank()
          if (this.statusMsg.length > 0) {
            Text(this.statusMsg).fontSize(11).fontColor($r('app.color.accent'))
              .backgroundColor($r('app.color.bg_selected')).padding({ left: 8, right: 8, top: 3, bottom: 3 }).borderRadius(10).maxLines(1)
              .onClick(() => { this.setStatus(''); })
          }
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.tab === 'logs') {
          Row({ space: 6 }) {
            Row({ space: 4 }) {
              TextInput({ placeholder: this.t('搜索日志关键字…', 'Filter logs…'), text: this.logQuery })
                .height(30).fontSize(12).placeholderFont({ size: 12 }).fontColor($r('app.color.ink')).placeholderColor($r('app.color.muted'))
                .padding({ left: 10, right: 6, top: 0, bottom: 0 })
                .backgroundColor(Color.Transparent).layoutWeight(1)
                .onChange((v: string) => { this.logQuery = v; })
              if (this.logQuery.length > 0) {
                Text('×').fontSize(14).fontColor($r('app.color.muted')).padding({ left: 4, right: 8 })
                  .onClick(() => { this.logQuery = ''; })
              }
            }
            .height(32).backgroundColor($r('app.color.bg_surface')).border({ width: 1, color: $r('app.color.border') })
            .borderRadius(6).layoutWeight(1).alignItems(VerticalAlign.Center)
            Row({ space: 2 }) {
              ForEach(['all', 'error', 'warn'], (lv: string) => {
                Button(lv === 'all' ? this.t('全部', 'All') : (lv === 'error' ? this.t('错误', 'Err') : this.t('警告', 'Warn')), { type: ButtonType.Normal })
                  .height(26).padding({ left: 9, right: 9 }).fontSize(11)
                  .fontColor(this.logLevel === lv ? '#FFFFFF' : $r('app.color.ink'))
                  .backgroundColor(this.logLevel === lv ? $r('app.color.accent') : Color.Transparent).borderRadius(5)
                  .onClick(() => { this.logLevel = lv; })
              }, (lv: string) => lv)
            }.padding(2).borderRadius(6).backgroundColor($r('app.color.bg_subtle'))
            Button(this.logPaused ? this.t('继续', 'Resume') : this.t('暂停', 'Pause'), { type: ButtonType.Normal })
              .height(30).padding({ left: 10, right: 10 }).fontSize(11)
              .fontColor(this.logPaused ? $r('app.color.warning') : $r('app.color.ink'))
              .backgroundColor(this.logPaused ? $r('app.color.warning_soft') : $r('app.color.bg_surface'))
              .border({ width: 1, color: this.logPaused ? $r('app.color.warning') : $r('app.color.border') }).borderRadius(6)
              .onClick(() => { this.logPaused = !this.logPaused; if (!this.logPaused) this.refresh(); })
            Button(this.t('复制', 'Copy'), { type: ButtonType.Normal })
              .height(30).padding({ left: 10, right: 10 }).fontSize(11).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.bg_surface')).border({ width: 1, color: $r('app.color.border') }).borderRadius(6)
              .onClick(() => this.copy(this.filteredLogText()))
            Button(this.t('清空', 'Clear'), { type: ButtonType.Normal })
              .height(30).padding({ left: 10, right: 10 }).fontSize(11).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.bg_surface')).border({ width: 1, color: $r('app.color.border') }).borderRadius(6)
              .onClick(() => { this.daemon.clearUnitLog(this.currentUnit()); this.refresh(); this.setStatus(this.t('日志已清空', 'Log cleared')); })
          }.width('100%').alignItems(VerticalAlign.Center)

          Column() {
            Row({ space: 8 }) {
              Text(this.currentUnit().log_path || '—').fontSize(10.5).fontFamily('monospace').fontColor('#8B949E')
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
              Text(this.filteredLogLines().length + this.t(' 行', ' lines')).fontSize(10).fontFamily('monospace').fontColor('#6E7681')
              Row({ space: 4 }) {
                Circle().width(6).height(6).fill(this.logPaused ? '#F0A83A' : '#3CC678')
                Text(this.logPaused ? this.t('已暂停', 'Paused') : this.t('实时跟随', 'Live'))
                  .fontSize(10).fontColor(this.logPaused ? '#F0A83A' : '#3CC678')
              }.alignItems(VerticalAlign.Center)
            }.width('100%').padding({ left: 12, right: 12, top: 7, bottom: 7 }).border({ width: { bottom: 1 }, color: '#262B33' })
              .alignItems(VerticalAlign.Center)

            Scroll(this.logScroller) {
              Text(this.filteredLogText())
                .fontSize(11.5).lineHeight(18).fontFamily('monospace').fontColor('#D8DEE9')
                .width('100%').wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
                .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
            }.width('100%').layoutWeight(1).padding(12).align(Alignment.TopStart).scrollBar(BarState.Auto)
          }
          .width('100%').layoutWeight(1).borderRadius(10).backgroundColor('#13161A')
          .border({ width: 1, color: '#2A303A' })
        } else {
          Scroll() {
            Column({ space: 10 }) {
              Column({ space: 5 }) {
                this.kvLine('ExecStart', this.currentUnit().exec_start.join(' '))
                this.kvLine('Unit', this.currentUnit().source)
                this.kvLine('Log', this.currentUnit().log_path)
              }.width('100%').padding(12).borderRadius(10).backgroundColor($r('app.color.bg_surface'))
                .border({ width: 1, color: $r('app.color.border') })

              Column({ space: 6 }) {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(this.t('Drop-in 覆写配置', 'Drop-in Override')).fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
                    Text(this.daemon.overrideFilePath(this.currentUnit())).fontSize(10).fontFamily('monospace').fontColor($r('app.color.muted'))
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  if (this.daemon.hasOverrideFile(this.currentUnit())) {
                    Button(this.t('移除覆写', 'Remove'), { type: ButtonType.Normal }).height(28).padding({ left: 10, right: 10 }).fontSize(11).fontColor($r('app.color.danger'))
                      .backgroundColor($r('app.color.danger_soft')).borderRadius(6).margin({ right: 6 })
                      .onClick(() => {
                        this.daemon.deleteOverrideFile(this.currentUnit());
                        this.daemon.reloadUnits();
                        this.overrideContent = this.daemon.readOverrideFile(this.currentUnit(), this.isZh());
                        this.refresh();
                        this.setStatus(this.t('已移除覆写', 'Override removed'));
                      })
                  }
                  Button(this.t('保存并重载', 'Save & Reload'), { type: ButtonType.Normal }).height(28).padding({ left: 12, right: 12 }).fontSize(11.5).fontColor('#FFFFFF')
                    .backgroundColor($r('app.color.accent')).borderRadius(6)
                    .onClick(() => {
                      const r = this.daemon.saveOverrideFile(this.currentUnit(), this.overrideContent);
                      if (r.code === 0) { this.daemon.reloadUnits(); this.refresh(); }
                      this.setStatus(r.code === 0 ? this.t('覆写已保存并重载', 'Override saved & reloaded') : r.output);
                    })
                }.width('100%').alignItems(VerticalAlign.Center)

                TextArea({ text: this.overrideContent })
                  .constraintSize({ minHeight: 88, maxHeight: 180 }).width('100%').padding(10).fontSize(11.5).fontFamily('monospace').fontColor($r('app.color.ink'))
                  .backgroundColor($r('app.color.bg_panel')).border({ width: 1, color: $r('app.color.border') }).borderRadius(7)
                  .onChange((v: string) => { this.overrideContent = v; })
              }.width('100%').padding(12).borderRadius(10).backgroundColor($r('app.color.bg_surface'))
                .border({ width: 1, color: $r('app.color.border') })

              Column({ space: 6 }) {
                Row() {
                  Column({ space: 2 }) {
                    Text(this.t('原始 Unit 文件', 'Base Unit File')).fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
                    if (!this.daemon.isUnitEditable(this.currentUnit())) {
                      Text(this.t('只读来源 · 如需修改参数请使用上方 Drop-in 覆写', 'Read-only · customize via Drop-in Override above'))
                        .fontSize(10.5).fontColor($r('app.color.muted'))
                    }
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  if (this.daemon.isUnitEditable(this.currentUnit())) {
                    Button(this.deleteConfirm ? this.t('确认删除', 'Confirm Delete') : this.t('删除', 'Delete'), { type: ButtonType.Normal })
                      .height(28).padding({ left: 10, right: 10 }).fontSize(11).fontColor($r('app.color.danger'))
                      .backgroundColor($r('app.color.danger_soft')).borderRadius(6).margin({ right: 6 })
                      .onClick(() => {
                        if (!this.deleteConfirm) { this.deleteConfirm = true; return; }
                        this.daemon.action('disable', this.currentUnit().name);
                        this.daemon.deleteUnitFile(this.currentUnit());
                        this.daemon.reloadUnits();
                        this.selectedName = '';
                        this.refresh();
                      })
                    Button(this.t('保存 Unit', 'Save Unit'), { type: ButtonType.Normal }).height(28).padding({ left: 12, right: 12 }).fontSize(11.5).fontColor('#FFFFFF')
                      .backgroundColor($r('app.color.accent')).borderRadius(6)
                      .onClick(() => {
                        const r = this.daemon.saveUnitFile(this.currentUnit(), this.unitContent);
                        if (r.code === 0) { this.daemon.reloadUnits(); this.refresh(); }
                        this.setStatus(r.code === 0 ? this.t('Unit 已保存', 'Unit saved') : r.output);
                      })
                  } else {
                    Button(this.t('复制', 'Copy'), { type: ButtonType.Normal })
                      .height(28).padding({ left: 10, right: 10 }).fontSize(11).fontColor($r('app.color.ink'))
                      .backgroundColor($r('app.color.bg_subtle')).borderRadius(6)
                      .onClick(() => this.copy(this.unitContent))
                  }
                }.width('100%').alignItems(VerticalAlign.Center)

                if (this.daemon.isUnitEditable(this.currentUnit())) {
                  TextArea({ text: this.unitContent })
                    .constraintSize({ minHeight: 120, maxHeight: 280 }).width('100%').padding(10).fontSize(11.5).fontFamily('monospace').fontColor($r('app.color.ink'))
                    .backgroundColor($r('app.color.bg_panel')).border({ width: 1, color: $r('app.color.border') }).borderRadius(7)
                    .onChange((v: string) => { this.unitContent = v; })
                } else {
                  Column() {
                    Text(this.unitContent.trim().length > 0 ? this.unitContent.trimEnd() : '—')
                      .fontSize(11.5).lineHeight(17).fontFamily('monospace').fontColor($r('app.color.ink'))
                      .width('100%').wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
                      .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
                  }
                  .width('100%').padding(12).alignItems(HorizontalAlign.Start)
                  .backgroundColor($r('app.color.bg_panel')).border({ width: 1, color: $r('app.color.border') }).borderRadius(7)
                }
              }.width('100%').padding(12).borderRadius(10).backgroundColor($r('app.color.bg_surface'))
                .border({ width: 1, color: $r('app.color.border') })
            }.width('100%').padding({ bottom: 16 })
          }.width('100%').layoutWeight(1).align(Alignment.TopStart).scrollBar(BarState.Auto).edgeEffect(EdgeEffect.Spring)
        }
      }.layoutWeight(1).height('100%').padding(20).backgroundColor($r('app.color.bg_canvas'))
    }
  }

  @Builder
  modalOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column().width('100%').height('100%').backgroundColor('#66000000').onClick(() => { this.modal = ''; })
      if (this.modal === 'new') {
        Column({ space: 12 }) {
          Row() {
            Text(this.t('新建服务', 'New Service')).fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
            Blank()
            Button(this.t('关闭', 'Close'), { type: ButtonType.Normal }).height(28).padding({ left: 10, right: 10 }).fontSize(11.5).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.bg_subtle')).borderRadius(6).onClick(() => { this.modal = ''; })
          }.width('100%')

          Row({ space: 2 }) {
            Button(this.t('表单向导', 'Form'), { type: ButtonType.Normal }).height(26).padding({ left: 12, right: 12 }).fontSize(11.5)
              .fontColor(this.newMode === 'form' ? '#FFFFFF' : $r('app.color.ink'))
              .backgroundColor(this.newMode === 'form' ? $r('app.color.accent') : Color.Transparent).borderRadius(5)
              .onClick(() => { this.newMode = 'form'; })
            Button(this.t('INI 源码', 'INI'), { type: ButtonType.Normal }).height(26).padding({ left: 12, right: 12 }).fontSize(11.5)
              .fontColor(this.newMode === 'ini' ? '#FFFFFF' : $r('app.color.ink'))
              .backgroundColor(this.newMode === 'ini' ? $r('app.color.accent') : Color.Transparent).borderRadius(5)
              .onClick(() => { if (this.newMode === 'form') this.syncNewIni(); this.newMode = 'ini'; })
          }.padding(2).borderRadius(7).backgroundColor($r('app.color.bg_subtle'))

          TextInput({ placeholder: this.t('服务名称（如 my-app.service）', 'Service name (e.g. my-app.service)'), text: this.newName })
            .height(34).fontSize(12).placeholderFont({ size: 12 }).fontColor($r('app.color.ink')).placeholderColor($r('app.color.muted'))
            .padding({ left: 10, right: 10, top: 0, bottom: 0 }).backgroundColor($r('app.color.bg_panel'))
            .border({ width: 1, color: $r('app.color.border') }).borderRadius(7).onChange((v: string) => { this.newName = v; this.modalErr = ''; })

          if (this.newMode === 'form') {
            TextInput({ placeholder: this.t('描述（可选）', 'Description (optional)'), text: this.newDesc })
              .height(34).fontSize(12).placeholderFont({ size: 12 }).fontColor($r('app.color.ink')).placeholderColor($r('app.color.muted'))
              .padding({ left: 10, right: 10, top: 0, bottom: 0 }).backgroundColor($r('app.color.bg_panel'))
              .border({ width: 1, color: $r('app.color.border') }).borderRadius(7).onChange((v: string) => { this.newDesc = v; })
            TextInput({ placeholder: 'ExecStart (/path/to/bin --arg)', text: this.newExec })
              .height(34).fontSize(12).placeholderFont({ size: 12 }).fontFamily('monospace').fontColor($r('app.color.ink')).placeholderColor($r('app.color.muted'))
              .padding({ left: 10, right: 10, top: 0, bottom: 0 }).backgroundColor($r('app.color.bg_panel'))
              .border({ width: 1, color: $r('app.color.border') }).borderRadius(7).onChange((v: string) => { this.newExec = v; })
            TextInput({ placeholder: 'WorkingDirectory (' + HOME + ')', text: this.newWorkDir })
              .height(34).fontSize(12).placeholderFont({ size: 12 }).fontFamily('monospace').fontColor($r('app.color.ink')).placeholderColor($r('app.color.muted'))
              .padding({ left: 10, right: 10, top: 0, bottom: 0 }).backgroundColor($r('app.color.bg_panel'))
              .border({ width: 1, color: $r('app.color.border') }).borderRadius(7).onChange((v: string) => { this.newWorkDir = v; })
            Row() {
              Text(this.t('失败自动重启 (Restart=on-failure)', 'Restart on failure')).fontSize(12).fontColor($r('app.color.ink'))
              Blank()
              Toggle({ type: ToggleType.Switch, isOn: this.newRestart }).selectedColor($r('app.color.accent'))
                .onChange((v: boolean) => { this.newRestart = v; })
            }.width('100%')
          } else {
            TextArea({ text: this.newIni }).height(200).width('100%').padding(10).fontSize(11.5).fontFamily('monospace')
              .fontColor($r('app.color.ink')).backgroundColor($r('app.color.bg_panel'))
              .border({ width: 1, color: $r('app.color.border') }).borderRadius(7).onChange((v: string) => { this.newIni = v; })
          }

          if (this.modalErr.length > 0) {
            Text(this.modalErr).fontSize(11.5).fontColor($r('app.color.danger')).width('100%')
          }

          Row({ space: 8 }) {
            Blank()
            Button(this.t('仅创建', 'Create'), { type: ButtonType.Normal }).height(32).padding({ left: 14, right: 14 }).fontSize(12).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.bg_subtle')).borderRadius(7).onClick(() => this.submitNew(false))
            Button(this.t('创建并自启', 'Create & Enable'), { type: ButtonType.Normal }).height(32).padding({ left: 14, right: 14 }).fontSize(12).fontColor('#FFFFFF')
              .backgroundColor($r('app.color.accent')).borderRadius(7).onClick(() => this.submitNew(true))
          }.width('100%')
        }.width('88%').constraintSize({ maxWidth: 520, maxHeight: '88%' }).padding(20).borderRadius(12).backgroundColor($r('app.color.bg_surface'))
          .border({ width: 1, color: $r('app.color.border') })
          .shadow({ radius: 24, color: '#26000000', offsetY: 8 })
          .alignItems(HorizontalAlign.Start)
      } else if (this.modal === 'env') {
        Column({ space: 12 }) {
          Row() {
            Text(this.t('环境变量 (environment.d)', 'Environment (environment.d)')).fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
            Blank()
            Button(this.t('关闭', 'Close'), { type: ButtonType.Normal }).height(28).padding({ left: 10, right: 10 }).fontSize(11.5).fontColor($r('app.color.ink'))
              .backgroundColor($r('app.color.bg_subtle')).borderRadius(6).onClick(() => { this.modal = ''; })
          }.width('100%')

          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.envFiles, (fn: string) => {
              Button(fn, { type: ButtonType.Normal }).height(26).padding({ left: 9, right: 9 }).fontSize(11).margin({ right: 6, bottom: 6 })
                .fontColor(this.envName === fn ? '#FFFFFF' : $r('app.color.ink'))
                .backgroundColor(this.envName === fn ? $r('app.color.accent') : $r('app.color.bg_subtle')).borderRadius(6)
                .onClick(() => { this.envName = fn; this.envContent = this.daemon.readEnvFile(fn); this.modalErr = ''; })
            }, (fn: string) => fn)
            Button(this.t('+ 新建文件', '+ New File'), { type: ButtonType.Normal }).height(26).padding({ left: 9, right: 9 }).fontSize(11).margin({ right: 6, bottom: 6 })
              .fontColor($r('app.color.accent')).backgroundColor($r('app.color.bg_selected')).borderRadius(6)
              .onClick(() => { this.envName = '99-custom.conf'; this.envContent = '# KEY=VALUE\n'; this.modalErr = ''; })
          }.width('100%')

          Row({ space: 8 }) {
            TextInput({ placeholder: '99-custom.conf', text: this.envName })
              .height(34).fontSize(12).placeholderFont({ size: 12 }).fontColor($r('app.color.ink')).placeholderColor($r('app.color.muted'))
              .padding({ left: 10, right: 10, top: 0, bottom: 0 }).backgroundColor($r('app.color.bg_panel'))
              .border({ width: 1, color: $r('app.color.border') }).borderRadius(7).layoutWeight(1)
              .onChange((v: string) => { this.envName = v; this.modalErr = ''; })
            Button(this.t('保存并重载', 'Save & Reload'), { type: ButtonType.Normal }).height(34).padding({ left: 14, right: 14 }).fontSize(12).fontColor('#FFFFFF')
              .backgroundColor($r('app.color.accent')).borderRadius(7)
              .onClick(() => {
                const r = this.daemon.saveEnvFile(this.envName.trim(), this.envContent);
                if (r.code === 0) {
                  this.daemon.reloadUnits();
                  this.modal = '';
                  this.setStatus(this.t('环境变量已重载', 'Environment reloaded'));
                } else {
                  this.modalErr = r.output;
                }
              })
          }.width('100%')
          if (this.modalErr.length > 0) {
            Text(this.modalErr).fontSize(11.5).fontColor($r('app.color.danger')).width('100%')
          }
          TextArea({ placeholder: '# KEY=VALUE', text: this.envContent })
            .height(220).width('100%').padding(10).fontSize(12).placeholderFont({ size: 12 }).fontFamily('monospace').fontColor($r('app.color.ink'))
            .backgroundColor($r('app.color.bg_panel')).border({ width: 1, color: $r('app.color.border') }).borderRadius(7)
            .onChange((v: string) => { this.envContent = v; })
        }.width('88%').constraintSize({ maxWidth: 560, maxHeight: '88%' }).padding(20).borderRadius(12).backgroundColor($r('app.color.bg_surface'))
          .border({ width: 1, color: $r('app.color.border') })
          .shadow({ radius: 24, color: '#26000000', offsetY: 8 })
      }
    }.width('100%').height('100%')
  }

  private submitNew(enable: boolean): void {
    if (this.newMode === 'form') this.syncNewIni();
    const res = this.daemon.createUnitFile(this.newName, this.newIni);
    if (res.code !== 0) { this.modalErr = res.output; return; }
    this.daemon.reloadUnits();
    if (enable) this.daemon.action('enable', res.output);
    this.modal = '';
    this.modalErr = '';
    this.selectedName = res.output;
    this.refresh();
    this.setStatus(this.t('已创建：', 'Created: ') + res.output);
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
