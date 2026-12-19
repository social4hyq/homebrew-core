//! Shell rendering: sidebar, top bar, banner, console and shared widgets.

use crate::app::{BrewUi, InputTarget, Page, TaskPhase};
use crate::theme::{self, Palette};
use gpui::prelude::*;
use gpui::*;
use std::rc::Rc;
use std::sync::Arc;

type ActionCallback = Rc<dyn Fn(&mut BrewUi, &mut Window, &mut Context<BrewUi>)>;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum BtnKind {
    Primary,
    Secondary,
    Ghost,
    Danger,
}

pub(crate) fn pill(
    label: impl Into<SharedString>,
    fg: Rgba,
    bg: Rgba,
    border: Option<Rgba>,
) -> Div {
    let mut d = div()
        .px(px(7.0))
        .h(px(20.0))
        .flex()
        .items_center()
        .rounded(px(7.0))
        .text_size(px(10.0))
        .font_weight(FontWeight::MEDIUM)
        .text_color(fg)
        .bg(bg)
        .child(label.into());
    if let Some(border) = border {
        d = d.border_1().border_color(border);
    }
    d
}

pub(crate) fn action_button(
    this: Entity<BrewUi>,
    id: impl Into<ElementId>,
    label: impl Into<SharedString>,
    kind: BtnKind,
    enabled: bool,
    p: Palette,
    cb: impl Fn(&mut BrewUi, &mut Window, &mut Context<BrewUi>) + 'static,
) -> Stateful<Div> {
    let (bg, fg, border) = match kind {
        BtnKind::Primary => (p.cta, rgb(0xffffff), p.cta),
        BtnKind::Secondary => (p.panel_alt, p.accent, rgba(0x00000000)),
        BtnKind::Ghost => (rgba(0x00000000), p.muted, rgba(0x00000000)),
        BtnKind::Danger => (p.error_soft, p.error, rgba(0x00000000)),
    };
    let hover_bg = match kind {
        BtnKind::Primary => p.cta,
        BtnKind::Secondary => p.hover,
        BtnKind::Ghost => p.panel_alt,
        BtnKind::Danger => p.error_soft,
    };
    let mut d = div()
        .id(id)
        .h(px(29.0))
        .px(px(11.0))
        .flex()
        .items_center()
        .justify_center()
        .gap(px(5.0))
        .rounded(px(7.0))
        .text_size(px(12.0))
        .font_weight(FontWeight::MEDIUM)
        .text_color(if enabled { fg } else { p.dim })
        .bg(if enabled { bg } else { p.panel_alt })
        .border_1()
        .border_color(if enabled { border } else { rgba(0x00000000) })
        .whitespace_nowrap()
        .child(label.into());
    if enabled {
        let this = this.clone();
        let cb: ActionCallback = Rc::new(cb);
        d = d
            .cursor_pointer()
            .hover(move |s| s.bg(hover_bg).opacity(0.88))
            .on_click(move |_, window, cx| {
                let cb = cb.clone();
                this.update(cx, |this, cx| {
                    cb(this, window, cx);
                    cx.notify();
                });
            });
    } else {
        d = d.opacity(0.55);
    }
    d
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn input_field(
    cx: &mut Context<BrewUi>,
    window: &Window,
    target: InputTarget,
    value: &str,
    placeholder: &str,
    p: Palette,
    focus: &FocusHandle,
    width: Option<Pixels>,
) -> Stateful<Div> {
    let focused = focus.is_focused(window);
    let display = if value.is_empty() {
        placeholder.to_string()
    } else {
        value.to_string()
    };
    let color = if value.is_empty() { p.dim } else { p.text };
    let id = match target {
        InputTarget::InstalledSearch => "installed-search",
        InputTarget::UpgradesSearch => "upgrades-search",
        InputTarget::DiscoverSearch => "discover-search",
        InputTarget::Tap => "tap-input",
        InputTarget::Trust => "trust-input",
        InputTarget::BrewEnv => "brew-env-input",
    };
    let focus_click = focus.clone();
    let mut d = div()
        .id(id)
        .h(px(34.0))
        .px(px(10.0))
        .flex()
        .items_center()
        .gap(px(2.0))
        .rounded(px(7.0))
        .bg(p.panel_alt)
        .border_1()
        .border_color(if focused { p.accent } else { rgba(0x00000000) })
        .text_size(px(12.5))
        .text_color(color)
        .overflow_hidden()
        .whitespace_nowrap()
        .track_focus(focus)
        .on_key_down(cx.listener(move |this, event, window, cx| {
            this.on_input_key(target, event, window, cx);
        }))
        .on_mouse_down(
            MouseButton::Left,
            cx.listener(move |_this, _event, window, cx| {
                window.focus(&focus_click, cx);
                cx.notify();
            }),
        )
        .child(display);
    if focused {
        d = d.child(div().w(px(1.0)).h(px(15.0)).bg(p.accent));
    }
    if let Some(width) = width {
        d = d.w(width);
    } else {
        d = d.w_full();
    }
    d
}

pub(crate) fn textarea_field(
    cx: &mut Context<BrewUi>,
    window: &Window,
    value: &str,
    placeholder: &str,
    p: Palette,
    focus: &FocusHandle,
) -> Stateful<Div> {
    let focused = focus.is_focused(window);
    let display = if value.is_empty() {
        placeholder.to_string()
    } else {
        value.to_string()
    };
    let color = if value.is_empty() { p.dim } else { p.text };
    let focus_click = focus.clone();
    div()
        .id("brew-env-input")
        .h(px(110.0))
        .w_full()
        .px(px(10.0))
        .py(px(8.0))
        .rounded(px(7.0))
        .bg(p.panel_alt)
        .border_1()
        .border_color(if focused { p.accent } else { rgba(0x00000000) })
        .text_size(px(12.0))
        .font_family("monospace")
        .line_height(px(18.0))
        .text_color(color)
        .overflow_hidden()
        .track_focus(focus)
        .on_key_down(cx.listener(|this, event, window, cx| {
            this.on_input_key(InputTarget::BrewEnv, event, window, cx);
        }))
        .on_mouse_down(
            MouseButton::Left,
            cx.listener(move |_this, _event, window, cx| {
                window.focus(&focus_click, cx);
                cx.notify();
            }),
        )
        .child(display)
}

pub(crate) fn glyph(name: &str, kind: &str, p: Palette) -> Div {
    let code = name.chars().next().map(|c| c as u32).unwrap_or(0);
    let color = if kind == "cask" {
        p.cask
    } else {
        match code % 4 {
            0 => p.info,
            1 => p.success,
            2 => p.warning,
            _ => p.cask,
        }
    };
    let initials: String = name.chars().take(2).collect::<String>().to_uppercase();
    div()
        .w(px(34.0))
        .h(px(34.0))
        .flex()
        .items_center()
        .justify_center()
        .flex_none()
        .rounded(px(9.0))
        .bg(p.panel_alt)
        .border_1()
        .border_color(p.border_soft)
        .font_family("monospace")
        .text_size(px(12.0))
        .font_weight(FontWeight::BOLD)
        .text_color(color)
        .child(initials)
}

pub(crate) fn kv_row(
    label: impl Into<SharedString>,
    value: impl Into<SharedString>,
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
                .w(px(92.0))
                .flex_none()
                .text_size(px(11.0))
                .text_color(p.muted)
                .child(label.into()),
        )
        .child(
            div()
                .flex_1()
                .min_w_0()
                .text_size(px(11.5))
                .text_color(p.text)
                .whitespace_normal()
                .child(value.into()),
        )
}

pub(crate) fn section_title(title: impl Into<SharedString>, p: Palette) -> Div {
    div()
        .text_size(px(12.0))
        .font_weight(FontWeight::SEMIBOLD)
        .text_color(p.text)
        .child(title.into())
}

pub(crate) fn format_date(timestamp: f64) -> String {
    if !timestamp.is_finite() || timestamp <= 0.0 {
        return "—".to_string();
    }
    let secs = timestamp as i64;
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    let (year, month, day) = civil_from_days(days);
    format!(
        "{year:04}-{month:02}-{day:02} {:02}:{:02}",
        rem / 3600,
        (rem % 3600) / 60
    )
}

fn civil_from_days(days: i64) -> (i64, i64, i64) {
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp + if mp < 10 { 3 } else { -9 };
    (y + if m <= 2 { 1 } else { 0 }, m, d)
}

impl BrewUi {
    pub(crate) fn render_sidebar(&self, this: &Entity<BrewUi>, p: &Palette) -> AnyElement {
        let mut side = div()
            .w(px(theme::SIDEBAR_WIDTH))
            .h_full()
            .flex_none()
            .flex()
            .flex_col()
            .bg(p.sidebar)
            .border_r_1()
            .border_color(p.border_soft)
            .p(px(12.0));

        // Official BrewUI brand row: embedded app icon in the top-left tile.
        const APP_ICON: &[u8] = include_bytes!("../assets/app-icon.png");
        let icon = img(Arc::new(Image::from_bytes(
            ImageFormat::Png,
            APP_ICON.to_vec(),
        )))
        .w(px(30.0))
        .h(px(30.0));
        let logo = div()
            .w(px(34.0))
            .h(px(34.0))
            .flex()
            .items_center()
            .justify_center()
            .rounded(px(9.0))
            .bg(p.accent_soft)
            .border_1()
            .border_color(p.border_soft)
            .child(icon);
        side = side.child(
            div()
                .flex()
                .items_center()
                .gap(px(8.0))
                .px(px(4.0))
                .pt(px(4.0))
                .pb(px(12.0))
                .child(logo)
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .gap(px(1.0))
                        .child(
                            div()
                                .text_size(px(18.0))
                                .font_weight(FontWeight::BOLD)
                                .text_color(p.text)
                                .child("BrewUI"),
                        )
                        .child(
                            div()
                                .text_size(px(10.0))
                                .text_color(p.dim)
                                .child("Harmonybrew"),
                        ),
                ),
        );

        for group in ["软件包", "系统与运维"] {
            side = side.child(
                div()
                    .px(px(8.0))
                    .pt(px(8.0))
                    .pb(px(4.0))
                    .text_size(px(10.0))
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(p.dim)
                    .child(group),
            );
            for page in Page::ALL.into_iter().filter(|p| p.group() == group) {
                let selected = self.page == page;
                let label = page.title();
                let icon = match page {
                    Page::Installed => "▤",
                    Page::Upgrades => "↑",
                    Page::Discover => "⌕",
                    Page::DesktopApps => "▦",
                    Page::Services => "⚡",
                    Page::Doctor => "✓",
                    Page::Configuration => "⚙",
                };
                let mut row = div()
                    .id(SharedString::from(format!("nav-{}", label)))
                    .h(px(38.0))
                    .w_full()
                    .px(px(8.0))
                    .flex()
                    .items_center()
                    .gap(px(8.0))
                    .rounded(px(7.0))
                    .cursor_pointer()
                    .text_size(px(13.0))
                    .text_color(if selected { p.accent } else { p.muted })
                    .font_weight(if selected {
                        FontWeight::MEDIUM
                    } else {
                        FontWeight::NORMAL
                    })
                    .when(selected, |d| d.bg(p.selected))
                    .when(!selected, |d| d.hover(|s| s.bg(p.hover)))
                    .child(
                        div()
                            .w(px(20.0))
                            .flex_none()
                            .flex()
                            .justify_center()
                            .text_size(px(14.0))
                            .text_color(if selected { p.accent } else { p.dim })
                            .child(icon),
                    )
                    .child(div().flex_1().child(label));
                if page == Page::Upgrades && self.outdated_count() > 0 {
                    row = row.child(pill(
                        self.outdated_count().to_string(),
                        p.warning,
                        p.warning_soft,
                        None,
                    ));
                }
                let this_click = this.clone();
                row = row.on_click(move |_, window, cx| {
                    this_click.update(cx, |ui, cx| {
                        ui.set_page(page, window, cx);
                    });
                });
                side = side.child(row);
            }
        }

        side = side.child(div().flex_1());

        let status_color = if self.host_connected {
            p.success
        } else {
            p.warning
        };
        side = side.child(
            div()
                .w_full()
                .flex()
                .items_center()
                .gap(px(6.0))
                .px(px(8.0))
                .py(px(6.0))
                .rounded(px(7.0))
                .bg(p.panel_alt)
                .child(div().w(px(7.0)).h(px(7.0)).rounded_full().bg(status_color))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .text_size(px(11.0))
                        .text_color(if self.host_connected {
                            p.muted
                        } else {
                            p.warning
                        })
                        .overflow_hidden()
                        .whitespace_nowrap()
                        .text_ellipsis()
                        .child(if self.host_connected {
                            "执行端已连接"
                        } else {
                            "执行端未连接"
                        }),
                ),
        );

        side.into_any_element()
    }

    pub(crate) fn render_topbar(&self, _this: &Entity<BrewUi>, p: &Palette) -> AnyElement {
        let mut right = div().flex().items_center().gap(px(8.0));
        if !self.notice.is_empty() {
            right = right.child(pill(self.notice.clone(), p.accent, p.accent_soft, None));
        }
        div()
            .h(px(64.0))
            .flex_none()
            .flex()
            .items_center()
            .justify_between()
            .px(px(16.0))
            .py(px(12.0))
            .bg(p.panel)
            .border_b_1()
            .border_color(p.border_soft)
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap(px(2.0))
                    .child(
                        div()
                            .text_size(px(21.0))
                            .font_weight(FontWeight::BOLD)
                            .text_color(p.text)
                            .child(self.page.title()),
                    )
                    .child(
                        div()
                            .text_size(px(11.0))
                            .text_color(p.muted)
                            .child(self.page.subtitle()),
                    ),
            )
            .child(right)
            .into_any_element()
    }

    pub(crate) fn render_banner(&self, this: &Entity<BrewUi>, p: &Palette) -> Option<AnyElement> {
        let pkg = self.self_upgrade_package()?;
        let version = pkg.latest_version.clone();
        let command = "brew upgrade --formula brewui-desktop && ohos-app install brewui-desktop --variant basic --start";
        let upgrade = action_button(
            this.clone(),
            "self-upgrade",
            if self.task_phase.is_running() && self.task_label.contains("BrewUI") {
                "升级中…"
            } else {
                "升级并部署"
            },
            BtnKind::Primary,
            !self.task_phase.is_running(),
            *p,
            |ui, window, cx| ui.run_self_upgrade(window, cx),
        );
        let later = action_button(
            this.clone(),
            "self-upgrade-later",
            "稍后",
            BtnKind::Ghost,
            !self.task_phase.is_running(),
            *p,
            move |ui, _window, cx| {
                ui.dismissed_upgrade = ui
                    .self_upgrade_package()
                    .map(|pkg| pkg.latest_version)
                    .unwrap_or_default();
                cx.notify();
            },
        );
        let command_text = command.to_string();
        let copy = action_button(
            this.clone(),
            "self-upgrade-copy",
            "复制命令",
            BtnKind::Secondary,
            true,
            *p,
            move |ui, _window, cx| ui.copy_text(command_text.clone(), cx),
        );
        Some(
            div()
                .flex_none()
                .w_full()
                .px(px(12.0))
                .py(px(8.0))
                .flex()
                .items_center()
                .gap(px(10.0))
                .rounded(px(10.0))
                .bg(p.accent_soft)
                .border_1()
                .border_color(p.border)
                .child(
                    div()
                        .w(px(28.0))
                        .h(px(28.0))
                        .flex()
                        .items_center()
                        .justify_center()
                        .rounded(px(7.0))
                        .bg(p.panel)
                        .text_size(px(14.0))
                        .font_weight(FontWeight::BOLD)
                        .text_color(p.accent)
                        .child("↑"),
                )
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .flex_1()
                        .min_w_0()
                        .gap(px(2.0))
                        .child(
                            div()
                                .text_size(px(13.0))
                                .font_weight(FontWeight::BOLD)
                                .text_color(p.text)
                                .child(format!("BrewUI 有可用更新 · {version}")),
                        )
                        .child(
                            div()
                                .text_size(px(11.0))
                                .font_family("monospace")
                                .text_color(p.muted)
                                .overflow_hidden()
                                .whitespace_nowrap()
                                .text_ellipsis()
                                .child(format!("命令：{command}")),
                        ),
                )
                .child(copy)
                .child(later)
                .child(upgrade)
                .into_any_element(),
        )
    }

    pub(crate) fn render_console(&self, this: &Entity<BrewUi>, p: &Palette) -> AnyElement {
        let phase_color = match self.task_phase {
            TaskPhase::Running => p.brand,
            TaskPhase::Done => p.success,
            TaskPhase::Failed => p.error,
            TaskPhase::Cancelled => p.dim,
            TaskPhase::Idle => p.dim,
        };
        let phase_label = match self.task_phase {
            TaskPhase::Running => "正在运行",
            TaskPhase::Done => "已完成",
            TaskPhase::Failed => "执行失败",
            TaskPhase::Cancelled => "已取消",
            TaskPhase::Idle => "就绪",
        };
        let toggle_label = if self.console_expanded {
            "⌄ 控制台"
        } else {
            "⌃ 控制台"
        };
        let toggle = action_button(
            this.clone(),
            "console-toggle",
            toggle_label,
            BtnKind::Ghost,
            true,
            *p,
            |ui, _window, cx| {
                ui.console_expanded = !ui.console_expanded;
                cx.notify();
            },
        );
        let status = div()
            .flex()
            .items_center()
            .gap(px(5.0))
            .px(px(8.0))
            .py(px(3.0))
            .rounded(px(999.0))
            .bg(p.panel_alt)
            .child(div().w(px(6.0)).h(px(6.0)).rounded_full().bg(phase_color))
            .child(
                div()
                    .text_size(px(11.0))
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(p.muted)
                    .child(phase_label),
            );
        let mut header = div()
            .h(px(theme::CONSOLE_HEADER_HEIGHT))
            .flex_none()
            .flex()
            .items_center()
            .gap(px(8.0))
            .px(px(8.0))
            .bg(p.panel)
            .child(toggle)
            .child(status);
        header = header.child(
            div()
                .flex_1()
                .min_w_0()
                .overflow_hidden()
                .whitespace_nowrap()
                .text_ellipsis()
                .text_size(px(11.0))
                .text_color(p.dim)
                .child(self.task_label.clone()),
        );
        if self.task_phase.is_running() {
            header = header.child(action_button(
                this.clone(),
                "console-cancel",
                "取消任务",
                BtnKind::Danger,
                true,
                *p,
                |ui, window, cx| ui.cancel_write(window, cx),
            ));
        }
        let text_for_copy = self.console_text.clone();
        header = header.child(action_button(
            this.clone(),
            "console-copy",
            "复制",
            BtnKind::Secondary,
            !self.console_text.is_empty(),
            *p,
            move |ui, _window, cx| ui.copy_text(text_for_copy.clone(), cx),
        ));

        let mut console = div()
            .flex_none()
            .w_full()
            .flex()
            .flex_col()
            .rounded(px(10.0))
            .bg(p.panel)
            .border_1()
            .border_color(p.border)
            .overflow_hidden()
            .child(header);
        if self.console_expanded {
            let output = if self.console_text.is_empty() {
                "暂无输出".to_string()
            } else {
                self.console_text.clone()
            };
            console = console.child(
                div()
                    .id("console-output")
                    .h(px(theme::CONSOLE_OUTPUT_HEIGHT))
                    .w_full()
                    .overflow_y_scroll()
                    .px(px(12.0))
                    .py(px(12.0))
                    .bg(p.terminal)
                    .font_family("monospace")
                    .text_size(px(12.0))
                    .line_height(px(18.0))
                    .text_color(if self.console_text.is_empty() {
                        p.muted
                    } else {
                        p.code_default
                    })
                    .whitespace_normal()
                    .child(output),
            );
        }
        console.into_any_element()
    }
}

impl Render for BrewUi {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.observe_window_bounds(window, cx);
        if !self.started {
            self.startup(window, cx);
        }
        let p = self.palette(window);
        let this = cx.entity();
        let banner = self.render_banner(&this, &p);
        let main_view = self.render_page_main(window, cx);
        let inspector = self.render_inspector(window, cx);

        let mut body = div().flex().flex_1().min_h_0().w_full().child(
            div()
                .flex()
                .flex_col()
                .flex_1()
                .min_w_0()
                .h_full()
                .child(main_view),
        );
        if let Some(inspector) = inspector {
            body = body.child(
                div()
                    .w(px(theme::INSPECTOR_WIDTH))
                    .h_full()
                    .flex_none()
                    .flex()
                    .flex_col()
                    .bg(p.sidebar)
                    .border_l_1()
                    .border_color(p.border_soft)
                    .child(inspector),
            );
        }

        let page_card = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .w_full()
            .rounded(px(14.0))
            .bg(p.panel)
            .border_1()
            .border_color(p.border)
            .overflow_hidden()
            .child(self.render_topbar(&this, &p))
            .child(body);

        let mut main_col = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_w_0()
            .h_full()
            .bg(p.bg)
            .p(px(12.0))
            .gap(px(10.0));
        if let Some(banner) = banner {
            main_col = main_col.child(banner);
        }
        main_col = main_col
            .child(page_card)
            .child(self.render_console(&this, &p));

        div()
            .size_full()
            .flex()
            .bg(p.bg)
            .text_color(p.text)
            .text_size(px(13.0))
            .overflow_hidden()
            .child(self.render_sidebar(&this, &p))
            .child(main_col)
    }
}
