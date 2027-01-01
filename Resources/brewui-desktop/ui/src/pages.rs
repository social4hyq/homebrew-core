//! Page content and inspector rendering.

use crate::app::{
    AfterJob, BrewUi, InputTarget, Page, doctor_fix_args, valid_tap, valid_trust, version_text,
};
use crate::desktop::DesktopPrimaryAction;
use crate::host::{CataloguePackage, DesktopApp, LivePkg, SideloadApp};
use crate::icons;
use crate::l10n;
use crate::links;
use crate::render::{
    BtnKind, action_button, command_block, format_date_day, glyph, input_field, kv_row,
    kv_row_sized, page_header, pill, section_title, segmented_control, skeleton_inspector,
    skeleton_package_rows, skeleton_plain_rows, skeleton_report_lines, textarea_field,
};
use crate::theme::{self, Palette};
use gpui::prelude::*;
use gpui::*;

fn empty_state(title: &str, detail: &str, p: Palette) -> Div {
    div()
        .flex_1()
        .w_full()
        .flex()
        .flex_col()
        .items_center()
        .justify_center()
        .gap(px(8.0))
        .py(px(32.0))
        .child(
            div()
                .text_size(theme::scaled(17.0))
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(p.text)
                .child(title.to_string()),
        )
        .child(
            div()
                .text_size(theme::scaled(12.0))
                .text_color(p.muted)
                .child(detail.to_string()),
        )
}

fn empty_state_with_icon(
    title: &str,
    detail: &str,
    icon_bytes: &'static [u8],
    icon_color: Rgba,
    p: Palette,
) -> Div {
    div()
        .flex_1()
        .w_full()
        .flex()
        .flex_col()
        .items_center()
        .justify_center()
        .gap(px(8.0))
        .py(px(32.0))
        .child(icons::icon(icon_bytes, 36.0, icon_color))
        .child(
            div()
                .text_size(theme::scaled(16.0))
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(p.text)
                .child(title.to_string()),
        )
        .child(
            div()
                .text_size(theme::scaled(12.0))
                .text_color(p.muted)
                .child(detail.to_string()),
        )
}

fn section_card(title: &str, p: Palette) -> Div {
    div()
        .w_full()
        .flex()
        .flex_col()
        .gap(px(8.0))
        .p(px(16.0))
        .rounded(px(10.0))
        .bg(p.elevated)
        .border_1()
        .border_color(p.border)
        .child(
            div()
                .text_size(theme::scaled(15.0))
                .font_weight(FontWeight::BOLD)
                .text_color(p.text)
                .child(title.to_string()),
        )
}

fn status_text(status: &str) -> &'static str {
    match status {
        "started" => l10n::text("运行中", "Running"),
        "disabled" => l10n::text("已禁用", "Disabled"),
        "error" => l10n::text("异常", "Error"),
        "not-found" => l10n::text("服务定义丢失", "Service definition missing"),
        "stopped" => l10n::text("已停止", "Stopped"),
        _ => l10n::text("未启动", "Not started"),
    }
}

fn is_self_service(name: &str) -> bool {
    name == "brewui-desktop" || name == "harbor-desktop"
}

fn is_terminal_managed_pkg(pkg: &LivePkg) -> bool {
    pkg.is_self_managed()
}

fn section_divider(p: Palette) -> Div {
    div().w_full().h(px(1.0)).bg(p.border_soft)
}

fn kind_badge(kind: &str, p: &Palette) -> Div {
    pill(
        kind.to_uppercase(),
        if kind == "cask" { p.info } else { p.brand },
        p.elevated,
        Some(p.border),
    )
}

fn success_check(p: &Palette) -> Div {
    div()
        .w(px(14.0))
        .h(px(14.0))
        .flex_none()
        .rounded_full()
        .bg(p.success)
        .flex()
        .items_center()
        .justify_center()
        .text_size(theme::scaled(9.0))
        .font_weight(FontWeight::BOLD)
        .text_color(p.elevated)
        .child("✓")
}

fn installed_badge(p: &Palette) -> Div {
    div()
        .px(px(7.0))
        .h(px(18.0))
        .flex()
        .items_center()
        .gap(px(3.0))
        .rounded_full()
        .text_size(theme::scaled(9.5))
        .font_weight(FontWeight::MEDIUM)
        .text_color(p.success)
        .bg(p.success_soft)
        .child("✓")
        .child(l10n::text("已安装", "INSTALLED"))
}

fn installed_status_badge(pkg: &LivePkg, p: &Palette) -> Div {
    let mut badges = div().flex().items_center().gap(px(4.0));
    if pkg.outdated {
        badges = badges.child(pill(
            l10n::text("可更新", "OUTDATED"),
            p.muted,
            p.elevated,
            Some(p.border),
        ));
    }
    if pkg.deprecated {
        badges = badges.child(pill(
            l10n::text("已弃用", "DEPRECATED"),
            p.on_accent,
            p.warning,
            None,
        ));
    }
    if pkg.pinned {
        badges = badges.child(pill(
            l10n::text("已固定", "PINNED"),
            p.muted,
            p.elevated,
            Some(p.border),
        ));
    }
    if !pkg.outdated && !pkg.deprecated {
        badges = badges.child(success_check(p));
    }
    badges
}

fn detail_value_row(
    label: impl Into<SharedString>,
    value: impl Into<SharedString>,
    color: Rgba,
    weight: FontWeight,
    p: Palette,
) -> Div {
    div()
        .w_full()
        .flex()
        .items_start()
        .gap(px(8.0))
        .py(px(3.0))
        .child(
            div()
                .w(px(100.0))
                .flex_none()
                .text_size(theme::scaled(12.0))
                .text_color(p.muted)
                .child(label.into()),
        )
        .child(
            div()
                .flex_1()
                .min_w_0()
                .text_size(theme::scaled(12.0))
                .font_weight(weight)
                .text_color(color)
                .whitespace_normal()
                .child(value.into()),
        )
}

fn detail_row(label: impl Into<SharedString>, value: impl Into<SharedString>, p: Palette) -> Div {
    detail_value_row(label, value, p.text, FontWeight::MEDIUM, p)
}

fn detail_link_row(
    id: impl Into<ElementId>,
    label: impl Into<SharedString>,
    text: String,
    url: String,
    p: Palette,
) -> Div {
    let label: SharedString = label.into();
    let aria = format!("{} {}", label, text);
    let link = div()
        .id(id)
        .role(Role::Link)
        .aria_label(aria)
        .flex()
        .items_center()
        .gap(px(2.0))
        .cursor_pointer()
        .text_color(p.info)
        .hover(move |style| style.opacity(0.82))
        .on_click(move |_, _window, cx| cx.open_url(&url))
        .child(text)
        .child(
            div()
                .text_size(theme::scaled(9.5))
                .text_color(p.info)
                .child("↗"),
        );
    div()
        .w_full()
        .flex()
        .items_start()
        .gap(px(8.0))
        .py(px(3.0))
        .child(
            div()
                .w(px(100.0))
                .flex_none()
                .text_size(theme::scaled(12.0))
                .text_color(p.muted)
                .child(label),
        )
        .child(
            div()
                .flex_1()
                .min_w_0()
                .text_size(theme::scaled(12.0))
                .font_weight(FontWeight::MEDIUM)
                .whitespace_normal()
                .child(link),
        )
}

pub(crate) fn toggle_switch(
    this: Entity<BrewUi>,
    id: &'static str,
    label: &'static str,
    on: bool,
    p: Palette,
    cb: impl Fn(&mut BrewUi, &mut Window, &mut Context<BrewUi>) + 'static,
) -> Stateful<Div> {
    let this_click = this;
    let cb = std::rc::Rc::new(cb);
    let track = div()
        .w(px(30.0))
        .h(px(16.0))
        .flex_none()
        .flex()
        .items_center()
        .px(px(2.0))
        .rounded_full()
        .bg(if on { p.cta } else { p.panel_alt })
        .border_1()
        .border_color(if on { p.cta } else { p.border })
        .when(on, |d| d.justify_end())
        .when(!on, |d| d.justify_start())
        .child(div().w(px(12.0)).h(px(12.0)).rounded_full().bg(if on {
            p.elevated
        } else {
            p.muted
        }));
    div()
        .id(id)
        .role(Role::Button)
        .aria_label(label)
        .flex()
        .items_center()
        .gap(px(8.0))
        .cursor_pointer()
        .on_click(move |_, window, cx| {
            let cb = cb.clone();
            this_click.update(cx, |ui, cx| {
                cb(ui, window, cx);
                cx.notify();
            });
        })
        .child(track)
        .child(
            div()
                .text_size(theme::scaled(12.0))
                .text_color(p.muted)
                .child(label),
        )
}

fn callout_note(text: &str, p: Palette) -> Div {
    div()
        .w_full()
        .flex()
        .items_start()
        .gap(px(8.0))
        .p(px(8.0))
        .rounded(px(6.0))
        .bg(p.accent_soft)
        .child(
            div()
                .w(px(13.0))
                .h(px(13.0))
                .flex_none()
                .rounded_full()
                .border_1()
                .border_color(p.accent)
                .flex()
                .items_center()
                .justify_center()
                .text_size(theme::scaled(8.5))
                .font_weight(FontWeight::BOLD)
                .text_color(p.accent)
                .child("i"),
        )
        .child(
            div()
                .flex_1()
                .min_w_0()
                .text_size(theme::scaled(12.0))
                .line_height(px(18.0))
                .text_color(p.text)
                .whitespace_normal()
                .child(text.to_string()),
        )
}

fn relationship_row(
    this: Entity<BrewUi>,
    id: String,
    name: String,
    select_key: Option<String>,
    dot: Rgba,
    p: Palette,
) -> Stateful<Div> {
    let installed = select_key.is_some();
    let aria = if installed {
        format!(
            "{}{}",
            l10n::text("打开已安装软件包 ", "Open installed package "),
            name
        )
    } else {
        format!("{}{}", name, l10n::text("（未安装）", " (not installed)"))
    };
    let mut row = div()
        .id(id)
        .role(Role::Button)
        .aria_label(aria)
        .w_full()
        .flex()
        .items_center()
        .gap(px(8.0))
        .py(px(4.0))
        .child(
            div()
                .w(px(6.0))
                .h(px(6.0))
                .flex_none()
                .rounded_full()
                .bg(dot),
        )
        .child(
            div()
                .flex_1()
                .min_w_0()
                .font_family("monospace")
                .text_size(theme::scaled(12.0))
                .text_color(p.text)
                .overflow_hidden()
                .whitespace_nowrap()
                .text_ellipsis()
                .child(name.clone()),
        )
        .when(installed, |d| {
            d.child(
                div()
                    .text_size(theme::scaled(10.0))
                    .text_color(p.dim)
                    .child("›"),
            )
        });
    if let Some(key) = select_key {
        let this = this.clone();
        row = row.cursor_pointer().on_click(move |_, _window, cx| {
            let key = key.clone();
            this.update(cx, |ui, cx| {
                ui.select_installed_relation(key, cx);
            });
        });
    }
    row
}

fn installed_versions_value(pkg: &LivePkg) -> String {
    let mut versions = pkg.installed_versions.clone();
    if versions.is_empty() && !pkg.installed_version.is_empty() {
        versions.push(pkg.installed_version.clone());
    }
    if versions.is_empty() {
        return "—".to_string();
    }
    let mut value = versions.join(", ");
    if versions.len() > 1 && !pkg.linked_keg.is_empty() {
        value.push_str(l10n::text(" (已链接)", " (linked)"));
    }
    value
}

fn display_version_label(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        "—".to_string()
    } else if trimmed.starts_with('v') || trimmed.starts_with('V') {
        trimmed.to_string()
    } else {
        format!("v{trimmed}")
    }
}

fn installed_on_value(pkg: &LivePkg) -> Option<String> {
    if pkg.install_time <= 0.0 {
        return None;
    }
    let date = format_date_day(pkg.install_time);
    if date == "—" {
        return None;
    }
    if pkg.poured {
        Some(format!(
            "{}{date}",
            l10n::text("来自 Bottle — ", "Poured from bottle — ")
        ))
    } else {
        Some(date)
    }
}

fn installed_reason_value(pkg: &LivePkg) -> Option<&'static str> {
    if pkg.installed_on_request {
        None
    } else {
        Some(l10n::text("作为依赖安装", "As dependency"))
    }
}

fn discover_installed_version(installed: &LivePkg) -> String {
    let raw = if !installed.linked_keg.is_empty() {
        installed.linked_keg.trim()
    } else {
        installed
            .installed_versions
            .first()
            .map(String::as_str)
            .unwrap_or(installed.installed_version.trim())
    };
    if raw.is_empty() {
        return l10n::text("已安装", "Installed").to_string();
    }
    let mut value = if raw.starts_with('v') || raw.starts_with('V') {
        raw.to_string()
    } else {
        format!("v{raw}")
    };
    if installed.installed_versions.len() > 1 && !installed.linked_keg.is_empty() {
        value.push_str(l10n::text(" (已链接)", " (linked)"));
    }
    value
}

fn desktop_badge(app: &DesktopApp, loading: bool, p: &Palette) -> (&'static str, Rgba, Rgba) {
    if app.has_update() {
        return (
            l10n::text("可更新", "Update available"),
            p.warning,
            p.warning_soft,
        );
    }
    if app.state == "sideload_installed" {
        return (l10n::text("已侧载", "Sideloaded"), p.info, p.info_soft);
    }
    if app.state == "device_newer" {
        return (
            l10n::text("设备版本较新", "Newer on device"),
            p.warning,
            p.warning_soft,
        );
    }
    if app.running == Some(true) {
        return (l10n::text("运行中", "Running"), p.success, p.success_soft);
    }
    if app.installed == Some(true) {
        return (l10n::text("已安装", "Installed"), p.success, p.success_soft);
    }
    if !app.error_detail.is_empty() {
        return (
            l10n::text("查询失败", "Query failed"),
            p.error,
            p.error_soft,
        );
    }
    if app.formula_installed {
        if app.installed == Some(false) || app.state == "not_installed" {
            return (l10n::text("已交付", "Delivered"), p.info, p.info_soft);
        }
        if loading {
            return (l10n::text("查询中…", "Querying…"), p.info, p.info_soft);
        }
        return (l10n::text("状态未知", "Unknown"), p.warning, p.warning_soft);
    }
    if app.sideload_downloadable() {
        return (
            l10n::text("侧载可下载", "Sideload available"),
            p.info,
            p.info_soft,
        );
    }
    (l10n::text("可安装", "Available"), p.info, p.info_soft)
}

fn desktop_channel_pills(app: &DesktopApp, p: &Palette) -> Div {
    let mut badges = div().flex().items_center().gap(px(4.0));
    if app.sideload_downloadable() {
        badges = badges.child(pill(
            l10n::text("侧载", "Sideload"),
            p.info,
            p.info_soft,
            None,
        ));
    }
    if app.has_debug_channel() {
        badges = badges.child(pill(
            l10n::text("调试", "Debug"),
            p.brand,
            p.elevated,
            Some(p.border),
        ));
    }
    badges
}

fn desktop_sideload_version_text(app: &SideloadApp) -> String {
    if app.version.is_empty() {
        "—".to_string()
    } else if app.version_code > 0 {
        format!("v{} ({})", app.version, app.version_code)
    } else {
        format!("v{}", app.version)
    }
}

fn desktop_version_summary(app: &DesktopApp, loading: bool) -> String {
    let mut parts: Vec<String> = Vec::new();
    if let Some(sideload) = &app.sideload
        && sideload.available
    {
        let mut sideload_text = format!(
            "{} {}",
            l10n::text("侧载", "Sideload"),
            desktop_sideload_version_text(sideload)
        );
        if let Some(count) = sideload.download_count {
            sideload_text.push_str(&format!(" · ↓ {count}"));
        }
        parts.push(sideload_text);
    }
    if app.has_debug_channel() {
        if !app.formula_installed {
            parts.push(format!(
                "{} {}",
                l10n::text("调试目录", "Debug catalogue"),
                if app.catalogue_version.is_empty() {
                    "—"
                } else {
                    app.catalogue_version.as_str()
                }
            ));
        } else {
            let formula = if app.formula_version.is_empty() {
                &app.delivered_version
            } else {
                &app.formula_version
            };
            let device = match app.installed {
                Some(true) if !app.device_version.is_empty() => app.device_version.clone(),
                Some(true) => l10n::text("已安装", "Installed").to_string(),
                Some(false) => l10n::text("未安装", "Not installed").to_string(),
                None if !app.error_detail.is_empty() => {
                    l10n::text("查询失败", "Query failed").to_string()
                }
                None if loading => l10n::text("查询中…", "Querying…").to_string(),
                None => l10n::text("状态未知", "Unknown").to_string(),
            };
            parts.push(format!(
                "Formula {} · {} {}",
                if formula.is_empty() { "—" } else { formula },
                l10n::text("设备", "Device"),
                device
            ));
        }
    }
    if parts.is_empty() {
        if app.catalogue_version.is_empty() {
            "—".to_string()
        } else {
            format!(
                "{} {}",
                l10n::text("目录版本", "Catalogue"),
                app.catalogue_version
            )
        }
    } else {
        parts.join(" · ")
    }
}

fn desktop_size_text(bytes: u64) -> String {
    if bytes == 0 {
        return "—".to_string();
    }
    let mb = bytes as f64 / (1024.0 * 1024.0);
    if mb >= 1024.0 {
        format!("{:.2} GB", mb / 1024.0)
    } else {
        format!("{:.1} MB", mb)
    }
}

fn desktop_date_text(raw: &str) -> String {
    let value: String = raw.trim().chars().take(10).collect();
    if value.is_empty() {
        "—".to_string()
    } else {
        value
    }
}

fn desktop_category_text(category: &str) -> String {
    match category {
        "self" => l10n::text("自有应用", "First-party app").to_string(),
        "compat" => l10n::text("非官方兼容层", "Unofficial compatibility layer").to_string(),
        "oss" => l10n::text("开源项目社区移植", "Community open-source port").to_string(),
        "" => String::new(),
        other => other.to_string(),
    }
}

fn desktop_primary_label(action: DesktopPrimaryAction) -> &'static str {
    match action {
        DesktopPrimaryAction::Install => l10n::text("调试安装", "Debug install"),
        DesktopPrimaryAction::InstallDevice => l10n::text("调试部署", "Debug deploy"),
        DesktopPrimaryAction::Update => l10n::text("调试更新", "Debug update"),
        DesktopPrimaryAction::UpdateFormula => l10n::text("升级 Formula", "Upgrade formula"),
        DesktopPrimaryAction::Start => l10n::text("启动", "Open"),
    }
}

fn desktop_reason_text(app: &DesktopApp) -> String {
    match app.reason.as_str() {
        "version_changed" => l10n::text(
            "设备上的版本与交付 HAP 不一致",
            "The device version does not match the delivered HAP",
        )
        .to_string(),
        "device_newer" => l10n::text(
            "设备版本较新，请先升级本机 formula",
            "The device has a newer version. Upgrade the local formula first",
        )
        .to_string(),
        "sideload_installed" => l10n::text(
            "设备已安装侧载版，请通过 .app 更新或先卸载后再切换调试通道",
            "Sideload release installed; update via .app or uninstall before switching to debug channel",
        )
        .to_string(),
        "artifact_changed" => l10n::text(
            "交付 HAP 内容与上次部署记录不一致",
            "The delivered HAP differs from the last deployment",
        )
        .to_string(),
        "not_installed" => l10n::text("设备上尚未安装", "Not installed on the device").to_string(),
        "" => "—".to_string(),
        other => other.to_string(),
    }
}

impl BrewUi {
    pub(crate) fn render_page_main(
        &self,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let this = cx.entity();
        let p = self.palette(window);
        match self.page {
            Page::Installed => self.render_installed_main(&this, window, cx, &p),
            Page::Upgrades => self.render_upgrades_main(&this, window, cx, &p),
            Page::DesktopApps => self.render_desktop_main(&this, window, cx, &p),
            Page::Discover => self.render_discover_main(&this, window, cx, &p),
            Page::Services => self.render_services_main(&this, window, cx, &p),
            Page::Doctor => self.render_doctor_main(&this, window, cx, &p),
            Page::Configuration => self.render_config_main(&this, window, cx, &p),
        }
    }

    pub(crate) fn render_inspector(
        &self,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Option<AnyElement> {
        let p = self.palette(window);
        let content = match self.page {
            Page::Installed | Page::Upgrades
                if self.inventory_loading && !self.inventory_loaded =>
            {
                skeleton_inspector(p)
            }
            Page::Installed => self.inspector_package(self.selected_package(), cx, &p),
            Page::Upgrades => self.inspector_package(self.selected_upgrade(), cx, &p),
            Page::DesktopApps if self.desktop_loading && !self.desktop_loaded => {
                skeleton_inspector(p)
            }
            // Refreshing desktop apps keeps the current list and inspector visible.
            Page::DesktopApps => self.inspector_desktop(self.selected_desktop(), cx, &p),
            Page::Discover if self.discover_loading && !self.discover_loaded => {
                skeleton_inspector(p)
            }
            Page::Discover => self.inspector_discover(self.selected_discover(), cx, &p),
            Page::Services
                if (self.services_loading && !self.services_loaded)
                    || (self.service_detail_loading && self.service_info.is_none()) =>
            {
                skeleton_inspector(p)
            }
            Page::Services => self.inspector_service(cx, &p),
            Page::Doctor if self.doctor_loading && !self.doctor_loaded => skeleton_inspector(p),
            Page::Doctor => self.inspector_doctor(cx, &p),
            Page::Configuration => return None,
        };
        let _ = window;
        Some(
            div()
                .id("inspector-scroll")
                .size_full()
                .overflow_y_scroll()
                .p(px(24.0))
                .child(content)
                .into_any_element(),
        )
    }

    fn render_installed_main(
        &self,
        this: &Entity<BrewUi>,
        _window: &mut Window,
        _cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let this = this.clone();
        let p = *p;
        let installed_scroll = self.installed_scroll.clone();
        let items = self.filtered_installed();
        let selected = self.installed_selected.clone();
        let count = self.packages.len();
        let sort_label = match self.installed_sort {
            1 => l10n::text("排序：安装时间", "Sort: Installed Date"),
            2 => l10n::text("排序：有更新优先", "Sort: Outdated First"),
            _ => l10n::text("排序：名称", "Sort: Name"),
        };
        let sort_btn = action_button(
            this.clone(),
            "installed-sort",
            sort_label,
            BtnKind::Secondary,
            true,
            p,
            |ui, _window, cx| {
                ui.installed_sort = (ui.installed_sort + 1) % 3;
                ui.ensure_selection();
                cx.notify();
            },
        );
        let refresh = action_button(
            this.clone(),
            "installed-refresh",
            if self.inventory_loading {
                l10n::text("刷新中…", "Refreshing…")
            } else {
                l10n::text("刷新", "Refresh")
            },
            BtnKind::Secondary,
            !self.inventory_loading,
            p,
            |ui, window, cx| ui.force_refresh_inventory(window, cx),
        );
        let bar = div()
            .flex_none()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(12.0))
            .p(px(16.0))
            .border_b_1()
            .border_color(p.border_soft)
            .child(page_header(
                l10n::text("你的软件包", "Your packages"),
                {
                    if l10n::text("zh", "") == "zh" {
                        format!("{count} 个软件包")
                    } else if count == 1 {
                        "1 package".to_string()
                    } else {
                        format!("{count} packages")
                    }
                },
                p,
            ))
            .child(segmented_control(
                this.clone(),
                "installed-scope",
                [
                    l10n::text("全部", "All"),
                    l10n::text("Formula", "Formulae"),
                    l10n::text("Cask", "Casks"),
                ],
                self.installed_scope,
                p,
                |ui, scope, cx| {
                    ui.installed_scope = scope;
                    ui.ensure_selection();
                    ui.pending_uninstall.clear();
                    ui.uninstall_blocked.clear();
                    cx.notify();
                },
            ))
            .child(
                div()
                    .w_full()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(10.0))
                    .child(toggle_switch(
                        this.clone(),
                        "installed-hide-dependencies",
                        l10n::text("隐藏依赖", "Hide dependencies"),
                        self.hide_dependencies,
                        p,
                        |ui, _window, cx| {
                            ui.hide_dependencies = !ui.hide_dependencies;
                            ui.ensure_selection();
                            ui.pending_uninstall.clear();
                            ui.uninstall_blocked.clear();
                            cx.notify();
                        },
                    ))
                    .child(div().flex_1())
                    .child(sort_btn)
                    .child(refresh),
            );

        let mut column = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .w_full()
            .child(bar);
        if let Some(error) = &self.inventory_error {
            column = column.child(
                div()
                    .flex_none()
                    .px(px(14.0))
                    .py(px(6.0))
                    .bg(p.warning_soft)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child(error.clone()),
            );
        }
        if self.inventory_loading && !self.inventory_loaded {
            column = column.child(skeleton_package_rows(12, 76.0, p));
        } else if !self.inventory_loaded && self.env_error.is_empty() {
            column = column.child(empty_state(
                l10n::text("正在等待执行端…", "Waiting for host…"),
                l10n::text("连接 127.0.0.1:19877", "Connecting to 127.0.0.1:19877"),
                p,
            ));
        } else if items.is_empty() {
            column = column.child(empty_state(
                if self.installed_query.trim().is_empty() {
                    l10n::text("没有已安装的软件包", "No installed packages")
                } else {
                    l10n::text("没有匹配的软件包", "No matching packages")
                },
                l10n::text(
                    "可尝试清除搜索、切换类型或显示依赖软件包",
                    "Try clearing the search, changing the type or showing dependencies",
                ),
                p,
            ));
        } else {
            let list = uniform_list("installed-list", items.len(), move |range, _window, _cx| {
                range
                    .map(|ix| {
                        let pkg = items[ix].clone();
                        let key = pkg.key();
                        let is_selected = key == selected;
                        let this_row = this.clone();
                        let version_line = if pkg.outdated {
                            div()
                                .flex()
                                .items_center()
                                .gap(px(4.0))
                                .text_size(theme::scaled(11.0))
                                .child(
                                    div()
                                        .text_color(p.dim)
                                        .child(display_version_label(&pkg.installed_version)),
                                )
                                .child(div().text_color(p.dim).child("→"))
                                .child(
                                    div()
                                        .text_color(p.brand)
                                        .child(display_version_label(&pkg.latest_version)),
                                )
                                .into_any_element()
                        } else {
                            div()
                                .text_size(theme::scaled(11.0))
                                .text_color(p.dim)
                                .child(display_version_label(&pkg.installed_version))
                                .into_any_element()
                        };
                        let content = div()
                            .h(px(72.0))
                            .w_full()
                            .flex()
                            .items_center()
                            .gap(px(9.0))
                            .px(px(12.0))
                            .rounded(px(10.0))
                            .when(is_selected, |d| d.bg(p.selected))
                            .when(!is_selected, |d| d.hover(|s| s.bg(p.hover)))
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .flex()
                                    .flex_col()
                                    .gap(px(3.0))
                                    .child(
                                        div()
                                            .flex()
                                            .items_center()
                                            .gap(px(8.0))
                                            .child(
                                                div()
                                                    .text_size(theme::scaled(13.0))
                                                    .font_weight(FontWeight::SEMIBOLD)
                                                    .text_color(p.text)
                                                    .overflow_hidden()
                                                    .whitespace_nowrap()
                                                    .text_ellipsis()
                                                    .child(pkg.name.clone()),
                                            )
                                            .child(kind_badge(&pkg.kind, &p))
                                            .child(installed_status_badge(&pkg, &p)),
                                    )
                                    .when(!pkg.desc.is_empty(), |d| {
                                        d.child(
                                            div()
                                                .text_size(theme::scaled(12.0))
                                                .text_color(p.muted)
                                                .overflow_hidden()
                                                .whitespace_nowrap()
                                                .text_ellipsis()
                                                .child(pkg.desc.clone()),
                                        )
                                    })
                                    .child(version_line),
                            );
                        let mut row = div()
                            .id(("installed-row", ix))
                            .h(px(76.0))
                            .w_full()
                            .flex()
                            .items_center()
                            .px(px(8.0))
                            .border_b_1()
                            .border_color(p.border_soft)
                            .cursor_pointer()
                            .child(content);
                        row = row.on_click(move |_, _window, cx| {
                            let key = key.clone();
                            this_row.update(cx, |ui, cx| {
                                ui.installed_selected = key;
                                ui.pending_uninstall.clear();
                                ui.uninstall_blocked.clear();
                                cx.notify();
                            });
                        });
                        row.into_any_element()
                    })
                    .collect::<Vec<_>>()
            })
            .track_scroll(&installed_scroll)
            .flex_1()
            .min_h_0()
            .w_full();
            column = column.child(list);
        }
        column.into_any_element()
    }

    fn render_upgrades_main(
        &self,
        this: &Entity<BrewUi>,
        _window: &mut Window,
        _cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let this = this.clone();
        let p = *p;
        let all = self.filtered_upgrades();
        let items = all.clone();
        let selected = self.upgrades_selected.clone();
        let update_index = action_button(
            this.clone(),
            "upgrades-update",
            l10n::text("更新索引", "Update Index"),
            BtnKind::Secondary,
            !self.task_phase.is_running(),
            p,
            |ui, window, cx| {
                ui.run_write(
                    window,
                    cx,
                    l10n::text("更新软件源索引", "Update Package Index").to_string(),
                    vec!["update".to_string()],
                    AfterJob::InventoryAndTaps,
                )
            },
        );
        let preview_list = all.clone();
        let preview = action_button(
            this.clone(),
            "upgrades-preview",
            l10n::text("预览升级", "Preview Upgrades"),
            BtnKind::Secondary,
            !self.task_phase.is_running() && !all.is_empty(),
            p,
            move |ui, window, cx| ui.upgrade_all(preview_list.clone(), true, window, cx),
        );
        let upgrade_list = all.clone();
        let upgrade_all = action_button(
            this.clone(),
            "upgrades-all",
            if self.upgrades_query.trim().is_empty() {
                format!("{} ({})", l10n::text("全部升级", "Upgrade All"), all.len())
            } else {
                format!(
                    "{} ({})",
                    l10n::text("升级搜索结果", "Upgrade Results"),
                    all.len()
                )
            },
            BtnKind::Primary,
            !self.task_phase.is_running() && !all.is_empty(),
            p,
            move |ui, window, cx| ui.upgrade_all(upgrade_list.clone(), false, window, cx),
        );
        let refresh = action_button(
            this.clone(),
            "upgrades-refresh",
            if self.inventory_loading {
                l10n::text("检查中…", "Checking…")
            } else {
                l10n::text("刷新", "Refresh")
            },
            BtnKind::Secondary,
            !self.inventory_loading,
            p,
            |ui, window, cx| ui.force_refresh_inventory(window, cx),
        );
        let blocks = self.bulk_upgrade_blocks();
        let mut blocks_col = div().flex().flex_col().gap(px(8.0)).w_full();
        for (index, (cmd_text, cmd_summary)) in blocks.into_iter().enumerate() {
            let block_id = format!("upgrades-bulk-command-{index}");
            let copied = self.copied_command_id.as_deref() == Some(block_id.as_str());
            blocks_col = blocks_col.child(command_block(
                this.clone(),
                &block_id,
                copied,
                cmd_text,
                &cmd_summary,
                p,
            ));
        }
        let action_left: AnyElement = if all.is_empty() {
            let (icon_data, title_text, icon_color) = if self.inventory_error.is_some() {
                (
                    icons::ALERT_TRIANGLE,
                    l10n::text("上次检查失败", "Couldn't check for upgrades"),
                    p.warning,
                )
            } else if self.outdated_count() > 0 {
                (
                    icons::ALERT_TRIANGLE,
                    l10n::text("筛选后无匹配升级", "Nothing to upgrade here"),
                    p.warning,
                )
            } else {
                (
                    icons::CHECK_CIRCLE,
                    l10n::text("所有软件包都是最新的", "Everything is up to date"),
                    p.success,
                )
            };
            div()
                .flex()
                .items_center()
                .gap(px(6.0))
                .child(icons::icon(icon_data, 15.0, icon_color))
                .child(
                    div()
                        .text_size(theme::scaled(12.5))
                        .text_color(p.muted)
                        .child(title_text),
                )
                .into_any_element()
        } else {
            div()
                .flex()
                .flex_wrap()
                .items_center()
                .gap(px(8.0))
                .child(upgrade_all)
                .child(preview)
                .into_any_element()
        };
        let bar = div()
            .flex_none()
            .w_full()
            .flex()
            .flex_col()
            .items_start()
            .gap(px(12.0))
            .p(px(16.0))
            .border_b_1()
            .border_color(p.border_soft)
            .child(page_header(
                l10n::text("可用升级", "Available Upgrades"),
                if self.inventory_error.is_some() {
                    format!(
                        "{} {} — {}",
                        self.outdated_count(),
                        l10n::text("个软件包可升级到最新版本", "packages can be upgraded"),
                        l10n::text("上次检查失败", "last check failed")
                    )
                } else {
                    format!(
                        "{} {}",
                        self.outdated_count(),
                        l10n::text("个软件包可升级到最新版本", "packages can be upgraded")
                    )
                },
                p,
            ))
            .child(blocks_col)
            .child(
                div()
                    .w_full()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(8.0))
                    .child(action_left)
                    .child(div().flex_1())
                    .child(update_index)
                    .child(refresh),
            )
            .child(segmented_control(
                this.clone(),
                "upgrades-scope",
                [
                    l10n::text("全部", "All"),
                    l10n::text("Formula", "Formulae"),
                    l10n::text("Cask", "Casks"),
                ],
                self.upgrades_scope,
                p,
                |ui, scope, cx| {
                    ui.upgrades_scope = scope;
                    ui.ensure_selection();
                    cx.notify();
                },
            ));

        let mut column = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .w_full()
            .child(bar);
        if let Some(error) = &self.inventory_error {
            column = column.child(
                div()
                    .flex_none()
                    .px(px(14.0))
                    .py(px(6.0))
                    .bg(p.warning_soft)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child(error.clone()),
            );
        }
        if self.inventory_loading && !self.inventory_loaded {
            column = column.child(skeleton_package_rows(12, 76.0, p));
        } else if items.is_empty() {
            if !self.upgrades_query.trim().is_empty() {
                column = column.child(empty_state(
                    l10n::text("没有匹配的可用升级", "No matching upgrades"),
                    l10n::text(
                        "尝试清除搜索或切换 Formula/Cask 筛选",
                        "Try clearing search or changing the scope filter",
                    ),
                    p,
                ));
            } else if self.inventory_error.is_some() {
                column = column.child(empty_state_with_icon(
                    l10n::text("可更新状态未确认", "Upgrade check failed"),
                    l10n::text(
                        "上次检查失败，请刷新或更新索引后重试。",
                        "The last check failed. Refresh or update the index to retry.",
                    ),
                    icons::ALERT_TRIANGLE,
                    p.warning,
                    p,
                ));
            } else {
                column = column.child(empty_state_with_icon(
                    l10n::text("所有软件包都是最新的", "Everything is up to date"),
                    l10n::text("可更新索引后刷新", "Update the index and refresh"),
                    icons::CHECK_CIRCLE,
                    p.success,
                    p,
                ));
            }
        } else {
            let list = uniform_list("upgrades-list", items.len(), move |range, _window, _cx| {
                range
                    .map(|ix| {
                        let pkg = items[ix].clone();
                        let key = pkg.key();
                        let is_selected = key == selected;
                        let this_row = this.clone();
                        let mut row = div()
                            .id(("upgrade-row", ix))
                            .h(px(76.0))
                            .w_full()
                            .flex()
                            .items_center()
                            .gap(px(9.0))
                            .px(px(16.0))
                            .border_b_1()
                            .border_color(p.border_soft)
                            .cursor_pointer()
                            .when(is_selected, |d| d.bg(p.selected))
                            .when(!is_selected, |d| d.hover(|s| s.bg(p.hover)))
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .flex()
                                    .flex_col()
                                    .gap(px(3.0))
                                    .child(
                                        div()
                                            .flex()
                                            .items_center()
                                            .gap(px(6.0))
                                            .child(
                                                div()
                                                    .text_size(theme::scaled(13.0))
                                                    .font_weight(FontWeight::SEMIBOLD)
                                                    .text_color(p.text)
                                                    .child(pkg.name.clone()),
                                            )
                                            .child(pill(
                                                if pkg.kind == "cask" {
                                                    "cask"
                                                } else {
                                                    "formula"
                                                },
                                                if pkg.kind == "cask" { p.info } else { p.accent },
                                                p.elevated,
                                                Some(p.border),
                                            ))
                                            .child(pill("可更新", p.warning, p.warning_soft, None)),
                                    )
                                    .child(
                                        div()
                                            .text_size(theme::scaled(11.0))
                                            .font_family("monospace")
                                            .text_color(p.muted)
                                            .child(format!(
                                                "{} → {}",
                                                if pkg.installed_version.is_empty() {
                                                    "—"
                                                } else {
                                                    &pkg.installed_version
                                                },
                                                if pkg.latest_version.is_empty() {
                                                    "—"
                                                } else {
                                                    &pkg.latest_version
                                                }
                                            )),
                                    ),
                            );
                        row = row.on_click(move |_, _window, cx| {
                            let key = key.clone();
                            this_row.update(cx, |ui, cx| {
                                ui.upgrades_selected = key;
                                ui.pending_uninstall.clear();
                                cx.notify();
                            });
                        });
                        row.into_any_element()
                    })
                    .collect::<Vec<_>>()
            })
            .flex_1()
            .min_h_0()
            .w_full();
            column = column.child(list);
        }
        column.into_any_element()
    }

    fn render_desktop_main(
        &self,
        this: &Entity<BrewUi>,
        _window: &mut Window,
        _cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let this = this.clone();
        let p = *p;
        let apps = self.filtered_desktop();
        let selected = self.desktop_selected.clone();
        let task_running = self.task_phase.is_running();
        let state_loading = self.desktop_state_loading;
        let desktop_loading = self.desktop_loading;
        let updates = self
            .desktop_apps
            .iter()
            .filter(|app| app.has_update())
            .count();
        let installed = self
            .desktop_apps
            .iter()
            .filter(|app| app.installed == Some(true))
            .count();
        let sideload_count = self
            .desktop_apps
            .iter()
            .filter(|app| app.sideload_downloadable())
            .count();
        let refresh = action_button(
            this.clone(),
            "desktop-refresh",
            if self.desktop_loading || state_loading {
                l10n::text("加载中…", "Loading…")
            } else {
                l10n::text("刷新", "Refresh")
            },
            BtnKind::Secondary,
            !self.desktop_loading && !state_loading && !task_running,
            p,
            |ui, window, cx| ui.reload_desktop_apps(window, cx),
        );
        let sync_all = action_button(
            this.clone(),
            "desktop-sync-all",
            l10n::text("同步全部", "Sync all"),
            if updates > 0 {
                BtnKind::Primary
            } else {
                BtnKind::Secondary
            },
            !self.desktop_loading && !state_loading && !task_running,
            p,
            |ui, window, cx| {
                ui.run_write(
                    window,
                    cx,
                    l10n::text("同步已安装桌面应用", "Sync installed desktop apps").to_string(),
                    vec!["ohos-app".to_string(), "sync".to_string()],
                    AfterJob::DesktopCatalogue,
                )
            },
        );
        let huawei_login = action_button(
            this.clone(),
            "desktop-huawei-login",
            l10n::text("华为账号登录", "Huawei login"),
            BtnKind::Secondary,
            !task_running,
            p,
            |ui, window, cx| {
                ui.run_write(
                    window,
                    cx,
                    l10n::text("登录华为开发者账号", "Sign in to Huawei Developer").to_string(),
                    vec![
                        "ohos-hap".to_string(),
                        "auth".to_string(),
                        "login".to_string(),
                    ],
                    AfterJob::None,
                )
            },
        );
        let update_index = action_button(
            this.clone(),
            "desktop-update-index",
            l10n::text("更新调试目录", "Update debug catalogue"),
            BtnKind::Secondary,
            !self.desktop_loading && !task_running,
            p,
            |ui, window, cx| {
                ui.run_write(
                    window,
                    cx,
                    l10n::text("更新调试 Formula 目录", "Update debug formula catalogue")
                        .to_string(),
                    vec!["update".to_string(), "--quiet".to_string()],
                    AfterJob::DesktopCatalogue,
                )
            },
        );
        let summary = if self.desktop_loading && !self.desktop_loaded {
            l10n::text("正在读取桌面应用目录…", "Loading desktop catalogue…").to_string()
        } else {
            format!(
                "{} {} · {} {} · {} {} · {} {} · {} {}{}{}",
                self.desktop_apps.len(),
                l10n::text("个应用", "apps"),
                sideload_count,
                l10n::text("侧载", "sideload"),
                installed,
                l10n::text("已安装", "installed"),
                updates,
                l10n::text("可更新", "updates"),
                apps.len(),
                l10n::text("当前显示", "shown"),
                if self.desktop_loading {
                    l10n::text(" · 正在刷新", " · refreshing")
                } else {
                    ""
                },
                if state_loading {
                    l10n::text(" · 正在查询设备", " · querying device")
                } else {
                    ""
                }
            )
        };
        let bar = div()
            .flex_none()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(12.0))
            .p(px(16.0))
            .border_b_1()
            .border_color(p.border_soft)
            .child(page_header(
                l10n::text("桌面应用", "Desktop Apps"),
                summary,
                p,
            ))
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(8.0))
                    .child(segmented_control(
                        this.clone(),
                        "desktop-scope",
                        [
                            l10n::text("全部", "All"),
                            l10n::text("待安装", "To install"),
                            l10n::text("已安装", "Installed"),
                            l10n::text("可更新", "Updates"),
                        ],
                        self.desktop_scope,
                        p,
                        |ui, scope, cx| {
                            ui.desktop_scope = scope;
                            ui.ensure_selection();
                            cx.notify();
                        },
                    ))
                    .child(div().flex_1())
                    .child(sync_all)
                    .child(huawei_login)
                    .child(update_index)
                    .child(refresh),
            )
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(8.0))
                    .child(segmented_control(
                        this.clone(),
                        "desktop-sort",
                        [
                            l10n::text("默认", "Default"),
                            l10n::text("最近更新", "Recently updated"),
                            l10n::text("最多下载", "Most downloaded"),
                            l10n::text("最新发布", "Latest release"),
                        ],
                        self.desktop_sort,
                        p,
                        |ui, sort, cx| {
                            ui.desktop_sort = sort;
                            ui.ensure_selection();
                            cx.notify();
                        },
                    ))
                    .child(segmented_control(
                        this.clone(),
                        "desktop-category",
                        [
                            l10n::text("全部分类", "All categories"),
                            l10n::text("自有应用", "First-party"),
                            l10n::text("社区移植", "Community ports"),
                            l10n::text("兼容层", "Compatibility layers"),
                        ],
                        self.desktop_category,
                        p,
                        |ui, category, cx| {
                            ui.desktop_category = category;
                            ui.ensure_selection();
                            cx.notify();
                        },
                    )),
            );
        let note = div()
            .flex_none()
            .px(px(14.0))
            .py(px(7.0))
            .border_b_1()
            .border_color(p.border_soft)
            .bg(p.panel)
            .text_size(theme::scaled(10.0))
            .text_color(p.dim)
            .child(l10n::text(
                "侧载通道从 hybrora.com/hmapp 获取目录与下载链接；调试通道通过本地 Formula 和 ohos-app 部署设备。两个通道独立操作。",
                "Sideload reads the catalogue and download links from hybrora.com/hmapp; debug deploys via local Formula and ohos-app. The two channels operate independently.",
            ));
        let mut column = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .w_full()
            .child(bar)
            .child(note);
        if !self.desktop_error.is_empty() {
            column = column.child(
                div()
                    .flex_none()
                    .px(px(14.0))
                    .py(px(6.0))
                    .bg(p.warning_soft)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child(self.desktop_error.clone()),
            );
        }
        if !self.desktop_catalogue_error.is_empty() {
            column = column.child(
                div()
                    .flex_none()
                    .px(px(14.0))
                    .py(px(6.0))
                    .bg(p.warning_soft)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child(self.desktop_catalogue_error.clone()),
            );
        }
        if self.desktop_loading && !self.desktop_loaded {
            column = column.child(skeleton_package_rows(10, 82.0, p));
        } else if apps.is_empty() {
            column = column.child(empty_state(
                if self.desktop_apps.is_empty() {
                    l10n::text("没有可发现的桌面应用", "No desktop apps found")
                } else {
                    l10n::text("没有匹配的桌面应用", "No matching desktop apps")
                },
                if self.desktop_apps.is_empty() {
                    l10n::text(
                        "检查侧载网站连接，或添加含 OHOS Formula 的 Tap 后刷新目录",
                        "Check the sideload site connection, or add a tap with OHOS formulae and refresh",
                    )
                } else {
                    l10n::text(
                        "调整搜索文字、分类或状态筛选",
                        "Adjust the search text, category or status filter",
                    )
                },
                p,
            ));
        } else {
            let list = uniform_list("desktop-list", apps.len(), move |range, _window, _cx| {
                range
                    .map(|ix| {
                        let app = apps[ix].clone();
                        let is_selected = app.id == selected;
                        let this_row = this.clone();
                        let (badge, badge_fg, badge_bg) = desktop_badge(&app, state_loading, &p);
                        let summary = desktop_version_summary(&app, state_loading);
                        let action = app.primary_action();
                        let sideload_primary = app.sideload_downloadable();
                        let sideload_action = app.sideload.as_ref().and_then(|sideload| {
                            if !sideload.available {
                                return None;
                            }
                            if !sideload.download_url.is_empty() {
                                let label = if sideload.download_url.ends_with(".app") {
                                    l10n::text("下载 .app", "Download .app")
                                } else {
                                    l10n::text("下载安装包", "Download package")
                                };
                                let source =
                                    if sideload.download_url.starts_with("https://github.com/") {
                                        "github"
                                    } else {
                                        "atomgit"
                                    };
                                Some((
                                    SharedString::from(format!("desktop-sideload-download-{ix}")),
                                    SharedString::from(label),
                                    sideload.download_url.clone(),
                                    Some(source),
                                ))
                            } else if !sideload.detail_url.is_empty() {
                                Some((
                                    SharedString::from(format!("desktop-sideload-detail-{ix}")),
                                    SharedString::from(l10n::text("查看详情", "Details")),
                                    sideload.detail_url.clone(),
                                    None,
                                ))
                            } else {
                                None
                            }
                        });
                        let mut row = div()
                            .id(("desktop-row", ix))
                            .h(px(82.0))
                            .w_full()
                            .flex()
                            .items_center()
                            .gap(px(9.0))
                            .px(px(12.0))
                            .border_b_1()
                            .border_color(p.border_soft)
                            .cursor_pointer()
                            .when(is_selected, |d| d.bg(p.selected))
                            .when(!is_selected, |d| d.hover(|s| s.bg(p.hover)))
                            .child(glyph(&app.name, "formula", p))
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .flex()
                                    .flex_col()
                                    .gap(px(2.0))
                                    .child(
                                        div()
                                            .flex()
                                            .items_center()
                                            .gap(px(6.0))
                                            .child(
                                                div()
                                                    .text_size(theme::scaled(13.0))
                                                    .font_weight(FontWeight::SEMIBOLD)
                                                    .text_color(p.text)
                                                    .overflow_hidden()
                                                    .whitespace_nowrap()
                                                    .text_ellipsis()
                                                    .child(app.name.clone()),
                                            )
                                            .child(pill(badge, badge_fg, badge_bg, None))
                                            .child(desktop_channel_pills(&app, &p))
                                            .when(app.formula_deprecated, |d| {
                                                d.child(pill(
                                                    l10n::text("已弃用", "Deprecated"),
                                                    p.error,
                                                    p.error_soft,
                                                    None,
                                                ))
                                            }),
                                    )
                                    .child(
                                        div()
                                            .text_size(theme::scaled(11.0))
                                            .text_color(p.muted)
                                            .overflow_hidden()
                                            .whitespace_nowrap()
                                            .text_ellipsis()
                                            .child(if app.desc.is_empty() {
                                                app.id.clone()
                                            } else {
                                                app.desc.clone()
                                            }),
                                    )
                                    .child(
                                        div()
                                            .text_size(theme::scaled(10.0))
                                            .font_family("monospace")
                                            .text_color(p.dim)
                                            .overflow_hidden()
                                            .whitespace_nowrap()
                                            .text_ellipsis()
                                            .child(summary),
                                    ),
                            );
                        if let Some((id, label, url, download_source)) = sideload_action {
                            let app_id = app.id.clone();
                            row = row.child(action_button(
                                this_row.clone(),
                                id,
                                label,
                                BtnKind::Primary,
                                !task_running && !desktop_loading,
                                p,
                                move |ui, _window, cx| {
                                    if let Some(source) = download_source {
                                        ui.open_sideload_download(&app_id, &url, source, cx);
                                    } else {
                                        cx.open_url(&url);
                                    }
                                },
                            ));
                        }
                        if let Some(action) = action {
                            let app_for_action = app.clone();
                            let kind = if sideload_primary {
                                BtnKind::Secondary
                            } else {
                                match action {
                                    DesktopPrimaryAction::Start
                                    | DesktopPrimaryAction::UpdateFormula => BtnKind::Secondary,
                                    _ => BtnKind::Primary,
                                }
                            };
                            row = row.child(action_button(
                                this_row.clone(),
                                SharedString::from(format!("desktop-primary-{ix}")),
                                desktop_primary_label(action),
                                kind,
                                !task_running && !state_loading && !desktop_loading,
                                p,
                                move |ui, window, cx| {
                                    ui.run_desktop_primary(app_for_action.clone(), window, cx)
                                },
                            ));
                        }
                        let id = app.id.clone();
                        let this_click = this_row.clone();
                        row.on_click(move |_, _window, cx| {
                            let id = id.clone();
                            this_click.update(cx, |ui, cx| {
                                ui.desktop_selected = id;
                                ui.pending_desktop_uninstall.clear();
                                cx.notify();
                            });
                        })
                        .into_any_element()
                    })
                    .collect::<Vec<_>>()
            })
            .flex_1()
            .min_h_0()
            .w_full();
            column = column.child(list);
        }
        column.into_any_element()
    }

    fn render_discover_main(
        &self,
        this: &Entity<BrewUi>,
        _window: &mut Window,
        _cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let this = this.clone();
        let p = *p;
        let items = self.filtered_discover();
        let selected = self.discover_selected.clone();
        let installed_packages = self.packages.clone();
        let refresh = action_button(
            this.clone(),
            "discover-refresh",
            if self.discover_loading {
                l10n::text("加载中…", "Loading…")
            } else {
                l10n::text("刷新", "Refresh")
            },
            BtnKind::Secondary,
            !self.discover_loading,
            p,
            |ui, window, cx| ui.refresh_discover(true, window, cx),
        );
        let searching = !self.discover_applied_query.trim().is_empty();
        let heading = if !searching {
            l10n::text("热门", "Trending")
        } else if items.is_empty() {
            l10n::text("没有匹配", "No matches")
        } else {
            l10n::text("搜索结果", "Results")
        };
        let subtitle = if searching {
            let query = self.discover_applied_query.trim();
            if l10n::text("zh", "") == "zh" {
                if items.is_empty() {
                    format!("未找到 “{query}”")
                } else {
                    format!("{} 个软件包匹配 “{query}”", items.len())
                }
            } else if items.is_empty() {
                format!("Nothing found for “{query}”")
            } else if items.len() == 1 {
                format!("1 package matches “{query}”")
            } else {
                format!("{} packages match “{query}”", items.len())
            }
        } else {
            l10n::text(
                "近 30 天安装量最高的软件包",
                "Most-installed packages in the last 30 days",
            )
            .to_string()
        };
        let scope = match self.discover_kind.as_str() {
            "formula" => 1,
            "cask" => 2,
            _ => 0,
        };
        let bar = div()
            .flex_none()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(12.0))
            .p(px(16.0))
            .border_b_1()
            .border_color(p.border_soft)
            .child(page_header(heading, subtitle, p))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.0))
                    .child(segmented_control(
                        this.clone(),
                        "discover-scope",
                        [
                            l10n::text("全部", "All"),
                            l10n::text("Formula", "Formulae"),
                            l10n::text("Cask", "Casks"),
                        ],
                        scope,
                        p,
                        |ui, scope, cx| {
                            ui.switch_discover_kind(
                                match scope {
                                    1 => "formula",
                                    2 => "cask",
                                    _ => "all",
                                },
                                cx,
                            );
                        },
                    ))
                    .child(div().flex_1())
                    .child(refresh),
            );
        let mut column = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .w_full()
            .child(bar);
        if !self.discover_error.is_empty() {
            column = column.child(
                div()
                    .flex_none()
                    .px(px(14.0))
                    .py(px(6.0))
                    .bg(p.warning_soft)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child(self.discover_error.clone()),
            );
        }
        if self.discover_loading && !self.discover_loaded {
            column = column.child(skeleton_package_rows(12, 80.0, p));
        } else if items.is_empty() {
            column = column.child(empty_state(
                if self.discover_applied_query.trim().is_empty() {
                    l10n::text("目录为空", "The catalogue is empty")
                } else {
                    l10n::text("没有匹配的软件包", "No matching packages")
                },
                l10n::text("点击刷新重新拉取目录", "Refresh to reload the catalogue"),
                p,
            ));
        } else {
            let list = uniform_list("discover-list", items.len(), move |range, _window, _cx| {
                range
                    .map(|ix| {
                        let pkg = items[ix].clone();
                        let is_selected = pkg.id == selected;
                        let this_row = this.clone();
                        let id = pkg.id.clone();
                        let is_installed = installed_packages.iter().any(|installed| {
                            installed.kind == pkg.kind
                                && (installed.name == pkg.name
                                    || installed.full_name == pkg.full_name)
                        });
                        let metadata = if pkg.installs_30d > 0 && !searching {
                            let count = links::format_count(pkg.installs_30d);
                            if l10n::text("zh", "") == "zh" {
                                format!("v{} · 近 30 天 {count} 次安装", pkg.version)
                            } else {
                                format!("v{} · {count} installs (30d)", pkg.version)
                            }
                        } else {
                            format!("v{}", pkg.version)
                        };
                        let content = div()
                            .h(px(72.0))
                            .w_full()
                            .flex()
                            .items_center()
                            .gap(px(9.0))
                            .px(px(12.0))
                            .rounded(px(10.0))
                            .when(is_selected, |d| d.bg(p.selected))
                            .when(!is_selected, |d| d.hover(|s| s.bg(p.hover)))
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .flex()
                                    .flex_col()
                                    .gap(px(3.0))
                                    .child(
                                        div()
                                            .flex()
                                            .items_center()
                                            .gap(px(8.0))
                                            .child(
                                                div()
                                                    .text_size(theme::scaled(13.0))
                                                    .font_weight(FontWeight::SEMIBOLD)
                                                    .text_color(p.text)
                                                    .overflow_hidden()
                                                    .whitespace_nowrap()
                                                    .text_ellipsis()
                                                    .child(pkg.display_name.clone()),
                                            )
                                            .child(kind_badge(&pkg.kind, &p))
                                            .when(is_installed, |d| d.child(installed_badge(&p))),
                                    )
                                    .when(!pkg.desc.is_empty(), |d| {
                                        d.child(
                                            div()
                                                .text_size(theme::scaled(12.0))
                                                .text_color(p.muted)
                                                .overflow_hidden()
                                                .whitespace_nowrap()
                                                .text_ellipsis()
                                                .child(pkg.desc.clone()),
                                        )
                                    })
                                    .child(
                                        div()
                                            .text_size(theme::scaled(11.0))
                                            .text_color(p.dim)
                                            .child(metadata),
                                    ),
                            );
                        let row = div()
                            .id(("discover-row", ix))
                            .h(px(76.0))
                            .w_full()
                            .flex()
                            .items_center()
                            .px(px(8.0))
                            .border_b_1()
                            .border_color(p.border_soft)
                            .cursor_pointer()
                            .child(content);
                        let this_click = this_row.clone();
                        row.on_click(move |_, _window, cx| {
                            let id = id.clone();
                            this_click.update(cx, |ui, cx| {
                                ui.discover_selected = id;
                                cx.notify();
                            });
                        })
                        .into_any_element()
                    })
                    .collect::<Vec<_>>()
            })
            .flex_1()
            .min_h_0()
            .w_full();
            column = column.child(list);
        }
        column.into_any_element()
    }

    fn render_services_main(
        &self,
        this: &Entity<BrewUi>,
        _window: &mut Window,
        _cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let this = this.clone();
        let p = *p;
        let items = self.filtered_services();
        let selected = self.services_selected.clone();
        let running_count = self
            .services
            .iter()
            .filter(|s| s.status == "started")
            .count();
        let bar = div()
            .flex_none()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(12.0))
            .p(px(16.0))
            .border_b_1()
            .border_color(p.border_soft)
            .child(page_header(
                l10n::text("服务", "Services"),
                format!(
                    "{} {}",
                    running_count,
                    l10n::text("个服务正在运行", "services running")
                ),
                p,
            ))
            .child(command_block(
                this.clone(),
                "services-command",
                self.copied_command_id.as_deref() == Some("services-command"),
                "brew services info --all --json".to_string(),
                l10n::text(
                    "读取当前用户的 Homebrew 服务",
                    "Read Homebrew services for the current user",
                ),
                p,
            ))
            .child(segmented_control(
                this.clone(),
                "services-scope",
                [
                    l10n::text("全部", "All"),
                    l10n::text("运行中", "Running"),
                    l10n::text("已停止", "Stopped"),
                ],
                self.services_filter,
                p,
                |ui, scope, cx| {
                    ui.services_filter = scope;
                    ui.services_selected.clear();
                    cx.notify();
                },
            ))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.0))
                    .child(action_button(
                        this.clone(),
                        "services-cleanup",
                        l10n::text("清理失效服务", "Clean Up Services"),
                        BtnKind::Secondary,
                        !self.task_phase.is_running(),
                        p,
                        |ui, window, cx| {
                            ui.services_action_error.clear();
                            ui.run_write(
                                window,
                                cx,
                                l10n::text("清理失效服务", "Clean Up Services").to_string(),
                                vec!["brew-services".to_string(), "cleanup".to_string()],
                                AfterJob::Services,
                            )
                        },
                    ))
                    .child(div().flex_1())
                    .child(action_button(
                        this.clone(),
                        "services-refresh",
                        if self.services_loading {
                            l10n::text("刷新中…", "Refreshing…")
                        } else {
                            l10n::text("刷新", "Refresh")
                        },
                        BtnKind::Secondary,
                        !self.services_loading,
                        p,
                        |ui, window, cx| ui.refresh_services(window, cx),
                    )),
            );
        let mut column = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .w_full()
            .child(bar);
        if !self.services_error.is_empty() {
            column = column.child(
                div()
                    .flex_none()
                    .px(px(14.0))
                    .py(px(6.0))
                    .bg(p.warning_soft)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child(self.services_error.clone()),
            );
        }
        if self.services_loading && !self.services_loaded {
            column = column.child(skeleton_plain_rows(10, 52.0, p));
        } else if items.is_empty() {
            column = column.child(empty_state("没有可显示的服务", "此筛选下没有服务", p));
        } else {
            let list = uniform_list("services-list", items.len(), move |range, _window, _cx| {
                range
                    .map(|ix| {
                        let service = items[ix].clone();
                        let name = service.name.clone();
                        let is_selected = service.name == selected;
                        let this_row = this.clone();
                        let status_color = match service.status.as_str() {
                            "started" => p.success,
                            "error" => p.error,
                            _ => p.dim,
                        };
                        let name_click = name.clone();
                        div()
                            .id(("service-row", ix))
                            .h(px(52.0))
                            .w_full()
                            .flex()
                            .items_center()
                            .gap(px(9.0))
                            .px(px(12.0))
                            .border_b_1()
                            .border_color(p.border_soft)
                            .cursor_pointer()
                            .when(is_selected, |d| d.bg(p.selected))
                            .when(!is_selected, |d| d.hover(|s| s.bg(p.hover)))
                            .child(div().w(px(6.0)).h(px(6.0)).rounded_full().bg(status_color))
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .flex()
                                    .flex_col()
                                    .gap(px(1.0))
                                    .child(
                                        div()
                                            .text_size(theme::scaled(13.0))
                                            .font_weight(FontWeight::SEMIBOLD)
                                            .text_color(p.text)
                                            .child(service.name.clone()),
                                    )
                                    .child(
                                        div()
                                            .text_size(theme::scaled(10.0))
                                            .font_family("monospace")
                                            .text_color(p.muted)
                                            .child(if service.pid > 0 {
                                                format!(
                                                    "{} · PID {}",
                                                    status_text(&service.status),
                                                    service.pid
                                                )
                                            } else {
                                                status_text(&service.status).to_string()
                                            }),
                                    ),
                            )
                            .child(
                                div()
                                    .text_size(theme::scaled(10.0))
                                    .text_color(p.dim)
                                    .child("›"),
                            )
                            .on_click(move |_, window, cx| {
                                let name = name_click.clone();
                                this_row.update(cx, |ui, cx| {
                                    if ui.services_selected != name {
                                        ui.services_selected = name.clone();
                                        ui.service_info = None;
                                        ui.service_log = None;
                                    }
                                    ui.load_service_details(&name, window, cx);
                                    cx.notify();
                                });
                            })
                            .into_any_element()
                    })
                    .collect::<Vec<_>>()
            })
            .flex_1()
            .min_h_0()
            .w_full();
            column = column.child(list);
        }
        column.into_any_element()
    }

    fn render_doctor_main(
        &self,
        this: &Entity<BrewUi>,
        _window: &mut Window,
        _cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let this = this.clone();
        let p = *p;
        let raw = self.doctor_raw.clone();
        let raw_copy = raw.clone();
        let loaded = self.doctor_loaded;
        let valid = self.doctor.is_some();
        let findings = self
            .doctor
            .as_ref()
            .map(|d| d.findings.clone())
            .unwrap_or_default();
        let selected = self.doctor_selected;
        let subtitle = if self.doctor_loading && loaded {
            l10n::text(
                "正在重新检查 Harmonybrew 环境…",
                "Re-checking the Harmonybrew environment…",
            )
            .to_string()
        } else if loaded {
            if valid {
                format!(
                    "{} {}",
                    findings.len(),
                    l10n::text("项诊断发现", "diagnostic findings")
                )
            } else {
                l10n::text("诊断输出不可用", "Diagnostic output unavailable").to_string()
            }
        } else {
            l10n::text("正在检查 Harmonybrew 环境…", "Checking Harmonybrew…").to_string()
        };
        let bar = div()
            .flex_none()
            .w_full()
            .flex()
            .items_center()
            .gap(px(12.0))
            .p(px(16.0))
            .border_b_1()
            .border_color(p.border_soft)
            .child(page_header(l10n::text("诊断", "Doctor"), subtitle, p))
            .child(div().flex_1())
            .child(action_button(
                this.clone(),
                "doctor-copy",
                l10n::text("复制输出", "Copy Output"),
                BtnKind::Secondary,
                loaded && !raw.is_empty(),
                p,
                move |ui, _window, cx| ui.copy_text(raw_copy.clone(), cx),
            ))
            .child(action_button(
                this.clone(),
                "doctor-run",
                if self.doctor_loading {
                    l10n::text("检查中…", "Checking…")
                } else {
                    l10n::text(l10n::text("重新运行", "Run Again"), "Run Again")
                },
                BtnKind::Secondary,
                !self.doctor_loading && !self.task_phase.is_running(),
                p,
                |ui, window, cx| ui.refresh_doctor(window, cx),
            ));
        let mut column = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .w_full()
            .child(bar);
        if !self.doctor_error.is_empty() && valid {
            column = column.child(
                div()
                    .flex_none()
                    .px(px(14.0))
                    .py(px(6.0))
                    .bg(p.warning_soft)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child(self.doctor_error.clone()),
            );
        }
        if !loaded {
            column = column.child(skeleton_plain_rows(9, 60.0, p));
        } else if !valid {
            column = column.child(
                div()
                    .id("doctor-raw")
                    .flex_1()
                    .min_h_0()
                    .overflow_y_scroll()
                    .p(px(14.0))
                    .font_family("monospace")
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child(if raw.trim().is_empty() {
                        self.doctor_error.clone()
                    } else {
                        raw.clone()
                    }),
            );
        } else if findings.is_empty() {
            column = column.child(empty_state_with_icon(
                l10n::text(
                    "系统已就绪，可以使用 Harmonybrew",
                    "Your system is ready to brew",
                ),
                l10n::text(
                    "brew doctor 未发现任何问题。",
                    "brew doctor found no issues.",
                ),
                icons::CHECK_CIRCLE,
                p.success,
                p,
            ));
        } else {
            let list = uniform_list("doctor-list", findings.len(), move |range, _window, _cx| {
                range
                    .map(|ix| {
                        let finding = findings[ix].clone();
                        let is_selected = ix == selected;
                        let this_row = this.clone();
                        let (tier_fg, tier_bg, tier) = tier_colors(finding.tier, p);
                        let first_line =
                            finding.text.trim().lines().next().unwrap_or("").to_string();
                        div()
                            .id(("doctor-row", ix))
                            .h(px(60.0))
                            .w_full()
                            .flex()
                            .flex_col()
                            .justify_center()
                            .gap(px(3.0))
                            .px(px(12.0))
                            .border_b_1()
                            .border_color(p.border_soft)
                            .cursor_pointer()
                            .when(is_selected, |d| d.bg(p.selected))
                            .when(!is_selected, |d| d.hover(|s| s.bg(p.hover)))
                            .child(
                                div()
                                    .flex()
                                    .items_center()
                                    .gap(px(6.0))
                                    .child(pill(tier, tier_fg, tier_bg, None))
                                    .when(!finding.affects.is_empty(), |d| {
                                        d.child(
                                            div()
                                                .text_size(theme::scaled(10.0))
                                                .font_family("monospace")
                                                .text_color(p.dim)
                                                .child(finding.affects.join(", ")),
                                        )
                                    }),
                            )
                            .child(
                                div()
                                    .text_size(theme::scaled(11.0))
                                    .text_color(p.text)
                                    .overflow_hidden()
                                    .whitespace_nowrap()
                                    .text_ellipsis()
                                    .child(first_line),
                            )
                            .on_click(move |_, _window, cx| {
                                this_row.update(cx, |ui, cx| {
                                    ui.doctor_selected = ix;
                                    cx.notify();
                                });
                            })
                            .into_any_element()
                    })
                    .collect::<Vec<_>>()
            })
            .flex_1()
            .min_h_0()
            .w_full();
            column = column.child(list);
        }
        column.into_any_element()
    }

    fn render_config_main(
        &self,
        this: &Entity<BrewUi>,
        window: &mut Window,
        cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let p = *p;
        let this = this.clone();
        let mut scroll = div()
            .id("config-scroll")
            .flex_1()
            .min_h_0()
            .w_full()
            .overflow_y_scroll();

        let mut content = div().flex().flex_col().gap(px(12.0)).p(px(16.0)).w_full();

        // Host banner
        let host_text = if self.host_connected {
            l10n::text(
                "BrewUI 正在通过本机执行端（127.0.0.1:19877）运行 Harmonybrew。",
                "BrewUI is managing Harmonybrew through the local host (127.0.0.1:19877).",
            )
        } else {
            l10n::text(
                "无法连接本机执行端，请检查宿主进程。",
                "Cannot connect to the local host. Check the host process.",
            )
        };
        content = content.child(
            div()
                .w_full()
                .flex()
                .items_center()
                .gap(px(7.0))
                .px(px(10.0))
                .py(px(7.0))
                .rounded(px(9.0))
                .bg(if self.host_connected {
                    p.accent_soft
                } else {
                    p.warning_soft
                })
                .child(
                    div()
                        .w(px(6.0))
                        .h(px(6.0))
                        .rounded_full()
                        .bg(if self.host_connected {
                            p.accent
                        } else {
                            p.warning
                        }),
                )
                .child(
                    div()
                        .text_size(theme::scaled(11.0))
                        .text_color(if self.host_connected { p.muted } else { p.text })
                        .child(host_text),
                ),
        );

        // Appearance
        let mut appearance = section_card(l10n::text("外观主题", "Appearance"), p);
        let field_label = |text: &'static str| {
            div()
                .w(px(92.0))
                .flex_none()
                .whitespace_nowrap()
                .text_align(TextAlign::Right)
                .text_size(theme::scaled(12.0))
                .text_color(p.text)
                .child(text)
        };
        let mut language_row = div()
            .flex()
            .items_center()
            .gap(px(8.0))
            .child(field_label(l10n::text("语言", "Language")));
        for preference in [
            crate::app::LanguagePreference::System,
            crate::app::LanguagePreference::Chinese,
            crate::app::LanguagePreference::English,
        ] {
            let active = l10n::preference() == preference;
            language_row = language_row.child(action_button(
                this.clone(),
                SharedString::from(format!("language-{}", preference.as_str())),
                preference.label(),
                if active {
                    BtnKind::Primary
                } else {
                    BtnKind::Secondary
                },
                true,
                p,
                move |ui, _window, cx| ui.set_language(preference, cx),
            ));
        }
        let mut theme_row = div()
            .flex()
            .items_center()
            .gap(px(8.0))
            .child(field_label(l10n::text("主题", "Theme")));
        for mode in [
            crate::app::ThemeMode::System,
            crate::app::ThemeMode::Light,
            crate::app::ThemeMode::Dark,
        ] {
            let active = self.theme_mode == mode;
            theme_row = theme_row.child(action_button(
                this.clone(),
                SharedString::from(format!("theme-{}", mode.label())),
                mode.label(),
                if active {
                    BtnKind::Primary
                } else {
                    BtnKind::Secondary
                },
                true,
                p,
                move |ui, _window, cx| ui.change_theme(mode, cx),
            ));
        }
        appearance = appearance.child(language_row).child(theme_row);
        let font_row = div()
            .flex()
            .flex_wrap()
            .items_center()
            .gap(px(8.0))
            .child(
                div()
                    .w(px(92.0))
                    .flex_none()
                    .whitespace_nowrap()
                    .text_align(TextAlign::Right)
                    .text_size(theme::scaled(12.0))
                    .text_color(p.text)
                    .child(l10n::text("界面字体", "Interface Font")),
            )
            .child(action_button(
                this.clone(),
                "font-decrease",
                "−",
                BtnKind::Secondary,
                self.font_scale > 0.81,
                p,
                |ui, _window, cx| {
                    let scale = ui.font_scale;
                    ui.set_font_scale(scale - 0.1, cx);
                },
            ))
            .child(
                div()
                    .w(px(52.0))
                    .text_align(TextAlign::Center)
                    .text_size(theme::scaled(12.0))
                    .font_family("monospace")
                    .text_color(p.muted)
                    .child(format!("{:.0}%", self.font_scale * 100.0)),
            )
            .child(action_button(
                this.clone(),
                "font-increase",
                "+",
                BtnKind::Secondary,
                self.font_scale < 1.49,
                p,
                |ui, _window, cx| {
                    let scale = ui.font_scale;
                    ui.set_font_scale(scale + 0.1, cx);
                },
            ))
            .child(action_button(
                this.clone(),
                "font-reset",
                l10n::text("重置", "Reset"),
                BtnKind::Ghost,
                (self.font_scale - 1.0).abs() > 0.01,
                p,
                |ui, _window, cx| ui.set_font_scale(1.0, cx),
            ))
            .child(
                div()
                    .text_size(theme::scaled(10.0))
                    .text_color(p.dim)
                    .child(l10n::text(
                        "快捷键：Ctrl + = / - / 0",
                        "Shortcuts: Ctrl + = / - / 0",
                    )),
            );
        let console_preferences = div()
            .flex()
            .flex_wrap()
            .items_center()
            .gap(px(8.0))
            .child(action_button(
                this.clone(),
                "console-color",
                if self.console_color {
                    l10n::text("控制台 ANSI 配色：开启", "Console ANSI colors: On")
                } else {
                    l10n::text("控制台 ANSI 配色：关闭", "Console ANSI colors: Off")
                },
                if self.console_color {
                    BtnKind::Primary
                } else {
                    BtnKind::Secondary
                },
                true,
                p,
                |ui, _window, cx| ui.toggle_console_color(cx),
            ))
            .child(action_button(
                this.clone(),
                "console-auto-expand",
                if self.console_auto_expand {
                    l10n::text(
                        "任务开始时自动展开控制台：开启",
                        "Auto-show console on task start: On",
                    )
                } else {
                    l10n::text(
                        "任务开始时自动展开控制台：关闭",
                        "Auto-show console on task start: Off",
                    )
                },
                if self.console_auto_expand {
                    BtnKind::Primary
                } else {
                    BtnKind::Secondary
                },
                true,
                p,
                |ui, _window, cx| ui.toggle_console_auto_expand(cx),
            ))
            .child(
                div()
                    .text_size(theme::scaled(10.0))
                    .text_color(p.dim)
                    .child(l10n::text(
                        "Ctrl+` 随时展开或收起；手动收起后不会被当前任务再次打开",
                        "Ctrl+` toggles the console; a manually hidden console stays closed for the current task",
                    )),
            );
        appearance = appearance.child(font_row).child(console_preferences);
        if self.config_section == 2 {
            content = content.child(appearance);
        }

        // Taps
        let mut taps = section_card(l10n::text("Tap 软件源管理", "Tap Sources"), p);
        taps = taps.child(
            div()
                .text_size(theme::scaled(11.0))
                .text_color(p.muted)
                .child(l10n::text(
                    "管理已订阅的第三方 Homebrew Tap 仓库。",
                    "Manage subscribed third-party Homebrew tap repositories.",
                )),
        );
        let tap_input = input_field(
            cx,
            window,
            InputTarget::Tap,
            &self.tap_input,
            self.input_edit(InputTarget::Tap),
            l10n::text(
                "添加 Tap（例如 user/repo）",
                "Add Tap (for example user/repo)",
            ),
            p,
            &self.tap_focus,
            None,
        );
        let tap_valid = valid_tap(self.tap_input.trim()) && !self.task_phase.is_running();
        taps = taps.child(
            div()
                .flex()
                .items_center()
                .gap(px(8.0))
                .child(div().flex_1().min_w_0().child(tap_input))
                .child(action_button(
                    this.clone(),
                    "tap-add",
                    l10n::text("添加 Tap", "Add Tap"),
                    BtnKind::Primary,
                    tap_valid,
                    p,
                    |ui, window, cx| {
                        let tap = ui.tap_input.trim().to_string();
                        ui.tap_input.clear();
                        ui.run_write(
                            window,
                            cx,
                            format!("添加 Tap {tap}"),
                            vec!["tap".to_string(), tap],
                            AfterJob::ConfigTaps,
                        );
                    },
                )),
        );
        if self.taps_loading && !self.taps_loaded {
            taps = taps.child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(6.0))
                    .child(crate::render::skeleton_bar(84.0, 22.0, p))
                    .child(crate::render::skeleton_bar(112.0, 22.0, p))
                    .child(crate::render::skeleton_bar(72.0, 22.0, p))
                    .child(crate::render::skeleton_bar(96.0, 22.0, p)),
            );
        } else if self.taps_loaded && !self.taps.is_empty() {
            let mut chips = div().flex().flex_wrap().gap(px(6.0));
            for tap in &self.taps {
                let name = tap.clone();
                let removable = tap != "homebrew/core" && tap != "harmonybrew/core";
                let mut chip = div()
                    .flex()
                    .items_center()
                    .gap(px(5.0))
                    .px(px(7.0))
                    .h(px(22.0))
                    .rounded(px(9.0))
                    .bg(p.panel_alt)
                    .border_1()
                    .border_color(p.border_soft)
                    .text_size(theme::scaled(10.0))
                    .font_family("monospace")
                    .text_color(p.text)
                    .child(name.clone());
                if removable {
                    chip = chip.child(action_button(
                        this.clone(),
                        SharedString::from(format!("tap-remove-{name}")),
                        "×",
                        BtnKind::Ghost,
                        !self.task_phase.is_running(),
                        p,
                        move |ui, window, cx| {
                            ui.run_write(
                                window,
                                cx,
                                format!("移除 Tap {name}"),
                                vec!["untap".to_string(), name.clone()],
                                AfterJob::ConfigTaps,
                            );
                        },
                    ));
                }
                chips = chips.child(chip);
            }
            taps = taps.child(chips);
        }
        if self.config_section == 1 {
            content = content.child(taps);
        }

        // Trust
        let mut trust = section_card(l10n::text("Tap 信任", "Tap Trust"), p);
        trust = trust.child(
            div()
                .text_size(theme::scaled(11.0))
                .text_color(p.muted)
                .child(l10n::text(
                    "配置本机执行端的信任规则，可指定整个 tap 或单个 formula。",
                    "Configure host trust rules for an entire tap or a single formula.",
                )),
        );
        let trust_input = input_field(
            cx,
            window,
            InputTarget::Trust,
            &self.trust_input,
            self.input_edit(InputTarget::Trust),
            l10n::text("用户/tap[/formula]", "user/tap[/formula]"),
            p,
            &self.trust_focus,
            None,
        );
        let trust_valid = valid_trust(self.trust_input.trim()) && !self.task_phase.is_running();
        trust = trust.child(
            div()
                .flex()
                .items_center()
                .gap(px(8.0))
                .child(div().flex_1().min_w_0().child(trust_input))
                .child(action_button(
                    this.clone(),
                    "trust-add",
                    l10n::text("信任", "Trust"),
                    BtnKind::Primary,
                    trust_valid,
                    p,
                    |ui, window, cx| ui.trust_change(true, window, cx),
                ))
                .child(action_button(
                    this.clone(),
                    "trust-remove",
                    l10n::text("撤销信任", "Untrust"),
                    BtnKind::Secondary,
                    trust_valid,
                    p,
                    |ui, window, cx| ui.trust_change(false, window, cx),
                )),
        );
        trust = trust.child(
            div()
                .flex()
                .flex_wrap()
                .items_center()
                .gap(px(6.0))
                .child(
                    div()
                        .text_size(theme::scaled(10.5))
                        .text_color(p.muted)
                        .child(l10n::text(
                            "已添加的 Tap：点击填入",
                            "Added taps (click to fill):",
                        )),
                )
                .children(self.taps.iter().map(|tap| {
                    let tap_value = tap.clone();
                    let label = tap.clone();
                    action_button(
                        this.clone(),
                        SharedString::from(format!("trust-quick-{label}")),
                        label,
                        BtnKind::Ghost,
                        true,
                        p,
                        move |ui, _window, cx| ui.set_trust_target(&tap_value, cx),
                    )
                })),
        );
        if self.config_section == 1 {
            content = content.child(trust);
        }

        // brew.env
        let mut env_card = section_card(
            l10n::text("环境变量（brew.env）", "Environment (brew.env)"),
            p,
        );
        env_card = env_card.child(
            div()
                .flex()
                .items_center()
                .justify_between()
                .gap(px(8.0))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .text_size(theme::scaled(10.0))
                        .font_family("monospace")
                        .text_color(p.dim)
                        .child(if self.brew_env_path.is_empty() {
                            l10n::text("应用私有配置目录", "App-private configuration directory")
                                .to_string()
                        } else {
                            self.brew_env_path.clone()
                        }),
                )
                .child(action_button(
                    this.clone(),
                    "brew-env-save",
                    if self.brew_env_saving {
                        l10n::text("保存中…", "Saving…")
                    } else {
                        l10n::text("保存 brew.env", "Save brew.env")
                    },
                    BtnKind::Primary,
                    !self.brew_env_saving,
                    p,
                    |ui, window, cx| ui.save_brew_env(window, cx),
                )),
        );
        env_card = env_card.child(textarea_field(
            cx,
            window,
            &self.brew_env_content,
            self.input_edit(InputTarget::BrewEnv),
            "# 例如：\nHOMEBREW_NO_AUTO_UPDATE=1\nHOMEBREW_CURL_RETRIES=3",
            p,
            &self.env_focus,
        ));
        if !self.brew_env_status.is_empty() {
            env_card = env_card.child(
                div()
                    .text_size(theme::scaled(10.0))
                    .text_color(if self.brew_env_status.starts_with("已保存") {
                        p.accent
                    } else {
                        p.error
                    })
                    .child(self.brew_env_status.clone()),
            );
        }
        let env_note = div()
            .w_full()
            .flex()
            .items_start()
            .gap(px(8.0))
            .p(px(10.0))
            .rounded(px(8.0))
            .bg(p.info_soft)
            .child(icons::icon(icons::INFO, 15.0, p.info))
            .child(
                div()
                    .flex_1()
                    .text_size(theme::scaled(11.0))
                    .line_height(theme::scaled(16.0))
                    .text_color(p.text)
                    .child(if self.brew_env_path.is_empty() {
                        l10n::text(
                            "Homebrew 从 brew.env 读取环境变量，而不是 Shell 配置文件。",
                            "Homebrew reads settings from brew.env, not shell profiles.",
                        )
                        .to_string()
                    } else {
                        format!(
                            "{} {}",
                            l10n::text(
                                "Homebrew 从 brew.env 读取变量（不读取 Shell 导出值）：",
                                "Homebrew reads brew.env (not shell exports):"
                            ),
                            self.brew_env_path
                        )
                    }),
            );

        // Cleanup opens the dry-run confirmation sheet rather than running directly.
        let cleanup_entry = section_card(l10n::text("磁盘与缓存清理", "Disk and Cache Cleanup"), p)
            .child(
                div()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.muted)
                    .child(l10n::text(
                        "清理会先运行 dry-run 列出将删除的文件，确认后才会执行。",
                        "Cleanup previews the files with a dry run before deleting anything.",
                    )),
            )
            .child(action_button(
                this.clone(),
                "cleanup-open-sheet",
                l10n::text("预览并清理…", "Preview Clean Up…"),
                BtnKind::Secondary,
                true,
                p,
                |ui, window, cx| ui.open_cleanup_sheet(window, cx),
            ));

        if self.config_section == 0 {
            let top_actions = div()
                .w_full()
                .flex()
                .justify_end()
                .items_center()
                .gap(px(8.0))
                .child(action_button(
                    this.clone(),
                    "config-copy-top",
                    l10n::text("复制报告", "Copy report"),
                    BtnKind::Secondary,
                    !self.config.is_empty(),
                    p,
                    move |ui, _window, cx| {
                        let text = ui.report_text();
                        ui.copy_text(text, cx);
                    },
                ))
                .child(action_button(
                    this.clone(),
                    "config-refresh-top",
                    if self.config_loading {
                        l10n::text("刷新中…", "Refreshing…")
                    } else {
                        l10n::text("刷新", "Refresh")
                    },
                    BtnKind::Secondary,
                    !self.config_loading,
                    p,
                    |ui, window, cx| {
                        ui.refresh_config(window, cx);
                        ui.refresh_taps(window, cx);
                        ui.refresh_brew_env(window, cx);
                    },
                ));
            content = content.child(top_actions).child(env_note);
            let pairs: Vec<(String, String)> = self
                .config
                .iter()
                .map(|item| (item.key.clone(), item.value.clone()))
                .collect();
            for (group_id, rows) in crate::commands::group_brew_config(&pairs) {
                let title = match group_id {
                    0 => "Homebrew",
                    1 => l10n::text("系统", "System"),
                    _ => l10n::text("构建选项", "Build settings"),
                };
                let mut card = section_card(title, p);
                for (k, v) in rows {
                    card = card.child(kv_row_sized(k, v, p, 220.0));
                }
                content = content.child(card);
            }
            if self.config_error.is_empty() && !self.config_loaded {
                content = content.child(skeleton_report_lines(p));
            } else if !self.config_error.is_empty() {
                content = content.child(
                    div()
                        .text_size(theme::scaled(11.0))
                        .text_color(p.error)
                        .child(self.config_error.clone()),
                );
            }
            content = content.child(env_card).child(cleanup_entry);
        }

        scroll = scroll.child(content);
        let section_picker = div()
            .self_start()
            .flex()
            .flex_col()
            .items_start()
            .px(px(16.0))
            .pt(px(12.0))
            .child(segmented_control(
                this.clone(),
                "config-section",
                [
                    l10n::text("环境与诊断", "Environment"),
                    l10n::text("软件源与信任", "Sources & Trust"),
                    l10n::text("外观与界面", "Appearance"),
                ],
                self.config_section,
                p,
                |ui, section, cx| {
                    ui.config_section = section;
                    cx.notify();
                },
            ));
        div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .w_full()
            .child(section_picker)
            .child(scroll)
            .into_any_element()
    }

    fn report_text(&self) -> String {
        let pairs: Vec<(String, String)> = self
            .config
            .iter()
            .map(|item| (item.key.clone(), item.value.clone()))
            .collect();
        let mut parts = Vec::new();
        for (group_id, rows) in crate::commands::group_brew_config(&pairs) {
            let title = match group_id {
                0 => "Homebrew",
                1 => l10n::text("系统", "System"),
                _ => l10n::text("构建选项", "Build settings"),
            };
            let mut lines = vec![title.to_string()];
            for (k, v) in rows {
                lines.push(format!("{k}: {v}"));
            }
            parts.push(lines.join("\n"));
        }
        parts.join("\n\n")
    }

    fn inspector_package(
        &self,
        pkg: Option<LivePkg>,
        cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let p = *p;
        let this = cx.entity();
        let Some(pkg) = pkg else {
            return empty_state(
                l10n::text("选择一个软件包", "Select a Package"),
                l10n::text(
                    "查看版本、依赖与操作",
                    "View versions, dependencies and actions",
                ),
                p,
            )
            .into_any_element();
        };
        let dependents = self.dependents_of(&pkg);
        let pkg_key = pkg.key();
        let managed = is_terminal_managed_pkg(&pkg);
        let running = self.task_phase.is_running();
        let has_dependents = !dependents.is_empty();
        let mut col = div().flex().flex_col().gap(px(24.0)).w_full();

        // Hero: icon, name + kind/status badges, and description aligned with the name.
        let mut hero_info = div()
            .flex_1()
            .min_w_0()
            .flex()
            .flex_col()
            .gap(px(4.0))
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(8.0))
                    .child(
                        div()
                            .min_w_0()
                            .text_size(theme::scaled(22.0))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(p.text)
                            .overflow_hidden()
                            .whitespace_nowrap()
                            .text_ellipsis()
                            .child(pkg.name.clone()),
                    )
                    .child(kind_badge(&pkg.kind, &p))
                    .child(installed_status_badge(&pkg, &p)),
            );
        if !pkg.desc.is_empty() {
            hero_info = hero_info.child(
                div()
                    .text_size(theme::scaled(12.0))
                    .line_height(px(18.0))
                    .text_color(p.muted)
                    .whitespace_normal()
                    .child(pkg.desc.clone()),
            );
        }
        col = col.child(
            div()
                .flex()
                .items_center()
                .gap(px(12.0))
                .child(glyph(&pkg.name, &pkg.kind, p))
                .child(hero_info),
        );

        // Details metadata (official Installed detail section order and link behavior).
        let mut details = div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(2.0))
            .child(section_title(l10n::text("详情", "Details"), p))
            .child(detail_value_row(
                l10n::text("已安装", "Installed"),
                installed_versions_value(&pkg),
                if pkg.outdated { p.warning } else { p.text },
                FontWeight::SEMIBOLD,
                p,
            ))
            .child(detail_row(
                l10n::text("最新版本", "Latest version"),
                if pkg.latest_version.is_empty() {
                    "—".to_string()
                } else {
                    pkg.latest_version.clone()
                },
                p,
            ));
        if let Some(date) = installed_on_value(&pkg) {
            details = details.child(detail_row(l10n::text("安装时间", "Installed on"), date, p));
        }
        if let Some(reason) = installed_reason_value(&pkg) {
            details = details.child(detail_row(
                l10n::text("安装原因", "Install reason"),
                reason,
                p,
            ));
        }
        if !pkg.license.is_empty() {
            details = details.child(detail_row(
                l10n::text("许可证", "License"),
                pkg.license.clone(),
                p,
            ));
        }
        if !pkg.tap.is_empty() {
            if let Some(url) = pkg.source_url() {
                details = details.child(detail_link_row(
                    SharedString::from(format!("inspector-source-link-{pkg_key}")),
                    l10n::text("来源", "Source"),
                    pkg.tap.clone(),
                    url,
                    p,
                ));
            } else {
                details =
                    details.child(detail_row(l10n::text("来源", "Source"), pkg.tap.clone(), p));
            }
        }
        if let Some(url) = links::valid_web_url(&pkg.homepage) {
            let title = links::homepage_display_title(url)
                .unwrap_or(url)
                .to_string();
            details = details.child(detail_link_row(
                SharedString::from(format!("inspector-homepage-link-{pkg_key}")),
                l10n::text("主页", "Homepage"),
                title,
                url.to_string(),
                p,
            ));
        }
        if pkg.pinned {
            details = details.child(detail_row(
                l10n::text("已固定", "Pinned"),
                l10n::text("是", "Yes"),
                p,
            ));
        }
        if pkg.keg_only {
            details = details.child(detail_row("Keg-only", l10n::text("是", "Yes"), p));
        }
        if !pkg.caveats.trim().is_empty() {
            details = details.child(
                div()
                    .w_full()
                    .pt(px(12.0))
                    .child(callout_note(&pkg.caveats, p)),
            );
        }
        col = col.child(details);

        // Dependencies: neutral dot + monospace name; installed rows jump to and scroll the list.
        col = col.child(section_divider(p));
        let mut dependencies = div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(4.0))
            .child(section_title(l10n::text("依赖", "Dependencies"), p));
        if pkg.deps.is_empty() {
            dependencies = dependencies.child(
                div()
                    .text_size(theme::scaled(12.0))
                    .text_color(p.muted)
                    .child(l10n::text("没有依赖。", "No dependencies.")),
            );
        } else {
            for dependency in &pkg.deps {
                let target = self
                    .packages
                    .iter()
                    .find(|candidate| {
                        candidate.kind == "formula"
                            && (candidate.name == *dependency || candidate.full_name == *dependency)
                    })
                    .or_else(|| {
                        self.packages.iter().find(|candidate| {
                            candidate.name == *dependency || candidate.full_name == *dependency
                        })
                    })
                    .map(|candidate| candidate.key());
                dependencies = dependencies.child(relationship_row(
                    this.clone(),
                    format!("dependency-{dependency}"),
                    dependency.clone(),
                    target,
                    p.dim,
                    p,
                ));
            }
        }
        col = col.child(dependencies);

        // Dependents: warning dots; clicking selects and centers the package in the Installed list.
        col = col.child(section_divider(p));
        let mut dependents_section = div().w_full().flex().flex_col().gap(px(4.0)).child(
            div()
                .flex()
                .items_center()
                .gap(px(8.0))
                .child(section_title(l10n::text("被依赖", "Dependents"), p))
                .when(has_dependents, |d| {
                    d.child(
                        div()
                            .px(px(4.0))
                            .py(px(1.0))
                            .rounded(px(4.0))
                            .bg(p.warning)
                            .text_size(theme::scaled(9.5))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(p.elevated)
                            .child(l10n::text("阻止卸载", "blocking uninstall")),
                    )
                }),
        );
        if dependents.is_empty() {
            dependents_section = dependents_section.child(
                div()
                    .text_size(theme::scaled(12.0))
                    .text_color(p.muted)
                    .child(l10n::text("没有被依赖。", "No dependents.")),
            );
        } else {
            for dependent in &dependents {
                dependents_section = dependents_section.child(relationship_row(
                    this.clone(),
                    format!("dependent-{}", dependent.key()),
                    dependent.name.clone(),
                    Some(dependent.key()),
                    p.warning,
                    p,
                ));
            }
        }
        col = col.child(dependents_section);

        if managed {
            col = col.child(section_divider(p));
            let command = format!("ohos-app install {}", pkg.name);
            col = col.child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(8.0))
                    .child(section_title(
                        l10n::text("终端部署", "Terminal Deployment"),
                        p,
                    ))
                    .child(
                        div()
                            .w_full()
                            .flex()
                            .items_center()
                            .gap(px(6.0))
                            .px(px(8.0))
                            .py(px(6.0))
                            .rounded(px(9.0))
                            .bg(p.panel_alt)
                            .border_1()
                            .border_color(p.border_soft)
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .text_size(theme::scaled(10.0))
                                    .font_family("monospace")
                                    .text_color(p.muted)
                                    .overflow_hidden()
                                    .whitespace_nowrap()
                                    .text_ellipsis()
                                    .child(command.clone()),
                            )
                            .child(action_button(
                                this.clone(),
                                "inspector-pkg-copy-command",
                                l10n::text("复制", "Copy"),
                                BtnKind::Secondary,
                                true,
                                p,
                                move |ui, _window, cx| ui.copy_text(command.clone(), cx),
                            )),
                    )
                    .child(
                        div()
                            .text_size(theme::scaled(10.0))
                            .text_color(p.dim)
                            .child(l10n::text(
                                "BrewUI 自身由终端部署管理；可在终端用 ohos-app 更新。",
                                "BrewUI itself is deployed from the terminal with ohos-app.",
                            )),
                    ),
            );
        } else {
            if pkg.outdated && !pkg.pinned {
                col = col.child(section_divider(p));
                let target_label = if pkg.latest_version.trim().is_empty() {
                    l10n::text("升级", "Upgrade").to_string()
                } else {
                    let latest = pkg.latest_version.trim();
                    let version = if latest.starts_with('v') || latest.starts_with('V') {
                        latest.to_string()
                    } else {
                        format!("v{latest}")
                    };
                    format!("{} {version}", l10n::text("升级到", "Upgrade to"))
                };
                let p2 = pkg.clone();
                col = col.child(
                    div()
                        .w_full()
                        .flex()
                        .flex_col()
                        .gap(px(8.0))
                        .child(section_title(l10n::text("升级", "Upgrade"), p))
                        .child(command_block(
                            this.clone(),
                            "inspector-upgrade-command",
                            self.copied_command_id.as_deref() == Some("inspector-upgrade-command"),
                            format!("brew upgrade --{} {}", pkg.kind, pkg.arg()),
                            l10n::text(
                                "将此软件包升级到最新可用版本",
                                "Upgrades this package to the latest available version",
                            ),
                            p,
                        ))
                        .child(action_button(
                            this.clone(),
                            "inspector-upgrade",
                            target_label,
                            BtnKind::Primary,
                            !running,
                            p,
                            move |ui, window, cx| ui.pkg_action_upgrade(p2.clone(), window, cx),
                        )),
                );
            }

            // OHOS maintenance actions kept from the legacy client.
            let pkg_arg_for_copy = pkg.arg();
            let p2 = pkg.clone();
            let p3 = pkg.clone();
            col = col.child(section_divider(p));
            col = col.child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(8.0))
                    .child(section_title(l10n::text("维护", "Maintenance"), p))
                    .child(
                        div()
                            .flex()
                            .flex_wrap()
                            .gap(px(6.0))
                            .child(action_button(
                                this.clone(),
                                "inspector-reinstall",
                                l10n::text("重装", "Reinstall"),
                                BtnKind::Secondary,
                                !running,
                                p,
                                move |ui, window, cx| {
                                    ui.pkg_action_reinstall(p2.clone(), window, cx)
                                },
                            ))
                            .child(action_button(
                                this.clone(),
                                "inspector-pin",
                                if pkg.pinned {
                                    l10n::text("取消固定", "Unpin")
                                } else {
                                    l10n::text("固定", "Pin")
                                },
                                BtnKind::Secondary,
                                !running,
                                p,
                                move |ui, window, cx| {
                                    ui.pkg_action_pin(p3.clone(), !p3.pinned, window, cx)
                                },
                            ))
                            .child(action_button(
                                this.clone(),
                                "inspector-copy-arg",
                                l10n::text("复制包名", "Copy Name"),
                                BtnKind::Ghost,
                                true,
                                p,
                                move |ui, _window, cx| {
                                    ui.copy_text(pkg_arg_for_copy.clone(), cx);
                                },
                            )),
                    ),
            );

            // Uninstall section mirrors official layout and blocked-dependents interaction.
            col = col.child(section_divider(p));
            let pkg_key_click = pkg_key.clone();
            let blocked = has_dependents;
            let uninstall_button = action_button(
                this.clone(),
                "inspector-uninstall",
                l10n::text("卸载", "Uninstall"),
                BtnKind::Danger,
                !running,
                p,
                move |ui, _window, cx| {
                    let key = pkg_key_click.clone();
                    if blocked {
                        ui.uninstall_blocked = key;
                        ui.pending_uninstall.clear();
                    } else {
                        ui.pending_uninstall = key;
                        ui.uninstall_blocked.clear();
                    }
                    cx.notify();
                },
            );
            let uninstall_button = if has_dependents {
                uninstall_button.opacity(0.65)
            } else {
                uninstall_button
            };
            let mut uninstall_section = div()
                .w_full()
                .flex()
                .flex_col()
                .gap(px(8.0))
                .child(section_title(l10n::text("卸载", "Uninstall"), p))
                .child(command_block(
                    this.clone(),
                    "inspector-uninstall-command",
                    self.copied_command_id.as_deref() == Some("inspector-uninstall-command"),
                    format!("brew uninstall --{} {}", pkg.kind, pkg.arg()),
                    l10n::text(
                        "从此设备卸载此软件包",
                        "Uninstalls this package from this device",
                    ),
                    p,
                ))
                .child(uninstall_button);
            if has_dependents && self.uninstall_blocked == pkg_key {
                uninstall_section = uninstall_section.child(
                    div()
                        .w_full()
                        .flex()
                        .items_start()
                        .gap(px(8.0))
                        .p(px(8.0))
                        .rounded(px(6.0))
                        .bg(p.warning_soft)
                        .child(
                            div()
                                .w(px(14.0))
                                .h(px(14.0))
                                .flex_none()
                                .rounded_full()
                                .flex()
                                .items_center()
                                .justify_center()
                                .text_size(theme::scaled(10.0))
                                .font_weight(FontWeight::BOLD)
                                .text_color(p.warning)
                                .child("!"),
                        )
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .text_size(theme::scaled(12.0))
                                .line_height(px(18.0))
                                .text_color(p.text)
                                .whitespace_normal()
                                .child(if l10n::text("zh", "") == "zh" {
                                    format!(
                                        "暂时无法卸载。有 {} 个已安装软件包依赖 {}，请先卸载它们：{}",
                                        dependents.len(),
                                        pkg.name,
                                        dependents
                                            .iter()
                                            .map(|dependent| dependent.name.clone())
                                            .collect::<Vec<_>>()
                                            .join("、")
                                    )
                                } else if dependents.len() == 1 {
                                    format!(
                                        "Can't uninstall yet. 1 package above depends on {}. Uninstall it first: {}",
                                        pkg.name, dependents[0].name
                                    )
                                } else {
                                    format!(
                                        "Can't uninstall yet. {} packages above depend on {}. Uninstall them first: {}",
                                        dependents.len(),
                                        pkg.name,
                                        dependents
                                            .iter()
                                            .map(|dependent| dependent.name.clone())
                                            .collect::<Vec<_>>()
                                            .join(", ")
                                    )
                                }),                        ),
                );
            } else if self.pending_uninstall == pkg_key {
                let confirm_pkg = pkg.clone();
                uninstall_section = uninstall_section.child(
                    div()
                        .w_full()
                        .flex()
                        .flex_col()
                        .gap(px(8.0))
                        .p(px(10.0))
                        .rounded(px(6.0))
                        .bg(p.error_soft)
                        .child(
                            div()
                                .text_size(theme::scaled(12.0))
                                .text_color(p.text)
                                .child(format!(
                                    "{} {}? {}",
                                    l10n::text("确认卸载", "Uninstall"),
                                    pkg.name,
                                    l10n::text(
                                        "此操作会执行 brew uninstall。",
                                        "This runs brew uninstall.",
                                    )
                                )),
                        )
                        .child(
                            div()
                                .flex()
                                .gap(px(8.0))
                                .child(action_button(
                                    this.clone(),
                                    "inspector-uninstall-confirm",
                                    l10n::text("确认卸载", "Confirm Uninstall"),
                                    BtnKind::Danger,
                                    !running,
                                    p,
                                    move |ui, window, cx| {
                                        ui.pending_uninstall.clear();
                                        ui.uninstall_blocked.clear();
                                        ui.pkg_action_uninstall(confirm_pkg.clone(), window, cx);
                                    },
                                ))
                                .child(action_button(
                                    this.clone(),
                                    "inspector-uninstall-cancel",
                                    l10n::text("取消", "Cancel"),
                                    BtnKind::Secondary,
                                    true,
                                    p,
                                    |ui, _window, cx| {
                                        ui.pending_uninstall.clear();
                                        cx.notify();
                                    },
                                )),
                        ),
                );
            }
            col = col.child(uninstall_section);
        }

        col.into_any_element()
    }

    fn inspector_desktop(
        &self,
        app: Option<DesktopApp>,
        cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let p = *p;
        let this = cx.entity();
        let Some(app) = app else {
            return empty_state(
                l10n::text("选择一个桌面应用", "Select a desktop app"),
                l10n::text(
                    "查看侧载下载与调试签名安装",
                    "View sideload downloads and debug-signed installs",
                ),
                p,
            )
            .into_any_element();
        };
        let task_running = self.task_phase.is_running();
        let state_loading = self.desktop_state_loading;
        let self_managed = app.is_self_managed();
        let primary = app.primary_action();
        let has_debug = app.has_debug_channel();
        let (badge, badge_fg, badge_bg) = desktop_badge(&app, state_loading, &p);
        let mut col = div().flex().flex_col().gap(px(12.0)).w_full();
        col = col.child(
            div()
                .flex()
                .items_center()
                .gap(px(10.0))
                .child(glyph(&app.name, "formula", p))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap(px(3.0))
                        .child(
                            div()
                                .flex()
                                .flex_wrap()
                                .items_center()
                                .gap(px(6.0))
                                .text_size(theme::scaled(18.0))
                                .font_weight(FontWeight::SEMIBOLD)
                                .text_color(p.text)
                                .child(app.name.clone())
                                .child(pill(badge, badge_fg, badge_bg, None))
                                .child(desktop_channel_pills(&app, &p)),
                        )
                        .child(
                            div()
                                .text_size(theme::scaled(10.0))
                                .font_family("monospace")
                                .text_color(p.dim)
                                .child(app.id.clone()),
                        ),
                ),
        );
        if !app.desc.is_empty() {
            col = col.child(
                div()
                    .text_size(theme::scaled(11.0))
                    .line_height(px(17.0))
                    .text_color(p.muted)
                    .whitespace_normal()
                    .child(app.desc.clone()),
            );
        }
        if app.sideload.is_some() && has_debug {
            col = col.child(
                div()
                    .w_full()
                    .p(px(10.0))
                    .rounded(px(8.0))
                    .bg(p.warning_soft)
                    .text_size(theme::scaled(10.5))
                    .line_height(px(16.0))
                    .text_color(p.warning)
                    .whitespace_normal()
                    .child(l10n::text(
                        "侧载版与调试签名版共用同一 Bundle ID；切换渠道前需先卸载现有版本，应用数据可能丢失。",
                        "Sideload and debug-signed builds share one Bundle ID; uninstall the existing build before switching channels, which may remove app data.",
                    )),
            );
        }

        let source = match (!app.tap.is_empty(), app.sideload.is_some()) {
            (true, true) => format!("{} · hybrora.com/hmapp", app.tap),
            (true, false) => app.tap.clone(),
            (false, true) => "hybrora.com/hmapp".to_string(),
            (false, false) => "—".to_string(),
        };
        let mut info = div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(1.0))
            .p(px(12.0))
            .rounded(px(9.0))
            .bg(p.panel_alt)
            .border_1()
            .border_color(p.border_soft)
            .child(kv_row(l10n::text("状态", "Status"), badge, p))
            .child(kv_row(l10n::text("来源", "Source"), source, p));
        if !app.bundle_id.is_empty() {
            info = info.child(kv_row("Bundle ID", app.bundle_id.clone(), p));
        }
        if !app.license.is_empty() {
            info = info.child(kv_row(
                l10n::text("许可证", "License"),
                app.license.clone(),
                p,
            ));
        }
        col = col.child(info);

        if let Some(sideload) = app.sideload.as_ref() {
            let mut card = div()
                .w_full()
                .flex()
                .flex_col()
                .gap(px(8.0))
                .p(px(12.0))
                .rounded(px(9.0))
                .bg(p.elevated)
                .border_1()
                .border_color(p.border_soft)
                .child(section_title(
                    l10n::text(
                        "侧载安装（Developer ID）",
                        "Sideload install (Developer ID)",
                    ),
                    p,
                ));
            if !sideload.available {
                card = card.child(
                    div()
                        .text_size(theme::scaled(10.5))
                        .text_color(p.muted)
                        .whitespace_normal()
                        .child(l10n::text(
                            "网站目录暂未提供此应用的 .app 安装包。",
                            "The website catalogue does not currently provide an .app for this app.",
                        )),
                );
            } else {
                card = card
                    .child(kv_row(
                        l10n::text("侧载版本", "Sideload version"),
                        desktop_sideload_version_text(sideload),
                        p,
                    ))
                    .child(kv_row(
                        l10n::text("安装包大小", "Package size"),
                        desktop_size_text(sideload.size),
                        p,
                    ))
                    .child(kv_row(
                        l10n::text("版本首次发布", "Version released"),
                        desktop_date_text(&sideload.version_published_at),
                        p,
                    ))
                    .child(kv_row(
                        l10n::text("最近更新", "Last updated"),
                        desktop_date_text(&sideload.published_at),
                        p,
                    ))
                    .child(kv_row(
                        l10n::text("下载次数", "Downloads"),
                        sideload
                            .download_count
                            .map_or_else(|| "—".to_string(), |count| count.to_string()),
                        p,
                    ));
                if !sideload.category.is_empty() {
                    card = card.child(kv_row(
                        l10n::text("分类", "Category"),
                        desktop_category_text(&sideload.category),
                        p,
                    ));
                }
                if !sideload.compat.is_empty() {
                    card = card.child(kv_row(
                        l10n::text("兼容说明", "Compatibility"),
                        sideload.compat.clone(),
                        p,
                    ));
                }
                if !sideload.features.is_empty() {
                    card = card.child(kv_row(
                        l10n::text("功能", "Features"),
                        sideload.features.join(" · "),
                        p,
                    ));
                }
                if !sideload.install_note.is_empty() {
                    card = card.child(
                        div()
                            .text_size(theme::scaled(10.5))
                            .line_height(px(16.0))
                            .text_color(p.muted)
                            .whitespace_normal()
                            .child(sideload.install_note.clone()),
                    );
                }
                let mut actions = div().flex().flex_wrap().items_center().gap(px(6.0));
                if !sideload.download_url.is_empty() {
                    let url = sideload.download_url.clone();
                    let source = if url.starts_with("https://github.com/") {
                        "github"
                    } else {
                        "atomgit"
                    };
                    let app_id = app.id.clone();
                    let label = if sideload.download_url.ends_with(".app") {
                        l10n::text("下载 .app", "Download .app")
                    } else {
                        l10n::text("下载安装包", "Download package")
                    };
                    actions = actions.child(action_button(
                        this.clone(),
                        "desktop-inspector-sideload-download",
                        label,
                        BtnKind::Primary,
                        true,
                        p,
                        move |ui, _window, cx| {
                            ui.open_sideload_download(&app_id, &url, source, cx);
                        },
                    ));
                }
                if !sideload.detail_url.is_empty() {
                    let url = sideload.detail_url.clone();
                    actions = actions.child(action_button(
                        this.clone(),
                        "desktop-inspector-sideload-detail",
                        l10n::text("查看详情", "Details"),
                        BtnKind::Secondary,
                        true,
                        p,
                        move |_ui, _window, cx| {
                            cx.open_url(&url);
                        },
                    ));
                }
                if !sideload.mirror_url.is_empty() && sideload.mirror_url != sideload.download_url {
                    let url = sideload.mirror_url.clone();
                    let app_id = app.id.clone();
                    actions = actions.child(action_button(
                        this.clone(),
                        "desktop-inspector-sideload-mirror",
                        l10n::text("GitHub 镜像", "GitHub mirror"),
                        BtnKind::Ghost,
                        true,
                        p,
                        move |ui, _window, cx| {
                            ui.open_sideload_download(&app_id, &url, "github", cx);
                        },
                    ));
                }
                card = card.child(actions).child(
                    div()
                        .text_size(theme::scaled(10.0))
                        .line_height(px(15.0))
                        .text_color(p.muted)
                        .whitespace_normal()
                        .child(l10n::text(
                            "下载后双击 .app，由系统安装器确认安装或更新；BrewUI 不会在当前应用内静默安装。",
                            "After downloading, double-click the .app and confirm installation or update in the system installer; BrewUI does not install it silently.",
                        )),
                );
                if !sideload.sha256.is_empty() {
                    card = card.child(
                        div()
                            .flex()
                            .flex_col()
                            .gap(px(2.0))
                            .child(
                                div()
                                    .text_size(theme::scaled(10.0))
                                    .text_color(p.muted)
                                    .child("SHA-256"),
                            )
                            .child(
                                div()
                                    .font_family("monospace")
                                    .text_size(theme::scaled(10.0))
                                    .text_color(p.text)
                                    .whitespace_normal()
                                    .child(sideload.sha256.clone()),
                            ),
                    );
                }
            }
            col = col.child(card);
        }

        if has_debug {
            let command = format!("ohos-app install {}", app.id);
            let device_version = match app.installed {
                Some(true) => version_text(&app.device_version, app.device_code),
                Some(false) => l10n::text("设备未安装", "Not installed on device").to_string(),
                None if !app.formula_installed => "—".to_string(),
                None if !app.error_detail.is_empty() => {
                    l10n::text("查询失败", "Query failed").to_string()
                }
                None if state_loading => l10n::text("查询中…", "Querying…").to_string(),
                None => l10n::text("未知", "Unknown").to_string(),
            };
            let running = match app.running {
                Some(true) => l10n::text("运行中", "Running"),
                Some(false) => l10n::text("未运行", "Not running"),
                None if app.installed != Some(true) => "—",
                None => l10n::text("未知", "Unknown"),
            };
            let mut debug_actions = div().flex().flex_wrap().items_center().gap(px(6.0));
            if let Some(action) = primary {
                let app_for_action = app.clone();
                debug_actions = debug_actions.child(action_button(
                    this.clone(),
                    "desktop-inspector-primary",
                    desktop_primary_label(action),
                    if action == DesktopPrimaryAction::Start {
                        BtnKind::Secondary
                    } else {
                        BtnKind::Primary
                    },
                    !task_running && !state_loading && !self.desktop_loading,
                    p,
                    move |ui, window, cx| {
                        ui.run_desktop_primary(app_for_action.clone(), window, cx)
                    },
                ));
            }
            if app.formula_installed
                && app.can_install
                && app.installed.is_some()
                && !matches!(
                    primary,
                    Some(DesktopPrimaryAction::InstallDevice | DesktopPrimaryAction::Update)
                )
            {
                let app_for_deploy = app.clone();
                debug_actions = debug_actions.child(action_button(
                    this.clone(),
                    "desktop-inspector-redeploy",
                    l10n::text("重新部署", "Redeploy"),
                    BtnKind::Secondary,
                    !task_running
                        && !state_loading
                        && !self.desktop_loading
                        && app.state != "device_newer",
                    p,
                    move |ui, window, cx| ui.install_desktop(app_for_deploy.clone(), window, cx),
                ));
            }
            if app.installed == Some(true) && app.running == Some(true) && !self_managed {
                let app_for_stop = app.clone();
                debug_actions = debug_actions.child(action_button(
                    this.clone(),
                    "desktop-inspector-stop",
                    l10n::text("停止应用", "Stop app"),
                    BtnKind::Secondary,
                    !task_running && !state_loading && !self.desktop_loading,
                    p,
                    move |ui, window, cx| {
                        ui.run_desktop_action(app_for_stop.clone(), "stop".to_string(), window, cx)
                    },
                ));
            }
            if app.formula_installed {
                let doctor_id = app.id.clone();
                debug_actions = debug_actions.child(action_button(
                    this.clone(),
                    "desktop-inspector-doctor",
                    l10n::text("环境诊断", "Diagnostics"),
                    BtnKind::Secondary,
                    !task_running,
                    p,
                    move |ui, window, cx| ui.diagnose_desktop(doctor_id.clone(), window, cx),
                ));
            }
            debug_actions = debug_actions.child(action_button(
                this.clone(),
                "desktop-inspector-login",
                l10n::text("华为账号登录", "Huawei login"),
                BtnKind::Secondary,
                !task_running,
                p,
                |ui, window, cx| {
                    ui.run_write(
                        window,
                        cx,
                        l10n::text("登录华为开发者账号", "Sign in to Huawei Developer").to_string(),
                        vec![
                            "ohos-hap".to_string(),
                            "auth".to_string(),
                            "login".to_string(),
                        ],
                        AfterJob::None,
                    )
                },
            ));
            let mut debug_info = div()
                .w_full()
                .flex()
                .flex_col()
                .gap(px(1.0))
                .p(px(10.0))
                .rounded(px(8.0))
                .bg(p.panel_alt)
                .child(kv_row(
                    l10n::text("目录版本", "Catalogue version"),
                    if app.catalogue_version.is_empty() {
                        "—".to_string()
                    } else {
                        app.catalogue_version.clone()
                    },
                    p,
                ))
                .child(kv_row(
                    l10n::text("已装 Formula", "Installed formula"),
                    if app.formula_version.is_empty() {
                        l10n::text("未安装", "Not installed").to_string()
                    } else {
                        app.formula_version.clone()
                    },
                    p,
                ))
                .child(kv_row(
                    l10n::text("交付 HAP", "Delivered HAP"),
                    if app.delivered_version.is_empty() && app.delivered_code == 0 {
                        "—".to_string()
                    } else {
                        version_text(&app.delivered_version, app.delivered_code)
                    },
                    p,
                ))
                .child(kv_row(
                    l10n::text("设备版本", "Device version"),
                    device_version,
                    p,
                ))
                .child(kv_row(l10n::text("运行状态", "Running state"), running, p));
            if !app.variant.is_empty() {
                debug_info = debug_info.child(kv_row(
                    l10n::text("默认变体", "Default variant"),
                    app.variant.clone(),
                    p,
                ));
            }
            if !app.deps.is_empty() {
                debug_info = debug_info.child(kv_row(
                    l10n::text("依赖", "Dependencies"),
                    app.deps.join(", "),
                    p,
                ));
            }
            if !app.reason.is_empty() {
                debug_info = debug_info.child(kv_row(
                    l10n::text("状态说明", "Status detail"),
                    desktop_reason_text(&app),
                    p,
                ));
            }
            let mut debug_card = div()
                .w_full()
                .flex()
                .flex_col()
                .gap(px(8.0))
                .p(px(12.0))
                .rounded(px(9.0))
                .bg(p.elevated)
                .border_1()
                .border_color(p.border_soft)
                .child(section_title(
                    l10n::text("调试签名安装（本地 Formula + ohos-app）", "Debug-signed install (local Formula + ohos-app)"),
                    p,
                ))
                .child(
                    div()
                        .text_size(theme::scaled(10.0))
                        .text_color(p.muted)
                        .whitespace_normal()
                        .child(l10n::text(
                            "使用本地 Tap 中的 Formula 交付 HAP，再由 ohos-app 使用调试证书/profile 部署到设备。",
                            "Uses the local tap Formula to deliver a HAP, then ohos-app deploys it to the device with a debug certificate/profile.",
                        )),
                )
                .child(debug_info)
                .child(debug_actions);
            if app.installed == Some(true) && !self_managed {
                let pending = self.pending_desktop_uninstall == app.id;
                let app_for_uninstall = app.clone();
                debug_card = debug_card.child(
                    div()
                        .w_full()
                        .flex()
                        .flex_wrap()
                        .items_center()
                        .gap(px(6.0))
                        .child(action_button(
                            this.clone(),
                            "desktop-inspector-uninstall",
                            if pending {
                                l10n::text("确认从设备卸载", "Confirm device uninstall")
                            } else {
                                l10n::text("从设备卸载", "Uninstall from device")
                            },
                            BtnKind::Danger,
                            !task_running && !state_loading && !self.desktop_loading,
                            p,
                            move |ui, window, cx| {
                                ui.confirm_desktop_uninstall(
                                    app_for_uninstall.clone(),
                                    window,
                                    cx,
                                )
                            },
                        ))
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .text_size(theme::scaled(10.0))
                                .text_color(if pending { p.error } else { p.muted })
                                .whitespace_normal()
                                .child(l10n::text(
                                    "保留 Formula 和用户数据，可随后重新部署。再次点击按钮确认。",
                                    "Keeps the formula and user data for redeployment. Click the button again to confirm.",
                                )),
                        ),
                );
            }
            if app.formula_installed && !self_managed && app.installed.is_some() {
                let complete_key = format!("complete:{}", app.id);
                let pending = self.pending_desktop_uninstall == complete_key;
                let app_for_uninstall = app.clone();
                debug_card = debug_card.child(
                    div()
                        .w_full()
                        .flex()
                        .flex_wrap()
                        .items_center()
                        .gap(px(6.0))
                        .child(action_button(
                            this.clone(),
                            "desktop-inspector-complete-uninstall",
                            if pending {
                                l10n::text("确认完全卸载", "Confirm complete uninstall")
                            } else {
                                l10n::text("完全卸载", "Uninstall completely")
                            },
                            BtnKind::Danger,
                            !task_running && !state_loading && !self.desktop_loading,
                            p,
                            move |ui, window, cx| {
                                ui.confirm_desktop_complete_uninstall(
                                    app_for_uninstall.clone(),
                                    window,
                                    cx,
                                )
                            },
                        ))
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .text_size(theme::scaled(10.0))
                                .text_color(if pending { p.error } else { p.muted })
                                .whitespace_normal()
                                .child(l10n::text(
                                    "依次移除设备应用和 Formula，保留用户数据。再次点击按钮确认。",
                                    "Removes the device app and formula while preserving user data. Click again to confirm.",
                                )),
                        ),
                );
            }
            col = col.child(debug_card);
            col = col.child(command_block(
                this.clone(),
                "desktop-inspector-command",
                self.copied_command_id.as_deref() == Some("desktop-inspector-command"),
                command,
                l10n::text(
                    "等效的终端调试安装命令",
                    "Equivalent terminal debug installation command",
                ),
                p,
            ));
            if !app.caveats.trim().is_empty() {
                col = col.child(
                    div()
                        .w_full()
                        .flex()
                        .flex_col()
                        .gap(px(4.0))
                        .p(px(12.0))
                        .rounded(px(9.0))
                        .bg(p.warning_soft)
                        .child(section_title("Caveats", p))
                        .child(
                            div()
                                .font_family("monospace")
                                .text_size(theme::scaled(10.0))
                                .line_height(px(16.0))
                                .text_color(p.warning)
                                .whitespace_normal()
                                .child(app.caveats.clone()),
                        ),
                );
            }
            if !app.error_detail.is_empty() {
                col = col.child(
                    div()
                        .w_full()
                        .p(px(12.0))
                        .rounded(px(9.0))
                        .bg(p.error_soft)
                        .font_family("monospace")
                        .text_size(theme::scaled(10.0))
                        .text_color(p.error)
                        .whitespace_normal()
                        .child(app.error_detail.clone()),
                );
            }
        } else if app.sideload.is_some() {
            col = col.child(
                div()
                    .w_full()
                    .p(px(10.0))
                    .rounded(px(8.0))
                    .bg(p.panel_alt)
                    .text_size(theme::scaled(10.5))
                    .line_height(px(16.0))
                    .text_color(p.muted)
                    .whitespace_normal()
                    .child(l10n::text(
                        "本机未发现此应用的调试 Formula；如需调试签名安装，请先添加含该 Formula 的 Tap 并更新调试目录。",
                        "No local debug Formula was found for this app; add a tap containing it and update the debug catalogue to use debug-signed installation.",
                    )),
            );
        }

        if app.homepage.starts_with("http://") || app.homepage.starts_with("https://") {
            let homepage = app.homepage.clone();
            col = col.child(div().flex().child(action_button(
                this.clone(),
                "desktop-inspector-homepage",
                l10n::text("打开主页", "Homepage"),
                BtnKind::Ghost,
                true,
                p,
                move |_ui, _window, cx| {
                    cx.open_url(&homepage);
                },
            )));
        }
        if self.desktop_diagnosis_target == app.id && !self.desktop_diagnosis.is_empty() {
            col = col.child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(4.0))
                    .p(px(12.0))
                    .rounded(px(9.0))
                    .bg(p.panel_alt)
                    .child(section_title(l10n::text("环境诊断", "Diagnostics"), p))
                    .child(
                        div()
                            .font_family("monospace")
                            .text_size(theme::scaled(10.0))
                            .line_height(px(16.0))
                            .text_color(p.text)
                            .whitespace_normal()
                            .child(self.desktop_diagnosis.clone()),
                    ),
            );
        }
        col.into_any_element()
    }

    fn inspector_discover(
        &self,
        pkg: Option<CataloguePackage>,
        cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let p = *p;
        let this = cx.entity();
        let Some(pkg) = pkg else {
            return empty_state(
                l10n::text("选择一个软件包", "Select a Package"),
                l10n::text("查看目录详情并安装", "View catalogue details and install"),
                p,
            )
            .into_any_element();
        };
        let installed = self.packages.iter().find(|p2| {
            p2.kind == pkg.kind && (p2.name == pkg.name || p2.full_name == pkg.full_name)
        });
        let mut col = div().flex().flex_col().gap(px(24.0)).w_full();

        let mut hero_info = div()
            .flex_1()
            .min_w_0()
            .flex()
            .flex_col()
            .gap(px(4.0))
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(8.0))
                    .child(
                        div()
                            .min_w_0()
                            .text_size(theme::scaled(22.0))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(p.text)
                            .overflow_hidden()
                            .whitespace_nowrap()
                            .text_ellipsis()
                            .child(pkg.display_name.clone()),
                    )
                    .child(kind_badge(&pkg.kind, &p))
                    .when(installed.is_some(), |d| d.child(installed_badge(&p))),
            );
        if !pkg.desc.is_empty() {
            hero_info = hero_info.child(
                div()
                    .text_size(theme::scaled(12.0))
                    .line_height(px(18.0))
                    .text_color(p.muted)
                    .whitespace_normal()
                    .child(pkg.desc.clone()),
            );
        }
        col = col.child(
            div()
                .flex()
                .items_center()
                .gap(px(12.0))
                .child(glyph(&pkg.name, &pkg.kind, p))
                .child(hero_info),
        );

        let mut details = div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(2.0))
            .child(section_title(l10n::text("详情", "Details"), p));
        if let Some(installed) = installed {
            details = details.child(detail_value_row(
                l10n::text("已安装", "Installed"),
                discover_installed_version(installed),
                if installed.outdated {
                    p.warning
                } else {
                    p.text
                },
                FontWeight::SEMIBOLD,
                p,
            ));
        }
        details = details.child(detail_row(
            l10n::text("最新版本", "Latest version"),
            if pkg.version.is_empty() {
                "—".to_string()
            } else {
                pkg.version.clone()
            },
            p,
        ));
        if pkg.installs_30d > 0 {
            let count = links::format_count(pkg.installs_30d);
            let value = if l10n::text("zh", "") == "zh" {
                format!("{count} 次")
            } else {
                count
            };
            details = details.child(detail_row(
                l10n::text("近 30 天安装", "30-day installs"),
                value,
                p,
            ));
        }
        if let Some(installed) = installed {
            if let Some(date) = installed_on_value(installed) {
                details =
                    details.child(detail_row(l10n::text("安装时间", "Installed on"), date, p));
            }
            if let Some(reason) = installed_reason_value(installed) {
                details = details.child(detail_row(
                    l10n::text("安装原因", "Install reason"),
                    reason,
                    p,
                ));
            }
            if !installed.license.is_empty() {
                details = details.child(detail_row(
                    l10n::text("许可证", "License"),
                    installed.license.clone(),
                    p,
                ));
            }
            if !installed.tap.is_empty() {
                if let Some(url) = installed.source_url() {
                    details = details.child(detail_link_row(
                        SharedString::from(format!("discover-source-link-{}", pkg.id)),
                        l10n::text("来源", "Source"),
                        installed.tap.clone(),
                        url,
                        p,
                    ));
                } else {
                    details = details.child(detail_row(
                        l10n::text("来源", "Source"),
                        installed.tap.clone(),
                        p,
                    ));
                }
            }
        }
        if let Some(url) = links::valid_web_url(&pkg.homepage) {
            let title = links::homepage_display_title(url)
                .unwrap_or(url)
                .to_string();
            details = details.child(detail_link_row(
                SharedString::from(format!("discover-homepage-link-{}", pkg.id)),
                l10n::text("主页", "Homepage"),
                title,
                url.to_string(),
                p,
            ));
        }
        col = col.child(details);

        col = col.child(section_divider(p));
        let mut dependencies = div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(4.0))
            .child(section_title(l10n::text("依赖", "Dependencies"), p));
        if pkg.deps.is_empty() {
            dependencies = dependencies.child(
                div()
                    .text_size(theme::scaled(12.0))
                    .text_color(p.muted)
                    .child(l10n::text("没有依赖。", "No dependencies.")),
            );
        } else {
            for dependency in &pkg.deps {
                dependencies = dependencies.child(
                    div()
                        .w_full()
                        .flex()
                        .items_center()
                        .gap(px(8.0))
                        .py(px(4.0))
                        .child(
                            div()
                                .w(px(6.0))
                                .h(px(6.0))
                                .flex_none()
                                .rounded_full()
                                .bg(p.dim),
                        )
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .font_family("monospace")
                                .text_size(theme::scaled(12.0))
                                .text_color(p.text)
                                .overflow_hidden()
                                .whitespace_nowrap()
                                .text_ellipsis()
                                .child(dependency.clone()),
                        ),
                );
            }
        }
        col = col.child(dependencies);

        if installed.is_none() {
            col = col.child(section_divider(p));
            let install_pkg = pkg.clone();
            col = col.child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(8.0))
                    .child(section_title(l10n::text("安装", "Install"), p))
                    .child(command_block(
                        this.clone(),
                        "discover-install-command",
                        self.copied_command_id.as_deref() == Some("discover-install-command"),
                        format!("brew install --{} {}", pkg.kind, pkg.full_name),
                        l10n::text(
                            "在此设备安装此软件包",
                            "Installs this package on this device",
                        ),
                        p,
                    ))
                    .child(action_button(
                        this,
                        "discover-install",
                        l10n::text("安装", "Install"),
                        BtnKind::Primary,
                        !self.task_phase.is_running(),
                        p,
                        move |ui, window, cx| {
                            ui.pkg_action_install(install_pkg.clone(), window, cx)
                        },
                    )),
            );
        }
        col.into_any_element()
    }

    fn inspector_service(&self, cx: &mut Context<Self>, p: &Palette) -> AnyElement {
        let p = *p;
        let this = cx.entity();
        let Some(service) = self.selected_service() else {
            return empty_state("选择一个服务", "查看详情与日志", p).into_any_element();
        };
        let mut col = div().flex().flex_col().gap(px(10.0)).w_full();
        col = col.child(
            div()
                .flex()
                .items_center()
                .gap(px(9.0))
                .child(glyph(&service.name, "formula", p))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap(px(2.0))
                        .child(
                            div()
                                .text_size(theme::scaled(16.0))
                                .font_weight(FontWeight::SEMIBOLD)
                                .text_color(p.text)
                                .child(service.name.clone()),
                        )
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .gap(px(5.0))
                                .child(pill(
                                    status_text(&service.status),
                                    match service.status.as_str() {
                                        "started" => p.accent,
                                        "error" => p.error,
                                        _ => p.muted,
                                    },
                                    match service.status.as_str() {
                                        "started" => p.success_soft,
                                        "error" => p.error_soft,
                                        _ => p.panel_alt,
                                    },
                                    None,
                                ))
                                .when(service.pid > 0, |d| {
                                    d.child(
                                        div()
                                            .font_family("monospace")
                                            .text_size(theme::scaled(10.0))
                                            .text_color(p.dim)
                                            .child(format!("PID {}", service.pid)),
                                    )
                                }),
                        ),
                ),
        );
        if !self.services_action_error.is_empty() {
            col = col.child(
                div()
                    .w_full()
                    .px(px(8.0))
                    .py(px(5.0))
                    .rounded(px(9.0))
                    .bg(p.error_soft)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.error)
                    .child(self.services_action_error.clone()),
            );
        }
        let restricted = self
            .service_info
            .as_ref()
            .map(|info| info.controllable == "false")
            .unwrap_or(false);
        if is_self_service(&service.name) {
            col = col.child(
                div()
                    .w_full()
                    .px(px(8.0))
                    .py(px(5.0))
                    .rounded(px(9.0))
                    .bg(p.panel_alt)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.muted)
                    .child(
                        "BrewUI 与 Harbor 宿主服务由终端托管，请在终端使用 brew-services 管理。",
                    ),
            );
        } else if restricted {
            col = col.child(
                div()
                    .w_full()
                    .px(px(8.0))
                    .py(px(5.0))
                    .rounded(px(9.0))
                    .bg(p.warning_soft)
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child("仅当前用户拥有的用户级服务可在此管理；系统或其他用户的服务保持只读。"),
            );
        } else {
            let name = service.name.clone();
            let running = self.task_phase.is_running();
            let mut actions = div().flex().items_center().gap(px(6.0));
            if service.status != "started" {
                let n = name.clone();
                actions = actions.child(action_button(
                    this.clone(),
                    "service-start",
                    "启动服务",
                    BtnKind::Primary,
                    !running,
                    p,
                    move |ui, window, cx| {
                        ui.run_write(
                            window,
                            cx,
                            format!("启动服务 {n}"),
                            vec!["brew-services".to_string(), "start".to_string(), n.clone()],
                            AfterJob::ServiceAction {
                                name: n.clone(),
                                action: "start".to_string(),
                            },
                        )
                    },
                ));
            } else {
                let n = name.clone();
                actions = actions.child(action_button(
                    this.clone(),
                    "service-stop",
                    "停止",
                    BtnKind::Danger,
                    !running,
                    p,
                    move |ui, window, cx| {
                        ui.run_write(
                            window,
                            cx,
                            format!("停止服务 {n}"),
                            vec!["brew-services".to_string(), "stop".to_string(), n.clone()],
                            AfterJob::ServiceAction {
                                name: n.clone(),
                                action: "stop".to_string(),
                            },
                        )
                    },
                ));
            }
            {
                let n = name.clone();
                actions = actions.child(action_button(
                    this.clone(),
                    "service-restart",
                    "重启",
                    BtnKind::Secondary,
                    !running,
                    p,
                    move |ui, window, cx| {
                        ui.run_write(
                            window,
                            cx,
                            format!("重启服务 {n}"),
                            vec![
                                "brew-services".to_string(),
                                "restart".to_string(),
                                n.clone(),
                            ],
                            AfterJob::ServiceAction {
                                name: n.clone(),
                                action: "restart".to_string(),
                            },
                        )
                    },
                ));
            }
            let n = name.clone();
            actions = actions.child(action_button(
                this.clone(),
                "service-refresh-log",
                if self.service_detail_loading {
                    "加载中…"
                } else {
                    "刷新日志"
                },
                BtnKind::Secondary,
                !self.service_detail_loading,
                p,
                move |ui, window, cx| ui.load_service_details(&n, window, cx),
            ));
            col = col.child(actions);
        }

        let info = self.service_info.clone().unwrap_or_default();
        col = col.child(
            div()
                .w_full()
                .flex()
                .flex_col()
                .gap(px(1.0))
                .p(px(12.0))
                .rounded(px(9.0))
                .bg(p.panel_alt)
                .border_1()
                .border_color(p.border_soft)
                .child(kv_row(
                    "进程 ID",
                    if service.pid > 0 {
                        service.pid.to_string()
                    } else {
                        "—".to_string()
                    },
                    p,
                ))
                .child(kv_row(
                    "运行状态",
                    if info.status.is_empty() {
                        status_text(&service.status).to_string()
                    } else {
                        info.status.clone()
                    },
                    p,
                ))
                .child(kv_row(
                    "重启次数",
                    if info.restarts.is_empty() {
                        "—".to_string()
                    } else {
                        info.restarts.clone()
                    },
                    p,
                ))
                .child(kv_row(
                    "开机/自启",
                    if info.enabled.is_empty() {
                        "—".to_string()
                    } else {
                        info.enabled.clone()
                    },
                    p,
                ))
                .child(kv_row(
                    "启动命令",
                    if info.command.is_empty() {
                        "—".to_string()
                    } else {
                        info.command.clone()
                    },
                    p,
                ))
                .child(kv_row(
                    "Unit 文件",
                    if info.unit.is_empty() {
                        "—".to_string()
                    } else {
                        info.unit.clone()
                    },
                    p,
                ))
                .child(kv_row(
                    "日志文件",
                    if info.log.is_empty() {
                        "—".to_string()
                    } else {
                        info.log.clone()
                    },
                    p,
                ))
                .when(!info.env.is_empty(), |d| {
                    d.child(kv_row("环境变量", info.env.clone(), p))
                }),
        );

        let log_content = self
            .service_log
            .as_ref()
            .map(|l| l.content.clone())
            .unwrap_or_default();
        let log_copy = log_content.clone();
        col = col.child(
            div()
                .w_full()
                .flex()
                .flex_col()
                .gap(px(5.0))
                .child(
                    div()
                        .flex()
                        .items_center()
                        .justify_between()
                        .child(section_title("运行日志", p))
                        .child(action_button(
                            this,
                            "service-copy-log",
                            "复制日志",
                            BtnKind::Ghost,
                            !log_content.is_empty(),
                            p,
                            move |ui, _window, cx| ui.copy_text(log_copy.clone(), cx),
                        )),
                )
                .child(
                    div()
                        .id("service-log")
                        .w_full()
                        .h(px(170.0))
                        .overflow_y_scroll()
                        .p(px(8.0))
                        .rounded(px(9.0))
                        .bg(p.terminal)
                        .border_1()
                        .border_color(p.border_soft)
                        .font_family("monospace")
                        .text_size(theme::scaled(9.8))
                        .line_height(px(15.0))
                        .text_color(p.code_default)
                        .whitespace_normal()
                        .child(if self.service_detail_loading {
                            "正在加载日志…".to_string()
                        } else if log_content.trim().is_empty() {
                            "暂无日志输出".to_string()
                        } else {
                            log_content
                        }),
                ),
        );
        col.into_any_element()
    }

    fn inspector_doctor(&self, cx: &mut Context<Self>, p: &Palette) -> AnyElement {
        let p = *p;
        let this = cx.entity();
        let Some(finding) = self.current_finding() else {
            return empty_state("没有诊断发现", "环境运行正常", p).into_any_element();
        };
        let (tier_fg, tier_bg, tier) = tier_colors(finding.tier, p);
        let mut col = div().flex().flex_col().gap(px(10.0)).w_full();
        col = col.child(
            div()
                .flex()
                .items_center()
                .justify_between()
                .child(pill(tier, tier_fg, tier_bg, None))
                .child(action_button(
                    this.clone(),
                    "doctor-copy-detail",
                    "复制详情",
                    BtnKind::Secondary,
                    true,
                    p,
                    {
                        let text = finding.text.clone();
                        move |ui, _window, cx| ui.copy_text(text.clone(), cx)
                    },
                )),
        );
        let first_line = finding.text.trim().lines().next().unwrap_or("").to_string();
        col = col.child(
            div()
                .text_size(theme::scaled(13.0))
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(p.text)
                .whitespace_normal()
                .child(first_line),
        );
        let rest: Vec<&str> = finding.text.trim().lines().skip(1).collect();
        if !rest.is_empty() {
            col = col.child(
                div()
                    .text_size(theme::scaled(11.0))
                    .line_height(px(17.0))
                    .text_color(p.muted)
                    .whitespace_normal()
                    .child(rest.join("\n")),
            );
        }
        if !finding.affects.is_empty() {
            col = col.child(kv_row("涉及软件包", finding.affects.join("、"), p));
        }
        let prose = crate::commands::doctor_remediation_prose(
            &finding.remediation_text,
            &finding.remediation_commands,
        );
        if !prose.is_empty() {
            col = col.child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(4.0))
                    .p(px(12.0))
                    .rounded(px(9.0))
                    .bg(p.panel_alt)
                    .child(section_title(l10n::text("修复建议", "Suggested Fix"), p))
                    .child(
                        div()
                            .text_size(theme::scaled(12.0))
                            .line_height(px(18.0))
                            .text_color(p.text)
                            .whitespace_normal()
                            .child(prose),
                    ),
            );
        }
        if !finding.remediation_commands.is_empty() {
            col =
                col.child(
                    div()
                        .w_full()
                        .flex()
                        .flex_col()
                        .gap(px(8.0))
                        .child(section_title(
                            l10n::text("建议执行的命令", "Suggested Commands"),
                            p,
                        ))
                        .children(finding.remediation_commands.iter().enumerate().map(
                            |(ix, command)| {
                                let command = command.clone();
                                let fix_args = doctor_fix_args(&command);
                                let block_id = format!("doctor-fix-cmd-{ix}");
                                let mut col_cmd =
                                    div().w_full().flex().flex_col().gap(px(6.0)).child(
                                        command_block(
                                            this.clone(),
                                            &block_id,
                                            self.copied_command_id.as_deref()
                                                == Some(block_id.as_str()),
                                            command.clone(),
                                            l10n::text(
                                                "来自 brew doctor 的结构化修复建议",
                                                "From brew doctor remediation.commands",
                                            ),
                                            p,
                                        ),
                                    );
                                if let Some(args) = fix_args {
                                    col_cmd = col_cmd.child(
                                        div().flex().items_center().gap(px(8.0)).child(
                                            action_button(
                                                this.clone(),
                                                SharedString::from(format!("doctor-fix-{ix}")),
                                                l10n::text("执行修复", "Run Fix"),
                                                BtnKind::Primary,
                                                !self.task_phase.is_running(),
                                                p,
                                                move |ui, window, cx| {
                                                    ui.run_doctor_fix_args(args.clone(), window, cx)
                                                },
                                            ),
                                        ),
                                    );
                                }
                                col_cmd.into_any_element()
                            },
                        )),
                );
        }
        if !finding.links.is_empty() {
            let mut links = div()
                .flex()
                .flex_col()
                .gap(px(4.0))
                .child(section_title("更多信息", p));
            for link in &finding.links {
                let link_text = link.clone();
                links = links.child(
                    div()
                        .w_full()
                        .flex()
                        .items_center()
                        .gap(px(5.0))
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .text_size(theme::scaled(10.0))
                                .text_color(p.info)
                                .whitespace_normal()
                                .child(link.clone()),
                        )
                        .child(action_button(
                            this.clone(),
                            SharedString::from(format!("doctor-link-{link}")),
                            "复制",
                            BtnKind::Ghost,
                            true,
                            p,
                            move |ui, _window, cx| ui.copy_text(link_text.clone(), cx),
                        )),
                );
            }
            col = col.child(links);
        }
        col.into_any_element()
    }
}

fn tier_colors(tier: i64, p: Palette) -> (Rgba, Rgba, &'static str) {
    if tier == 4 {
        (p.error, p.error_soft, l10n::text("不受支持", "Unsupported"))
    } else if tier >= 3 {
        (p.error, p.error_soft, l10n::text("危险", "Danger"))
    } else {
        (p.warning, p.warning_soft, l10n::text("警告", "Warning"))
    }
}
