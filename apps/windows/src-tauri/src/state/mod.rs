pub mod window_layout;

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;

use crate::core::clock;
use crate::core::dial::AttendanceDialState;
use crate::core::model::{
    clamp_start_reminder_lead_minutes, Account, AttendanceOverlay, DingTalkError, Punch, Schedule,
    Snapshot, StartCheckState, TargetSource, DEFAULT_START_REMINDER_LEAD_MINUTES,
};
use crate::core::skin::AppSkin;
use crate::core::timer::AttendanceTimer;
use window_layout::WindowPosition;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PersistedStore {
    account: Option<Account>,
    #[serde(default)]
    skin: AppSkin,
    #[serde(default)]
    days: Vec<Snapshot>,
    #[serde(default = "default_true")]
    pill_visible: bool,
    #[serde(default)]
    pill_position: Option<WindowPosition>,
    #[serde(default = "default_start_reminder_lead_minutes")]
    start_reminder_lead_minutes: i64,
    #[serde(default)]
    overtime_templates: BTreeMap<String, String>,
}

impl Default for PersistedStore {
    fn default() -> Self {
        Self {
            account: None,
            skin: AppSkin::default(),
            days: Vec::new(),
            pill_visible: true,
            pill_position: None,
            start_reminder_lead_minutes: DEFAULT_START_REMINDER_LEAD_MINUTES,
            overtime_templates: BTreeMap::new(),
        }
    }
}

fn default_true() -> bool {
    true
}

fn default_start_reminder_lead_minutes() -> i64 {
    DEFAULT_START_REMINDER_LEAD_MINUTES
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TimerDisplayDto {
    pub phase: &'static str,
    pub title: &'static str,
    pub time_text: Option<String>,
    pub accessibility_text: String,
    pub shows_end_basis: bool,
    pub seconds: Option<i64>,
    pub source: Option<TargetSource>,
    pub completed_punch_time: Option<String>,
    pub overtime_seconds: Option<i64>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DialBreakDto {
    pub start_epoch_ms: i64,
    pub end_epoch_ms: i64,
    pub label: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DialStateDto {
    pub shift_start_epoch_ms: i64,
    pub shift_end_epoch_ms: i64,
    pub planned_end_epoch_ms: i64,
    pub now_epoch_ms: i64,
    pub shift_start_label: String,
    pub planned_end_label: String,
    pub end_source: Option<TargetSource>,
    pub progress: Option<f64>,
    pub is_overtime: bool,
    pub is_completed: bool,
    pub breaks: Vec<DialBreakDto>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OverlayDto {
    pub kind: &'static str,
    pub can_dismiss: bool,
    pub countdown_seconds: Option<i64>,
    pub dismissible_punch: Option<&'static str>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PunchRecordDto {
    pub recorded_at_ms: Option<i64>,
    pub status_text: String,
    pub detail_text: Option<String>,
    pub is_recorded: bool,
    pub is_pending_verify: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountDto {
    pub id: String,
    pub user_id: String,
    pub organization: String,
    pub name: String,
    pub label: String,
}

impl From<&Account> for AccountDto {
    fn from(value: &Account) -> Self {
        Self {
            id: value.id.clone(),
            user_id: value.user_id.clone(),
            organization: value.organization.clone(),
            name: value.name.clone(),
            label: value.label(),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AppStateDto {
    pub today: String,
    pub header_date: String,
    pub skin: AppSkin,
    pub account: Option<AccountDto>,
    pub discovered_accounts: Option<Vec<AccountDto>>,
    pub connecting: bool,
    pub syncing: bool,
    pub connection_message: Option<String>,
    pub issue: Option<&'static str>,
    pub issue_message: Option<String>,
    pub punch_issue: Option<&'static str>,
    pub punch_issue_message: Option<String>,
    pub break_issue_message: Option<String>,
    pub needs_reconnect: bool,
    pub schedule_kind: &'static str,
    pub shift_window_label: String,
    pub break_summary: String,
    pub basis_text: Option<String>,
    pub can_set_manual_end: bool,
    pub manual_end_time_value: Option<String>,
    pub suggested_end_time: Option<String>,
    pub target_source: Option<TargetSource>,
    pub schedule_checked_label: Option<String>,
    pub punches_checked_label: Option<String>,
    pub revision: u64,
    pub schedule_verified: bool,
    pub punches_verified: bool,
    pub auto_retry: bool,
    pub start_punch: PunchRecordDto,
    pub end_punch: PunchRecordDto,
    pub timer: TimerDisplayDto,
    pub dial: Option<DialStateDto>,
    pub overlay: Option<OverlayDto>,
    pub autostart_enabled: bool,
    pub pill_visible: bool,
    pub start_reminder_lead_minutes: i64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ConfirmManualEndResult {
    pub accepted: bool,
    pub state: AppStateDto,
}

pub struct AppState {
    store_path: Option<PathBuf>,
    store: PersistedStore,
    pub snapshot: Option<Snapshot>,
    pub discovered_accounts: Option<Vec<Account>>,
    pub now_ms: i64,
    pub syncing: bool,
    pub connecting: bool,
    pub issue: Option<DingTalkError>,
    pub punch_issue: Option<DingTalkError>,
    pub break_issue: Option<DingTalkError>,
    pub connection_message: Option<String>,
    pub autostart_enabled: bool,
    pub last_attempt_ms: Option<i64>,
    pub last_punch_attempt_ms: Option<i64>,
    pub last_break_attempt_ms: Option<i64>,
    pub generation: u64,
    pub start_check: StartCheckState,
    pub sync_again: bool,
    pub sync_again_full: bool,
    pub recheck_queued: bool,
    pub break_request: u64,
    schedule_verified: bool,
    punches_verified: bool,
    retry_delay: Option<i64>,
    pub system_inactive: bool,
}

impl AppState {
    pub fn load(store_path: Option<PathBuf>, autostart_enabled: bool) -> Self {
        let store = store_path
            .as_ref()
            .and_then(|p| std::fs::read(p).ok())
            .and_then(|bytes| serde_json::from_slice::<PersistedStore>(&bytes).ok())
            .unwrap_or_default();

        let mut state = Self {
            store_path,
            store,
            snapshot: None,
            discovered_accounts: None,
            now_ms: clock::now_ms(),
            syncing: false,
            connecting: false,
            issue: None,
            punch_issue: None,
            break_issue: None,
            connection_message: None,
            autostart_enabled,
            last_attempt_ms: None,
            last_punch_attempt_ms: None,
            last_break_attempt_ms: None,
            generation: 0,
            start_check: StartCheckState::default(),
            sync_again: false,
            sync_again_full: false,
            recheck_queued: false,
            break_request: 0,
            schedule_verified: false,
            punches_verified: false,
            retry_delay: None,
            system_inactive: false,
        };
        state.load_day();
        state
    }

    pub fn statistics_cache(&self) -> Vec<Snapshot> {
        let Some(account) = self.account() else { return Vec::new() };
        self.store.days.iter().filter(|s| s.account_id == account.id).cloned().collect()
    }

    pub fn account(&self) -> Option<&Account> {
        self.store.account.as_ref()
    }

    pub fn skin(&self) -> AppSkin {
        self.store.skin
    }

    pub fn pill_visible(&self) -> bool {
        self.store.pill_visible
    }

    pub fn set_pill_visible(&mut self, visible: bool) {
        self.store.pill_visible = visible;
        self.save_store();
    }

    pub fn pill_position(&self) -> Option<WindowPosition> {
        self.store.pill_position
    }

    pub fn set_pill_position(&mut self, pos: WindowPosition) {
        if self.store.pill_position != Some(pos) {
            self.store.pill_position = Some(pos);
            self.save_store();
        }
    }

    pub fn set_skin(&mut self, skin: AppSkin) {
        if self.store.skin != skin {
            self.store.skin = skin;
            self.save_store();
        }
    }

    pub fn selected_overtime_process_code(&self, account_id: &str) -> Option<String> {
        self.store.overtime_templates.get(account_id).cloned()
    }

    pub fn set_selected_overtime_process_code(&mut self, account_id: &str, process_code: Option<String>) {
        match process_code.filter(|s| !s.trim().is_empty()) {
            Some(code) => {
                if self.store.overtime_templates.get(account_id) != Some(&code) {
                    self.store.overtime_templates.insert(account_id.to_string(), code);
                    self.save_store();
                }
            }
            None => {
                if self.store.overtime_templates.remove(account_id).is_some() {
                    self.save_store();
                }
            }
        }
    }

    pub fn start_reminder_lead_minutes(&self) -> i64 {
        clamp_start_reminder_lead_minutes(self.store.start_reminder_lead_minutes)
    }

    pub fn set_start_reminder_lead_minutes(&mut self, minutes: i64, now_ms: i64) {
        let clamped = clamp_start_reminder_lead_minutes(minutes);
        self.now_ms = now_ms;
        if self.store.start_reminder_lead_minutes != clamped {
            self.store.start_reminder_lead_minutes = clamped;
            self.save_store();
        }
        self.start_check
            .handle_lead_minutes_changed(self.snapshot.as_ref(), now_ms, clamped);
    }

    pub fn bind_account(&mut self, account: Account) {
        self.generation += 1;
        self.store.account = Some(account);
        self.discovered_accounts = None;
        self.connection_message = None;
        self.syncing = false;
        self.sync_again = false;
        self.sync_again_full = false;
        self.recheck_queued = false;
        self.load_day();
        self.request_start_check();
        self.save_store();
    }

    pub fn current_overlay(&self) -> Option<AttendanceOverlay> {
        let lead_minutes = self.start_reminder_lead_minutes();
        self.snapshot.as_ref().and_then(|s| {
            s.overlay(
                self.now_ms,
                self.start_check.is_alert_active(),
                lead_minutes,
            )
        })
    }

    pub fn request_start_check(&mut self) {
        self.system_inactive = false;
        if self.account().is_some() {
            self.start_check.request_check();
        }
    }

    pub fn clear_start_alert(&mut self) {
        self.system_inactive = true;
        self.start_check.clear_alert();
    }

    pub fn confirm_manual_end(&mut self, hhmm: &str, now_ms: i64) -> bool {
        self.now_ms = now_ms;
        if !self.can_set_manual_end() {
            return false;
        }
        let Some(normalized) = clock::normalize_manual_time(hhmm) else {
            return false;
        };
        let Some(current) = self.snapshot.as_mut() else {
            return false;
        };
        let Some(shift) = current.shift() else {
            return false;
        };
        let Some(date_ms) = clock::date_on_day(&normalized, &current.day) else {
            return false;
        };
        if date_ms <= shift.start_ms {
            return false;
        }
        current.manual_end_ms = Some(date_ms);
        self.persist_current_snapshot();
        true
    }

    pub fn clear_manual_end(&mut self, now_ms: i64) {
        self.now_ms = now_ms;
        if let Some(current) = self.snapshot.as_mut() {
            if current.day == clock::day(now_ms) {
                current.manual_end_ms = None;
                self.persist_current_snapshot();
            }
        }
    }

    pub fn dismiss_overlay(&mut self, now_ms: i64) {
        self.now_ms = now_ms;
        match self.current_overlay() {
            Some(AttendanceOverlay::Start { can_dismiss: true }) => {
                let lead_minutes = self.start_reminder_lead_minutes();
                self.start_check.dismiss_alert(lead_minutes);
            }
            Some(AttendanceOverlay::End) => {
                if let Some(current) = self.snapshot.as_mut() {
                    if current.dismiss_overlay(now_ms) {
                        self.persist_current_snapshot();
                    }
                }
            }
            _ => {}
        }
    }

    pub fn update_clock(&mut self, now_ms: i64) -> bool {
        self.now_ms = now_ms;
        let crossed = self
            .snapshot
            .as_ref()
            .map(|s| s.day != clock::day(now_ms))
            .unwrap_or(false);
        if crossed {
            self.load_day();
        }
        crossed
    }

    pub fn needs_reconnect(&self) -> bool {
        self.issue == Some(DingTalkError::Authentication)
            || self.punch_issue == Some(DingTalkError::Authentication)
            || self.break_issue == Some(DingTalkError::Authentication)
    }

    pub fn can_set_manual_end(&self) -> bool {
        let Some(snapshot) = self.snapshot.as_ref() else {
            return false;
        };
        if snapshot.day != clock::day(self.now_ms) {
            return false;
        }
        snapshot
            .target()
            .map(|t| t.source != TargetSource::Dingtalk)
            .unwrap_or(false)
    }

    pub fn record_sync(&mut self, punches_only: bool) {
        if !punches_only {
            self.schedule_verified = self.issue.is_none()
                && self.snapshot.as_ref().is_some_and(|s| s.schedule != Schedule::Pending);
        }
        self.punches_verified = self.punch_issue.is_none();
        if [self.issue, self.punch_issue].iter().any(|error| {
            matches!(error, Some(DingTalkError::Offline | DingTalkError::Timeout))
        }) {
            if !punches_only || self.retry_delay.is_none() {
                self.retry_delay = Some((self.retry_delay.unwrap_or(15) * 2).min(300));
            }
        } else {
            self.retry_delay = None;
        }
    }

    pub fn retry_interval_secs(&self) -> Option<i64> {
        if self.retry_delay.is_some() {
            return self.retry_delay;
        }
        let is_rest = self
            .snapshot
            .as_ref()
            .map(|s| s.schedule == Schedule::Rest)
            .unwrap_or(false);
        if self.issue.is_some() || (self.punch_issue.is_some() && !is_rest) {
            return Some(300);
        }
        self.snapshot
            .as_ref()
            .and_then(|s| s.polling_interval_secs(self.now_ms))
    }

    pub fn persist_current_snapshot(&mut self) {
        if let Some(current) = self.snapshot.clone() {
            let cutoff = clock::day(self.now_ms - 30 * 86_400_000);
            self.store.days.retain(|d| {
                d.day >= cutoff
                    && (d.account_id != current.account_id || d.day != current.day)
            });
            self.store.days.push(current);
            self.save_store();
        }
    }

    fn load_day(&mut self) {
        self.break_request += 1;
        self.schedule_verified = false;
        self.punches_verified = false;
        self.retry_delay = None;
        self.issue = None;
        self.punch_issue = None;
        self.break_issue = None;
        self.start_check.reset();
        self.last_attempt_ms = None;
        self.last_punch_attempt_ms = None;
        self.last_break_attempt_ms = None;
        let Some(account) = self.store.account.clone() else {
            self.snapshot = None;
            return;
        };
        let today = clock::day(self.now_ms);
        self.snapshot = self
            .store
            .days
            .iter()
            .find(|d| d.account_id == account.id && d.day == today)
            .cloned()
            .or_else(|| Some(Snapshot::new(account.id, today)));
    }

    fn save_store(&self) {
        let Some(ref path) = self.store_path else {
            return;
        };
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let tmp = path.with_extension("json.tmp");
        if let Ok(bytes) = serde_json::to_vec_pretty(&self.store) {
            if std::fs::write(&tmp, bytes).is_ok() {
                let _ = std::fs::rename(&tmp, path);
            }
        }
    }

    pub fn to_dto(&self) -> AppStateDto {
        let timer = AttendanceTimer::from_snapshot(self.snapshot.as_ref(), self.now_ms);
        let (seconds, source, completed_punch_time, overtime_seconds) = match &timer {
            AttendanceTimer::BeforeStart { seconds }
            | AttendanceTimer::FlexibleStart { seconds }
            | AttendanceTimer::PastFlexibleStart { seconds }
            | AttendanceTimer::Overtime { seconds } => (Some(*seconds), None, None, None),
            AttendanceTimer::BeforeEnd { seconds, source } => {
                (Some(*seconds), Some(*source), None, None)
            }
            AttendanceTimer::Completed { punch_ms, overtime } => {
                (None, None, Some(clock::clock_time(*punch_ms)), *overtime)
            }
            _ => (None, None, None, None),
        };

        let timer_dto = TimerDisplayDto {
            phase: timer.phase_key(),
            title: timer.title(),
            time_text: timer.time_text(),
            accessibility_text: timer.accessibility_text(),
            shows_end_basis: timer.shows_end_basis(),
            seconds,
            source,
            completed_punch_time,
            overtime_seconds,
        };

        let snap = self.snapshot.as_ref();
        let target = snap.and_then(|s| s.target());
        let basis_text = if timer.shows_end_basis() {
            target.map(|t| {
                let time = clock::clock_time(t.time_ms);
                match t.source {
                    TargetSource::Dingtalk => format!("下班卡点 {time} · 来自钉钉"),
                    TargetSource::Manual => format!("下班卡点 {time} · 今日手动确认"),
                    TargetSource::Reference => format!("暂按 {time}"),
                }
            })
        } else {
            snap.and_then(|s| s.shift()).map(|shift| {
                if let Some(t) = target.filter(|t| t.source == TargetSource::Manual) {
                    format!(
                        "上班 {} · 手动下班 {}",
                        clock::time(shift.start_ms, false),
                        clock::clock_time(t.time_ms)
                    )
                } else {
                    format!(
                        "上班 {} · 弹性至 {}",
                        clock::time(shift.start_ms, false),
                        clock::time(shift.flexible_until_ms(), false)
                    )
                }
            })
        };

        let dial_dto = snap
            .and_then(|s| {
                AttendanceDialState::from_snapshot(s, self.now_ms, self.punch_issue.is_some())
            })
            .and_then(|dial| {
                let shift = dial.shift.as_ref()?;
                let planned_end_ms = dial
                    .end_target
                    .map(|t| t.time_ms)
                    .unwrap_or(shift.end_ms);
                let is_completed = dial
                    .end
                    .map(|m| m.status == crate::core::dial::MarkerStatus::Recorded)
                    .unwrap_or(false);
                let is_overtime = !is_completed && self.now_ms > planned_end_ms;
                let breaks = dial
                    .breaks
                    .iter()
                    .map(|b| DialBreakDto {
                        start_epoch_ms: b.start_ms,
                        end_epoch_ms: b.end_ms,
                        label: format!(
                            "午休 {}–{}",
                            clock::time(b.start_ms, false),
                            clock::time(b.end_ms, false)
                        ),
                    })
                    .collect();

                Some(DialStateDto {
                    shift_start_epoch_ms: shift.start_ms,
                    shift_end_epoch_ms: shift.end_ms,
                    planned_end_epoch_ms: planned_end_ms,
                    now_epoch_ms: self.now_ms,
                    shift_start_label: clock::time(shift.start_ms, false),
                    planned_end_label: clock::time(planned_end_ms, false),
                    end_source: dial.end_target.map(|t| t.source),
                    progress: dial.shift_progress(),
                    is_overtime,
                    is_completed,
                    breaks,
                })
            });

        let overlay_dto = self.current_overlay().map(|ov| match ov {
                AttendanceOverlay::Start { can_dismiss } => OverlayDto {
                    kind: "start",
                    can_dismiss,
                    countdown_seconds: None,
                    dismissible_punch: if can_dismiss { Some("start") } else { None },
                },
                AttendanceOverlay::Countdown { seconds } => OverlayDto {
                    kind: "countdown",
                    can_dismiss: false,
                    countdown_seconds: Some(seconds),
                    dismissible_punch: None,
                },
                AttendanceOverlay::End => OverlayDto {
                    kind: "end",
                    can_dismiss: true,
                    countdown_seconds: None,
                    dismissible_punch: Some("end"),
                },
            });

        let schedule_kind = match snap.map(|s| &s.schedule) {
            None => "none",
            Some(Schedule::Pending) => "pending",
            Some(Schedule::Rest) => "rest",
            Some(Schedule::Work(_)) => "work",
        };

        let shift_window_label = if let Some(shift) = snap.and_then(|s| s.shift()) {
            format!(
                "{}–{}",
                clock::time(shift.start_ms, false),
                clock::time(shift.end_ms, false)
            )
        } else if schedule_kind == "rest" {
            "休息".to_string()
        } else {
            "待同步".to_string()
        };

        let break_summary = if schedule_kind == "rest" {
            "休息".to_string()
        } else if let Some(periods) = snap.and_then(|s| s.break_periods.as_ref()) {
            if periods.is_empty() {
                "无休息时段".to_string()
            } else {
                periods
                    .iter()
                    .map(|p| {
                        format!(
                            "{}–{}",
                            clock::time(p.start_ms, false),
                            clock::time(p.end_ms, false)
                        )
                    })
                    .collect::<Vec<_>>()
                    .join("、")
            }
        } else if self.break_issue.is_some() {
            "读取失败".to_string()
        } else {
            "待同步".to_string()
        };

        let punch_detail = |kind: Punch| -> Option<String> {
            let snap = snap?;
            if schedule_kind == "rest" {
                return Some(if snap.punches.contains_key(&kind) {
                    "非工作日打卡".to_string()
                } else {
                    "今日休息".to_string()
                });
            }
            let Some(shift) = snap.shift() else {
                return Some("等待排班".to_string());
            };
            match kind {
                Punch::Start => {
                    if let Some(&actual) = snap.punches.get(&Punch::Start) {
                        if actual < shift.start_ms {
                            let early_min = (shift.start_ms - actual) / 60_000;
                            Some(if early_min >= 1 {
                                format!("早到 {early_min} 分")
                            } else {
                                format!("准点 · 班次 {}", clock::time(shift.start_ms, false))
                            })
                        } else if actual == shift.start_ms {
                            Some(format!("准点 · 班次 {}", clock::time(shift.start_ms, false)))
                        } else if actual <= shift.flexible_until_ms() {
                            let flex_min = ((actual - shift.start_ms) / 60_000).max(1);
                            Some(format!("弹性 +{flex_min} 分"))
                        } else {
                            let late_min = ((actual - shift.start_ms) / 60_000).max(1);
                            Some(format!("晚于班次 {late_min} 分"))
                        }
                    } else if self.now_ms < shift.start_ms {
                        Some(format!("计划 {}", clock::time(shift.start_ms, false)))
                    } else if self.now_ms <= shift.flexible_until_ms() {
                        Some(format!("弹性至 {}", clock::time(shift.flexible_until_ms(), false)))
                    } else {
                        Some(format!("已过弹性 {}", clock::time(shift.flexible_until_ms(), false)))
                    }
                }
                Punch::End => {
                    if let Some(&actual) = snap.punches.get(&Punch::End) {
                        if let Some(t) = target.filter(|t| t.source != TargetSource::Reference) {
                            if actual >= t.time_ms {
                                let ot_min = (actual - t.time_ms) / 60_000;
                                Some(if ot_min >= 1 {
                                    format!("加班 +{ot_min} 分")
                                } else {
                                    format!("准点 · 卡点 {}", clock::time(t.time_ms, false))
                                })
                            } else {
                                Some(format!("早于卡点 {}", clock::time(t.time_ms, false)))
                            }
                        } else {
                            Some(format!("参考卡点 {}", clock::time(shift.end_ms, false)))
                        }
                    } else {
                        target.map(|t| match t.source {
                            TargetSource::Dingtalk => format!("卡点 {}", clock::time(t.time_ms, false)),
                            TargetSource::Manual => format!("手动卡点 {}", clock::time(t.time_ms, false)),
                            TargetSource::Reference => format!("参考 {}", clock::time(t.time_ms, false)),
                        })
                    }
                }
            }
        };

        let make_punch = |kind: Punch| -> PunchRecordDto {
            let detail_text = punch_detail(kind);
            if let Some(t) = snap.and_then(|s| s.punches.get(&kind).copied()) {
                return PunchRecordDto {
                    recorded_at_ms: Some(t),
                    status_text: clock::clock_time(t),
                    detail_text,
                    is_recorded: true,
                    is_pending_verify: false,
                };
            }
            let checked = snap.and_then(|s| s.punches_checked_at_ms).is_some();
            if !checked {
                return PunchRecordDto {
                    recorded_at_ms: None,
                    status_text: "待同步".to_string(),
                    detail_text,
                    is_recorded: false,
                    is_pending_verify: false,
                };
            }
            PunchRecordDto {
                recorded_at_ms: None,
                status_text: if self.punch_issue.is_none() {
                    "未打卡"
                } else {
                    "待确认"
                }
                .to_string(),
                detail_text,
                is_recorded: false,
                is_pending_verify: self.punch_issue.is_some(),
            }
        };

        let schedule_checked_label = snap
            .and_then(|s| s.schedule_checked_at_ms)
            .map(|ms| clock::time(ms, true));
        let punches_checked_label = snap
            .and_then(|s| s.punches_checked_at_ms)
            .map(|ms| clock::time(ms, true));
        let recovery = |error: DingTalkError| match error {
            DingTalkError::Offline => "网络不可用，请检查连接。恢复后可立即刷新。".to_string(),
            DingTalkError::Timeout => "连接超时，请检查网络或稍后刷新。".to_string(),
            DingTalkError::Denied => "权限不足，请联系组织管理员开通考勤接口权限。".to_string(),
            _ => error.to_string(),
        };
        let issue_message = self.issue.map(|error| {
            let title = if self.punch_issue == self.issue { "排班和打卡" } else { "排班" };
            format!("{title} · {}", recovery(error))
        }).or_else(|| {
            (schedule_kind == "pending" && schedule_checked_label.is_some() && !self.syncing)
                .then(|| "今日排班为空或卡点不完整，请在钉钉核对班次后刷新。".to_string())
        });
        let punch_issue_message = self.punch_issue
            .filter(|_| self.issue != self.punch_issue)
            .map(|error| format!("打卡记录 · {}", recovery(error)));

        // A command response may arrive after a newer state event.
        static REVISION: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
        AppStateDto {
            today: clock::day(self.now_ms),
            header_date: clock::header_date(self.now_ms),
            skin: self.store.skin,
            account: self.store.account.as_ref().map(AccountDto::from),
            discovered_accounts: self
                .discovered_accounts
                .as_ref()
                .map(|list| list.iter().map(AccountDto::from).collect()),
            connecting: self.connecting,
            syncing: self.syncing,
            connection_message: self.connection_message.clone(),
            issue: self.issue.map(|e| e.code_str()),
            issue_message,
            punch_issue: self.punch_issue.map(|e| e.code_str()),
            punch_issue_message,
            break_issue_message: self.break_issue.map(|e| e.to_string()),
            needs_reconnect: self.needs_reconnect(),
            schedule_kind,
            shift_window_label,
            break_summary,
            basis_text,
            can_set_manual_end: self.can_set_manual_end(),
            manual_end_time_value: snap
                .and_then(|s| s.manual_end_ms)
                .map(|ms| clock::time(ms, false)),
            suggested_end_time: snap
                .and_then(|s| s.suggested_manual_end_ms())
                .map(|ms| clock::time(ms, false)),
            target_source: target.map(|t| t.source),
            schedule_checked_label,
            punches_checked_label,
            revision: REVISION.fetch_add(1, std::sync::atomic::Ordering::Relaxed),
            schedule_verified: self.schedule_verified,
            punches_verified: self.punches_verified,
            auto_retry: self.retry_delay.is_some() && !self.needs_reconnect(),
            start_punch: make_punch(Punch::Start),
            end_punch: make_punch(Punch::End),
            timer: timer_dto,
            dial: dial_dto,
            overlay: overlay_dto,
            autostart_enabled: self.autostart_enabled,
            pill_visible: self.store.pill_visible,
            start_reminder_lead_minutes: self.start_reminder_lead_minutes(),
        }
    }
}
