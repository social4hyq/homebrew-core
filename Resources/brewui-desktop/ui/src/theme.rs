//! Official BrewUI-aligned visual tokens (light/dark resource palette).

use gpui::{Rgba, rgb};

#[derive(Clone, Copy)]
pub struct Palette {
    pub bg: Rgba,
    pub sidebar: Rgba,
    pub panel: Rgba,
    pub panel_alt: Rgba,
    pub hover: Rgba,
    pub selected: Rgba,
    pub border: Rgba,
    pub border_soft: Rgba,
    pub text: Rgba,
    pub muted: Rgba,
    pub dim: Rgba,
    pub accent: Rgba,
    pub cta: Rgba,
    pub accent_soft: Rgba,
    pub brand: Rgba,
    pub cask: Rgba,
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
}

pub fn dark() -> Palette {
    Palette {
        bg: rgb(0x0b0f17),
        sidebar: rgb(0x182234),
        panel: rgb(0x111827),
        panel_alt: rgb(0x151e2e),
        hover: rgb(0x1e293b),
        selected: rgb(0x1e3a5f),
        border: rgb(0x1f2937),
        border_soft: rgb(0x1a2332),
        text: rgb(0xf1f5f9),
        muted: rgb(0x94a3b8),
        dim: rgb(0x64748b),
        accent: rgb(0x93c5fd),
        cta: rgb(0x3b82f6),
        accent_soft: rgb(0x1e293b),
        brand: rgb(0xf59e0b),
        cask: rgb(0xa78bfa),
        success: rgb(0x34d399),
        success_soft: rgb(0x064e3b),
        warning: rgb(0xfbbf24),
        warning_soft: rgb(0x451a03),
        error: rgb(0xf87171),
        error_soft: rgb(0x450a0a),
        info: rgb(0x60a5fa),
        info_soft: rgb(0x172554),
        terminal: rgb(0x070b12),
        code_default: rgb(0xe2e8f0),
    }
}

pub fn light() -> Palette {
    Palette {
        bg: rgb(0xf3f5f8),
        sidebar: rgb(0xf8fafc),
        panel: rgb(0xffffff),
        panel_alt: rgb(0xeef2f6),
        hover: rgb(0xe2e8f0),
        selected: rgb(0xebf2fe),
        border: rgb(0xe2e8f0),
        border_soft: rgb(0xedf2f7),
        text: rgb(0x0f172a),
        muted: rgb(0x475569),
        dim: rgb(0x64748b),
        accent: rgb(0x1d4ed8),
        cta: rgb(0x2563eb),
        accent_soft: rgb(0xe8f0fe),
        brand: rgb(0xd97706),
        cask: rgb(0x7c3aed),
        success: rgb(0x059669),
        success_soft: rgb(0xecfdf5),
        warning: rgb(0xd97706),
        warning_soft: rgb(0xfef3c7),
        error: rgb(0xdc2626),
        error_soft: rgb(0xfef2f2),
        info: rgb(0x1d4ed8),
        info_soft: rgb(0xebf2fe),
        terminal: rgb(0x0f172a),
        code_default: rgb(0xe2e8f0),
    }
}

pub const SIDEBAR_WIDTH: f32 = 208.0;
pub const INSPECTOR_WIDTH: f32 = 380.0;
pub const CONSOLE_HEADER_HEIGHT: f32 = 42.0;
pub const CONSOLE_OUTPUT_HEIGHT: f32 = 172.0;
