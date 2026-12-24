use serde_json::{Map, Value};
use std::collections::{BTreeMap, BTreeSet};

use super::clock;
use super::model::{Account, BreakInterval, DingTalkError, Punch, Schedule, Shift, Snapshot};

pub fn accounts(data: &[u8]) -> Result<Vec<Account>, DingTalkError> {
    let root = parse_json(data)?;
    let mut result = Vec::new();
    fn visit(value: &Value, accounts: &mut Vec<Account>) {
        match value {
            Value::Array(items) => {
                for item in items {
                    visit(item, accounts);
                }
            }
            Value::Object(row) => {
                if let Some(id) = value_as_string(row.get("profile")) {
                    let org = value_as_string(row.get("corpName"));
                    let name = value_as_string(row.get("userName"));
                    if let Some(account) = Account::parse(&id, org.as_deref(), name.as_deref()) {
                        if !accounts.iter().any(|existing| existing.id == id) {
                            accounts.push(account);
                        }
                    }
                }
                for key in ["profiles", "result", "data"] {
                    if let Some(child) = row.get(key) {
                        visit(child, accounts);
                    }
                }
            }
            _ => {}
        }
    }
    visit(&root, &mut result);
    Ok(result)
}

pub fn confirmed_logout(data: &[u8]) -> bool {
    let Ok(Value::Object(root)) = parse_json(data) else {
        return false;
    };
    let status = root
        .get("data")
        .and_then(Value::as_object)
        .or_else(|| root.get("result").and_then(Value::as_object))
        .unwrap_or(&root);

    let authenticated_false = status.get("authenticated").and_then(Value::as_bool) == Some(false);
    let reason_empty = value_as_string(status.get("reason"))
        .map(|s| s.is_empty())
        .unwrap_or(true);
    let verification = value_as_string(status.get("verification")).unwrap_or_default();
    authenticated_false && reason_empty && !matches!(verification.as_str(), "unknown" | "not_checked")
}

pub fn has_business_error(data: &[u8]) -> bool {
    let Ok(Value::Object(root)) = serde_json::from_slice::<Value>(data) else {
        return false;
    };
    let candidates = [
        Some(&root),
        root.get("data").and_then(Value::as_object),
        root.get("result").and_then(Value::as_object),
    ];
    for obj in candidates.into_iter().flatten() {
        if obj.get("ok").and_then(Value::as_bool) == Some(false)
            || obj.get("success").and_then(Value::as_bool) == Some(false)
        {
            return true;
        }
        if let Some(err) = obj.get("error") {
            if !err.is_null() && value_as_string(Some(err)).as_deref() != Some("") {
                return true;
            }
        }
        if let Some(code_val) = first(obj, &["errcode", "errCode", "errorCode", "dingOpenErrcode"]) {
            if let Some(code) = value_as_string(Some(code_val)) {
                if code != "0" {
                    return true;
                }
            }
        }
    }
    false
}

pub fn schedule(data: &[u8], user_id: &str, day: &str) -> Result<Schedule, DingTalkError> {
    if data.iter().all(|b| matches!(b, 9 | 10 | 13 | 32)) {
        return Ok(Schedule::Pending);
    }
    let root = parse_json(data)?;
    Ok(schedule_for_day(&root, user_id, day, false))
}

pub fn upcoming_schedules(
    data: &[u8],
    account: &Account,
    days: &[String],
    checked_at_ms: i64,
) -> Result<Vec<Snapshot>, DingTalkError> {
    let root = parse_json(data)?;
    let mut upcoming = Vec::new();
    for day in days {
        let schedule = schedule_for_day(&root, &account.user_id, day, true);
        if schedule != Schedule::Pending {
            let mut snapshot = Snapshot::new(&account.id, day);
            snapshot.schedule = schedule;
            snapshot.schedule_checked_at_ms = Some(checked_at_ms);
            upcoming.push(snapshot);
        }
    }
    Ok(upcoming)
}

fn schedule_for_day(root: &Value, user_id: &str, day: &str, require_date: bool) -> Schedule {
    let mut starts = BTreeSet::new();
    let mut ends = BTreeSet::new();
    let mut adjustments = BTreeSet::new();
    let mut class_ids = BTreeSet::new();
    let mut explicit_rest = false;

    rows(root, user_id, day, require_date, None, &mut |row, keyed_punch| {
        if let Some(rest) = first(row, &["isRest", "rest", "isRestDay"]) {
            let val = value_as_string(Some(rest))
                .unwrap_or_default()
                .to_lowercase();
            if matches!(val.as_str(), "true" | "1" | "yes" | "y") {
                explicit_rest = true;
                return;
            }
        }
        if let Some(id) = value_as_string(first(row, &["classId"])) {
            if let Ok(num) = id.parse::<i64>() {
                if num > 0 {
                    class_ids.insert(num.to_string());
                }
            }
        }
        let Some(punch) = extract_punch(row, keyed_punch) else {
            return;
        };
        let Some(planned) = extract_time(first(row, &["checkDateTime", "planCheckTime"]), day) else {
            return;
        };
        match punch {
            Punch::Start => {
                starts.insert(planned);
            }
            Punch::End => {
                ends.insert(planned);
                if let Some(changed) = extract_time(first(row, &["changedCheckTime"]), day) {
                    adjustments.insert(changed);
                }
            }
        }
    });

    if starts.is_empty() && ends.is_empty() {
        return if explicit_rest { Schedule::Rest } else { Schedule::Pending };
    }
    if explicit_rest || starts.len() != 1 || ends.len() != 1 || adjustments.len() > 1 {
        return Schedule::Pending;
    }
    let start_ms = *starts.iter().next().unwrap();
    let end_ms = *ends.iter().next().unwrap();
    if start_ms >= end_ms {
        return Schedule::Pending;
    }
    let adjusted_end_ms = adjustments
        .into_iter()
        .next()
        .filter(|&adj| adj > start_ms);
    let class_id = if class_ids.len() == 1 {
        class_ids.into_iter().next()
    } else {
        None
    };

    Schedule::Work(Shift {
        start_ms,
        end_ms,
        adjusted_end_ms,
        class_id,
    })
}

pub fn breaks(data: &[u8], class_id: &str, day: &str) -> Result<Vec<BreakInterval>, DingTalkError> {
    let root = parse_json(data)?;
    let Some(envelope) = root.as_object() else {
        return Err(DingTalkError::UnexpectedResponse);
    };
    let Some(result) = envelope.get("result").and_then(Value::as_object) else {
        return Err(DingTalkError::UnexpectedResponse);
    };
    let Some(shift) = result.get("shiftVO").and_then(Value::as_object) else {
        return Err(DingTalkError::UnexpectedResponse);
    };
    let Some(sections) = shift.get("sections").and_then(Value::as_array) else {
        return Err(DingTalkError::UnexpectedResponse);
    };
    if sections.is_empty() {
        return Err(DingTalkError::UnexpectedResponse);
    }
    if let Some(returned_id) = value_as_string(shift.get("id").or_else(|| shift.get("classId"))) {
        if returned_id != class_id {
            return Err(DingTalkError::UnexpectedResponse);
        }
    }

    let mut periods = BTreeSet::new();
    for section in sections {
        let Some(sec_obj) = section.as_object() else {
            return Err(DingTalkError::UnexpectedResponse);
        };
        let Some(rests_val) = sec_obj.get("rests") else {
            continue;
        };
        if rests_val.is_null() {
            continue;
        }
        let Some(marks) = rests_val.as_array() else {
            return Err(DingTalkError::UnexpectedResponse);
        };
        let mut endpoints: Vec<(Punch, i64)> = Vec::with_capacity(marks.len());
        for mark in marks {
            let Some(row) = mark.as_object() else {
                return Err(DingTalkError::UnexpectedResponse);
            };
            let Some(kind) = extract_punch(row, None) else {
                return Err(DingTalkError::UnexpectedResponse);
            };
            let Some(raw_val) = value_as_string(first(row, &["checkTime"])) else {
                return Err(DingTalkError::UnexpectedResponse);
            };
            let Some(ms) = template_time(&raw_val, day) else {
                return Err(DingTalkError::UnexpectedResponse);
            };
            endpoints.push((kind, ms));
        }
        endpoints.sort_by_key(|e| e.1);
        if endpoints.len() % 2 != 0 {
            return Err(DingTalkError::UnexpectedResponse);
        }
        for pair in endpoints.chunks_exact(2) {
            let (begin, end) = (pair[0], pair[1]);
            if begin.0 != Punch::Start || end.0 != Punch::End || begin.1 >= end.1 {
                return Err(DingTalkError::UnexpectedResponse);
            }
            periods.insert(BreakInterval {
                start_ms: begin.1,
                end_ms: end.1,
            });
        }
    }

    Ok(periods.into_iter().collect())
}

pub fn punches(data: &[u8], user_id: &str, day: &str) -> Result<BTreeMap<Punch, i64>, DingTalkError> {
    Ok(punch_result(data, user_id, day, day)?.punches)
}

pub struct PunchResult {
    pub punches: BTreeMap<Punch, i64>,
    pub flags: Vec<String>,
    pub planned_end: Option<i64>,
}

pub fn statistics_week(
    data: &[u8],
    account: &Account,
    first_ms: i64,
    last_ms: i64,
    today: &str,
    cached: &[Snapshot],
    requested_at_ms: i64,
) -> Result<Vec<Snapshot>, DingTalkError> {
    let mut week = Vec::new();
    let mut at = first_ms;
    while at <= last_ms {
        let day = clock::day(at);
        let result = punch_result(data, &account.user_id, &day, today)?;
        let mut snap = cached.iter()
            .find(|s| s.account_id == account.id && s.day == day).cloned()
            .unwrap_or_else(|| Snapshot::new(&account.id, day));
        snap.punches.extend(result.punches);
        snap.punches_checked_at_ms = Some(requested_at_ms);
        snap.statistics_flags = Some(result.flags);
        snap.statistics_planned_end_ms = result.planned_end.or(snap.statistics_planned_end_ms);
        week.push(snap);
        at += 86_400_000;
    }
    Ok(week)
}

pub fn punch_result(data: &[u8], user_id: &str, day: &str, today: &str) -> Result<PunchResult, DingTalkError> {
    let root = parse_json(data)?;
    let mut flags = BTreeSet::new();
    let mut targets = BTreeSet::new();
    let Some(records) = root
        .as_object()
        .and_then(|o| o.get("data"))
        .and_then(Value::as_object)
        .and_then(|d| d.get("records"))
        .and_then(Value::as_array)
    else {
        return Err(DingTalkError::UnexpectedResponse);
    };

    let mut map: BTreeMap<Punch, i64> = BTreeMap::new();
    for item in records {
        let Some(row) = item.as_object() else {
            continue;
        };
        if value_as_string(first(row, &["userId"])).as_deref() != Some(user_id) {
            continue;
        }
        let Some(work_date) = value_as_string(first(row, &["workDate"])) else {
            continue;
        };
        if clock::parse_absolute(&work_date).map(clock::day).as_deref() != Some(day) {
            continue;
        }
        let Some(punch) = extract_punch(row, None) else {
            continue;
        };
        let time_result = value_as_string(first(row, &["timeResult"]))
            .unwrap_or_default()
            .to_lowercase();
        if punch == Punch::End {
            if let Some(target) = extract_time_with_overnight(first(row, &["baseCheckTime", "planCheckTime"]), day, true) {
                targets.insert(target);
            }
        }
        let flag = match time_result.as_str() {
            "late" | "seriouslate" => Some("迟到"),
            "early" => Some("早退"),
            "absenteeism" if day < today => Some("旷工"),
            "notsigned" if day < today => Some("缺卡"),
            _ => None,
        };
        if let Some(flag) = flag {
            flags.insert(flag.to_string());
        }
        if time_result == "notsigned" {
            continue;
        }
        let Some(actual) = extract_time_with_overnight(first(row, &["userCheckTime", "actualCheckTime"]), day, punch == Punch::End) else {
            continue;
        };
        if time_result == "absenteeism" {
            let valid_id = value_as_string(first(row, &["recordId"]))
                .and_then(|s| s.parse::<i64>().ok())
                .map(|v| v > 0)
                .unwrap_or(false);
            if !valid_id {
                continue;
            }
        }
        map.entry(punch)
            .and_modify(|existing| {
                *existing = match punch {
                    Punch::Start => (*existing).min(actual),
                    Punch::End => (*existing).max(actual),
                };
            })
            .or_insert(actual);
    }

    Ok(PunchResult {
        punches: map,
        flags: flags.into_iter().collect(),
        planned_end: if targets.len() == 1 { targets.first().copied() } else { None },
    })
}

fn template_time(value: &str, day: &str) -> Option<i64> {
    if let Ok(ms) = value.parse::<f64>() {
        if (0.0..86_400_000.0).contains(&ms) {
            let time_str = clock::time(ms.round() as i64, true);
            return clock::date_on_day(&time_str, day);
        }
    }
    extract_time_str(value, day)
}

fn rows(
    value: &Value,
    user_id: &str,
    day: &str,
    require_date: bool,
    keyed_punch: Option<Punch>,
    use_fn: &mut dyn FnMut(&Map<String, Value>, Option<Punch>),
) {
    match value {
        Value::Array(items) => {
            for item in items {
                rows(item, user_id, day, require_date, keyed_punch, use_fn);
            }
        }
        Value::Object(row) => {
            if let Some(user) = value_as_string(first(row, &["userId", "userid", "staffId"])) {
                if user != user_id {
                    return;
                }
            }
            let work_date = value_as_string(first(
                row,
                &["workDate", "workDay", "scheduleDate", "attendanceDate"],
            ));
            if let Some(date) = work_date.as_deref() {
                if clock::parse_absolute(date).map(clock::day).as_deref() != Some(day) {
                    return;
                }
            }
            // In a range query a bare time or rest flag must never be applied to every date.
            let needs_date = require_date && work_date.is_none();
            if !needs_date || value_as_string(first(row, &["checkDateTime", "planCheckTime"]))
                .and_then(|v| clock::parse_absolute(&v)).map(clock::day).as_deref() == Some(day)
            {
                use_fn(row, keyed_punch);
            }
            for (key, child) in row {
                if child.is_array() || child.is_object() {
                    let next_punch = Punch::from_raw(key).or(keyed_punch);
                    rows(child, user_id, day, needs_date, next_punch, use_fn);
                }
            }
        }
        _ => {}
    }
}

fn parse_json(data: &[u8]) -> Result<Value, DingTalkError> {
    let root: Value = serde_json::from_slice(data).map_err(|_| DingTalkError::UnexpectedResponse)?;
    if !matches!(root, Value::Object(_) | Value::Array(_) | Value::Null) || has_business_error(data)
    {
        return Err(DingTalkError::UnexpectedResponse);
    }
    Ok(root)
}

fn extract_punch(row: &Map<String, Value>, fallback: Option<Punch>) -> Option<Punch> {
    if let Some(kind) = value_as_string(first(row, &["checkType", "checkTimeType"])) {
        return Punch::from_raw(&kind);
    }
    fallback
}

fn extract_time(value: Option<&Value>, day: &str) -> Option<i64> {
    extract_time_with_overnight(value, day, false)
}

fn extract_time_with_overnight(value: Option<&Value>, day: &str, allow_next_morning: bool) -> Option<i64> {
    let s = value_as_string(value)?;
    extract_time_str_with_overnight(&s, day, allow_next_morning)
}

fn extract_time_str(value: &str, day: &str) -> Option<i64> {
    extract_time_str_with_overnight(value, day, false)
}

fn extract_time_str_with_overnight(value: &str, day: &str, allow_next_morning: bool) -> Option<i64> {
    let ms = clock::parse_absolute(value).or_else(|| clock::date_on_day(value, day))?;
    if clock::day(ms) == day {
        return Some(ms);
    }
    if allow_next_morning {
        if let Some(day_start) = clock::date_on_day("00:00", day) {
            let offset = ms - day_start;
            if (86_400_000..36 * 3_600_000).contains(&offset) {
                return Some(ms);
            }
        }
    }
    None
}

fn first<'a>(row: &'a Map<String, Value>, keys: &[&str]) -> Option<&'a Value> {
    for &key in keys {
        let mut snake = String::with_capacity(key.len() + 4);
        for ch in key.chars() {
            if ch.is_uppercase() {
                snake.push('_');
                for lc in ch.to_lowercase() {
                    snake.push(lc);
                }
            } else {
                snake.push(ch);
            }
        }
        for spelling in [key, snake.as_str()] {
            if let Some(val) = row.get(spelling) {
                if !val.is_null() && value_as_string(Some(val)).as_deref() != Some("") {
                    return Some(val);
                }
            }
        }
    }
    None
}

fn value_as_string(value: Option<&Value>) -> Option<String> {
    let val = value?;
    match val {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(n.to_string()),
        Value::Bool(b) => Some(if *b { "true" } else { "false" }.to_string()),
        _ => None,
    }
}
