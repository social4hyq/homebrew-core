//! Shell rendering: sidebar, top bar, banner, console and shared widgets.

use crate::app::{BrewUi, InputTarget, Page, TaskPhase};
use crate::commands::CommandAction;
use crate::console::compact_console_layout;
use crate::edit::TextEditState;
use crate::l10n;
use crate::layout::PanelKind;
use crate::terminal::{AnsiColor, AnsiSpan};
use crate::theme::{self, Palette};
use gpui::prelude::*;
use gpui::*;
use std::collections::BTreeSet;
use std::ops::Range;
use std::rc::Rc;
use std::time::Duration;

type ActionCallback = Rc<dyn Fn(&mut BrewUi, &mut Window, &mut Context<BrewUi>)>;
type TitlebarAction = Rc<dyn Fn(&mut Window, &mut App)>;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum BtnKind {
    Primary,
    Secondary,
    Ghost,
    Danger,
}

fn console_color(color: AnsiColor, p: &Palette) -> Rgba {
    match color {
        AnsiColor::Default => p.text,
        AnsiColor::Indexed(0) => p.dim,
        AnsiColor::Indexed(1 | 9) => p.error,
        AnsiColor::Indexed(2 | 10) => p.success,
        AnsiColor::Indexed(3 | 11) => p.warning,
        AnsiColor::Indexed(4 | 12) => p.info,
        AnsiColor::Indexed(5 | 13) => p.accent,
        AnsiColor::Indexed(6 | 14) => p.info,
        AnsiColor::Indexed(7) => p.text,
        AnsiColor::Indexed(8) => p.muted,
        AnsiColor::Indexed(15) => p.text,
        AnsiColor::Indexed(index) => {
            let hue = (f32::from(index) * 47.0) % 360.0;
            hsla(hue / 360.0, 0.65, 0.55, 1.0).into()
        }
        AnsiColor::Rgb(red, green, blue) => Rgba {
            r: f32::from(red) / 255.0,
            g: f32::from(green) / 255.0,
            b: f32::from(blue) / 255.0,
            a: 1.0,
        },
    }
}

fn console_highlights(
    spans: &[AnsiSpan],
    selection: Option<Range<usize>>,
    text_len: usize,
    p: &Palette,
) -> Vec<(Range<usize>, HighlightStyle)> {
    let mut boundaries = BTreeSet::from([0, text_len]);
    let mut offset = 0;
    for span in spans {
        boundaries.insert(offset);
        offset += span.text.len();
        boundaries.insert(offset.min(text_len));
    }
    if let Some(selection) = &selection {
        boundaries.insert(selection.start);
        boundaries.insert(selection.end);
    }
    let boundaries: Vec<usize> = boundaries.into_iter().collect();
    let mut highlights = Vec::with_capacity(boundaries.len().saturating_sub(1));
    let mut span_index = 0;
    let mut span_start = 0;
    for bounds in boundaries.windows(2) {
        let range = bounds[0]..bounds[1];
        while span_index < spans.len() && range.start >= span_start + spans[span_index].text.len() {
            span_start += spans[span_index].text.len();
            span_index += 1;
        }
        let mut style = spans
            .get(span_index)
            .filter(|span| range.start < span_start + span.text.len())
            .map(|span| HighlightStyle {
                font_weight: span.style.bold.then_some(FontWeight::SEMIBOLD),
                fade_out: span.style.dim.then_some(0.45),
                color: (span.style.color != AnsiColor::Default)
                    .then(|| console_color(span.style.color, p).into()),
                ..Default::default()
            })
            .unwrap_or_default();
        if selection
            .as_ref()
            .is_some_and(|selection| selection.contains(&range.start))
        {
            style.background_color = Some(p.selected.into());
        }
        highlights.push((range, style));
    }
    highlights
}

pub(crate) fn pill(
    label: impl Into<SharedString>,
    fg: Rgba,
    bg: Rgba,
    border: Option<Rgba>,
) -> Div {
    let mut d = div()
        .px(px(7.0))
        .h(px(18.0))
        .flex()
        .items_center()
        .rounded_full()
        .text_size(theme::scaled(9.5))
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
    let label = label.into();
    let (bg, fg, border) = match kind {
        BtnKind::Primary => (p.cta, p.on_accent, p.cta),
        BtnKind::Secondary => (p.panel_alt, p.text, p.border),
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
        .role(Role::Button)
        .aria_label(label.clone())
        .h(theme::scaled(28.0))
        .px(px(10.0))
        .flex()
        .items_center()
        .justify_center()
        .gap(px(5.0))
        .rounded(px(6.0))
        .text_size(theme::scaled(12.0))
        .font_weight(FontWeight::MEDIUM)
        .text_color(if enabled { fg } else { p.dim })
        .bg(if enabled { bg } else { p.panel_alt })
        .border_1()
        .border_color(if enabled { border } else { rgba(0x00000000) })
        .whitespace_nowrap()
        .child(label);
    if enabled {
        d = d
            .when(kind == BtnKind::Primary, |d| {
                d.bg(linear_gradient(
                    135.0,
                    linear_color_stop(p.cta, 0.0),
                    linear_color_stop(p.accent, 1.0),
                ))
                .shadow(vec![
                    BoxShadow::new(px(0.0), px(4.0), p.shadow.into()).blur_radius(px(10.0)),
                ])
            })
            .cursor_pointer()
            .focusable()
            .focus_visible(move |style| style.border_color(p.accent).bg(hover_bg));
        if kind == BtnKind::Primary {
            d = d.hover(move |s| s.opacity(0.9));
        } else {
            d = d.hover(move |s| s.bg(hover_bg).opacity(0.88));
        }
        let this = this.clone();
        let cb: ActionCallback = Rc::new(cb);
        d = d.on_click(move |_, window, cx| {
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

fn editor_text(
    cx: &mut Context<BrewUi>,
    id: &'static str,
    target: InputTarget,
    display: String,
    edit: TextEditState,
    focused: bool,
    caret_height: Pixels,
    window: &Window,
    p: Palette,
) -> Div {
    let highlights = edit
        .selection_range(&display)
        .map(|range| {
            (
                range,
                HighlightStyle {
                    background_color: Some(p.selected.into()),
                    ..Default::default()
                },
            )
        })
        .into_iter()
        .collect::<Vec<_>>();
    let text = StyledText::new(display).with_default_highlights(&window.text_style(), highlights);
    let text_layout = text.layout().clone();
    let down_layout = text_layout.clone();
    let move_layout = text_layout.clone();
    let mut editor = div()
        .relative()
        .w_full()
        .on_mouse_down(
            MouseButton::Left,
            cx.listener(move |this, event: &MouseDownEvent, _window, cx| {
                let index = down_layout
                    .index_for_position(event.position)
                    .unwrap_or_else(|index| index);
                this.click_input(target, index, event.modifiers.shift, cx);
            }),
        )
        .on_mouse_move(
            cx.listener(move |this, event: &MouseMoveEvent, _window, cx| {
                let index = move_layout
                    .index_for_position(event.position)
                    .unwrap_or_else(|index| index);
                this.drag_input(target, index, cx);
            }),
        )
        .child(InteractiveText::new(
            SharedString::from(format!("{id}-text")),
            text,
        ));
    if focused {
        editor = editor.child(
            canvas(
                move |_, _, _| {},
                move |_, _, window, _| {
                    if let Some(origin) = text_layout.position_for_index(edit.cursor) {
                        window.paint_quad(fill(
                            Bounds::new(origin, size(px(1.0), caret_height)),
                            p.accent,
                        ));
                    }
                },
            )
            .absolute()
            .size_full(),
        );
    }
    editor
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn input_field(
    cx: &mut Context<BrewUi>,
    window: &Window,
    target: InputTarget,
    value: &str,
    edit: TextEditState,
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
    let role = match target {
        InputTarget::InstalledSearch
        | InputTarget::UpgradesSearch
        | InputTarget::DiscoverSearch
        | InputTarget::DesktopSearch => Role::SearchInput,
        _ => Role::TextInput,
    };
    let id = match target {
        InputTarget::InstalledSearch => "installed-search",
        InputTarget::UpgradesSearch => "upgrades-search",
        InputTarget::DiscoverSearch => "discover-search",
        InputTarget::DesktopSearch => "desktop-search",
        InputTarget::Tap => "tap-input",
        InputTarget::Trust => "trust-input",
        InputTarget::BrewEnv => "brew-env-input",
        InputTarget::SavePath => "save-path-input",
    };
    let focus_click = focus.clone();
    let mut d = div()
        .id(id)
        .role(role)
        .aria_label(placeholder)
        .aria_placeholder(placeholder)
        .aria_value(value)
        .h(theme::scaled(30.0))
        .px(px(10.0))
        .flex()
        .items_center()
        .gap(px(2.0))
        .rounded(px(7.0))
        .bg(p.panel_alt)
        .border_1()
        .border_color(if focused { p.accent } else { p.border })
        .text_size(theme::scaled(12.5))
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
        .child(editor_text(
            cx,
            id,
            target,
            display,
            edit,
            focused,
            theme::scaled(15.0),
            window,
            p,
        ));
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
    edit: TextEditState,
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
        .role(Role::MultilineTextInput)
        .aria_label(placeholder)
        .aria_placeholder(placeholder)
        .aria_value(value)
        .h(px(110.0))
        .w_full()
        .px(px(10.0))
        .py(px(8.0))
        .rounded(px(7.0))
        .bg(p.panel_alt)
        .border_1()
        .border_color(if focused { p.accent } else { p.border })
        .text_size(theme::scaled(12.0))
        .font_family("monospace")
        .line_height(theme::scaled(18.0))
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
        .child(editor_text(
            cx,
            "brew-env-input",
            InputTarget::BrewEnv,
            display,
            edit,
            focused,
            theme::scaled(18.0),
            window,
            p,
        ))
}

pub(crate) fn segmented_control<const N: usize>(
    this: Entity<BrewUi>,
    id: &str,
    labels: [&'static str; N],
    active: usize,
    p: Palette,
    on_select: impl Fn(&mut BrewUi, usize, &mut Context<BrewUi>) + 'static,
) -> Div {
    let on_select: Rc<dyn Fn(&mut BrewUi, usize, &mut Context<BrewUi>)> = Rc::new(on_select);
    let mut control = div()
        .flex_none()
        .flex()
        .items_center()
        .gap(px(2.0))
        .p(px(2.0))
        .rounded(px(7.0))
        .bg(p.panel_alt);
    for (index, label) in labels.into_iter().enumerate() {
        let callback = on_select.clone();
        control = control.child(action_button(
            this.clone(),
            SharedString::from(format!("{id}-{index}")),
            label,
            if index == active {
                BtnKind::Primary
            } else {
                BtnKind::Ghost
            },
            true,
            p,
            move |ui, _window, cx| callback(ui, index, cx),
        ));
    }
    control
}

pub(crate) fn page_header(title: &str, subtitle: String, p: Palette) -> Div {
    div()
        .w_full()
        .flex()
        .flex_col()
        .gap(px(4.0))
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
                .child(subtitle),
        )
}

pub(crate) fn command_block(
    this: Entity<BrewUi>,
    id: &str,
    command: String,
    summary: &str,
    p: Palette,
) -> Div {
    let command_copy = command.clone();
    div()
        .w_full()
        .flex()
        .flex_col()
        .rounded(px(6.0))
        .border_1()
        .border_color(p.border)
        .overflow_hidden()
        .child(
            div()
                .w_full()
                .h(theme::scaled(30.0))
                .flex()
                .items_center()
                .gap(px(6.0))
                .px(px(10.0))
                .bg(p.panel_alt)
                .child(
                    div()
                        .text_size(theme::scaled(10.0))
                        .text_color(p.muted)
                        .child(l10n::text(">_  终端命令", ">_  Terminal Command")),
                )
                .child(div().flex_1())
                .child(action_button(
                    this,
                    SharedString::from(format!("{id}-copy")),
                    l10n::text("复制", "Copy"),
                    BtnKind::Ghost,
                    true,
                    p,
                    move |ui, _window, cx| ui.copy_text(command_copy.clone(), cx),
                )),
        )
        .child(
            div()
                .w_full()
                .px(px(12.0))
                .py(px(10.0))
                .bg(p.panel)
                .font_family("monospace")
                .text_size(theme::scaled(11.0))
                .text_color(p.text)
                .whitespace_normal()
                .child(command),
        )
        .child(
            div()
                .w_full()
                .px(px(12.0))
                .py(px(7.0))
                .bg(p.panel_alt)
                .text_size(theme::scaled(10.0))
                .text_color(p.muted)
                .child(summary.to_string()),
        )
}

fn panel_resize_handle(
    this: Entity<BrewUi>,
    id: &'static str,
    panel: PanelKind,
    p: Palette,
) -> Stateful<Div> {
    div()
        .id(id)
        .role(Role::Splitter)
        .aria_label(match panel {
            PanelKind::Sidebar => l10n::text("调整侧栏宽度", "Resize sidebar"),
            PanelKind::Inspector => l10n::text("调整详情栏宽度", "Resize inspector"),
        })
        .w(px(7.0))
        .h_full()
        .flex_none()
        .flex()
        .justify_center()
        .cursor(CursorStyle::ResizeLeftRight)
        .on_mouse_down(MouseButton::Left, move |event, _window, cx| {
            this.update(cx, |ui, cx| {
                ui.start_panel_resize(panel, f32::from(event.position.x), cx);
            });
        })
        .child(div().w(px(1.0)).h_full().bg(p.border_soft))
}

pub(crate) fn glyph(_name: &str, kind: &str, p: Palette) -> Div {
    let color = if kind == "cask" { p.info } else { p.accent };
    div()
        .w(px(44.0))
        .h(px(44.0))
        .flex()
        .items_center()
        .justify_center()
        .flex_none()
        .rounded(px(10.0))
        .border_1()
        .border_color(color)
        .text_size(theme::scaled(22.0))
        .text_color(color)
        .child("▣")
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
                .w(px(100.0))
                .flex_none()
                .text_size(theme::scaled(11.0))
                .text_color(p.muted)
                .child(label.into()),
        )
        .child(
            div()
                .flex_1()
                .min_w_0()
                .text_size(theme::scaled(11.5))
                .text_color(p.text)
                .whitespace_normal()
                .child(value.into()),
        )
}

pub(crate) fn section_title(title: impl Into<SharedString>, p: Palette) -> Div {
    div()
        .text_size(theme::scaled(12.0))
        .font_weight(FontWeight::SEMIBOLD)
        .text_color(p.text)
        .child(title.into())
}

pub(crate) fn skeleton_bar(width: f32, height: f32, p: Palette) -> Div {
    div()
        .w(px(width))
        .h(px(height))
        .rounded(px((height * 0.4).clamp(3.0, 8.0)))
        .bg(p.skeleton)
}

pub(crate) fn skeleton_bar_soft(width: f32, height: f32, p: Palette) -> Div {
    div()
        .w(px(width))
        .h(px(height))
        .rounded(px((height * 0.4).clamp(3.0, 8.0)))
        .bg(p.skeleton_soft)
}

pub(crate) fn skeleton_package_rows(rows: usize, row_height: f32, p: Palette) -> AnyElement {
    const NAME_WIDTHS: [f32; 6] = [148.0, 206.0, 118.0, 176.0, 232.0, 134.0];
    const DESC_WIDTHS: [f32; 6] = [238.0, 172.0, 264.0, 198.0, 150.0, 224.0];
    let mut list = div().flex().flex_col().flex_1().min_h_0().w_full();
    for i in 0..rows {
        list = list.child(
            div()
                .h(px(row_height))
                .w_full()
                .flex()
                .items_center()
                .gap(px(9.0))
                .px(px(12.0))
                .border_b_1()
                .border_color(p.border_soft)
                .child(
                    div()
                        .w(px(34.0))
                        .h(px(34.0))
                        .flex_none()
                        .rounded(px(9.0))
                        .bg(p.skeleton),
                )
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap(px(6.0))
                        .child(skeleton_bar(NAME_WIDTHS[i % NAME_WIDTHS.len()], 10.0, p))
                        .child(skeleton_bar_soft(
                            DESC_WIDTHS[i % DESC_WIDTHS.len()],
                            8.0,
                            p,
                        )),
                )
                .child(skeleton_bar(42.0, 9.0, p)),
        );
    }
    skeleton_shimmer("skeleton-package-shimmer", list)
}

pub(crate) fn skeleton_plain_rows(rows: usize, row_height: f32, p: Palette) -> AnyElement {
    const NAME_WIDTHS: [f32; 5] = [132.0, 186.0, 108.0, 164.0, 210.0];
    const DESC_WIDTHS: [f32; 5] = [232.0, 168.0, 252.0, 190.0, 144.0];
    let mut list = div().flex().flex_col().flex_1().min_h_0().w_full();
    for i in 0..rows {
        list = list.child(
            div()
                .h(px(row_height))
                .w_full()
                .flex()
                .items_center()
                .gap(px(10.0))
                .px(px(12.0))
                .border_b_1()
                .border_color(p.border_soft)
                .child(
                    div()
                        .w(px(7.0))
                        .h(px(7.0))
                        .flex_none()
                        .rounded_full()
                        .bg(p.skeleton),
                )
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap(px(6.0))
                        .child(skeleton_bar(NAME_WIDTHS[i % NAME_WIDTHS.len()], 10.0, p))
                        .child(skeleton_bar_soft(
                            DESC_WIDTHS[i % DESC_WIDTHS.len()],
                            8.0,
                            p,
                        )),
                )
                .child(skeleton_bar(30.0, 8.0, p)),
        );
    }
    skeleton_shimmer("skeleton-plain-shimmer", list)
}

pub(crate) fn skeleton_inspector(p: Palette) -> AnyElement {
    let mut details = div()
        .w_full()
        .flex()
        .flex_col()
        .gap(px(10.0))
        .p(px(12.0))
        .rounded(px(9.0))
        .bg(p.panel_alt)
        .border_1()
        .border_color(p.border_soft);
    for width in [176.0, 142.0, 198.0, 156.0] {
        details = details.child(
            div()
                .flex()
                .items_center()
                .gap(px(10.0))
                .child(skeleton_bar(64.0, 8.0, p))
                .child(skeleton_bar_soft(width, 8.0, p)),
        );
    }
    skeleton_shimmer(
        "skeleton-inspector-shimmer",
        div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(12.0))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(9.0))
                    .child(
                        div()
                            .w(px(36.0))
                            .h(px(36.0))
                            .flex_none()
                            .rounded(px(10.0))
                            .bg(p.skeleton),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap(px(6.0))
                            .child(skeleton_bar(132.0, 13.0, p))
                            .child(skeleton_bar_soft(86.0, 8.0, p)),
                    ),
            )
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap(px(6.0))
                    .child(skeleton_bar_soft(252.0, 8.0, p))
                    .child(skeleton_bar_soft(204.0, 8.0, p)),
            )
            .child(details)
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(6.0))
                    .child(skeleton_bar(72.0, 28.0, p))
                    .child(skeleton_bar(72.0, 28.0, p)),
            ),
    )
}

pub(crate) fn skeleton_report_lines(p: Palette) -> AnyElement {
    skeleton_shimmer(
        "skeleton-report-shimmer",
        div()
            .w_full()
            .flex()
            .flex_col()
            .gap(px(9.0))
            .child(skeleton_bar_soft(246.0, 9.0, p))
            .child(skeleton_bar_soft(198.0, 9.0, p))
            .child(skeleton_bar_soft(228.0, 9.0, p))
            .child(skeleton_bar_soft(164.0, 9.0, p)),
    )
}

fn skeleton_shimmer(id: &'static str, el: Div) -> AnyElement {
    el.with_animation(
        id,
        Animation::new(Duration::from_millis(950)).repeat_synced(),
        move |el, delta| {
            let wave = (delta * std::f32::consts::PI).sin();
            el.opacity(0.68 + 0.32 * wave)
        },
    )
    .into_any_element()
}

fn titlebar_button(
    id: &'static str,
    label: &'static str,
    danger: bool,
    p: Palette,
    on_click: impl Fn(&mut Window, &mut App) + 'static,
) -> Stateful<Div> {
    let on_click: TitlebarAction = Rc::new(on_click);
    div()
        .id(id)
        .role(Role::Button)
        .aria_label(match id {
            "win-min" => l10n::text("最小化窗口", "Minimize window"),
            "win-max" => l10n::text("最大化或还原窗口", "Maximize or restore window"),
            "win-close" => l10n::text("关闭窗口", "Close window"),
            _ => label,
        })
        .focusable()
        .w(px(34.0))
        .h(theme::scaled(28.0))
        .flex()
        .items_center()
        .justify_center()
        .rounded(px(7.0))
        .text_size(theme::scaled(15.0))
        .font_weight(FontWeight::MEDIUM)
        .text_color(p.muted)
        .cursor_pointer()
        .hover(move |s| {
            if danger {
                s.bg(p.error_soft).text_color(p.error)
            } else {
                s.bg(p.hover).text_color(p.text)
            }
        })
        .child(label)
        .on_click(move |_, window, cx| on_click(window, cx))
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
            .id("main-navigation")
            .role(Role::Navigation)
            .aria_label(l10n::text("主导航", "Main navigation"))
            .w(px(self.sidebar_width))
            .h_full()
            .flex_none()
            .flex()
            .flex_col()
            .gap(px(4.0))
            .bg(p.sidebar)
            .border_r_1()
            .border_color(p.border_soft)
            .px(px(8.0))
            .py(px(8.0))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(10.0))
                    .px(px(8.0))
                    .py(px(8.0))
                    .mb(px(6.0))
                    .child(
                        img(std::sync::Arc::new(Image::from_bytes(
                            ImageFormat::Png,
                            include_bytes!("../assets/app-icon.png").to_vec(),
                        )))
                        .w(px(32.0))
                        .h(px(32.0)),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap(px(1.0))
                            .child(
                                div()
                                    .text_size(theme::scaled(18.0))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(p.text)
                                    .child("BrewUI"),
                            )
                            .child(
                                div()
                                    .text_size(theme::scaled(9.0))
                                    .text_color(p.muted)
                                    .child("Homebrew for HarmonyOS"),
                            ),
                    ),
            );

        for page in [
            Page::Installed,
            Page::Upgrades,
            Page::Discover,
            Page::DesktopApps,
            Page::Services,
            Page::Doctor,
            Page::Configuration,
        ] {
            let selected = self.page == page;
            let label = page.title();
            let icon = match page {
                Page::Installed => "▣",
                Page::Upgrades => "↑",
                Page::Discover => "⌕",
                Page::DesktopApps => "▦",
                Page::Services => "≡",
                Page::Doctor => "✚",
                Page::Configuration => "⚙",
            };
            let mut row = div()
                .id(SharedString::from(format!("nav-{}", label)))
                .role(Role::Tab)
                .aria_label(label)
                .aria_selected(selected)
                .focusable()
                .focus_visible(move |style| style.bg(p.hover).border_color(p.accent))
                .h(px(36.0))
                .w_full()
                .px(px(8.0))
                .flex()
                .items_center()
                .gap(px(8.0))
                .rounded(px(6.0))
                .cursor_pointer()
                .text_size(theme::scaled(13.0))
                .text_color(if selected { p.accent } else { p.text })
                .when(selected, |d| d.bg(p.selected))
                .when(!selected, |d| d.hover(|s| s.bg(p.hover)))
                .child(
                    div()
                        .w(px(20.0))
                        .flex_none()
                        .flex()
                        .justify_center()
                        .text_size(theme::scaled(15.0))
                        .text_color(if selected { p.accent } else { p.muted })
                        .child(icon),
                )
                .child(div().flex_1().child(label));
            if page == Page::Upgrades && self.outdated_count() > 0 {
                row = row.child(pill(
                    self.outdated_count().to_string(),
                    p.on_accent,
                    p.accent,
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
        side.child(div().flex_1()).into_any_element()
    }

    pub(crate) fn render_topbar(
        &self,
        _this: &Entity<BrewUi>,
        window: &mut Window,
        cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let mut right = div().flex().items_center().gap(px(8.0));
        if !self.notice.is_empty() {
            right = right.child(pill(self.notice.clone(), p.accent, p.accent_soft, None));
        }
        match self.page {
            Page::Installed => {
                right = right.child(input_field(
                    cx,
                    window,
                    InputTarget::InstalledSearch,
                    &self.installed_query,
                    self.input_edit(InputTarget::InstalledSearch),
                    self.page
                        .search_placeholder()
                        .unwrap_or_else(|| l10n::text("搜索", "Search")),
                    *p,
                    &self.installed_search_focus,
                    Some(px(250.0)),
                ));
            }
            Page::Upgrades => {
                right = right.child(input_field(
                    cx,
                    window,
                    InputTarget::UpgradesSearch,
                    &self.upgrades_query,
                    self.input_edit(InputTarget::UpgradesSearch),
                    self.page
                        .search_placeholder()
                        .unwrap_or_else(|| l10n::text("搜索", "Search")),
                    *p,
                    &self.upgrades_search_focus,
                    Some(px(250.0)),
                ));
            }
            Page::DesktopApps => {
                right = right.child(input_field(
                    cx,
                    window,
                    InputTarget::DesktopSearch,
                    &self.desktop_query,
                    self.input_edit(InputTarget::DesktopSearch),
                    self.page
                        .search_placeholder()
                        .unwrap_or_else(|| l10n::text("搜索", "Search")),
                    *p,
                    &self.desktop_search_focus,
                    Some(px(250.0)),
                ));
            }
            Page::Discover => {
                right = right.child(input_field(
                    cx,
                    window,
                    InputTarget::DiscoverSearch,
                    &self.discover_query,
                    self.input_edit(InputTarget::DiscoverSearch),
                    self.page
                        .search_placeholder()
                        .unwrap_or_else(|| l10n::text("搜索", "Search")),
                    *p,
                    &self.discover_search_focus,
                    Some(px(250.0)),
                ));
            }
            _ => {}
        }
        right = right
            .child(action_button(
                _this.clone(),
                "command-palette-open",
                l10n::text("命令", "Commands"),
                BtnKind::Ghost,
                true,
                *p,
                |ui, window, cx| ui.open_command_palette(false, window, cx),
            ))
            .child(div().w(px(1.0)).h(px(18.0)).bg(p.border_soft))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(2.0))
                    .child(titlebar_button(
                        "win-min",
                        "−",
                        false,
                        *p,
                        |window, _cx| window.minimize_window(),
                    ))
                    .child(titlebar_button(
                        "win-max",
                        "□",
                        false,
                        *p,
                        |window, _cx| window.zoom_window(),
                    ))
                    .child(titlebar_button(
                        "win-close",
                        "×",
                        true,
                        *p,
                        |_window, cx| cx.quit(),
                    )),
            );
        div()
            .h(px(52.0))
            .flex_none()
            .flex()
            .items_center()
            .justify_between()
            .gap(px(16.0))
            .px(px(16.0))
            .bg(p.panel)
            .border_b_1()
            .border_color(p.border_soft)
            .child(
                div()
                    .id("topbar-title-drag")
                    .flex_1()
                    .flex()
                    .flex_col()
                    .gap(px(1.0))
                    .window_control_area(WindowControlArea::Drag)
                    .on_mouse_down(MouseButton::Left, |event, window, cx| {
                        if event.click_count == 2 {
                            window.zoom_window();
                            window.prevent_default();
                            cx.stop_propagation();
                        }
                    })
                    .child(
                        div()
                            .text_size(theme::scaled(15.0))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(p.text)
                            .child(self.page.title()),
                    )
                    .child(
                        div()
                            .text_size(theme::scaled(10.0))
                            .text_color(p.muted)
                            .child(self.page.subtitle()),
                    ),
            )
            .child(
                div()
                    .id("topbar-drag")
                    .flex_1()
                    .min_w_0()
                    .h_full()
                    .window_control_area(WindowControlArea::Drag)
                    .on_mouse_down(MouseButton::Left, |event, window, cx| {
                        if event.click_count == 2 {
                            window.zoom_window();
                            window.prevent_default();
                            cx.stop_propagation();
                        }
                    }),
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
                l10n::text("升级中…", "Upgrading…")
            } else {
                l10n::text("升级并部署", "Upgrade and Deploy")
            },
            BtnKind::Primary,
            !self.task_phase.is_running(),
            *p,
            |ui, window, cx| ui.run_self_upgrade(window, cx),
        );
        let later = action_button(
            this.clone(),
            "self-upgrade-later",
            l10n::text("稍后", "Later"),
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
            l10n::text("复制命令", "Copy Command"),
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
                .rounded(px(12.0))
                .bg(linear_gradient(
                    120.0,
                    linear_color_stop(p.accent_soft, 0.0),
                    linear_color_stop(p.brand_soft, 1.0),
                ))
                .border_1()
                .border_color(p.border)
                .shadow(vec![
                    BoxShadow::new(px(0.0), px(4.0), p.shadow.into()).blur_radius(px(14.0)),
                ])
                .child(
                    div()
                        .w(px(28.0))
                        .h(theme::scaled(28.0))
                        .flex()
                        .items_center()
                        .justify_center()
                        .rounded(px(7.0))
                        .bg(p.panel)
                        .text_size(theme::scaled(14.0))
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
                                .text_size(theme::scaled(13.0))
                                .font_weight(FontWeight::BOLD)
                                .text_color(p.text)
                                .child(format!(
                                    "{} · {version}",
                                    l10n::text("BrewUI 有可用更新", "BrewUI update available")
                                )),
                        )
                        .child(
                            div()
                                .text_size(theme::scaled(11.0))
                                .font_family("monospace")
                                .text_color(p.muted)
                                .overflow_hidden()
                                .whitespace_nowrap()
                                .text_ellipsis()
                                .child(format!("{}: {command}", l10n::text("命令", "Command"))),
                        ),
                )
                .child(copy)
                .child(later)
                .child(upgrade)
                .into_any_element(),
        )
    }

    pub(crate) fn render_console(
        &self,
        this: &Entity<BrewUi>,
        window: &Window,
        p: &Palette,
    ) -> AnyElement {
        let compact = compact_console_layout(f32::from(window.viewport_size().width));
        let selected_phase = self
            .console_history
            .selected()
            .map(|job| job.phase)
            .unwrap_or(self.task_phase);
        let phase_color = match selected_phase {
            TaskPhase::Running => p.brand,
            TaskPhase::Done => p.success,
            TaskPhase::Failed => p.error,
            TaskPhase::Cancelled => p.dim,
            TaskPhase::Idle => p.dim,
        };
        let phase_label = match selected_phase {
            TaskPhase::Running => l10n::text("正在运行", "Running"),
            TaskPhase::Done => l10n::text("已完成", "Completed"),
            TaskPhase::Failed => l10n::text("执行失败", "Failed"),
            TaskPhase::Cancelled => l10n::text("已取消", "Cancelled"),
            TaskPhase::Idle => l10n::text("就绪", "Ready"),
        };
        let status = div()
            .id("console-status")
            .role(Role::Status)
            .aria_label(phase_label)
            .flex_none()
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
                    .text_size(theme::scaled(11.0))
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(p.muted)
                    .child(phase_label),
            );
        let task_label = self
            .console_history
            .selected()
            .map(|job| job.label.clone())
            .unwrap_or_else(|| {
                if self.task_label.is_empty() {
                    l10n::text("Homebrew 控制台", "Homebrew Console").to_string()
                } else {
                    self.task_label.clone()
                }
            });
        let mut summary = div()
            .id("console-summary")
            .flex_1()
            .min_w_0()
            .flex()
            .items_center()
            .gap(px(10.0))
            .child(status)
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .overflow_hidden()
                    .whitespace_nowrap()
                    .text_ellipsis()
                    .font_family("monospace")
                    .text_size(theme::scaled(11.0))
                    .text_color(p.dim)
                    .child(task_label),
            );
        if !self.console_expanded {
            let this_click = this.clone();
            summary = summary.cursor_pointer().on_click(move |_, _window, cx| {
                this_click.update(cx, |ui, cx| ui.toggle_console(cx));
            });
        }

        let mut header = div()
            .h(theme::scaled(theme::CONSOLE_HEADER_HEIGHT))
            .flex_none()
            .flex()
            .items_center()
            .gap(px(8.0))
            .px(px(16.0))
            .bg(p.panel)
            .child(summary);
        if self.task_phase.is_running() {
            header = header.child(action_button(
                this.clone(),
                "console-cancel",
                l10n::text("取消任务", "Cancel Task"),
                BtnKind::Danger,
                true,
                *p,
                |ui, window, cx| ui.cancel_write(window, cx),
            ));
        }
        if self.console_expanded {
            header = header
                .child(action_button(
                    this.clone(),
                    "console-export",
                    if self.console_exporting {
                        l10n::text("导出中…", "Exporting…")
                    } else {
                        l10n::text("导出", "Export")
                    },
                    BtnKind::Secondary,
                    !self.console_exporting && !self.console_text.is_empty(),
                    *p,
                    |ui, window, cx| {
                        ui.open_save_dialog(crate::app::SaveKind::ConsoleLog, window, cx)
                    },
                ))
                .child(action_button(
                    this.clone(),
                    "console-copy",
                    l10n::text("复制", "Copy"),
                    BtnKind::Secondary,
                    !self.console_text.is_empty(),
                    *p,
                    move |ui, _window, cx| ui.copy_console_selection(cx),
                ));
            if !compact {
                header = header.child(action_button(
                    this.clone(),
                    "console-select-all",
                    l10n::text("全选", "Select All"),
                    BtnKind::Secondary,
                    !self.console_text.is_empty(),
                    *p,
                    move |ui, window, cx| {
                        window.focus(&ui.console_focus.clone(), cx);
                        ui.select_all_console(cx);
                    },
                ));
            }
            header = header.child(action_button(
                this.clone(),
                "console-clear",
                l10n::text("清空", "Clear"),
                BtnKind::Secondary,
                self.console_history
                    .jobs
                    .iter()
                    .any(|job| !job.phase.is_running()),
                *p,
                |ui, _window, cx| ui.clear_console(cx),
            ));
        }
        header = header.child(
            action_button(
                this.clone(),
                "console-toggle",
                if self.console_expanded {
                    l10n::text("收起控制台 ⌄", "Hide Console ⌄")
                } else {
                    l10n::text("展开控制台 ⌃", "Show Console ⌃")
                },
                BtnKind::Ghost,
                true,
                *p,
                |ui, _window, cx| ui.toggle_console(cx),
            )
            .aria_expanded(self.console_expanded),
        );

        let mut console = div()
            .flex_none()
            .w_full()
            .flex()
            .flex_col()
            .bg(p.panel)
            .border_t_1()
            .border_color(p.border)
            .shadow(vec![
                BoxShadow::new(px(0.0), px(4.0), p.shadow.into()).blur_radius(px(16.0)),
            ])
            .overflow_hidden()
            .child(header);
        if self.console_expanded && !self.console_history.jobs.is_empty() {
            let mut tabs = div()
                .id("console-job-tabs")
                .role(Role::TabList)
                .aria_label(l10n::text("任务历史", "Task history"))
                .h(px(34.0))
                .flex_none()
                .flex()
                .items_center()
                .gap(px(6.0))
                .overflow_x_scroll()
                .px(px(12.0))
                .py(px(4.0))
                .bg(p.panel)
                .border_b_1()
                .border_color(p.border_soft);
            for (index, job) in self.console_history.jobs.iter().enumerate() {
                let selected = self.console_history.selected == job.id;
                let status = match job.phase {
                    TaskPhase::Running => "●",
                    TaskPhase::Done => "✓",
                    TaskPhase::Failed => "×",
                    TaskPhase::Cancelled => "■",
                    TaskPhase::Idle => "·",
                };
                let id = job.id.clone();
                tabs = tabs.child(
                    action_button(
                        this.clone(),
                        SharedString::from(format!("console-job-{index}")),
                        format!("{status} {}", job.label),
                        if selected {
                            BtnKind::Secondary
                        } else {
                            BtnKind::Ghost
                        },
                        true,
                        *p,
                        move |ui, _window, cx| ui.select_console_job(id.clone(), cx),
                    )
                    .role(Role::Tab)
                    .aria_selected(selected),
                );
                if !job.phase.is_running() {
                    let dismiss_id = job.id.clone();
                    tabs = tabs.child(action_button(
                        this.clone(),
                        SharedString::from(format!("console-job-dismiss-{index}")),
                        "×",
                        BtnKind::Ghost,
                        true,
                        *p,
                        move |ui, _window, cx| ui.dismiss_console_job(dismiss_id.clone(), cx),
                    ));
                }
            }
            console = console.child(tabs);
        }
        if self.console_expanded {
            let this_resize = this.clone();
            console = console.child(
                div()
                    .id("console-resize-handle")
                    .role(Role::Splitter)
                    .aria_label(l10n::text("调整控制台高度", "Resize console"))
                    .h(px(8.0))
                    .w_full()
                    .flex()
                    .items_center()
                    .justify_center()
                    .cursor(CursorStyle::ResizeUpDown)
                    .bg(p.panel)
                    .on_mouse_down(MouseButton::Left, move |event, _window, cx| {
                        this_resize.update(cx, |ui, cx| {
                            ui.start_console_resize(f32::from(event.position.y), cx)
                        });
                    })
                    .child(div().w(px(36.0)).h(px(3.0)).rounded_full().bg(p.border)),
            );
            let output = if self.console_text.is_empty() {
                l10n::text(
                    "暂无任务输出\n执行 Homebrew 命令后，输出会显示在这里。",
                    "No task output yet\nRun a Homebrew command to see its output here.",
                )
                .to_string()
            } else {
                self.console_text.clone()
            };
            let selection = self.console_selection().map(|selection| selection.range());
            let output_for_a11y = output.clone();
            let this_down = this.clone();
            let this_move = this.clone();
            let text = StyledText::new(output).with_default_highlights(
                &window.text_style(),
                console_highlights(&self.console_spans, selection, self.console_text.len(), p),
            );
            let text_layout = text.layout().clone();
            let down_layout = text_layout.clone();
            let content = InteractiveText::new("console-interactive-text", text).into_any_element();
            console = console.child(
                div()
                    .id("console-output")
                    .role(Role::Terminal)
                    .aria_label(l10n::text("控制台输出", "Console output"))
                    .aria_value(output_for_a11y)
                    .track_focus(&self.console_focus)
                    .on_mouse_down(MouseButton::Left, move |event, window, cx| {
                        let anchor = down_layout
                            .index_for_position(event.position)
                            .unwrap_or_else(|index| index);
                        this_down.update(cx, |ui, cx| {
                            ui.start_console_selection(anchor, window, cx);
                        });
                    })
                    .on_mouse_move(move |event, _window, cx| {
                        let head = text_layout
                            .index_for_position(event.position)
                            .unwrap_or_else(|index| index);
                        this_move.update(cx, |ui, cx| ui.update_console_selection(head, cx));
                    })
                    .h(px(self.console_height))
                    .w_full()
                    .min_w_0()
                    .overflow_y_scroll()
                    .track_scroll(&self.console_scroll)
                    .px(px(12.0))
                    .py(px(12.0))
                    .bg(p.elevated)
                    .border_t_1()
                    .border_color(p.border_soft)
                    .font_family("monospace")
                    .text_size(theme::scaled(12.0))
                    .line_height(theme::scaled(18.0))
                    .text_color(if self.console_text.is_empty() {
                        p.muted
                    } else {
                        p.text
                    })
                    .whitespace_normal()
                    .child(content),
            );
        }
        console.into_any_element()
    }

    fn render_save_dialog(
        &self,
        this: &Entity<BrewUi>,
        window: &Window,
        cx: &mut Context<Self>,
        p: &Palette,
    ) -> Option<AnyElement> {
        let kind = self.save_dialog?;
        let (title, subtitle) = match kind {
            crate::app::SaveKind::ConsoleLog => (
                l10n::text("导出控制台日志", "Export Console Log"),
                l10n::text(
                    "选择用户目录内的保存位置，宿主会创建所需目录。",
                    "Choose a path inside your home folder; missing folders are created.",
                ),
            ),
            crate::app::SaveKind::Brewfile => (
                l10n::text("保存 Brewfile", "Save Brewfile"),
                l10n::text(
                    "选择用户目录内的目标文件，先前的文件会被覆盖。",
                    "Choose a destination inside your home folder; an existing file will be replaced.",
                ),
            ),
        };
        let input = input_field(
            cx,
            window,
            InputTarget::SavePath,
            &self.save_path,
            self.input_edit(InputTarget::SavePath),
            l10n::text("保存路径", "Destination path"),
            *p,
            &self.save_focus,
            None,
        );
        let mut panel = div()
            .id("save-dialog-panel")
            .w(px(520.0))
            .flex()
            .flex_col()
            .gap(px(10.0))
            .p(px(16.0))
            .rounded(px(12.0))
            .bg(p.elevated)
            .border_1()
            .border_color(p.border)
            .shadow(vec![
                BoxShadow::new(px(0.0), px(12.0), p.shadow.into()).blur_radius(px(32.0)),
            ])
            .on_mouse_down(MouseButton::Left, |_event, _window, cx| {
                cx.stop_propagation();
            })
            .child(page_header(title, subtitle.to_string(), *p))
            .child(input);
        if !self.save_error.is_empty() {
            panel = panel.child(
                div()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.error)
                    .child(self.save_error.clone()),
            );
        }
        panel = panel.child(
            div()
                .flex()
                .justify_end()
                .gap(px(8.0))
                .child(action_button(
                    this.clone(),
                    "save-dialog-cancel",
                    l10n::text("取消", "Cancel"),
                    BtnKind::Secondary,
                    true,
                    *p,
                    |ui, _window, cx| ui.cancel_save_dialog(cx),
                ))
                .child(action_button(
                    this.clone(),
                    "save-dialog-confirm",
                    l10n::text("保存", "Save"),
                    BtnKind::Primary,
                    !self.save_path.trim().is_empty(),
                    *p,
                    |ui, window, cx| ui.submit_save_dialog(window, cx),
                )),
        );
        let this_close = this.clone();
        Some(
            div()
                .id("save-dialog-overlay")
                .absolute()
                .size_full()
                .bg(rgba(0x00000055))
                .on_mouse_down(MouseButton::Left, move |_event, _window, cx| {
                    this_close.update(cx, |ui, cx| ui.cancel_save_dialog(cx));
                })
                .child(
                    div()
                        .size_full()
                        .flex()
                        .items_center()
                        .justify_center()
                        .child(panel),
                )
                .into_any_element(),
        )
    }

    fn render_command_palette(&self, this: &Entity<BrewUi>, p: &Palette) -> Option<AnyElement> {
        if !self.command_palette_open {
            return None;
        }
        let mut panel = div()
            .id("command-palette-panel")
            .track_focus(&self.command_palette_focus)
            .w(px(480.0))
            .max_h(px(580.0))
            .flex()
            .flex_col()
            .gap(px(7.0))
            .p(px(16.0))
            .rounded(px(12.0))
            .bg(p.elevated)
            .border_1()
            .border_color(p.border)
            .shadow(vec![
                BoxShadow::new(px(0.0), px(12.0), p.shadow.into()).blur_radius(px(32.0)),
            ])
            .on_mouse_down(MouseButton::Left, |_event, _window, cx| {
                cx.stop_propagation();
            });
        if self.command_palette_shortcuts {
            panel = panel.child(page_header(
                l10n::text("键盘快捷键", "Keyboard Shortcuts"),
                l10n::text(
                    "所有页面均可通过键盘完成主要操作",
                    "Complete the main workflows with the keyboard",
                )
                .to_string(),
                *p,
            ));
            for (shortcut, description) in [
                (
                    "Ctrl/Cmd K",
                    l10n::text("打开命令面板", "Open the command palette"),
                ),
                ("Ctrl/Cmd R", l10n::text("刷新全部数据", "Refresh all data")),
                (
                    "Ctrl/Cmd F",
                    l10n::text("聚焦当前页面搜索框", "Focus the current search field"),
                ),
                (
                    "Ctrl/Cmd `",
                    l10n::text("展开或收起控制台", "Toggle the console"),
                ),
                (
                    "Ctrl/Cmd + / - / 0",
                    l10n::text(
                        "放大、缩小、恢复字体",
                        "Increase, decrease or reset font size",
                    ),
                ),
                ("Ctrl/Cmd 1…7", l10n::text("切换页面", "Switch pages")),
                (
                    "Ctrl/Cmd A / C / X / V",
                    l10n::text("全选、复制、剪切、粘贴", "Select all, copy, cut and paste"),
                ),
                (
                    "方向键 / Home / End",
                    l10n::text(
                        "移动光标；按住 Shift 扩展选区",
                        "Move the cursor; hold Shift to extend the selection",
                    ),
                ),
                (
                    "Esc / Enter / ↑ / ↓",
                    l10n::text(
                        "关闭面板、执行命令、选择命令",
                        "Close, execute and navigate commands",
                    ),
                ),
            ] {
                panel = panel.child(
                    div()
                        .flex()
                        .items_center()
                        .gap(px(12.0))
                        .child(
                            div()
                                .w(px(180.0))
                                .flex_none()
                                .font_family("monospace")
                                .text_size(theme::scaled(11.0))
                                .text_color(p.accent)
                                .child(shortcut),
                        )
                        .child(
                            div()
                                .flex_1()
                                .text_size(theme::scaled(11.5))
                                .text_color(p.text)
                                .child(description),
                        ),
                );
            }
        } else {
            panel = panel.child(page_header(
                l10n::text("命令面板", "Command Palette"),
                l10n::text(
                    "刷新、Brewfile、清理、文档、反馈与快捷键",
                    "Refresh, Brewfile, cleanup, documentation, feedback and shortcuts",
                )
                .to_string(),
                *p,
            ));
            for (index, action) in CommandAction::ALL.into_iter().enumerate() {
                let label = if action.shortcut().is_empty() {
                    action.label().to_string()
                } else {
                    format!("{}  ·  {}", action.label(), action.shortcut())
                };
                panel = panel.child(action_button(
                    this.clone(),
                    SharedString::from(format!("command-action-{index}")),
                    label,
                    if index == self.command_palette_index {
                        BtnKind::Secondary
                    } else {
                        BtnKind::Ghost
                    },
                    true,
                    *p,
                    move |ui, window, cx| ui.run_command(action, window, cx),
                ));
            }
            panel = panel.child(
                div()
                    .pt(px(5.0))
                    .text_size(theme::scaled(10.0))
                    .text_color(p.dim)
                    .child(l10n::text(
                        "↑↓ 选择 · Enter 执行 · Esc 关闭",
                        "↑↓ Select · Enter Run · Esc Close",
                    )),
            );
        }
        let this_close = this.clone();
        Some(
            div()
                .id("command-palette-overlay")
                .absolute()
                .size_full()
                .bg(rgba(0x00000055))
                .on_mouse_down(MouseButton::Left, move |_event, window, cx| {
                    this_close.update(cx, |ui, cx| ui.close_command_palette(window, cx));
                })
                .child(
                    div()
                        .size_full()
                        .flex()
                        .items_center()
                        .justify_center()
                        .child(panel),
                )
                .into_any_element(),
        )
    }
}

impl Render for BrewUi {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        theme::set_font_scale(self.font_scale);
        self.observe_window_bounds(window, cx);
        if !self.started {
            self.startup(window, cx);
        }
        if window.focused(cx).is_none() {
            let focus = self.root_focus.clone();
            window.focus(&focus, cx);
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
            body = body
                .child(panel_resize_handle(
                    this.clone(),
                    "inspector-resize-handle",
                    PanelKind::Inspector,
                    p,
                ))
                .child(
                    div()
                        .w(px(self.inspector_width))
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

        let mut main_col = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_w_0()
            .min_h_0()
            .h_full()
            .bg(p.panel)
            .child(self.render_topbar(&this, window, cx, &p));
        if let Some(banner) = banner {
            main_col = main_col.child(div().px(px(16.0)).py(px(8.0)).child(banner));
        }
        main_col = main_col
            .child(body)
            .child(self.render_console(&this, window, &p));
        let command_palette = self.render_command_palette(&this, &p);
        let save_dialog = self.render_save_dialog(&this, window, cx, &p);

        let mut root = div()
            .size_full()
            .tab_group()
            .track_focus(&self.root_focus)
            .flex()
            .bg(p.bg)
            .text_color(p.text)
            .text_size(theme::scaled(13.0))
            .on_key_down(cx.listener(|this, event, window, cx| {
                this.on_global_key(event, window, cx);
            }))
            .on_mouse_move(cx.listener(|this, event: &MouseMoveEvent, _window, cx| {
                this.update_console_resize(f32::from(event.position.y), cx);
                this.update_panel_resize(f32::from(event.position.x), cx);
            }))
            .on_mouse_up(
                MouseButton::Left,
                cx.listener(|this, _event, _window, cx| {
                    this.finish_console_resize(cx);
                    this.finish_panel_resize(cx);
                    this.finish_console_selection();
                    this.finish_input_drag();
                }),
            )
            .overflow_hidden()
            .child(self.render_sidebar(&this, &p))
            .child(panel_resize_handle(
                this.clone(),
                "sidebar-resize-handle",
                PanelKind::Sidebar,
                p,
            ))
            .child(main_col);
        if let Some(command_palette) = command_palette {
            root = root.child(command_palette);
        }
        if let Some(save_dialog) = save_dialog {
            root = root.child(save_dialog);
        }
        root
    }
}
