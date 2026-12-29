//! BrewUI design tokens, mirrored from the official light and dark palettes.

use gpui::{Pixels, Rgba, px, rgb, rgba};
use std::cell::Cell;

thread_local! {
    static FONT_SCALE: Cell<f32> = const { Cell::new(1.0) };
}

pub fn set_font_scale(scale: f32) {
    FONT_SCALE.with(|value| value.set(scale));
}

pub fn scaled(value: f32) -> Pixels {
    px(value * FONT_SCALE.with(Cell::get))
}

#[derive(Clone, Copy)]
pub struct Palette {
    pub bg: Rgba,
    pub sidebar: Rgba,
    pub panel: Rgba,
    pub elevated: Rgba,
    pub panel_alt: Rgba,
    pub hover: Rgba,
    pub selected: Rgba,
    pub border: Rgba,
    pub border_soft: Rgba,
    pub text: Rgba,
    pub muted: Rgba,
    pub dim: Rgba,
    pub accent: Rgba,
    pub accent_text: Rgba,
    pub on_accent: Rgba,
    pub warning_fill: Rgba,
    pub on_warning: Rgba,
    pub cta: Rgba,
    pub cta_hover: Rgba,
    pub on_cta: Rgba,
    pub accent_soft: Rgba,
    pub brand: Rgba,
    pub success: Rgba,
    pub success_soft: Rgba,
    pub warning: Rgba,
    pub warning_soft: Rgba,
    pub error: Rgba,
    pub error_soft: Rgba,
    pub info: Rgba,
    pub info_soft: Rgba,
    pub terminal: Rgba,
    pub code_default: Rgba,
    pub skeleton: Rgba,
    pub skeleton_soft: Rgba,
    pub bg_grad: Rgba,
    pub panel_grad: Rgba,
    pub brand_soft: Rgba,
    pub shadow: Rgba,
}

pub fn dark() -> Palette {
    Palette {
        bg: rgb(0x1a1a1a),
        sidebar: rgb(0x222222),
        panel: rgb(0x222222),
        elevated: rgb(0x2d2d2d),
        panel_alt: rgb(0x2d2d2d),
        hover: rgb(0x2d2d2d),
        selected: rgba(0xfbb0401f),
        border: rgba(0xffffff14),
        border_soft: rgba(0xffffff0f),
        text: rgb(0xf0f0ed),
        muted: rgb(0xb0b0b0),
        dim: rgb(0x6b6b6b),
        accent: rgb(0xe8971c),
        accent_text: rgb(0xf5c26b),
        on_accent: rgb(0x1a1a1a),
        warning_fill: rgb(0xf4ad4e),
        on_warning: rgb(0x1a1a18),
        cta: rgb(0x0a84ff),
        cta_hover: rgb(0x339dff),
        on_cta: rgb(0xffffff),
        accent_soft: rgba(0xfbb0401f),
        brand: rgb(0xf5c26b),
        success: rgb(0x52c98a),
        success_soft: rgba(0x3cb37126),
        warning: rgb(0xf5c26b),
        warning_soft: rgba(0xf0ad4e26),
        error: rgb(0xe87370),
        error_soft: rgba(0xd9534f26),
        info: rgb(0x7ab3e0),
        info_soft: rgba(0x5b9bd526),
        terminal: rgb(0x141414),
        code_default: rgb(0xd4d4d4),
        skeleton: rgb(0x343434),
        skeleton_soft: rgb(0x292929),
        bg_grad: rgb(0x202020),
        panel_grad: rgb(0x262626),
        brand_soft: rgb(0x3a2c12),
        shadow: rgba(0x00000080),
    }
}

pub fn light() -> Palette {
    Palette {
        bg: rgb(0xf5f5f0),
        sidebar: rgb(0xfafaf7),
        panel: rgb(0xfafaf7),
        elevated: rgb(0xffffff),
        panel_alt: rgb(0xe2e2dc),
        hover: rgb(0xf0f0eb),
        selected: rgb(0xfef3dc),
        border: rgba(0x00000014),
        border_soft: rgba(0x0000000f),
        text: rgb(0x1a1a18),
        muted: rgb(0x5c5c58),
        dim: rgb(0x9c9c96),
        accent: rgb(0xe8971c),
        accent_text: rgb(0x9a6310),
        on_accent: rgb(0x1a1a1a),
        warning_fill: rgb(0xf0ad4e),
        on_warning: rgb(0x1a1a18),
        cta: rgb(0x007aff),
        cta_hover: rgb(0x0066d6),
        on_cta: rgb(0xffffff),
        accent_soft: rgb(0xfef3dc),
        brand: rgb(0xe8971c),
        success: rgb(0x3cb371),
        success_soft: rgb(0xebf7f1),
        warning: rgb(0xf0ad4e),
        warning_soft: rgb(0xfef8ec),
        error: rgb(0xd9534f),
        error_soft: rgb(0xfdecec),
        info: rgb(0x5b9bd5),
        info_soft: rgb(0xebf3fb),
        terminal: rgb(0x1e1e1e),
        code_default: rgb(0xd4d4d4),
        skeleton: rgb(0xe2e2dc),
        skeleton_soft: rgb(0xeeeee8),
        bg_grad: rgb(0xeeefe9),
        panel_grad: rgb(0xffffff),
        brand_soft: rgb(0xfef8ec),
        shadow: rgba(0x1a1a1a26),
    }
}

pub const SIDEBAR_WIDTH: f32 = 220.0;
pub const INSPECTOR_WIDTH: f32 = 400.0;
pub const CONSOLE_HEADER_HEIGHT: f32 = 36.0;
pub const CONSOLE_OUTPUT_HEIGHT: f32 = 250.0;
