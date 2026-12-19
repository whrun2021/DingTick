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

pub fn open_external_url(raw: &str) -> Result<(), String> {
    let validated = crate::core::overtime::validate_external_url(raw)?;
    #[cfg(target_os = "macos")]
    {
        let status = std::process::Command::new("open")
            .arg(&validated)
            .status()
            .map_err(|e| format!("无法打开外部链接：{e}"))?;
        if !status.success() {
            return Err("无法打开外部链接".into());
        }
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = validated;
    }
    Ok(())
}
