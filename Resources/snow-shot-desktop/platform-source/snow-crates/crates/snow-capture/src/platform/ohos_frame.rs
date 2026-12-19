use crate::error::{CaptureError, CaptureResult};

/// Validate the native pixelmap layout and return the packed destination size.
pub(super) fn packed_layout(
    width: u32,
    height: u32,
    stride: u32,
    pixel_len: usize,
) -> CaptureResult<usize> {
    let row_bytes = (width as usize)
        .checked_mul(4)
        .ok_or(CaptureError::BufferOverflow)?;
    let native_len = (stride as usize)
        .checked_mul(height as usize)
        .ok_or(CaptureError::BufferOverflow)?;
    if width == 0 || height == 0 || (stride as usize) < row_bytes || pixel_len != native_len {
        return Err(CaptureError::platform(anyhow::anyhow!(
            "OHOS display capture returned invalid pixel storage"
        )));
    }
    row_bytes
        .checked_mul(height as usize)
        .ok_or(CaptureError::BufferOverflow)
}

pub(super) fn dimensions_match(expected: (u32, u32), actual: (u32, u32)) -> bool {
    expected == actual
}

pub(super) fn valid_display_geometry(width: u32, height: u32, pixel_ratio: f32) -> bool {
    width > 0 && height > 0 && pixel_ratio.is_finite() && pixel_ratio > 0.0
}

/// Virtual desktop bounds for OHOS displays, preserving negative secondary origins.
pub(super) fn layout_bounds(monitors: &[(i32, i32, u32, u32)]) -> CaptureResult<(i32, i32, u32, u32)> {
    let first = monitors.first().ok_or(CaptureError::NoPrimaryMonitor)?;
    let mut left = i64::from(first.0);
    let mut top = i64::from(first.1);
    let mut right = i64::from(first.0) + i64::from(first.2);
    let mut bottom = i64::from(first.1) + i64::from(first.3);
    for &(x, y, width, height) in &monitors[1..] {
        left = left.min(i64::from(x));
        top = top.min(i64::from(y));
        right = right.max(i64::from(x) + i64::from(width));
        bottom = bottom.max(i64::from(y) + i64::from(height));
    }
    Ok((
        i32::try_from(left).map_err(|_| CaptureError::BufferOverflow)?,
        i32::try_from(top).map_err(|_| CaptureError::BufferOverflow)?,
        u32::try_from(right - left).map_err(|_| CaptureError::BufferOverflow)?,
        u32::try_from(bottom - top).map_err(|_| CaptureError::BufferOverflow)?,
    ))
}

#[cfg(test)]
mod tests {
    use super::packed_layout;

    #[test]
    fn accepts_packed_native_pixels() {
        assert_eq!(packed_layout(3, 2, 12, 24).unwrap(), 24);
    }

    #[test]
    fn accepts_padded_native_pixels_but_returns_packed_size() {
        assert_eq!(packed_layout(3, 2, 16, 32).unwrap(), 24);
    }

    #[test]
    fn rejects_invalid_dimensions_stride_and_native_length() {
        assert!(packed_layout(0, 2, 0, 0).is_err());
        assert!(packed_layout(3, 2, 11, 22).is_err());
        assert!(packed_layout(3, 2, 16, 31).is_err());
    }

    #[test]
    fn detects_pixelmap_geometry_changes() {
        assert!(super::dimensions_match((1920, 1080), (1920, 1080)));
        assert!(!super::dimensions_match((1920, 1080), (1080, 1920)));
    }

    #[test]
    fn computes_virtual_bounds_with_negative_and_side_by_side_displays() {
        assert_eq!(
            super::layout_bounds(&[(0, 0, 3120, 2080)]).unwrap(),
            (0, 0, 3120, 2080)
        );
        assert_eq!(
            super::layout_bounds(&[(0, 0, 1920, 1080), (-1280, 200, 1280, 720), (1920, 0, 2560, 1440)])
                .unwrap(),
            (-1280, 0, 5760, 1440)
        );
        assert!(super::layout_bounds(&[]).is_err());
        assert!(super::layout_bounds(&[(i32::MIN, 0, u32::MAX, 1), (i32::MAX, 0, 1, 1)]).is_err());
    }

    #[test]
    fn rejects_invalid_display_geometry_and_non_finite_pixel_ratios() {
        assert!(super::valid_display_geometry(1920, 1080, 1.0));
        assert!(!super::valid_display_geometry(0, 1080, 1.0));
        assert!(!super::valid_display_geometry(1920, 0, 1.0));
        assert!(!super::valid_display_geometry(1920, 1080, 0.0));
        assert!(!super::valid_display_geometry(1920, 1080, -1.0));
        assert!(!super::valid_display_geometry(1920, 1080, f32::NAN));
        assert!(!super::valid_display_geometry(1920, 1080, f32::INFINITY));
    }
}
