pub mod overlay_render;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SystemEvent {
    WakeOrUnlock,
    LockOrSleep,
}

#[cfg(windows)]
mod windows;
#[cfg(windows)]
pub use windows::*;

#[cfg(not(windows))]
mod stub;
#[cfg(not(windows))]
pub use stub::*;
