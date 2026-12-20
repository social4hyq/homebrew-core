//! Page content and inspector rendering.

use crate::app::{
    AfterJob, BrewUi, InputTarget, Page, doctor_fix_args, valid_tap, valid_trust, version_text,
};
use crate::host::{CataloguePackage, DesktopApp, LivePkg};
use crate::render::{
    BtnKind, action_button, command_block, format_date, glyph, input_field, kv_row, page_header,
    pill, section_title, segmented_control, skeleton_inspector, skeleton_package_rows,
    skeleton_plain_rows, skeleton_report_lines, textarea_field,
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

fn toolbar(p: Palette) -> Div {
    div()
        .flex_none()
        .h(px(44.0))
        .w_full()
        .flex()
        .items_center()
        .gap(px(8.0))
        .px(px(16.0))
        .bg(p.panel)
        .border_b_1()
        .border_color(p.border_soft)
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
        "started" => "运行中",
        "disabled" => "已禁用",
        "error" => "异常",
        "not-found" => "服务定义丢失",
        "stopped" => "已停止",
        _ => "未启动",
    }
}

fn is_self_service(name: &str) -> bool {
    name == "brewui-desktop" || name == "harbor-desktop"
}

fn is_terminal_managed_pkg(pkg: &LivePkg) -> bool {
    pkg.is_self_managed()
}

fn desktop_badge(app: &DesktopApp, loading: bool, p: &Palette) -> (&'static str, Rgba, Rgba) {
    if loading && app.state == "unknown" {
        return ("查询中…", p.info, p.info_soft);
    }
    let (fg, bg) = match app.state.as_str() {
        "installed" => (p.success, p.success_soft),
        "update_available" => (p.warning, p.warning_soft),
        "device_newer" => (p.warning, p.warning_soft),
        "not_installed" => (p.info, p.info_soft),
        _ if !app.error_detail.is_empty() => (p.error, p.error_soft),
        _ => (p.warning, p.warning_soft),
    };
    (app.status_label(), fg, bg)
}

fn desktop_version_summary(app: &DesktopApp, loading: bool) -> String {
    let delivered = format!(
        "交付 {}",
        version_text(&app.delivered_version, app.delivered_code)
    );
    match app.installed {
        Some(true) if !app.device_version.is_empty() || app.device_code > 0 => format!(
            "{delivered} · 设备 {}",
            version_text(&app.device_version, app.device_code)
        ),
        Some(true) => format!("{delivered} · 设备已安装"),
        Some(false) => format!("{delivered} · 设备未安装"),
        None if !app.error_detail.is_empty() => format!("{delivered} · 查询失败"),
        None if loading => format!("{delivered} · 正在查询设备…"),
        None => format!("{delivered} · 设备状态未知"),
    }
}

fn desktop_reason_text(app: &DesktopApp) -> String {
    match app.reason.as_str() {
        "version_changed" => "设备上的版本与交付 HAP 不一致".to_string(),
        "device_newer" => "设备版本较新，请先升级本机 formula".to_string(),
        "artifact_changed" => "交付 HAP 内容与上次部署记录不一致".to_string(),
        "not_installed" => "设备上尚未安装".to_string(),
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
            Page::Installed | Page::Upgrades if self.inventory_loading => skeleton_inspector(p),
            Page::Installed => self.inspector_package(self.selected_package(), cx, &p),
            Page::Upgrades => self.inspector_package(self.selected_upgrade(), cx, &p),
            Page::DesktopApps if self.desktop_loading => skeleton_inspector(p),
            Page::DesktopApps => self.inspector_desktop(self.selected_desktop(), cx, &p),
            Page::Discover if self.discover_loading => skeleton_inspector(p),
            Page::Discover => self.inspector_discover(self.selected_discover(), cx, &p),
            Page::Services if self.services_loading || self.service_detail_loading => {
                skeleton_inspector(p)
            }
            Page::Services => self.inspector_service(cx, &p),
            Page::Doctor if self.doctor_loading => skeleton_inspector(p),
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
        let items = self.filtered_installed();
        let selected = self.installed_selected.clone();
        let count = self.packages.len();
        let outdated = self.outdated_count();
        let sort_label = match self.installed_sort {
            1 => "排序：安装时间",
            2 => "排序：有更新优先",
            _ => "排序：名称",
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
            "刷新",
            BtnKind::Secondary,
            !self.inventory_loading,
            p,
            |ui, window, cx| ui.refresh_inventory(window, cx),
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
                "你的软件包",
                format!("{count} 个软件包 · {outdated} 个可更新"),
                p,
            ))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(12.0))
                    .child(segmented_control(
                        this.clone(),
                        "installed-scope",
                        ["全部", "Formulae", "Casks"],
                        self.installed_scope,
                        p,
                        |ui, scope, cx| {
                            ui.installed_scope = scope;
                            ui.ensure_selection();
                            cx.notify();
                        },
                    ))
                    .child(action_button(
                        this.clone(),
                        "installed-hide-dependencies",
                        if self.hide_dependencies {
                            "✓ 隐藏依赖"
                        } else {
                            "隐藏依赖"
                        },
                        BtnKind::Secondary,
                        true,
                        p,
                        |ui, _window, cx| {
                            ui.hide_dependencies = !ui.hide_dependencies;
                            ui.ensure_selection();
                            cx.notify();
                        },
                    )),
            )
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.0))
                    .child(sort_btn)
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
        if self.inventory_loading {
            column = column.child(skeleton_package_rows(12, 76.0, p));
        } else if !self.inventory_loaded && self.env_error.is_empty() {
            column = column.child(empty_state("正在等待执行端…", "连接 127.0.0.1:19877", p));
        } else if items.is_empty() {
            column = column.child(empty_state(
                if self.installed_query.trim().is_empty() {
                    "没有已安装的软件包"
                } else {
                    "没有匹配的软件包"
                },
                "可尝试清除搜索、切换类型或显示依赖软件包",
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
                        let mut row = div()
                            .id(("installed-row", ix))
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
                                            .gap(px(5.0))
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
                                            .when(pkg.outdated, |d| {
                                                d.child(pill(
                                                    "可更新",
                                                    p.warning,
                                                    p.warning_soft,
                                                    None,
                                                ))
                                            })
                                            .when(pkg.deprecated, |d| {
                                                d.child(pill("已弃用", p.error, p.error_soft, None))
                                            })
                                            .when(pkg.pinned, |d| {
                                                d.child(pill("已固定", p.muted, p.panel_alt, None))
                                            })
                                            .when(!pkg.outdated && !pkg.deprecated, |d| {
                                                d.child(
                                                    div()
                                                        .text_size(theme::scaled(12.0))
                                                        .text_color(p.success)
                                                        .child("●"),
                                                )
                                            }),
                                    )
                                    .child(
                                        div()
                                            .text_size(theme::scaled(11.0))
                                            .text_color(p.muted)
                                            .overflow_hidden()
                                            .whitespace_nowrap()
                                            .text_ellipsis()
                                            .child(if pkg.desc.is_empty() {
                                                pkg.full_name.clone()
                                            } else {
                                                pkg.desc.clone()
                                            }),
                                    )
                                    .child(
                                        div()
                                            .text_size(theme::scaled(10.0))
                                            .font_family("monospace")
                                            .text_color(if pkg.outdated { p.accent } else { p.dim })
                                            .child(if pkg.outdated {
                                                format!(
                                                    "{} → {}",
                                                    pkg.installed_version, pkg.latest_version
                                                )
                                            } else {
                                                pkg.installed_version.clone()
                                            }),
                                    ),
                            );
                        row = row.on_click(move |_, _window, cx| {
                            let key = key.clone();
                            this_row.update(cx, |ui, cx| {
                                ui.installed_selected = key;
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
            "更新索引",
            BtnKind::Secondary,
            !self.task_phase.is_running(),
            p,
            |ui, window, cx| {
                ui.run_write(
                    window,
                    cx,
                    "更新软件源索引".to_string(),
                    vec!["update".to_string()],
                    AfterJob::InventoryAndTaps,
                )
            },
        );
        let preview_list = all.clone();
        let preview = action_button(
            this.clone(),
            "upgrades-preview",
            "预览升级",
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
                "全部升级"
            } else {
                "升级搜索结果"
            },
            BtnKind::Primary,
            !self.task_phase.is_running() && !all.is_empty(),
            p,
            move |ui, window, cx| ui.upgrade_all(upgrade_list.clone(), false, window, cx),
        );
        let refresh = action_button(
            this.clone(),
            "upgrades-refresh",
            "刷新",
            BtnKind::Secondary,
            !self.inventory_loading,
            p,
            |ui, window, cx| ui.refresh_inventory(window, cx),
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
                "可用升级",
                format!("{} 个软件包可升级到最新版本", self.outdated_count()),
                p,
            ))
            .child(command_block(
                this.clone(),
                "upgrades-bulk-command",
                "brew upgrade".to_string(),
                "升级所有未固定且有新版本的软件包",
                p,
            ))
            .child(segmented_control(
                this.clone(),
                "upgrades-scope",
                ["全部", "Formulae", "Casks"],
                self.upgrades_scope,
                p,
                |ui, scope, cx| {
                    ui.upgrades_scope = scope;
                    ui.ensure_selection();
                    cx.notify();
                },
            ))
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .gap(px(8.0))
                    .child(upgrade_all)
                    .child(preview)
                    .child(update_index)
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
        if self.inventory_loading {
            column = column.child(skeleton_package_rows(12, 76.0, p));
        } else if items.is_empty() {
            column = column.child(empty_state(
                if self.upgrades_query.trim().is_empty() {
                    "所有软件包都是最新的"
                } else {
                    "没有匹配的可用升级"
                },
                "可更新索引后刷新",
                p,
            ));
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
        let pending = self
            .desktop_apps
            .iter()
            .filter(|app| matches!(app.state.as_str(), "not_installed" | "update_available"))
            .count();
        let installed = self
            .desktop_apps
            .iter()
            .filter(|app| app.installed == Some(true))
            .count();
        let refresh = action_button(
            this.clone(),
            "desktop-refresh",
            if self.desktop_loading || state_loading {
                "加载中…"
            } else {
                "刷新"
            },
            BtnKind::Secondary,
            !self.desktop_loading && !state_loading && !task_running,
            p,
            |ui, window, cx| ui.refresh_desktop_apps(window, cx),
        );
        let summary = if self.desktop_loading {
            "正在读取已交付桌面应用…".to_string()
        } else if state_loading {
            format!("{} 个已交付 · 正在查询设备状态…", apps.len())
        } else {
            format!(
                "{} 个已交付 · {} 已安装 · {} 待安装/更新 · 当前显示 {}",
                self.desktop_apps.len(),
                installed,
                pending,
                apps.len()
            )
        };
        let bar = toolbar(p)
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.muted)
                    .overflow_hidden()
                    .whitespace_nowrap()
                    .text_ellipsis()
                    .overflow_hidden()
                    .whitespace_nowrap()
                    .text_ellipsis()
                    .child(summary),
            )
            .child(segmented_control(
                this.clone(),
                "desktop-scope",
                ["全部", "已安装", "待处理"],
                self.desktop_scope,
                p,
                |ui, scope, cx| {
                    ui.desktop_scope = scope;
                    ui.ensure_selection();
                    cx.notify();
                },
            ))
            .child(refresh);
        let note = div()
            .flex_none()
            .px(px(14.0))
            .py(px(7.0))
            .flex()
            .flex_col()
            .gap(px(2.0))
            .border_b_1()
            .border_color(p.border_soft)
            .bg(p.panel)
            .child(
                div()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.muted)
                    .child("以下为已通过 Homebrew 交付的桌面应用，已同步设备上的实际安装状态与版本。"),
            )
            .child(
                div()
                    .text_size(theme::scaled(10.0))
                    .text_color(p.dim)
                    .child("可直接安装或更新到设备；首次调试授权、华为账号登录或签名修复可在终端用 ohos-app doctor 查看。"),
            );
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
        if self.desktop_loading {
            column = column.child(skeleton_package_rows(10, 60.0, p));
        } else if apps.is_empty() {
            column = column.child(empty_state(
                if self.desktop_apps.is_empty() {
                    "没有已交付的桌面应用"
                } else {
                    "没有匹配的桌面应用"
                },
                if self.desktop_apps.is_empty() {
                    "检查 Homebrew prefix 下的 descriptor"
                } else {
                    "调整搜索文字或状态筛选"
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
                        let command = format!("ohos-app install {} --ensure-acl", app.name);
                        let (badge, badge_fg, badge_bg) = desktop_badge(&app, state_loading, &p);
                        let summary = desktop_version_summary(&app, state_loading);
                        let action_kind =
                            if matches!(app.state.as_str(), "not_installed" | "update_available") {
                                BtnKind::Primary
                            } else {
                                BtnKind::Secondary
                            };
                        let mut row = div()
                            .id(("desktop-row", ix))
                            .h(px(60.0))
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
                                            .child(pill(badge, badge_fg, badge_bg, None)),
                                    )
                                    .child(
                                        div()
                                            .text_size(theme::scaled(11.0))
                                            .font_family("monospace")
                                            .text_color(p.muted)
                                            .overflow_hidden()
                                            .whitespace_nowrap()
                                            .text_ellipsis()
                                            .child(summary),
                                    ),
                            );
                        if app.can_install {
                            let app_for_action = app.clone();
                            row = row.child(action_button(
                                this_row.clone(),
                                SharedString::from(format!("desktop-install-{ix}")),
                                app.action_label(),
                                action_kind,
                                !task_running
                                    && !state_loading
                                    && app.installed.is_some()
                                    && app.state != "device_newer",
                                p,
                                move |ui, window, cx| {
                                    ui.install_desktop(app_for_action.clone(), window, cx)
                                },
                            ));
                        } else {
                            let command_copy = command.clone();
                            row = row.child(action_button(
                                this_row.clone(),
                                SharedString::from(format!("desktop-copy-{ix}")),
                                "复制",
                                BtnKind::Secondary,
                                true,
                                p,
                                move |ui, _window, cx| ui.copy_text(command_copy.clone(), cx),
                            ));
                        }
                        if app.installed == Some(true)
                            && !matches!(
                                app.name.as_str(),
                                "brewui-desktop" | "brewui-app" | "harbor-app" | "harbor-desktop"
                            )
                        {
                            let lifecycle_action = if app.running == Some(true) {
                                "stop"
                            } else {
                                "start"
                            };
                            let app_for_action = app.clone();
                            row = row.child(action_button(
                                this_row.clone(),
                                SharedString::from(format!("desktop-lifecycle-{ix}")),
                                if app.running == Some(true) {
                                    "停止"
                                } else {
                                    "启动"
                                },
                                BtnKind::Secondary,
                                !task_running && !state_loading && app.running.is_some(),
                                p,
                                move |ui, window, cx| {
                                    ui.run_desktop_action(
                                        app_for_action.clone(),
                                        lifecycle_action.to_string(),
                                        window,
                                        cx,
                                    )
                                },
                            ));
                        }
                        row = row.child(action_button(
                            this_row.clone(),
                            SharedString::from(format!("desktop-doctor-{ix}")),
                            "诊断",
                            BtnKind::Secondary,
                            !task_running,
                            p,
                            {
                                let id = app.id.clone();
                                move |ui, window, cx| ui.diagnose_desktop(id.clone(), window, cx)
                            },
                        ));
                        let id = app.id.clone();
                        let this_click = this_row.clone();
                        row.on_click(move |_, _window, cx| {
                            let id = id.clone();
                            this_click.update(cx, |ui, cx| {
                                ui.desktop_selected = id;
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
                "加载中…"
            } else {
                "刷新"
            },
            BtnKind::Secondary,
            !self.discover_loading,
            p,
            |ui, window, cx| ui.refresh_discover(true, window, cx),
        );
        let searching = !self.discover_query.trim().is_empty();
        let heading = if searching {
            "搜索结果"
        } else {
            "热门软件"
        };
        let subtitle = if searching {
            format!(
                "{} 个软件包匹配“{}”",
                items.len(),
                self.discover_query.trim()
            )
        } else {
            "近 30 天安装量较高的 Formula 与 Cask".to_string()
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
                        ["全部", "Formulae", "Casks"],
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
        if self.discover_loading {
            column = column.child(skeleton_package_rows(12, 80.0, p));
        } else if items.is_empty() {
            column = column.child(empty_state(
                if self.discover_query.trim().is_empty() {
                    "目录为空"
                } else {
                    "没有匹配的软件包"
                },
                "点击刷新重新拉取目录",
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
                        let row = div()
                            .id(("discover-row", ix))
                            .h(px(80.0))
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
                                                    .overflow_hidden()
                                                    .whitespace_nowrap()
                                                    .text_ellipsis()
                                                    .child(pkg.display_name.clone()),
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
                                            .when(is_installed, |d| {
                                                d.child(pill(
                                                    "已安装",
                                                    p.success,
                                                    p.success_soft,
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
                                            .child(if pkg.desc.is_empty() {
                                                pkg.full_name.clone()
                                            } else {
                                                pkg.desc.clone()
                                            }),
                                    )
                                    .child(
                                        div()
                                            .text_size(theme::scaled(10.0))
                                            .font_family("monospace")
                                            .text_color(p.dim)
                                            .child(if pkg.installs_30d > 0 && !searching {
                                                format!(
                                                    "v{} · 近 30 天 {} 次安装",
                                                    pkg.version, pkg.installs_30d
                                                )
                                            } else {
                                                format!("v{} · {}", pkg.version, pkg.tap)
                                            }),
                                    ),
                            );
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
                "服务",
                format!("{running_count} 个服务正在运行"),
                p,
            ))
            .child(command_block(
                this.clone(),
                "services-command",
                "brew services info --all --json".to_string(),
                "读取当前用户的 Homebrew 服务",
                p,
            ))
            .child(segmented_control(
                this.clone(),
                "services-scope",
                ["全部", "运行中", "已停止"],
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
                        "清理失效服务",
                        BtnKind::Secondary,
                        !self.task_phase.is_running(),
                        p,
                        |ui, window, cx| {
                            ui.services_action_error.clear();
                            ui.run_write(
                                window,
                                cx,
                                "清理失效服务".to_string(),
                                vec!["brew-services".to_string(), "cleanup".to_string()],
                                AfterJob::Services,
                            )
                        },
                    ))
                    .child(div().flex_1())
                    .child(action_button(
                        this.clone(),
                        "services-refresh",
                        "刷新",
                        BtnKind::Secondary,
                        true,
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
        if self.services_loading || !self.services_loaded {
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
                                    ui.services_selected = name.clone();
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
        let loaded = self.doctor_loaded && !self.doctor_loading;
        let valid = self.doctor.is_some();
        let findings = self
            .doctor
            .as_ref()
            .map(|d| d.findings.clone())
            .unwrap_or_default();
        let selected = self.doctor_selected;
        let subtitle = if loaded {
            if valid {
                format!("本次检查报告了 {} 项发现", findings.len())
            } else {
                "诊断输出不可用".to_string()
            }
        } else {
            "正在检查 Harmonybrew 环境…".to_string()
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
            .child(page_header("Doctor", subtitle, p))
            .child(div().flex_1())
            .child(action_button(
                this.clone(),
                "doctor-copy",
                "复制输出",
                BtnKind::Secondary,
                loaded && !raw.is_empty(),
                p,
                move |ui, _window, cx| ui.copy_text(raw_copy.clone(), cx),
            ))
            .child(action_button(
                this.clone(),
                "doctor-run",
                "再次运行",
                BtnKind::Secondary,
                loaded && !self.task_phase.is_running(),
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
            column = column.child(empty_state(
                "系统环境健康",
                "brew doctor 未发现任何警告或配置问题",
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
            .overflow_y_scroll()
            .child(div().flex().flex_col().gap(px(12.0)).p(px(16.0)));

        let mut content = div().flex().flex_col().gap(px(12.0)).p(px(16.0)).w_full();

        // Host banner
        let host_text = if self.host_connected {
            "BrewUI 正在通过本机执行端（127.0.0.1:19877）运行 Harmonybrew。"
        } else {
            "无法连接本机执行端，请检查宿主进程。"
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
        let mut appearance = section_card("外观主题", p);
        let mut theme_row = div().flex().items_center().gap(px(6.0));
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
        appearance = appearance.child(theme_row);
        let font_row = div()
            .flex()
            .flex_wrap()
            .items_center()
            .gap(px(8.0))
            .child(
                div()
                    .text_size(theme::scaled(12.0))
                    .text_color(p.text)
                    .child("界面字体"),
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
                "重置",
                BtnKind::Ghost,
                (self.font_scale - 1.0).abs() > 0.01,
                p,
                |ui, _window, cx| ui.set_font_scale(1.0, cx),
            ))
            .child(
                div()
                    .text_size(theme::scaled(10.0))
                    .text_color(p.dim)
                    .child("快捷键：Ctrl/Cmd +、-、0"),
            );
        let console_preferences = div()
            .flex()
            .flex_wrap()
            .items_center()
            .gap(px(8.0))
            .child(action_button(
                this.clone(),
                "console-auto-expand",
                if self.console_auto_expand {
                    "任务开始时自动展开控制台：开启"
                } else {
                    "任务开始时自动展开控制台：关闭"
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
                    .child("Ctrl/Cmd + ` 随时展开或收起；手动收起后不会被当前任务再次打开"),
            );
        appearance = appearance.child(font_row).child(console_preferences);
        content = content.child(appearance);

        // Taps
        let mut taps = section_card("Tap 软件源管理", p);
        taps = taps.child(
            div()
                .text_size(theme::scaled(11.0))
                .text_color(p.muted)
                .child("管理已订阅的第三方 Homebrew Tap 仓库。"),
        );
        let tap_input = input_field(
            cx,
            window,
            InputTarget::Tap,
            &self.tap_input,
            self.input_edit(InputTarget::Tap),
            "添加 Tap（例如 user/repo）",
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
                    "添加 Tap",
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
        if self.taps_loading {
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
        content = content.child(taps);

        // Trust
        let mut trust = section_card("Tap 信任", p);
        trust = trust.child(
            div()
                .text_size(theme::scaled(11.0))
                .text_color(p.muted)
                .child("配置本机执行端的信任规则，可指定整个 tap 或单个 formula。"),
        );
        let trust_input = input_field(
            cx,
            window,
            InputTarget::Trust,
            &self.trust_input,
            self.input_edit(InputTarget::Trust),
            "用户/tap[/formula]",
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
                    "信任",
                    BtnKind::Primary,
                    trust_valid,
                    p,
                    |ui, window, cx| ui.trust_change(true, window, cx),
                ))
                .child(action_button(
                    this.clone(),
                    "trust-remove",
                    "撤销信任",
                    BtnKind::Secondary,
                    trust_valid,
                    p,
                    |ui, window, cx| ui.trust_change(false, window, cx),
                )),
        );
        content = content.child(trust);

        // brew.env
        let mut env_card = section_card("环境变量（brew.env）", p);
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
                            "应用私有配置目录".to_string()
                        } else {
                            self.brew_env_path.clone()
                        }),
                )
                .child(action_button(
                    this.clone(),
                    "brew-env-save",
                    if self.brew_env_saving {
                        "保存中…"
                    } else {
                        "保存 brew.env"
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
        content = content.child(env_card);

        // Cleanup
        let mut cleanup = section_card("磁盘与缓存清理", p);
        cleanup = cleanup.child(
            div()
                .flex()
                .items_center()
                .gap(px(8.0))
                .child(action_button(
                    this.clone(),
                    "cleanup-preview",
                    "清理预览",
                    BtnKind::Secondary,
                    !self.task_phase.is_running(),
                    p,
                    |ui, window, cx| {
                        ui.run_write(
                            window,
                            cx,
                            "清理预览".to_string(),
                            vec!["cleanup".to_string(), "--dry-run".to_string()],
                            AfterJob::None,
                        )
                    },
                ))
                .child(action_button(
                    this.clone(),
                    "cleanup-run",
                    "清理旧版本与缓存",
                    BtnKind::Secondary,
                    !self.task_phase.is_running(),
                    p,
                    |ui, window, cx| {
                        ui.run_write(
                            window,
                            cx,
                            "清理旧版本与缓存".to_string(),
                            vec!["cleanup".to_string()],
                            AfterJob::Inventory,
                        )
                    },
                ))
                .child(action_button(
                    this.clone(),
                    "cleanup-all",
                    "清理旧版本与全部缓存",
                    BtnKind::Secondary,
                    !self.task_phase.is_running(),
                    p,
                    |ui, window, cx| {
                        ui.run_write(
                            window,
                            cx,
                            "清理旧版本与全部缓存".to_string(),
                            vec!["cleanup".to_string(), "--prune=all".to_string()],
                            AfterJob::Inventory,
                        )
                    },
                )),
        );
        cleanup = cleanup.child(
            div()
                .text_size(theme::scaled(10.0))
                .text_color(p.dim)
                .child("清理命令的输出会显示在底部控制台中。"),
        );
        content = content.child(cleanup);

        // Config report
        let mut config_card = section_card("环境报告", p);
        let report = self.report_text();
        config_card = config_card.child(
            div()
                .flex()
                .items_center()
                .gap(px(8.0))
                .child(action_button(
                    this.clone(),
                    "config-copy",
                    "复制报告",
                    BtnKind::Secondary,
                    !self.config.is_empty(),
                    p,
                    move |ui, _window, cx| ui.copy_text(report.clone(), cx),
                ))
                .child(action_button(
                    this.clone(),
                    "config-refresh",
                    "刷新",
                    BtnKind::Secondary,
                    true,
                    p,
                    |ui, window, cx| {
                        ui.refresh_config(window, cx);
                        ui.refresh_taps(window, cx);
                        ui.refresh_brew_env(window, cx);
                    },
                ))
                .child(action_button(
                    this.clone(),
                    "brewfile-export",
                    "导出 Brewfile",
                    BtnKind::Secondary,
                    !self.task_phase.is_running(),
                    p,
                    |ui, window, cx| {
                        ui.run_write(
                            window,
                            cx,
                            "导出 Brewfile".to_string(),
                            vec![
                                "bundle".to_string(),
                                "dump".to_string(),
                                "--file=Brewfile".to_string(),
                                "--force".to_string(),
                            ],
                            AfterJob::None,
                        )
                    },
                )),
        );
        if !self.config_error.is_empty() {
            config_card = config_card.child(
                div()
                    .text_size(theme::scaled(10.0))
                    .text_color(p.error)
                    .child(self.config_error.clone()),
            );
        }
        if self.config_error.is_empty() && (self.config_loading || !self.config_loaded) {
            config_card = config_card.child(skeleton_report_lines(p));
        } else if self.config.is_empty() && self.config_error.is_empty() {
            config_card = config_card.child(
                div()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.dim)
                    .child("没有可显示的配置项"),
            );
        } else {
            let mut grid = div().flex().flex_col().gap(px(1.0));
            for item in &self.config {
                grid = grid.child(kv_row(item.key.clone(), item.value.clone(), p));
            }
            config_card = config_card.child(grid);
        }
        content = content.child(config_card);

        scroll = scroll.child(content);
        div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .w_full()
            .child(scroll)
            .into_any_element()
    }

    fn report_text(&self) -> String {
        let mut lines = Vec::new();
        for item in &self.config {
            lines.push(format!("{}: {}", item.key, item.value));
        }
        lines.join("\n")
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
            return empty_state("选择一个软件包", "查看版本、依赖与操作", p).into_any_element();
        };
        let dependents = self.dependents_of(&pkg);
        let mut col = div().flex().flex_col().gap(px(20.0)).w_full();
        col = col.child(
            div()
                .flex()
                .items_center()
                .gap(px(12.0))
                .child(glyph(&pkg.name, &pkg.kind, p))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap(px(2.0))
                        .child(
                            div()
                                .text_size(theme::scaled(22.0))
                                .font_weight(FontWeight::SEMIBOLD)
                                .text_color(p.text)
                                .overflow_hidden()
                                .whitespace_nowrap()
                                .text_ellipsis()
                                .child(pkg.name.clone()),
                        )
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .gap(px(5.0))
                                .child(pill(
                                    pkg.kind.to_uppercase(),
                                    if pkg.kind == "cask" { p.info } else { p.accent },
                                    p.elevated,
                                    Some(p.border),
                                ))
                                .when(!pkg.tap.is_empty(), |d| {
                                    d.child(
                                        div()
                                            .text_size(theme::scaled(10.0))
                                            .font_family("monospace")
                                            .text_color(p.dim)
                                            .child(pkg.tap.clone()),
                                    )
                                }),
                        ),
                ),
        );
        if !pkg.desc.is_empty() {
            col = col.child(
                div()
                    .text_size(theme::scaled(11.0))
                    .line_height(px(17.0))
                    .text_color(p.muted)
                    .whitespace_normal()
                    .child(pkg.desc.clone()),
            );
        }

        if pkg.outdated && !pkg.pinned && !is_terminal_managed_pkg(&pkg) {
            col = col.child(
                div()
                    .flex()
                    .flex_col()
                    .gap(px(8.0))
                    .child(section_title("升级", p))
                    .child(command_block(
                        this.clone(),
                        "inspector-upgrade-command",
                        format!("brew upgrade --{} {}", pkg.kind, pkg.arg()),
                        "将此软件包升级到最新可用版本",
                        p,
                    )),
            );
        }

        // Actions
        let managed = is_terminal_managed_pkg(&pkg);
        let running = self.task_phase.is_running();
        if managed {
            let command = format!("ohos-app install {} --ensure-acl", pkg.name);
            col = col.child(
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
                        "复制",
                        BtnKind::Secondary,
                        true,
                        p,
                        move |ui, _window, cx| ui.copy_text(command.clone(), cx),
                    )),
            );
            col = col.child(
                div()
                    .text_size(theme::scaled(10.0))
                    .text_color(p.dim)
                    .child("BrewUI 自身由终端部署管理；可在终端用 ohos-app 更新。"),
            );
        } else {
            let mut actions = div().flex().flex_wrap().gap(px(6.0));
            if pkg.outdated && !pkg.pinned {
                let p2 = pkg.clone();
                actions = actions.child(action_button(
                    this.clone(),
                    "inspector-upgrade",
                    "升级",
                    BtnKind::Primary,
                    !running,
                    p,
                    move |ui, window, cx| ui.pkg_action_upgrade(p2.clone(), window, cx),
                ));
            }
            {
                let p2 = pkg.clone();
                actions = actions.child(action_button(
                    this.clone(),
                    "inspector-reinstall",
                    "重装",
                    BtnKind::Secondary,
                    !running,
                    p,
                    move |ui, window, cx| ui.pkg_action_reinstall(p2.clone(), window, cx),
                ));
                let p2 = pkg.clone();
                actions = actions.child(action_button(
                    this.clone(),
                    "inspector-pin",
                    if pkg.pinned { "取消固定" } else { "固定" },
                    BtnKind::Secondary,
                    !running,
                    p,
                    move |ui, window, cx| ui.pkg_action_pin(p2.clone(), !p2.pinned, window, cx),
                ));
                let p2 = pkg.clone();
                actions = actions.child(action_button(
                    this.clone(),
                    "inspector-uninstall",
                    "卸载",
                    BtnKind::Danger,
                    !running && dependents.is_empty(),
                    p,
                    move |ui, _window, cx| {
                        ui.pending_uninstall = p2.key();
                        cx.notify();
                    },
                ));
            }
            col = col.child(actions);
            if !dependents.is_empty() {
                col = col.child(
                    div()
                        .w_full()
                        .px(px(10.0))
                        .py(px(8.0))
                        .rounded(px(6.0))
                        .bg(p.warning_soft)
                        .text_size(theme::scaled(11.0))
                        .text_color(p.text)
                        .child(format!(
                            "有 {} 个已安装软件包依赖它，卸载已被阻止。",
                            dependents.len()
                        )),
                );
            } else if self.pending_uninstall == pkg.key() {
                let confirm_pkg = pkg.clone();
                col = col.child(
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
                                    "确认卸载 {}？此操作会执行 brew uninstall。",
                                    pkg.name
                                )),
                        )
                        .child(
                            div()
                                .flex()
                                .gap(px(8.0))
                                .child(action_button(
                                    this.clone(),
                                    "inspector-uninstall-confirm",
                                    "确认卸载",
                                    BtnKind::Danger,
                                    !running,
                                    p,
                                    move |ui, window, cx| {
                                        ui.pending_uninstall.clear();
                                        ui.pkg_action_uninstall(confirm_pkg.clone(), window, cx);
                                    },
                                ))
                                .child(action_button(
                                    this.clone(),
                                    "inspector-uninstall-cancel",
                                    "取消",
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
        }

        // Details
        col = col.child(
            div()
                .w_full()
                .flex()
                .flex_col()
                .gap(px(6.0))
                .child(section_title("详情", p))
                .child(kv_row(
                    "已安装版本",
                    if pkg.installed_version.is_empty() {
                        "—".to_string()
                    } else {
                        pkg.installed_version.clone()
                    },
                    p,
                ))
                .child(kv_row(
                    "最新版本",
                    if pkg.latest_version.is_empty() {
                        "—".to_string()
                    } else {
                        pkg.latest_version.clone()
                    },
                    p,
                ))
                .when(pkg.kind == "formula", |d| {
                    d.child(kv_row("安装时间", format_date(pkg.install_time), p))
                        .child(kv_row(
                            "安装原因",
                            if pkg.installed_on_request {
                                "主动安装"
                            } else {
                                "作为依赖安装"
                            },
                            p,
                        ))
                })
                .when(!pkg.tap.is_empty(), |d| {
                    d.child(kv_row("来源", pkg.tap.clone(), p))
                })
                .when(pkg.poured, |d| d.child(kv_row("安装方式", "Bottle", p)))
                .when(pkg.pinned, |d| d.child(kv_row("状态", "已固定版本", p)))
                .when(pkg.deprecated, |d| d.child(kv_row("状态", "已弃用", p)))
                .when(!pkg.license.is_empty(), |d| {
                    d.child(kv_row("许可证", pkg.license.clone(), p))
                })
                .when(!pkg.homepage.is_empty(), |d| {
                    d.child(kv_row("主页", pkg.homepage.clone(), p))
                })
                .when(pkg.keg_only, |d| d.child(kv_row("Keg-only", "是", p)))
                .when(!pkg.linked_keg.is_empty(), |d| {
                    d.child(kv_row("链接路径", pkg.linked_keg.clone(), p))
                }),
        );

        let mut dependencies = div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(6.0))
            .child(section_title("依赖", p));
        if pkg.deps.is_empty() {
            dependencies = dependencies.child(
                div()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.muted)
                    .child("没有依赖。"),
            );
        } else {
            for dependency in &pkg.deps {
                let target = self
                    .packages
                    .iter()
                    .find(|candidate| {
                        candidate.name == *dependency || candidate.full_name == *dependency
                    })
                    .map(|candidate| candidate.key());
                let installed = target.is_some();
                dependencies = dependencies.child(action_button(
                    this.clone(),
                    SharedString::from(format!("dependency-{dependency}")),
                    format!("•  {}{}", dependency, if installed { "  ›" } else { "" }),
                    BtnKind::Ghost,
                    installed,
                    p,
                    move |ui, _window, cx| {
                        if let Some(key) = target.clone() {
                            ui.page = Page::Installed;
                            ui.installed_scope = 0;
                            ui.hide_dependencies = false;
                            ui.installed_query.clear();
                            ui.installed_selected = key;
                            ui.pending_uninstall.clear();
                            cx.notify();
                        }
                    },
                ));
            }
        }
        col = col.child(dependencies);

        let mut dependent_section = div().w_full().flex().flex_col().gap(px(6.0)).child(
            div()
                .flex()
                .items_center()
                .gap(px(8.0))
                .child(section_title("被依赖", p))
                .when(!dependents.is_empty(), |d| {
                    d.child(pill("阻止卸载", p.on_accent, p.warning, None))
                }),
        );
        if dependents.is_empty() {
            dependent_section = dependent_section.child(
                div()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.muted)
                    .child("没有被依赖。"),
            );
        } else {
            for dependent in &dependents {
                let key = dependent.key();
                dependent_section = dependent_section.child(action_button(
                    this.clone(),
                    SharedString::from(format!("dependent-{}", dependent.key())),
                    format!("•  {}  ›", dependent.name),
                    BtnKind::Ghost,
                    true,
                    p,
                    move |ui, _window, cx| {
                        ui.page = Page::Installed;
                        ui.installed_scope = 0;
                        ui.hide_dependencies = false;
                        ui.installed_query.clear();
                        ui.installed_selected = key.clone();
                        ui.pending_uninstall.clear();
                        cx.notify();
                    },
                ));
            }
        }
        col = col.child(dependent_section);

        if !is_terminal_managed_pkg(&pkg) {
            col = col.child(
                div()
                    .flex()
                    .flex_col()
                    .gap(px(8.0))
                    .child(section_title("卸载", p))
                    .child(command_block(
                        this.clone(),
                        "inspector-uninstall-command",
                        format!("brew uninstall --{} {}", pkg.kind, pkg.arg()),
                        "从此设备卸载此软件包",
                        p,
                    )),
            );
        }

        if !pkg.caveats.trim().is_empty() {
            col = col.child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(4.0))
                    .p(px(12.0))
                    .rounded(px(9.0))
                    .bg(p.warning_soft)
                    .border_1()
                    .border_color(rgba(0xd7a65a33))
                    .child(section_title("Caveats", p))
                    .child(
                        div()
                            .font_family("monospace")
                            .text_size(theme::scaled(10.0))
                            .line_height(px(16.0))
                            .text_color(p.warning)
                            .whitespace_normal()
                            .child(pkg.caveats.clone()),
                    ),
            );
        }
        col = col.child(
            div()
                .flex()
                .items_center()
                .gap(px(6.0))
                .child(action_button(
                    this,
                    "inspector-copy-arg",
                    "复制包名",
                    BtnKind::Ghost,
                    true,
                    p,
                    {
                        let arg = pkg.arg();
                        move |ui, _window, cx| ui.copy_text(arg.clone(), cx)
                    },
                )),
        );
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
            return empty_state("选择一个桌面应用", "查看设备状态与安装操作", p).into_any_element();
        };
        let command = format!("ohos-app install {} --ensure-acl", app.name);
        let task_running = self.task_phase.is_running();
        let state_loading = self.desktop_state_loading;
        let (badge, badge_fg, badge_bg) = desktop_badge(&app, state_loading, &p);
        let device_version = match app.installed {
            Some(true) => version_text(&app.device_version, app.device_code),
            Some(false) => "设备未安装".to_string(),
            None if !app.error_detail.is_empty() => "查询失败".to_string(),
            None if state_loading => "查询中…".to_string(),
            None => "未知".to_string(),
        };
        let running = match app.running {
            Some(true) => "运行中",
            Some(false) => "未运行",
            None => "未知",
        };
        let action_enabled = app.can_install
            && app.installed.is_some()
            && !task_running
            && !state_loading
            && app.state != "device_newer";
        let self_managed = matches!(
            app.name.as_str(),
            "brewui-desktop" | "brewui-app" | "harbor-app" | "harbor-desktop"
        );
        let action_label = match app.state.as_str() {
            "update_available" => "更新到设备",
            "device_newer" => "设备版本较新",
            "installed" => "重新安装",
            _ => "安装到设备",
        };
        let action_kind = if matches!(app.state.as_str(), "not_installed" | "update_available") {
            BtnKind::Primary
        } else {
            BtnKind::Secondary
        };
        let mut col = div().flex().flex_col().gap(px(10.0)).w_full();
        col = col.child(
            div()
                .flex()
                .items_center()
                .gap(px(9.0))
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
                                .text_size(theme::scaled(16.0))
                                .font_weight(FontWeight::SEMIBOLD)
                                .text_color(p.text)
                                .child(app.name.clone())
                                .child(pill(badge, badge_fg, badge_bg, None)),
                        )
                        .child(
                            div()
                                .text_size(theme::scaled(10.0))
                                .font_family("monospace")
                                .text_color(p.dim)
                                .child(app.bundle_id.clone()),
                        ),
                ),
        );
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
            .child(kv_row("应用 ID", app.id.clone(), p))
            .child(kv_row("安装状态", badge, p))
            .child(kv_row("设备版本", device_version, p))
            .child(kv_row("运行状态", running, p))
            .child(kv_row(
                "交付版本",
                version_text(&app.delivered_version, app.delivered_code),
                p,
            ))
            .child(kv_row(
                "默认变体",
                if app.variant.is_empty() {
                    "basic".to_string()
                } else {
                    app.variant.clone()
                },
                p,
            ));
        if !app.reason.is_empty() {
            info = info.child(kv_row("状态说明", desktop_reason_text(&app), p));
        }
        col = col.child(info);
        if !app.error_detail.is_empty() {
            col = col.child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(4.0))
                    .p(px(12.0))
                    .rounded(px(9.0))
                    .bg(p.error_soft)
                    .border_1()
                    .border_color(p.error)
                    .child(section_title("设备查询错误", p))
                    .child(
                        div()
                            .font_family("monospace")
                            .text_size(theme::scaled(10.0))
                            .line_height(px(16.0))
                            .text_color(p.error)
                            .whitespace_normal()
                            .child(app.error_detail.clone()),
                    ),
            );
        }
        let mut actions = div().flex().flex_wrap().items_center().gap(px(6.0));
        if app.can_install {
            let app_for_install = app.clone();
            actions = actions.child(action_button(
                this.clone(),
                "desktop-inspector-install",
                action_label,
                action_kind,
                action_enabled,
                p,
                move |ui, window, cx| ui.install_desktop(app_for_install.clone(), window, cx),
            ));
        } else {
            actions = actions.child(
                div()
                    .text_size(theme::scaled(10.0))
                    .text_color(p.muted)
                    .child("此应用由终端部署管理"),
            );
        }
        if app.installed == Some(true) && !self_managed {
            let lifecycle_action = if app.running == Some(true) {
                "stop"
            } else {
                "start"
            };
            let app_for_lifecycle = app.clone();
            actions = actions.child(action_button(
                this.clone(),
                "desktop-inspector-lifecycle",
                if app.running == Some(true) {
                    "停止应用"
                } else {
                    "启动应用"
                },
                BtnKind::Secondary,
                !task_running && !state_loading && app.running.is_some(),
                p,
                move |ui, window, cx| {
                    ui.run_desktop_action(
                        app_for_lifecycle.clone(),
                        lifecycle_action.to_string(),
                        window,
                        cx,
                    )
                },
            ));
        }
        let doctor_id = app.id.clone();
        actions = actions.child(action_button(
            this.clone(),
            "desktop-inspector-doctor",
            "环境诊断",
            BtnKind::Secondary,
            !task_running,
            p,
            move |ui, window, cx| ui.diagnose_desktop(doctor_id.clone(), window, cx),
        ));
        col = col.child(actions);
        if app.installed == Some(true) && !self_managed {
            let pending = self.pending_desktop_uninstall == app.id;
            let app_for_uninstall = app.clone();
            col = col.child(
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
                            "确认从设备卸载"
                        } else {
                            "从设备卸载"
                        },
                        BtnKind::Danger,
                        !task_running && !state_loading,
                        p,
                        move |ui, window, cx| {
                            ui.confirm_desktop_uninstall(app_for_uninstall.clone(), window, cx)
                        },
                    ))
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .text_size(theme::scaled(10.0))
                            .text_color(if pending { p.error } else { p.muted })
                            .whitespace_normal()
                            .child(if pending {
                                "再次点击确认。仅移除设备中的应用，保留 Homebrew 软件包和用户数据。"
                            } else {
                                "仅移除设备中的应用，保留 Homebrew 软件包和用户数据，可随后重新安装。"
                            }),
                    ),
            );
        }
        col = col.child(
            div()
                .flex()
                .flex_col()
                .gap(px(5.0))
                .child(section_title(
                    if app.can_install {
                        "终端命令（备选）"
                    } else {
                        "终端部署命令"
                    },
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
                        .bg(p.terminal)
                        .border_1()
                        .border_color(p.border_soft)
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .font_family("monospace")
                                .text_size(theme::scaled(10.0))
                                .text_color(p.code_default)
                                .whitespace_normal()
                                .child(command.clone()),
                        )
                        .child(action_button(
                            this.clone(),
                            "desktop-inspector-copy",
                            "复制",
                            BtnKind::Secondary,
                            true,
                            p,
                            {
                                let command = command.clone();
                                move |ui, _window, cx| ui.copy_text(command.clone(), cx)
                            },
                        )),
                ),
        );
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
                    .border_1()
                    .border_color(p.border_soft)
                    .child(section_title("环境诊断", p))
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
            return empty_state("选择一个软件包", "查看目录详情并安装", p).into_any_element();
        };
        let installed = self.packages.iter().find(|p2| {
            p2.kind == pkg.kind && (p2.name == pkg.name || p2.full_name == pkg.full_name)
        });
        let mut col = div().flex().flex_col().gap(px(20.0)).w_full();
        col = col.child(
            div()
                .flex()
                .items_center()
                .gap(px(12.0))
                .child(glyph(&pkg.name, &pkg.kind, p))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap(px(2.0))
                        .child(
                            div()
                                .text_size(theme::scaled(22.0))
                                .font_weight(FontWeight::SEMIBOLD)
                                .text_color(p.text)
                                .child(pkg.display_name.clone()),
                        )
                        .child(
                            div()
                                .font_family("monospace")
                                .text_size(theme::scaled(10.0))
                                .text_color(p.dim)
                                .child(pkg.full_name.clone()),
                        ),
                ),
        );
        if !pkg.desc.is_empty() {
            col = col.child(
                div()
                    .text_size(theme::scaled(11.0))
                    .line_height(px(17.0))
                    .text_color(p.muted)
                    .whitespace_normal()
                    .child(pkg.desc.clone()),
            );
        }
        let mut details = div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(6.0))
            .child(section_title("详情", p))
            .child(kv_row(
                "版本",
                if pkg.version.is_empty() {
                    "—".to_string()
                } else {
                    pkg.version.clone()
                },
                p,
            ))
            .child(kv_row(
                "来源",
                if pkg.tap.is_empty() {
                    "Harmonybrew".to_string()
                } else {
                    pkg.tap.clone()
                },
                p,
            ));
        if let Some(installed) = installed {
            details = details.child(kv_row(
                "已安装",
                if installed.installed_version.is_empty() {
                    "已安装".to_string()
                } else {
                    installed.installed_version.clone()
                },
                p,
            ));
        }
        if !pkg.license.is_empty() {
            details = details.child(kv_row("许可证", pkg.license.clone(), p));
        }
        if !pkg.homepage.is_empty() {
            details = details.child(kv_row("主页", pkg.homepage.clone(), p));
        }
        if pkg.installs_30d > 0 {
            details = details.child(kv_row(
                "近 30 天安装",
                format!("{} 次", pkg.installs_30d),
                p,
            ));
        }
        col = col.child(details);

        let mut dependencies = div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(6.0))
            .child(section_title("依赖", p));
        if pkg.deps.is_empty() {
            dependencies = dependencies.child(
                div()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.muted)
                    .child("没有依赖。"),
            );
        } else {
            for dependency in &pkg.deps {
                dependencies = dependencies.child(
                    div()
                        .text_size(theme::scaled(11.0))
                        .font_family("monospace")
                        .text_color(p.text)
                        .child(format!("•  {dependency}")),
                );
            }
        }
        col = col.child(dependencies);

        if installed.is_none() {
            col = col.child(
                div()
                    .flex()
                    .flex_col()
                    .gap(px(8.0))
                    .child(section_title("安装", p))
                    .child(command_block(
                        this.clone(),
                        "discover-install-command",
                        format!("brew install --{} {}", pkg.kind, pkg.full_name),
                        "在此设备安装此软件包",
                        p,
                    ))
                    .child(action_button(
                        this,
                        "discover-install",
                        "安装",
                        BtnKind::Primary,
                        !self.task_phase.is_running(),
                        p,
                        {
                            let pkg = pkg.clone();
                            move |ui, window, cx| ui.pkg_action_install(pkg.clone(), window, cx)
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
                            AfterJob::Services,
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
                            AfterJob::Services,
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
                            AfterJob::Services,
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
        if !finding.remediation_text.is_empty() {
            col = col.child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(4.0))
                    .p(px(12.0))
                    .rounded(px(9.0))
                    .bg(p.accent_soft)
                    .border_1()
                    .border_color(rgba(0x409a6a33))
                    .child(section_title("修复建议", p))
                    .child(
                        div()
                            .text_size(theme::scaled(11.0))
                            .line_height(px(16.0))
                            .text_color(p.text)
                            .whitespace_normal()
                            .child(finding.remediation_text.clone()),
                    ),
            );
        }
        if !finding.remediation_commands.is_empty() {
            col = col.child(
                div()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(5.0))
                    .child(section_title("建议执行的命令", p))
                    .children(finding.remediation_commands.iter().map(|command| {
                        let command = command.clone();
                        let fix_args = doctor_fix_args(&command);
                        let mut row = div()
                            .w_full()
                            .flex()
                            .items_center()
                            .gap(px(5.0))
                            .px(px(7.0))
                            .py(px(5.0))
                            .rounded(px(9.0))
                            .bg(p.panel_alt)
                            .border_1()
                            .border_color(p.border_soft)
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .font_family("monospace")
                                    .text_size(theme::scaled(9.8))
                                    .text_color(p.text)
                                    .whitespace_normal()
                                    .child(command.clone()),
                            )
                            .child(action_button(
                                this.clone(),
                                SharedString::from(format!("doctor-copy-{command}")),
                                "复制",
                                BtnKind::Ghost,
                                true,
                                p,
                                {
                                    let command = command.clone();
                                    move |ui, _window, cx| ui.copy_text(command.clone(), cx)
                                },
                            ));
                        if fix_args.is_some() {
                            row = row.child(action_button(
                                this.clone(),
                                SharedString::from(format!("doctor-fix-{command}")),
                                "运行修复",
                                BtnKind::Primary,
                                !self.task_phase.is_running(),
                                p,
                                {
                                    let command = command.clone();
                                    move |ui, window, cx| ui.doctor_fix(command.clone(), window, cx)
                                },
                            ));
                        }
                        row.into_any_element()
                    })),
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
        (p.error, p.error_soft, "不支持")
    } else if tier >= 3 {
        (p.error, p.error_soft, "严重")
    } else if tier == 2 {
        (p.warning, p.warning_soft, "警告")
    } else {
        (p.info, p.info_soft, "提示")
    }
}
