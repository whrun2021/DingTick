use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use super::clock;
use super::model::{Account, DingTalkError, Snapshot};
use super::response::has_business_error;
use super::statistics::StatisticsDay;

pub const FORECAST_PLACEHOLDER_REASON: &str = "（预演占位）";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OvertimeRuleSource {
    Enterprise,
    Partial,
    Default,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OvertimeRoundType {
    Floor,
    Ceil,
    Round,
    None,
}

impl OvertimeRoundType {
    pub fn parse(raw: Option<&str>) -> Self {
        match raw.map(|s| s.trim().to_lowercase()).as_deref() {
            Some("floor" | "down" | "round_down" | "rounddown" | "0") => Self::Floor,
            Some("ceil" | "up" | "round_up" | "roundup" | "1") => Self::Ceil,
            Some("round" | "nearest" | "half_up" | "halfup" | "2") => Self::Round,
            Some("none" | "exact" | "off") => Self::None,
            _ => Self::Floor,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeSkipFrame {
    pub start_time: String,
    pub end_time: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeDurationRule {
    pub enable_after_off_duty: bool,
    pub start_time: i64,
    pub skip_time_by_frames: Vec<OvertimeSkipFrame>,
    pub round_type: OvertimeRoundType,
    pub step_value: f64,
    pub overtime_redress_by: String,
}

impl Default for OvertimeDurationRule {
    fn default() -> Self {
        Self {
            enable_after_off_duty: true,
            start_time: 30,
            skip_time_by_frames: Vec::new(),
            round_type: OvertimeRoundType::Floor,
            step_value: 0.5,
            overtime_redress_by: "vacation".to_string(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeRule {
    pub source: OvertimeRuleSource,
    pub work_day: OvertimeDurationRule,
    pub rest_day: OvertimeDurationRule,
    pub holiday: OvertimeDurationRule,
}

impl OvertimeRule {
    pub fn fallback() -> Self {
        Self {
            source: OvertimeRuleSource::Default,
            work_day: OvertimeDurationRule::default(),
            rest_day: OvertimeDurationRule::default(),
            holiday: OvertimeDurationRule::default(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeDurationBreakdown {
    pub raw_minutes: i64,
    pub skipped_minutes: i64,
    pub effective_minutes: i64,
    pub rounded_hours: f64,
    pub meets_threshold: bool,
    pub deducted_frames: Vec<OvertimeSkipFrame>,
}

impl OvertimeDurationBreakdown {
    pub fn formatted_hours(&self) -> String {
        if (self.rounded_hours - self.rounded_hours.floor()).abs() < 0.001 {
            return format!("{:.1}h", self.rounded_hours);
        }
        let one_dec = (self.rounded_hours * 10.0).round() / 10.0;
        if (self.rounded_hours - one_dec).abs() < 0.001 {
            return format!("{:.1}h", one_dec);
        }
        format!("{:.2}h", self.rounded_hours)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppliedOvertimeRecord {
    pub start_ms: i64,
    pub end_ms: i64,
    pub day: String,
    pub instance_id: String,
    pub status: String,
    pub title: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeCandidate {
    pub day: String,
    pub start_ms: i64,
    pub end_ms: i64,
    pub start_text: String,
    pub end_text: String,
    pub is_overnight: bool,
    pub is_live_ongoing: bool,
    pub breakdown: OvertimeDurationBreakdown,
    pub applied_record: Option<AppliedOvertimeRecord>,
}

pub fn calculate_duration(
    raw_start_ms: i64,
    raw_end_ms: i64,
    rule: &OvertimeDurationRule,
) -> OvertimeDurationBreakdown {
    let start_ms = clock::truncate_to_minute_ms(raw_start_ms);
    let end_ms = clock::truncate_to_minute_ms(raw_end_ms);
    if end_ms <= start_ms || end_ms.saturating_sub(start_ms) > 31 * 86_400_000 {
        return OvertimeDurationBreakdown {
            raw_minutes: 0,
            skipped_minutes: 0,
            effective_minutes: 0,
            rounded_hours: 0.0,
            meets_threshold: false,
            deducted_frames: Vec::new(),
        };
    }

    let raw_minutes = ((end_ms - start_ms) / 60_000).max(0);
    let meets_threshold = raw_minutes >= rule.start_time.max(0);

    let mut frame_intervals: Vec<(i64, i64, OvertimeSkipFrame)> = Vec::new();
    let start_day = clock::day(start_ms);
    let end_day = clock::day(end_ms);
    if let (Some(start_midnight), Some(end_midnight)) = (
        clock::date_on_day("00:00", &start_day),
        clock::date_on_day("00:00", &end_day),
    ) {
        let mut cursor_day = start_midnight - 86_400_000;
        while cursor_day <= end_midnight {
            let day_key = clock::day(cursor_day);
            for frame in &rule.skip_time_by_frames {
                if let (Some(fs), Some(raw_fe)) = (
                    clock::date_on_day(&frame.start_time, &day_key),
                    clock::date_on_day(&frame.end_time, &day_key),
                ) {
                    if raw_fe == fs {
                        continue;
                    }
                    let fe = if raw_fe > fs { raw_fe } else { raw_fe + 86_400_000 };
                    if fe > start_ms && fs < end_ms {
                        frame_intervals.push((fs, fe, frame.clone()));
                    }
                }
            }
            cursor_day += 86_400_000;
        }
    }

    frame_intervals.sort_by_key(|item| item.0);
    let mut merge_cursor = start_ms;
    let mut skipped_ms: i64 = 0;
    let mut deducted_frames: Vec<OvertimeSkipFrame> = Vec::new();
    for (fs, fe, frame) in frame_intervals {
        let clipped_start = merge_cursor.max(fs);
        let clipped_end = end_ms.min(fe);
        if clipped_end > clipped_start {
            skipped_ms += clipped_end - clipped_start;
            if !deducted_frames.contains(&frame) {
                deducted_frames.push(frame);
            }
        }
        merge_cursor = merge_cursor.max(fe);
    }

    let skipped_minutes = (skipped_ms / 60_000).max(0);
    let effective_minutes = (raw_minutes - skipped_minutes).max(0);
    let rounded_hours = round_hours(effective_minutes, rule);

    OvertimeDurationBreakdown {
        raw_minutes,
        skipped_minutes,
        effective_minutes,
        rounded_hours,
        meets_threshold,
        deducted_frames,
    }
}

fn round_hours(effective_minutes: i64, rule: &OvertimeDurationRule) -> f64 {
    if effective_minutes <= 0 {
        return 0.0;
    }
    let step_value = if rule.step_value > 0.0 {
        rule.step_value
    } else {
        0.5
    };
    let step_minutes = step_value * 60.0;
    if step_minutes <= 0.0 || rule.round_type == OvertimeRoundType::None {
        return ((effective_minutes as f64 / 60.0) * 100.0).round() / 100.0;
    }
    let steps = effective_minutes as f64 / step_minutes;
    let val = match rule.round_type {
        OvertimeRoundType::Floor => (steps + 1e-9).floor() * step_value,
        OvertimeRoundType::Ceil => (steps - 1e-9).ceil() * step_value,
        OvertimeRoundType::Round => steps.round() * step_value,
        OvertimeRoundType::None => effective_minutes as f64 / 60.0,
    };
    (val * 100.0).round() / 100.0
}

pub fn collect_candidates(
    days: &[StatisticsDay],
    today_snapshot: Option<&Snapshot>,
    now_ms: i64,
    rule: &OvertimeRule,
    applied_by_day: &BTreeMap<String, AppliedOvertimeRecord>,
) -> Vec<OvertimeCandidate> {
    let mut by_day = BTreeMap::new();
    // A successful week read is authoritative, even when it reports a missing punch.
    // Never overwrite an actual end with an older live snapshot or with the clock.
    let today = clock::day(now_ms);
    let live = today_snapshot
        .filter(|s| s.day == today && !days.iter().any(|d| d.day == today))
        .map(|s| StatisticsDay::from_snapshot(s, &today, vec![], None));
    for item in days.iter().chain(live.iter()) {
        let (Some(ot_start), Some(arrival)) = (item.overtime_start_ms, item.start_ms) else {
            continue;
        };
        let is_live = item.end_ms.is_none();
        if (is_live && (item.day != today || item.rest_day))
            || item
                .issues
                .iter()
                .any(|s| s.contains("缺") || s.contains("时间异常"))
        {
            continue;
        }
        let start_ms = clock::truncate_to_minute_ms(ot_start.max(arrival));
        let end_ms = clock::truncate_to_minute_ms(item.end_ms.unwrap_or(now_ms));
        let active = if item.rest_day {
            &rule.rest_day
        } else {
            &rule.work_day
        };
        let breakdown = calculate_duration(start_ms, end_ms, active);
        if !breakdown.meets_threshold || breakdown.rounded_hours <= 0.0 {
            continue;
        }
        by_day.insert(
            item.day.clone(),
            OvertimeCandidate {
                day: item.day.clone(),
                start_ms,
                end_ms,
                start_text: clock::format_date_time(start_ms),
                end_text: clock::format_date_time(end_ms),
                is_overnight: clock::day(end_ms) > clock::day(start_ms),
                is_live_ongoing: is_live,
                breakdown,
                applied_record: applied_by_day.get(&item.day).cloned(),
            },
        );
    }

    let mut list: Vec<_> = by_day.into_values().collect();
    list.sort_by(|a, b| b.day.cmp(&a.day));
    list
}

// MARK: - Template, Schema, Draft, Forecast

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OvertimeTemplateSource {
    Attendance,
    OaSearch,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeTemplate {
    pub process_code: String,
    pub name: String,
    pub source: OvertimeTemplateSource,
    pub submit_url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeDateRangeSpec {
    pub table_label: Option<String>,
    pub start_label: String,
    pub end_label: String,
    pub format: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeSelectField {
    pub id: String,
    pub label: String,
    pub required: bool,
    pub options: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeTextFieldSpec {
    pub id: String,
    pub label: String,
    pub placeholder: Option<String>,
    pub required: bool,
    pub is_multiline: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeFormSchema {
    pub process_code: String,
    pub name: String,
    pub is_full_support: bool,
    pub degraded_reasons: Vec<String>,
    pub date_range: Option<OvertimeDateRangeSpec>,
    pub select_fields: Vec<OvertimeSelectField>,
    pub reason_field: Option<OvertimeTextFieldSpec>,
    pub extra_text_fields: Vec<OvertimeTextFieldSpec>,
}

impl OvertimeFormSchema {
    pub fn default_select_values(
        &self,
        rule: &OvertimeDurationRule,
        is_holiday: bool,
    ) -> BTreeMap<String, String> {
        let mut values = BTreeMap::new();
        for field in &self.select_fields {
            if field.options.is_empty() {
                continue;
            }
            let label = field.label.as_str();
            if label.contains("法定假日") || label.contains("节假日") || label.contains("假日") {
                let target = if is_holiday { "是" } else { "否" };
                if let Some(exact) = field.options.iter().find(|o| o.as_str() == target) {
                    values.insert(field.label.clone(), exact.clone());
                    continue;
                }
            }
            if label.contains("核算")
                || label.contains("补偿")
                || label.contains("结算")
                || label.contains("折算")
            {
                let redress = rule.overtime_redress_by.to_lowercase();
                let preferred: &[&str] = if redress.contains("money") || redress.contains("salary")
                {
                    &["加班费", "工资", "薪资"]
                } else if redress.contains("vacation") || redress.contains("rest") {
                    &["调休", "补休", "休假"]
                } else {
                    continue;
                };
                if let Some(matched) = field
                    .options
                    .iter()
                    .find(|opt| preferred.iter().any(|kw| opt.contains(kw)))
                {
                    values.insert(field.label.clone(), matched.clone());
                    continue;
                }
            }
        }
        values
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeDraft {
    pub day: String,
    pub start_text: String,
    pub end_text: String,
    #[serde(default)]
    pub select_values: BTreeMap<String, String>,
    #[serde(default)]
    pub extra_text_values: BTreeMap<String, String>,
    #[serde(default)]
    pub reason: String,
}

impl OvertimeDraft {
    pub fn prefilled(
        candidate: &OvertimeCandidate,
        schema: &OvertimeFormSchema,
        rule: &OvertimeRule,
    ) -> Self {
        Self {
            day: candidate.day.clone(),
            start_text: candidate.start_text.clone(),
            end_text: candidate.end_text.clone(),
            select_values: schema.default_select_values(&rule.work_day, false),
            extra_text_values: BTreeMap::new(),
            reason: String::new(),
        }
    }

    pub fn parsed_interval(&self) -> Option<(i64, i64)> {
        if ![16, 19].contains(&self.start_text.trim().len())
            || ![16, 19].contains(&self.end_text.trim().len())
        {
            return None;
        }
        let start = clock::parse_absolute(self.start_text.trim())?;
        let end = clock::parse_absolute(self.end_text.trim())?;
        let (a, b) = (
            clock::truncate_to_minute_ms(start),
            clock::truncate_to_minute_ms(end),
        );
        (a < b && b - a <= 31 * 86_400_000).then_some((a, b))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OvertimeNodeKind {
    Approval,
    Cc,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeForecastNode {
    pub activity_id: String,
    pub name: String,
    pub kind: OvertimeNodeKind,
    pub target_select: bool,
    pub required: bool,
    pub actors: Vec<String>,
}

impl OvertimeForecastNode {
    pub fn is_required_self_select(&self) -> bool {
        self.target_select && self.required
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeForecast {
    pub success: bool,
    pub nodes: Vec<OvertimeForecastNode>,
    pub has_required_self_select: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OvertimeValidationError {
    DegradedSchema(Vec<String>),
    MissingDateRange,
    InvalidTimeRange,
    EmptyReason,
    MissingRequiredField(String),
    RequiredSelfSelectNotSupported,
    ConfirmationRequired,
    AlreadySubmitting,
    SerializationFailed,
}

impl std::fmt::Display for OvertimeValidationError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::DegradedSchema(reasons) => {
                if reasons.is_empty() {
                    write!(f, "当前审批模板包含暂不支持的控件，请在钉钉中打开提交。")
                } else {
                    write!(f, "模板暂不支持直提：{}", reasons.join("；"))
                }
            }
            Self::MissingDateRange => write!(f, "审批模板缺少加班起止时间控件。"),
            Self::InvalidTimeRange => {
                write!(
                    f,
                    "请检查加班起止时间（格式 yyyy-MM-dd HH:mm，且结束时间须晚于开始时间）。"
                )
            }
            Self::EmptyReason => write!(f, "请先由本人填写「加班原因」，系统不会自动代填。"),
            Self::MissingRequiredField(label) => write!(f, "请填写必填项「{label}」。"),
            Self::RequiredSelfSelectNotSupported => {
                write!(
                    f,
                    "当前审批流包含必填自选审批人，暂不支持自动选人，请在钉钉中打开完成提交。"
                )
            }
            Self::ConfirmationRequired => write!(f, "请先在二次确认弹窗中确认加班信息后再提交。"),
            Self::AlreadySubmitting => write!(f, "正在提交加班申请，请勿重复操作。"),
            Self::SerializationFailed => write!(f, "表单数据序列化失败。"),
        }
    }
}

pub fn serialize_form_values(
    draft: &OvertimeDraft,
    schema: &OvertimeFormSchema,
    for_forecast: bool,
) -> Result<String, OvertimeValidationError> {
    if !for_forecast && !schema.is_full_support {
        return Err(OvertimeValidationError::DegradedSchema(
            schema.degraded_reasons.clone(),
        ));
    }
    let Some(date_range) = schema.date_range.as_ref() else {
        return Err(OvertimeValidationError::MissingDateRange);
    };
    let Some((start_ms, end_ms)) = draft.parsed_interval() else {
        return Err(OvertimeValidationError::InvalidTimeRange);
    };
    let formatted_start = clock::format_date_time(start_ms);
    let formatted_end = clock::format_date_time(end_ms);

    let mut map: BTreeMap<String, String> = BTreeMap::new();
    let label_pair_json = serde_json::to_string(&[&date_range.start_label, &date_range.end_label])
        .map_err(|_| OvertimeValidationError::SerializationFailed)?;
    let value_pair_json = serde_json::to_string(&[&formatted_start, &formatted_end])
        .map_err(|_| OvertimeValidationError::SerializationFailed)?;

    if let Some(table_label) = date_range.table_label.as_deref().filter(|s| !s.is_empty()) {
        let mut cell = BTreeMap::new();
        cell.insert("name", label_pair_json);
        cell.insert("value", value_pair_json);
        let table_json = serde_json::to_string(&vec![vec![cell]])
            .map_err(|_| OvertimeValidationError::SerializationFailed)?;
        map.insert(table_label.to_string(), table_json);
    } else {
        map.insert(label_pair_json, value_pair_json);
    }

    for field in &schema.select_fields {
        let val = draft
            .select_values
            .get(&field.label)
            .map(|s| s.trim())
            .unwrap_or("");
        if val.is_empty() {
            if !for_forecast && field.required {
                return Err(OvertimeValidationError::MissingRequiredField(field.label.clone()));
            }
        } else {
            if !field.options.iter().any(|v| v == val) {
                return Err(OvertimeValidationError::MissingRequiredField(field.label.clone()));
            }
            map.insert(field.label.clone(), val.to_string());
        }
    }

    let trimmed_reason = draft.reason.trim();
    if let Some(reason_field) = schema.reason_field.as_ref() {
        if for_forecast {
            map.insert(
                reason_field.label.clone(),
                FORECAST_PLACEHOLDER_REASON.to_string(),
            );
        } else if trimmed_reason.is_empty() {
            return Err(OvertimeValidationError::EmptyReason);
        } else {
            map.insert(reason_field.label.clone(), trimmed_reason.to_string());
        }
    } else {
        return Err(OvertimeValidationError::EmptyReason);
    }

    if !for_forecast {
        for extra in &schema.extra_text_fields {
            let val = draft
                .extra_text_values
                .get(&extra.label)
                .map(|s| s.trim())
                .unwrap_or("");
            if val.is_empty() {
                if extra.required {
                    return Err(OvertimeValidationError::MissingRequiredField(extra.label.clone()));
                }
            } else {
                map.insert(extra.label.clone(), val.to_string());
            }
        }
    }

    if !for_forecast && map.values().any(|v| v.contains(FORECAST_PLACEHOLDER_REASON)) {
        return Err(OvertimeValidationError::EmptyReason);
    }
    serde_json::to_string(&map).map_err(|_| OvertimeValidationError::SerializationFailed)
}

pub fn validate_external_url(raw: &str) -> Result<String, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("链接不能为空".into());
    }
    if trimmed.len() > 2048
        || trimmed
            .chars()
            .any(|c| c.is_control() || c.is_whitespace() || matches!(c, '"' | '\'' | '<' | '>' | '`' | '\\'))
    {
        return Err("链接包含不安全字符".into());
    }
    let lower = trimmed.to_ascii_lowercase();
    let rest = if let Some(r) = lower.strip_prefix("https://") {
        r
    } else if let Some(r) = lower.strip_prefix("dingtalk://") {
        r
    } else {
        return Err("仅允许打开 https:// 或 dingtalk:// 链接".into());
    };
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    if host.is_empty() {
        return Err("链接缺少有效目标地址".into());
    }
    Ok(trimmed.to_string())
}

fn percent_encode_query(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for byte in input.as_bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~') {
            out.push(*byte as char);
        } else {
            out.push_str(&format!("%{:02X}", byte));
        }
    }
    out
}

pub fn build_app_link(corp_id: &str, process_code: &str) -> Option<String> {
    let corp = corp_id.trim();
    let code = process_code.trim();
    if corp.is_empty() || code.is_empty() {
        return None;
    }
    Some(format!(
        "https://applink.dingtalk.com/approval/create?corpId={}&processCode={}",
        percent_encode_query(corp),
        percent_encode_query(code)
    ))
}

pub fn open_dingtalk_url(account: &Account, template: Option<&OvertimeTemplate>) -> Option<String> {
    if let Some(raw) = template.and_then(|t| t.submit_url.as_deref()) {
        if let Ok(valid) = validate_external_url(raw) {
            return Some(valid);
        }
    }
    let code = template.map(|t| t.process_code.as_str())?;
    build_app_link(account.corp_id(), code)
}

pub fn format_summary(
    draft: &OvertimeDraft,
    schema: Option<&OvertimeFormSchema>,
    breakdown: Option<&OvertimeDurationBreakdown>,
    template_name: Option<&str>,
) -> String {
    let mut lines = Vec::new();
    if let Some(name) = template_name.filter(|s| !s.is_empty()) {
        lines.push(format!("审批表单：{name}"));
    }
    lines.push(format!("加班日期：{}", draft.day));
    lines.push(format!("加班时间：{} 至 {}", draft.start_text, draft.end_text));
    if let Some(bd) = breakdown {
        let mut detail = format!("原始 {} 分钟", bd.raw_minutes);
        if bd.skipped_minutes > 0 {
            detail.push_str(&format!("，扣除 {} 分钟", bd.skipped_minutes));
        }
        detail.push_str(&format!(
            "，有效 {} 分钟（折算 {}）",
            bd.effective_minutes,
            bd.formatted_hours()
        ));
        lines.push(format!("时长明细：{detail}"));
    }
    if let Some(s) = schema {
        for field in &s.select_fields {
            if let Some(val) = draft.select_values.get(&field.label).filter(|v| !v.is_empty()) {
                lines.push(format!("{}：{val}", field.label));
            }
        }
    }
    for (key, value) in &draft.extra_text_values {
        if !value.is_empty() {
            lines.push(format!("{key}：{value}"));
        }
    }
    let trimmed = draft.reason.trim();
    lines.push(format!(
        "加班原因：{}",
        if trimmed.is_empty() {
            "（待填写）"
        } else {
            trimmed
        }
    ));
    lines.join("\n")
}

// MARK: - Submission Confirmation State Machine

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum HistoryState {
    VerifiedEmpty,
    VerifiedWithRecords,
    Partial,
    #[default]
    Unknown,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeHistory {
    pub records: Vec<AppliedOvertimeRecord>,
    #[serde(default)]
    pub boundary_records: Vec<AppliedOvertimeRecord>,
    pub state: HistoryState,
    pub history_truncated: bool,
}

impl OvertimeHistory {
    pub fn overlaps(&self, draft: &OvertimeDraft) -> bool {
        self.records
            .iter()
            .chain(&self.boundary_records)
            .any(|r| r.overlaps(draft))
    }
    pub fn needs_confirmation(&self, day: &str) -> bool {
        !self.complete() || self.records.iter().any(|r| r.day == day)
    }
    pub fn complete(&self) -> bool {
        matches!(
            self.state,
            HistoryState::VerifiedEmpty | HistoryState::VerifiedWithRecords
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SubmissionContext {
    pub account_id: String,
    pub corp_id: String,
    pub dept_id: String,
    pub month: String,
    pub generation: u64,
    pub history: OvertimeHistory,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeSubmissionConfirmation {
    pub draft_version: u64,
    pub context: SubmissionContext,
    pub draft: OvertimeDraft,
    pub schema: OvertimeFormSchema,
    pub forecast: OvertimeForecast,
    pub day: String,
    pub start_text: String,
    pub end_text: String,
    pub rounded_hours_text: String,
    pub reason: String,
    pub form_values_json: String,
    pub summary_text: String,
}

// Keep the canonical routing values themselves so that no hash collision can authorize a different route.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
struct ForecastCacheKey {
    account_id: String,
    corp_id: String,
    dept_id: String,
    generation: u64,
    process_code: String,
    form: String,
}

impl ForecastCacheKey {
    fn new(
        context: &SubmissionContext,
        schema: &OvertimeFormSchema,
        draft: &OvertimeDraft,
    ) -> Result<Self, String> {
        let (start, end) = draft.parsed_interval().ok_or("时间无效")?;
        let normalized = OvertimeDraft {
            day: clock::day(start),
            start_text: clock::format_date_time(start),
            end_text: clock::format_date_time(end),
            ..draft.clone()
        };
        let form = serialize_form_values(&normalized, schema, true).map_err(|e| e.to_string())?;
        Ok(Self {
            account_id: context.account_id.clone(),
            corp_id: context.corp_id.clone(),
            dept_id: context.dept_id.clone(),
            generation: context.generation,
            process_code: schema.process_code.clone(),
            form,
        })
    }
}

struct CachedForecast {
    schema: OvertimeFormSchema,
    forecast: OvertimeForecast,
}

#[derive(PartialEq, Eq)]
struct ForecastBinding {
    version: u64,
    context: SubmissionContext,
    schema: OvertimeFormSchema,
    form: String,
    forecast: OvertimeForecast,
}

impl ForecastBinding {
    fn new(
        version: u64,
        context: &SubmissionContext,
        schema: &OvertimeFormSchema,
        draft: &OvertimeDraft,
        forecast: &OvertimeForecast,
    ) -> Result<Self, String> {
        let (start, end) = draft.parsed_interval().ok_or("时间无效")?;
        let normalized = OvertimeDraft {
            day: clock::day(start),
            start_text: clock::format_date_time(start),
            end_text: clock::format_date_time(end),
            ..draft.clone()
        };
        let form = serialize_form_values(&normalized, schema, true).map_err(|e| e.to_string())?;
        Ok(Self {
            version,
            context: context.clone(),
            schema: schema.clone(),
            form,
            forecast: forecast.clone(),
        })
    }
}

#[derive(Default)]
pub struct DraftGate {
    version: u64,
    preview: Option<ForecastBinding>,
    cache: BTreeMap<ForecastCacheKey, CachedForecast>,
}

impl DraftGate {
    pub fn edited(&mut self, version: u64) {
        if version > self.version {
            self.version = version;
            self.clear();
        }
    }

    pub fn clear(&mut self) {
        self.preview = None;
    }

    pub fn cached_preview(
        &self,
        context: &SubmissionContext,
        schema: &OvertimeFormSchema,
        draft: &OvertimeDraft,
    ) -> Result<Option<OvertimeForecast>, String> {
        let key = ForecastCacheKey::new(context, schema, draft)?;
        Ok(self
            .cache
            .get(&key)
            .filter(|entry| entry.schema == *schema)
            .map(|entry| entry.forecast.clone()))
    }

    pub fn check_version(&self, version: u64) -> Result<(), String> {
        if self.version != version || version == 0 {
            return Err("草稿已变更，请重新预演".into());
        }
        Ok(())
    }

    pub fn finish_preview(
        &mut self,
        version: u64,
        context: &SubmissionContext,
        schema: &OvertimeFormSchema,
        draft: &OvertimeDraft,
        forecast: &OvertimeForecast,
    ) -> Result<(), String> {
        self.check_version(version)?;
        self.clear();
        if forecast.success {
            let key = ForecastCacheKey::new(context, schema, draft)?;
            self.cache.insert(
                key,
                CachedForecast {
                    schema: schema.clone(),
                    forecast: forecast.clone(),
                },
            );
        }
        if forecast.success
            && !forecast.has_required_self_select
            && !forecast
                .nodes
                .iter()
                .any(OvertimeForecastNode::is_required_self_select)
        {
            self.preview = Some(ForecastBinding::new(version, context, schema, draft, forecast)?);
        }
        Ok(())
    }

    pub fn validate_submit(&self, version: u64, snap: &OvertimeSubmissionConfirmation) -> Result<(), String> {
        self.check_version(version)?;
        validate_confirmation_payload(snap).map_err(|e| e.to_string())?;
        let binding = ForecastBinding::new(
            snap.draft_version,
            &snap.context,
            &snap.schema,
            &snap.draft,
            &snap.forecast,
        )?;
        if self.preview.as_ref() != Some(&binding) {
            return Err("草稿与预演不一致，请重新预演".into());
        }
        Ok(())
    }
}

pub struct SubmitLockGuard {
    flag: Arc<AtomicBool>,
}

impl SubmitLockGuard {
    pub fn try_acquire(flag: &Arc<AtomicBool>) -> Result<Self, OvertimeValidationError> {
        if flag
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .is_ok()
        {
            Ok(Self {
                flag: Arc::clone(flag),
            })
        } else {
            Err(OvertimeValidationError::AlreadySubmitting)
        }
    }
}

impl Drop for SubmitLockGuard {
    fn drop(&mut self) {
        self.flag.store(false, Ordering::Release);
    }
}

pub fn validate_confirmation_payload(
    confirmation: &OvertimeSubmissionConfirmation,
) -> Result<(), OvertimeValidationError> {
    let draft = &confirmation.draft;
    let Some((start, end)) = draft.parsed_interval() else {
        return Err(OvertimeValidationError::InvalidTimeRange);
    };
    if confirmation.context.month.len() != 7
        || !draft.day.starts_with(&confirmation.context.month)
        || !confirmation.forecast.success
        || confirmation.forecast.has_required_self_select
        || confirmation
            .forecast
            .nodes
            .iter()
            .any(|n| n.is_required_self_select())
        || draft.reason.trim() != confirmation.reason
        || draft.day != confirmation.day
        || draft.day != clock::day(start)
        || confirmation.start_text != clock::format_date_time(start)
        || confirmation.end_text != clock::format_date_time(end)
        || draft.start_text != confirmation.start_text
        || draft.end_text != confirmation.end_text
        || confirmation.context.history.overlaps(draft)
    {
        return Err(OvertimeValidationError::ConfirmationRequired);
    }
    let rebuilt = serialize_form_values(draft, &confirmation.schema, false)?;
    let trimmed_reason = confirmation.reason.trim();
    if trimmed_reason.is_empty() || trimmed_reason.contains(FORECAST_PLACEHOLDER_REASON) {
        return Err(OvertimeValidationError::EmptyReason);
    }
    let parsed: BTreeMap<String, String> = serde_json::from_str(&confirmation.form_values_json)
        .map_err(|_| OvertimeValidationError::SerializationFailed)?;
    if parsed
        != serde_json::from_str::<BTreeMap<String, String>>(&rebuilt)
            .map_err(|_| OvertimeValidationError::SerializationFailed)?
    {
        return Err(OvertimeValidationError::SerializationFailed);
    }
    for (key, value) in &parsed {
        let trimmed_val = value.trim();
        if trimmed_val.contains(FORECAST_PLACEHOLDER_REASON) {
            return Err(OvertimeValidationError::EmptyReason);
        }
        if (key.contains("原因") || key.contains("事由")) && trimmed_val.is_empty() {
            return Err(OvertimeValidationError::EmptyReason);
        }
    }
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OvertimeSubmissionState {
    Idle,
    AwaitingConfirmation(OvertimeSubmissionConfirmation),
    Submitting(OvertimeSubmissionConfirmation),
    Succeeded(Option<String>),
    Failed { message: String, can_fallback: bool },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OvertimeSubmissionStateMachine {
    state: OvertimeSubmissionState,
}

impl Default for OvertimeSubmissionStateMachine {
    fn default() -> Self {
        Self {
            state: OvertimeSubmissionState::Idle,
        }
    }
}

impl OvertimeSubmissionStateMachine {
    pub fn state(&self) -> &OvertimeSubmissionState {
        &self.state
    }

    pub fn is_submitting(&self) -> bool {
        matches!(self.state, OvertimeSubmissionState::Submitting(_))
    }

    pub fn request_confirmation(
        &mut self,
        draft: &OvertimeDraft,
        schema: &OvertimeFormSchema,
        forecast: Option<&OvertimeForecast>,
        rule: &OvertimeDurationRule,
        context: SubmissionContext,
    ) -> Result<OvertimeSubmissionConfirmation, OvertimeValidationError> {
        if self.is_submitting() {
            return Err(OvertimeValidationError::AlreadySubmitting);
        }
        if matches!(self.state, OvertimeSubmissionState::Succeeded(_)) {
            return Err(OvertimeValidationError::ConfirmationRequired);
        }
        self.state = OvertimeSubmissionState::Idle;
        let forecast = forecast
            .filter(|f| f.success)
            .ok_or(OvertimeValidationError::ConfirmationRequired)?;
        if context.month.len() != 7
            || !draft.day.starts_with(&context.month)
            || context.dept_id.is_empty()
            || context.dept_id == "-1"
        {
            return Err(OvertimeValidationError::ConfirmationRequired);
        }
        if context.history.overlaps(draft) {
            return Err(OvertimeValidationError::ConfirmationRequired);
        }
        if forecast.has_required_self_select || forecast.nodes.iter().any(|n| n.is_required_self_select()) {
            return Err(OvertimeValidationError::RequiredSelfSelectNotSupported);
        }
        let form_values_json = serialize_form_values(draft, schema, false)?;
        let (start_ms, end_ms) = draft
            .parsed_interval()
            .ok_or(OvertimeValidationError::InvalidTimeRange)?;
        let breakdown = calculate_duration(start_ms, end_ms, rule);
        if !breakdown.meets_threshold || breakdown.rounded_hours <= 0.0 {
            return Err(OvertimeValidationError::InvalidTimeRange);
        }
        let draft = &OvertimeDraft {
            day: clock::day(start_ms),
            start_text: clock::format_date_time(start_ms),
            end_text: clock::format_date_time(end_ms),
            ..draft.clone()
        };
        let confirmation = OvertimeSubmissionConfirmation {
            draft_version: 0,
            context,
            draft: draft.clone(),
            schema: schema.clone(),
            forecast: forecast.clone(),
            day: draft.day.clone(),
            start_text: clock::format_date_time(start_ms),
            end_text: clock::format_date_time(end_ms),
            rounded_hours_text: breakdown.formatted_hours(),
            reason: draft.reason.trim().to_string(),
            form_values_json,
            summary_text: format_summary(draft, Some(schema), Some(&breakdown), Some(&schema.name)),
        };
        self.state = OvertimeSubmissionState::AwaitingConfirmation(confirmation.clone());
        Ok(confirmation)
    }

    pub fn invalidate_confirmation(&mut self) {
        if matches!(
            self.state,
            OvertimeSubmissionState::AwaitingConfirmation(_)
                | OvertimeSubmissionState::Failed { .. }
                | OvertimeSubmissionState::Succeeded(_)
        ) {
            self.state = OvertimeSubmissionState::Idle;
        }
    }

    pub fn cancel_confirmation(&mut self) {
        if matches!(self.state, OvertimeSubmissionState::AwaitingConfirmation(_)) {
            self.state = OvertimeSubmissionState::Idle;
        }
    }

    pub fn begin_submit(&mut self) -> Result<OvertimeSubmissionConfirmation, OvertimeValidationError> {
        match &self.state {
            OvertimeSubmissionState::AwaitingConfirmation(conf) => {
                let confirmed = conf.clone();
                self.state = OvertimeSubmissionState::Submitting(confirmed.clone());
                Ok(confirmed)
            }
            OvertimeSubmissionState::Submitting(_) => Err(OvertimeValidationError::AlreadySubmitting),
            _ => Err(OvertimeValidationError::ConfirmationRequired),
        }
    }

    pub fn mark_succeeded(&mut self, instance_id: Option<String>) {
        self.state = OvertimeSubmissionState::Succeeded(instance_id);
    }

    pub fn mark_failed(&mut self, message: impl Into<String>) {
        self.state = OvertimeSubmissionState::Failed {
            message: message.into(),
            can_fallback: true,
        };
    }
}

// MARK: - Response Parsers

fn parse_json(data: &[u8]) -> Option<Value> {
    if has_business_error(data) {
        return None;
    }
    let root: Value = serde_json::from_slice(data).ok()?;
    if matches!(root, Value::Object(_) | Value::Array(_)) {
        Some(root)
    } else {
        None
    }
}

fn val_str(v: Option<&Value>) -> Option<String> {
    match v? {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(n.to_string()),
        Value::Bool(b) => Some(if *b { "true" } else { "false" }.to_string()),
        _ => None,
    }
}

fn val_bool(v: Option<&Value>) -> Option<bool> {
    match v? {
        Value::Bool(b) => Some(*b),
        Value::Number(n) => n.as_i64().map(|i| i != 0),
        Value::String(s) => match s.trim().to_lowercase().as_str() {
            "true" | "1" | "yes" => Some(true),
            "false" | "0" | "no" => Some(false),
            _ => None,
        },
        _ => None,
    }
}

fn val_i64(v: Option<&Value>) -> Option<i64> {
    match v? {
        Value::Number(n) => n.as_i64().or_else(|| n.as_f64().map(|f| f as i64)),
        Value::String(s) => s.trim().parse().ok(),
        _ => None,
    }
}

fn val_f64(v: Option<&Value>) -> Option<f64> {
    match v? {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.trim().parse().ok(),
        _ => None,
    }
}

fn find_object_named(target: &str, value: &Value) -> Option<Map<String, Value>> {
    match value {
        Value::Object(obj) => {
            if let Some(found) = obj.get(target) {
                if let Some(m) = found.as_object() {
                    return Some(m.clone());
                }
                if let Some(s) = found.as_str() {
                    if let Ok(Value::Object(m)) = serde_json::from_str::<Value>(s) {
                        return Some(m);
                    }
                }
            }
            for child in obj.values() {
                if let Some(s) = child.as_str() {
                    if s.contains(target) {
                        if let Ok(parsed) = serde_json::from_str::<Value>(s) {
                            if let Some(m) = find_object_named(target, &parsed) {
                                return Some(m);
                            }
                        }
                    }
                }
                if let Some(m) = find_object_named(target, child) {
                    return Some(m);
                }
            }
            None
        }
        Value::Array(arr) => {
            for item in arr {
                if let Some(m) = find_object_named(target, item) {
                    return Some(m);
                }
            }
            None
        }
        _ => None,
    }
}

fn normalize_frame_time(raw: Option<&Value>) -> Option<String> {
    let text = val_str(raw)?;
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return None;
    }
    if !trimmed.contains(':') {
        if let Ok(minutes) = trimmed.parse::<u32>() {
            if minutes < 1440 {
                return Some(format!("{:02}:{:02}", minutes / 60, minutes % 60));
            }
        }
    }
    let parts: Vec<&str> = trimmed.split(':').collect();
    if parts.len() >= 2 {
        let h: u32 = parts[0].parse().ok()?;
        let m: u32 = parts[1].parse().ok()?;
        if h < 24 && m < 60 {
            return Some(format!("{h:02}:{m:02}"));
        }
    }
    None
}

fn parse_duration_rule(obj: Option<&Map<String, Value>>) -> Option<OvertimeDurationRule> {
    let obj = obj?;
    let enable = val_bool(obj.get("enableAfterOffDuty")).unwrap_or(true);
    let start_time = val_i64(obj.get("startTime")).unwrap_or(30).max(0);
    let round_type = OvertimeRoundType::parse(val_str(obj.get("roundType")).as_deref());
    let step_value = val_f64(obj.get("stepValue")).filter(|&v| v > 0.0).unwrap_or(0.5);
    let redress = val_str(obj.get("overtimeRedressBy"))
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "vacation".to_string());
    let mut frames = Vec::new();
    if let Some(raw_frames) = obj.get("skipTimeByFrames").and_then(Value::as_array) {
        for item in raw_frames {
            if let Some(fobj) = item.as_object() {
                if let (Some(st), Some(et)) = (
                    normalize_frame_time(fobj.get("startTime")),
                    normalize_frame_time(fobj.get("endTime")),
                ) {
                    frames.push(OvertimeSkipFrame {
                        start_time: st,
                        end_time: et,
                    });
                }
            }
        }
    }
    Some(OvertimeDurationRule {
        enable_after_off_duty: enable,
        start_time,
        skip_time_by_frames: frames,
        round_type,
        step_value,
        overtime_redress_by: redress,
    })
}

pub fn parse_overtime_rule(data: &[u8]) -> Option<OvertimeRule> {
    let root = parse_json(data)?;
    let settings = find_object_named("durationSettings", &root)?;
    let work_day =
        parse_duration_rule(settings.get("workDay").and_then(Value::as_object)).unwrap_or_default();
    let rest_day = parse_duration_rule(settings.get("restDay").and_then(Value::as_object))
        .unwrap_or_else(|| work_day.clone());
    let holiday = parse_duration_rule(settings.get("holiday").and_then(Value::as_object))
        .unwrap_or_else(|| rest_day.clone());
    Some(OvertimeRule {
        source: if ["workDay", "restDay", "holiday"].iter().all(|key| {
            settings
                .get(*key)
                .and_then(Value::as_object)
                .is_some_and(|obj| {
                    val_i64(obj.get("startTime")).is_some_and(|v| v >= 0)
                        && val_f64(obj.get("stepValue")).is_some_and(|v| v > 0.0)
                        && val_str(obj.get("roundType")).is_some()
                        && val_str(obj.get("overtimeRedressBy")).is_some_and(|v| !v.is_empty())
                })
        }) {
            OvertimeRuleSource::Enterprise
        } else {
            OvertimeRuleSource::Partial
        },
        work_day,
        rest_day,
        holiday,
    })
}

fn valid_dept_id(v: Option<&Value>) -> Option<String> {
    let s = val_str(v)?;
    let trimmed = s.trim();
    if trimmed.is_empty() || trimmed == "0" || trimmed == "-1" {
        None
    } else {
        Some(trimmed.to_string())
    }
}

pub fn parse_dept_id(data: &[u8]) -> Option<String> {
    let root = parse_json(data)?;
    fn extract(v: &Value) -> Option<String> {
        match v {
            Value::Array(items) => {
                for item in items {
                    if let Some(found) = extract(item) {
                        return Some(found);
                    }
                }
                None
            }
            Value::Object(obj) => {
                if let Some(emp) = obj.get("orgEmployeeModel").and_then(Value::as_object) {
                    if let Some(depts) = emp.get("depts").and_then(Value::as_array) {
                        for d in depts {
                            if let Some(dobj) = d.as_object() {
                                if let Some(id) = valid_dept_id(dobj.get("deptId").or_else(|| dobj.get("id")))
                                {
                                    return Some(id);
                                }
                            }
                        }
                    }
                    if let Some(id) = valid_dept_id(emp.get("deptId")) {
                        return Some(id);
                    }
                }
                if let Some(depts) = obj.get("depts").and_then(Value::as_array) {
                    for d in depts {
                        if let Some(dobj) = d.as_object() {
                            if let Some(id) = valid_dept_id(dobj.get("deptId").or_else(|| dobj.get("id"))) {
                                return Some(id);
                            }
                        }
                    }
                }
                for list_key in ["deptIdList", "dept_id_list"] {
                    if let Some(ids) = obj.get(list_key).and_then(Value::as_array) {
                        for item in ids {
                            if let Some(id) = valid_dept_id(Some(item)) {
                                return Some(id);
                            }
                        }
                    }
                }
                if let Some(id) = valid_dept_id(obj.get("deptId").or_else(|| obj.get("dept_id"))) {
                    return Some(id);
                }
                for key in ["result", "data", "user", "users", "list"] {
                    if let Some(child) = obj.get(key) {
                        if let Some(found) = extract(child) {
                            return Some(found);
                        }
                    }
                }
                None
            }
            _ => None,
        }
    }
    extract(&root)
}

pub fn parse_approve_templates(data: &[u8], source: OvertimeTemplateSource) -> Vec<OvertimeTemplate> {
    let Some(root) = parse_json(data) else {
        return Vec::new();
    };
    let mut templates = Vec::new();
    let mut seen = BTreeSet::new();

    fn visit(
        v: &Value,
        source: OvertimeTemplateSource,
        templates: &mut Vec<OvertimeTemplate>,
        seen: &mut BTreeSet<String>,
    ) {
        match v {
            Value::Array(items) => {
                for item in items {
                    visit(item, source, templates, seen);
                }
            }
            Value::Object(obj) => {
                if let Some(code) = val_str(obj.get("processCode").or_else(|| obj.get("process_code"))) {
                    let trimmed = code.trim().to_string();
                    if !trimmed.is_empty() && seen.insert(trimmed.clone()) {
                        let name = val_str(
                            obj.get("name")
                                .or_else(|| obj.get("formName"))
                                .or_else(|| obj.get("title")),
                        )
                        .map(|s| s.trim().to_string())
                        .filter(|s| !s.is_empty())
                        .unwrap_or_else(|| "加班申请".to_string());
                        let submit_url = val_str(
                            obj.get("submitUrl")
                                .or_else(|| obj.get("submit_url"))
                                .or_else(|| obj.get("url")),
                        )
                        .map(|s| s.trim().to_string())
                        .filter(|s| !s.is_empty());
                        templates.push(OvertimeTemplate {
                            process_code: trimmed,
                            name,
                            source,
                            submit_url,
                        });
                    }
                }
                for key in ["templates", "forms", "list", "items", "result", "data"] {
                    if let Some(child) = obj.get(key) {
                        visit(child, source, templates, seen);
                    }
                }
            }
            _ => {}
        }
    }

    visit(&root, source, &mut templates, &mut seen);
    templates
}

fn primary_label(raw: Option<&Value>) -> Option<String> {
    match raw? {
        Value::String(s) if !s.is_empty() => Some(s.clone()),
        Value::Array(arr) => arr.first().and_then(Value::as_str).map(String::from),
        _ => None,
    }
}

fn pair_labels(raw: Option<&Value>) -> Option<(String, String)> {
    let parts: Vec<&str> = match raw? {
        Value::Array(a) => a.iter().map(Value::as_str).collect::<Option<Vec<_>>>()?,
        Value::String(s) => s.split(',').collect(),
        _ => return None,
    };
    let [a, b] = parts.as_slice() else { return None };
    let (a, b) = (a.trim(), b.trim());
    (!a.is_empty() && !b.is_empty() && a != b).then(|| (a.to_string(), b.to_string()))
}

fn parse_select_options(raw: Option<&Value>) -> Vec<String> {
    let Some(Value::Array(arr)) = raw else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in arr {
        match item {
            Value::String(s) if !s.is_empty() => out.push(s.clone()),
            Value::Object(obj) => {
                if let Some(v) = val_str(
                    obj.get("value")
                        .or_else(|| obj.get("label"))
                        .or_else(|| obj.get("name"))
                        .or_else(|| obj.get("key")),
                ) {
                    if !v.is_empty() {
                        out.push(v);
                    }
                }
            }
            _ => {}
        }
    }
    out
}

pub fn parse_form_schema(
    data: &[u8],
    fallback_process_code: &str,
    fallback_name: &str,
) -> Result<OvertimeFormSchema, DingTalkError> {
    let root = parse_json(data).ok_or(DingTalkError::UnexpectedResponse)?;
    let root_obj = root.as_object().ok_or(DingTalkError::UnexpectedResponse)?;
    let container = root_obj
        .get("result")
        .and_then(Value::as_object)
        .or_else(|| root_obj.get("data").and_then(Value::as_object))
        .unwrap_or(root_obj);

    let process_code = val_str(
        container
            .get("processCode")
            .or_else(|| container.get("process_code")),
    )
    .unwrap_or_else(|| fallback_process_code.to_string());
    let name = val_str(
        container
            .get("name")
            .or_else(|| container.get("formName"))
            .or_else(|| container.get("title")),
    )
    .unwrap_or_else(|| fallback_name.to_string());

    let content_raw = container
        .get("content")
        .or_else(|| container.get("schemaContent"))
        .or_else(|| container.get("schema"));
    let parsed_content: Option<Value> = match content_raw {
        Some(Value::String(s)) => serde_json::from_str::<Value>(s).ok(),
        Some(v @ Value::Object(_)) => Some(v.clone()),
        _ => Some(Value::Object(container.clone())),
    };

    let items = parsed_content
        .as_ref()
        .and_then(Value::as_object)
        .and_then(|o| o.get("items"))
        .and_then(Value::as_array)
        .ok_or(DingTalkError::UnexpectedResponse)?;

    let mut degraded_reasons: Vec<String> = Vec::new();
    let mut date_range: Option<OvertimeDateRangeSpec> = None;
    let mut select_fields: Vec<OvertimeSelectField> = Vec::new();
    let mut reason_field: Option<OvertimeTextFieldSpec> = None;
    let mut text_candidates: Vec<OvertimeTextFieldSpec> = Vec::new();

    let mut labels = BTreeSet::new();
    for item in items {
        let Some(obj) = item.as_object() else {
            degraded_reasons.push("无效字段".into());
            continue;
        };
        let component = val_str(obj.get("componentName").or_else(|| obj.get("type"))).unwrap_or_default();
        let props = obj.get("props").and_then(Value::as_object);
        let label = primary_label(props.and_then(|p| p.get("label"))).unwrap_or_else(|| component.clone());
        let id = val_str(props.and_then(|p| p.get("id")).or_else(|| obj.get("id")))
            .unwrap_or_else(|| label.clone());
        let required = val_bool(props.and_then(|p| p.get("required"))).unwrap_or(false);

        if matches!(
            component.as_str(),
            "TableField"
                | "DDSelectField"
                | "RadioField"
                | "TextField"
                | "TextareaField"
                | "DDDateRangeField"
        ) && (primary_label(props.and_then(|p| p.get("label"))).is_none()
            || !labels.insert(label.trim().to_owned()))
        {
            degraded_reasons.push("缺失或重复的字段标签".into());
        }
        let comp_lower = component.to_lowercase();
        if comp_lower.contains("bizsuite") || comp_lower.contains("yida") {
            degraded_reasons.push(format!("包含复杂套件/宜搭控件「{label}」({component})"));
            continue;
        }

        match component.as_str() {
            "TableField" => {
                let children = obj
                    .get("children")
                    .and_then(Value::as_array)
                    .or_else(|| props.and_then(|p| p.get("children")).and_then(Value::as_array));
                let mut table_range: Option<OvertimeDateRangeSpec> = None;
                if let Some(children) = children {
                    for child in children {
                        let Some(cobj) = child.as_object() else {
                            degraded_reasons.push("明细子控件无效".into());
                            continue;
                        };
                        let ccomp = val_str(cobj.get("componentName").or_else(|| cobj.get("type")))
                            .unwrap_or_default();
                        let cprops = cobj.get("props").and_then(Value::as_object);
                        if ccomp.is_empty() {
                            degraded_reasons.push("明细子控件缺少类型".into());
                        }
                        let creq = val_bool(cprops.and_then(|p| p.get("required"))).unwrap_or(false);
                        let clabel = primary_label(cprops.and_then(|p| p.get("label")))
                            .unwrap_or_else(|| ccomp.clone());
                        if ccomp == "DDDateRangeField" {
                            let Some((sl, el)) = pair_labels(cprops.and_then(|p| p.get("label"))) else {
                                degraded_reasons.push("明细时间标签无效".into());
                                continue;
                            };
                            let fmt = val_str(cprops.and_then(|p| p.get("format")))
                                .unwrap_or_else(|| "yyyy-MM-dd HH:mm".to_string());
                            if table_range.is_some() || date_range.is_some() {
                                degraded_reasons.push("包含多个时间区间".into())
                            }
                            let push_tag = cprops
                                .and_then(|p| p.get("push"))
                                .and_then(Value::as_object)
                                .and_then(|p| val_str(p.get("pushTag")));
                            let spec = OvertimeDateRangeSpec {
                                table_label: Some(label.clone()),
                                start_label: sl,
                                end_label: el,
                                format: fmt,
                            };
                            if push_tag.as_deref() == Some("加班") || table_range.is_none() {
                                table_range = Some(spec);
                            }
                        } else if creq {
                            degraded_reasons
                                .push(format!("明细内包含暂不支持的必填子控件「{clabel}」({ccomp})"));
                        }
                    }
                }
                if let Some(tr) = table_range {
                    if date_range.is_none() {
                        date_range = Some(tr);
                    }
                } else if required {
                    degraded_reasons.push(format!("必填明细「{label}」未包含时间区间控件"));
                }
            }
            "DDDateRangeField" => {
                if date_range.is_some() {
                    degraded_reasons.push("包含多个时间区间".into())
                }
                if date_range.is_none() {
                    let Some((sl, el)) = pair_labels(props.and_then(|p| p.get("label"))) else {
                        degraded_reasons.push("时间标签无效".into());
                        continue;
                    };
                    let fmt = val_str(props.and_then(|p| p.get("format")))
                        .unwrap_or_else(|| "yyyy-MM-dd HH:mm".to_string());
                    date_range = Some(OvertimeDateRangeSpec {
                        table_label: None,
                        start_label: sl,
                        end_label: el,
                        format: fmt,
                    });
                }
            }
            "DDSelectField" | "RadioField" => {
                let options = parse_select_options(props.and_then(|p| p.get("options")));
                if options.is_empty() {
                    degraded_reasons.push("缺少可选项".into())
                }
                select_fields.push(OvertimeSelectField {
                    id,
                    label,
                    required,
                    options,
                });
            }
            "TextField" | "TextareaField" => {
                let placeholder = val_str(props.and_then(|p| p.get("placeholder")));
                let biz_alias = val_str(props.and_then(|p| p.get("bizAlias")))
                    .unwrap_or_default()
                    .to_lowercase();
                let is_reason = label.contains("加班原因")
                    || label.contains("事由")
                    || label.contains("原因")
                    || biz_alias.contains("reason");
                let spec = OvertimeTextFieldSpec {
                    id,
                    label,
                    placeholder,
                    required,
                    is_multiline: component == "TextareaField",
                };
                if is_reason && reason_field.is_some() {
                    degraded_reasons.push("多个原因字段".into())
                }
                if is_reason && reason_field.is_none() {
                    reason_field = Some(OvertimeTextFieldSpec {
                        required: true,
                        is_multiline: true,
                        ..spec
                    });
                } else {
                    text_candidates.push(spec);
                }
            }
            "DDAttachment" | "DDPhotoField" | "ImageField" | "AttachmentField" => {
                if required {
                    degraded_reasons.push(format!("包含必填附件/图片控件「{label}」"));
                }
            }
            "TextNote" | "CalculateField" => {}
            _ => {
                if required {
                    degraded_reasons.push(format!("包含暂不支持的必填控件「{label}」({component})"));
                }
            }
        }
    }

    if let Some(range) = &date_range {
        if (range.table_label.is_some() && !labels.insert(range.start_label.clone()))
            || !labels.insert(range.end_label.clone())
        {
            degraded_reasons.push("时间标签重复".into());
        }
    }
    if reason_field.is_none() {
        degraded_reasons.push("缺少明确的加班原因字段".into());
    }
    if date_range.is_none() {
        degraded_reasons.push("未识别到加班起止时间控件".to_string());
    }

    let is_full_support = degraded_reasons.is_empty();
    Ok(OvertimeFormSchema {
        process_code,
        name,
        is_full_support,
        degraded_reasons,
        date_range,
        select_fields,
        reason_field,
        extra_text_fields: text_candidates,
    })
}

impl AppliedOvertimeRecord {
    pub fn overlaps(&self, draft: &OvertimeDraft) -> bool {
        draft
            .parsed_interval()
            .is_some_and(|(start, end)| start < self.end_ms && self.start_ms < end)
    }
}

#[derive(Default)]
pub struct HistoryPage {
    pub inactive_ids: BTreeSet<String>,
    pub items: Vec<(String, String, Option<String>, Option<i64>)>,
    pub more: bool,
    pub cursor: Option<String>,
    pub incomplete: bool,
}

fn inactive(obj: &Value, status: &str) -> bool {
    std::iter::once(status)
        .chain(
            [
                "status",
                "processInstanceStatus",
                "processInstanceResult",
                "result",
                "bizAction",
            ]
            .into_iter()
            .filter_map(|key| obj[key].as_str()),
        )
        .any(|s| {
            matches!(
                s.trim().to_ascii_uppercase().as_str(),
                "TERMINATED"
                    | "CANCELED"
                    | "CANCELLED"
                    | "ABORTED"
                    | "DELETED"
                    | "REFUSE"
                    | "REFUSED"
                    | "REJECTED"
                    | "REVOKE"
                    | "REVOKED"
            )
        })
}

pub fn history_page(data: &[u8]) -> Option<HistoryPage> {
    let root = parse_json(data)?;
    let obj = root
        .get("result")
        .filter(|v| v.is_object())
        .or_else(|| root.get("data"))
        .unwrap_or(&root);
    let rows = ["processInstanceList", "list", "instances", "items"]
        .iter()
        .find_map(|k| obj.get(k))?
        .as_array()?;
    let mut page = HistoryPage::default();
    if let Some(flag) = obj.get("hasMore") {
        page.more = val_bool(Some(flag))?;
    }
    page.cursor = val_str(obj.get("nextCursor").or_else(|| obj.get("nextToken")));
    let mut seen = BTreeSet::new();
    for row in rows {
        let id = val_str(
            row.get("processInstanceId")
                .or_else(|| row.get("instanceId"))
                .or_else(|| row.get("id")),
        )
        .unwrap_or_default();
        let status = val_str(row.get("processInstanceStatus"))
            .or_else(|| val_str(row.get("status")))
            .unwrap_or_default()
            .to_uppercase();
        if id.is_empty() || status.is_empty() {
            page.incomplete = true;
            continue;
        }
        if inactive(row, &status) {
            page.inactive_ids.insert(id);
        } else if seen.insert(id.clone()) {
            page.items.push((
                id,
                status,
                val_str(row.get("processInstanceTitle")).or_else(|| val_str(row.get("title"))),
                val_i64(row.get("processInstanceCreateTime")),
            ));
        }
    }
    Some(page)
}

pub fn parse_initiated_instances(data: &[u8]) -> Vec<(String, String, Option<String>)> {
    history_page(data)
        .unwrap_or_default()
        .items
        .into_iter()
        .map(|(id, s, t, _)| (id, s, t))
        .collect()
}

pub fn parse_applied_days_from_detail(data: &[u8], id: &str, status: &str) -> Vec<AppliedOvertimeRecord> {
    history_detail(data, id, status).unwrap_or_default().0
}

pub fn history_detail(data: &[u8], id: &str, fallback: &str) -> Option<(Vec<AppliedOvertimeRecord>, bool)> {
    let root = parse_json(data)?;
    let obj = root
        .get("result")
        .filter(|v| v.is_object())
        .or_else(|| root.get("data"))
        .unwrap_or(&root);
    if inactive(obj, fallback) {
        if val_str(obj.get("processInstanceId")).is_some_and(|value| value != id) {
            return None;
        }
        return Some((vec![], false));
    }
    let fields = ["formValueVOS", "formComponentValues", "form_component_values"]
        .iter()
        .find_map(|k| obj.get(k))?;
    fn decode(v: &Value) -> Value {
        match v.as_str() {
            Some(s) => serde_json::from_str(s).unwrap_or_default(),
            None => v.clone(),
        }
    }
    fn interval(v: &Value) -> Option<(i64, i64)> {
        let pair = v.as_array()?;
        if !(pair.len() == 2 || (pair.len() == 3 && pair[2].is_null())) {
            return None;
        }
        let parse = |i: usize| {
            clock::parse_absolute(pair[i].as_str().filter(|s| s.len() >= 16)?)
                .map(clock::truncate_to_minute_ms)
        };
        let (a, b) = (parse(0)?, parse(1)?);
        (a < b).then_some((a, b))
    }
    fn visit(v: &Value, depth: usize, out: &mut BTreeSet<(i64, i64)>) -> bool {
        if depth >= 12 {
            return false;
        }
        if let Some(rows) = v.as_array() {
            let mut ok = true;
            for row in rows {
                ok &= visit(row, depth + 1, out);
            }
            return ok;
        }
        if !v.is_object() {
            return false;
        }
        let kind = ["componentType", "componentName", "component_type", "key"]
            .iter()
            .find_map(|k| v[k].as_str())
            .unwrap_or("");
        if kind == "TableField" || (kind.is_empty() && v["name"] == "明细") {
            return visit(&decode(v.get("value").unwrap_or(&v["rowValue"])), depth + 1, out);
        }
        if kind.is_empty() && v.get("rowValue").is_some() {
            return visit(&decode(&v["rowValue"]), depth + 1, out);
        }
        if kind == "DDDateRangeField"
            || kind.starts_with("DDDateRangeField-")
            || kind.starts_with("DDDateRangeField_")
            || (kind.is_empty()
                && depth > 1
                && decode(&v["name"]) == serde_json::json!(["开始时间", "结束时间"]))
        {
            let Some(pair) = interval(&decode(&v["value"])) else {
                return false;
            };
            out.insert(pair);
        }
        true
    }
    let mut pairs = BTreeSet::new();
    let bad = !visit(&decode(fields), 0, &mut pairs) || pairs.is_empty();
    Some((
        pairs
            .into_iter()
            .map(|(start_ms, end_ms)| AppliedOvertimeRecord {
                day: clock::day(start_ms),
                start_ms,
                end_ms,
                instance_id: val_str(obj.get("processInstanceId")).unwrap_or_else(|| id.into()),
                status: val_str(obj.get("status"))
                    .or_else(|| val_str(obj.get("processInstanceStatus")))
                    .unwrap_or_else(|| fallback.into())
                    .to_uppercase(),
                title: val_str(obj.get("processInstanceTitle").or_else(|| obj.get("title"))),
            })
            .collect(),
        bad,
    ))
}

pub fn parse_forecast(data: &[u8]) -> Result<OvertimeForecast, DingTalkError> {
    let root = parse_json(data).ok_or(DingTalkError::UnexpectedResponse)?;
    let root_obj = root.as_object().ok_or(DingTalkError::UnexpectedResponse)?;
    let container = root_obj
        .get("result")
        .and_then(Value::as_object)
        .or_else(|| root_obj.get("data").and_then(Value::as_object))
        .unwrap_or(root_obj);

    let node_value = [
        "workflowActivityRuleVOs",
        "workflow_activity_rule_vos",
        "activityRules",
    ]
    .iter()
    .find_map(|k| container.get(*k));
    let raw_nodes = match node_value {
        None => Vec::new(),
        Some(Value::Array(rows)) if rows.iter().all(Value::is_object) => rows.clone(),
        _ => return Err(DingTalkError::UnexpectedResponse),
    };
    let success = container.get("forecastSuccess").and_then(Value::as_bool) == Some(true);

    let mut nodes = Vec::new();
    for (idx, item) in raw_nodes.iter().enumerate() {
        let Some(obj) = item.as_object() else { continue };
        let id =
            val_str(obj.get("activityId").or_else(|| obj.get("id"))).unwrap_or_else(|| format!("node_{idx}"));
        let name = val_str(
            obj.get("activityName")
                .or_else(|| obj.get("name"))
                .or_else(|| obj.get("title")),
        )
        .unwrap_or_else(|| "审批节点".to_string());
        let raw_type = val_str(
            obj.get("activityType")
                .or_else(|| obj.get("type"))
                .or_else(|| obj.get("nodeType")),
        )
        .unwrap_or_default()
        .to_uppercase();
        let kind = if raw_type.contains("CC") || raw_type.contains("NOTIF") || name.contains("抄送") {
            OvertimeNodeKind::Cc
        } else if raw_type.contains("APPROV")
            || raw_type.contains("AUDIT")
            || raw_type.contains("TARGET")
            || raw_type.is_empty()
        {
            OvertimeNodeKind::Approval
        } else {
            OvertimeNodeKind::Other
        };
        let workflow_actor = obj.get("workflowActor").and_then(Value::as_object);
        let explicit_target_select = val_bool(
            obj.get("targetSelect")
                .or_else(|| obj.get("isTargetSelect"))
                .or_else(|| obj.get("selfSelect"))
                .or_else(|| workflow_actor.and_then(|wa| wa.get("targetSelect")))
                .or_else(|| workflow_actor.and_then(|wa| wa.get("isTargetSelect")))
                .or_else(|| workflow_actor.and_then(|wa| wa.get("selfSelect"))),
        );
        let semantic_self_select = {
            const TOKENS: &[&str] = &[
                "TARGET_SELECT",
                "SELF_SELECT",
                "INITIATOR_SELECT",
                "START_USER_SELECT",
                "OPTIONAL_USER",
                "MANUAL_SELECT",
            ];
            let candidates = [
                raw_type.clone(),
                val_str(obj.get("actorType")).unwrap_or_default().to_uppercase(),
                val_str(obj.get("actorSelectionType"))
                    .unwrap_or_default()
                    .to_uppercase(),
                val_str(workflow_actor.and_then(|wa| wa.get("actorType")))
                    .unwrap_or_default()
                    .to_uppercase(),
                val_str(workflow_actor.and_then(|wa| wa.get("actorSelectionType")))
                    .unwrap_or_default()
                    .to_uppercase(),
            ];
            candidates
                .iter()
                .any(|c| TOKENS.iter().any(|tok| c.contains(tok)))
        };
        let target_select = explicit_target_select == Some(true)
            || semantic_self_select
            || workflow_actor.is_some_and(|a| val_bool(a.get("targetSelect")) == Some(true));
        let required = val_bool(obj.get("required").or_else(|| obj.get("isRequired"))).unwrap_or_else(|| {
            if target_select {
                workflow_actor
                    .and_then(|wa| val_bool(wa.get("required")))
                    .unwrap_or(true)
            } else {
                false
            }
        });

        let required = required
            || (target_select && workflow_actor.is_some_and(|a| val_bool(a.get("required")) == Some(true)));
        let mut actors = Vec::new();
        for key in [
            "activityActioners",
            "actors",
            "approvers",
            "users",
            "userList",
            "actorList",
        ] {
            if let Some(list) = obj.get(key).and_then(Value::as_array) {
                for entry in list {
                    match entry {
                        Value::String(s) if !s.is_empty() => actors.push(s.clone()),
                        Value::Object(d) => {
                            if let Some(n) = val_str(
                                d.get("name")
                                    .or_else(|| d.get("userName"))
                                    .or_else(|| d.get("nick"))
                                    .or_else(|| d.get("displayName")),
                            ) {
                                if !n.is_empty() {
                                    actors.push(n);
                                }
                            }
                        }
                        _ => {}
                    }
                }
            }
        }
        if actors.is_empty() {
            if let Some(list) = obj.get("userNames").and_then(Value::as_array) {
                for s in list.iter().filter_map(Value::as_str) {
                    if !s.is_empty() {
                        actors.push(s.to_string());
                    }
                }
            }
        }

        nodes.push(OvertimeForecastNode {
            activity_id: id,
            name,
            kind,
            target_select,
            required,
            actors,
        });
    }

    let has_required_self_select = val_bool(container.get("hasRequiredSelfSelect")) == Some(true)
        || nodes.iter().any(|n| n.is_required_self_select());
    Ok(OvertimeForecast {
        success,
        nodes,
        has_required_self_select,
    })
}

pub fn parse_created_instance_id(data: &[u8]) -> Option<String> {
    creation_receipt(data).ok().flatten()
}

/// Only a structured rejection may release a reservation. Missing or ambiguous
/// receipts (including a successful envelope without an ID) keep it pending.
pub(crate) fn creation_receipt(data: &[u8]) -> Result<Option<String>, DingTalkError> {
    let Ok(Value::Object(root)) = serde_json::from_slice(data) else {
        return Ok(None);
    };
    let result_obj = root.get("result").and_then(Value::as_object);
    let data_obj = root.get("data").and_then(Value::as_object);
    let containers = [
        result_obj,
        result_obj
            .and_then(|o| o.get("data"))
            .and_then(Value::as_object),
        root.get("result")
            .and_then(Value::as_array)
            .and_then(|items| items.first())
            .and_then(Value::as_object),
        data_obj,
        data_obj
            .and_then(|o| o.get("result"))
            .and_then(Value::as_object),
        root.get("data")
            .and_then(Value::as_array)
            .and_then(|items| items.first())
            .and_then(Value::as_object),
        Some(&root),
    ];
    let mut errors = Vec::new();
    let mut has_rejection = false;
    let mut id = None;
    for obj in containers.into_iter().flatten() {
        if id.is_none() {
            id = [
                "instanceId",
                "processInstanceId",
                "instance_id",
                "process_instance_id",
            ]
                .iter()
                .filter_map(|key| obj.get(*key)?.as_str())
                .map(str::trim)
                .find(|s| !s.is_empty());
        }
        let mut rejected =
            val_bool(obj.get("ok")) == Some(false) || val_bool(obj.get("success")) == Some(false);
        let nested = obj.get("error").and_then(Value::as_object);
        for source in [Some(obj), nested].into_iter().flatten() {
            for key in [
                "errcode",
                "errCode",
                "dingOpenErrcode",
                "code",
                "errorCode",
                "subCode",
            ] {
                if let Some(code) = val_str(source.get(key)).filter(|s| !matches!(s.trim(), "" | "0")) {
                    // A rejected parameter may itself be named "timeout".
                    match code.trim().to_lowercase().as_str() {
                        "invalidparameter" => return Err(DingTalkError::CommandFailed),
                        "permissiondenied" | "accessdenied" | "forbidden" => {
                            return Err(DingTalkError::Denied)
                        }
                        "unauthenticated" | "loginrequired" => return Err(DingTalkError::Authentication),
                        _ => (),
                    }
                    rejected = true;
                    errors.push(code);
                }
            }
        }
        if let Some(error) = obj
            .get("error")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
        {
            rejected = true;
            errors.push(error.to_string());
        }
        if let Some(message) = nested
            .and_then(|e| e.get("message"))
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
        {
            rejected = true;
            errors.push(message.to_string());
        }
        if rejected {
            for key in [
                "errmsg",
                "errMsg",
                "dingOpenErrmsg",
                "message",
                "errorMessage",
                "subMsg",
            ] {
                if let Some(message) = obj.get(key).and_then(Value::as_str) {
                    errors.push(message.to_string());
                }
            }
            has_rejection = true;
        }
    }
    if !has_rejection {
        return Ok(id.map(str::to_owned));
    }
    if errors.iter().any(|s| {
        s.split(|c: char| !c.is_ascii_digit())
            .any(|n| n.parse::<u16>().is_ok_and(|v| (500..600).contains(&v)))
    }) {
        return Ok(None);
    }
    let detail = errors
        .join("\n")
        .to_lowercase()
        .replace([' ', '-', '_'], "");
    let contains = |tokens: &[&str]| tokens.iter().any(|token| detail.contains(token));
    if contains(&[
        "timeout",
        "timedout",
        "internalerror",
        "internalservererror",
        "serviceunavailable",
        "badgateway",
        "servererror",
        "systemerror",
        "服务器错误",
        "服务不可用",
        "deadlineexceeded",
        "network",
        "offline",
        "transport",
        "connectionreset",
        "connectionrefused",
        "connectionclosed",
        "econn",
        "ioerror",
        "i/o",
        "eof",
        "connectionaborted",
        "interrupted",
        "disconnected",
        "socket",
        "epipe",
        "nosuchhost",
        "dialtcp",
        "brokenpipe",
        "超时",
        "网络",
        "连接中断",
    ]) {
        return Ok(None);
    }
    if contains(&["permissiondenied", "forbidden", "accessdenied", "无权限"]) {
        return Err(DingTalkError::Denied);
    }
    if contains(&[
        "unauthenticated",
        "loginrequired",
        "notloggedin",
        "invalidgrant",
        "tokenexpired",
        "未登录",
        "登录已过期",
    ]) {
        return Err(DingTalkError::Authentication);
    }
    Err(DingTalkError::CommandFailed)
}
