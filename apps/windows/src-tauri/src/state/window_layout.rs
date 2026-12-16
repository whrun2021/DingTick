use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct WindowPosition {
    pub x: i32,
    pub y: i32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MonitorRect {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
}

impl MonitorRect {
    fn contains_point(&self, px: i32, py: i32) -> bool {
        px >= self.x && px < self.x + self.width && py >= self.y && py < self.y + self.height
    }

    fn clamp_rect(&self, x: i32, y: i32, w: i32, h: i32, margin: i32) -> WindowPosition {
        let min_x = self.x + margin;
        let max_x = (self.x + self.width - w - margin).max(min_x);
        let min_y = self.y + margin;
        let max_y = (self.y + self.height - h - margin).max(min_y);
        WindowPosition {
            x: x.clamp(min_x, max_x),
            y: y.clamp(min_y, max_y),
        }
    }

    fn distance_sq_to_point(&self, px: i32, py: i32) -> i64 {
        let cx = px.clamp(self.x, self.x + self.width);
        let cy = py.clamp(self.y, self.y + self.height);
        let dx = (px - cx) as i64;
        let dy = (py - cy) as i64;
        dx * dx + dy * dy
    }
}

fn pick_monitor_for_point(
    monitors: &[MonitorRect],
    primary_idx: usize,
    px: i32,
    py: i32,
) -> Option<&MonitorRect> {
    if monitors.is_empty() {
        return None;
    }
    if let Some(m) = monitors.iter().find(|m| m.contains_point(px, py)) {
        return Some(m);
    }
    monitors
        .iter()
        .min_by_key(|m| m.distance_sq_to_point(px, py))
        .or_else(|| monitors.get(primary_idx))
        .or_else(|| monitors.first())
}

fn primary_monitor(monitors: &[MonitorRect], primary_idx: usize) -> Option<&MonitorRect> {
    monitors.get(primary_idx).or_else(|| monitors.first())
}

/// Resolves the floating pill's physical position, validating any saved coordinates
/// against the currently attached monitor work areas.
pub fn resolve_pill_position(
    saved: Option<WindowPosition>,
    pill_size: (i32, i32),
    monitors: &[MonitorRect],
    primary_idx: usize,
) -> Option<WindowPosition> {
    let (pw, ph) = pill_size;
    if let Some(pos) = saved {
        let cx = pos.x + pw / 2;
        let cy = pos.y + ph / 2;
        let monitor = pick_monitor_for_point(monitors, primary_idx, cx, cy)?;
        return Some(monitor.clamp_rect(pos.x, pos.y, pw, ph, 8));
    }
    let primary = primary_monitor(monitors, primary_idx)?;
    let default_x = primary.x + primary.width - pw - 24;
    let default_y = primary.y + primary.height - ph - 24;
    Some(primary.clamp_rect(default_x, default_y, pw, ph, 8))
}

/// Resolves the main attendance panel's physical position anchored near the floating
/// pill (if visible), or near the bottom-right corner of the primary monitor work area.
pub fn resolve_panel_position(
    panel_size: (i32, i32),
    pill_rect: Option<(i32, i32, i32, i32)>,
    monitors: &[MonitorRect],
    primary_idx: usize,
) -> Option<WindowPosition> {
    let (panel_w, panel_h) = panel_size;
    if let Some((px, py, pw, ph)) = pill_rect {
        let cx = px + pw / 2;
        let cy = py + ph / 2;
        let monitor = pick_monitor_for_point(monitors, primary_idx, cx, cy)?;
        let gap = 10;
        let margin = 12;
        let preferred_x = px + pw - panel_w;
        let above_y = py - panel_h - gap;
        let preferred_y = if above_y >= monitor.y + margin {
            above_y
        } else {
            py + ph + gap
        };
        return Some(monitor.clamp_rect(preferred_x, preferred_y, panel_w, panel_h, margin));
    }

    let primary = primary_monitor(monitors, primary_idx)?;
    let margin = 16;
    let default_x = primary.x + primary.width - panel_w - margin;
    let default_y = primary.y + primary.height - panel_h - margin;
    Some(primary.clamp_rect(default_x, default_y, panel_w, panel_h, margin))
}
