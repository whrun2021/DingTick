use super::clock;
use super::model::{Punch, Schedule, Snapshot, TargetSource};
use serde::Serialize;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StatisticsDay {
    pub day: String,
    pub start: Option<String>,
    pub start_ms: Option<i64>,
    pub rest_day: bool,
    pub end: Option<String>,
    pub end_next_day: bool,
    pub overtime_start_ms: Option<i64>,
    pub end_ms: Option<i64>,
    pub work: Option<i64>,
    pub overtime: Option<i64>,
    pub break_deducted: Option<i64>,
    pub issues: Vec<String>,
    pub status: String,
}

impl StatisticsDay {
    pub fn cached(snapshot: &Snapshot) -> Self {
        Self::from_history(snapshot, &snapshot.day, true)
    }

    pub fn from_history(snapshot: &Snapshot, today: &str, cached: bool) -> Self {
        // Partial cached records may have been saved before the end of a shift.
        let verified_after_day = snapshot.statistics_flags.is_some()
            && snapshot.punches_checked_at_ms.is_some_and(|t| clock::day(t) > snapshot.day);
        let through = if cached && !verified_after_day { &snapshot.day } else { today };
        let mut row = Self::from_snapshot(snapshot, through,
            snapshot.statistics_flags.clone().unwrap_or_default(), snapshot.statistics_planned_end_ms);
        if cached && row.status == "待补全" {
            row.status = "待确认".into();
        }
        row
    }

    pub fn from_snapshot(
        snapshot: &Snapshot,
        today: &str,
        mut issues: Vec<String>,
        planned_end: Option<i64>,
    ) -> Self {
        let start = snapshot.punches.get(&Punch::Start).copied();
        let end = snapshot.punches.get(&Punch::End).copied();
        let end_next_day = end.map(|ms| clock::day(ms) > snapshot.day).unwrap_or(false);
        let baseline_end = if snapshot.schedule == Schedule::Rest {
            start
        } else {
            snapshot
                .target()
                .filter(|t| t.source != TargetSource::Reference)
                .map(|t| t.time_ms)
                .or(planned_end)
        };
        let mut work = None;
        let mut overtime = None;
        let mut break_deducted = None;
        match (start, end) {
            (Some(a), Some(b)) if b > a => {
                issues.retain(|s| s != "缺卡");
                let mut elapsed = b - a;
                if let Some(mut intervals) = snapshot.break_periods.clone() {
                    intervals.sort();
                    let mut cursor = a;
                    let mut deducted = 0;
                    for period in intervals {
                        let overlap = (b.min(period.end_ms) - cursor.max(period.start_ms)).max(0);
                        elapsed -= overlap;
                        deducted += overlap;
                        cursor = cursor.max(period.end_ms);
                    }
                    break_deducted = Some(deducted / 1000);
                }
                work = Some(elapsed / 1000);
                overtime = baseline_end.map(|t| (b - t.max(a)).max(0) / 1000);
            }
            (Some(_), Some(_)) => issues.push("时间异常".into()),
            _ if snapshot.day.as_str() < today
                && (issues.iter().any(|s| s == "缺卡")
                    || (snapshot.schedule != Schedule::Rest
                        && (start.is_some() || end.is_some()))) =>
            {
                issues.retain(|s| s != "缺卡");
                issues.push(
                    match (start, end) {
                        (None, None) => "全天缺卡",
                        (None, _) => "缺上班卡",
                        _ => "缺下班卡",
                    }
                    .into(),
                );
            }
            _ => {}
        }
        let status = if !issues.is_empty() {
            issues.join(" · ")
        } else if work.is_some() {
            "已完成".into()
        } else if snapshot.schedule == Schedule::Rest {
            "休息".into()
        } else if start.is_some() || end.is_some() {
            "待补全".into()
        } else {
            "无记录".into()
        };
        Self {
            day: snapshot.day.clone(),
            start_ms: start,
            rest_day: snapshot.schedule == Schedule::Rest,
            start: start.map(|ms| clock::time(ms, true)),
            end: end.map(|ms| clock::time(ms, true)),
            end_next_day,
            overtime_start_ms: baseline_end,
            end_ms: end,
            work,
            overtime,
            break_deducted,
            issues,
            status,
        }
    }
}
