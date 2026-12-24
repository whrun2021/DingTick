pub mod core;
pub mod dingtalk;
pub mod platform;
pub mod records;
pub mod state;

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};
use std::sync::Arc;
use tauri::menu::{MenuBuilder, MenuItemBuilder};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Emitter, Manager, PhysicalPosition, State, WindowEvent};
use tauri_plugin_autostart::{MacosLauncher, ManagerExt};
use tauri_plugin_notification::NotificationExt;
use tauri_plugin_updater::UpdaterExt;
use tokio::sync::Mutex;

use crate::core::approvals::{ApprovalCategory, ApprovalDetail, ApprovalListQuery, ApprovalPage};
use crate::core::clock;
use crate::core::overtime::{
    self, OvertimeHistory, OvertimeCandidate, OvertimeDraft, OvertimeForecast,
    OvertimeFormSchema, OvertimeRule, OvertimeSubmissionConfirmation, OvertimeTemplate,
};
use crate::core::statistics::StatisticsDay;
use crate::core::model::{DingTalkError, Schedule};
use crate::core::skin::AppSkin;
use crate::dingtalk::approvals::ApprovalService;
use crate::dingtalk::overtime::{OvertimeService, SubmitOutcome};
use crate::dingtalk::DingTalkClient;
use crate::platform::{PlatformBridge, SystemEvent};
use crate::state::window_layout::{
    resolve_panel_position, resolve_pill_position, MonitorRect, WindowPosition,
};
use crate::state::{AppState, AppStateDto, ConfirmManualEndResult};

struct RuntimeContext {
    state: Mutex<AppState>,
    resource_dir: Option<PathBuf>,
    platform: PlatformBridge,
    pending_pill_pos: std::sync::Mutex<Option<(WindowPosition, i64)>>,
    last_panel_blur_ms: AtomicI64,
    overtime_submitting: Arc<AtomicBool>,
    overtime_ledger: crate::dingtalk::overtime::SubmissionLedger,
    overtime_session: std::sync::Mutex<OvertimeSession>,
}

impl RuntimeContext {
    fn overtime_session(&self) -> Result<std::sync::MutexGuard<'_, OvertimeSession>, String> {
        self.overtime_session.lock().map_err(|_| "加班申请状态不可用".into())
    }

    fn reset_overtime_session(&self) {
        if let Ok(mut s) = self.overtime_session.lock() {
            s.invalidate();
            s.context = None;
            s.schema = None;
            s.rule = None;
            s.rest_days.clear();
            s.drafts = overtime::DraftGate::default();
            s.generation += 1;
        }
    }

    fn cli(&self) -> DingTalkClient {
        DingTalkClient::new(self.resource_dir.clone())
    }

    async fn flush_pending_pill_pos(&self, force: bool) {
        let candidate = {
            let Ok(mut guard) = self.pending_pill_pos.lock() else {
                return;
            };
            let Some((pos, updated_at)) = *guard else {
                return;
            };
            if !force && clock::now_ms() - updated_at < 500 {
                return;
            }
            *guard = None;
            pos
        };
        let mut st = self.state.lock().await;
        st.set_pill_position(candidate);
    }
}

fn emit_state(app: &AppHandle, dto: &AppStateDto) {
    let _ = app.emit("attendance://state", dto);
}

fn collect_monitor_rects(win: &tauri::WebviewWindow) -> (Vec<MonitorRect>, usize) {
    let Ok(monitors) = win.available_monitors() else {
        return (Vec::new(), 0);
    };
    let primary_name = win
        .primary_monitor()
        .ok()
        .flatten()
        .and_then(|m| m.name().cloned());

    let mut primary_idx = 0;
    let rects = monitors
        .into_iter()
        .enumerate()
        .map(|(idx, m)| {
            if let (Some(ref p), Some(name)) = (&primary_name, m.name()) {
                if p == name {
                    primary_idx = idx;
                }
            }
            let wa = m.work_area();
            MonitorRect {
                x: wa.position.x,
                y: wa.position.y,
                width: wa.size.width as i32,
                height: wa.size.height as i32,
            }
        })
        .collect();
    (rects, primary_idx)
}

fn position_main_panel_near_pill(app: &AppHandle, main_win: &tauri::WebviewWindow) {
    let (monitors, primary_idx) = collect_monitor_rects(main_win);
    if monitors.is_empty() {
        return;
    }
    let panel_size = main_win
        .outer_size()
        .map(|s| (s.width as i32, s.height as i32))
        .unwrap_or((400, 568));

    let pill_rect = app.get_webview_window("pill").and_then(|pill| {
        if !pill.is_visible().unwrap_or(false) {
            return None;
        }
        let pos = pill.outer_position().ok()?;
        let size = pill.outer_size().ok()?;
        Some((pos.x, pos.y, size.width as i32, size.height as i32))
    });

    if let Some(target) = resolve_panel_position(panel_size, pill_rect, &monitors, primary_idx) {
        let _ = main_win.set_position(PhysicalPosition::new(target.x, target.y));
    }
}

fn toggle_window_visibility(app: &AppHandle, label: &str) {
    if let Some(win) = app.get_webview_window(label) {
        if win.is_visible().unwrap_or(false) {
            let _ = win.hide();
        } else {
            if label == "main" {
                if let Some(ctx) = app.try_state::<Arc<RuntimeContext>>() {
                    let last_blur = ctx.last_panel_blur_ms.load(Ordering::Acquire);
                    if clock::now_ms() - last_blur < 220 {
                        return;
                    }
                }
                position_main_panel_near_pill(app, &win);
            }
            let _ = win.show();
            let _ = win.set_focus();
        }
    }
}

fn show_window(app: &AppHandle, label: &str) {
    if let Some(win) = app.get_webview_window(label) {
        if label == "main" {
            position_main_panel_near_pill(app, &win);
        }
        let _ = win.show();
        let _ = win.set_focus();
    }
}

// Keep the one-second clock and system event receiver responsive during CLI I/O.
fn queue_refresh(app: &AppHandle, ctx: &Arc<RuntimeContext>, punches_only: bool) {
    let app = app.clone();
    let ctx = Arc::clone(ctx);
    tauri::async_runtime::spawn(async move {
        perform_refresh(&app, &ctx, false, punches_only).await;
    });
}

async fn perform_refresh(
    app: &AppHandle,
    ctx: &Arc<RuntimeContext>,
    recheck_breaks: bool,
    punches_only: bool,
) -> AppStateDto {
    let mut current_recheck_breaks = recheck_breaks;
    let mut current_punches_only = punches_only;

    loop {
        let (account, day, generation, should_fetch) = {
            let mut st = ctx.state.lock().await;
            let _ = st.update_clock(clock::now_ms());
            if st.connecting {
                return st.to_dto();
            }
            if st.syncing {
                st.sync_again = true;
                st.recheck_queued |= current_recheck_breaks;
                if !current_punches_only {
                    st.sync_again_full = true;
                }
                return st.to_dto();
            }
            let Some(acc) = st.account().cloned() else {
                return st.to_dto();
            };
            let day = st
                .snapshot
                .as_ref()
                .map(|s| s.day.clone())
                .unwrap_or_else(|| clock::day(st.now_ms));
            st.syncing = true;
            st.start_check.mark_sync_started();
            if !current_punches_only {
                st.last_attempt_ms = Some(st.now_ms);
            }
            st.last_punch_attempt_ms = Some(st.now_ms);
            (acc, day, st.generation, true)
        };

        if should_fetch {
            let dto = ctx.state.lock().await.to_dto();
            emit_state(app, &dto);
        }

        let cli = ctx.cli();
        let (schedule_res, punches_res) = tokio::join!(
            async {
                if current_punches_only { None } else { Some(cli.schedule(&account, &day).await) }
            },
            cli.punches(&account, &day)
        );

        let mut break_target: Option<(String, u64)> = None;
        let mut prefetch_at = None;
        let (dto, requested_again, next_full) = {
            let mut st = ctx.state.lock().await;
            if st.generation != generation {
                return st.to_dto();
            }
            let now_ms = clock::now_ms();
            let _ = st.update_clock(now_ms);
            st.syncing = false;
            current_recheck_breaks |= std::mem::take(&mut st.recheck_queued);
            let requested_again = std::mem::take(&mut st.sync_again);
            let next_full = std::mem::take(&mut st.sync_again_full);

            if st.snapshot.as_ref().is_some_and(|s| s.day != day) {
                current_punches_only = false;
                continue;
            }
            if let Some(mut current) = st.snapshot.take() {
                let mut changed = false;
                if current.day == day {
                    if let Some(sched) = schedule_res {
                        match sched {
                            Ok(value) => {
                                changed = true;
                                st.issue = None;
                                if !requested_again {
                                    prefetch_at = st.begin_schedule_prefetch();
                                }
                                let prev_class = current.shift().and_then(|s| s.class_id.clone());
                                current.schedule = value;
                                if current.schedule == Schedule::Rest {
                                    current.manual_end_ms = None;
                                }
                                let new_class = current.shift().and_then(|s| s.class_id.clone());
                                if new_class != prev_class {
                                    st.break_request += 1;
                                    current.break_periods = None;
                                    current.breaks_checked_at_ms = None;
                                    st.last_break_attempt_ms = None;
                                    st.break_issue = None;
                                }
                                current.schedule_checked_at_ms = Some(now_ms);
                                if let Some(cid) = new_class {
                                    let stale_breaks = current
                                        .breaks_checked_at_ms
                                        .map(|ts| now_ms - ts >= 3_600_000)
                                        .unwrap_or(true);
                                    let retry_ok = st
                                        .last_break_attempt_ms
                                        .map(|ts| now_ms - ts >= 300_000)
                                        .unwrap_or(true);
                                    if !requested_again && (current_recheck_breaks || (stale_breaks && retry_ok)) {
                                        st.last_break_attempt_ms = Some(now_ms);
                                        st.break_request += 1;
                                        break_target = Some((cid, st.break_request));
                                    }
                                }
                            }
                            Err(err) => {
                                st.issue = Some(err);
                            }
                        }
                    }

                    match punches_res {
                        Ok(map) => {
                            changed = true;
                            st.punch_issue = None;
                            for (k, v) in map {
                                current.punches.insert(k, v);
                            }
                            current.punches_checked_at_ms = Some(now_ms);
                        }
                        Err(err) => {
                            st.punch_issue = Some(err);
                        }
                    }
                }
                st.snapshot = Some(current);
                if changed {
                    st.persist_current_snapshot();
                }
            }

            if !current_punches_only {
                st.last_attempt_ms = Some(now_ms);
            }
            st.last_punch_attempt_ms = Some(now_ms);
            st.record_sync(current_punches_only);
            if !requested_again {
                let st_mut = &mut *st;
                let lead_minutes = st_mut.start_reminder_lead_minutes();
                st_mut.start_check.handle_sync_result(
                    st_mut.snapshot.as_ref(),
                    now_ms,
                    lead_minutes,
                    st_mut.issue,
                    st_mut.punch_issue,
                    current_punches_only,
                );
            }

            let overlay = st.current_overlay();
            ctx.platform.update_overlay(overlay.as_ref());
            (st.to_dto(), requested_again, next_full)
        };

        emit_state(app, &dto);

        if let Some(checked_at_ms) = prefetch_at {
            let ctx = Arc::clone(ctx);
            let cli = cli.clone();
            let account = account.clone();
            tauri::async_runtime::spawn(async move {
                if let Ok(upcoming) = cli.upcoming_schedules(&account, checked_at_ms).await {
                    let mut st = ctx.state.lock().await;
                    if st.generation == generation && clock::day(clock::now_ms()) == clock::day(checked_at_ms) {
                        st.persist_upcoming(upcoming);
                    }
                }
            });
        }

        if let Some((class_id, request)) = break_target {
            let breaks_res = cli.breaks(&account, &class_id, &day).await;
            let updated = {
                let mut st = ctx.state.lock().await;
                if st.generation != generation || st.break_request != request || clock::day(clock::now_ms()) != day {
                    return st.to_dto();
                }
                let now_ms = clock::now_ms();
                match breaks_res {
                    Ok(periods) => {
                        st.break_issue = None;
                        let mut should_persist = false;
                        if let Some(ref mut current) = st.snapshot {
                            if let Some(shift) = current.shift().cloned() {
                                let filtered = periods
                                    .into_iter()
                                    .filter(|p| p.start_ms >= shift.start_ms && p.end_ms <= shift.end_ms)
                                    .collect();
                                current.break_periods = Some(filtered);
                                current.breaks_checked_at_ms = Some(now_ms);
                                should_persist = true;
                            }
                        }
                        if should_persist {
                            st.persist_current_snapshot();
                        }
                    }
                    Err(err) => {
                        st.break_issue = Some(err);
                    }
                }
                st.to_dto()
            };
            emit_state(app, &updated);
            if !requested_again {
                return updated;
            }
        } else if !requested_again {
            return dto;
        }

        current_punches_only = !next_full && !current_recheck_breaks;
    }
}

fn send_due_notifications(app: &AppHandle, st: &mut AppState) {
    if st.needs_reconnect() || (st.syncing && !st.can_remind_offline()) || st.connecting {
        return;
    }
    let now_ms = st.now_ms;
    let Some(ref mut current) = st.snapshot else {
        return;
    };
    let due: Vec<_> = current
        .due_reminders(now_ms)
        .into_iter()
        .filter(|r| r.reference)
        .collect();
    if due.is_empty() {
        return;
    }
    for reminder in &due {
        current.sent.insert(reminder.punch);
    }
    for reminder in &due {
        let _ = app
            .notification()
            .builder()
            .title(reminder.title())
            .body(reminder.body())
            .show();
    }
    st.persist_current_snapshot();
}

#[tauri::command]
async fn get_state(ctx: State<'_, Arc<RuntimeContext>>) -> Result<AppStateDto, String> {
    let mut st = ctx.state.lock().await;
    let _ = st.update_clock(clock::now_ms());
    Ok(st.to_dto())
}

#[tauri::command]
async fn refresh_attendance(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
    recheck_breaks: bool,
) -> Result<AppStateDto, String> {
    Ok(perform_refresh(&app, &ctx, recheck_breaks, false).await)
}

#[tauri::command]
async fn discover_accounts(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
    sign_in: bool,
) -> Result<AppStateDto, String> {
    {
        let mut st = ctx.state.lock().await;
        if st.connecting || (sign_in && st.syncing) {
            return Ok(st.to_dto());
        }
        st.connecting = true;
        if sign_in {
            st.discovered_accounts = None;
        }
        st.connection_message = None;
        emit_state(&app, &st.to_dto());
    }

    let cli = ctx.cli();
    let res = async {
        if sign_in {
            cli.login().await?;
        }
        cli.accounts().await
    }
    .await;

    let (dto, auto_rebound) = {
        let mut st = ctx.state.lock().await;
        st.connecting = false;
        let mut rebound = false;
        match res {
            Ok(accounts) => {
                if accounts.is_empty() {
                    st.connection_message =
                        Some("请先在浏览器完成钉钉扫码和组织授权。".to_string());
                } else if sign_in && st.needs_reconnect() {
                    if let Some(current) = st.account().cloned() {
                        if accounts.iter().any(|a| a.id == current.id) {
                            st.bind_account_with_options(current, true);
                            rebound = true;
                        }
                    }
                }
                if !rebound {
                    st.discovered_accounts = Some(accounts);
                }
            }
            Err(err) => {
                st.connection_message = Some(err.to_string());
            }
        }
        (st.to_dto(), rebound)
    };
    if auto_rebound {
        ctx.reset_overtime_session();
        emit_state(&app, &dto);
        return Ok(perform_refresh(&app, &ctx, true, false).await);
    }
    emit_state(&app, &dto);
    Ok(dto)
}

#[tauri::command]
async fn bind_account(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    keep_discovered: Option<bool>,
) -> Result<AppStateDto, String> {
    let clear_discovered = !keep_discovered.unwrap_or(false);
    let changed = {
        let mut st = ctx.state.lock().await;
        let account = st
            .discovered_accounts
            .as_ref()
            .and_then(|list| list.iter().find(|a| a.id == account_id).cloned());
        if let Some(acc) = account {
            let should_refresh = st.account() != Some(&acc) || st.needs_reconnect();
            st.bind_account_with_options(acc, clear_discovered);
            let dto = st.to_dto();
            emit_state(&app, &dto);
            should_refresh
        } else {
            false
        }
    };
    if changed {
        ctx.reset_overtime_session();
        Ok(perform_refresh(&app, &ctx, true, false).await)
    } else {
        Ok(ctx.state.lock().await.to_dto())
    }
}

#[tauri::command]
async fn hide_accounts(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
) -> Result<AppStateDto, String> {
    let mut st = ctx.state.lock().await;
    st.discovered_accounts = None;
    st.connection_message = None;
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(dto)
}

#[tauri::command]
async fn attendance_statistics(
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    start: String,
    cached_through: Option<String>,
) -> Result<Vec<StatisticsDay>, String> {
    let first = clock::date_on_day("00:00", &start).ok_or("日期无效")?;
    let (account, generation, cache_revision, cached, today) = {
        let st = ctx.state.lock().await;
        let account = st.account().filter(|a| a.id == account_id).cloned().ok_or("账号已更换")?;
        let today = clock::day(st.now_ms);
        if clock::day(first) != start || start > today { return Err("日期无效".into()); }
        let last = cached_through.clone().unwrap_or_else(|| clock::day(first + 6 * 86_400_000));
        (account, st.generation, st.cache_revision(), st.statistics_cache(&start, &last), today)
    };
    if cached_through.is_some() {
        return Ok(cached.iter().map(|s| StatisticsDay::from_history(s, &today, true)).collect());
    }
    let end = clock::day(first + 6 * 86_400_000).min(today.clone());
    let requested_at = clock::now_ms();
    let data = ctx.cli().punch_history(&account, &start, &end).await.map_err(|e| e.to_string())?;
    let last = clock::date_on_day("00:00", &end).ok_or("日期无效")?;
    let week = crate::core::response::statistics_week(&data, &account, first, last, &today, &cached, requested_at)
        .map_err(|e| e.to_string())?;
    let mut st = ctx.state.lock().await;
    if st.generation != generation { return Err("账号已更换".into()); }
    if st.cache_revision() != cache_revision { return Err("缓存已清除，请重新加载".into()); }
    Ok(st.store_statistics(week))
}

#[tauri::command]
async fn set_skin(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
    skin: String,
) -> Result<AppStateDto, String> {
    let mut st = ctx.state.lock().await;
    st.set_skin(AppSkin::resolve(Some(&skin)));
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(dto)
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct ClearCacheResult {
    removed: usize,
    state: AppStateDto,
}

#[tauri::command]
async fn set_week_start_day(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
    week_start_day: String,
) -> Result<AppStateDto, String> {
    let mut st = ctx.state.lock().await;
    st.set_week_start_day(crate::state::WeekStartDay::resolve(Some(&week_start_day)));
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(dto)
}

#[tauri::command]
async fn get_cache_summary(
    ctx: State<'_, Arc<RuntimeContext>>,
) -> Result<Option<crate::records::CacheSummary>, String> {
    let st = ctx.state.lock().await;
    Ok(st.cache_summary())
}

#[tauri::command]
async fn clear_statistics_cache(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
) -> Result<ClearCacheResult, String> {
    if ctx.overtime_submitting.load(Ordering::Acquire) {
        return Err("正在提交加班申请，请稍后再试。".to_string());
    }
    let mut st = ctx.state.lock().await;
    if st.syncing {
        return Err("正在同步考勤数据，请稍后再试。".to_string());
    }
    let removed = st.clear_statistics_cache()?;
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(ClearCacheResult { removed, state: dto })
}

#[tauri::command]
async fn clear_overtime_cache(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
) -> Result<ClearCacheResult, String> {
    if ctx.overtime_submitting.load(Ordering::Acquire) {
        return Err("正在提交加班申请，请稍后再试。".to_string());
    }
    let (removed, dto) = {
        let mut st = ctx.state.lock().await;
        if st.syncing {
            return Err("正在同步考勤数据，请稍后再试。".to_string());
        }
        let removed = st.clear_overtime_cache()?;
        (removed, st.to_dto())
    };
    ctx.reset_overtime_session();
    emit_state(&app, &dto);
    Ok(ClearCacheResult { removed, state: dto })
}

#[tauri::command]
async fn set_start_reminder_lead_minutes(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
    minutes: i64,
) -> Result<AppStateDto, String> {
    let mut st = ctx.state.lock().await;
    st.set_start_reminder_lead_minutes(minutes, clock::now_ms());
    let overlay = st.current_overlay();
    ctx.platform.update_overlay(overlay.as_ref());
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(dto)
}

#[tauri::command]
async fn confirm_manual_end(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
    hhmm: String,
) -> Result<ConfirmManualEndResult, String> {
    let mut st = ctx.state.lock().await;
    let accepted = st.confirm_manual_end(&hhmm, clock::now_ms());
    if accepted {
        send_due_notifications(&app, &mut st);
    }
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(ConfirmManualEndResult {
        accepted,
        state: dto,
    })
}

#[tauri::command]
async fn clear_manual_end(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
) -> Result<AppStateDto, String> {
    let mut st = ctx.state.lock().await;
    st.clear_manual_end(clock::now_ms());
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(dto)
}

#[tauri::command]
async fn preview_overlay(ctx: State<'_, Arc<RuntimeContext>>, end: bool) -> Result<(), String> {
    let st = ctx.state.lock().await;
    if st.system_inactive || st.current_overlay().is_some() {
        return Err("当前无法预览，请在提醒结束后重试。".into());
    }
    if !ctx.platform.preview_overlay(end) {
        return Err("无法启动提醒预览。".into());
    }
    Ok(())
}

#[tauri::command]
async fn dismiss_overlay(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
) -> Result<AppStateDto, String> {
    let mut st = ctx.state.lock().await;
    st.dismiss_overlay(clock::now_ms());
    let overlay = st.current_overlay();
    ctx.platform.update_overlay(overlay.as_ref());
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(dto)
}

#[tauri::command]
async fn set_autostart(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
    enabled: bool,
) -> Result<AppStateDto, String> {
    let manager = app.autolaunch();
    let res = if enabled {
        manager.enable()
    } else {
        manager.disable()
    };
    if let Err(err) = res {
        return Err(err.to_string());
    }
    let mut st = ctx.state.lock().await;
    st.autostart_enabled = manager.is_enabled().unwrap_or(enabled);
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(dto)
}

#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct OvertimeContextDto {
    attendance_days: Vec<StatisticsDay>,
    cached_days: Vec<String>,
    cached_records: Vec<overtime::AppliedOvertimeRecord>,
    cached_template_name: Option<String>,
    work_days: Vec<String>,
    rest_days: Vec<String>,
    ledger_available: bool,
    rule: OvertimeRule,
    dept_id: String,
    templates: Vec<OvertimeTemplate>,
    selected_process_code: Option<String>,
    schema: Option<OvertimeFormSchema>,
    candidates: Vec<OvertimeCandidate>,
    generation: u64,
    history: OvertimeHistory,
    attendance_errors: Vec<String>,
    load_error: Option<String>,
}

#[derive(Default)]
struct OvertimeSession {
    rest_days: Vec<String>,
    generation: u64,
    context: Option<overtime::SubmissionContext>,
    schema: Option<OvertimeFormSchema>,
    rule: Option<OvertimeRule>,
    drafts: overtime::DraftGate,
    revision: u64,
}

impl OvertimeSession {
    fn invalidate(&mut self) -> u64 {
        self.revision += 1;
        self.drafts.clear();
        self.revision
    }
}

fn month_bounds(month: &str) -> Result<(String, String, i64, i64), String> {
    let parts: Vec<&str> = month.split('-').collect();
    if parts.len() != 2 {
        return Err("月份格式无效".into());
    }
    let year: i32 = parts[0].parse().map_err(|_| "月份格式无效")?;
    let m: u32 = parts[1].parse().map_err(|_| "月份格式无效")?;
    if !(1..=12).contains(&m) {
        return Err("月份格式无效".into());
    }
    let first_str = format!("{year:04}-{m:02}-01");
    let first_ms = clock::date_on_day("00:00", &first_str).ok_or("月份格式无效")?;
    let (next_y, next_m) = if m == 12 { (year + 1, 1) } else { (year, m + 1) };
    let next_first_str = format!("{next_y:04}-{next_m:02}-01");
    let next_first_ms = clock::date_on_day("00:00", &next_first_str).ok_or("月份格式无效")?;
    let last_ms = next_first_ms - 86_400_000;
    let last_str = clock::day(last_ms);
    Ok((first_str, last_str, first_ms, last_ms))
}

// A preview has no schema, generation, or verification state. Reading it cannot create a submission session.
#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct CachedOvertimeDto {
    rule: OvertimeRule,
    template_name: Option<String>,
    candidates: Vec<OvertimeCandidate>,
    records: Vec<overtime::AppliedOvertimeRecord>,
    rest_days: Vec<String>,
    work_days: Vec<String>,
}

#[cfg(test)]
fn cached_overtime(
    st: &AppState, account_id: &str, month: &str, process_code: Option<String>,
) -> Result<CachedOvertimeDto, String> {
    if !st.account().is_some_and(|a| a.id == account_id) {
        return Err("账号已更换".into());
    }
    let (first, last, _, _) = month_bounds(month)?;
    let process = process_code.or_else(|| st.selected_overtime_process_code(account_id));
    let preview = st.database.as_ref()
        .and_then(|db| db.overtime_preview(account_id, month, process.as_deref()).ok());
    let snapshots = st.statistics_cache(&first, &last);
    let today = clock::day(st.now_ms);
    let days: Vec<_> = snapshots.iter().map(|s| StatisticsDay::from_history(s, &today, true)).collect();
    let rule = preview.as_ref().map(|p| p.rule.clone()).unwrap_or_else(OvertimeRule::fallback);
    Ok(CachedOvertimeDto {
        candidates: overtime::collect_candidates(&days, None, st.now_ms, &rule, &Default::default()),
        rule,
        template_name: preview.as_ref().and_then(|p| p.template_name.clone()),
        records: preview.map(|p| p.records).unwrap_or_default(),
        rest_days: snapshots.iter().filter(|s| s.schedule == Schedule::Rest).map(|s| s.day.clone()).collect(),
        work_days: snapshots.iter().filter(|s| matches!(s.schedule, Schedule::Work(_))).map(|s| s.day.clone()).collect(),
    })
}

#[tauri::command]
async fn overtime_cached_context(
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    month: String,
    process_code: Option<String>,
) -> Result<CachedOvertimeDto, String> {
    let (first, last, _, _) = month_bounds(&month)?;
    let (database, process, snapshots, now_ms) = {
        let st = ctx.state.lock().await;
        if !st.account().is_some_and(|a| a.id == account_id) {
            return Err("账号已更换".into());
        }
        let process = process_code.or_else(|| st.selected_overtime_process_code(&account_id));
        (st.database.clone(), process, st.statistics_cache(&first, &last), st.now_ms)
    };
    let preview = if let Some(db) = database {
        let acc = account_id.clone();
        let m = month.clone();
        tokio::task::spawn_blocking(move || db.overtime_preview(&acc, &m, process.as_deref()).ok())
            .await
            .ok()
            .flatten()
    } else {
        None
    };
    let today = clock::day(now_ms);
    let days: Vec<_> = snapshots.iter().map(|s| StatisticsDay::from_history(s, &today, true)).collect();
    let rule = preview.as_ref().map(|p| p.rule.clone()).unwrap_or_else(OvertimeRule::fallback);
    Ok(CachedOvertimeDto {
        candidates: overtime::collect_candidates(&days, None, now_ms, &rule, &Default::default()),
        rule,
        template_name: preview.as_ref().and_then(|p| p.template_name.clone()),
        records: preview.map(|p| p.records).unwrap_or_default(),
        rest_days: snapshots.iter().filter(|s| s.schedule == Schedule::Rest).map(|s| s.day.clone()).collect(),
        work_days: snapshots.iter().filter(|s| matches!(s.schedule, Schedule::Work(_))).map(|s| s.day.clone()).collect(),
    })
}

#[tauri::command]
async fn overtime_load_context(
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    month: String,
    process_code: Option<String>,
) -> Result<OvertimeContextDto, String> {
    let (first_day, last_day, first_ms, last_ms) = month_bounds(&month)?;
    let (account, account_generation, stats_cache_rev, ot_cache_rev, cached, live_snapshot, now_ms, persisted_code, database) = {
        let st = ctx.state.lock().await;
        let account = st
            .account()
            .filter(|a| a.id == account_id)
            .cloned()
            .ok_or("账号已更换")?;
        (
            account,
            st.generation,
            st.cache_revision(),
            st.overtime_cache_revision(),
            st.statistics_cache(&first_day, &last_day),
            st.snapshot.clone(),
            st.now_ms,
            st.selected_overtime_process_code(&account_id),
            st.database.clone(),
        )
    };
    let generation = {
        let mut s = ctx.overtime_session()?;
        s.invalidate();
        s.context = None;
        s.schema = None;
        s.rule = None;
        s.drafts = overtime::DraftGate::default();
        s.generation += 1;
        s.generation
    };
    let today = clock::day(now_ms);
    let end_ms = clock::date_on_day("00:00", &today)
        .map(|t| t.min(last_ms))
        .unwrap_or(last_ms);

    let cli = ctx.cli();
    let service = OvertimeService::shared(cli.clone(), &ctx.overtime_ledger);
    let mut attendance_errors = Vec::new();
    let (mut rule, dept_id, templates_res) = tokio::join!(
        service.fetch_rule(&account),
        service.fetch_dept_id(&account),
        service.discover_templates(&account)
    );

    let mut stats_by_day: std::collections::BTreeMap<String, StatisticsDay> =
        std::collections::BTreeMap::new();
    let mut cursor = first_ms;
    while cursor <= end_ms {
        let chunk_start = clock::day(cursor);
        let chunk_end_ms = (cursor + 6 * 86_400_000).min(end_ms);
        let chunk_end = clock::day(chunk_end_ms);
        let requested_at = clock::now_ms();
        let week = cli.punch_history(&account, &chunk_start, &chunk_end).await.and_then(|data| {
            crate::core::response::statistics_week(&data, &account, cursor, chunk_end_ms, &today, &cached, requested_at)
        });
        match week {
            Err(err) => attendance_errors.push(format!("{chunk_start} – {chunk_end}：{err}")),
            Ok(snapshots) => {
                let mut st = ctx.state.lock().await;
                if st.generation != account_generation { return Err("账号已更换".into()); }
                if st.cache_revision() == stats_cache_rev {
                    for row in st.store_statistics(snapshots) {
                        stats_by_day.insert(row.day.clone(), row);
                    }
                } else {
                    for snap in &snapshots {
                        let row = StatisticsDay::from_history(snap, &today, false);
                        stats_by_day.insert(row.day.clone(), row);
                    }
                }
            }
        }
        cursor += 7 * 86_400_000;
    }

    // A failed week keeps its cached rows. Successful weeks replace the whole range.
    let mut cached_days = Vec::new();
    for snapshot in &cached {
        stats_by_day.entry(snapshot.day.clone()).or_insert_with(|| {
            cached_days.push(snapshot.day.clone());
            StatisticsDay::from_history(snapshot, &today, true)
        });
    }
    let discovery_failed = templates_res.is_err();
    let mut load_error = (!ctx.overtime_ledger.available()).then(|| "无法读取防重记录，已暂停提交。请检查本地数据后重启。".to_string());
    let templates = match templates_res {
        Ok(list) => {
            if list.is_empty() {
                load_error = Some("未发现可用的加班审批模板，请确认钉钉 OA 权限或模板名称。".into());
            }
            list
        }
        Err(err) => {
            load_error = Some(err.to_string());
            Vec::new()
        }
    };

    let selected_template = process_code
        .clone()
        .or_else(|| persisted_code.clone())
        .as_deref()
        .and_then(|code| templates.iter().find(|t| t.process_code == code))
        .or_else(|| {
            if process_code.is_none() {
                templates.first()
            } else {
                None
            }
        })
        .cloned();
    let selected_process_code = selected_template.as_ref().map(|t| t.process_code.clone());

    let (schema, history) = if let Some(ref tpl) = selected_template {
        let month_start_iso = format!("{first_day}T00:00:00+08:00");
        let month_end_iso = format!("{last_day}T23:59:59+08:00");
        let (schema_res, applied) = tokio::join!(
            service.fetch_form_schema(&account, tpl),
            service.fetch_applied_records(&account, &tpl.process_code, &month_start_iso, &month_end_iso)
        );
        let schema = match schema_res {
            Ok(s) => Some(s),
            Err(err) => {
                if load_error.is_none() {
                    load_error = Some(err.to_string());
                }
                None
            }
        };
        (schema, applied)
    } else {
        (None, OvertimeHistory::default())
    };

    let preview = if discovery_failed || (selected_template.is_some() && !history.complete()) {
        let code = selected_process_code.as_ref().or(process_code.as_ref()).or(persisted_code.as_ref());
        database.as_ref().and_then(|db| db.overtime_preview(&account_id, &month, code.map(String::as_str)).ok())
    } else {
        None
    };
    if discovery_failed && rule.source == overtime::OvertimeRuleSource::Default {
        if let Some(saved) = &preview { rule = saved.rule.clone(); }
    }
    let cached_template_name = preview.as_ref().and_then(|p| p.template_name.clone());
    let cached_records = preview.map(|p| p.records).unwrap_or_default();

    // Use the same schedule snapshot for candidate generation, display and native validation.
    let work_days = cached.iter().filter(|s| matches!(s.schedule,Schedule::Work(_)))
        .map(|s|s.day.clone()).collect();
    let rest_days: Vec<_> = cached.iter().filter(|s| s.schedule == Schedule::Rest)
        .map(|s| s.day.clone()).collect();
    let days_vec: Vec<StatisticsDay> = stats_by_day.into_values().collect();
    let today_snap = if today.starts_with(&month) {
        live_snapshot.as_ref().filter(|_| attendance_errors.is_empty())
    } else {
        None
    };
    // Never hold the session lock over an await. Edits revoke the preview synchronously.
    let should_save_preview = {
        let mut settings = ctx.state.lock().await;
        if settings.generation != account_generation { return Err("账号已更换".into()); }
        let mut session = ctx.overtime_session()?;
        if session.generation != generation {
            return Err("加载已过期".into());
        }
        if let Some(code) = selected_process_code.as_ref() {
            if process_code.is_some() {
                settings.set_selected_overtime_process_code(&account_id, Some(code.clone()));
            }
            session.schema = schema.clone().filter(|s| s.process_code == *code);
            session.rule = Some(rule.clone());
            session.rest_days = rest_days.clone();
            session.context = Some(overtime::SubmissionContext {
                account_id: account_id.clone(),
                corp_id: account_id.split(':').next().unwrap_or_default().into(),
                dept_id: dept_id.clone(),
                month: month.clone(),
                generation,
                history: history.clone(),
            });
        }
        settings.overtime_cache_revision() == ot_cache_rev
    };
    if should_save_preview {
        if let Some(db) = database {
            let acc = account_id.clone();
            let rule_clone = rule.clone();
            let tpl_clone = selected_template.clone();
            let _ = tokio::task::spawn_blocking(move || {
                db.save_overtime_preview(&acc, &rule_clone, tpl_clone.as_ref())
            })
            .await;
        }
    }
    let applied_by_day = history
        .records
        .iter()
        .rev()
        .map(|r| (r.day.clone(), r.clone()))
        .collect();
    let candidates = overtime::collect_candidates(&days_vec, today_snap, now_ms, &rule, &applied_by_day);

    Ok(OvertimeContextDto {
        attendance_days: days_vec,
        cached_days,
        cached_records,
        cached_template_name,
        work_days,
        rest_days,
        ledger_available: ctx.overtime_ledger.available(),
        rule,
        dept_id,
        templates,
        selected_process_code,
        schema,
        candidates,
        generation,
        history,
        attendance_errors,
        load_error,
    })
}

#[tauri::command]
async fn approvals_list(
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    category: ApprovalCategory,
    page: u32,
    limit: u32,
    query: Option<String>,
    status: Option<String>,
    unread_only: bool,
) -> Result<ApprovalPage, String> {
    let account = ctx
        .state
        .lock()
        .await
        .account()
        .filter(|a| a.id == account_id)
        .cloned()
        .ok_or("账号已更换")?;
    let service = ApprovalService::new(ctx.cli());
    service
        .list(
            &account,
            &ApprovalListQuery {
                category,
                page,
                limit,
                query,
                status,
                unread_only,
            },
        )
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn approval_detail(
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    instance_id: String,
) -> Result<ApprovalDetail, String> {
    let trimmed = instance_id.trim();
    if trimmed.is_empty() {
        return Err("审批实例编号不能为空".into());
    }
    let account = ctx
        .state
        .lock()
        .await
        .account()
        .filter(|a| a.id == account_id)
        .cloned()
        .ok_or("账号已更换")?;
    ApprovalService::new(ctx.cli())
        .detail(&account, trimmed)
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn local_overtime_records(
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    month: String,
) -> Result<Vec<overtime::AppliedOvertimeRecord>, String> {
    month_bounds(&month)?;
    let db = {
        let st = ctx.state.lock().await;
        if !st.account().is_some_and(|a| a.id == account_id) {
            return Err("账号已更换".into());
        }
        st.database.clone().ok_or("无法使用本地数据库")?
    };
    tokio::task::spawn_blocking(move || {
        db.applications(&account_id, &month).map_err(|_| "无法读取本地加班记录".to_string())
    })
    .await
    .map_err(|_| "无法读取本地加班记录".to_string())?
}

#[tauri::command]
async fn overtime_history(
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    process_code: String,
    generation: u64,
    month: String,
    verify: bool,
) -> Result<OvertimeHistory, String> {
    let account = ctx
        .state
        .lock()
        .await
        .account()
        .filter(|a| a.id == account_id)
        .cloned()
        .ok_or("账号已更换")?;
    let (first, last, _, _) = month_bounds(&month)?;
    let rev = {
        let mut s = ctx.overtime_session()?;
        if s.generation != generation || !s.schema.as_ref().is_some_and(|v| v.process_code == process_code) {
            return Err("模板已切换".into());
        }
        s.invalidate()
    };
    let history = OvertimeService::shared(ctx.cli(), &ctx.overtime_ledger)
        .history(
            &account,
            &process_code,
            &format!("{first}T00:00:00+08:00"),
            &format!("{last}T23:59:59+08:00"),
            verify,
        )
        .await;
    let mut s = ctx.overtime_session()?;
    if s.revision != rev {
        return Err("核验已过期".into());
    }
    let context = s.context.as_mut().ok_or("上下文已过期")?;
    context.month = month;
    context.history = history.clone();
    Ok(history)
}

#[tauri::command]
fn overtime_draft_changed(
    ctx: State<'_, Arc<RuntimeContext>>,
    generation: u64,
    draft_version: u64,
) -> Result<(), String> {
    let mut s = ctx.overtime_session()?;
    if s.generation != generation {
        return Err("上下文已过期".into());
    }
    // Edits invalidate a preview immediately without cancelling an in-flight history query.
    s.drafts.edited(draft_version);
    Ok(())
}

#[tauri::command]
async fn overtime_forecast(
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    process_code: String,
    dept_id: String,
    draft: OvertimeDraft,
    schema: OvertimeFormSchema,
    generation: u64,
    draft_version: u64,
) -> Result<OvertimeForecast, String> {
    let account = {
        let st = ctx.state.lock().await;
        st.account()
            .filter(|a| a.id == account_id)
            .cloned()
            .ok_or("账号已更换")?
    };
    let rev = {
        let mut s = ctx.overtime_session()?;
        let c = s.context.as_ref().ok_or("上下文已过期")?;
        if c.generation != generation
            || c.account_id != account_id
            || c.dept_id != dept_id
            || dept_id.is_empty()
            || dept_id == "-1"
            || !draft.day.starts_with(&c.month)
            || s.schema.as_ref() != Some(&schema)
            || schema.process_code != process_code
        {
            return Err("请重新加载模板及部门".into());
        }
        s.drafts.check_version(draft_version)?;
        if let Some(cached) = s.drafts.cached_preview(c, &schema, &draft)? {
            let context = c.clone();
            s.invalidate();
            s.drafts.finish_preview(draft_version, &context, &schema, &draft, &cached)?;
            return Ok(cached);
        }
        s.invalidate()
    };
    let forecast = OvertimeService::shared(ctx.cli(), &ctx.overtime_ledger)
        .forecast_process(&account, &process_code, &dept_id, &draft, &schema)
        .await?;
    let mut s = ctx.overtime_session()?;
    if s.revision != rev {
        return Err("预演已过期".into());
    }
    let context = s.context.as_ref().ok_or("上下文已过期")?.clone();
    s.drafts.finish_preview(draft_version, &context, &schema, &draft, &forecast)?;
    Ok(forecast)
}

#[tauri::command]
async fn overtime_submit_confirmed(
    ctx: State<'_, Arc<RuntimeContext>>,
    account_id: String,
    process_code: String,
    dept_id: String,
    confirmation: OvertimeSubmissionConfirmation,
    warnings_acknowledged: bool,
    draft_version: u64,
) -> Result<SubmitOutcome, String> {
    let _submit_guard =
        overtime::SubmitLockGuard::try_acquire(&ctx.overtime_submitting).map_err(|e| e.to_string())?;
    let account = {
        let st = ctx.state.lock().await;
        st.account()
            .filter(|a| a.id == account_id)
            .cloned()
            .ok_or("账号已更换")?
    };
    {
        let mut s = ctx.overtime_session()?;
        if s.context.as_ref() != Some(&confirmation.context)
            || s.schema.as_ref() != Some(&confirmation.schema)
            || confirmation.context.account_id != account_id
            || confirmation.context.dept_id != dept_id
            || confirmation.schema.process_code != process_code
        {
            return Err("上下文已变更，请重新预演".into());
        }
        s.drafts.validate_submit(draft_version, &confirmation)?;
        let rules = s.rule.as_ref().ok_or("规则未加载")?;
        let rule = if confirmation
            .draft
            .select_values
            .iter()
            .any(|(k, v)| k.contains("假日") && v == "是")
        {
            &rules.holiday
        } else if s.rest_days.contains(&confirmation.day) {
            &rules.rest_day
        } else {
            &rules.work_day
        };
        let (a, b) = confirmation.draft.parsed_interval().ok_or("时间无效")?;
        let duration = overtime::calculate_duration(a, b, rule);
        if !duration.meets_threshold || duration.rounded_hours <= 0.0 {
            return Err("不足起算门槛或折算时长为零".into());
        }
        s.invalidate();
    }
    let service = OvertimeService::shared(ctx.cli(), &ctx.overtime_ledger);
    service
        .submit_confirmed(
            &account,
            &process_code,
            &dept_id,
            &confirmation,
            warnings_acknowledged,
        )
        .await
}

#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct UpdateRuntimeInfo {
    arch: &'static str,
    bundled_dws: Option<bool>,
    edition: Option<&'static str>,
    updater_configured: bool,
}

#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct UpdateProgressEvent {
    phase: &'static str,
    downloaded_bytes: u64,
    total_bytes: Option<u64>,
}

#[tauri::command]
fn update_runtime_info(ctx: State<'_, Arc<RuntimeContext>>) -> UpdateRuntimeInfo {
    let updater_configured = !option_env!("DINGTICK_UPDATER_PUBLIC_KEY")
        .unwrap_or("")
        .trim()
        .is_empty();
    let bundled_dws = ctx
        .resource_dir
        .as_ref()
        .map(|resources| resources.join("dws.exe").is_file());
    let edition = if cfg!(all(windows, target_arch = "x86_64")) && updater_configured {
        bundled_dws.map(|bundled| if bundled { "with-dws" } else { "without-dws" })
    } else {
        None
    };
    UpdateRuntimeInfo {
        arch: std::env::consts::ARCH,
        bundled_dws,
        edition,
        updater_configured,
    }
}

#[tauri::command]
fn update_edition(ctx: State<'_, Arc<RuntimeContext>>) -> Option<&'static str> {
    if !cfg!(all(windows, target_arch = "x86_64"))
        || option_env!("DINGTICK_UPDATER_PUBLIC_KEY").unwrap_or("").trim().is_empty()
    {
        return None;
    }
    let resources = ctx.resource_dir.as_ref()?;
    Some(if resources.join("dws.exe").is_file() { "with-dws" } else { "without-dws" })
}

#[tauri::command]
async fn install_update(
    window: tauri::WebviewWindow,
    ctx: State<'_, Arc<RuntimeContext>>,
    version: String,
) -> Result<(), String> {
    if window.label() != "statistics" || version.split('.').count() != 3
        || !version.split('.').all(|part| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit()))
    {
        return Err("更新请求无效。".into());
    }
    let edition = update_edition(ctx.clone()).ok_or("当前安装包仅支持手动更新。")?;
    // Installation exits the process. Exclude simultaneous submissions and window closure.
    let _guard = overtime::SubmitLockGuard::try_acquire(&ctx.overtime_submitting)
        .map_err(|_| "正在提交加班申请或安装更新，请稍后重试。")?;
    let emit_progress = |phase: &'static str, downloaded_bytes: u64, total_bytes: Option<u64>| {
        let _ = window.emit(
            "updater://progress",
            UpdateProgressEvent {
                phase,
                downloaded_bytes,
                total_bytes,
            },
        );
    };
    emit_progress("checking", 0, None);
    let root = format!("https://github.com/whrun2021/DingTick/releases/download/v{version}");
    let manifest = format!("{root}/windows-x64-{edition}.json");
    let updater = window.app_handle().updater_builder()
        .endpoints(vec![manifest.parse().map_err(|_| "更新地址无效。")?])
        .map_err(|_| "更新配置无效。")?
        .timeout(std::time::Duration::from_secs(20))
        .restart_after_install(true)
        .build()
        .map_err(|_| "无法初始化在线更新。")?;
    let mut update = updater.check().await.map_err(|_| "无法获取更新清单，请重试或手动下载。")?
        .ok_or("没有可安装的新版本。")?;
    let expected = format!("{root}/DingTick-v{version}-windows-x64-{edition}-setup.exe");
    if update.version != version || update.download_url.as_str() != expected {
        return Err("更新清单与安装包不匹配。".into());
    }
    update.timeout = Some(std::time::Duration::from_secs(300));
    emit_progress("downloading", 0, None);
    let downloaded = std::sync::atomic::AtomicU64::new(0);
    let total_seen = std::sync::atomic::AtomicU64::new(0);
    let mut last_emit = std::time::Instant::now();
    let package = update.download(
        |chunk_length, content_length| {
            let bytes = downloaded.fetch_add(chunk_length as u64, Ordering::Relaxed)
                .saturating_add(chunk_length as u64);
            if let Some(total) = content_length {
                total_seen.store(total, Ordering::Relaxed);
            }
            let done = content_length.is_some_and(|total| bytes >= total);
            if done || last_emit.elapsed() >= std::time::Duration::from_millis(80) {
                emit_progress("downloading", bytes, content_length);
                last_emit = std::time::Instant::now();
            }
        },
        || {
            let bytes = downloaded.load(Ordering::Relaxed);
            let total = total_seen.load(Ordering::Relaxed);
            emit_progress("verifying", bytes, (total > 0).then_some(total));
        },
    ).await
        .map_err(|_| "下载或签名校验失败，请重试或手动下载。")?;
    let package_len = package.len() as u64;
    emit_progress("installing", package_len, Some(package_len));
    ctx.flush_pending_pill_pos(true).await;
    update.install(package).map_err(|_| "无法启动安装程序，请手动下载。".into())
}

#[tauri::command]
async fn open_external_url(url: String) -> Result<(), String> {
    let validated = overtime::validate_external_url(&url)?;
    tauri::async_runtime::spawn_blocking(move || crate::platform::open_external_url(&validated))
        .await
        .map_err(|e| format!("打开外部链接任务异常：{e}"))?
}

#[tauri::command]
async fn open_statistics(app: AppHandle, page: Option<String>) -> Result<(), String> {
    // WebView2 creation must happen outside the synchronous tray event callback.
    static OPEN: Mutex<()> = Mutex::const_new(());
    let _guard = OPEN.lock().await;
    let target_page = page.as_deref().filter(|p| matches!(*p, "statistics" | "settings"));
    let (window, created) = match app.get_webview_window("statistics") {
        Some(window) => (window, false),
        None => {
            let url = match target_page {
                Some(p) => format!("statistics.html#{p}"),
                None => "statistics.html".to_string(),
            };
            let window = tauri::WebviewWindowBuilder::new(
                &app, "statistics", tauri::WebviewUrl::App(url.into()),
            )
            .title("叮刻 · 工作台")
            .inner_size(1296.0, 780.0)
            .min_inner_size(1136.0, 680.0)
            .theme(Some(tauri::Theme::Dark))
            .background_color(tauri::window::Color(15, 18, 25, 255))
            .center()
            .build()
            .map_err(|e| e.to_string())?;
            let submitting = app.state::<Arc<RuntimeContext>>().overtime_submitting.clone();
            window.on_window_event(move |event| {
                if let WindowEvent::CloseRequested { api, .. } = event {
                    if submitting.load(Ordering::Acquire) {
                        api.prevent_close();
                    }
                }
            });
            (window, true)
        }
    };
    if !created {
        if let Some(p) = target_page {
            let _ = window.emit("workbench://navigate", p);
        }
    }
    if window.is_minimized().map_err(|e| e.to_string())? {
        window.unminimize().map_err(|e| e.to_string())?;
    }
    window.show().map_err(|e| e.to_string())?;
    window.set_focus().map_err(|e| e.to_string())?;
    if let Some(panel) = app.get_webview_window("main") {
        let _ = panel.hide();
    }
    Ok(())
}

#[tauri::command]
async fn toggle_panel(app: AppHandle) -> Result<(), String> {
    toggle_window_visibility(&app, "main");
    Ok(())
}

#[tauri::command]
async fn toggle_pill(
    app: AppHandle,
    ctx: State<'_, Arc<RuntimeContext>>,
) -> Result<AppStateDto, String> {
    let mut st = ctx.state.lock().await;
    let next = !st.pill_visible();
    st.set_pill_visible(next);
    if let Some(win) = app.get_webview_window("pill") {
        if next {
            let _ = win.show();
        } else {
            let _ = win.hide();
        }
    }
    let dto = st.to_dto();
    emit_state(&app, &dto);
    Ok(dto)
}

#[tauri::command]
async fn quit_app(app: AppHandle, ctx: State<'_, Arc<RuntimeContext>>) -> Result<(), String> {
    if ctx.overtime_submitting.load(Ordering::Acquire) {
        return Err("正在提交加班申请或安装更新，请稍后再试。".to_string());
    }
    ctx.flush_pending_pill_pos(true).await;
    ctx.platform.shutdown();
    app.exit(0);
    Ok(())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let mut builder = tauri::Builder::default()
        .plugin(tauri_plugin_updater::Builder::new()
            .pubkey(option_env!("DINGTICK_UPDATER_PUBLIC_KEY").unwrap_or("").trim())
            .build())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_autostart::init(
            MacosLauncher::LaunchAgent,
            Some(vec!["--minimized"]),
        ));

    #[cfg(desktop)]
    {
        builder = builder.plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            show_window(app, "main");
        }));
    }

    builder
        .setup(|app| {
            let handle = app.handle().clone();
            let resource_dir = app.path().resource_dir().ok().map(|p| p.join("resources"));
            let store_path = app
                .path()
                .app_local_data_dir()
                .ok()
                .map(|p| p.join("state.json"));
            let autostart_enabled = app.autolaunch().is_enabled().unwrap_or(false);

            let legacy_ledger = store_path.as_ref().map(|p| p.with_file_name("overtime-reservations.json"));
            let mut initial_state = AppState::load(store_path, autostart_enabled);
            let overtime_ledger = crate::dingtalk::overtime::SubmissionLedger::open_with_database(
                legacy_ledger, initial_state.database.clone(),
            );
            if initial_state.account().is_none()
                && !DingTalkClient::new(resource_dir.clone()).has_executable()
            {
                initial_state.issue = Some(DingTalkError::MissingCLI);
            }
            let pill_visible = initial_state.pill_visible();
            let saved_pill_pos = initial_state.pill_position();
            if let Some(pill_win) = app.get_webview_window("pill") {
                let (monitors, primary_idx) = collect_monitor_rects(&pill_win);
                let pill_size = pill_win
                    .outer_size()
                    .map(|s| (s.width as i32, s.height as i32))
                    .unwrap_or((156, 38));
                if let Some(pos) =
                    resolve_pill_position(saved_pill_pos, pill_size, &monitors, primary_idx)
                {
                    let _ = pill_win.set_position(PhysicalPosition::new(pos.x, pos.y));
                }
                if pill_visible {
                    let _ = pill_win.show();
                } else {
                    let _ = pill_win.hide();
                }
            }

            let (sys_tx, mut sys_rx) = tokio::sync::mpsc::unbounded_channel::<SystemEvent>();
            let platform = PlatformBridge::new(move |event| {
                let _ = sys_tx.send(event);
            });

            let ctx = Arc::new(RuntimeContext {
                state: Mutex::new(initial_state),
                resource_dir,
                platform,
                pending_pill_pos: std::sync::Mutex::new(None),
                last_panel_blur_ms: AtomicI64::new(0),
                overtime_submitting: Arc::new(AtomicBool::new(false)),
                overtime_ledger,
                overtime_session: Default::default(),
            });
            app.manage(ctx.clone());

            if let Some(pill_win) = app.get_webview_window("pill") {
                let ctx_pill = ctx.clone();
                pill_win.on_window_event(move |event| {
                    if let WindowEvent::Moved(pos) = event {
                        if let Ok(mut guard) = ctx_pill.pending_pill_pos.lock() {
                            *guard = Some((
                                WindowPosition { x: pos.x, y: pos.y },
                                clock::now_ms(),
                            ));
                        }
                    }
                });
            }

            if let Some(main_win) = app.get_webview_window("main") {
                let main_handle = main_win.clone();
                let ctx_main = ctx.clone();
                main_win.on_window_event(move |event| match event {
                    WindowEvent::Focused(false) => {
                        if main_handle.is_visible().unwrap_or(false) {
                            ctx_main
                                .last_panel_blur_ms
                                .store(clock::now_ms(), Ordering::Release);
                            let _ = main_handle.hide();
                        }
                    }
                    WindowEvent::CloseRequested { api, .. } => {
                        api.prevent_close();
                        let _ = main_handle.hide();
                    }
                    _ => {}
                });
            }

            // Build system tray icon and menu
            let item_panel = MenuItemBuilder::with_id("toggle_panel", "显示/隐藏考勤面板").build(app)?;
            let item_statistics = MenuItemBuilder::with_id("statistics", "工作台").build(app)?;
            let item_pill = MenuItemBuilder::with_id("toggle_pill", "显示/隐藏悬浮胶囊").build(app)?;
            let item_refresh = MenuItemBuilder::with_id("refresh", "立即刷新考勤").build(app)?;
            let item_quit = MenuItemBuilder::with_id("quit", "退出叮刻").build(app)?;
            let tray_menu = MenuBuilder::new(app)
                .items(&[&item_panel, &item_statistics, &item_pill, &item_refresh, &item_quit])
                .build()?;

            let ctx_menu = ctx.clone();
            let mut tray_builder = TrayIconBuilder::new()
                .menu(&tray_menu)
                .tooltip("叮刻 · 考勤计时")
                .on_menu_event(move |app, event| {
                    let id = event.id().as_ref();
                    match id {
                        "toggle_panel" => toggle_window_visibility(app, "main"),
                        "statistics" => {
                            let handle = app.clone();
                            tauri::async_runtime::spawn(async move {
                                if open_statistics(handle.clone(), None).await.is_err() {
                                    show_window(&handle, "main");
                                }
                            });
                        }
                        "toggle_pill" => {
                            let app_clone = app.clone();
                            let ctx_clone = ctx_menu.clone();
                            tauri::async_runtime::spawn(async move {
                                let mut st = ctx_clone.state.lock().await;
                                let next = !st.pill_visible();
                                st.set_pill_visible(next);
                                if let Some(win) = app_clone.get_webview_window("pill") {
                                    if next {
                                        let _ = win.show();
                                    } else {
                                        let _ = win.hide();
                                    }
                                }
                                emit_state(&app_clone, &st.to_dto());
                            });
                        }
                        "refresh" => {
                            let app_clone = app.clone();
                            let ctx_clone = ctx_menu.clone();
                            tauri::async_runtime::spawn(async move {
                                let _ = perform_refresh(&app_clone, &ctx_clone, true, false).await;
                            });
                        }
                        "quit" => {
                            let app_clone = app.clone();
                            let ctx_clone = ctx_menu.clone();
                            tauri::async_runtime::spawn(async move {
                                if ctx_clone.overtime_submitting.load(Ordering::Acquire) {
                                    return;
                                }
                                ctx_clone.flush_pending_pill_pos(true).await;
                                ctx_clone.platform.shutdown();
                                app_clone.exit(0);
                            });
                        }
                        _ => {}
                    }
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        toggle_window_visibility(tray.app_handle(), "main");
                    }
                });

            if let Some(icon) = app.default_window_icon().cloned() {
                tray_builder = tray_builder.icon(icon);
            }
            let _ = tray_builder.build(app)?;

            // Wake / unlock / lock / sleep event listener
            let app_wake = handle.clone();
            let ctx_wake = ctx.clone();
            tauri::async_runtime::spawn(async move {
                while let Some(event) = sys_rx.recv().await {
                    match event {
                        SystemEvent::LockOrSleep => {
                            let dto = {
                                let mut st = ctx_wake.state.lock().await;
                                st.clear_start_alert();
                                let overlay = st.current_overlay();
                                ctx_wake.platform.update_overlay(overlay.as_ref());
                                st.to_dto()
                            };
                            emit_state(&app_wake, &dto);
                        }
                        SystemEvent::WakeOrUnlock => {
                            {
                                let mut st = ctx_wake.state.lock().await;
                                let _ = st.update_clock(clock::now_ms());
                                st.request_start_check();
                                let overlay = st.current_overlay();
                                ctx_wake.platform.update_overlay(overlay.as_ref());
                                emit_state(&app_wake, &st.to_dto());
                            }
                            queue_refresh(&app_wake, &ctx_wake, false);
                        }
                    }
                }
            });

            // Initial refresh & 1-second timer loop
            let app_loop = handle.clone();
            let ctx_loop = ctx.clone();
            tauri::async_runtime::spawn(async move {
                {
                    let mut st = ctx_loop.state.lock().await;
                    let _ = st.update_clock(clock::now_ms());
                    st.request_start_check();
                }
                queue_refresh(&app_loop, &ctx_loop, false);
                let mut ticker = tokio::time::interval(std::time::Duration::from_secs(1));
                ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
                ticker.tick().await; // initial refresh already queued
                loop {
                    ticker.tick().await;
                    ctx_loop.flush_pending_pill_pos(false).await;
                    let (crossed, need_full_refresh, need_punches_refresh, overlay_opt, dto) = {
                        let mut st = ctx_loop.state.lock().await;
                        let now_ms = clock::now_ms();
                        let crossed = st.update_clock(now_ms);
                        send_due_notifications(&app_loop, &mut st);

                        let can_check = st.account().is_some()
                            && !st.connecting
                            && !st.needs_reconnect()
                            && st.issue != Some(DingTalkError::MissingCLI)
                            && st.punch_issue != Some(DingTalkError::MissingCLI);

                        let can_poll = can_check && !st.syncing;
                        let lead_minutes = st.start_reminder_lead_minutes();
                        // A retry already in flight must not delay an offline window entry.
                        let need_window_entry = can_check
                            && (!st.syncing || st.can_remind_offline())
                            && !st.system_inactive
                            && st.start_check.should_request_window_entry_check(
                                st.snapshot.as_ref(),
                                now_ms,
                                lead_minutes,
                            );
                        if need_window_entry {
                            st.start_check.request_window_entry_check(lead_minutes);
                        }
                        let need_quick_retry =
                            can_poll && st.start_check.needs_quick_retry(now_ms);
                        let need_interval_refresh = can_poll
                            && st
                                .retry_interval_secs()
                                .map(|secs| {
                                    now_ms - st.last_attempt_ms.unwrap_or(0) >= secs * 1000
                                })
                                .unwrap_or(false);
                        let need_full = (need_window_entry && can_poll)
                            || need_quick_retry || need_interval_refresh;

                        let overlay_opt = st.current_overlay();
                        let punch_interval_ms = st.retry_delay_secs().unwrap_or(0).max(15) * 1000;
                        let need_punches = can_poll
                            && !need_full
                            && overlay_opt.is_some()
                            && (now_ms - st.last_punch_attempt_ms.unwrap_or(0) >= punch_interval_ms);

                        (crossed, need_full, need_punches, overlay_opt, st.to_dto())
                    };

                    ctx_loop.platform.update_overlay(overlay_opt.as_ref());
                    emit_state(&app_loop, &dto);

                    if crossed || need_full_refresh {
                        queue_refresh(&app_loop, &ctx_loop, false);
                    } else if need_punches_refresh {
                        queue_refresh(&app_loop, &ctx_loop, true);
                    }
                }
            });

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_state,
            refresh_attendance,
            discover_accounts,
            bind_account,
            hide_accounts,
            attendance_statistics,
            set_skin,
            set_week_start_day,
            get_cache_summary,
            clear_statistics_cache,
            clear_overtime_cache,
            set_start_reminder_lead_minutes,
            confirm_manual_end,
            clear_manual_end,
            preview_overlay,
            dismiss_overlay,
            set_autostart,
            open_statistics,
            update_runtime_info,
            update_edition,
            install_update,
            overtime_load_context,
            overtime_cached_context,
            overtime_history,
            local_overtime_records,
            approvals_list,
            approval_detail,
            overtime_draft_changed,
            overtime_forecast,
            overtime_submit_confirmed,
            open_external_url,
            toggle_panel,
            toggle_pill,
            quit_app,
        ])
        .run(tauri::generate_context!())
        .expect("error while running DingTick Windows application");
}

#[cfg(test)]
mod cache_tests {
    use super::*;
    use crate::core::model::{Account, Punch, Snapshot};

    #[test]
    fn preview_restores_candidates_and_only_this_templates_active_records() {
        let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        let path = dir.join("state.json");
        let account = "org:me";
        let day = "2026-06-10";
        let time = |t| clock::date_on_day(t, day).unwrap();
        let mut st = AppState::load(Some(path.clone()), false);
        st.bind_account(Account::parse(account, None, None).unwrap());
        let db = st.database.as_ref().unwrap();
        let mut snapshot = Snapshot::new(account, day);
        snapshot.statistics_planned_end_ms = Some(time("18:00"));
        snapshot.punches.insert(Punch::Start, time("09:00"));
        snapshot.punches.insert(Punch::End, time("20:00"));
        db.save(&[snapshot], false).unwrap();
        let template = OvertimeTemplate {
            process_code: "work".into(), name: "工作日加班".into(),
            source: overtime::OvertimeTemplateSource::Attendance,
            submit_url: Some("https://example.org/never-cache".into()),
        };
        let mut rule = OvertimeRule::fallback();
        rule.source = overtime::OvertimeRuleSource::Enterprise;
        rule.work_day.start_time = 60;
        db.save_overtime_preview(account, &rule, Some(&template)).unwrap();
        db.save_overtime_preview(account, &OvertimeRule::fallback(), None).unwrap();
        let record = overtime::AppliedOvertimeRecord {
            start_ms: time("18:30"), end_ms: time("19:30"), day: day.into(),
            status: "RUNNING".into(), instance_id: "known".into(), title: None,
        };
        db.record_applications(account, "work", &[record.clone()], &Default::default()).unwrap();
        drop(st);
        let mut st = AppState::load(Some(path), false);
        st.update_clock(time("22:00"));
        let preview = cached_overtime(&st, account, "2026-06", None).unwrap();
        assert_eq!(preview.template_name.as_deref(), Some("工作日加班"));
        assert_eq!(preview.rule, rule);
        assert_eq!(preview.candidates.len(), 1);
        assert_eq!(preview.candidates[0].end_ms, time("20:00"));
        assert_eq!(preview.records, [record]);
        assert!(cached_overtime(&st, "other:me", "2026-06", None).is_err());
        assert!(cached_overtime(&st, account, "2026-05", None).unwrap().candidates.is_empty());
        let switched = cached_overtime(&st, account, "2026-06", Some("rest".into())).unwrap();
        assert!(switched.records.is_empty() && switched.template_name.is_none());
        st.database.as_ref().unwrap().record_applications(account, "work", &[], &["known".into()].into()).unwrap();
        assert!(cached_overtime(&st, account, "2026-06", None).unwrap().records.is_empty());
        let raw = std::fs::read(dir.join("records.sqlite3")).unwrap();
        assert!(!String::from_utf8_lossy(&raw).contains("never-cache"));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn clearing_caches_protects_today_future_other_accounts_and_ledger() {
        let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        let path = dir.join("state.json");
        let account = "org:me";
        let other = "org2:me";
        let past = "2026-06-09";
        let today = "2026-06-10";
        let future = "2026-06-11";
        let time = |d, t| clock::date_on_day(t, d).unwrap();

        let mut st = AppState::load(Some(path.clone()), false);
        st.update_clock(time(today, "10:00"));
        st.bind_account(Account::parse(account, None, None).unwrap());
        let db = st.database.as_ref().unwrap().clone();

        let mut today_snap = Snapshot::new(account, today);
        today_snap.manual_end_ms = Some(time(today, "19:30"));
        db.save(
            &[
                Snapshot::new(account, past),
                today_snap.clone(),
                Snapshot::new(account, future),
                Snapshot::new(other, past),
            ],
            false,
        )
        .unwrap();

        let mut rule = OvertimeRule::fallback();
        rule.source = overtime::OvertimeRuleSource::Enterprise;
        let template = OvertimeTemplate {
            process_code: "work".into(),
            name: "加班单".into(),
            source: overtime::OvertimeTemplateSource::Attendance,
            submit_url: None,
        };
        db.save_overtime_preview(account, &rule, Some(&template)).unwrap();
        db.save_overtime_preview(other, &rule, Some(&template)).unwrap();
        let rec = overtime::AppliedOvertimeRecord {
            start_ms: time(past, "18:30"),
            end_ms: time(past, "19:30"),
            day: past.into(),
            status: "RUNNING".into(),
            instance_id: "INST-1".into(),
            title: None,
        };
        db.record_applications(account, "work", &[rec.clone()], &Default::default()).unwrap();
        db.record_applications(other, "work", &[rec], &Default::default()).unwrap();
        db.save_submissions(
            &[records::Reservation {
                account: account.into(),
                process: "work".into(),
                start: time(today, "20:00"),
                end: time(today, "21:00"),
                initiated: time(today, "20:00"),
                instance: None,
            }],
            None,
        )
        .unwrap();

        assert_eq!(
            st.cache_summary(),
            Some(records::CacheSummary {
                statistics_days: 1,
                overtime_records: 1,
                has_overtime_preview: true,
            })
        );

        let removed_stats = st.clear_statistics_cache().unwrap();
        assert_eq!(removed_stats, 1);
        let remaining: Vec<String> = db
            .snapshots(account, past, future)
            .unwrap()
            .into_iter()
            .map(|s| s.day)
            .collect();
        assert_eq!(remaining, vec![today.to_string(), future.to_string()]);
        assert_eq!(db.snapshots(other, past, past).unwrap().len(), 1);

        let removed_ot = st.clear_overtime_cache().unwrap();
        assert_eq!(removed_ot, 2);
        assert_eq!(
            st.cache_summary(),
            Some(records::CacheSummary {
                statistics_days: 0,
                overtime_records: 0,
                has_overtime_preview: false,
            })
        );
        // Ledger must remain intact!
        let (_, ledger_rows) = db.submissions().unwrap().unwrap();
        assert_eq!(ledger_rows.len(), 1);
        assert_eq!(ledger_rows[0].account, account);
        // Other account cache must remain intact!
        assert_eq!(
            db.cache_summary(other, today).unwrap(),
            records::CacheSummary {
                statistics_days: 1,
                overtime_records: 1,
                has_overtime_preview: true,
            }
        );

        // WeekStartDay persists across reloads.
        st.set_week_start_day(crate::state::WeekStartDay::Sunday);
        drop(st);
        let reloaded = AppState::load(Some(path), false);
        assert_eq!(reloaded.week_start_day(), crate::state::WeekStartDay::Sunday);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn rebind_same_account_recovers_from_auth_expiry() {
        let dir = std::env::temp_dir().join(format!("dingtick-rebind-{}", uuid::Uuid::new_v4()));
        let path = dir.join("state.json");
        let mut st = AppState::load(Some(path), false);
        let acc = crate::core::model::Account::parse("corp:me", Some("测试"), Some("我")).unwrap();
        st.bind_account(acc.clone());
        let gen1 = st.generation;

        // Same account without auth expiry stays a no-op.
        st.bind_account_with_options(acc.clone(), false);
        assert_eq!(st.generation, gen1);

        // Same account after auth expiry must clear errors, bump generation, and re-arm check.
        st.issue = Some(DingTalkError::Authentication);
        st.punch_issue = Some(DingTalkError::Authentication);
        assert!(st.needs_reconnect());
        st.bind_account_with_options(acc, false);
        assert_eq!(st.generation, gen1 + 1);
        assert!(!st.needs_reconnect());
        assert_eq!(st.issue, None);
        assert_eq!(st.punch_issue, None);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn overtime_preview_treats_empty_process_code_as_saved_template() {
        let dir = std::env::temp_dir().join(format!("dingtick-ot-empty-{}", uuid::Uuid::new_v4()));
        let db = records::RecordsDatabase::new(dir.join("records.sqlite3"));
        let rule = OvertimeRule::fallback();
        let template = OvertimeTemplate {
            process_code: "work".into(),
            name: "工作日加班".into(),
            source: overtime::OvertimeTemplateSource::Attendance,
            submit_url: None,
        };
        let work_rec = overtime::AppliedOvertimeRecord {
            day: "2026-06-10".into(),
            start_ms: clock::date_on_day("18:00", "2026-06-10").unwrap(),
            end_ms: clock::date_on_day("20:00", "2026-06-10").unwrap(),
            instance_id: "w1".into(),
            status: "RUNNING".into(),
            title: None,
        };
        let rest_rec = overtime::AppliedOvertimeRecord {
            instance_id: "r1".into(),
            ..work_rec.clone()
        };
        db.save_overtime_preview("org:me", &rule, Some(&template)).unwrap();
        db.record_applications("org:me", "work", &[work_rec.clone()], &Default::default()).unwrap();
        db.record_applications("org:me", "rest", &[rest_rec], &Default::default()).unwrap();

        let preview = db.overtime_preview("org:me", "2026-06", Some("")).unwrap();
        assert_eq!(preview.template_name.as_deref(), Some("工作日加班"));
        assert_eq!(preview.records, vec![work_rec]);
        let _ = std::fs::remove_dir_all(dir);
    }
}
