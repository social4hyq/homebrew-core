#[derive(Clone, Copy, PartialEq, Eq)]
pub enum PanelKind {
    Sidebar,
    Inspector,
}

pub fn clamp_width(panel: PanelKind, width: f32) -> f32 {
    let (minimum, maximum) = match panel {
        PanelKind::Sidebar => (180.0, 320.0),
        PanelKind::Inspector => (260.0, 460.0),
    };
    width.clamp(minimum, maximum)
}

pub fn resized_width(panel: PanelKind, start_width: f32, start_x: f32, x: f32) -> f32 {
    let width = match panel {
        PanelKind::Sidebar => start_width + x - start_x,
        PanelKind::Inspector => start_width + start_x - x,
    };
    clamp_width(panel, width)
}

#[cfg(test)]
mod tests {
    use super::{PanelKind, clamp_width, resized_width};

    #[test]
    fn sidebar_follows_the_drag_in_both_directions() {
        assert_eq!(
            resized_width(PanelKind::Sidebar, 220.0, 220.0, 280.0),
            280.0
        );
        assert_eq!(
            resized_width(PanelKind::Sidebar, 220.0, 220.0, 180.0),
            180.0
        );
    }

    #[test]
    fn inspector_grows_towards_the_left() {
        assert_eq!(
            resized_width(PanelKind::Inspector, 400.0, 900.0, 820.0),
            460.0
        );
        assert_eq!(
            resized_width(PanelKind::Inspector, 400.0, 900.0, 950.0),
            350.0
        );
    }

    #[test]
    fn widths_are_bounded() {
        assert_eq!(clamp_width(PanelKind::Sidebar, 20.0), 180.0);
        assert_eq!(clamp_width(PanelKind::Sidebar, 900.0), 320.0);
        assert_eq!(clamp_width(PanelKind::Inspector, 20.0), 260.0);
        assert_eq!(clamp_width(PanelKind::Inspector, 900.0), 460.0);
    }
}
