/// Pure cross-platform pixel rendering and animation math for the Windows
/// multi-monitor attendance overlay. Kept platform-independent so all gradient,
/// pulse, and alpha-compositing logic runs under `cargo test` on macOS as well.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GlowTint {
    Red,
    Green,
}

impl GlowTint {
    /// Returns sRGB `(r, g, b)` matching macOS `EdgeGlowView`.
    pub fn rgb(self) -> (u8, u8, u8) {
        match self {
            // NSColor(srgbRed: 1, green: 0.22, blue: 0.28)
            Self::Red => (255, 56, 71),
            // NSColor(srgbRed: 0.06, green: 0.89, blue: 0.58)
            Self::Green => (15, 227, 148),
        }
    }
}

/// Depth in physical pixels for the four-edge glow gradient, matching macOS
/// `min(88, min(width, height) * 0.12)`.
pub fn edge_glow_depth(width: u32, height: u32) -> f32 {
    if width == 0 || height == 0 {
        return 0.0;
    }
    88.0_f32.min((width.min(height) as f32) * 0.12)
}

/// Computes the global `BLENDFUNCTION.SourceConstantAlpha` (`0..=255`) for the
/// edge glow. Start bright, then breathe gently without disappearing.
pub fn pulse_alpha(elapsed_secs: f32, reduced_motion: bool) -> u8 {
    if reduced_motion {
        return 217;
    }
    let phase = elapsed_secs.max(0.0) * std::f32::consts::PI / 1.35;
    let eased = 0.5 + 0.5 * phase.cos();
    ((0.38 + (0.95 - 0.38) * eased) * 255.0).round() as u8
}

fn edge_stop_alpha(t: f32) -> f32 {
    if t <= 0.10 {
        0.96 - 0.44 * t / 0.10
    } else if t <= 0.48 {
        0.52 - 0.40 * (t - 0.10) / 0.38
    } else {
        0.12 * (1.0 - t).max(0.0) / 0.52
    }
}

/// Paint a stationary capsule from the white-on-black GDI label mask.
pub fn composite_badge(mask: &mut [u8], width: u32, height: u32, tint: GlowTint) {
    if width == 0 || height == 0 {
        return;
    }
    let ink = match tint {
        GlowTint::Red => [166., 163., 255.],
        GlowTint::Green => [196., 245., 122.],
    };
    let radius = height as f32 / 2.0;
    let half = width as f32 / 2.0;
    for (i, pixel) in mask.chunks_exact_mut(4).enumerate() {
        let x = (i % width as usize) as f32 + 0.5;
        let y = (i / width as usize) as f32 + 0.5;
        let dx = ((x - half).abs() - (half - radius)).max(0.0);
        let inset = radius - dx.hypot(y - radius);
        let coverage = (inset + 0.5).clamp(0., 1.);
        let border = (1.5 - inset).clamp(0., 1.) * 0.65;
        let text = pixel[0].max(pixel[1]).max(pixel[2]) as f32 / 255.;
        let mix = text.max(border);
        for (c, base) in [36., 26., 20.].into_iter().enumerate() {
            pixel[c] = ((base + (ink[c] - base) * mix) * coverage).round() as u8;
        }
        pixel[3] = (255. * coverage).round() as u8;
    }
}

/// Renders a top-down premultiplied BGRA 32-bit buffer containing the 4-edge glow.
pub fn render_edge_glow_bgra(width: u32, height: u32, tint: GlowTint) -> Vec<u8> {
    let total_pixels = (width as usize).saturating_mul(height as usize);
    let mut buf = vec![0u8; total_pixels.saturating_mul(4)];
    if width == 0 || height == 0 {
        return buf;
    }

    let depth = edge_glow_depth(width, height);
    if depth <= 0.0 {
        return buf;
    }
    let depth_px = depth.ceil() as u32;
    let (r, g, b) = tint.rgb();
    let rf = r as f32;
    let gf = g as f32;
    let bf = b as f32;

    for y in 0..height {
        let y_edge_dist = y.min(height - 1 - y) as f32;
        let ay = if y_edge_dist < depth {
            edge_stop_alpha(y_edge_dist / depth)
        } else {
            0.0
        };

        let row_offset = (y as usize) * (width as usize) * 4;
        if ay == 0.0 && width > depth_px * 2 {
            // Interior row: only render left [0..depth_px) and right [width - depth_px..width) bands.
            for x in (0..depth_px).chain((width - depth_px)..width) {
                let x_edge_dist = x.min(width - 1 - x) as f32;
                let ax = edge_stop_alpha(x_edge_dist / depth);
                if ax > 0.0 {
                    let idx = row_offset + (x as usize) * 4;
                    write_premul(&mut buf[idx..idx + 4], rf, gf, bf, ax);
                }
            }
            continue;
        }

        for x in 0..width {
            let x_edge_dist = x.min(width - 1 - x) as f32;
            let ax = if x_edge_dist < depth {
                edge_stop_alpha(x_edge_dist / depth)
            } else {
                0.0
            };

            if ax == 0.0 && ay == 0.0 {
                continue;
            }
            // Source-over combination of horizontal + vertical edges
            let combined = ay + ax * (1.0 - ay);
            if combined > 0.0 {
                let idx = row_offset + (x as usize) * 4;
                write_premul(&mut buf[idx..idx + 4], rf, gf, bf, combined);
            }
        }
    }

    buf
}

#[inline]
fn write_premul(dst: &mut [u8], rf: f32, gf: f32, bf: f32, alpha: f32) {
    let a = (alpha * 255.0).round().clamp(0.0, 255.0) as u8;
    let af = a as f32 / 255.0;
    dst[0] = (bf * af).round().clamp(0.0, 255.0) as u8;
    dst[1] = (gf * af).round().clamp(0.0, 255.0) as u8;
    dst[2] = (rf * af).round().clamp(0.0, 255.0) as u8;
    dst[3] = a;
}

/// Composite the white GDI glyph and a clockwise remaining-time arc into premultiplied BGRA.
pub fn composite_countdown_mask_bgra(
    mask: &[u8],
    diameter: u32,
    seconds: i64,
    total: i64,
) -> Vec<u8> {
    let size = diameter as usize;
    let mut out = vec![0; size * size * 4];
    if size == 0 || mask.len() < out.len() || total <= 0 {
        return out;
    }
    let d = diameter as f32;
    let radius = d * 0.45;
    let half_stroke = d * 0.016;
    let angle = std::f32::consts::TAU * seconds.clamp(0, total) as f32 / total as f32;
    let (end_x, end_y) = (angle.sin() * radius, -angle.cos() * radius);
    let accent = if seconds <= 3 {
        [99., 105., 255.]
    } else {
        [87., 194., 255.]
    };
    for (i, (pixel, glyph)) in out
        .chunks_exact_mut(4)
        .zip(mask.chunks_exact(4))
        .enumerate()
    {
        let x = (i % size) as f32 + 0.5 - d / 2.;
        let y = (i / size) as f32 + 0.5 - d / 2.;
        let distance = (x * x + y * y).sqrt();
        let disk = (d / 2. + 0.5 - distance).clamp(0., 1.);
        if disk == 0. {
            continue;
        }
        let track = (half_stroke + 0.5 - (distance - radius).abs()).clamp(0., 1.);
        let mut arc = 0.;
        if track > 0. && seconds > 0 {
            let theta = x.atan2(-y).rem_euclid(std::f32::consts::TAU);
            arc = if theta <= angle {
                track
            } else {
                // Round both ends of the arc.
                let cap = x.hypot(y + radius).min((x - end_x).hypot(y - end_y));
                (half_stroke + 0.5 - cap).clamp(0., 1.)
            };
        }
        let ink = glyph[0].max(glyph[1]).max(glyph[2]) as f32 / 255.;
        let alpha = (0.94 + 0.06 * ink.max(arc)) * disk;
        for (c, base) in [33., 23., 18.].into_iter().enumerate() {
            let rail = base + (255. - base) * 0.16 * track;
            let color = rail + (accent[c] - rail) * arc;
            pixel[c] = ((color + (255. - color) * ink) * alpha).round() as u8;
        }
        pixel[3] = (255. * alpha).round() as u8;
    }
    out
}

/// Preview is driven only by elapsed time and never enters the attendance snapshot.
pub fn preview_frame(end: bool, elapsed: u64) -> Option<crate::core::model::AttendanceOverlay> {
    use crate::core::model::AttendanceOverlay::*;
    match (end, elapsed) {
        (false, 0..=3) => Some(Start { can_dismiss: false }),
        (true, 0..=2) => Some(Countdown {
            seconds: 3 - elapsed as i64,
        }),
        (true, 3..=6) => Some(End),
        _ => None,
    }
}

#[test]
fn preview_has_bounded_lifetime() {
    use crate::core::model::AttendanceOverlay::*;
    assert_eq!(preview_frame(false, 0), Some(Start { can_dismiss: false }));
    assert_eq!(preview_frame(false, 4), None);
    for t in 0..3 {
        assert_eq!(
            preview_frame(true, t),
            Some(Countdown {
                seconds: 3 - t as i64
            })
        );
    }
    assert_eq!(preview_frame(true, 3), Some(End));
    assert_eq!(preview_frame(true, 6), Some(End));
    assert_eq!(preview_frame(true, 7), None);
}
