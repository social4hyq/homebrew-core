import { C, L, F } from '../theme/Tokens';
import common from '@ohos.app.ability.common';
import { InstalledCask, LivePkg } from '../data/BrewRunner';
import { CommandCard, DetailLine, DetailLink, Segments, StatusPill } from './PageChrome';
import { CatalogueKind, CataloguePackage, loadCatalogue, searchCatalogue } from '../data/BrewCatalogue';
import { DownloadStats, loadDownloads } from '../data/BrewDownloads';
import { T } from '../data/I18n';

function formatDate(ts: number): string {
  if (ts <= 0) return '—';
  const date = new Date(ts * 1000);
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
}

function packageKey(p: LivePkg): string { return p.kind + ':' + (p.fullName || p.name); }
function packageArg(p: LivePkg): string { return p.fullName || p.name; }

function isManagedByTerminal(p: LivePkg): boolean {
  return p.name === 'brewui-desktop' || p.name === 'harbor-app' || p.name === 'harbor-desktop';
}

function resolveDependency(name: string, packages: LivePkg[]): LivePkg | undefined {
  if (name.includes('/')) return packages.find((p: LivePkg) => p.fullName === name);
  const matches = packages.filter((p: LivePkg) => p.name === name);
  return matches.length === 1 ? matches[0] : undefined;
}

function dependentsOf(p: LivePkg, packages: LivePkg[]): LivePkg[] {
  const arg = packageArg(p);
  const shortNameIsUnique = packages.filter((other: LivePkg) => other.name === p.name).length === 1;
  return packages.filter((other: LivePkg) => packageKey(other) !== packageKey(p) &&
    (other.deps.includes(arg) || (shortNameIsUnique && other.deps.includes(p.name))));
}

@Component
struct RelationshipLines {
  @Prop count: number = 0;
  @Prop graphHeight: number = 42;
  @Prop incoming: boolean = true;

  private commands(): string {
    const middle = this.graphHeight / 2;
    const scale = this.getUIContext().vp2px(1);
    const paths: string[] = [];
    for (let index = 0; index < this.count; index++) {
      const node = middle + (index - (this.count - 1) / 2) * 36;
      const from = this.incoming ? node : middle;
      const to = this.incoming ? middle : node;
      paths.push(`M 0 ${from * scale} C ${12 * scale} ${from * scale} ${10 * scale} ${to * scale} ${22 * scale} ${to * scale}`);
    }
    return paths.join(' ');
  }

  build() {
    Stack() {
      if (this.count > 0) {
        Path().width(22).height(this.graphHeight).commands(this.commands())
          .fill(Color.Transparent).stroke(this.incoming ? C.textLink : C.outdated).strokeWidth(1.2)
      }
    }.width(22).height(this.graphHeight)
  }
}

@Component
struct PackageGlyph {
  @Prop name: string = '';
  @Prop kind: string = 'formula';
  @Prop glyphSize: number = 34;

  private accent(): ResourceColor {
    if (this.kind === 'cask') return C.caskBlue;
    const colors = [C.textLink, C.statusSuccess, C.brandPrimary, C.caskBlue];
    return colors[(this.name.charCodeAt(0) || 0) % colors.length];
  }

  build() {
    Text(this.name.slice(0, 2).toUpperCase()).fontSize(this.glyphSize * 0.34)
      .fontWeight(FontWeight.Bold).fontColor(this.accent()).fontFamily('monospace')
      .width(this.glyphSize).height(this.glyphSize).textAlign(TextAlign.Center)
      .backgroundColor(C.surfaceRecessed).border({ width: 1, color: C.borderDefault, radius: 9 })
  }
}

@Component
struct SearchBox {
  @Link query: string;
  @Prop hint: string = '';
  @Prop focusKey: string = '';
  @State focused: boolean = false;

  build() {
    Row({ space: 6 }) {
      SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(15).fontColor([C.textTertiary])
      TextInput({ placeholder: this.hint, text: this.query }).height(34).layoutWeight(1)
        .id(this.focusKey)
        .accessibilityText(this.hint)
        .accessibilityDescription(T('搜索包名或描述'))
        .fontSize(F.body).fontColor(C.textPrimary).placeholderColor(C.textTertiary)
        .padding({ left: 2, right: 2 }).backgroundColor(Color.Transparent)
        .onFocus(() => { this.focused = true; }).onBlur(() => { this.focused = false; })
        .onChange((value: string) => { this.query = value; })
      if (this.query.length > 0) {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(12).fontColor([C.textSecondary])
        }.width(26).height(26).padding(0).borderRadius(L.radiusPill)
          .backgroundColor(C.surfaceElevated)
          .accessibilityText(T('清除搜索')).onClick(() => { this.query = ''; })
      }
    }.width('100%').padding({ left: L.sm, right: L.xs }).backgroundColor(C.surfaceRecessed)
    .border({ width: 1, color: this.focused ? C.ctaBlue : C.borderDefault, radius: L.radiusSm })
  }
}

@Component
struct PackageTableRow {
  @Prop pkg: LivePkg;
  @Prop selected: boolean = false;
  @Prop showDate: boolean = true;
  onSelect: (p: LivePkg) => void = () => {};

  build() {
    Row({ space: L.sm }) {
      PackageGlyph({ name: this.pkg.name, kind: this.pkg.kind, glyphSize: 34 })
      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(this.pkg.name).fontSize(F.body).fontWeight(FontWeight.Bold)
            .fontColor(this.selected ? C.selectionInk : C.textPrimary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.pkg.kind === 'cask' ? 'CASK' : 'FORMULA')
            .fontSize(9).fontWeight(FontWeight.Bold)
            .fontColor(this.pkg.kind === 'cask' ? C.caskBlue : C.brandPrimary)
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .backgroundColor(this.pkg.kind === 'cask' ? C.brandTint : C.statusWarningSubtle)
            .borderRadius(4)
          if (this.pkg.outdated) {
            Text(T('可升级')).fontSize(9).fontWeight(FontWeight.Bold)
              .fontColor(C.statusWarning).padding({ left: 5, right: 5, top: 1, bottom: 1 })
              .backgroundColor(C.statusWarningSubtle).borderRadius(4)
          }
          if (this.pkg.pinned) {
            Text(T('已固定')).fontSize(9).fontWeight(FontWeight.Bold)
              .fontColor(C.textLink).padding({ left: 5, right: 5, top: 1, bottom: 1 })
              .backgroundColor(C.brandTint).borderRadius(4)
          }
          if (this.pkg.deprecated) {
            Text(T('已废弃')).fontSize(9).fontWeight(FontWeight.Bold)
              .fontColor(C.statusError).padding({ left: 5, right: 5, top: 1, bottom: 1 })
              .backgroundColor(C.statusErrorSubtle).borderRadius(4)
          }
        }.width('100%')
        Text(this.pkg.desc || this.pkg.tap).fontSize(F.caption).fontColor(C.textSecondary)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Text(this.pkg.installedVersion || '—').fontSize(F.caption2).fontFamily('monospace')
        .fontColor(this.pkg.outdated ? C.outdated : C.textSecondary).width(68).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.End)
      if (this.showDate) {
        Text(formatDate(this.pkg.installTime)).fontSize(F.caption2).width(72)
          .fontColor(C.textTertiary).textAlign(TextAlign.End)
      }
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([C.textTertiary])
    }.width('100%').padding({ left: L.sm, right: L.sm, top: L.sm, bottom: L.sm })
    .backgroundColor(this.selected ? C.selectionFill : Color.Transparent)
    .borderRadius(L.radiusMd)
    .accessibilityText(this.pkg.name + ' ' + (this.pkg.kind === 'cask' ? 'Cask' : 'Formula') + ' ' +
      this.pkg.installedVersion + (this.pkg.outdated ? ' ' + T('有可用更新') : '') +
      (this.pkg.deprecated ? ' ' + T('已废弃') : ''))
    .accessibilityDescription(this.pkg.desc || this.pkg.tap)
    .focusable(true).onClick(() => { this.onSelect(this.pkg); })
  }
}

@Component
struct DetailField {
  @Prop label: string = '';
  @Prop value: string = '';

  build() {
    Row({ space: L.sm }) {
      Text(this.label).fontSize(F.callout).fontColor(C.textSecondary).width(84)
      Text(this.value).fontSize(F.callout).fontColor(C.textPrimary).layoutWeight(1)
        .copyOption(CopyOptions.LocalDevice)
    }.width('100%').padding({ top: 5, bottom: 5 })
  }
}

@Component
struct PackageInspector {
  @Prop @Watch('refreshDependents') pkg: LivePkg;
  @Prop @Watch('refreshDependents') packages: LivePkg[] = [];
  @Prop taskPhase: string = '';
  @Prop refreshing: boolean = false;
  @State tab: string = T('概览');
  @State dependents: LivePkg[] = [];
  onSelect: (p: LivePkg) => void = () => {};
  onUninstall: (p: LivePkg) => void = () => {};
  onUpgrade: (p: LivePkg) => void = () => {};
  onPin: (p: LivePkg, pin: boolean) => void = () => {};
  onReinstall: (p: LivePkg) => void = () => {};

  aboutToAppear(): void { this.refreshDependents(); }

  private refreshDependents(): void { this.dependents = dependentsOf(this.pkg, this.packages); }

  private openDependency(name: string): void {
    const match = resolveDependency(name, this.packages);
    if (match) this.onSelect(match);
  }

  private async openUrl(url: string): Promise<void> {
    if (!/^https?:\/\//i.test(url)) return;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await context.openLink(url, { appLinkingOnly: false });
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({ message: T('无法打开链接，请复制网址后重试。') });
    }
  }

  private confirmUninstall(): void {
    const pkg = this.pkg;
    this.getUIContext().showAlertDialog({
      title: T('卸载 ') + pkg.name + '？',
      message: T('将通过 Harmonybrew 从这台电脑移除此软件包。'),
      primaryButton: { value: T('取消'), action: () => {} },
      secondaryButton: { value: T('卸载'), fontColor: C.statusError, action: () => { this.onUninstall(pkg); } }
    });
  }

  private confirmReinstall(): void {
    const pkg = this.pkg;
    this.getUIContext().showAlertDialog({
      title: T('重新安装 ') + pkg.name + '？',
      message: T('将执行 brew reinstall --') + pkg.kind + ' ' + packageArg(pkg) + '。',
      primaryButton: { value: T('取消'), action: () => {} },
      secondaryButton: { value: T('重新安装'), action: () => { this.onReinstall(pkg); } }
    });
  }

  @Builder
  Relation(name: string, incoming: boolean) {
    Row({ space: 5 }) {
      Circle({ width: 5, height: 5 }).fill(incoming ? C.textLink : C.outdated)
      Text(name.split('/').pop() || name).fontSize(F.caption).fontColor(C.textPrimary).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
    }.width('100%').height(31).padding({ left: 6, right: 4 })
    .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: 6 })
    .accessibilityText((incoming ? T('依赖项') : T('被依赖 · ')) + ': ' + name)
    .focusable(true).onClick(() => { this.openDependency(name); })
  }

  private graphHeight(): number {
    return Math.max(70, Math.min(5, Math.max(this.pkg.deps.length, this.dependents.length)) * 36 - 5);
  }

  @Builder
  Relationships() {
    Column({ space: L.sm }) {
      Row({ space: L.sm }) {
        Text(T('依赖项 · ') + this.pkg.deps.length).fontSize(F.caption).fontWeight(FontWeight.Medium)
          .fontColor(C.textLink).layoutWeight(1)
        Text(T('被依赖 · ') + this.dependents.length).fontSize(F.caption).fontWeight(FontWeight.Medium)
          .fontColor(C.outdated)
      }.width('100%')
      Row() {
        Column({ space: 5 }) {
          if (this.pkg.deps.length === 0) {
            Text(T('无依赖项')).fontSize(F.caption).fontColor(C.textTertiary)
          }
          ForEach(this.pkg.deps.slice(0, 5), (name: string) => { this.Relation(name, true) }, (name: string) => name)
        }.layoutWeight(1)
        RelationshipLines({ count: Math.min(5, this.pkg.deps.length), graphHeight: this.graphHeight() })
        Column({ space: 5 }) {
          PackageGlyph({ name: this.pkg.name, kind: this.pkg.kind, glyphSize: 32 })
          Text(this.pkg.name).fontSize(F.caption).fontWeight(FontWeight.Bold).fontColor(C.statusSuccess)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
        }.width(78).padding(6).backgroundColor(C.statusSuccessSubtle)
        .border({ width: 1, color: C.statusSuccess, radius: 8 })
        RelationshipLines({ count: Math.min(5, this.dependents.length), graphHeight: this.graphHeight(), incoming: false })
        Column({ space: 5 }) {
          if (this.dependents.length === 0) {
            Text(T('无已知下游')).fontSize(F.caption).fontColor(C.textTertiary)
          }
          ForEach(this.dependents.slice(0, 5), (item: LivePkg) => { this.Relation(packageArg(item), false) },
            (item: LivePkg) => packageKey(item))
        }.layoutWeight(1)
      }.width('100%')
      if (this.pkg.deps.length > 5 || this.dependents.length > 5) {
        if (this.tab === T('概览')) {
          Button(T('查看完整依赖关系'), { type: ButtonType.Normal }).height(28).fontSize(F.caption)
            .fontColor(C.textLink).backgroundColor(Color.Transparent).onClick(() => { this.tab = T('依赖关系'); })
        } else {
          Column({ space: 5 }) {
            ForEach(this.pkg.deps.slice(5), (name: string) => { this.Relation(name, true) }, (name: string) => name)
            ForEach(this.dependents.slice(5), (item: LivePkg) => { this.Relation(packageArg(item), false) },
              (item: LivePkg) => packageKey(item))
          }.width('100%')
        }
      }
      if (this.dependents.length > 0) {
        Text(T('有 ') + this.dependents.length + T(' 个已安装软件包声明依赖此包。卸载前请先处理这些依赖。'))
          .fontSize(F.callout).fontColor(C.statusWarning).width('100%').padding(L.sm)
          .backgroundColor(C.statusWarningSubtle).borderRadius(6)
      }
    }.width('100%').padding(L.md).backgroundColor(C.surfaceElevated)
    .border({ width: 1, color: C.borderSeparator, radius: L.radiusMd })
  }

  build() {
    Scroll() {
      Column({ space: L.md }) {
        Row({ space: L.md }) {
          PackageGlyph({ name: this.pkg.name, kind: this.pkg.kind, glyphSize: 48 })
          Column({ space: 4 }) {
            Row({ space: 6 }) {
              Text(this.pkg.name).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              StatusPill({
                label: this.pkg.kind === 'cask' ? 'Cask' : 'Formula',
                fg: this.pkg.kind === 'cask' ? C.caskBlue : C.brandPrimary,
                bg: this.pkg.kind === 'cask' ? C.brandTint : C.statusWarningSubtle
              })
            }
            Text(this.pkg.desc || T('暂无描述')).fontSize(F.callout).fontColor(C.textSecondary)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%')

        Flex({ wrap: FlexWrap.Wrap, space: { main: { value: 6, unit: 1 }, cross: { value: 6, unit: 1 } } }) {
          StatusPill({
            label: this.pkg.outdated ? T('有可用更新') : T('已是最新'),
            fg: this.pkg.outdated ? C.statusWarning : C.statusSuccess,
            bg: this.pkg.outdated ? C.statusWarningSubtle : C.statusSuccessSubtle
          })
          if (this.pkg.pinned) {
            StatusPill({ label: T('已固定版本'), fg: C.textLink, bg: C.brandTint })
          }
          if (this.pkg.poured) {
            StatusPill({ label: T('Bottle 预编译'), fg: C.textSecondary, bg: C.surfaceRecessed })
          }
          if (this.pkg.kegOnly) {
            StatusPill({ label: 'Keg-only', fg: C.statusWarning, bg: C.statusWarningSubtle })
          }
          if (this.pkg.deprecated) {
            StatusPill({ label: T('已废弃'), fg: C.statusError, bg: C.statusErrorSubtle })
          }
        }.width('100%')

        Segments({ labels: [T('概览'), T('依赖关系'), T('来源与命令')], selected: this.tab })

        if (this.tab === T('来源与命令')) {
          Column({ space: L.xs }) {
            DetailField({ label: T('来源 Tap'), value: this.pkg.tap || '—' })
            DetailField({ label: T('完整名称'), value: packageArg(this.pkg) })
            if (/^https?:\/\//i.test(this.pkg.homepage)) {
              DetailLink({ label: T('项目主页'), value: this.pkg.homepage,
                onOpen: () => { void this.openUrl(this.pkg.homepage); } })
            } else {
              DetailField({ label: T('项目主页'), value: this.pkg.homepage || '—' })
            }
            DetailField({ label: T('许可证'), value: this.pkg.license || '—' })
          }.width('100%').padding(L.md).backgroundColor(C.surfaceElevated)
          .border({ width: 1, color: C.borderSeparator, radius: L.radiusMd })

          CommandCard({
            caption: T('查看详细信息'),
            command: 'brew info --' + this.pkg.kind + ' ' + packageArg(this.pkg)
          })
        } else {
          this.Relationships()
          if (this.tab === T('概览')) {
            Column() {
              DetailField({ label: T('当前版本'), value: this.pkg.installedVersion || '—' })
              if (this.pkg.installedVersions.length > 1) {
                DetailField({ label: T('已安装版本'), value: this.pkg.installedVersions.join('、') })
              }
              if (this.pkg.linkedKeg.length > 0) {
                DetailField({ label: T('已链接版本'), value: this.pkg.linkedKeg })
              }
              if (this.pkg.outdated) {
                DetailField({ label: T('最新版本'), value: this.pkg.latestVersion || '—' })
              }
              DetailField({ label: T('安装时间'), value: formatDate(this.pkg.installTime) })
              DetailField({ label: T('安装来源'), value: this.pkg.kind === 'cask' ? T('Cask 软件包') :
                (this.pkg.poured ? T('Bottle 预编译包') : T('源码构建')) })
              DetailField({ label: T('安装原因'), value: this.pkg.installedOnRequest ? T('主动安装') : T('作为依赖安装') })
            }.width('100%').padding(L.md).backgroundColor(C.surfaceElevated)
            .border({ width: 1, color: C.borderSeparator, radius: L.radiusMd })

            if (this.pkg.caveats.trim().length > 0) {
              Column({ space: L.xs }) {
                Row({ space: 6 }) {
                  SymbolGlyph($r('sys.symbol.exclamationmark_triangle')).fontSize(14).fontColor([C.statusWarning])
                  Text(T('注意事项（Caveats）')).fontSize(F.callout).fontWeight(FontWeight.Bold).fontColor(C.statusWarning)
                }
                Text(this.pkg.caveats.trim()).fontSize(F.codeSmall).fontFamily('monospace')
                  .fontColor(C.textPrimary).width('100%').copyOption(CopyOptions.LocalDevice)
              }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
              .backgroundColor(C.statusWarningSubtle).borderRadius(L.radiusMd)
            }
          }

          Flex({ wrap: FlexWrap.Wrap, space: { main: { value: 8, unit: 1 }, cross: { value: 8, unit: 1 } } }) {
            if (this.pkg.outdated && !isManagedByTerminal(this.pkg)) {
              Button(T('更新软件包'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
                .enabled(this.taskPhase !== 'running' && !this.refreshing && !this.pkg.pinned)
                .accessibilityText(T('更新软件包') + ' ' + this.pkg.name)
                .onClick(() => { this.onUpgrade(this.pkg); })
            }
            if (this.pkg.kind === 'formula' && !isManagedByTerminal(this.pkg)) {
              Button(this.pkg.pinned ? T('取消固定') : T('固定版本'), { type: ButtonType.Normal })
                .height(32).borderRadius(L.radiusSm).fontSize(F.callout)
                .fontColor(C.textLink).backgroundColor(C.brandTint)
                .enabled(this.taskPhase !== 'running' && !this.refreshing)
                .accessibilityText((this.pkg.pinned ? T('取消固定') : T('固定版本')) + ' ' + this.pkg.name)
                .onClick(() => { this.onPin(this.pkg, !this.pkg.pinned); })
            }
            if (!isManagedByTerminal(this.pkg)) {
              Button(T('重装'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.textSecondary).backgroundColor(C.surfaceRecessed)
                .enabled(this.taskPhase !== 'running' && !this.refreshing)
                .accessibilityText(T('重装') + ' ' + this.pkg.name)
                .onClick(() => { this.confirmReinstall(); })
            }
            if (isManagedByTerminal(this.pkg)) {
              Text(T('请在终端中管理此软件包。')).fontSize(F.callout).fontColor(C.textSecondary)
            } else {
              Button(T('卸载…'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
                .fontSize(F.callout).fontColor(C.statusError).backgroundColor(C.statusErrorSubtle)
                .enabled(this.taskPhase !== 'running' && !this.refreshing && this.dependents.length === 0)
                .accessibilityText(T('卸载') + ' ' + this.pkg.name)
                .accessibilityDescription(this.dependents.length > 0 ?
                  T('有 ') + this.dependents.length + T(' 个已安装软件包声明依赖此包。卸载前请先处理这些依赖。') : '')
                .onClick(() => { this.confirmUninstall(); })
            }
          }.width('100%')
        }
      }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.TopStart)
  }
}

@Component
export struct InstalledPage {
  @Prop packages: LivePkg[] = [];
  @Prop loaded: boolean = false;
  @Prop loadFailed: boolean = false;
  @Prop taskPhase: string = '';
  @Link selected: string;
  @State query: string = '';
  @State filterMode: string = T('全部');
  @State sortBy: string = T('名称');
  @State paneWidth: number = 900;
  @State showDetail: boolean = false;
  private inventoryScroller: ListScroller = new ListScroller();
  onUninstall: (p: LivePkg) => void = () => {};
  onUpgrade: (p: LivePkg) => void = () => {};
  onPin: (p: LivePkg, pin: boolean) => void = () => {};
  onReinstall: (p: LivePkg) => void = () => {};
  onRefresh: () => void = () => {};

  aboutToAppear(): void { this.showDetail = this.selected.length > 0; }

  private filtered(): LivePkg[] {
    const query = this.query.trim().toLowerCase();
    const list = this.packages.filter((p: LivePkg) => {
      if (this.filterMode === T('主动安装') && !p.installedOnRequest) return false;
      if (this.filterMode === T('有更新') && !p.outdated) return false;
      if (this.filterMode === T('已固定') && !p.pinned) return false;
      if (this.filterMode === 'Cask' && p.kind !== 'cask') return false;
      return p.name.toLowerCase().includes(query) || p.desc.toLowerCase().includes(query);
    });
    if (this.sortBy === T('安装时间')) {
      return list.slice().sort((a: LivePkg, b: LivePkg) => b.installTime - a.installTime);
    }
    if (this.sortBy === T('有更新优先')) {
      return list.slice().sort((a: LivePkg, b: LivePkg) => Number(b.outdated) - Number(a.outdated));
    }
    return list;
  }

  private select(p: LivePkg): void { this.selected = packageKey(p); this.showDetail = true; }

  private navigate(step: number): void {
    const rows = this.filtered();
    if (rows.length === 0) return;
    const active = this.selectedPackage();
    const current = active ? rows.findIndex((p: LivePkg) => packageKey(p) === packageKey(active)) : -1;
    let next = current < 0 ? (step > 0 ? 0 : rows.length - 1) : current + step;
    if (next < 0) next = 0;
    if (next >= rows.length) next = rows.length - 1;
    this.select(rows[next]);
    this.inventoryScroller.scrollToIndex(next, false, ScrollAlign.AUTO);
  }

  private selectedPackage(): LivePkg | undefined {
    if (this.selected.length === 0) return this.filtered()[0];
    return this.packages.find((p: LivePkg) => packageKey(p) === this.selected || packageArg(p) === this.selected);
  }

  private showsDate(): boolean {
    return this.paneWidth >= 830 || (this.paneWidth < 740 && this.paneWidth >= 410);
  }

  @Builder
  Inventory() {
    Column({ space: L.sm }) {
      SearchBox({ query: this.query, hint: T('搜索包名或描述'), focusKey: 'installed-search' })
      Scroll() {
        Row({ space: L.sm }) {
          Segments({ labels: [T('全部'), T('主动安装'), T('有更新'), T('已固定'), 'Cask'], selected: this.filterMode })
          Button(T('排序：') + this.sortBy, { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
            .fontSize(F.caption).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
            .padding({ left: L.sm, right: L.sm })
            .accessibilityText(T('排序：') + this.sortBy)
            .onClick(() => {
              if (this.sortBy === T('名称')) this.sortBy = T('安装时间');
              else if (this.sortBy === T('安装时间')) this.sortBy = T('有更新优先');
              else this.sortBy = T('名称');
            })
        }
      }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')

      Row({ space: L.sm }) {
        Text(T('软件包')).fontSize(F.caption).fontColor(C.textSecondary).layoutWeight(1)
        Text(T('版本')).fontSize(F.caption).fontColor(C.textSecondary).width(68).textAlign(TextAlign.End)
        if (this.showsDate()) {
          Text(T('安装时间')).fontSize(F.caption).fontColor(C.textSecondary).width(72).textAlign(TextAlign.End)
        }
        Blank().width(13)
      }.width('100%').height(28).padding({ left: L.sm, right: L.sm })
      .backgroundColor(C.surfaceRecessed).borderRadius(L.radiusSm)

      if (this.loaded && this.filtered().length === 0) {
        Column({ space: L.sm }) {
          SymbolGlyph($r('sys.symbol.archivebox')).fontSize(30).fontColor([C.textTertiary])
          Text(T('没有符合条件的软件包')).fontSize(F.body).fontColor(C.textSecondary)
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      }
      if (!this.loaded && !this.loadFailed) {
        Column({ space: L.sm }) {
          ForEach([0, 1, 2, 3, 4], (index: number) => {
            Column({ space: 6 }) {
              Row({ space: L.sm }) {
                Rect().width(index % 2 === 0 ? '36%' : '27%').height(9).fill(C.borderDefault).radius(3)
                Rect().width(36).height(8).fill(C.selectionFill).radius(3)
              }.width('100%')
              Rect().width(index % 2 === 0 ? '74%' : '67%').height(7).fill(C.surfaceRecessed).radius(3)
            }.width('100%').height(48).alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.Center)
              .padding({ left: L.md, right: L.md }).border({ width: { bottom: 1 }, color: C.borderSeparator })
          }, (index: number) => String(index))
        }.width('100%').alignItems(HorizontalAlign.Start).accessibilityLevel('no')
      }
      if (this.filtered().length > 0) {
        List({ space: 4, scroller: this.inventoryScroller }) {
          ForEach(this.filtered(), (p: LivePkg) => {
            ListItem() {
              PackageTableRow({ pkg: p, selected: p === this.selectedPackage(),
                showDate: this.showsDate(),
                onSelect: (item: LivePkg) => { this.select(item); } })
            }
          }, (p: LivePkg) => packageKey(p))
        }.width('100%').layoutWeight(1)
          .keyboardShortcut(FunctionKey.DPAD_UP, [], () => { this.navigate(-1); })
          .keyboardShortcut(FunctionKey.DPAD_DOWN, [], () => { this.navigate(1); })
      }
    }.height('100%').padding(L.md)
  }

  @Builder
  Inspector() {
    Column() {
      if (this.paneWidth < 740) {
        Button(T('‹ 返回软件包'), { type: ButtonType.Normal }).height(32).fontSize(F.callout)
          .fontColor(C.textLink).backgroundColor(Color.Transparent)
          .onClick(() => { this.showDetail = false; })
      }
      if (this.selectedPackage() !== undefined) {
        Column() {
          PackageInspector({ pkg: this.selectedPackage()!, packages: this.packages, taskPhase: this.taskPhase,
            onSelect: (item: LivePkg) => { this.select(item); },
            onUninstall: this.onUninstall, onUpgrade: this.onUpgrade,
            onPin: this.onPin, onReinstall: this.onReinstall })
        }.width('100%').layoutWeight(1)
      } else {
        Column({ space: L.sm }) {
          SymbolGlyph($r('sys.symbol.archivebox')).fontSize(32).fontColor([C.textTertiary])
          Text(T('软件包详情')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(T('选择一个软件包，查看版本、来源与依赖关系。')).fontSize(F.callout).fontColor(C.textSecondary)
            .textAlign(TextAlign.Center)
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center).padding(L.lg)
      }
    }.height('100%').backgroundColor(C.surfaceElevated)
  }

  build() {
    Column({ space: 0 }) {
      Row({ space: L.sm }) {
        Column({ space: 2 }) {
          Text(T('已安装')).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(this.loadFailed ? T('读取失败，请点击右侧刷新重试') :
            this.loaded ? T('共 ') + this.packages.length + T(' 个已安装软件包（当前显示 ') + this.filtered().length + T(' 个）') :
              T('正在读取本机软件包…'))
            .fontSize(F.caption).fontColor(C.textSecondary)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button(T('刷新'), { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
          .padding({ left: L.md, right: L.md })
          .enabled(this.taskPhase !== 'running').onClick(() => { this.onRefresh(); })
      }.width('100%').padding({ left: L.lg, right: L.lg, top: L.md, bottom: L.md })
      .backgroundColor(C.surface).border({ width: { bottom: 1 }, color: C.borderSeparator })

      Row({ space: 0 }) {
        if (this.paneWidth >= 740 || !this.showDetail) {
          Column() { this.Inventory() }.layoutWeight(1).height('100%')
        }
        if (this.paneWidth >= 740 || this.showDetail) {
          Column() { this.Inspector() }
            .layoutWeight(this.paneWidth >= 740 ? 1.15 : 1).height('100%')
            .border({ width: { left: this.paneWidth >= 740 ? 1 : 0 }, color: C.borderSeparator })
        }
      }.width('100%').layoutWeight(1).onAreaChange((_, area) => { this.paneWidth = Number(area.width); })
    }.width('100%').height('100%').backgroundColor(C.surface)
    .border({ width: 1, color: C.borderDefault, radius: L.radiusLg }).clip(true)
    .keyboardShortcut('r', [ModifierKey.CTRL], () => { this.onRefresh(); })
    .keyboardShortcut('f', [ModifierKey.CTRL], () => {
      this.getUIContext().getFocusController().requestFocus('installed-search');
    })
  }
}

@Component
export struct UpgradesPage {
  @Prop packages: LivePkg[] = [];
  @Prop loaded: boolean = false;
  @Prop loading: boolean = true;
  @Prop loadFailed: boolean = false;
  @Prop widthAvailable: number = 0;
  @Prop taskPhase: string = '';
  @State query: string = '';
  @State checkedKeys: string[] = [];
  @State selectedKey: string = '';
  onUpgrade: (p: LivePkg) => void = () => {};
  onUninstall: (p: LivePkg) => void = () => {};
  onPin: (p: LivePkg, pin: boolean) => void = () => {};
  onReinstall: (p: LivePkg) => void = () => {};
  onUpgradeSelected: (packages: LivePkg[]) => void = () => {};
  onPreview: (packages: LivePkg[]) => void = () => {};
  onUpdateIndex: () => void = () => {};
  onRefresh: () => void = () => {};
  onOpenInstalled: (p: LivePkg) => void = () => {};
  private upgradeScroller: ListScroller = new ListScroller();

  private outdated(): LivePkg[] { return this.packages.filter((p: LivePkg) => p.outdated && !p.pinned); }

  private visible(): LivePkg[] {
    const query = this.query.trim().toLowerCase();
    return this.outdated().filter((p: LivePkg) => packageArg(p).toLowerCase().includes(query) ||
      p.desc.toLowerCase().includes(query));
  }

  private active(): LivePkg | undefined {
    return this.visible().find((p: LivePkg) => packageKey(p) === this.selectedKey);
  }

  private actionable(): LivePkg[] { return this.visible().filter((p: LivePkg) => !isManagedByTerminal(p)); }
  private checked(): LivePkg[] { return this.actionable().filter((p: LivePkg) => this.checkedKeys.includes(packageKey(p))); }
  private targets(): LivePkg[] { return this.checked().length > 0 ? this.checked() : this.actionable(); }
  private busy(): boolean { return this.loading || this.taskPhase === 'running'; }

  private toggle(p: LivePkg, checked: boolean): void {
    const key = packageKey(p);
    if (checked && !this.checkedKeys.includes(key)) this.checkedKeys = this.checkedKeys.concat(key);
    if (!checked) this.checkedKeys = this.checkedKeys.filter((item: string) => item !== key);
  }

  private subtitle(): string {
    if (!this.loaded && this.loading) return T('正在加载软件包…');
    if (this.loading) return T('正在检查可用升级…');
    if (this.loadFailed) return this.loaded ? T('检查失败，显示上次结果') : T('检查可用升级失败');
    const count = this.outdated().length;
    return this.query.trim() && count > 0 ? T('显示 ') + this.visible().length + ' / ' + count + T(' 个可用升级') :
      count + T(' 个软件包可升级');
  }

  private command(): string {
    const formulae = this.targets().filter((p: LivePkg) => p.kind === 'formula').map((p: LivePkg) => packageArg(p));
    const casks = this.targets().filter((p: LivePkg) => p.kind === 'cask').map((p: LivePkg) => packageArg(p));
    const parts: string[] = [];
    if (formulae.length > 0) parts.push('brew upgrade --formula ' + formulae.join(' '));
    if (casks.length > 0) parts.push('brew upgrade --cask ' + casks.join(' '));
    return parts.join(' && ');
  }

  private bulkLabel(): string {
    if (this.checked().length > 0) return T('升级所选');
    return this.query.trim() ? T('升级搜索结果') : T('全部升级');
  }

  private navigateUpgrades(step: number): void {
    if (this.widthAvailable < 710) return;
    const rows = this.visible();
    const current = rows.findIndex((p: LivePkg) => packageKey(p) === this.selectedKey);
    const next = current + step;
    if (next < 0 || next >= rows.length) return;
    this.selectedKey = packageKey(rows[next]);
    this.upgradeScroller.scrollToIndex(next, false, ScrollAlign.AUTO);
  }

  @Builder
  UpgradeSkeleton() {
    Column() {
      ForEach([0, 1, 2, 3], (index: number) => {
        Column({ space: L.sm }) {
          Row({ space: L.sm }) {
            Rect().width(index === 3 ? '28%' : '37%').height(10).fill(C.borderDefault).radius(3)
            Rect().width(36).height(8).fill(C.statusWarningSubtle).radius(3)
            Rect().width(14).height(14).fill(C.statusSuccessSubtle).radius(3)
          }.width('100%')
          Rect().width('94%').height(8).fill(C.surfaceRecessed).radius(3)
          Rect().width('28%').height(7).fill(C.surfaceRecessed).radius(3)
        }.width('100%').height(78).justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Start)
        if (index < 3) { Divider().color(C.borderSeparator) }
      }, (index: number) => String(index))
    }.width('100%').layoutWeight(1).clip(true).id('upgrades-list-skeleton')
      .accessibilityLevel('no-hide-descendants')
  }

  @Builder
  UpgradeActions() {
    Row({ space: L.xs }) {
      Checkbox().select(this.checked().length === this.actionable().length).selectedColor(C.ctaBlue)
        .width(20).height(20).enabled(!this.busy()).accessibilityText(T('勾选列表中可升级的软件包'))
        .onChange((value: boolean) => {
          this.checkedKeys = value ? this.actionable().map((p: LivePkg) => packageKey(p)) : [];
        })
      Button(T('预览 (--dry-run)'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
        .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.brandTint)
        .enabled(!this.busy()).accessibilityText(T('预览 (--dry-run)'))
        .onClick(() => { this.onPreview(this.targets()); })
      Button(this.bulkLabel() + '（' + this.targets().length + '）',
        { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
        .fontSize(F.callout).fontColor(Color.White).backgroundColor(C.ctaBlue)
        .enabled(!this.busy()).accessibilityText(this.bulkLabel() + ' ' + this.targets().length)
        .onClick(() => { this.onUpgradeSelected(this.targets()); })
    }.width('100%')
  }

  @Builder
  UpgradeRow(p: LivePkg) {
    Row({ space: L.sm }) {
      if (!isManagedByTerminal(p)) {
        Checkbox().select(this.checkedKeys.includes(packageKey(p))).selectedColor(C.ctaBlue).width(20).height(20)
          .enabled(!this.busy()).accessibilityText(T('勾选 ') + p.name)
          .onChange((value: boolean) => { this.toggle(p, value); })
      }
      Button({ type: ButtonType.Normal }) {
        Column({ space: L.xs }) {
          Row({ space: 6 }) {
            Text(p.name).fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            StatusPill({
              label: p.kind === 'cask' ? 'Cask' : 'Formula',
              fg: p.kind === 'cask' ? C.caskBlue : C.brandPrimary,
              bg: p.kind === 'cask' ? C.brandTint : C.statusWarningSubtle
            })
            if (p.deprecated) {
              StatusPill({ label: T('已废弃'), fg: C.statusError, bg: C.statusErrorSubtle })
            }
          }
          Text(p.desc || p.tap).fontSize(F.callout).fontColor(C.textSecondary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text((p.installedVersion || '—') + '  →  ' + (p.latestVersion || '—'))
            .fontSize(F.caption).fontFamily('monospace').fontColor(C.outdated)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.width('100%').padding(L.sm).alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).padding(0).borderRadius(L.radiusSm).backgroundColor(Color.Transparent)
        .accessibilitySelected(this.selectedKey === packageKey(p)).id('upgrade-' + packageKey(p))
        .accessibilityText(p.name + ' ' + p.installedVersion + ' -> ' + p.latestVersion)
        .accessibilityDescription(p.desc || p.tap)
        .onClick(() => { this.selectedKey = packageKey(p); })
    }.width('100%').padding({ left: L.sm, right: L.sm }).borderRadius(L.radiusMd)
      .backgroundColor(this.selectedKey === packageKey(p) ? C.selectionFill : Color.Transparent)
  }

  @Builder
  AvailableUpgrades() {
    Column({ space: L.md }) {
      Row({ space: L.sm }) {
        Column({ space: 2 }) {
          Text(T('可用升级')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(this.subtitle()).fontSize(F.callout).fontColor(C.textSecondary)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (this.loaded || this.loadFailed) {
          Button(this.loadFailed && !this.loading ? T('重试') : T('刷新'), { type: ButtonType.Normal })
            .height(30).borderRadius(L.radiusSm).fontSize(F.callout).fontColor(C.textLink)
            .backgroundColor(C.surfaceRecessed).enabled(!this.busy()).onClick(() => { this.onRefresh(); })
        }
      }.width('100%')
      if (this.actionable().length > 0) {
        CommandCard({ command: this.command(), maxCommandLines: 2 })
        this.UpgradeActions()
      }
      if (!this.loaded && this.loading) {
        this.UpgradeSkeleton()
      } else if (this.visible().length > 0) {
        List({ scroller: this.upgradeScroller }) {
          ForEach(this.visible(), (p: LivePkg) => {
            ListItem() { this.UpgradeRow(p) }
          }, (p: LivePkg) => packageKey(p))
        }.width('100%').layoutWeight(1).divider({ strokeWidth: 1, color: C.borderSeparator })
          .keyboardShortcut(FunctionKey.DPAD_UP, [], () => { this.navigateUpgrades(-1); })
          .keyboardShortcut(FunctionKey.DPAD_DOWN, [], () => { this.navigateUpgrades(1); })
      } else if (!this.loading && !this.loadFailed) {
        Column({ space: L.sm }) {
          if (this.outdated().length > 0) {
            Text(T('没有匹配的升级')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Button(T('显示全部升级'), { type: ButtonType.Normal }).height(32).fontSize(F.callout)
              .fontColor(C.textLink).backgroundColor(C.brandTint).onClick(() => { this.query = ''; })
          } else {
            SymbolGlyph($r('sys.symbol.checkmark_circle')).fontSize(36).fontColor([C.statusSuccess])
            Text(T('所有软件包均已是最新')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            Text(T('可通过 brew update 拉取最新索引后再检查。')).fontSize(F.callout).fontColor(C.textSecondary)
            Button(T('更新索引 (brew update)'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
              .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.brandTint)
              .enabled(!this.busy()).onClick(() => { this.onUpdateIndex(); })
          }
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      }
    }.width('100%').height('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
  }

  @Builder
  UpgradeDetails() {
    Column() {
      if (this.widthAvailable < 710) {
        Button(T('‹ 返回可用升级'), { type: ButtonType.Normal }).height(32).fontSize(F.callout)
          .fontColor(C.textLink).backgroundColor(Color.Transparent).onClick(() => { this.selectedKey = ''; })
      }
      if (this.active() !== undefined) {
        Column() {
          PackageInspector({ pkg: this.active()!, packages: this.packages, taskPhase: this.taskPhase,
            refreshing: this.loading, onUpgrade: this.onUpgrade, onUninstall: this.onUninstall,
            onPin: this.onPin, onReinstall: this.onReinstall,
            onSelect: this.onOpenInstalled })
        }.width('100%').layoutWeight(1)
      } else {
        Column({ space: L.sm }) {
          SymbolGlyph($r('sys.symbol.arrow_up_circle')).fontSize(32).fontColor([C.textTertiary])
          Text(T('尚未选择')).fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(T('从左侧列表中选择一个软件包以查看版本差异与依赖。')).fontSize(F.callout).fontColor(C.textSecondary)
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center).padding(L.lg).id('upgrades-no-selection')
      }
    }.width('100%').height('100%').backgroundColor(C.surfaceElevated).alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween }) {
        Column({ space: 2 }) {
          Text(T('升级')).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(T('查看并升级有新版本的 Formula 与 Cask')).fontSize(F.caption).fontColor(C.textSecondary)
        }.padding({ right: L.md, bottom: L.xs }).alignItems(HorizontalAlign.Start)
        Row({ space: L.sm }) {
          Column() {
            SearchBox({ query: this.query, hint: T('搜索可用升级'), focusKey: 'upgrades-search' })
          }.width(this.widthAvailable >= 600 ? 240 : '100%')
          Button(T('更新索引'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
            .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
            .padding({ left: L.md, right: L.md })
            .enabled(!this.busy()).onClick(() => { this.onUpdateIndex(); })
        }
      }.width('100%').padding({ left: L.lg, right: L.lg, top: L.md, bottom: L.md })
      .border({ width: { bottom: 1 }, color: C.borderSeparator })
      Row() {
        if (this.widthAvailable >= 710 || this.active() === undefined) {
          Column() { this.AvailableUpgrades() }.layoutWeight(1).height('100%')
        }
        if (this.widthAvailable >= 710 || this.active() !== undefined) {
          Column() { this.UpgradeDetails() }.layoutWeight(1).height('100%')
            .border({ width: { left: this.widthAvailable >= 710 ? 1 : 0 }, color: C.borderSeparator })
        }
      }.width('100%').layoutWeight(1)
    }.width('100%').height('100%').backgroundColor(C.surface)
      .border({ width: 1, color: C.borderDefault, radius: L.radiusLg }).clip(true)
      .keyboardShortcut('f', [ModifierKey.CTRL], () => {
        this.getUIContext().getFocusController().requestFocus('upgrades-search');
      })
      .keyboardShortcut(FunctionKey.ESC, [], () => { this.selectedKey = ''; })
  }
}

@Component
export struct DiscoverPage {
  @Prop installed: LivePkg[] = [];
  @Prop installedCasks: InstalledCask[] = [];
  @Prop widthAvailable: number = 0;
  @Prop taskRunning: boolean = false;
  onInstall: (pkg: CataloguePackage) => Promise<string> = (_pkg: CataloguePackage) => Promise.resolve('failed');
  onOpenInstalled: (p: LivePkg) => void = () => {};
  @State @Watch('scheduleSearch') query: string = '';
  @State selected: string = '';
  @State @Watch('resetAndUpdate') scope: string = T('全部');
  @State showDetails: boolean = false;
  @State results: CataloguePackage[] = [];
  @State matchCount: number = 0;
  @State displayLimit: number = 60;
  @State formulaStatus: string = 'loading';
  @State caskStatus: string = 'loading';
  @State downloadStatus: string = 'loading';
  @State downloads: DownloadStats = { counts: new Map<string, number>(), days: 0 };
  @State installTarget: string = '';
  @State installPhase: string = '';
  private formulae: CataloguePackage[] = [];
  private casks: CataloguePackage[] = [];
  private searchTimer: number = -1;
  private resultScroller: ListScroller = new ListScroller();

  aboutToAppear(): void {
    this.refreshCatalogue(false);
  }

  aboutToDisappear(): void {
    clearTimeout(this.searchTimer);
  }

  private scheduleSearch(): void {
    clearTimeout(this.searchTimer);
    this.displayLimit = 60;
    this.searchTimer = setTimeout(() => { this.updateResults(); }, 250);
  }

  private resetAndUpdate(): void {
    this.displayLimit = 60;
    this.updateResults();
  }

  private refreshCatalogue(force: boolean): void {
    void this.refreshKind('formula', force);
    void this.refreshKind('cask', force);
    this.downloadStatus = 'loading';
    loadDownloads(force).then((stats: DownloadStats) => {
      this.downloads = stats;
      this.downloadStatus = 'ready';
      this.updateResults();
    }).catch(() => { this.downloadStatus = 'error'; });
  }

  private applyCatalogue(kind: CatalogueKind, packages: CataloguePackage[]): void {
    if (kind === 'formula') this.formulae = packages;
    else this.casks = packages;
    this.setCatalogueStatus(kind, 'ready');
    this.updateResults();
  }

  private async refreshKind(kind: CatalogueKind, force: boolean): Promise<void> {
    this.setCatalogueStatus(kind, 'loading');
    try {
      const packages = await loadCatalogue(kind, force, (updated: CataloguePackage[]) => {
        this.applyCatalogue(kind, updated);
      });
      this.applyCatalogue(kind, packages);
    } catch (error) {
      this.setCatalogueStatus(kind, 'error');
    }
  }

  private setCatalogueStatus(kind: CatalogueKind, status: string): void {
    if (kind === 'formula') this.formulaStatus = status;
    else this.caskStatus = status;
  }

  private updateResults(): void {
    const packages = this.scope === 'Formula' ? this.formulae : this.scope === 'Cask' ?
      this.casks : this.formulae.concat(this.casks);
    const matches = searchCatalogue(packages, this.query);
    this.matchCount = matches.length;
    if (!this.query.trim() && this.downloads.days > 0) {
      matches.sort((left: CataloguePackage, right: CataloguePackage) => this.downloadCount(right) - this.downloadCount(left));
    }
    const results = matches.slice(0, this.displayLimit);
    if (!results.some((pkg: CataloguePackage) => pkg.id === this.selected)) {
      this.selected = '';
      this.showDetails = false;
    }
    this.results = results;
  }

  private active(): CataloguePackage | undefined {
    return this.results.find((p: CataloguePackage) => p.id === this.selected) ?? this.results[0];
  }

  private installedVersion(pkg: CataloguePackage): string {
    if (pkg.kind === 'cask') {
      return this.installedCasks.find((item: InstalledCask) => item.token === pkg.name && item.tap === pkg.tap)?.installed ?? '';
    }
    return this.installedFormula(pkg)?.installedVersion ?? '';
  }

  private installedFormula(pkg: CataloguePackage): LivePkg | undefined {
    if (pkg.kind !== 'formula') return undefined;
    return this.installed.find((item: LivePkg) => item.kind === 'formula' && item.name === pkg.name && item.tap === pkg.tap);
  }

  private installedMatch(pkg: CataloguePackage): LivePkg | undefined {
    return this.installed.find((item: LivePkg) => item.kind === pkg.kind && item.name === pkg.name && item.tap === pkg.tap);
  }

  private downloadCount(pkg: CataloguePackage): number {
    return this.downloads.counts.get(pkg.name) ?? 0;
  }

  private hasCaskDownloadData(): boolean {
    if (this.downloads.days === 0) return false;
    return this.casks.some((pkg: CataloguePackage) => (this.downloads.counts.get(pkg.name) ?? 0) > 0);
  }

  private showsDownloadMetric(pkg: CataloguePackage): boolean {
    return this.downloads.days > 0 && (pkg.kind === 'formula' || this.hasCaskDownloadData());
  }

  private subtitle(): string {
    if (this.showCatalogueSkeleton()) return T('正在加载在线目录…');
    if (this.catalogueStatus('error') && this.results.length === 0) return '';
    if (this.query.trim()) return this.matchCount + T(' 个软件包匹配「') + this.query.trim() + '」' +
      (this.matchCount > this.results.length ? T('，显示前 ') + this.results.length + T(' 条') : '');
    if (this.scope === 'Cask') return T('浏览 Harmonybrew 在线 Cask');
    if (this.downloadStatus === 'loading') return T('正在读取下载统计…');
    if (this.downloadStatus === 'error') return T('暂时无法更新下载统计');
    return T('按近 30 天下载量排序') + (this.downloads.days < 30 ? T('（有 ') + this.downloads.days + T(' 天数据）') : '');
  }

  private select(pkg: CataloguePackage): void {
    this.selected = pkg.id;
    this.showDetails = true;
  }

  private jumpToDependency(depName: string): void {
    const short = depName.split('/').pop() ?? depName;
    const hit = this.formulae.find((item: CataloguePackage) => item.name === short || item.fullName === depName);
    if (hit) {
      this.query = hit.name;
      this.selected = hit.id;
      this.showDetails = true;
    } else {
      this.query = short;
    }
  }

  private navigateResults(step: number): void {
    if (this.widthAvailable < 710 && this.showDetails) return;
    const ordered = this.results.filter((pkg: CataloguePackage) => pkg.kind === 'formula')
      .concat(this.results.filter((pkg: CataloguePackage) => pkg.kind === 'cask'));
    const current = ordered.findIndex((pkg: CataloguePackage) => pkg.id === this.active()?.id);
    const next = current + step;
    if (next < 0 || next >= ordered.length) return;
    const pkg = ordered[next];
    this.selected = pkg.id;
    const row = ordered.filter((item: CataloguePackage) => item.kind === pkg.kind).findIndex((item: CataloguePackage) =>
      item.id === pkg.id);
    this.resultScroller.scrollToItemInGroup(pkg.kind === 'cask' && this.scope === T('全部') ? 1 : 0, row,
      false, ScrollAlign.AUTO);
  }

  private async openPage(url: string): Promise<void> {
    if (!/^https?:\/\//i.test(url)) return;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await context.openLink(url, { appLinkingOnly: false });
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({ message: T('无法打开链接，请复制网址后重试。') });
    }
  }

  private async install(pkg: CataloguePackage): Promise<void> {
    if (this.taskRunning || this.installPhase === 'running') return;
    this.installTarget = pkg.id;
    this.installPhase = 'running';
    this.installPhase = await this.onInstall(pkg);
  }

  private catalogueStatus(status: string): boolean {
    return (this.scope !== 'Cask' && this.formulaStatus === status) ||
      (this.scope !== 'Formula' && this.caskStatus === status);
  }

  private showCatalogueSkeleton(): boolean {
    return this.results.length === 0 && this.catalogueStatus('loading');
  }

  @Builder
  CatalogueListSkeleton() {
    Column() {
      Row() {
        Rect().width(72).height(9).fill(C.borderDefault).radius(3)
      }.width('100%').height(32).padding({ left: L.md }).backgroundColor(C.surfaceRecessed)
      ForEach([0, 1, 2, 3, 4, 5], (index: number) => {
        Column({ space: L.sm }) {
          Rect().width(index % 2 === 0 ? '34%' : '26%').height(10).fill(C.borderDefault).radius(3)
          Rect().width(index % 2 === 0 ? '82%' : '69%').height(8).fill(C.surfaceRecessed).radius(3)
          Rect().width('40%').height(7).fill(C.surfaceRecessed).radius(3)
        }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
          .border({ width: { bottom: 1 }, color: C.borderSeparator })
      }, (index: number) => String(index))
    }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Start).clip(true)
      .accessibilityLevel('no-hide-descendants').id('discover-list-skeleton')
  }

  @Builder
  CatalogueDetailsSkeleton() {
    Column({ space: L.lg }) {
      Row({ space: L.md }) {
        Rect().width(44).height(44).fill(C.surfaceRecessed).radius(L.radiusSm)
        Column({ space: L.sm }) {
          Rect().width('38%').height(15).fill(C.borderDefault).radius(3)
          Rect().width('72%').height(8).fill(C.surfaceRecessed).radius(3)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%')
      Column({ space: L.md }) {
        Rect().width(52).height(10).fill(C.borderDefault).radius(3)
        ForEach([0, 1, 2, 3], (index: number) => {
          Row({ space: L.md }) {
            Rect().width(70).height(8).fill(C.surfaceRecessed).radius(3)
            Rect().width(index % 2 === 0 ? '32%' : '46%').height(8).fill(C.surfaceRecessed).radius(3)
          }.width('100%')
        }, (index: number) => String(index))
      }.width('100%').alignItems(HorizontalAlign.Start)
      Divider().color(C.borderSeparator)
      Rect().width(54).height(10).fill(C.borderDefault).radius(3)
      Rect().width('100%').height(58).fill(C.surfaceRecessed).radius(L.radiusMd)
    }.width('100%').alignItems(HorizontalAlign.Start).accessibilityLevel('no-hide-descendants')
      .id('discover-details-skeleton')
  }

  private sectionTitle(kind: CatalogueKind): string {
    const name = kind === 'formula' ? 'Formula' : 'Cask';
    const trending = kind === 'formula' ? this.downloads.days > 0 : this.hasCaskDownloadData();
    return !this.query.trim() && trending ? T('热门 ') + name : name;
  }

  @Builder
  SectionHeading(kind: CatalogueKind) {
    Text(this.sectionTitle(kind)).fontSize(F.caption).fontWeight(FontWeight.Bold).fontColor(C.textSecondary)
      .width('100%').padding({ left: L.md, top: L.sm, bottom: L.sm }).backgroundColor(C.surfaceRecessed)
  }

  @Builder
  PackageResult(pkg: CataloguePackage) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: L.xs }) {
        Row({ space: L.sm }) {
          Text(pkg.displayName).fontSize(F.body).fontWeight(FontWeight.Bold)
            .fontColor(this.active()?.id === pkg.id ? C.selectionInk : C.textPrimary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.installedVersion(pkg)) {
            StatusPill({ label: T('已安装'), fg: C.statusSuccess, bg: C.statusSuccessSubtle })
          }
        }.width('100%')
        Text(pkg.desc || pkg.tap).fontSize(F.callout).fontColor(C.textSecondary)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text((pkg.version ? 'v' + pkg.version : '—') + (this.showsDownloadMetric(pkg) ?
          T(' · 近 30 天下载 ') + this.downloadCount(pkg).toLocaleString() + T(' 次') : ''))
          .fontSize(F.caption).fontColor(C.textTertiary)
      }.width('100%').padding(L.md).alignItems(HorizontalAlign.Start)
    }.width('100%').padding(0).borderRadius(L.radiusMd)
    .backgroundColor(this.active()?.id === pkg.id ? C.selectionFill : Color.Transparent)
    .accessibilitySelected(this.active()?.id === pkg.id)
    .accessibilityText(pkg.displayName + ' ' + (pkg.kind === 'formula' ? 'Formula' : 'Cask') + ' ' +
      pkg.version + (this.installedVersion(pkg) ? ' ' + T('已安装') : ''))
    .accessibilityDescription(pkg.desc || pkg.tap)
    .id('discover-' + pkg.id).onClick(() => { this.select(pkg); })
  }

  @Builder
  CatalogueList() {
    Column({ space: L.md }) {
      SearchBox({ query: this.query, hint: T('搜索包名或描述…'), focusKey: 'discover-search' })
      Segments({ labels: [T('全部'), 'Formula', 'Cask'], selected: this.scope })
      Column({ space: L.xs }) {
        Text(this.query.trim() ? (this.results.length || this.showCatalogueSkeleton() || this.catalogueStatus('error') ?
          T('搜索结果') : T('没有搜索结果')) :
          (this.scope !== 'Cask' && this.downloads.days > 0 ? T('热门软件包') : T('在线目录')))
          .fontSize(F.title2).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
        if (this.subtitle()) { Text(this.subtitle()).fontSize(F.callout).fontColor(C.textSecondary) }
      }.width('100%').alignItems(HorizontalAlign.Start)
        .keyboardShortcut(FunctionKey.DPAD_UP, [], () => { this.navigateResults(-1); })
      if (this.catalogueStatus('error')) {
        Text(T('在线目录加载失败，请刷新重试。')).fontSize(F.callout).fontColor(C.textSecondary)
      }
      if (this.showCatalogueSkeleton()) {
        this.CatalogueListSkeleton()
      } else {
        this.CatalogueResults()
      }
    }.width('100%').height('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
  }

  @Builder
  CatalogueResults() {
    List({ scroller: this.resultScroller }) {
      ForEach(['formula', 'cask'] as CatalogueKind[], (kind: CatalogueKind) => {
        if ((kind === 'formula' && this.scope !== 'Cask') || (kind === 'cask' && this.scope !== 'Formula')) {
          ListItemGroup({ header: this.SectionHeading(kind) }) {
            ForEach(this.results.filter((pkg: CataloguePackage) => pkg.kind === kind), (pkg: CataloguePackage) => {
              ListItem() { this.PackageResult(pkg) }
            }, (pkg: CataloguePackage) => pkg.id)
            if (kind === 'cask' && this.caskStatus === 'ready' && this.casks.length === 0) {
              ListItem() {
                Text(T('Harmonybrew 在线目录暂无 Cask')).fontSize(F.callout).fontColor(C.textSecondary).padding(L.md)
              }
            }
          }.divider({ strokeWidth: 1, color: C.borderSeparator })
        }
      }, (kind: CatalogueKind) => kind)
      if (this.matchCount > this.results.length) {
        ListItem() {
          Button(T('加载更多（还有 ') + (this.matchCount - this.results.length) + T(' 个）'), { type: ButtonType.Normal })
            .width('100%').height(36).margin({ top: L.sm }).borderRadius(L.radiusSm)
            .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
            .onClick(() => { this.displayLimit += 60; this.updateResults(); })
        }
      }
    }.width('100%').layoutWeight(1)
      .keyboardShortcut(FunctionKey.DPAD_DOWN, [], () => { this.navigateResults(1); })
  }

  @Builder
  InstallSection() {
    Column({ space: L.sm }) {
      Text(T('安装')).fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
      CommandCard({ command: 'brew install --' + this.active()!.kind + ' ' + this.active()!.fullName })
      Button(this.installTarget === this.active()!.id && this.installPhase === 'running' ? T('正在安装…') : T('安装'),
        { type: ButtonType.Normal }).height(34).borderRadius(L.radiusSm).fontSize(F.body)
        .fontColor(Color.White).backgroundColor(C.ctaBlue)
        .enabled(!this.taskRunning && this.installPhase !== 'running')
        .accessibilityText(T('安装') + ' ' + this.active()!.displayName)
        .onClick(() => {
          const pkg = this.active();
          if (pkg) void this.install(pkg);
        })
      if (this.installTarget === this.active()!.id && this.installPhase === 'failed') {
        Text(T('安装失败，详情见控制台。')).fontSize(F.callout).fontColor(C.statusError)
      } else if (this.installTarget === this.active()!.id && this.installPhase === 'cancelled') {
        Text(T('安装已取消。')).fontSize(F.callout).fontColor(C.textSecondary)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  CatalogueDetails() {
    Scroll() {
      Column({ space: L.lg }) {
        if (this.widthAvailable < 710) {
          Button(T('‹ 返回发现'), { type: ButtonType.Normal }).height(28).fontSize(F.callout)
            .fontColor(C.textLink).backgroundColor(Color.Transparent).onClick(() => { this.showDetails = false; })
        }
        if (this.active()) {
          Row({ space: L.md }) {
            PackageGlyph({ name: this.active()!.name, kind: this.active()!.kind, glyphSize: 46 })
            Column({ space: L.xs }) {
              Text(this.active()!.displayName).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
              Row({ space: L.sm }) {
                StatusPill({
                  label: this.active()!.kind === 'formula' ? 'Formula' : 'Cask',
                  fg: this.active()!.kind === 'formula' ? C.brandPrimary : C.caskBlue,
                  bg: this.active()!.kind === 'formula' ? C.statusWarningSubtle : C.brandTint
                })
                if (this.installedVersion(this.active()!)) {
                  StatusPill({ label: T('已安装'), fg: C.statusSuccess, bg: C.statusSuccessSubtle })
                }
              }.width('100%')
              Text(this.active()!.desc).fontSize(F.callout).fontColor(C.textSecondary)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          }.width('100%')
          Column({ space: L.xs }) {
            Text(T('详情')).fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            if (this.installedVersion(this.active()!)) {
              DetailLine({ label: T('已安装版本'), value: this.installedVersion(this.active()!) })
            }
            DetailLine({ label: T('最新版本'), value: this.active()!.version })
            if (this.showsDownloadMetric(this.active()!)) {
              DetailLine({ label: T('近 30 天下载'), value: this.downloadCount(this.active()!).toLocaleString() + T(' 次') +
                (this.downloads.days < 30 ? '（' + this.downloads.days + T(' 天数据）') : '') })
            }
            if ((this.installedFormula(this.active()!)?.installTime ?? 0) > 0) {
              DetailLine({ label: T('安装日期'), value: formatDate(this.installedFormula(this.active()!)!.installTime) })
            }
            if (this.installedFormula(this.active()!) && !this.installedFormula(this.active()!)!.installedOnRequest) {
              DetailLine({ label: T('安装原因'), value: T('作为依赖项安装') })
            }
            if (this.active()!.license) { DetailLine({ label: T('许可证'), value: this.active()!.license }) }
            if (this.active()!.sourceUrl) {
              DetailLink({ label: T('来源'), value: this.active()!.tap,
                onOpen: () => { void this.openPage(this.active()?.sourceUrl ?? ''); } })
            } else if (this.active()!.tap) {
              DetailLine({ label: T('来源'), value: this.active()!.tap })
            }
            if (/^https?:\/\//i.test(this.active()!.homepage)) {
              DetailLink({ label: T('主页'), value: this.active()!.homepage,
                onOpen: () => { void this.openPage(this.active()?.homepage ?? ''); } })
            }
          }.width('100%').padding(L.md).backgroundColor(C.surface).borderRadius(L.radiusMd)
          .border({ width: 1, color: C.borderSeparator }).alignItems(HorizontalAlign.Start)

          if (!this.installedVersion(this.active()!)) {
            if (this.installTarget === this.active()!.id && this.installPhase === 'done') {
              Text(T('安装完成，正在同步已安装清单。')).fontSize(F.callout).fontColor(C.statusSuccess)
            } else {
              this.InstallSection()
            }
          } else if (this.installedMatch(this.active()!)) {
            Button(T('在「已安装」中管理 ›'), { type: ButtonType.Normal }).height(32).borderRadius(L.radiusSm)
              .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.brandTint)
              .onClick(() => {
                const match = this.installedMatch(this.active()!);
                if (match) this.onOpenInstalled(match);
              })
          }

          Column({ space: L.sm }) {
            Text(T('依赖项')).fontSize(F.body).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
            if (this.active()!.deps.length === 0) {
              Text(T('无已知依赖项')).fontSize(F.callout).fontColor(C.textSecondary)
            } else {
              Flex({ wrap: FlexWrap.Wrap, space: { main: { value: 6, unit: 1 }, cross: { value: 6, unit: 1 } } }) {
                ForEach(this.active()!.deps, (dep: string) => {
                  Button(dep, { type: ButtonType.Normal }).height(26).borderRadius(L.radiusSm)
                    .fontSize(F.caption).fontColor(C.textLink).backgroundColor(C.surface)
                    .border({ width: 1, color: C.borderDefault, radius: L.radiusSm })
                    .padding({ left: L.sm, right: L.sm })
                    .onClick(() => { this.jumpToDependency(dep); })
                }, (dep: string) => dep)
              }.width('100%')
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
        } else if (this.showCatalogueSkeleton()) {
          this.CatalogueDetailsSkeleton()
        } else if (!this.catalogueStatus('error')) {
          Text(T('选择一个软件包以查看详情')).fontSize(F.body).fontColor(C.textSecondary)
        }
      }.width('100%').padding(L.lg).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').backgroundColor(C.surfaceElevated).align(Alignment.TopStart)
  }

  build() {
    Column() {
      Row({ space: L.sm }) {
        Column({ space: 2 }) {
          Text(T('发现')).fontSize(F.title1).fontWeight(FontWeight.Bold).fontColor(C.textPrimary)
          Text(T('探索 Harmonybrew 在线目录与热门软件包')).fontSize(F.caption).fontColor(C.textSecondary)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button(T('刷新目录'), { type: ButtonType.Normal }).height(30).borderRadius(L.radiusSm)
          .fontSize(F.callout).fontColor(C.textLink).backgroundColor(C.surfaceRecessed)
          .padding({ left: L.md, right: L.md })
          .enabled(this.formulaStatus !== 'loading' && this.caskStatus !== 'loading' && this.downloadStatus !== 'loading')
          .onClick(() => { this.refreshCatalogue(true); })
      }.width('100%').padding({ left: L.lg, right: L.lg, top: L.md, bottom: L.md })
      .border({ width: { bottom: 1 }, color: C.borderSeparator })
      .keyboardShortcut(FunctionKey.ESC, [], () => { this.selected = ''; this.showDetails = false; })
      Row() {
        if (this.widthAvailable >= 710 || !this.showDetails) {
          Column() { this.CatalogueList() }.layoutWeight(1).height('100%')
        }
        if (this.widthAvailable >= 710 || this.showDetails) {
          Column() { this.CatalogueDetails() }.layoutWeight(1).height('100%')
            .border({ width: { left: this.widthAvailable >= 710 ? 1 : 0 }, color: C.borderSeparator })
        }
      }.width('100%').layoutWeight(1)
    }.width('100%').height('100%').alignItems(HorizontalAlign.Start)
    .backgroundColor(C.surface).border({ width: 1, color: C.borderDefault, radius: L.radiusLg }).clip(true)
    .keyboardShortcut('f', [ModifierKey.CTRL], () => {
      this.showDetails = false;
      setTimeout(() => { this.getUIContext().getFocusController().requestFocus('discover-search'); }, 0);
    })
  }
}
