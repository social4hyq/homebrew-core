//! Shell rendering: sidebar, top bar, banner, console and shared widgets.

use crate::app::{BrewUi, GpuiMenuEntry, InputTarget, Page, TaskPhase, UiMenuAction};
use crate::commands::{CommandAction, filter_commands};
use crate::console::highlight_boundaries;
use crate::edit::TextEditState;
use crate::icons;
use crate::l10n;
use crate::layout::PanelKind;
use crate::terminal::{AnsiColor, AnsiSpan};
use crate::theme::{self, Palette};
use gpui::prelude::*;
use gpui::*;
use std::ops::Range;
use std::rc::Rc;
use std::time::Duration;

type ActionCallback = Rc<dyn Fn(&mut BrewUi, &mut Window, &mut Context<BrewUi>)>;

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
    text: &str,
    colored: bool,
    p: &Palette,
) -> Vec<(Range<usize>, HighlightStyle)> {
    let boundaries = highlight_boundaries(spans, selection.as_ref(), text);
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
                font_weight: (colored && span.style.bold).then_some(FontWeight::SEMIBOLD),
                fade_out: (colored && span.style.dim).then_some(0.45),
                color: (colored && span.style.color != AnsiColor::Default)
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
        BtnKind::Primary => (p.cta, p.on_cta, p.cta),
        BtnKind::Secondary => (p.panel_alt, p.text, p.border),
        BtnKind::Ghost => (rgba(0x00000000), p.muted, rgba(0x00000000)),
        BtnKind::Danger => (p.error_soft, p.error, rgba(0x00000000)),
    };
    let hover_bg = match kind {
        BtnKind::Primary => p.cta_hover,
        BtnKind::Secondary | BtnKind::Ghost | BtnKind::Danger => p.hover,
    };
    let disabled_bg = match kind {
        BtnKind::Primary | BtnKind::Secondary => p.panel_alt,
        BtnKind::Ghost | BtnKind::Danger => rgba(0x00000000),
    };
    let mut d = div()
        .id(id)
        .role(Role::Button)
        .aria_label(label.clone())
        .self_start()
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
        .bg(if enabled { bg } else { disabled_bg })
        .border_1()
        .border_color(if enabled { border } else { rgba(0x00000000) })
        .whitespace_nowrap()
        .child(label);
    if enabled {
        d = d
            .hover(move |s| s.bg(hover_bg))
            .cursor_pointer()
            .focusable()
            .focus_visible(move |style| style.border_color(p.accent).bg(hover_bg));
        let this = this.clone();
        let cb: ActionCallback = Rc::new(cb);
        d = d.on_click(move |_, window, cx| {
            let cb = cb.clone();
            this.update(cx, |this, cx| {
                cb(this, window, cx);
                cx.notify();
            });
        });
    }
    d
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn toolbar_icon_button(
    this: Entity<BrewUi>,
    id: impl Into<ElementId>,
    icon_bytes: &'static [u8],
    aria_label: &str,
    enabled: bool,
    p: Palette,
    cb: impl Fn(&mut BrewUi, &mut Window, &mut Context<BrewUi>) + 'static,
) -> Stateful<Div> {
    let aria_label: SharedString = aria_label.to_string().into();
    let mut d = div()
        .id(id)
        .role(Role::Button)
        .aria_label(aria_label)
        .self_start()
        .w(theme::scaled(28.0))
        .h(theme::scaled(28.0))
        .flex()
        .items_center()
        .justify_center()
        .rounded(px(6.0))
        .bg(rgba(0x00000000))
        .child(icons::icon(
            icon_bytes,
            16.0,
            if enabled { p.muted } else { p.dim },
        ));
    if enabled {
        d = d
            .cursor_pointer()
            .focusable()
            .focus_visible(move |style| style.bg(p.hover).border_color(p.accent))
            .hover(move |s| s.bg(p.hover))
            .on_mouse_down(MouseButton::Left, move |_event, _window, cx| {
                cx.stop_propagation();
            });
        let cb: ActionCallback = Rc::new(cb);
        d = d.on_click(move |_, window, cx| {
            let cb = cb.clone();
            this.update(cx, |this, cx| {
                cb(this, window, cx);
                cx.notify();
            });
        });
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
        .text_align(TextAlign::Left)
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
    input_field_inner(
        cx,
        window,
        target,
        value,
        edit,
        placeholder,
        p,
        focus,
        width,
        false,
    )
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn search_input(
    cx: &mut Context<BrewUi>,
    window: &Window,
    target: InputTarget,
    value: &str,
    edit: TextEditState,
    placeholder: &str,
    p: Palette,
    focus: &FocusHandle,
    width: Option<Pixels>,
) -> Div {
    let icon = div()
        .absolute()
        .left(px(9.0))
        .top(px(7.0))
        .child(icons::icon(icons::SEARCH, 15.0, p.muted));
    div()
        .relative()
        .w(width.unwrap_or(px(250.0)))
        .flex_none()
        .child(
            input_field_inner(
                cx,
                window,
                target,
                value,
                edit,
                placeholder,
                p,
                focus,
                Some(width.unwrap_or(px(250.0))),
                true,
            )
            .w_full(),
        )
        .child(icon)
}

#[allow(clippy::too_many_arguments)]
fn input_field_inner(
    cx: &mut Context<BrewUi>,
    window: &Window,
    target: InputTarget,
    value: &str,
    edit: TextEditState,
    placeholder: &str,
    p: Palette,
    focus: &FocusHandle,
    width: Option<Pixels>,
    search_icon: bool,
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
        InputTarget::CommandSearch => "command-search-input",
        InputTarget::BrewfilePath => "brewfile-path-input",
    };
    let focus_click = focus.clone();
    let mut d = div()
        .id(id)
        .role(role)
        .aria_label(placeholder)
        .aria_placeholder(placeholder)
        .aria_value(value)
        .h(theme::scaled(30.0))
        .pl(px(if search_icon { 30.0 } else { 10.0 }))
        .pr(px(10.0))
        .flex()
        .items_center()
        .text_align(TextAlign::Left)
        .gap(px(2.0))
        .rounded(px(7.0))
        .bg(p.elevated)
        .border_1()
        .border_color(if focused { p.cta } else { p.border })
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
        .bg(p.elevated)
        .border_1()
        .border_color(if focused { p.cta } else { p.border })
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

fn compact_console_layout_for_console(viewport_width: f32) -> bool {
    crate::console::compact_console_layout(viewport_width)
}

#[allow(clippy::too_many_arguments)]
fn console_tool_button(
    this: Entity<BrewUi>,
    id: impl Into<ElementId>,
    icon_bytes: &'static [u8],
    text: Option<&'static str>,
    aria_label: &str,
    enabled: bool,
    p: Palette,
    cb: impl Fn(&mut BrewUi, &mut Window, &mut Context<BrewUi>) + 'static,
) -> Stateful<Div> {
    let aria_label: SharedString = aria_label.to_string().into();
    let fg = if enabled { p.muted } else { p.dim };
    let mut d = div()
        .id(id)
        .role(Role::Button)
        .aria_label(aria_label)
        .self_start()
        .h(theme::scaled(28.0))
        .px(px(if text.is_some() { 8.0 } else { 6.0 }))
        .flex()
        .items_center()
        .justify_center()
        .gap(px(5.0))
        .rounded(px(5.0))
        .text_size(theme::scaled(11.5))
        .text_color(fg)
        .bg(rgba(0x00000000))
        .child(icons::icon(icon_bytes, 14.5, fg));
    if let Some(text) = text {
        d = d.child(text);
    }
    if enabled {
        d = d
            .cursor_pointer()
            .focusable()
            .focus_visible(move |style| style.border_color(p.accent))
            .hover(move |s| s.bg(p.hover))
            .on_mouse_down(MouseButton::Left, |_event, _window, cx| {
                cx.stop_propagation();
            });
        let cb: ActionCallback = Rc::new(cb);
        d = d.on_click(move |_, window, cx| {
            let cb = cb.clone();
            this.update(cx, |this, cx| {
                cb(this, window, cx);
                cx.notify();
            });
        });
    }
    d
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
    let seg_width = |label: &str| {
        let text_w: f32 = label
            .chars()
            .map(|c| if c.is_ascii() { 7.4 } else { 13.0 })
            .sum();
        (text_w + 24.0).max(56.0)
    };
    let widths: Vec<f32> = labels.iter().map(|label| seg_width(label)).collect();
    let total_w: f32 =
        widths.iter().sum::<f32>() + 2.0 * (labels.len().saturating_sub(1)) as f32 + 4.0;
    let mut control = div()
        .self_start()
        .w(px(total_w))
        .flex_none()
        .flex()
        .items_center()
        .gap(px(2.0))
        .p(px(2.0))
        .rounded(px(7.0))
        .bg(p.panel_alt);
    for (index, label) in labels.into_iter().enumerate() {
        let selected = index == active;
        let callback = on_select.clone();
        let this_seg = this.clone();
        control = control.child(
            div()
                .id(SharedString::from(format!("{id}-{index}")))
                .role(Role::Tab)
                .aria_label(label)
                .aria_selected(selected)
                .focusable()
                .focus_visible(move |style| style.border_color(p.accent))
                .h(theme::scaled(24.0))
                .w(px(widths[index]))
                .flex_none()
                .flex()
                .items_center()
                .justify_center()
                .rounded(px(5.0))
                .text_size(theme::scaled(12.0))
                .font_weight(FontWeight::MEDIUM)
                .text_color(if selected { p.on_cta } else { p.text })
                .bg(if selected { p.cta } else { rgba(0x00000000) })
                .when(!selected, |d| d.hover(|s| s.bg(p.hover)))
                .cursor_pointer()
                .child(label)
                .on_click(move |_, _window, cx| {
                    let callback = callback.clone();
                    this_seg.update(cx, |ui, cx| {
                        callback(ui, index, cx);
                        cx.notify();
                    });
                }),
        );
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
    copied: bool,
    command: String,
    summary: &str,
    p: Palette,
) -> Div {
    let command_copy = command.clone();
    let block_id = id.to_string();
    let copy_label = if copied {
        l10n::text("已复制", "Copied")
    } else {
        l10n::text("复制", "Copy")
    };
    let copy_fg = if copied { p.cta } else { p.muted };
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
                .child(icons::icon(icons::COMMAND, 13.0, p.muted))
                .child(
                    div()
                        .text_size(theme::scaled(11.0))
                        .text_color(p.muted)
                        .child(if command.contains('\n') {
                            l10n::text("多条终端命令", "Terminal commands")
                        } else {
                            l10n::text("终端命令", "Terminal Command")
                        }),
                )
                .child(div().flex_1())
                .child(
                    div()
                        .id(SharedString::from(format!("{id}-copy")))
                        .role(Role::Button)
                        .aria_label(copy_label)
                        .focusable()
                        .cursor_pointer()
                        .flex()
                        .items_center()
                        .gap(px(4.0))
                        .h(px(24.0))
                        .px(px(6.0))
                        .rounded(px(4.0))
                        .hover(move |s| s.bg(p.hover))
                        .child(icons::icon(icons::COPY, 12.0, copy_fg))
                        .child(
                            div()
                                .text_size(theme::scaled(11.0))
                                .text_color(copy_fg)
                                .child(copy_label),
                        )
                        .on_click(move |_, _window, cx| {
                            this.update(cx, |ui, cx| {
                                ui.copy_command_block(block_id.clone(), command_copy.clone(), cx);
                            });
                        }),
                ),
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
    let color = if kind == "cask" { p.info } else { p.brand };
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
    kv_row_sized(label, value, p, 100.0)
}

pub(crate) fn kv_row_sized(
    label: impl Into<SharedString>,
    value: impl Into<SharedString>,
    p: Palette,
    label_width: f32,
) -> Div {
    div()
        .w_full()
        .flex()
        .items_start()
        .gap(px(8.0))
        .py(px(3.0))
        .child(
            div()
                .w(px(label_width))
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

/// Day-only date used by package detail metadata (official BrewUI uses `.medium` date style).
pub(crate) fn format_date_day(timestamp: f64) -> String {
    if !timestamp.is_finite() || timestamp <= 0.0 {
        return "—".to_string();
    }
    let days = (timestamp as i64).div_euclid(86_400);
    let (year, month, day) = civil_from_days(days);
    format!("{year:04}-{month:02}-{day:02}")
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
    pub(crate) fn render_gpui_menubar(
        &self,
        this: &Entity<BrewUi>,
        _window: &mut Window,
        cx: &mut Context<Self>,
        p: &Palette,
    ) -> AnyElement {
        let sections = self.gpui_menu_sections();
        let mut left = div().flex().items_center().gap(px(2.0));
        for (idx, (title, _)) in sections.iter().enumerate() {
            let active = self.open_menu == Some(idx);
            let hover_bg = p.hover;
            let this_click = this.clone();
            let this_hover = this.clone();
            left = left.child(
                div()
                    .id(("brewui-menu-trigger", idx))
                    .px(px(10.0))
                    .py(px(4.0))
                    .rounded(px(5.0))
                    .text_size(theme::scaled(12.5))
                    .text_color(p.text)
                    .when(active, |s| s.bg(p.hover))
                    .hover(move |s| s.bg(hover_bg))
                    .cursor_pointer()
                    .on_mouse_down(MouseButton::Left, move |_event, _window, cx| {
                        this_click.update(cx, |ui, cx| {
                            ui.open_menu = if ui.open_menu == Some(idx) {
                                None
                            } else {
                                Some(idx)
                            };
                            cx.notify();
                        });
                        cx.stop_propagation();
                    })
                    .on_hover(move |hovered, _window, cx| {
                        if *hovered {
                            this_hover.update(cx, |ui, cx| {
                                if ui.open_menu.is_some() && ui.open_menu != Some(idx) {
                                    ui.open_menu = Some(idx);
                                    cx.notify();
                                }
                            });
                        }
                    })
                    .child(*title),
            );
        }

        let drag_spacer = div()
            .id("brewui-menubar-drag")
            .flex_1()
            .h_full()
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, event: &MouseDownEvent, window, cx| {
                    if this.open_menu.is_some() {
                        this.open_menu = None;
                        cx.notify();
                    }
                    this.on_titlebar_mouse_down(event, window, cx);
                }),
            );

        let hover_bg = p.hover;
        let controls = div()
            .id("brewui-gpui-controls")
            .flex()
            .items_center()
            .gap(px(2.0))
            .child(
                div()
                    .id("brewui-win-min")
                    .w(px(34.0))
                    .h(px(26.0))
                    .rounded(px(6.0))
                    .flex()
                    .items_center()
                    .justify_center()
                    .text_color(p.text)
                    .hover(move |s| s.bg(hover_bg))
                    .cursor_pointer()
                    .on_mouse_down(MouseButton::Left, |_event, window, cx| {
                        window.minimize_window();
                        cx.stop_propagation();
                    })
                    .child(icons::icon(icons::WINDOW_MINIMIZE, 12.0, p.text)),
            )
            .child(
                div()
                    .id("brewui-win-zoom")
                    .w(px(34.0))
                    .h(px(26.0))
                    .rounded(px(6.0))
                    .flex()
                    .items_center()
                    .justify_center()
                    .text_color(p.text)
                    .hover(move |s| s.bg(hover_bg))
                    .cursor_pointer()
                    .on_mouse_down(MouseButton::Left, |_event, window, cx| {
                        window.zoom_window();
                        cx.stop_propagation();
                    })
                    .child(icons::icon(icons::WINDOW_MAXIMIZE, 12.0, p.text)),
            )
            .child(
                div()
                    .id("brewui-win-close")
                    .group("brewui-close")
                    .w(px(34.0))
                    .h(px(26.0))
                    .rounded(px(6.0))
                    .flex()
                    .items_center()
                    .justify_center()
                    .text_color(p.text)
                    .hover(|s| s.bg(rgb(0xe81123)).text_color(rgb(0xffffff)))
                    .cursor_pointer()
                    .on_mouse_down(MouseButton::Left, |_event, _window, cx| {
                        cx.quit();
                        cx.stop_propagation();
                    })
                    .child(
                        icons::icon(icons::WINDOW_CLOSE, 12.0, p.text)
                            .group_hover("brewui-close", |s| s.text_color(rgb(0xffffff))),
                    ),
            );

        div()
            .id("brewui-gpui-menubar")
            .w_full()
            .h(px(34.0))
            .flex_none()
            .flex()
            .items_center()
            .justify_between()
            .px(px(6.0))
            .bg(p.sidebar)
            .border_b_1()
            .border_color(p.border_soft)
            .child(left)
            .child(drag_spacer)
            .child(controls)
            .into_any_element()
    }

    pub(crate) fn render_gpui_menu_overlay(
        &self,
        this: &Entity<BrewUi>,
        _window: &mut Window,
        _cx: &mut Context<Self>,
        p: &Palette,
    ) -> Option<AnyElement> {
        let idx = self.open_menu?;
        let sections = self.gpui_menu_sections();
        let (_, entries) = sections.get(idx)?;

        let mut panel = div()
            .id("brewui-gpui-menu-panel")
            .absolute()
            .top(px(36.0))
            .left(px(6.0 + (idx as f32) * 48.0))
            .min_w(px(228.0))
            .p(px(5.0))
            .rounded(px(9.0))
            .bg(p.elevated)
            .border_1()
            .border_color(p.border)
            .shadow(vec![
                BoxShadow::new(px(0.0), px(10.0), p.shadow.into()).blur_radius(px(28.0)),
            ])
            .flex()
            .flex_col()
            .gap(px(1.0))
            .on_mouse_down(MouseButton::Left, |_event, _window, cx| {
                cx.stop_propagation();
            });

        let hover_bg = p.hover;
        for (item_idx, entry) in entries.iter().enumerate() {
            match *entry {
                GpuiMenuEntry::Separator => {
                    panel = panel.child(
                        div()
                            .my(px(4.0))
                            .mx(px(6.0))
                            .h(px(1.0))
                            .bg(p.border_soft),
                    );
                }
                GpuiMenuEntry::Item {
                    action,
                    label,
                    shortcut,
                    checked,
                    disabled,
                } => {
                    let check_slot = if checked {
                        div()
                            .w(px(14.0))
                            .flex_none()
                            .flex()
                            .items_center()
                            .justify_center()
                            .child(icons::icon(icons::CHECK, 12.0, p.accent_text))
                    } else {
                        div().w(px(14.0)).flex_none()
                    };
                    let mut row = div()
                        .id(("brewui-menu-item", idx * 100 + item_idx))
                        .w_full()
                        .flex()
                        .items_center()
                        .justify_between()
                        .gap(px(18.0))
                        .px(px(8.0))
                        .py(px(5.5))
                        .rounded(px(6.0))
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .gap(px(6.0))
                                .child(check_slot)
                                .child(
                                    div()
                                        .text_size(theme::scaled(12.5))
                                        .text_color(if disabled { p.dim } else { p.text })
                                        .child(label),
                                ),
                        );
                    if !shortcut.is_empty() {
                        row = row.child(
                            div()
                                .text_size(theme::scaled(11.0))
                                .text_color(if disabled { p.dim } else { p.muted })
                                .child(shortcut),
                        );
                    }
                    if !disabled {
                        let this_item = this.clone();
                        row = row
                            .hover(move |s| s.bg(hover_bg))
                            .cursor_pointer()
                            .on_mouse_down(MouseButton::Left, move |_event, window, cx| {
                                this_item.update(cx, |ui, cx| {
                                    ui.open_menu = None;
                                    ui.run_menu_action(action, window, cx);
                                });
                                cx.stop_propagation();
                            });
                    }
                    panel = panel.child(row);
                }
            }
        }

        let this_bg = this.clone();
        Some(
            div()
                .id("brewui-gpui-menu-backdrop")
                .absolute()
                .inset_0()
                .on_mouse_down(MouseButton::Left, move |_event, _window, cx| {
                    this_bg.update(cx, |ui, cx| {
                        ui.open_menu = None;
                        cx.notify();
                    });
                })
                .child(panel)
                .into_any_element(),
        )
    }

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
            .gap(px(2.0))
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
                    .h(px(44.0))
                    .mb(px(4.0))
                    .child(
                        img(std::sync::Arc::new(Image::from_bytes(
                            ImageFormat::Png,
                            include_bytes!("../assets/app-icon.png").to_vec(),
                        )))
                        .w(px(26.0))
                        .h(px(26.0))
                        .rounded(px(6.0)),
                    )
                    .child(
                        div()
                            .text_size(theme::scaled(16.0))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(p.text)
                            .child("BrewUI"),
                    ),
            );

        for (page, icon_bytes) in [
            (Page::Installed, icons::NAV_INSTALLED),
            (Page::Upgrades, icons::NAV_UPGRADES),
            (Page::Discover, icons::NAV_DISCOVER),
            (Page::DesktopApps, icons::NAV_DESKTOP),
            (Page::Services, icons::NAV_SERVICES),
            (Page::Doctor, icons::NAV_DOCTOR),
            (Page::Configuration, icons::NAV_CONFIG),
        ] {
            let selected = self.page == page;
            let label = page.title();
            let fg = if selected { p.accent_text } else { p.text };
            let icon_fg = if selected { p.accent_text } else { p.muted };
            let mut row = div()
                .id(SharedString::from(format!("nav-{label}")))
                .role(Role::Tab)
                .aria_label(label)
                .aria_selected(selected)
                .focusable()
                .focus_visible(move |style| style.bg(p.hover).border_color(p.accent))
                .h(px(34.0))
                .w_full()
                .px(px(8.0))
                .flex()
                .items_center()
                .gap(px(8.0))
                .rounded(px(6.0))
                .cursor_pointer()
                .text_size(theme::scaled(13.0))
                .text_color(fg)
                .when(selected, |d| d.bg(p.selected))
                .when(!selected, |d| d.hover(|s| s.bg(p.hover)))
                .child(
                    div()
                        .w(px(20.0))
                        .flex_none()
                        .flex()
                        .items_center()
                        .justify_center()
                        .child(icons::icon(icon_bytes, 16.0, icon_fg)),
                )
                .child(div().flex_1().min_w_0().child(label));
            if page == Page::Upgrades && self.outdated_count() > 0 {
                row = row.child(pill(
                    self.outdated_count().to_string(),
                    p.on_warning,
                    p.warning_fill,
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
        side = side.child(div().flex_1()).child(
            div()
                .flex()
                .items_center()
                .gap(px(6.0))
                .px(px(10.0))
                .py(px(6.0))
                .child(
                    div()
                        .w(px(6.0))
                        .h(px(6.0))
                        .rounded_full()
                        .bg(if self.host_connected {
                            p.success
                        } else {
                            p.dim
                        }),
                )
                .child(
                    div()
                        .text_size(theme::scaled(10.5))
                        .text_color(p.muted)
                        .child(if self.host_connected {
                            l10n::text("本机执行端已连接", "Host connected")
                        } else {
                            l10n::text("正在连接执行端…", "Connecting to host…")
                        }),
                ),
        );
        side.into_any_element()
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
            right = right.child(
                div()
                    .max_w(px(220.0))
                    .overflow_hidden()
                    .whitespace_nowrap()
                    .text_ellipsis()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.muted)
                    .child(self.notice.clone()),
            );
        }
        match self.page {
            Page::Installed => {
                right = right.child(search_input(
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
                right = right.child(search_input(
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
                right = right.child(search_input(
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
                right = right.child(search_input(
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

        div()
            .h(px(48.0))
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
                    .on_mouse_down(
                        MouseButton::Left,
                        cx.listener(|ui, event, window, cx| {
                            ui.on_titlebar_mouse_down(event, window, cx);
                        }),
                    )
                    .child(
                        div()
                            .text_size(theme::scaled(14.0))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(p.text)
                            .child(self.page.title()),
                    )
                    .child(
                        div()
                            .text_size(theme::scaled(10.5))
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
                    .on_mouse_down(
                        MouseButton::Left,
                        cx.listener(|ui, event, window, cx| {
                            ui.on_titlebar_mouse_down(event, window, cx);
                        }),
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
        let compact = compact_console_layout_for_console(f32::from(window.viewport_size().width));
        let dot_color = |phase: TaskPhase| match phase {
            TaskPhase::Running => p.accent_text,
            TaskPhase::Done => p.success,
            TaskPhase::Failed => p.error,
            TaskPhase::Cancelled | TaskPhase::Idle => p.dim,
        };

        let mut console = div()
            .flex_none()
            .w_full()
            .flex()
            .flex_col()
            .bg(p.panel)
            .border_t_1()
            .border_color(p.border)
            .overflow_hidden();

        if !self.console_expanded {
            let (command, phase, exit_code) = self
                .console_history
                .status_job()
                .map(|job| (job.command.clone(), job.phase, job.exit_code))
                .unwrap_or_else(|| {
                    (
                        if self.task_label.is_empty() {
                            l10n::text("就绪", "Ready").to_string()
                        } else {
                            self.task_label.clone()
                        },
                        self.task_phase,
                        None,
                    )
                });
            let summary = if command == l10n::text("就绪", "Ready") {
                command.clone()
            } else {
                crate::console::middle_truncate(&command, 96)
            };
            let (suffix, suffix_color) = match phase {
                TaskPhase::Running => {
                    (format!(" — {}", l10n::text("正在运行", "Running")), p.muted)
                }
                TaskPhase::Done => (format!(" — {}", l10n::text("已完成", "Done")), p.muted),
                TaskPhase::Failed => match exit_code {
                    Some(code) => (
                        format!(" — {} · exit {code}", l10n::text("失败", "Failed")),
                        p.error,
                    ),
                    None => (format!(" — {}", l10n::text("失败", "Failed")), p.error),
                },
                TaskPhase::Cancelled => {
                    (format!(" — {}", l10n::text("已取消", "Cancelled")), p.muted)
                }
                TaskPhase::Idle => (String::new(), p.muted),
            };
            let this_click = this.clone();
            let bar = div()
                .id("console-status-bar")
                .role(Role::Status)
                .aria_label(format!("{command}{suffix}"))
                .aria_expanded(false)
                .h(theme::scaled(theme::CONSOLE_HEADER_HEIGHT))
                .flex_none()
                .flex()
                .items_center()
                .gap(px(8.0))
                .px(px(16.0))
                .bg(p.panel)
                .cursor_pointer()
                .hover(move |s| s.bg(p.hover))
                .on_click(move |_, window, cx| {
                    this_click.update(cx, |ui, cx| ui.toggle_console(window, cx));
                })
                .child(
                    div()
                        .w(px(8.0))
                        .h(px(8.0))
                        .flex_none()
                        .rounded_full()
                        .bg(dot_color(phase)),
                )
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .overflow_hidden()
                        .whitespace_nowrap()
                        .font_family("monospace")
                        .text_size(theme::scaled(11.5))
                        .text_color(p.text)
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .gap(px(0.0))
                                .child(
                                    div()
                                        .overflow_hidden()
                                        .whitespace_nowrap()
                                        .text_color(p.text)
                                        .child(summary),
                                )
                                .child(div().flex_none().text_color(suffix_color).child(suffix)),
                        ),
                )
                .child(icons::icon(icons::CHEVRON_UP, 14.0, p.muted));
            return console.child(bar).into_any_element();
        }

        let mut pills = div()
            .id("console-job-pills")
            .flex_1()
            .min_w_0()
            .h_full()
            .flex()
            .items_center()
            .gap(px(4.0))
            .overflow_x_scroll();
        if self.console_history.jobs.is_empty() {
            pills = pills.child(
                div()
                    .text_size(theme::scaled(11.5))
                    .text_color(p.muted)
                    .child(l10n::text("暂无任务活动", "No activity")),
            );
        }
        for (index, job) in self.console_history.jobs.iter().enumerate() {
            let selected = self.console_history.selected == job.id;
            let job_id = job.id.clone();
            let job_id_for_dismiss = job.id.clone();
            let job_phase = job.phase;
            let command_text = if job.command.is_empty() {
                job.label.clone()
            } else {
                job.command.clone()
            };
            let pill_text = crate::console::middle_truncate(&command_text, 46);
            let this_job = this.clone();
            let this_dismiss = this.clone();
            let mut pill_el = div()
                .id(("console-job-pill", index))
                .role(Role::Tab)
                .aria_label(command_text.clone())
                .aria_selected(selected)
                .h(px(26.0))
                .px(px(8.0))
                .flex_none()
                .flex()
                .items_center()
                .gap(px(6.0))
                .rounded(px(5.0))
                .cursor_pointer()
                .border_1()
                .border_color(if selected { p.selected } else { p.border })
                .bg(if selected { p.selected } else { p.elevated })
                .when(!selected, |d| d.hover(|s| s.bg(p.hover)))
                .on_click(move |_, _window, cx| {
                    this_job.update(cx, |ui, cx| {
                        ui.select_console_job(job_id.clone(), cx);
                    });
                })
                .child(
                    div()
                        .w(px(7.0))
                        .h(px(7.0))
                        .flex_none()
                        .rounded_full()
                        .bg(dot_color(job_phase)),
                )
                .child(
                    div()
                        .max_w(px(300.0))
                        .overflow_hidden()
                        .whitespace_nowrap()
                        .font_family("monospace")
                        .text_size(theme::scaled(11.0))
                        .text_color(if selected { p.text } else { p.muted })
                        .child(pill_text),
                );
            if selected && !job_phase.is_running() {
                pill_el = pill_el.child(
                    div()
                        .id(("console-job-dismiss", index))
                        .role(Role::Button)
                        .aria_label(l10n::text("关闭任务标签", "Dismiss job tab"))
                        .w(px(16.0))
                        .h(px(16.0))
                        .flex_none()
                        .flex()
                        .items_center()
                        .justify_center()
                        .rounded(px(3.0))
                        .hover(|s| s.bg(p.panel_alt))
                        .on_mouse_down(MouseButton::Left, |_event, _window, cx| {
                            cx.stop_propagation();
                        })
                        .on_click(move |_event, _window, cx| {
                            this_dismiss.update(cx, |ui, cx| {
                                ui.dismiss_console_job(job_id_for_dismiss.clone(), cx);
                            });
                        })
                        .child(icons::icon(icons::CLOSE, 11.0, p.muted)),
                );
            }
            pills = pills.child(pill_el);
        }

        let mut actions = div()
            .flex_none()
            .flex()
            .items_center()
            .gap(px(2.0))
            .pl(px(8.0));
        if self.task_phase.is_running() && self.write_job.is_some() {
            actions = actions.child(action_button(
                this.clone(),
                "console-cancel",
                l10n::text("取消", "Cancel"),
                BtnKind::Danger,
                true,
                *p,
                |ui, window, cx| ui.cancel_write(window, cx),
            ));
        }
        actions = actions
            .child(console_tool_button(
                this.clone(),
                "console-export",
                icons::SAVE,
                if compact {
                    None
                } else {
                    Some(l10n::text("保存", "Save"))
                },
                if self.console_exporting {
                    l10n::text("导出中…", "Exporting…")
                } else {
                    l10n::text("保存输出到文件", "Save output to file")
                },
                !self.console_exporting && !self.console_text.is_empty(),
                *p,
                |ui, window, cx| ui.open_save_dialog(crate::app::SaveKind::ConsoleLog, window, cx),
            ))
            .child(console_tool_button(
                this.clone(),
                "console-copy",
                icons::COPY,
                if compact {
                    None
                } else {
                    Some(l10n::text("复制", "Copy"))
                },
                l10n::text("复制输出到剪贴板", "Copy output to clipboard"),
                !self.console_text.is_empty(),
                *p,
                |ui, _window, cx| ui.copy_console_selection(cx),
            ))
            .child(console_tool_button(
                this.clone(),
                "console-clear",
                icons::TRASH,
                if compact {
                    None
                } else {
                    Some(l10n::text("清除", "Clear"))
                },
                l10n::text("清除已完成的任务", "Clear completed jobs"),
                self.console_history
                    .jobs
                    .iter()
                    .any(|job| !job.phase.is_running()),
                *p,
                |ui, _window, cx| ui.clear_console(cx),
            ))
            .child(div().w(px(1.0)).h(px(14.0)).bg(p.border).mx(px(4.0)))
            .child(toolbar_icon_button(
                this.clone(),
                "console-toggle",
                icons::CHEVRON_DOWN,
                l10n::text("隐藏控制台", "Hide console"),
                true,
                *p,
                |ui, window, cx| ui.toggle_console(window, cx),
            ));

        let toolbar = div()
            .h(theme::scaled(theme::CONSOLE_HEADER_HEIGHT))
            .flex_none()
            .w_full()
            .flex()
            .items_center()
            .gap(px(8.0))
            .px(px(12.0))
            .bg(p.panel)
            .child(pills)
            .child(actions);

        let this_resize = this.clone();
        let resize_hover = p.panel_alt;
        console = console
            .child(
                div()
                    .id("console-resize-handle")
                    .role(Role::Splitter)
                    .aria_label(l10n::text("调整控制台高度", "Resize console"))
                    .h(px(5.0))
                    .w_full()
                    .flex_none()
                    .flex()
                    .items_center()
                    .justify_center()
                    .cursor(CursorStyle::ResizeUpDown)
                    .bg(p.panel)
                    .hover(move |style| style.bg(resize_hover))
                    .on_mouse_down(MouseButton::Left, move |event, _window, cx| {
                        this_resize.update(cx, |ui, cx| {
                            ui.start_console_resize(f32::from(event.position.y), cx)
                        });
                    })
                    .child(div().w(px(36.0)).h(px(2.0)).rounded_full().bg(p.border)),
            )
            .child(toolbar);

        let has_content = self
            .console_history
            .jobs
            .iter()
            .any(|job| !job.output.is_empty())
            || (!self.console_text.is_empty() && !self.console_text.starts_with("$ brew …"));
        let output = if !has_content {
            String::new()
        } else {
            self.console_text.clone()
        };
        let selection = self.console_selection().map(|selection| selection.range());
        let output_for_a11y = output.clone();
        let this_down = this.clone();
        let this_move = this.clone();
        let highlights = console_highlights(
            &self.console_spans,
            selection,
            &output_for_a11y,
            self.console_color,
            p,
        );
        let text = StyledText::new(output.clone())
            .with_default_highlights(&window.text_style(), highlights);
        let text_layout = text.layout().clone();
        let down_layout = text_layout.clone();
        let content = InteractiveText::new("console-interactive-text", text).into_any_element();

        let mut output_box = div()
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
            .px(px(14.0))
            .py(px(10.0))
            .bg(p.elevated)
            .border_t_1()
            .border_color(p.border_soft)
            .font_family("monospace")
            .text_size(theme::scaled(12.0))
            .line_height(theme::scaled(18.0))
            .text_color(p.text)
            .whitespace_normal();

        if output.is_empty() {
            output_box = output_box.child(
                div()
                    .size_full()
                    .flex()
                    .flex_col()
                    .items_center()
                    .justify_center()
                    .gap(px(8.0))
                    .child(icons::icon(icons::COMMAND, 24.0, p.dim))
                    .child(
                        div()
                            .text_size(theme::scaled(12.5))
                            .font_weight(FontWeight::MEDIUM)
                            .text_color(p.muted)
                            .child(l10n::text("暂无任务输出", "No activity")),
                    )
                    .child(
                        div()
                            .text_size(theme::scaled(11.5))
                            .text_color(p.dim)
                            .child(l10n::text(
                                "运行 Homebrew 命令后，输出会显示在这里。",
                                "Run a brew command to see its output here.",
                            )),
                    ),
            );
        } else {
            output_box = output_box.child(content);
        }

        console.child(output_box).into_any_element()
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

    fn render_command_palette(
        &self,
        this: &Entity<BrewUi>,
        window: &Window,
        cx: &mut Context<BrewUi>,
        p: &Palette,
    ) -> Option<AnyElement> {
        if !self.command_palette_open {
            return None;
        }
        let mut panel = div()
            .id("command-palette-panel")
            .w(px(540.0))
            .max_h(px(600.0))
            .flex()
            .flex_col()
            .gap(px(8.0))
            .p(px(14.0))
            .rounded(px(10.0))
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
            panel = panel
                .track_focus(&self.command_palette_focus)
                .child(page_header(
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
                    "Ctrl K",
                    l10n::text("打开或关闭命令面板", "Toggle the command palette"),
                ),
                (
                    "Ctrl R",
                    l10n::text("刷新当前环境数据", "Refresh cached data"),
                ),
                (
                    "Ctrl F",
                    l10n::text("聚焦当前页面搜索框", "Focus the current search field"),
                ),
                (
                    "Ctrl S",
                    l10n::text("保存控制台输出", "Save console output"),
                ),
                (
                    "Ctrl `",
                    l10n::text("展开或收起控制台", "Toggle the console"),
                ),
                (
                    "Ctrl = / - / 0",
                    l10n::text(
                        "放大、缩小、恢复字体",
                        "Increase, decrease or reset font size",
                    ),
                ),
                ("Ctrl 1…7", l10n::text("切换页面", "Switch pages")),
                (
                    "Ctrl Shift U",
                    l10n::text("全部升级（升级页可用）", "Upgrade all (on Upgrades)"),
                ),
                (
                    "Ctrl A / C / X / V",
                    l10n::text("全选、复制、剪切、粘贴", "Select all, copy, cut and paste"),
                ),
                (
                    "Ctrl Z / Ctrl Shift Z",
                    l10n::text("撤销 / 重做", "Undo / Redo"),
                ),
                (
                    "方向键 / Home / End",
                    l10n::text(
                        "移动光标；按住 Shift 扩展选区",
                        "Move the cursor; hold Shift to extend the selection",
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
                                .w(px(170.0))
                                .flex_none()
                                .font_family("monospace")
                                .text_size(theme::scaled(11.0))
                                .text_color(p.accent_text)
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
            let actions = filter_commands(&self.command_query);
            let selected_index = if actions.is_empty() {
                0
            } else {
                self.command_palette_index.min(actions.len() - 1)
            };
            panel = panel.child(
                input_field(
                    cx,
                    window,
                    InputTarget::CommandSearch,
                    &self.command_query,
                    self.input_edit(InputTarget::CommandSearch),
                    l10n::text(
                        "搜索命令、页面或功能…",
                        "Search commands, pages and actions…",
                    ),
                    *p,
                    &self.command_search_focus,
                    None,
                )
                .w_full()
                .h(theme::scaled(34.0)),
            );

            let mut list = div()
                .id("command-palette-results")
                .w_full()
                .max_h(px(380.0))
                .overflow_y_scroll()
                .flex()
                .flex_col()
                .gap(px(1.0));
            if actions.is_empty() {
                list = list.child(
                    div()
                        .w_full()
                        .py(px(20.0))
                        .text_align(TextAlign::Center)
                        .text_size(theme::scaled(12.0))
                        .text_color(p.muted)
                        .child(l10n::text("没有匹配的命令", "No matching commands")),
                );
            } else {
                for (index, action) in actions.iter().copied().enumerate() {
                    if index == 0 || actions[index - 1].group() != action.group() {
                        list = list.child(
                            div()
                                .w_full()
                                .px(px(8.0))
                                .pt(px(if index == 0 { 2.0 } else { 7.0 }))
                                .pb(px(2.0))
                                .text_size(theme::scaled(10.0))
                                .font_weight(FontWeight::SEMIBOLD)
                                .text_color(p.dim)
                                .child(action.group_label()),
                        );
                    }
                    let selected = index == selected_index;
                    let this_row = this.clone();
                    let mut row = div()
                        .id(("command-action-row", index))
                        .role(Role::Button)
                        .aria_label(action.label())
                        .w_full()
                        .h(px(30.0))
                        .px(px(10.0))
                        .flex()
                        .items_center()
                        .gap(px(10.0))
                        .rounded(px(5.0))
                        .cursor_pointer()
                        .bg(if selected {
                            p.selected
                        } else {
                            rgba(0x00000000)
                        })
                        .when(!selected, |d| d.hover(|s| s.bg(p.hover)))
                        .on_click(move |_, window, cx| {
                            this_row.update(cx, |ui, cx| {
                                ui.run_command(action, window, cx);
                            });
                        })
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .text_size(theme::scaled(12.0))
                                .text_color(if selected { p.accent_text } else { p.text })
                                .child(action.label()),
                        );
                    if action == CommandAction::AutoExpandConsole {
                        row = row.child(
                            div()
                                .text_size(theme::scaled(10.5))
                                .text_color(p.muted)
                                .child(if self.console_auto_expand {
                                    l10n::text("已开启", "On")
                                } else {
                                    l10n::text("已关闭", "Off")
                                }),
                        );
                    }
                    if !action.shortcut().is_empty() {
                        row = row.child(
                            div()
                                .flex_none()
                                .font_family("monospace")
                                .text_size(theme::scaled(10.5))
                                .text_color(p.muted)
                                .child(action.shortcut()),
                        );
                    }
                    list = list.child(row);
                }
            }
            panel = panel.child(list).child(
                div()
                    .w_full()
                    .pt(px(6.0))
                    .border_t_1()
                    .border_color(p.border_soft)
                    .text_size(theme::scaled(10.5))
                    .text_color(p.dim)
                    .child(l10n::text(
                        "↑↓ 选择 · Enter 执行 · Esc 关闭 · Ctrl+K 开关面板",
                        "↑↓ Select · Enter Run · Esc Close · Ctrl+K Toggle",
                    )),
            );
        }
        let this_close = this.clone();
        Some(
            div()
                .id("command-palette-overlay")
                .absolute()
                .size_full()
                .bg(rgba(0x00000044))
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

    fn render_import_dialog(
        &self,
        this: &Entity<BrewUi>,
        window: &Window,
        cx: &mut Context<BrewUi>,
        p: &Palette,
    ) -> Option<AnyElement> {
        if !self.import_dialog_open {
            return None;
        }
        let input = input_field(
            cx,
            window,
            InputTarget::BrewfilePath,
            &self.brewfile_path,
            self.input_edit(InputTarget::BrewfilePath),
            l10n::text("Brewfile 绝对路径", "Absolute Brewfile path"),
            *p,
            &self.brewfile_focus,
            None,
        )
        .w_full();
        let mut panel = div()
            .id("import-brewfile-panel")
            .w(px(540.0))
            .flex()
            .flex_col()
            .gap(px(10.0))
            .p(px(18.0))
            .rounded(px(10.0))
            .bg(p.elevated)
            .border_1()
            .border_color(p.border)
            .shadow(vec![
                BoxShadow::new(px(0.0), px(12.0), p.shadow.into()).blur_radius(px(32.0)),
            ])
            .on_mouse_down(MouseButton::Left, |_event, _window, cx| {
                cx.stop_propagation();
            })
            .child(page_header(
                l10n::text("从 Brewfile 安装", "Install from Brewfile"),
                l10n::text(
                    "将运行 brew bundle install，安装文件中声明的软件包。",
                    "Runs brew bundle install for packages listed in the file.",
                )
                .to_string(),
                *p,
            ))
            .child(
                div()
                    .w_full()
                    .flex()
                    .items_start()
                    .gap(px(8.0))
                    .p(px(10.0))
                    .rounded(px(6.0))
                    .bg(p.warning_soft)
                    .child(icons::icon(icons::INFO, 15.0, p.warning))
                    .child(
                        div()
                            .flex_1()
                            .text_size(theme::scaled(11.5))
                            .line_height(theme::scaled(17.0))
                            .text_color(p.text)
                            .child(l10n::text(
                                "Brewfile 可以执行任意代码，请只选择你信任来源的文件。",
                                "Brewfiles can run arbitrary code. Only choose a file from a source you trust.",
                            )),
                    ),
            )
            .child(input);
        if !self.brewfile_error.is_empty() {
            panel = panel.child(
                div()
                    .text_size(theme::scaled(11.5))
                    .text_color(p.error)
                    .child(self.brewfile_error.clone()),
            );
        }
        panel = panel.child(
            div()
                .w_full()
                .flex()
                .items_center()
                .justify_end()
                .gap(px(8.0))
                .child(action_button(
                    this.clone(),
                    "import-brewfile-cancel",
                    l10n::text("取消", "Cancel"),
                    BtnKind::Secondary,
                    true,
                    *p,
                    |ui, _window, cx| ui.cancel_import_dialog(cx),
                ))
                .child(action_button(
                    this.clone(),
                    "import-brewfile-confirm",
                    l10n::text("安装", "Install"),
                    BtnKind::Primary,
                    !self.task_phase.is_running() && !self.brewfile_path.trim().is_empty(),
                    *p,
                    |ui, window, cx| ui.submit_import_brewfile(window, cx),
                )),
        );
        let this_close = this.clone();
        Some(
            div()
                .id("import-brewfile-overlay")
                .absolute()
                .size_full()
                .bg(rgba(0x00000055))
                .on_mouse_down(MouseButton::Left, move |_event, _window, cx| {
                    this_close.update(cx, |ui, cx| ui.cancel_import_dialog(cx));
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

    fn render_cleanup_sheet(
        &self,
        this: &Entity<BrewUi>,
        _window: &Window,
        _cx: &mut Context<BrewUi>,
        p: &Palette,
    ) -> Option<AnyElement> {
        if !self.cleanup_sheet_open {
            return None;
        }
        let args = crate::commands::cleanup_args(self.cleanup_prune_all, false);
        let command_text = format!("brew {}", args.join(" "));
        let prune_switch = crate::pages::toggle_switch(
            this.clone(),
            "cleanup-prune-all-toggle",
            l10n::text(
                "删除全部缓存下载（--prune=all）",
                "Remove all cached downloads (--prune=all)",
            ),
            self.cleanup_prune_all,
            *p,
            |ui, window, cx| {
                let next = !ui.cleanup_prune_all;
                ui.set_cleanup_prune_all(next, window, cx);
            },
        );

        let mut preview_box = div()
            .id("cleanup-preview-scroll")
            .w_full()
            .h(px(210.0))
            .p(px(12.0))
            .rounded(px(8.0))
            .bg(p.panel)
            .border_1()
            .border_color(p.border)
            .overflow_y_scroll();
        if self.cleanup_preview_loading {
            preview_box = preview_box.child(
                div()
                    .text_size(theme::scaled(12.0))
                    .text_color(p.muted)
                    .child(l10n::text(
                        "正在运行 dry-run 预览…",
                        "Running dry-run preview…",
                    )),
            );
        } else {
            if !self.cleanup_preview_error.is_empty() {
                preview_box = preview_box.child(
                    div()
                        .pb(px(8.0))
                        .text_size(theme::scaled(11.5))
                        .text_color(p.error)
                        .child(self.cleanup_preview_error.clone()),
                );
            }
            if self.cleanup_preview_output.trim().is_empty() {
                preview_box = preview_box.child(
                    div()
                        .w_full()
                        .h_full()
                        .flex()
                        .flex_col()
                        .items_center()
                        .justify_center()
                        .gap(px(8.0))
                        .child(icons::icon(icons::CHECK_CIRCLE, 32.0, p.success))
                        .child(
                            div()
                                .text_size(theme::scaled(13.0))
                                .font_weight(FontWeight::MEDIUM)
                                .text_color(p.text)
                                .child(l10n::text("没有需要清理的内容", "Nothing to clean up")),
                        ),
                );
            } else {
                preview_box = preview_box.child(
                    div()
                        .font_family("monospace")
                        .text_size(theme::scaled(11.5))
                        .line_height(theme::scaled(17.0))
                        .text_color(p.text)
                        .whitespace_normal()
                        .child(self.cleanup_preview_output.clone()),
                );
            }
        }

        let panel = div()
            .id("cleanup-sheet-panel")
            .w(px(580.0))
            .flex()
            .flex_col()
            .gap(px(10.0))
            .p(px(20.0))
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
            .child(page_header(
                l10n::text("清理 Homebrew", "Clean Up Homebrew"),
                l10n::text(
                    "先预览本次将删除的内容，确认后才执行清理。",
                    "Preview what will be removed, then confirm to run cleanup.",
                )
                .to_string(),
                *p,
            ))
            .child(prune_switch)
            .child(
                div()
                    .pl(px(28.0))
                    .text_size(theme::scaled(10.5))
                    .text_color(p.muted)
                    .child(l10n::text(
                        "默认保留近期下载以便快速重装；勾选 --prune=all 会删除全部下载缓存。",
                        "Recent downloads are kept for faster reinstalls unless --prune=all is enabled.",
                    )),
            )
            .child(preview_box)
            .child(
                div()
                    .text_size(theme::scaled(11.0))
                    .text_color(p.warning)
                    .child(l10n::text(
                        "旧版本与缓存文件删除后不可恢复。",
                        "Old versions and cached downloads are deleted and cannot be restored.",
                    )),
            )
            .child(command_block(
                this.clone(),
                "cleanup-sheet-command",
                                self.copied_command_id.as_deref() == Some("cleanup-sheet-command"),
command_text,
                l10n::text("确认后执行此清理命令", "This command runs after confirmation"),
                *p,
            ))
            .child(
                div()
                    .w_full()
                    .flex()
                    .items_center()
                    .justify_end()
                    .gap(px(8.0))
                    .child(action_button(
                        this.clone(),
                        "cleanup-sheet-cancel",
                        l10n::text("取消", "Cancel"),
                        BtnKind::Secondary,
                        true,
                        *p,
                        |ui, _window, cx| ui.close_cleanup_sheet(cx),
                    ))
                    .child(action_button(
                        this.clone(),
                        "cleanup-sheet-confirm",
                        l10n::text("清理", "Clean Up"),
                        BtnKind::Danger,
                        !self.cleanup_preview_loading
                            && self.cleanup_preview_error.is_empty()
                            && !self.task_phase.is_running(),
                        *p,
                        |ui, window, cx| ui.confirm_cleanup(window, cx),
                    )),
            );
        let this_close = this.clone();
        Some(
            div()
                .id("cleanup-sheet-overlay")
                .absolute()
                .size_full()
                .bg(rgba(0x00000055))
                .on_mouse_down(MouseButton::Left, move |_event, _window, cx| {
                    this_close.update(cx, |ui, cx| ui.close_cleanup_sheet(cx));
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

macro_rules! ui_action_table {
    ($m:ident) => {
        $m!(
            (GoInstalled, ActGoInstalled),
            (GoUpgrades, ActGoUpgrades),
            (GoDiscover, ActGoDiscover),
            (GoDesktopApps, ActGoDesktopApps),
            (GoServices, ActGoServices),
            (GoDoctor, ActGoDoctor),
            (GoConfig, ActGoConfig),
            (Refresh, ActRefresh),
            (UpgradeAll, ActUpgradeAll),
            (Find, ActFind),
            (SelectAll, ActSelectAll),
            (Copy, ActCopy),
            (Cut, ActCut),
            (Paste, ActPaste),
            (Undo, ActUndo),
            (Redo, ActRedo),
            (ToggleConsole, ActToggleConsole),
            (AutoExpandConsole, ActAutoExpandConsole),
            (FontBigger, ActFontBigger),
            (FontSmaller, ActFontSmaller),
            (FontReset, ActFontReset),
            (SaveBrewfile, ActSaveBrewfile),
            (ImportBrewfile, ActImportBrewfile),
            (SaveConsole, ActSaveConsole),
            (CleanupSheet, ActCleanupSheet),
            (CancelTask, ActCancelTask),
            (Documentation, ActDocumentation),
            (Feedback, ActFeedback),
            (Shortcuts, ActShortcuts),
            (CommandPalette, ActCommandPalette)
        )
    };
}

fn attach_ui_actions(root: Div, cx: &mut Context<BrewUi>) -> Div {
    macro_rules! attach_all {
        ($(($variant:ident, $ty:ident)),* $(,)?) => {{
            let mut root = root;
            $(root = root.on_action::<crate::app::$ty>(
                cx.listener(|ui, _action, window, cx| {
                    ui.run_menu_action(UiMenuAction::$variant, window, cx);
                })
            );)*
            root
        }};
    }
    ui_action_table!(attach_all)
}

impl Render for BrewUi {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        theme::set_font_scale(self.font_scale);
        self.observe_window_bounds(window, cx);
        self.observe_app_lifecycle(window, cx);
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
        self.sync_native_menus(cx);
        let menu_bar = self.render_gpui_menubar(&this, window, cx, &p);
        let menu_overlay = self.render_gpui_menu_overlay(&this, window, cx, &p);
        let command_palette = self.render_command_palette(&this, window, cx, &p);
        let save_dialog = self.render_save_dialog(&this, window, cx, &p);
        let import_dialog = self.render_import_dialog(&this, window, cx, &p);
        let cleanup_sheet = self.render_cleanup_sheet(&this, window, cx, &p);

        let workspace = div()
            .flex()
            .flex_1()
            .min_h_0()
            .w_full()
            .overflow_hidden()
            .child(self.render_sidebar(&this, &p))
            .child(panel_resize_handle(
                this.clone(),
                "sidebar-resize-handle",
                PanelKind::Sidebar,
                p,
            ))
            .child(main_col);

        let mut root = div()
            .size_full()
            .tab_group()
            .track_focus(&self.root_focus)
            .flex()
            .flex_col()
            .bg(p.bg)
            .text_color(p.text)
            .text_size(theme::scaled(13.0))
            .on_key_down(cx.listener(|this, event, window, cx| {
                this.on_global_key(event, window, cx);
            }))
            .on_mouse_move(cx.listener(|this, event: &MouseMoveEvent, window, cx| {
                this.drag_titlebar(event, window);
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
                    this.titlebar_drag_from = None;
                }),
            )
            .overflow_hidden()
            .child(menu_bar)
            .child(workspace);
        if let Some(menu_overlay) = menu_overlay {
            root = root.child(menu_overlay);
        }
        if let Some(command_palette) = command_palette {
            root = root.child(command_palette);
        }
        if let Some(save_dialog) = save_dialog {
            root = root.child(save_dialog);
        }
        if let Some(import_dialog) = import_dialog {
            root = root.child(import_dialog);
        }
        if let Some(cleanup_sheet) = cleanup_sheet {
            root = root.child(cleanup_sheet);
        }
        root = attach_ui_actions(root, cx);
        root
    }
}
