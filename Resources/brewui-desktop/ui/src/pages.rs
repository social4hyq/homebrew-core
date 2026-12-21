//! Page content and inspector rendering.

use crate::app::{
    AfterJob, BrewUi, InputTarget, Page, doctor_fix_args, valid_tap, valid_trust, version_text,
};
use crate::desktop::DesktopPrimaryAction;
use crate::host::{CataloguePackage, DesktopApp, LivePkg};
use crate::l10n;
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

fn desktop_badge(app: &DesktopApp, loading: bool, p: &Palette) -> (&'static str, Rgba, Rgba) {
    if app.has_update() {
        return (
            l10n::text("可更新", "Update available"),
            p.warning,
            p.warning_soft,
        );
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
    (l10n::text("可安装", "Available"), p.info, p.info_soft)
}

fn desktop_version_summary(app: &DesktopApp, loading: bool) -> String {
    if !app.formula_installed {
        return format!(
            "{} {}",
            l10n::text("目录版本", "Catalogue"),
            if app.catalogue_version.is_empty() {
                "—"
            } else {
                &app.catalogue_version
            }
        );
    }
    let formula = if app.formula_version.is_empty() {
        &app.delivered_version
    } else {
        &app.formula_version
    };
    let device = match app.installed {
        Some(true) if !app.device_version.is_empty() => app.device_version.clone(),
        Some(true) => l10n::text("已安装", "Installed").to_string(),
        Some(false) => l10n::text("未安装", "Not installed").to_string(),
        None if !app.error_detail.is_empty() => l10n::text("查询失败", "Query failed").to_string(),
        None if loading => l10n::text("查询中…", "Querying…").to_string(),
        None => l10n::text("状态未知", "Unknown").to_string(),
    };
    format!(
        "Formula {} · {} {}",
        if formula.is_empty() { "—" } else { formula },
        l10n::text("设备", "Device"),
        device
    )
}

fn desktop_primary_label(action: DesktopPrimaryAction) -> &'static str {
    match action {
        DesktopPrimaryAction::Install => l10n::text("安装", "Install"),
        DesktopPrimaryAction::InstallDevice => l10n::text("安装到设备", "Install on device"),
        DesktopPrimaryAction::Update => l10n::text("更新", "Update"),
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
        let items = self.filtered_installed();
        let selected = self.installed_selected.clone();
        let count = self.packages.len();
        let outdated = self.outdated_count();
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
                l10n::text("你的软件包", "Your Packages"),
                format!(
                    "{count} {} · {outdated} {}",
                    l10n::text("个软件包", "packages"),
                    l10n::text("个可更新", "outdated")
                ),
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
                        [l10n::text("全部", "All"), "Formulae", "Casks"],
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
                            l10n::text("✓ 隐藏依赖", "✓ Hide Dependencies")
                        } else {
                            l10n::text("隐藏依赖", "Hide Dependencies")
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
                l10n::text("全部升级", "Upgrade All")
            } else {
                l10n::text("升级搜索结果", "Upgrade Results")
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
            .child(command_block(
                this.clone(),
                "upgrades-bulk-command",
                "brew upgrade".to_string(),
                l10n::text(
                    "升级所有未固定且有新版本的软件包",
                    "Upgrade every unpinned package with a newer version",
                ),
                p,
            ))
            .child(segmented_control(
                this.clone(),
                "upgrades-scope",
                [l10n::text("全部", "All"), "Formulae", "Casks"],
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
        if self.inventory_loading && !self.inventory_loaded {
            column = column.child(skeleton_package_rows(12, 76.0, p));
        } else if items.is_empty() {
            column = column.child(empty_state(
                if self.upgrades_query.trim().is_empty() {
                    l10n::text("所有软件包都是最新的", "Everything is up to date")
                } else {
                    l10n::text("没有匹配的可用升级", "No matching upgrades")
                },
                l10n::text("可更新索引后刷新", "Update the index and refresh"),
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
        let update_index = action_button(
            this.clone(),
            "desktop-update-index",
            l10n::text("更新目录", "Update catalogue"),
            BtnKind::Secondary,
            !self.desktop_loading && !task_running,
            p,
            |ui, window, cx| {
                ui.run_write(
                    window,
                    cx,
                    l10n::text("更新桌面应用目录", "Update desktop catalogue").to_string(),
                    vec!["update".to_string(), "--quiet".to_string()],
                    AfterJob::DesktopCatalogue,
                )
            },
        );
        let summary = if self.desktop_loading && !self.desktop_loaded {
            l10n::text("正在读取桌面应用目录…", "Loading desktop catalogue…").to_string()
        } else {
            format!(
                "{} {} · {} {} · {} {} · {} {}{}{}",
                self.desktop_apps.len(),
                l10n::text("个应用", "apps"),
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
                    .child(update_index)
                    .child(refresh),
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
                "安装会先交付 Formula，再部署 HAP；Formula 与设备版本分别显示。",
                "Installation delivers the formula and then deploys the HAP; formula and device versions are shown separately.",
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
                        "添加含 OHOS Formula 的 tap，然后更新目录",
                        "Add a tap with OHOS formulae, then update the catalogue",
                    )
                } else {
                    l10n::text(
                        "调整搜索文字或状态筛选",
                        "Adjust the search text or status filter",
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
                        if let Some(action) = action {
                            let app_for_action = app.clone();
                            let kind = match action {
                                DesktopPrimaryAction::Start
                                | DesktopPrimaryAction::UpdateFormula => BtnKind::Secondary,
                                _ => BtnKind::Primary,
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
        let heading = if searching {
            l10n::text("搜索结果", "Search Results")
        } else {
            l10n::text("热门软件", "Popular Packages")
        };
        let subtitle = if searching {
            format!(
                "{} {} “{}”",
                items.len(),
                l10n::text("个软件包匹配", "packages match"),
                self.discover_applied_query.trim()
            )
        } else {
            l10n::text(
                "近 30 天安装量较高的 Formula 与 Cask",
                "Formulae and casks with the most installs in the last 30 days",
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
                        [l10n::text("全部", "All"), "Formulae", "Casks"],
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
            .child(page_header("Doctor", subtitle, p))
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
                    l10n::text("再次运行", "Run Again")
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
            column = column.child(empty_state(
                l10n::text("系统环境健康", "Environment Healthy"),
                l10n::text(
                    "brew doctor 未发现任何警告或配置问题",
                    "brew doctor found no warnings or configuration issues",
                ),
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
        let mut language_row = div().flex().items_center().gap(px(6.0));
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
        appearance = appearance.child(language_row).child(theme_row);
        let font_row = div()
            .flex()
            .flex_wrap()
            .items_center()
            .gap(px(8.0))
            .child(
                div()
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
                        "快捷键：Ctrl/Cmd +、-、0",
                        "Shortcuts: Ctrl/Cmd +, -, 0",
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
                        "Ctrl/Cmd + ` 随时展开或收起；手动收起后不会被当前任务再次打开",
                        "Ctrl/Cmd ` toggles the console; a manually hidden console stays closed for the current task",
                    )),
            );
        appearance = appearance.child(font_row).child(console_preferences);
        content = content.child(appearance);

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
        content = content.child(taps);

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
        content = content.child(trust);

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
        content = content.child(env_card);

        // Cleanup
        let mut cleanup = section_card(l10n::text("磁盘与缓存清理", "Disk and Cache Cleanup"), p);
        cleanup = cleanup.child(
            div()
                .flex()
                .items_center()
                .gap(px(8.0))
                .child(action_button(
                    this.clone(),
                    "cleanup-preview",
                    l10n::text("清理预览", "Preview Cleanup"),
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
                    l10n::text("清理旧版本与缓存", "Clean Old Versions and Caches"),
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
                    l10n::text("清理旧版本与全部缓存", "Clean Old Versions and All Caches"),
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
                ))
                .child(action_button(
                    this.clone(),
                    "brewfile-export",
                    "导出 Brewfile",
                    BtnKind::Secondary,
                    !self.task_phase.is_running(),
                    p,
                    |ui, window, cx| {
                        ui.open_save_dialog(crate::app::SaveKind::Brewfile, window, cx)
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
        if self.config_error.is_empty() && !self.config_loaded {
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
                    .child(l10n::text(
                        "BrewUI 自身由终端部署管理；可在终端用 ohos-app 更新。",
                        "BrewUI itself is deployed from the terminal with ohos-app.",
                    )),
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
                    l10n::text("重装", "Reinstall"),
                    BtnKind::Secondary,
                    !running,
                    p,
                    move |ui, window, cx| ui.pkg_action_reinstall(p2.clone(), window, cx),
                ));
                let p2 = pkg.clone();
                actions = actions.child(action_button(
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
                    move |ui, window, cx| ui.pkg_action_pin(p2.clone(), !p2.pinned, window, cx),
                ));
                let p2 = pkg.clone();
                actions = actions.child(action_button(
                    this.clone(),
                    "inspector-uninstall",
                    l10n::text("卸载", "Uninstall"),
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
                            "{} {} {}",
                            l10n::text("有", ""),
                            dependents.len(),
                            l10n::text(
                                "个已安装软件包依赖它，卸载已被阻止。",
                                "installed packages depend on it, so uninstall is blocked.",
                            )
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
        }

        // Details
        col = col.child(
            div()
                .w_full()
                .flex()
                .flex_col()
                .gap(px(6.0))
                .child(section_title(l10n::text("详情", "Details"), p))
                .child(kv_row(
                    l10n::text("已安装版本", "Installed Version"),
                    if pkg.installed_version.is_empty() {
                        "—".to_string()
                    } else {
                        pkg.installed_version.clone()
                    },
                    p,
                ))
                .child(kv_row(
                    l10n::text("最新版本", "Latest Version"),
                    if pkg.latest_version.is_empty() {
                        "—".to_string()
                    } else {
                        pkg.latest_version.clone()
                    },
                    p,
                ))
                .when(pkg.kind == "formula", |d| {
                    d.child(kv_row(
                        l10n::text("安装时间", "Installed"),
                        format_date(pkg.install_time),
                        p,
                    ))
                    .child(kv_row(
                        l10n::text("安装原因", "Reason"),
                        if pkg.installed_on_request {
                            l10n::text("主动安装", "Installed on request")
                        } else {
                            l10n::text("作为依赖安装", "Installed as a dependency")
                        },
                        p,
                    ))
                })
                .when(!pkg.tap.is_empty(), |d| {
                    d.child(kv_row(l10n::text("来源", "Source"), pkg.tap.clone(), p))
                })
                .when(pkg.poured, |d| {
                    d.child(kv_row(
                        l10n::text("安装方式", "Install Method"),
                        "Bottle",
                        p,
                    ))
                })
                .when(pkg.pinned, |d| {
                    d.child(kv_row(
                        l10n::text("状态", "Status"),
                        l10n::text("已固定版本", "Pinned"),
                        p,
                    ))
                })
                .when(pkg.deprecated, |d| {
                    d.child(kv_row(
                        l10n::text("状态", "Status"),
                        l10n::text("已弃用", "Deprecated"),
                        p,
                    ))
                })
                .when(!pkg.license.is_empty(), |d| {
                    d.child(kv_row(
                        l10n::text("许可证", "License"),
                        pkg.license.clone(),
                        p,
                    ))
                })
                .when(!pkg.homepage.is_empty(), |d| {
                    d.child(kv_row(
                        l10n::text("主页", "Homepage"),
                        pkg.homepage.clone(),
                        p,
                    ))
                })
                .when(pkg.keg_only, |d| {
                    d.child(kv_row("Keg-only", l10n::text("是", "Yes"), p))
                })
                .when(!pkg.linked_keg.is_empty(), |d| {
                    d.child(kv_row(
                        l10n::text("链接路径", "Linked Path"),
                        pkg.linked_keg.clone(),
                        p,
                    ))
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
            return empty_state(
                l10n::text("选择一个桌面应用", "Select a desktop app"),
                l10n::text(
                    "查看 Formula、设备状态与安装操作",
                    "View formula, device status and installation actions",
                ),
                p,
            )
            .into_any_element();
        };
        let task_running = self.task_phase.is_running();
        let state_loading = self.desktop_state_loading;
        let self_managed = app.is_self_managed();
        let primary = app.primary_action();
        let (badge, badge_fg, badge_bg) = desktop_badge(&app, state_loading, &p);
        let command = if app.formula_installed {
            format!("ohos-app install {} --ensure-acl", app.id)
        } else {
            format!(
                "brew install --formula {} && ohos-app install {} --ensure-acl",
                app.id, app.id
            )
        };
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
                                .child(pill(badge, badge_fg, badge_bg, None)),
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
            .child(kv_row(l10n::text("运行状态", "Running state"), running, p))
            .child(kv_row(
                l10n::text("来源", "Source"),
                if app.tap.is_empty() {
                    "—".to_string()
                } else {
                    app.tap.clone()
                },
                p,
            ));
        if !app.bundle_id.is_empty() {
            info = info.child(kv_row("Bundle ID", app.bundle_id.clone(), p));
        }
        if !app.variant.is_empty() {
            info = info.child(kv_row(
                l10n::text("默认变体", "Default variant"),
                app.variant.clone(),
                p,
            ));
        }
        if !app.license.is_empty() {
            info = info.child(kv_row(
                l10n::text("许可证", "License"),
                app.license.clone(),
                p,
            ));
        }
        if !app.deps.is_empty() {
            info = info.child(kv_row(
                l10n::text("依赖", "Dependencies"),
                app.deps.join(", "),
                p,
            ));
        }
        if !app.reason.is_empty() {
            info = info.child(kv_row(
                l10n::text("状态说明", "Status detail"),
                desktop_reason_text(&app),
                p,
            ));
        }
        col = col.child(info);

        let mut actions = div().flex().flex_wrap().items_center().gap(px(6.0));
        if let Some(action) = primary {
            let app_for_action = app.clone();
            actions = actions.child(action_button(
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
                move |ui, window, cx| ui.run_desktop_primary(app_for_action.clone(), window, cx),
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
            actions = actions.child(action_button(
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
            actions = actions.child(action_button(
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
            actions = actions.child(action_button(
                this.clone(),
                "desktop-inspector-doctor",
                l10n::text("环境诊断", "Diagnostics"),
                BtnKind::Secondary,
                !task_running,
                p,
                move |ui, window, cx| ui.diagnose_desktop(doctor_id.clone(), window, cx),
            ));
        }
        if app.homepage.starts_with("http://") || app.homepage.starts_with("https://") {
            let homepage = app.homepage.clone();
            actions = actions.child(action_button(
                this.clone(),
                "desktop-inspector-homepage",
                l10n::text("打开主页", "Homepage"),
                BtnKind::Ghost,
                true,
                p,
                move |_ui, _window, cx| {
                    cx.open_url(&homepage);
                },
            ));
        }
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
                            l10n::text("确认从设备卸载", "Confirm device uninstall")
                        } else {
                            l10n::text("从设备卸载", "Uninstall from device")
                        },
                        BtnKind::Danger,
                        !task_running && !state_loading && !self.desktop_loading,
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
            col = col.child(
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

        col = col.child(command_block(
            this.clone(),
            "desktop-inspector-command",
            command,
            l10n::text(
                "等效的终端安装命令",
                "Equivalent terminal installation command",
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
