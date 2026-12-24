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
use crate::core::statistics::StatisticsDay;
use crate::records::{CacheSummary, RecordsDatabase};
use window_layout::WindowPosition;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum WeekStartDay {
    #[default]
    Monday,
    Sunday,
}

impl WeekStartDay {
    pub fn resolve(raw: Option<&str>) -> Self {
        match raw {
            Some("sunday") => Self::Sunday,
            _ => Self::Monday,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PersistedStore {
    account: Option<Account>,
    #[serde(default)]
    skin: AppSkin,
    #[serde(default)]
    days: Vec<Snapshot>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pending_days: Vec<Snapshot>,
    #[serde(default = "default_true")]
    pill_visible: bool,
    #[serde(default)]
    pill_position: Option<WindowPosition>,
    #[serde(default = "default_start_reminder_lead_minutes")]
    start_reminder_lead_minutes: i64,
    #[serde(default)]
    week_start_day: WeekStartDay,
    #[serde(default)]
    overtime_templates: BTreeMap<String, String>,
}

impl Default for PersistedStore {
    fn default() -> Self {
        Self {
            account: None,
            skin: AppSkin::default(),
            days: Vec::new(),
            pending_days: Vec::new(),
            pill_visible: true,
            pill_position: None,
            start_reminder_lead_minutes: DEFAULT_START_REMINDER_LEAD_MINUTES,
            week_start_day: WeekStartDay::default(),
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
    pub offline_reminders: bool,
    pub database_issue: Option<&'static str>,
    pub start_punch: PunchRecordDto,
    pub end_punch: PunchRecordDto,
    pub timer: TimerDisplayDto,
    pub dial: Option<DialStateDto>,
    pub overlay: Option<OverlayDto>,
    pub autostart_enabled: bool,
    pub pill_visible: bool,
    pub start_reminder_lead_minutes: i64,
    pub week_start_day: WeekStartDay,
    pub cache_revision: u64,
    pub overtime_cache_revision: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ConfirmManualEndResult {
    pub accepted: bool,
    pub state: AppStateDto,
}

pub struct AppState {
    pub database: Option<RecordsDatabase>,
    database_issue: Option<&'static str>,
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
    last_schedule_prefetch_ms: Option<i64>,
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
    cache_revision: u64,
    overtime_cache_revision: u64,
}

impl AppState {
    pub fn load(store_path: Option<PathBuf>, autostart_enabled: bool) -> Self {
        let store = store_path
            .as_ref()
            .and_then(|p| std::fs::read(p).ok())
            .and_then(|bytes| serde_json::from_slice::<PersistedStore>(&bytes).ok())
            .unwrap_or_default();

        let database = store_path.as_ref().map(|path| RecordsDatabase::new(path.with_file_name("records.sqlite3")));
        let database_issue = database.as_ref().and_then(|db| {
            db.save(&store.days, true).err().map(|_| "旧考勤记录导入失败，已保留本地缓存。")
        });
        let mut state = Self {
            database,
            database_issue,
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
            last_schedule_prefetch_ms: None,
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
            cache_revision: 0,
            overtime_cache_revision: 0,
        };
        if !state.store.pending_days.is_empty() {
            state.persist_snapshots(Vec::new());
        }
        state.load_day();
        state
    }

    fn records(&self, account_id: &str, first: &str, last: &str) -> (Vec<Snapshot>, bool) {
        let matches = |s: &&Snapshot| s.account_id == account_id && (first..=last).contains(&s.day.as_str());
        let saved = self.database.as_ref().and_then(|db| db.snapshots(account_id, first, last).ok());
        let failed = self.database.is_some() && saved.is_none();
        let mut days = saved.unwrap_or_else(|| self.store.days.iter().filter(matches).cloned().collect());
        for pending in self.store.pending_days.iter().filter(matches) {
            days.retain(|d| d.day != pending.day);
            days.push(pending.clone());
        }
        (days, failed)
    }

    pub fn statistics_cache(&self, first: &str, last: &str) -> Vec<Snapshot> {
        let Some(account) = self.account() else { return Vec::new() };
        let today = clock::day(self.now_ms);
        let last = last.min(today.as_str());
        let (mut days, _) = self.records(&account.id, first, last);
        if let Some(live) = self.snapshot.as_ref().filter(|s| (first..=last).contains(&s.day.as_str())) {
            if let Some(s) = days.iter_mut().find(|s| s.day == live.day) {
                *s = live.clone();
            } else if live.schedule_checked_at_ms.is_some() || live.punches_checked_at_ms.is_some() {
                days.push(live.clone());
            }
        }
        days
    }

    pub fn store_statistics(&mut self, mut week: Vec<Snapshot>) -> Vec<StatisticsDay> {
        let Some(account) = self.account() else { return Vec::new() };
        if week.iter().any(|s| s.account_id != account.id) {
            return Vec::new();
        }
        if let Some(live) = self.snapshot.as_mut() {
            if let Some(fetched) = week.iter_mut().find(|s| s.day == live.day) {
                if fetched.punches_checked_at_ms > live.punches_checked_at_ms {
                    live.punches.extend(&fetched.punches);
                } else {
                    for (kind, time) in &fetched.punches {
                        live.punches.entry(*kind).or_insert(*time);
                    }
                }
                live.punches_checked_at_ms = live.punches_checked_at_ms.max(fetched.punches_checked_at_ms);
                live.statistics_flags.clone_from(&fetched.statistics_flags);
                live.statistics_planned_end_ms = fetched.statistics_planned_end_ms;
                *fetched = live.clone();
            }
        }
        let today = clock::day(self.now_ms);
        let rows = week.iter().map(|s| StatisticsDay::from_history(s, &today, false)).collect();
        self.persist_snapshots(week);
        rows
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

    pub fn week_start_day(&self) -> WeekStartDay {
        self.store.week_start_day
    }

    pub fn set_week_start_day(&mut self, day: WeekStartDay) {
        if self.store.week_start_day != day {
            self.store.week_start_day = day;
            self.save_store();
        }
    }

    pub fn cache_summary(&self) -> Option<CacheSummary> {
        let account = self.account()?;
        let today = clock::day(self.now_ms);
        let fallback_days: std::collections::BTreeSet<&str> = self
            .store
            .days
            .iter()
            .chain(self.store.pending_days.iter())
            .filter(|s| s.account_id == account.id && s.day < today)
            .map(|s| s.day.as_str())
            .collect();
        if let Some(db) = &self.database {
            if let Ok(summary) = db.cache_summary(&account.id, &today) {
                return Some(CacheSummary {
                    statistics_days: summary.statistics_days.max(fallback_days.len()),
                    overtime_records: summary.overtime_records,
                    has_overtime_preview: summary.has_overtime_preview,
                });
            }
        }
        Some(CacheSummary {
            statistics_days: fallback_days.len(),
            overtime_records: 0,
            has_overtime_preview: false,
        })
    }

    pub fn clear_statistics_cache(&mut self) -> Result<usize, String> {
        let Some(account) = self.account().cloned() else {
            return Ok(0);
        };
        let today = clock::day(self.now_ms);
        let mut removed = 0usize;
        if let Some(db) = &self.database {
            removed = db
                .clear_statistics_cache(&account.id, &today)
                .map_err(|_| "清除考勤统计缓存失败，请稍后重试。".to_string())?;
        }
        let before_days = self.store.days.len();
        let before_pending = self.store.pending_days.len();
        self.store
            .days
            .retain(|s| !(s.account_id == account.id && s.day < today));
        self.store
            .pending_days
            .retain(|s| !(s.account_id == account.id && s.day < today));
        let fallback_removed =
            (before_days - self.store.days.len()) + (before_pending - self.store.pending_days.len());
        if fallback_removed > 0 {
            self.save_store();
        }
        self.cache_revision += 1;
        Ok(removed.max(fallback_removed))
    }

    pub fn clear_overtime_cache(&mut self) -> Result<usize, String> {
        let Some(account) = self.account().cloned() else {
            return Ok(0);
        };
        let removed = if let Some(db) = &self.database {
            db.clear_overtime_cache(&account.id)
                .map_err(|_| "清除加班数据缓存失败，请稍后重试。".to_string())?
        } else {
            0
        };
        self.overtime_cache_revision += 1;
        Ok(removed)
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
        self.bind_account_with_options(account, true);
    }

    pub fn bind_account_with_options(&mut self, account: Account, clear_discovered: bool) {
        if self.store.account.as_ref() == Some(&account) && !self.needs_reconnect() {
            if clear_discovered {
                self.discovered_accounts = None;
            }
            return;
        }
        self.generation += 1;
        self.store.account = Some(account);
        if clear_discovered {
            self.discovered_accounts = None;
        }
        self.connection_message = None;
        self.issue = None;
        self.punch_issue = None;
        self.break_issue = None;
        self.syncing = false;
        self.sync_again = false;
        self.sync_again_full = false;
        self.recheck_queued = false;
        self.load_day();
        self.request_start_check();
        self.save_store();
    }

    pub fn current_overlay(&self) -> Option<AttendanceOverlay> {
        if self.system_inactive {
            return None;
        }
        let lead_minutes = self.start_reminder_lead_minutes();
        self.snapshot.as_ref().and_then(|s| {
            s.overlay(
                self.now_ms,
                self.start_check.is_alert_active()
                    || (self.start_check.is_check_pending() && self.can_remind_offline()),
                lead_minutes,
            )
        })
    }

    pub fn can_remind_offline(&self) -> bool {
        self.snapshot.as_ref().is_some_and(|s| {
            s.can_remind_offline(self.now_ms, self.issue, self.punch_issue)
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

    pub fn cache_revision(&self) -> u64 {
        self.cache_revision
    }

    pub fn overtime_cache_revision(&self) -> u64 {
        self.overtime_cache_revision
    }

    pub fn retry_delay_secs(&self) -> Option<i64> {
        self.retry_delay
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

    pub fn begin_schedule_prefetch(&mut self) -> Option<i64> {
        if self.last_schedule_prefetch_ms.is_some_and(|ts| self.now_ms - ts < 3_600_000) {
            return None;
        }
        self.last_schedule_prefetch_ms = Some(self.now_ms);
        Some(self.now_ms)
    }

    pub fn persist_current_snapshot(&mut self) {
        if let Some(current) = self.snapshot.clone() {
            self.persist_snapshots(vec![current]);
        }
    }

    pub fn persist_upcoming(&mut self, mut updates: Vec<Snapshot>) {
        let Some(account) = self.account() else { return };
        let today = clock::day(self.now_ms);
        updates.retain(|s| s.account_id == account.id && s.day > today && s.schedule != Schedule::Pending);
        if !updates.is_empty() {
            self.persist_snapshots(updates);
        }
    }

    fn persist_snapshots(&mut self, updates: Vec<Snapshot>) {
        // Pending writes replace existing rows on recovery. Legacy imports only fill gaps.
        let retrying = !self.store.pending_days.is_empty();
        self.store.pending_days.retain(|d| {
            !updates.iter().any(|s| s.account_id == d.account_id && s.day == d.day)
        });
        self.store.pending_days.extend(updates);
        if let Some(db) = &self.database {
            if db.save(&self.store.pending_days, false).is_ok() {
                self.store.pending_days.clear();
                if retrying { self.save_store(); }
                self.database_issue = None;
                return;
            }
            self.database_issue = Some("无法写入本地考勤数据库，暂存后将重试。");
        }
        self.save_store();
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
        self.last_schedule_prefetch_ms = None;
        self.last_break_attempt_ms = None;
        let Some(account) = self.store.account.clone() else {
            self.snapshot = None;
            return;
        };
        let today = clock::day(self.now_ms);
        let (mut days, failed) = self.records(&account.id, &today, &today);
        if failed {
            self.database_issue = Some("本地考勤数据库读取失败，暂时使用备用缓存。");
        }
        self.snapshot = Some(days.pop().unwrap_or_else(|| Snapshot::new(account.id, today)));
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
            .map(|ms| {
                if clock::day(ms) < clock::day(self.now_ms) {
                    clock::to_beijing(ms).format("%m-%d %H:%M").to_string()
                } else {
                    clock::time(ms, true)
                }
            });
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
            offline_reminders: self.can_remind_offline(),
            database_issue: self.database_issue,
            start_punch: make_punch(Punch::Start),
            end_punch: make_punch(Punch::End),
            timer: timer_dto,
            dial: dial_dto,
            overlay: overlay_dto,
            autostart_enabled: self.autostart_enabled,
            pill_visible: self.store.pill_visible,
            start_reminder_lead_minutes: self.start_reminder_lead_minutes(),
            week_start_day: self.store.week_start_day,
            cache_revision: self.cache_revision,
            overtime_cache_revision: self.overtime_cache_revision,
        }
    }
}
