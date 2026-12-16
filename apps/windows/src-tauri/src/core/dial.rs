use super::clock;
use super::model::{BreakInterval, Punch, Shift, Snapshot, Target};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MarkerStatus {
    Recorded,
    Pending,
    Due,
    Unverified,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DialMarker {
    pub time_ms: i64,
    pub status: MarkerStatus,
}

#[derive(Debug, Clone, PartialEq)]
pub struct AttendanceDialState {
    pub shift: Option<Shift>,
    pub breaks: Vec<BreakInterval>,
    pub end_target: Option<Target>,
    pub start: Option<DialMarker>,
    pub end: Option<DialMarker>,
    pub now_ms: i64,
}

impl AttendanceDialState {
    pub fn from_snapshot(snapshot: &Snapshot, now_ms: i64, punch_sync_failed: bool) -> Option<Self> {
        if snapshot.day != clock::day(now_ms) {
            return None;
        }
        if snapshot.shift().is_none() && snapshot.punches.is_empty() {
            return None;
        }
        let shift = snapshot.shift().cloned();
        let target = snapshot.target();
        let verified = snapshot.punches_checked_at_ms.is_some() && !punch_sync_failed;
        let start = Self::marker(
            snapshot.punches.get(&Punch::Start).copied(),
            shift.as_ref().map(|s| s.start_ms),
            now_ms,
            verified,
        );
        let end_time_ms = match target {
            Some(t) if t.source == super::model::TargetSource::Reference && verified => None,
            Some(t) => Some(t.time_ms),
            None => None,
        };
        let end = Self::marker(
            snapshot.punches.get(&Punch::End).copied(),
            end_time_ms,
            now_ms,
            verified,
        );

        Some(Self {
            shift,
            breaks: snapshot.break_periods.clone().unwrap_or_default(),
            end_target: target,
            start,
            end,
            now_ms,
        })
    }

    pub fn shift_progress(&self) -> Option<f64> {
        let shift = self.shift.as_ref()?;
        let effective_end = shift
            .end_ms
            .max(self.end_target.map(|t| t.time_ms).unwrap_or(shift.end_ms));
        let total = (effective_end - shift.start_ms) as f64;
        if total <= 0.0 {
            return None;
        }
        let ratio = (self.now_ms - shift.start_ms) as f64 / total;
        Some(ratio.clamp(0.0, 1.0))
    }

    fn marker(actual: Option<i64>, target: Option<i64>, now_ms: i64, verified: bool) -> Option<DialMarker> {
        if let Some(time_ms) = actual {
            return Some(DialMarker {
                time_ms,
                status: MarkerStatus::Recorded,
            });
        }
        let time_ms = target?;
        let status = if !verified {
            MarkerStatus::Unverified
        } else if now_ms >= time_ms {
            MarkerStatus::Due
        } else {
            MarkerStatus::Pending
        };
        Some(DialMarker { time_ms, status })
    }
}
