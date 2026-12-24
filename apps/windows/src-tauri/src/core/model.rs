use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use thiserror::Error;

use super::clock;

#[derive(Debug, Error, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DingTalkError {
    #[error("找不到钉钉 CLI")]
    MissingCLI,
    #[error("钉钉登录已失效")]
    Authentication,
    #[error("网络不可用")]
    Offline,
    #[error("组织未授予此考勤接口的访问权限")]
    Denied,
    #[error("连接钉钉超时")]
    Timeout,
    #[error("钉钉返回的数据格式无法识别")]
    UnexpectedResponse,
    #[error("钉钉查询失败")]
    CommandFailed,
}

impl DingTalkError {
    pub fn code_str(&self) -> &'static str {
        match self {
            Self::MissingCLI => "missingCLI",
            Self::Authentication => "authentication",
            Self::Offline => "offline",
            Self::Denied => "denied",
            Self::Timeout => "timeout",
            Self::UnexpectedResponse => "unexpectedResponse",
            Self::CommandFailed => "commandFailed",
        }
    }
}

pub const DEFAULT_START_REMINDER_LEAD_MINUTES: i64 = 60;
pub const MAX_START_REMINDER_LEAD_MINUTES: i64 = 720;

pub fn clamp_start_reminder_lead_minutes(minutes: i64) -> i64 {
    minutes.clamp(0, MAX_START_REMINDER_LEAD_MINUTES)
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Account {
    pub id: String,
    pub user_id: String,
    pub organization: String,
    pub name: String,
}

impl Account {
    pub fn parse(id: &str, organization: Option<&str>, name: Option<&str>) -> Option<Self> {
        let parts: Vec<&str> = id.split(':').collect();
        if parts.len() != 2
            || parts.iter().any(|p| p.is_empty())
            || id.contains(',')
            || id.chars().any(|c| c.is_whitespace())
        {
            return None;
        }
        let user_id = parts[1].to_string();
        let org = organization
            .filter(|s| !s.is_empty())
            .unwrap_or(parts[0])
            .to_string();
        let display = name
            .filter(|s| !s.is_empty())
            .unwrap_or(&user_id)
            .to_string();
        Some(Self {
            id: id.to_string(),
            user_id,
            organization: org,
            name: display,
        })
    }

    pub fn corp_id(&self) -> &str {
        self.id.split(':').next().unwrap_or("")
    }

    pub fn label(&self) -> String {
        [self.organization.as_str(), self.name.as_str()]
            .into_iter()
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(" · ")
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Shift {
    pub start_ms: i64,
    pub end_ms: i64,
    pub adjusted_end_ms: Option<i64>,
    pub class_id: Option<String>,
}

impl Shift {
    pub fn flexible_until_ms(&self) -> i64 {
        self.start_ms + 30 * 60 * 1000
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", content = "shift", rename_all = "camelCase")]
pub enum Schedule {
    Pending,
    Rest,
    Work(Shift),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum Punch {
    #[serde(rename = "OnDuty")]
    Start,
    #[serde(rename = "OffDuty")]
    End,
}

impl Punch {
    pub fn from_raw(raw: &str) -> Option<Self> {
        if raw.eq_ignore_ascii_case("OnDuty") {
            Some(Self::Start)
        } else if raw.eq_ignore_ascii_case("OffDuty") {
            Some(Self::End)
        } else {
            None
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TargetSource {
    Dingtalk,
    Manual,
    Reference,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Target {
    pub time_ms: i64,
    pub source: TargetSource,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BreakInterval {
    pub start_ms: i64,
    pub end_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AttendanceOverlay {
    Start { can_dismiss: bool },
    Countdown { seconds: i64 },
    End,
}

impl AttendanceOverlay {
    pub fn dismissible_punch(&self) -> Option<Punch> {
        match self {
            Self::Start { can_dismiss: true } => Some(Punch::Start),
            Self::End => Some(Punch::End),
            Self::Start { can_dismiss: false } | Self::Countdown { .. } => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Reminder {
    pub punch: Punch,
    pub time_ms: i64,
    pub reference: bool,
}

impl Reminder {
    pub fn title(&self) -> &'static str {
        if self.punch == Punch::Start {
            "上班打卡提醒"
        } else if self.reference {
            "请核对钉钉下班时间"
        } else {
            "到了下班打卡时间"
        }
    }

    pub fn body(&self) -> String {
        if self.punch == Punch::Start {
            return format!(
                "今天的上班卡点是 {}。",
                clock::time(self.time_ms + 300_000, false)
            );
        }
        let end = clock::time(self.time_ms, false);
        if self.reference {
            format!("班次参考为 {end}，请在钉钉确认今天的实际下班卡点。")
        } else {
            format!("今天的下班卡点是 {end}。")
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Snapshot {
    pub account_id: String,
    pub day: String,
    pub schedule: Schedule,
    pub schedule_checked_at_ms: Option<i64>,
    pub break_periods: Option<Vec<BreakInterval>>,
    pub breaks_checked_at_ms: Option<i64>,
    pub punches: BTreeMap<Punch, i64>,
    pub punches_checked_at_ms: Option<i64>,
    #[serde(default)]
    pub statistics_flags: Option<Vec<String>>,
    #[serde(default)]
    pub statistics_planned_end_ms: Option<i64>,
    pub manual_end_ms: Option<i64>,
    pub sent: BTreeSet<Punch>,
    #[serde(default)]
    pub dismissed_overlays: BTreeSet<Punch>,
}

impl Snapshot {
    pub fn new(account_id: impl Into<String>, day: impl Into<String>) -> Self {
        Self {
            account_id: account_id.into(),
            day: day.into(),
            schedule: Schedule::Pending,
            schedule_checked_at_ms: None,
            break_periods: None,
            breaks_checked_at_ms: None,
            punches: BTreeMap::new(),
            punches_checked_at_ms: None,
            statistics_flags: None,
            statistics_planned_end_ms: None,
            manual_end_ms: None,
            sent: BTreeSet::new(),
            dismissed_overlays: BTreeSet::new(),
        }
    }

    pub fn shift(&self) -> Option<&Shift> {
        match &self.schedule {
            Schedule::Work(shift) => Some(shift),
            _ => None,
        }
    }

    pub fn target(&self) -> Option<Target> {
        let shift = self.shift()?;
        if let Some(time_ms) = shift.adjusted_end_ms {
            return Some(Target {
                time_ms,
                source: TargetSource::Dingtalk,
            });
        }
        if let Some(time_ms) = self.manual_end_ms {
            if time_ms > shift.start_ms {
                return Some(Target {
                    time_ms,
                    source: TargetSource::Manual,
                });
            }
        }
        Some(Target {
            time_ms: shift.end_ms,
            source: TargetSource::Reference,
        })
    }

    pub fn suggested_manual_end_ms(&self) -> Option<i64> {
        let shift = self.shift()?;
        let target = self.target()?;
        if target.source == TargetSource::Dingtalk {
            return None;
        }
        let actual_start = self.punches.get(&Punch::Start).copied()?;
        if actual_start <= shift.start_ms || actual_start > shift.flexible_until_ms() {
            return None;
        }
        let suggested = shift.end_ms + (actual_start - shift.start_ms);
        if clock::day(suggested) != self.day || suggested <= shift.start_ms {
            return None;
        }
        Some(suggested)
    }

    pub fn needs_start_reminder(&self, now_ms: i64, lead_minutes: i64) -> bool {
        if clock::day(now_ms) != self.day {
            return false;
        }
        let (Some(shift), Some(target)) = (self.shift(), self.target()) else {
            return false;
        };
        let lead_ms = clamp_start_reminder_lead_minutes(lead_minutes) * 60_000;
        !self.punches.contains_key(&Punch::Start)
            && !self.punches.contains_key(&Punch::End)
            && now_ms >= shift.start_ms - lead_ms
            && now_ms < target.time_ms
    }

    pub fn can_remind_offline(
        &self,
        now_ms: i64,
        schedule_error: Option<DingTalkError>,
        punch_error: Option<DingTalkError>,
    ) -> bool {
        let errors = [schedule_error, punch_error];
        errors.iter().any(Option::is_some)
            && errors.iter().flatten().all(|e| matches!(e, DingTalkError::Offline | DingTalkError::Timeout))
            && self.schedule_checked_at_ms.is_some_and(|ts| ts <= now_ms)
            && self.day == clock::day(now_ms)
            && self.shift().is_some_and(|shift| self.day == clock::day(shift.start_ms))
    }

    pub fn overlay(
        &self,
        now_ms: i64,
        start_alert_active: bool,
        lead_minutes: i64,
    ) -> Option<AttendanceOverlay> {
        if clock::day(now_ms) != self.day {
            return None;
        }
        let _shift = self.shift()?;
        if self.punches.contains_key(&Punch::End) {
            return None;
        }
        if let Some(target) = self.target() {
            if target.source != TargetSource::Reference {
                let remaining_ms = target.time_ms - now_ms;
                if remaining_ms <= 10_000 {
                    if self.dismissed_overlays.contains(&Punch::End) {
                        return None;
                    }
                    return Some(if remaining_ms > 0 {
                        AttendanceOverlay::Countdown {
                            seconds: clock::ceil_seconds(remaining_ms),
                        }
                    } else {
                        AttendanceOverlay::End
                    });
                }
            }
        }
        if !start_alert_active || !self.needs_start_reminder(now_ms, lead_minutes) {
            return None;
        }
        Some(AttendanceOverlay::Start { can_dismiss: true })
    }

    pub fn dismiss_overlay(&mut self, now_ms: i64) -> bool {
        let Some(punch) = self
            .overlay(now_ms, false, DEFAULT_START_REMINDER_LEAD_MINUTES)
            .and_then(|o| o.dismissible_punch())
        else {
            return false;
        };
        self.dismissed_overlays.insert(punch);
        true
    }

    pub fn due_reminders(&self, now_ms: i64) -> Vec<Reminder> {
        if clock::day(now_ms) != self.day {
            return Vec::new();
        }
        let (Some(_shift), Some(target)) = (self.shift(), self.target()) else {
            return Vec::new();
        };
        let end_reminder = Reminder {
            punch: Punch::End,
            time_ms: target.time_ms,
            reference: target.source == TargetSource::Reference,
        };
        if !self.punches.contains_key(&end_reminder.punch)
            && !self.sent.contains(&end_reminder.punch)
            && end_reminder.time_ms <= now_ms
            && (now_ms - end_reminder.time_ms) < 300_000
        {
            vec![end_reminder]
        } else {
            Vec::new()
        }
    }

    pub fn polling_interval_secs(&self, now_ms: i64) -> Option<i64> {
        if self.schedule == Schedule::Rest {
            return None;
        }
        let (Some(shift), Some(target)) = (self.shift(), self.target()) else {
            return Some(300);
        };
        if self.punches.contains_key(&Punch::End) {
            return if target.source == TargetSource::Reference {
                Some(300)
            } else {
                None
            };
        }
        let morning_ms = now_ms - shift.start_ms;
        let nearing_end_ms = target.time_ms - now_ms;
        if (-1_800_000..=2_700_000).contains(&morning_ms) {
            return Some(300);
        }
        if (-900_000..=1_200_000).contains(&nearing_end_ms) {
            return Some(120);
        }
        if now_ms < shift.start_ms || target.source != TargetSource::Dingtalk {
            return Some(900);
        }
        Some(1800)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct StartCheckState {
    alert_active: bool,
    check_pending: bool,
    remaining_quick_retries: u8,
    next_quick_retry_ms: Option<i64>,
    handled_window_lead_minutes: Option<i64>,
}

impl StartCheckState {
    pub const MAX_QUICK_RETRIES: u8 = 2;
    pub const QUICK_RETRY_DELAY_MS: i64 = 8_000;

    pub fn is_alert_active(&self) -> bool {
        self.alert_active
    }

    pub fn is_check_pending(&self) -> bool {
        self.check_pending
    }

    pub fn remaining_quick_retries(&self) -> u8 {
        self.remaining_quick_retries
    }

    pub fn next_quick_retry_ms(&self) -> Option<i64> {
        self.next_quick_retry_ms
    }

    pub fn handled_window_lead_minutes(&self) -> Option<i64> {
        self.handled_window_lead_minutes
    }

    pub fn request_check(&mut self) {
        self.alert_active = false;
        self.check_pending = true;
        self.remaining_quick_retries = Self::MAX_QUICK_RETRIES;
        self.next_quick_retry_ms = None;
    }

    pub fn clear_alert(&mut self) {
        self.alert_active = false;
        self.check_pending = false;
        self.remaining_quick_retries = 0;
        self.next_quick_retry_ms = None;
    }

    pub fn reset(&mut self) {
        self.clear_alert();
        self.handled_window_lead_minutes = None;
    }

    pub fn dismiss_alert(&mut self, lead_minutes: i64) {
        self.clear_alert();
        self.handled_window_lead_minutes = Some(clamp_start_reminder_lead_minutes(lead_minutes));
    }

    pub fn should_request_window_entry_check(
        &self,
        snapshot: Option<&Snapshot>,
        now_ms: i64,
        lead_minutes: i64,
    ) -> bool {
        let clamped = clamp_start_reminder_lead_minutes(lead_minutes);
        if self.alert_active
            || self.check_pending
            || self.handled_window_lead_minutes == Some(clamped)
        {
            return false;
        }
        snapshot
            .map(|s| s.needs_start_reminder(now_ms, clamped))
            .unwrap_or(false)
    }

    pub fn request_window_entry_check(&mut self, lead_minutes: i64) {
        self.handled_window_lead_minutes = Some(clamp_start_reminder_lead_minutes(lead_minutes));
        self.request_check();
    }

    pub fn handle_lead_minutes_changed(
        &mut self,
        snapshot: Option<&Snapshot>,
        now_ms: i64,
        lead_minutes: i64,
    ) {
        let clamped = clamp_start_reminder_lead_minutes(lead_minutes);
        let in_window = snapshot
            .map(|s| s.needs_start_reminder(now_ms, clamped))
            .unwrap_or(false);
        if !in_window {
            self.alert_active = false;
            self.handled_window_lead_minutes = None;
        } else if self.alert_active || self.handled_window_lead_minutes.is_some() {
            self.handled_window_lead_minutes = Some(clamped);
        }
    }

    pub fn needs_quick_retry(&self, now_ms: i64) -> bool {
        self.check_pending
            && self
                .next_quick_retry_ms
                .map(|target| now_ms >= target)
                .unwrap_or(false)
    }

    pub fn mark_sync_started(&mut self) {
        self.next_quick_retry_ms = None;
    }

    pub fn handle_sync_result(
        &mut self,
        snapshot: Option<&Snapshot>,
        now_ms: i64,
        lead_minutes: i64,
        schedule_error: Option<DingTalkError>,
        punch_error: Option<DingTalkError>,
        punches_only: bool,
    ) {
        let Some(snapshot) = snapshot else {
            self.reset();
            return;
        };
        if snapshot.day != clock::day(now_ms) {
            self.reset();
            return;
        }
        let clamped = clamp_start_reminder_lead_minutes(lead_minutes);
        let needs_reminder = snapshot.needs_start_reminder(now_ms, clamped);
        if !needs_reminder {
            self.alert_active = false;
        }
        if !self.check_pending {
            return;
        }

        let punches_verified = punch_error.is_none() && snapshot.punches_checked_at_ms.is_some();
        let conclusive = match snapshot.schedule {
            Schedule::Work(_) => schedule_error.is_none() && punches_verified,
            Schedule::Rest => schedule_error.is_none(),
            Schedule::Pending => !punches_only && schedule_error.is_none() && punches_verified,
        };

        // A dated shift is enough for a local reminder. Keep sync verification separate.
        let offline = snapshot.can_remind_offline(now_ms, schedule_error, punch_error);
        self.alert_active = needs_reminder && (conclusive || offline);
        if self.alert_active {
            self.handled_window_lead_minutes = Some(clamped);
        }
        // Before the window, release the check so a retry delay cannot block entry.
        if conclusive || (offline && !needs_reminder) {
            self.check_pending = false;
            self.remaining_quick_retries = 0;
            self.next_quick_retry_ms = None;
            return;
        }

        let fatal = matches!(
            schedule_error,
            Some(DingTalkError::Authentication | DingTalkError::Denied | DingTalkError::MissingCLI)
        ) || matches!(
            punch_error,
            Some(DingTalkError::Authentication | DingTalkError::Denied | DingTalkError::MissingCLI)
        );
        if fatal {
            self.remaining_quick_retries = 0;
            self.next_quick_retry_ms = None;
        } else if self.remaining_quick_retries > 0 {
            self.remaining_quick_retries -= 1;
            self.next_quick_retry_ms = Some(now_ms + Self::QUICK_RETRY_DELAY_MS);
        } else {
            self.next_quick_retry_ms = None;
        }
    }
}
