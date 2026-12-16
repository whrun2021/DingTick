use crate::core::model::AttendanceOverlay;
use crate::platform::SystemEvent;

#[derive(Debug, Default)]
pub struct PlatformBridge;

impl PlatformBridge {
    pub fn new<F>(_on_event: F) -> Self
    where
        F: Fn(SystemEvent) + Send + Sync + 'static,
    {
        Self
    }

    pub fn update_overlay(&self, _overlay: Option<&AttendanceOverlay>) {}

    pub fn preview_overlay(&self, _end: bool) -> bool {
        false
    }

    pub fn shutdown(&self) {}
}
