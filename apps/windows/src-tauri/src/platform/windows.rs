use std::cell::RefCell;
use std::ffi::c_void;
use std::sync::atomic::{AtomicIsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use windows_sys::Win32::Foundation::{BOOL, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM};
use windows_sys::Win32::Graphics::Gdi::{
    CreateCompatibleDC, CreateDIBSection, CreateFontW, CreateSolidBrush, DeleteDC, DeleteObject,
    DrawTextW, EnumDisplayMonitors, FillRect, GdiFlush, GetDC, GetMonitorInfoW, ReleaseDC,
    SelectObject, SetBkMode, SetTextColor, AC_SRC_ALPHA, AC_SRC_OVER, ANTIALIASED_QUALITY,
    BITMAPINFO, BITMAPINFOHEADER, BI_RGB, BLENDFUNCTION, CLIP_DEFAULT_PRECIS, DEFAULT_CHARSET,
    DEFAULT_PITCH, DIB_RGB_COLORS, DT_CENTER, DT_NOCLIP, DT_SINGLELINE, DT_VCENTER, FF_MODERN,
    FF_SWISS, FIXED_PITCH, FW_BOLD, HBITMAP, HDC, HFONT, HGDIOBJ, HMONITOR, MONITORINFO,
    OUT_DEFAULT_PRECIS, RGBQUAD, TRANSPARENT,
};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::System::RemoteDesktop::{
    WTSRegisterSessionNotification, WTSUnRegisterSessionNotification, NOTIFY_FOR_THIS_SESSION,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW, KillTimer,
    PostMessageW, PostQuitMessage, RegisterClassW, SetTimer, SetWindowPos, ShowWindow,
    SystemParametersInfoW, TranslateMessage, UpdateLayeredWindow, HWND_TOPMOST, MSG,
    PBT_APMRESUMEAUTOMATIC, PBT_APMRESUMESUSPEND, PBT_APMSUSPEND, SPI_GETCLIENTAREAANIMATION,
    SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SWP_SHOWWINDOW, SW_SHOWNOACTIVATE, ULW_ALPHA, WM_APP,
    WM_DESTROY, WM_DISPLAYCHANGE, WM_DPICHANGED, WM_POWERBROADCAST, WM_TIMER, WM_WTSSESSION_CHANGE,
    WNDCLASSW, WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_EX_TRANSPARENT,
    WS_POPUP, WTS_SESSION_LOCK, WTS_SESSION_UNLOCK,
};

use crate::core::model::AttendanceOverlay;
use crate::platform::overlay_render::{
    composite_badge, composite_countdown_mask_bgra, preview_frame, pulse_alpha,
    render_edge_glow_bgra, GlowTint,
};
use crate::platform::SystemEvent;

const WM_APP_UPDATE_OVERLAY: u32 = WM_APP + 1;
const WM_APP_SHUTDOWN: u32 = WM_APP + 2;
const WM_APP_PREVIEW: u32 = WM_APP + 3;
const PREVIEW_TIMER_ID: usize = 2;
const PULSE_TIMER_ID: usize = 1;
const PULSE_INTERVAL_MS: u32 = 33;

type EventCallback = Arc<dyn Fn(SystemEvent) + Send + Sync + 'static>;

#[derive(Debug)]
pub struct PlatformBridge {
    host_hwnd: AtomicIsize,
    desired_overlay: Arc<Mutex<Option<AttendanceOverlay>>>,
}

impl PlatformBridge {
    pub fn new<F>(on_event: F) -> Self
    where
        F: Fn(SystemEvent) + Send + Sync + 'static,
    {
        let desired_overlay = Arc::new(Mutex::new(None));
        let desired_for_thread = Arc::clone(&desired_overlay);
        let callback: EventCallback = Arc::new(on_event);
        let (tx, rx) = std::sync::mpsc::sync_channel::<isize>(1);

        let _ = std::thread::Builder::new()
            .name("dingtick-win32-platform".to_string())
            .spawn(move || {
                run_platform_loop(desired_for_thread, callback, tx);
            });

        let hwnd_raw = rx.recv().unwrap_or(0);
        Self {
            host_hwnd: AtomicIsize::new(hwnd_raw),
            desired_overlay,
        }
    }

    pub fn update_overlay(&self, overlay: Option<&AttendanceOverlay>) {
        if let Ok(mut guard) = self.desired_overlay.lock() {
            let next = overlay.cloned();
            if *guard == next {
                return;
            }
            *guard = next;
        }
        let hwnd = self.host_hwnd.load(Ordering::Acquire) as HWND;
        if !hwnd.is_null() {
            unsafe {
                PostMessageW(hwnd, WM_APP_UPDATE_OVERLAY, 0, 0);
            }
        }
    }

    pub fn preview_overlay(&self, end: bool) -> bool {
        let hwnd = self.host_hwnd.load(Ordering::Acquire) as HWND;
        !hwnd.is_null() && unsafe { PostMessageW(hwnd, WM_APP_PREVIEW, end as usize, 0) != 0 }
    }

    pub fn shutdown(&self) {
        let hwnd = self.host_hwnd.swap(0, Ordering::AcqRel) as HWND;
        if !hwnd.is_null() {
            unsafe {
                PostMessageW(hwnd, WM_APP_SHUTDOWN, 0, 0);
            }
        }
    }
}

impl Drop for PlatformBridge {
    fn drop(&mut self) {
        self.shutdown();
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct MonitorBounds {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum WindowRenderMode {
    Glow(GlowTint),
    Badge(GlowTint, &'static str),
    Countdown(i64, i64),
}

struct OverlayWindow {
    hwnd: HWND,
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    mem_dc: HDC,
    bitmap: HBITMAP,
    prev_obj: HGDIOBJ,
    bits: *mut u8,
    mode: WindowRenderMode,
}

impl OverlayWindow {
    unsafe fn destroy(self) {
        if !self.mem_dc.is_null() {
            if !self.prev_obj.is_null() {
                SelectObject(self.mem_dc, self.prev_obj);
            }
            if !self.bitmap.is_null() {
                DeleteObject(self.bitmap);
            }
            DeleteDC(self.mem_dc);
        }
        if !self.hwnd.is_null() {
            DestroyWindow(self.hwnd);
        }
    }
}

struct Win32PlatformState {
    host_hwnd: HWND,
    desired_overlay: Arc<Mutex<Option<AttendanceOverlay>>>,
    on_event: EventCallback,
    locked: bool,
    sleeping: bool,
    preview: Option<(bool, Instant)>,
    pulse_timer_active: bool,
    pulse_started_at: Instant,
    active_overlay: Option<AttendanceOverlay>,
    windows: Vec<OverlayWindow>,
    overlay_class: Vec<u16>,
}

thread_local! {
    static PLATFORM_STATE: RefCell<Option<Win32PlatformState>> = const { RefCell::new(None) };
}

fn to_wide_null(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn is_reduced_motion_enabled() -> bool {
    let mut anim_enabled: i32 = 1;
    let ok = unsafe {
        SystemParametersInfoW(
            SPI_GETCLIENTAREAANIMATION,
            0,
            &mut anim_enabled as *mut i32 as *mut c_void,
            0,
        )
    };
    ok != 0 && anim_enabled == 0
}

unsafe extern "system" fn enum_monitors_proc(
    monitor: HMONITOR,
    _hdc: HDC,
    _rect: *mut RECT,
    lparam: LPARAM,
) -> BOOL {
    let list = &mut *(lparam as *mut Vec<MonitorBounds>);
    let mut mi: MONITORINFO = std::mem::zeroed();
    mi.cbSize = std::mem::size_of::<MONITORINFO>() as u32;
    if GetMonitorInfoW(monitor, &mut mi) != 0 {
        let w = (mi.rcMonitor.right - mi.rcMonitor.left).max(0) as u32;
        let h = (mi.rcMonitor.bottom - mi.rcMonitor.top).max(0) as u32;
        if w > 0 && h > 0 {
            list.push(MonitorBounds {
                x: mi.rcMonitor.left,
                y: mi.rcMonitor.top,
                w,
                h,
            });
        }
    }
    1
}

fn enumerate_monitors() -> Vec<MonitorBounds> {
    let mut monitors = Vec::new();
    let ptr = &mut monitors as *mut Vec<MonitorBounds> as LPARAM;
    unsafe {
        EnumDisplayMonitors(
            std::ptr::null_mut(),
            std::ptr::null(),
            Some(enum_monitors_proc),
            ptr,
        );
    }
    monitors
}

unsafe fn create_top_down_dib(width: u32, height: u32) -> Option<(HDC, HBITMAP, HGDIOBJ, *mut u8)> {
    let screen_dc = GetDC(std::ptr::null_mut());
    if screen_dc.is_null() {
        return None;
    }
    let mem_dc = CreateCompatibleDC(screen_dc);
    ReleaseDC(std::ptr::null_mut(), screen_dc);
    if mem_dc.is_null() {
        return None;
    }

    let bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: width as i32,
            biHeight: -(height as i32),
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB as u32,
            biSizeImage: 0,
            biXPelsPerMeter: 0,
            biYPelsPerMeter: 0,
            biClrUsed: 0,
            biClrImportant: 0,
        },
        bmiColors: [RGBQUAD {
            rgbBlue: 0,
            rgbGreen: 0,
            rgbRed: 0,
            rgbReserved: 0,
        }],
    };

    let mut raw_bits: *mut c_void = std::ptr::null_mut();
    let bitmap = CreateDIBSection(
        mem_dc,
        &bmi,
        DIB_RGB_COLORS,
        &mut raw_bits,
        std::ptr::null_mut(),
        0,
    );
    if bitmap.is_null() || raw_bits.is_null() {
        if !bitmap.is_null() {
            DeleteObject(bitmap);
        }
        DeleteDC(mem_dc);
        return None;
    }

    let prev_obj = SelectObject(mem_dc, bitmap);
    Some((mem_dc, bitmap, prev_obj, raw_bits as *mut u8))
}

unsafe fn draw_mask(
    tmp_dc: HDC,
    width: u32,
    height: u32,
    typeface: &str,
    pitch_and_family: u32,
    text: &str,
    font_height: i32,
) {
    let black_brush = CreateSolidBrush(0);
    let mut fill_rc = RECT {
        left: 0,
        top: 0,
        right: width as i32,
        bottom: height as i32,
    };
    FillRect(tmp_dc, &fill_rc, black_brush);
    DeleteObject(black_brush);

    let face = to_wide_null(typeface);
    let font: HFONT = CreateFontW(
        font_height,
        0,
        0,
        0,
        FW_BOLD as i32,
        0,
        0,
        0,
        DEFAULT_CHARSET as u32,
        OUT_DEFAULT_PRECIS as u32,
        CLIP_DEFAULT_PRECIS as u32,
        ANTIALIASED_QUALITY as u32,
        pitch_and_family,
        face.as_ptr(),
    );

    let prev_font = if !font.is_null() {
        SelectObject(tmp_dc, font)
    } else {
        std::ptr::null_mut()
    };

    SetBkMode(tmp_dc, TRANSPARENT as i32);
    SetTextColor(tmp_dc, 0x00FF_FFFF);

    let mut label = to_wide_null(text);
    DrawTextW(
        tmp_dc,
        label.as_mut_ptr(),
        -1,
        &mut fill_rc,
        DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOCLIP,
    );

    if !prev_font.is_null() {
        SelectObject(tmp_dc, prev_font);
    }
    if !font.is_null() {
        DeleteObject(font);
    }
    // Finish batched GDI writes before reading DIB memory on the CPU.
    GdiFlush();
}

unsafe fn render_countdown_into_dib(
    dc: HDC,
    bits: *mut u8,
    diameter: u32,
    seconds: i64,
    total: i64,
) {
    draw_mask(
        dc,
        diameter,
        diameter,
        "Consolas",
        (FIXED_PITCH as u32) | (FF_MODERN as u32),
        &seconds.to_string(),
        -((diameter as f32 * 0.47).round() as i32),
    );
    let mask = std::slice::from_raw_parts_mut(bits, diameter as usize * diameter as usize * 4);
    let pixels = composite_countdown_mask_bgra(mask, diameter, seconds, total);
    mask.copy_from_slice(&pixels);
}

unsafe fn push_layered_frame(win: &OverlayWindow, alpha: u8) {
    let pt_dst = POINT { x: win.x, y: win.y };
    let size = SIZE {
        cx: win.w as i32,
        cy: win.h as i32,
    };
    let pt_src = POINT { x: 0, y: 0 };
    let blend = BLENDFUNCTION {
        BlendOp: AC_SRC_OVER as u8,
        BlendFlags: 0,
        SourceConstantAlpha: alpha,
        AlphaFormat: AC_SRC_ALPHA as u8,
    };
    UpdateLayeredWindow(
        win.hwnd,
        std::ptr::null_mut(),
        &pt_dst,
        &size,
        win.mem_dc,
        &pt_src,
        0,
        &blend,
        ULW_ALPHA,
    );
}

unsafe fn build_overlay_window(
    class_name: &[u16],
    hinstance: *mut c_void,
    bounds: MonitorBounds,
    mode: WindowRenderMode,
    alpha: u8,
) -> Option<OverlayWindow> {
    let (wx, wy, ww, wh) = match mode {
        WindowRenderMode::Glow(_) => (bounds.x, bounds.y, bounds.w, bounds.h),
        WindowRenderMode::Badge(_, text) => {
            let scale = (bounds.w.min(bounds.h) as f32 / 900.).clamp(1., 3.);
            let width = ((if text.starts_with("预览") {
                180.
            } else {
                120.
            }) * scale)
                .round() as u32;
            let height = (38. * scale).round() as u32;
            let x = bounds.x + (bounds.w as i32 - width as i32) / 2;
            (x, bounds.y + (36. * scale).round() as i32, width, height)
        }
        WindowRenderMode::Countdown(..) => {
            let diameter = (bounds.w.min(bounds.h) as f32 * 0.30)
                .round()
                .clamp(1., 640.) as u32;
            let cx = bounds.x + ((bounds.w as i32 - diameter as i32) / 2);
            let cy = bounds.y + ((bounds.h as i32 - diameter as i32) / 2);
            (cx, cy, diameter, diameter)
        }
    };

    let hwnd = CreateWindowExW(
        WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        class_name.as_ptr(),
        std::ptr::null(),
        WS_POPUP,
        wx,
        wy,
        ww as i32,
        wh as i32,
        std::ptr::null_mut(),
        std::ptr::null_mut(),
        hinstance,
        std::ptr::null(),
    );
    if hwnd.is_null() {
        return None;
    }

    let Some((mem_dc, bitmap, prev_obj, bits)) = create_top_down_dib(ww, wh) else {
        DestroyWindow(hwnd);
        return None;
    };

    match mode {
        WindowRenderMode::Glow(tint) => {
            let pixels = render_edge_glow_bgra(ww, wh, tint);
            std::ptr::copy_nonoverlapping(pixels.as_ptr(), bits, pixels.len());
        }
        WindowRenderMode::Badge(tint, text) => {
            draw_mask(
                mem_dc,
                ww,
                wh,
                "Microsoft YaHei UI",
                (DEFAULT_PITCH as u32) | (FF_SWISS as u32),
                text,
                -(wh as i32 * 16 / 38),
            );
            let mask = std::slice::from_raw_parts_mut(bits, ww as usize * wh as usize * 4);
            composite_badge(mask, ww, wh, tint);
        }
        WindowRenderMode::Countdown(seconds, total) => {
            render_countdown_into_dib(mem_dc, bits, ww, seconds, total);
        }
    }

    let win = OverlayWindow {
        hwnd,
        x: wx,
        y: wy,
        w: ww,
        h: wh,
        mem_dc,
        bitmap,
        prev_obj,
        bits,
        mode,
    };

    let frame_alpha = match mode {
        WindowRenderMode::Glow(_) => alpha,
        WindowRenderMode::Badge(..) | WindowRenderMode::Countdown(..) => 255,
    };
    push_layered_frame(&win, frame_alpha);
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    SetWindowPos(
        hwnd,
        HWND_TOPMOST,
        0,
        0,
        0,
        0,
        SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW,
    );
    Some(win)
}

impl Win32PlatformState {
    fn clear_start_desired_overlay(&self) {
        if let Ok(mut guard) = self.desired_overlay.lock() {
            if matches!(*guard, Some(AttendanceOverlay::Start { .. })) {
                *guard = None;
            }
        }
    }

    fn clear_windows(&mut self) {
        if self.pulse_timer_active {
            unsafe {
                KillTimer(self.host_hwnd, PULSE_TIMER_ID);
            }
            self.pulse_timer_active = false;
        }
        for win in self.windows.drain(..) {
            unsafe {
                win.destroy();
            }
        }
        self.active_overlay = None;
    }

    fn stop_preview(&mut self) {
        if self.preview.take().is_some() {
            unsafe {
                KillTimer(self.host_hwnd, PREVIEW_TIMER_ID);
            }
            self.clear_windows();
        }
    }

    fn reconcile(&mut self, force_rebuild: bool) {
        let desired = if self.locked || self.sleeping {
            None
        } else {
            self.desired_overlay.lock().ok().and_then(|g| g.clone())
        };

        if self.locked || self.sleeping || desired.is_some() {
            self.stop_preview();
        }
        let preview = self
            .preview
            .and_then(|(end, start)| preview_frame(end, start.elapsed().as_secs()));
        if preview.is_none() {
            self.stop_preview();
        }
        let Some(overlay) = desired.or(preview) else {
            self.clear_windows();
            return;
        };

        let is_glow = matches!(
            overlay,
            AttendanceOverlay::Start { .. } | AttendanceOverlay::End
        );

        let needs_rebuild = force_rebuild
            || self.windows.is_empty()
            || match (&self.active_overlay, &overlay) {
                (Some(AttendanceOverlay::Start { .. }), AttendanceOverlay::Start { .. }) => false,
                (Some(AttendanceOverlay::End), AttendanceOverlay::End) => false,
                (
                    Some(AttendanceOverlay::Countdown { seconds: a }),
                    AttendanceOverlay::Countdown { seconds: b },
                ) => a != b,
                _ => true,
            };

        if needs_rebuild {
            // Leave each monitor's caption in place between ticks.
            if !force_rebuild
                && self
                    .windows
                    .iter()
                    .any(|win| matches!(win.mode, WindowRenderMode::Countdown(..)))
            {
                if let AttendanceOverlay::Countdown { seconds } = overlay {
                    for win in &mut self.windows {
                        if let WindowRenderMode::Countdown(_, total) = win.mode {
                            unsafe {
                                render_countdown_into_dib(
                                    win.mem_dc, win.bits, win.w, seconds, total,
                                );
                                push_layered_frame(win, 255);
                            }
                            win.mode = WindowRenderMode::Countdown(seconds, total);
                        }
                    }
                    self.active_overlay = Some(overlay);
                    return;
                }
            }

            self.clear_windows();
            let hinstance = unsafe { GetModuleHandleW(std::ptr::null()) };
            let reduced = is_reduced_motion_enabled();
            if is_glow {
                self.pulse_started_at = Instant::now();
            }
            let alpha = pulse_alpha(0.0, reduced);
            let mode = match &overlay {
                AttendanceOverlay::Start { .. } => WindowRenderMode::Glow(GlowTint::Red),
                AttendanceOverlay::End => WindowRenderMode::Glow(GlowTint::Green),
                AttendanceOverlay::Countdown { seconds } => WindowRenderMode::Countdown(
                    *seconds,
                    if self.preview.is_some() { 3 } else { 10 },
                ),
            };
            let badge = match (mode, self.preview.is_some()) {
                (WindowRenderMode::Glow(GlowTint::Red), true) => {
                    Some((GlowTint::Red, "预览 · 请打上班卡"))
                }
                (WindowRenderMode::Glow(GlowTint::Green), true) => {
                    Some((GlowTint::Green, "预览 · 请打下班卡"))
                }
                (WindowRenderMode::Glow(GlowTint::Red), false) => {
                    Some((GlowTint::Red, "请打上班卡"))
                }
                (WindowRenderMode::Glow(GlowTint::Green), false) => {
                    Some((GlowTint::Green, "请打下班卡"))
                }
                (WindowRenderMode::Countdown(..), false) => Some((GlowTint::Red, "下班倒计时")),
                (WindowRenderMode::Countdown(..), true) => {
                    Some((GlowTint::Red, "预览 · 下班倒计时"))
                }
                _ => None,
            };
            for bounds in enumerate_monitors() {
                let mut add_window = |mode| {
                    if let Some(win) = unsafe {
                        build_overlay_window(&self.overlay_class, hinstance, bounds, mode, alpha)
                    } {
                        self.windows.push(win);
                    }
                };
                add_window(mode);
                if let Some((tint, text)) = badge {
                    add_window(WindowRenderMode::Badge(tint, text));
                }
            }
            self.active_overlay = Some(overlay);

            if is_glow && !reduced && !self.windows.is_empty() {
                unsafe {
                    SetTimer(self.host_hwnd, PULSE_TIMER_ID, PULSE_INTERVAL_MS, None);
                }
                self.pulse_timer_active = true;
            }
        }
    }

    fn on_pulse_tick(&mut self) {
        let reduced = is_reduced_motion_enabled();
        let alpha = pulse_alpha(self.pulse_started_at.elapsed().as_secs_f32(), reduced);
        for win in &self.windows {
            if matches!(win.mode, WindowRenderMode::Glow(_)) {
                unsafe {
                    push_layered_frame(win, alpha);
                }
            }
        }
        if reduced && self.pulse_timer_active {
            unsafe {
                KillTimer(self.host_hwnd, PULSE_TIMER_ID);
            }
            self.pulse_timer_active = false;
        }
    }
}

unsafe extern "system" fn overlay_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    DefWindowProcW(hwnd, msg, wparam, lparam)
}

unsafe extern "system" fn host_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match msg {
        WM_APP_UPDATE_OVERLAY => {
            PLATFORM_STATE.with(|cell| {
                if let Some(st) = cell.borrow_mut().as_mut() {
                    st.reconcile(false);
                }
            });
            0
        }
        WM_APP_PREVIEW => {
            PLATFORM_STATE.with(|cell| {
                if let Some(st) = cell.borrow_mut().as_mut() {
                    if st.locked
                        || st.sleeping
                        || st.desired_overlay.lock().map_or(true, |d| d.is_some())
                    {
                        return;
                    }
                    st.stop_preview();
                    if SetTimer(hwnd, PREVIEW_TIMER_ID, 100, None) != 0 {
                        st.preview = Some((wparam != 0, Instant::now()));
                        st.reconcile(true);
                    }
                }
            });
            0
        }
        WM_APP_SHUTDOWN => {
            PLATFORM_STATE.with(|cell| {
                if let Some(st) = cell.borrow_mut().as_mut() {
                    st.clear_windows();
                }
            });
            DestroyWindow(hwnd);
            0
        }
        WM_TIMER => {
            if wparam == PREVIEW_TIMER_ID {
                PLATFORM_STATE.with(|cell| {
                    if let Some(st) = cell.borrow_mut().as_mut() {
                        st.reconcile(false);
                    }
                });
            } else if wparam == PULSE_TIMER_ID {
                PLATFORM_STATE.with(|cell| {
                    if let Some(st) = cell.borrow_mut().as_mut() {
                        st.on_pulse_tick();
                    }
                });
            }
            0
        }
        WM_WTSSESSION_CHANGE => {
            let code = wparam as u32;
            let mut event_cb: Option<(EventCallback, SystemEvent)> = None;
            PLATFORM_STATE.with(|cell| {
                if let Some(st) = cell.borrow_mut().as_mut() {
                    match code {
                        WTS_SESSION_LOCK => {
                            st.locked = true;
                            st.stop_preview();
                            st.clear_start_desired_overlay();
                            st.clear_windows();
                            event_cb = Some((Arc::clone(&st.on_event), SystemEvent::LockOrSleep));
                        }
                        WTS_SESSION_UNLOCK => {
                            let was_inactive = st.locked;
                            st.locked = false;
                            if was_inactive && !st.sleeping {
                                // Wait for the refreshed clock instead of replaying a stale countdown.
                                if let Ok(mut desired) = st.desired_overlay.lock() {
                                    *desired = None;
                                }
                                event_cb =
                                    Some((Arc::clone(&st.on_event), SystemEvent::WakeOrUnlock));
                            }
                        }
                        _ => {}
                    }
                }
            });
            if let Some((cb, ev)) = event_cb {
                cb(ev);
            }
            0
        }
        WM_POWERBROADCAST => {
            let code = wparam as u32;
            let mut event_cb: Option<(EventCallback, SystemEvent)> = None;
            PLATFORM_STATE.with(|cell| {
                if let Some(st) = cell.borrow_mut().as_mut() {
                    match code {
                        PBT_APMSUSPEND => {
                            st.sleeping = true;
                            st.stop_preview();
                            st.clear_start_desired_overlay();
                            st.clear_windows();
                            event_cb = Some((Arc::clone(&st.on_event), SystemEvent::LockOrSleep));
                        }
                        PBT_APMRESUMEAUTOMATIC | PBT_APMRESUMESUSPEND => {
                            let was_inactive = st.sleeping;
                            st.sleeping = false;
                            if was_inactive && !st.locked {
                                // Wait for the refreshed clock instead of replaying a stale countdown.
                                if let Ok(mut desired) = st.desired_overlay.lock() {
                                    *desired = None;
                                }
                                event_cb =
                                    Some((Arc::clone(&st.on_event), SystemEvent::WakeOrUnlock));
                            }
                        }
                        _ => {}
                    }
                }
            });
            if let Some((cb, ev)) = event_cb {
                cb(ev);
            }
            0
        }
        WM_DISPLAYCHANGE | WM_DPICHANGED => {
            PLATFORM_STATE.with(|cell| {
                if let Some(st) = cell.borrow_mut().as_mut() {
                    st.reconcile(true);
                }
            });
            0
        }
        WM_DESTROY => {
            WTSUnRegisterSessionNotification(hwnd);
            PLATFORM_STATE.with(|cell| {
                if let Some(mut st) = cell.borrow_mut().take() {
                    st.clear_windows();
                }
            });
            PostQuitMessage(0);
            0
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

fn run_platform_loop(
    desired_overlay: Arc<Mutex<Option<AttendanceOverlay>>>,
    on_event: EventCallback,
    ready_tx: std::sync::mpsc::SyncSender<isize>,
) {
    unsafe {
        let hinstance = GetModuleHandleW(std::ptr::null());
        let host_class = to_wide_null("DingTickPlatformHost");
        let overlay_class = to_wide_null("DingTickOverlayWindow");

        let host_wc = WNDCLASSW {
            style: 0,
            lpfnWndProc: Some(host_wnd_proc),
            cbClsExtra: 0,
            cbWndExtra: 0,
            hInstance: hinstance,
            hIcon: std::ptr::null_mut(),
            hCursor: std::ptr::null_mut(),
            hbrBackground: std::ptr::null_mut(),
            lpszMenuName: std::ptr::null(),
            lpszClassName: host_class.as_ptr(),
        };
        RegisterClassW(&host_wc);

        let overlay_wc = WNDCLASSW {
            style: 0,
            lpfnWndProc: Some(overlay_wnd_proc),
            cbClsExtra: 0,
            cbWndExtra: 0,
            hInstance: hinstance,
            hIcon: std::ptr::null_mut(),
            hCursor: std::ptr::null_mut(),
            hbrBackground: std::ptr::null_mut(),
            lpszMenuName: std::ptr::null(),
            lpszClassName: overlay_class.as_ptr(),
        };
        RegisterClassW(&overlay_wc);

        // Top-level invisible WS_POPUP window (not HWND_MESSAGE) so it receives
        // WM_POWERBROADCAST and WM_DISPLAYCHANGE reliably.
        let host_hwnd = CreateWindowExW(
            WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
            host_class.as_ptr(),
            std::ptr::null(),
            WS_POPUP,
            0,
            0,
            0,
            0,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            hinstance,
            std::ptr::null(),
        );

        if host_hwnd.is_null() {
            let _ = ready_tx.send(0);
            return;
        }

        let _ = WTSRegisterSessionNotification(host_hwnd, NOTIFY_FOR_THIS_SESSION);

        PLATFORM_STATE.with(|cell| {
            *cell.borrow_mut() = Some(Win32PlatformState {
                host_hwnd,
                desired_overlay,
                on_event,
                locked: false,
                sleeping: false,
                preview: None,
                pulse_timer_active: false,
                pulse_started_at: Instant::now(),
                active_overlay: None,
                windows: Vec::new(),
                overlay_class,
            });
        });

        let _ = ready_tx.send(host_hwnd as isize);

        let mut msg: MSG = std::mem::zeroed();
        while GetMessageW(&mut msg, std::ptr::null_mut(), 0, 0) > 0 {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
}

pub fn open_external_url(raw: &str) -> Result<(), String> {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::UI::Shell::ShellExecuteW;
    use windows_sys::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;

    let validated = crate::core::overtime::validate_external_url(raw)?;
    let op: Vec<u16> = OsStr::new("open").encode_wide().chain(Some(0)).collect();
    let target: Vec<u16> = OsStr::new(&validated).encode_wide().chain(Some(0)).collect();
    let code = unsafe {
        ShellExecuteW(
            std::ptr::null_mut(),
            op.as_ptr(),
            target.as_ptr(),
            std::ptr::null(),
            std::ptr::null(),
            SW_SHOWNORMAL,
        ) as isize
    };
    if code <= 32 {
        return Err(format!("无法打开外部链接（ShellExecuteW 返回 {code}）"));
    }
    Ok(())
}
