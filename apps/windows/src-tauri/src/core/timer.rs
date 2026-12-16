use serde::{Deserialize, Serialize};

use super::clock;
use super::model::{Punch, Schedule, Snapshot, TargetSource};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "phase", rename_all = "camelCase")]
pub enum AttendanceTimer {
    Disconnected,
    Pending,
    Rest,
    BeforeStart {
        seconds: i64,
    },
    StartDue,
    FlexibleStart {
        seconds: i64,
    },
    PastFlexibleStart {
        seconds: i64,
    },
    BeforeEnd {
        seconds: i64,
        source: TargetSource,
    },
    NeedsEndConfirmation,
    EndDue,
    Overtime {
        seconds: i64,
    },
    Completed {
        #[serde(rename = "punchMs")]
        punch_ms: i64,
        overtime: Option<i64>,
    },
}

impl AttendanceTimer {
    pub fn from_snapshot(snapshot: Option<&Snapshot>, now_ms: i64) -> Self {
        let Some(snapshot) = snapshot else {
            return Self::Disconnected;
        };
        if snapshot.day != clock::day(now_ms) {
            return Self::Pending;
        }
        let target = snapshot.target();
        let confirmed_end_ms = target.and_then(|t| {
            if t.source == TargetSource::Reference {
                None
            } else {
                Some(t.time_ms)
            }
        });

        if let Some(&punch_ms) = snapshot.punches.get(&Punch::End) {
            let overtime = confirmed_end_ms.map(|end_ms| ((punch_ms - end_ms) / 1000).max(0));
            return Self::Completed { punch_ms, overtime };
        }
        if snapshot.schedule == Schedule::Rest {
            return Self::Rest;
        }
        let (Some(shift), Some(target)) = (snapshot.shift(), target) else {
            return Self::Pending;
        };

        if now_ms >= target.time_ms {
            if confirmed_end_ms.is_none() {
                Self::NeedsEndConfirmation
            } else {
                let elapsed = (now_ms - target.time_ms) / 1000;
                if elapsed == 0 {
                    Self::EndDue
                } else {
                    Self::Overtime { seconds: elapsed }
                }
            }
        } else if snapshot.punches.contains_key(&Punch::Start) {
            let remaining = clock::ceil_seconds(target.time_ms - now_ms);
            Self::BeforeEnd {
                seconds: remaining,
                source: target.source,
            }
        } else if now_ms < shift.start_ms {
            Self::BeforeStart {
                seconds: clock::ceil_seconds(shift.start_ms - now_ms),
            }
        } else {
            let elapsed = (now_ms - shift.start_ms) / 1000;
            let flexible_seconds = (shift.flexible_until_ms() - shift.start_ms) / 1000;
            if elapsed == 0 {
                Self::StartDue
            } else if elapsed <= flexible_seconds {
                Self::FlexibleStart { seconds: elapsed }
            } else {
                Self::PastFlexibleStart { seconds: elapsed }
            }
        }
    }

    pub fn title(&self) -> &'static str {
        match self {
            Self::Disconnected => "未连接钉钉",
            Self::Pending => "待同步",
            Self::Rest => "休息",
            Self::BeforeStart { .. } => "距上班",
            Self::StartDue => "上班到点",
            Self::FlexibleStart { .. } => "已过上班卡点",
            Self::PastFlexibleStart { .. } => "已超过弹性时段",
            Self::BeforeEnd { .. } => "距下班",
            Self::NeedsEndConfirmation => "待核对",
            Self::EndDue => "下班到点",
            Self::Overtime { .. } => "加班中",
            Self::Completed { .. } => "已打卡",
        }
    }

    pub fn shows_end_basis(&self) -> bool {
        matches!(
            self,
            Self::BeforeEnd { .. }
                | Self::NeedsEndConfirmation
                | Self::EndDue
                | Self::Overtime { .. }
                | Self::Completed { .. }
        )
    }

    pub fn time_text(&self) -> Option<String> {
        match self {
            Self::BeforeStart { seconds }
            | Self::FlexibleStart { seconds }
            | Self::PastFlexibleStart { seconds }
            | Self::Overtime { seconds } => Some(clock::duration(*seconds)),
            Self::BeforeEnd { seconds, source } => {
                let prefix = if *source == TargetSource::Reference {
                    "≈ "
                } else {
                    ""
                };
                Some(format!("{prefix}{}", clock::duration(*seconds)))
            }
            Self::StartDue | Self::EndDue => Some("00:00:00".to_string()),
            Self::Disconnected | Self::Pending | Self::Rest | Self::NeedsEndConfirmation | Self::Completed { .. } => {
                None
            }
        }
    }

    pub fn phase_key(&self) -> &'static str {
        match self {
            Self::Disconnected => "disconnected",
            Self::Pending => "pending",
            Self::Rest => "rest",
            Self::BeforeStart { .. } => "beforeStart",
            Self::StartDue => "startDue",
            Self::FlexibleStart { .. } => "flexibleStart",
            Self::PastFlexibleStart { .. } => "pastFlexibleStart",
            Self::BeforeEnd { .. } => "beforeEnd",
            Self::NeedsEndConfirmation => "needsEndConfirmation",
            Self::EndDue => "endDue",
            Self::Overtime { .. } => "overtime",
            Self::Completed { .. } => "completed",
        }
    }

    pub fn accessibility_text(&self) -> String {
        match self {
            Self::BeforeStart { seconds } => format!("距上班还有{}", Self::spoken_duration(*seconds)),
            Self::StartDue => "已到上班卡点，计时归零".to_string(),
            Self::FlexibleStart { seconds } => {
                format!("已过上班卡点{}，仍在弹性时段内", Self::spoken_duration(*seconds))
            }
            Self::PastFlexibleStart { seconds } => {
                format!("已过上班卡点{}，已超过弹性时段", Self::spoken_duration(*seconds))
            }
            Self::BeforeEnd { seconds, source } => {
                let prefix = if *source == TargetSource::Reference {
                    "暂估距下班还有"
                } else {
                    "距下班还有"
                };
                format!("{prefix}{}", Self::spoken_duration(*seconds))
            }
            Self::NeedsEndConfirmation => "下班卡点待核对".to_string(),
            Self::EndDue => "已到下班卡点，计时归零".to_string(),
            Self::Overtime { seconds } => format!("已加班{}", Self::spoken_duration(*seconds)),
            Self::Completed { .. } => "下班已打卡".to_string(),
            _ => self.title().to_string(),
        }
    }

    fn spoken_duration(seconds: i64) -> String {
        let s = seconds.max(0);
        let hours = s / 3600;
        let minutes = (s / 60) % 60;
        let remainder = s % 60;
        let mut out = String::new();
        if hours > 0 {
            out.push_str(&format!("{hours}小时"));
        }
        if minutes > 0 {
            out.push_str(&format!("{minutes}分钟"));
        }
        if remainder > 0 || (hours + minutes == 0) {
            out.push_str(&format!("{remainder}秒"));
        }
        out
    }
}
