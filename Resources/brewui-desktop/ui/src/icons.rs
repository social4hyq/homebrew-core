//! Self-authored monochrome vector icons (24x24 stroke grid) tinted by GPUI.

use gpui::{Rgba, Styled, Svg, px, svg};

macro_rules! icon_svg {
    ($body:expr) => {
        concat!(
            "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"black\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">",
            $body,
            "</svg>"
        )
        .as_bytes()
    };
}

pub const NAV_INSTALLED: &[u8] = icon_svg!(
    "<path d=\"M21 8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16Z\"/><path d=\"m3.3 7 8.7 5 8.7-5\"/><path d=\"M12 22V12\"/>"
);
pub const NAV_UPGRADES: &[u8] = icon_svg!(
    "<circle cx=\"12\" cy=\"12\" r=\"9\"/><path d=\"m8 12 4-4 4 4\"/><path d=\"M12 8v8\"/>"
);
pub const NAV_DISCOVER: &[u8] =
    icon_svg!("<circle cx=\"11\" cy=\"11\" r=\"7\"/><path d=\"m20 20-3.5-3.5\"/>");
pub const NAV_DESKTOP: &[u8] = icon_svg!(
    "<rect x=\"3\" y=\"4\" width=\"18\" height=\"16\" rx=\"2\"/><path d=\"M3 9h18\"/><path d=\"M7 6.5h.01\"/>"
);
pub const NAV_SERVICES: &[u8] = icon_svg!(
    "<rect x=\"3\" y=\"4\" width=\"18\" height=\"7\" rx=\"2\"/><rect x=\"3\" y=\"13\" width=\"18\" height=\"7\" rx=\"2\"/><path d=\"M7 7.5h.01M7 16.5h.01\"/>"
);
pub const NAV_DOCTOR: &[u8] = icon_svg!(
    "<path d=\"M5 3v6a5 5 0 0 0 10 0V3\"/><path d=\"M3 3h4M13 3h4\"/><path d=\"M10 14v3a4 4 0 0 0 8 0v-2\"/><circle cx=\"18\" cy=\"16\" r=\"2\"/>"
);
pub const NAV_CONFIG: &[u8] = icon_svg!(
    "<path d=\"M18.72 9.42 L21.12 9.73 L21.12 14.27 L18.72 14.58 L18.58 14.93 L20.06 16.84 L16.84 20.06 L14.93 18.58 L14.58 18.72 L14.27 21.12 L9.73 21.12 L9.42 18.72 L9.07 18.58 L7.16 20.06 L3.94 16.84 L5.42 14.93 L5.28 14.58 L2.88 14.27 L2.88 9.73 L5.28 9.42 L5.42 9.07 L3.94 7.16 L7.16 3.94 L9.07 5.42 L9.42 5.28 L9.73 2.88 L14.27 2.88 L14.58 5.28 L14.93 5.42 L16.84 3.94 L20.06 7.16 L18.58 9.07 Z\"/><circle cx=\"12\" cy=\"12\" r=\"3\"/><!--brewui-icons-v1-->"
);

pub const SEARCH: &[u8] = NAV_DISCOVER;
pub const COMMAND: &[u8] = icon_svg!(
    "<rect x=\"3\" y=\"4\" width=\"18\" height=\"16\" rx=\"3\"/><path d=\"m7 9 3 3-3 3M12 15h5\"/>"
);
pub const SAVE: &[u8] = icon_svg!(
    "<path d=\"M12 3v12m0 0 4-4m-4 4-4-4\"/><path d=\"M4 17v2a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-2\"/>"
);
pub const COPY: &[u8] = icon_svg!(
    "<rect x=\"9\" y=\"9\" width=\"11\" height=\"11\" rx=\"2\"/><path d=\"M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1\"/>"
);
pub const TRASH: &[u8] =
    icon_svg!("<path d=\"M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13\"/><path d=\"M10 11v5M14 11v5\"/>");
pub const CLOSE: &[u8] = icon_svg!("<path d=\"m6 6 12 12M18 6 6 18\"/>");
pub const CHEVRON_DOWN: &[u8] = icon_svg!("<path d=\"m6 9 6 6 6-6\"/>");
pub const CHEVRON_UP: &[u8] = icon_svg!("<path d=\"m18 15-6-6-6 6\"/>");
pub const CHECK_CIRCLE: &[u8] =
    icon_svg!("<circle cx=\"12\" cy=\"12\" r=\"9\"/><path d=\"m8 12 3 3 5-6\"/>");
pub const ALERT_TRIANGLE: &[u8] = icon_svg!(
    "<path d=\"M10.3 4.2 2.4 18a2 2 0 0 0 1.7 3h15.8a2 2 0 0 0 1.7-3L13.7 4.2a2 2 0 0 0-3.4 0Z\"/><path d=\"M12 9v4M12 17h.01\"/>"
);
pub const INFO: &[u8] =
    icon_svg!("<circle cx=\"12\" cy=\"12\" r=\"9\"/><path d=\"M12 11v5M12 8h.01\"/>");
pub const CHECK: &[u8] = icon_svg!("<path d=\"m5 12.5 4.5 4.5 9.5-9.5\"/>");
pub const WINDOW_MINIMIZE: &[u8] =
    b"<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"black\" stroke-width=\"1.8\" stroke-linecap=\"round\"><path d=\"M5 12h14\"/></svg>";
pub const WINDOW_MAXIMIZE: &[u8] =
    b"<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"black\" stroke-width=\"1.8\" stroke-linejoin=\"round\"><rect x=\"5\" y=\"5\" width=\"14\" height=\"14\" rx=\"2\"/></svg>";
pub const WINDOW_CLOSE: &[u8] =
    b"<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"black\" stroke-width=\"1.8\" stroke-linecap=\"round\"><path d=\"m6 6 12 12M18 6 6 18\"/></svg>";

pub fn icon(data: &'static [u8], size: f32, color: Rgba) -> Svg {
    svg()
        .data(data)
        .size(px(size))
        .flex_none()
        .text_color(color)
}
