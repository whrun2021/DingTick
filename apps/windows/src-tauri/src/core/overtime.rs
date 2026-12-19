use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use super::clock;
use super::model::{Account, DingTalkError, Punch, Snapshot, TargetSource};
use super::response::has_business_error;
use super::statistics::StatisticsDay;

pub const FORECAST_PLACEHOLDER_REASON: &str = "（预演占位）";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OvertimeRuleSource {
    Enterprise,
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
    if end_ms <= start_ms {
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
        let mut steps = 0;
        while cursor_day <= end_midnight && steps < 10 {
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
            steps += 1;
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
    let mut by_day: BTreeMap<String, OvertimeCandidate> = BTreeMap::new();
    for item in days {
        let (Some(ot_start), Some(actual_end)) = (item.overtime_start_ms, item.end_ms) else {
            continue;
        };
        let start_ms = clock::truncate_to_minute_ms(ot_start);
        let end_ms = clock::truncate_to_minute_ms(actual_end);
        let breakdown = calculate_duration(start_ms, end_ms, &rule.work_day);
        if !breakdown.meets_threshold {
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
                is_live_ongoing: false,
                breakdown,
                applied_record: applied_by_day.get(&item.day).cloned(),
            },
        );
    }

    if let Some(snapshot) = today_snapshot {
        if snapshot.day == clock::day(now_ms) {
            if let Some(target) = snapshot.target().filter(|t| t.source != TargetSource::Reference) {
                let actual_end = snapshot.punches.get(&Punch::End).copied().unwrap_or(now_ms);
                let is_live = !snapshot.punches.contains_key(&Punch::End);
                let start_ms = clock::truncate_to_minute_ms(target.time_ms);
                let end_ms = clock::truncate_to_minute_ms(actual_end);
                let breakdown = calculate_duration(start_ms, end_ms, &rule.work_day);
                if breakdown.meets_threshold {
                    by_day.insert(
                        snapshot.day.clone(),
                        OvertimeCandidate {
                            day: snapshot.day.clone(),
                            start_ms,
                            end_ms,
                            start_text: clock::format_date_time(start_ms),
                            end_text: clock::format_date_time(end_ms),
                            is_overnight: clock::day(end_ms) > clock::day(start_ms),
                            is_live_ongoing: is_live,
                            breakdown,
                            applied_record: applied_by_day.get(&snapshot.day).cloned(),
                        },
                    );
                }
            }
        }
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
                let preferred: &[&str] =
                    if redress.contains("money") || redress.contains("salary") {
                        &["加班费", "工资", "薪资"]
                    } else {
                        &["调休", "补休", "休假"]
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
            if field.required {
                values.insert(field.label.clone(), field.options[0].clone());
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
        let start = clock::parse_absolute(self.start_text.trim())?;
        let end = clock::parse_absolute(self.end_text.trim())?;
        if end <= start {
            return None;
        }
        Some((
            clock::truncate_to_minute_ms(start),
            clock::truncate_to_minute_ms(end),
        ))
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
                write!(f, "请检查加班起止时间（格式 yyyy-MM-dd HH:mm，且结束时间须晚于开始时间）。")
            }
            Self::EmptyReason => write!(f, "请先由本人填写「加班原因」，系统不会自动代填。"),
            Self::MissingRequiredField(label) => write!(f, "请填写必填项「{label}」。"),
            Self::RequiredSelfSelectNotSupported => {
                write!(f, "当前审批流包含必填自选审批人，暂不支持自动选人，请在钉钉中打开完成提交。")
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
                return Err(OvertimeValidationError::MissingRequiredField(
                    field.label.clone(),
                ));
            }
        } else {
            map.insert(field.label.clone(), val.to_string());
        }
    }

    let trimmed_reason = draft.reason.trim();
    if let Some(reason_field) = schema.reason_field.as_ref() {
        if trimmed_reason.is_empty() {
            if for_forecast {
                map.insert(
                    reason_field.label.clone(),
                    FORECAST_PLACEHOLDER_REASON.to_string(),
                );
            } else {
                return Err(OvertimeValidationError::EmptyReason);
            }
        } else {
            map.insert(reason_field.label.clone(), trimmed_reason.to_string());
        }
    } else if !for_forecast && trimmed_reason.is_empty() {
        return Err(OvertimeValidationError::EmptyReason);
    } else if !trimmed_reason.is_empty() {
        map.insert("加班原因".to_string(), trimmed_reason.to_string());
    }

    for extra in &schema.extra_text_fields {
        let val = draft
            .extra_text_values
            .get(&extra.label)
            .map(|s| s.trim())
            .unwrap_or("");
        if val.is_empty() {
            if !for_forecast && extra.required {
                return Err(OvertimeValidationError::MissingRequiredField(
                    extra.label.clone(),
                ));
            }
        } else {
            map.insert(extra.label.clone(), val.to_string());
        }
    }

    serde_json::to_string(&map).map_err(|_| OvertimeValidationError::SerializationFailed)
}

pub fn validate_external_url(raw: &str) -> Result<String, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("链接不能为空".into());
    }
    if trimmed.len() > 2048
        || trimmed.chars().any(|c| {
            c.is_control()
                || c.is_whitespace()
                || matches!(c, '"' | '\'' | '<' | '>' | '`' | '\\')
        })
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
    let trimmed = draft.reason.trim();
    lines.push(format!(
        "加班原因：{}",
        if trimmed.is_empty() { "（待填写）" } else { trimmed }
    ));
    lines.join("\n")
}

// MARK: - Submission Confirmation State Machine

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OvertimeSubmissionConfirmation {
    pub day: String,
    pub start_text: String,
    pub end_text: String,
    pub rounded_hours_text: String,
    pub reason: String,
    pub form_values_json: String,
    pub summary_text: String,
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
    let trimmed_reason = confirmation.reason.trim();
    if trimmed_reason.is_empty() || trimmed_reason.contains(FORECAST_PLACEHOLDER_REASON) {
        return Err(OvertimeValidationError::EmptyReason);
    }
    let parsed: BTreeMap<String, String> = serde_json::from_str(&confirmation.form_values_json)
        .map_err(|_| OvertimeValidationError::SerializationFailed)?;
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
    ) -> Result<OvertimeSubmissionConfirmation, OvertimeValidationError> {
        if self.is_submitting() {
            return Err(OvertimeValidationError::AlreadySubmitting);
        }
        if forecast.is_some_and(|f| f.has_required_self_select) {
            return Err(OvertimeValidationError::RequiredSelfSelectNotSupported);
        }
        let form_values_json = serialize_form_values(draft, schema, false)?;
        let (start_ms, end_ms) = draft
            .parsed_interval()
            .ok_or(OvertimeValidationError::InvalidTimeRange)?;
        let breakdown = calculate_duration(start_ms, end_ms, rule);
        let confirmation = OvertimeSubmissionConfirmation {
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
    let step_value = val_f64(obj.get("stepValue"))
        .filter(|&v| v > 0.0)
        .unwrap_or(0.5);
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
    let work_day = parse_duration_rule(settings.get("workDay").and_then(Value::as_object))
        .unwrap_or_default();
    let rest_day = parse_duration_rule(settings.get("restDay").and_then(Value::as_object))
        .unwrap_or_else(|| work_day.clone());
    let holiday = parse_duration_rule(settings.get("holiday").and_then(Value::as_object))
        .unwrap_or_else(|| rest_day.clone());
    Some(OvertimeRule {
        source: OvertimeRuleSource::Enterprise,
        work_day,
        rest_day,
        holiday,
    })
}

fn valid_dept_id(v: Option<&Value>) -> Option<String> {
    let s = val_str(v)?;
    let trimmed = s.trim();
    if trimmed.is_empty() || trimmed == "0" {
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
                                if let Some(id) = valid_dept_id(dobj.get("deptId").or_else(|| dobj.get("id"))) {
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

fn pair_labels(raw: Option<&Value>) -> (String, String) {
    if let Some(Value::Array(arr)) = raw {
        let strs: Vec<String> = arr
            .iter()
            .filter_map(|v| val_str(Some(v)))
            .filter(|s| !s.is_empty())
            .collect();
        if strs.len() >= 2 {
            return (strs[0].clone(), strs[1].clone());
        }
    }
    if let Some(Value::String(s)) = raw {
        let parts: Vec<String> = s
            .split(',')
            .map(|p| p.trim().to_string())
            .filter(|p| !p.is_empty())
            .collect();
        if parts.len() >= 2 {
            return (parts[0].clone(), parts[1].clone());
        }
    }
    ("开始时间".to_string(), "结束时间".to_string())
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

    for item in items {
        let Some(obj) = item.as_object() else { continue };
        let component = val_str(obj.get("componentName").or_else(|| obj.get("type"))).unwrap_or_default();
        let props = obj.get("props").and_then(Value::as_object);
        let label = primary_label(props.and_then(|p| p.get("label"))).unwrap_or_else(|| component.clone());
        let id = val_str(props.and_then(|p| p.get("id")).or_else(|| obj.get("id")))
            .unwrap_or_else(|| label.clone());
        let required = val_bool(props.and_then(|p| p.get("required"))).unwrap_or(false);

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
                        let Some(cobj) = child.as_object() else { continue };
                        let ccomp = val_str(cobj.get("componentName").or_else(|| cobj.get("type")))
                            .unwrap_or_default();
                        let cprops = cobj.get("props").and_then(Value::as_object);
                        let creq = val_bool(cprops.and_then(|p| p.get("required"))).unwrap_or(false);
                        let clabel = primary_label(cprops.and_then(|p| p.get("label")))
                            .unwrap_or_else(|| ccomp.clone());
                        if ccomp == "DDDateRangeField" {
                            let (sl, el) = pair_labels(cprops.and_then(|p| p.get("label")));
                            let fmt = val_str(cprops.and_then(|p| p.get("format")))
                                .unwrap_or_else(|| "yyyy-MM-dd HH:mm".to_string());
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
                            degraded_reasons.push(format!(
                                "明细内包含暂不支持的必填子控件「{clabel}」({ccomp})"
                            ));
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
                if date_range.is_none() {
                    let (sl, el) = pair_labels(props.and_then(|p| p.get("label")));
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

    if reason_field.is_none() {
        if let Some(pos) = text_candidates.iter().position(|t| t.required) {
            let mut picked = text_candidates.remove(pos);
            picked.required = true;
            picked.is_multiline = true;
            reason_field = Some(picked);
        }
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

pub fn parse_initiated_instances(data: &[u8]) -> Vec<(String, String, Option<String>)> {
    let Some(root) = parse_json(data) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    let mut seen = BTreeSet::new();

    fn visit(
        v: &Value,
        out: &mut Vec<(String, String, Option<String>)>,
        seen: &mut BTreeSet<String>,
    ) {
        match v {
            Value::Array(arr) => {
                for item in arr {
                    visit(item, out, seen);
                }
            }
            Value::Object(obj) => {
                if let Some(id) = val_str(
                    obj.get("processInstanceId")
                        .or_else(|| obj.get("instanceId"))
                        .or_else(|| obj.get("id")),
                ) {
                    let trimmed = id.trim().to_string();
                    if !trimmed.is_empty()
                        && (obj.contains_key("status")
                            || obj.contains_key("processInstanceId")
                            || obj.contains_key("instanceId"))
                    {
                        let status = val_str(obj.get("status"))
                            .unwrap_or_else(|| "RUNNING".to_string())
                            .to_uppercase();
                        let result = val_str(obj.get("result").or_else(|| obj.get("bizAction")))
                            .unwrap_or_default()
                            .to_lowercase();
                        let title = val_str(obj.get("title"));
                        let ignored_status = matches!(
                            status.as_str(),
                            "TERMINATED" | "CANCELED" | "CANCELLED" | "ABORTED" | "DELETED"
                        );
                        let ignored_result = matches!(
                            result.as_str(),
                            "refuse" | "refused" | "rejected" | "revoke" | "revoked"
                        );
                        if !ignored_status && !ignored_result && seen.insert(trimmed.clone()) {
                            out.push((trimmed, status, title));
                        }
                    }
                }
                for key in ["list", "instances", "items", "result", "data"] {
                    if let Some(child) = obj.get(key) {
                        visit(child, out, seen);
                    }
                }
            }
            _ => {}
        }
    }

    visit(&root, &mut out, &mut seen);
    out
}

fn extract_leading_date(text: &str) -> Option<String> {
    let trimmed = text.trim();
    if trimmed.len() < 10 || !trimmed.is_char_boundary(10) {
        return None;
    }
    let prefix = &trimmed[..10];
    let parts: Vec<&str> = prefix.split('-').collect();
    if parts.len() != 3
        || parts[0].len() != 4
        || parts[1].len() != 2
        || parts[2].len() != 2
        || !parts.iter().all(|p| p.bytes().all(|b| b.is_ascii_digit()))
    {
        return None;
    }
    clock::date_on_day("00:00", prefix)?;
    Some(prefix.to_string())
}

pub fn parse_applied_days_from_detail(
    data: &[u8],
    fallback_instance_id: &str,
    fallback_status: &str,
) -> Vec<AppliedOvertimeRecord> {
    let Some(root) = parse_json(data) else {
        return Vec::new();
    };
    let container = root
        .as_object()
        .and_then(|o| {
            o.get("result")
                .and_then(Value::as_object)
                .or_else(|| o.get("data").and_then(Value::as_object))
                .or(Some(o))
        });
    let instance_id = container
        .and_then(|c| val_str(c.get("processInstanceId").or_else(|| c.get("instanceId"))))
        .unwrap_or_else(|| fallback_instance_id.to_string());
    let status = container
        .and_then(|c| val_str(c.get("status")))
        .unwrap_or_else(|| fallback_status.to_string());
    let title = container.and_then(|c| val_str(c.get("title")));

    let mut days = BTreeSet::new();

    fn is_skipped_component(obj: &Map<String, Value>) -> bool {
        const SKIPPED_TYPES: &[&str] = &[
            "textfield",
            "textareafield",
            "ddselectfield",
            "ddmultiselectfield",
            "radiofield",
            "textnote",
            "numberfield",
            "moneyfield",
            "ddattachment",
            "ddphotofield",
            "imagefield",
            "attachmentfield",
        ];
        if let Some(raw_type) = val_str(
            obj.get("componentType")
                .or_else(|| obj.get("component_type"))
                .or_else(|| obj.get("componentName")),
        ) {
            let lowered = raw_type.trim().to_lowercase();
            if !lowered.is_empty() {
                return SKIPPED_TYPES.contains(&lowered.as_str());
            }
        }
        if let Some(field_name) = val_str(obj.get("name")) {
            let trimmed = field_name.trim();
            if !trimmed.is_empty() && !trimmed.starts_with('[') {
                const SKIPPED_NAME_KEYWORDS: &[&str] =
                    &["原因", "事由", "备注", "说明", "假日", "核算", "多人"];
                return SKIPPED_NAME_KEYWORDS.iter().any(|kw| trimmed.contains(kw));
            }
        }
        false
    }

    fn extract_days(v: &Value, days: &mut BTreeSet<String>) {
        match v {
            Value::String(s) => {
                let trimmed = s.trim();
                if trimmed.starts_with('[') || trimmed.starts_with('{') {
                    if let Ok(parsed) = serde_json::from_str::<Value>(trimmed) {
                        extract_days(&parsed, days);
                        return;
                    }
                }
                if let Some(d) = extract_leading_date(trimmed) {
                    days.insert(d);
                }
            }
            Value::Array(arr) => {
                if arr.len() == 2 {
                    if let (Some(a), Some(b)) = (arr[0].as_str(), arr[1].as_str()) {
                        if let (Some(start_day), Some(_)) =
                            (extract_leading_date(a), extract_leading_date(b))
                        {
                            days.insert(start_day);
                            return;
                        }
                    }
                }
                for item in arr {
                    extract_days(item, days);
                }
            }
            Value::Object(obj) => {
                if is_skipped_component(obj) {
                    return;
                }
                if let Some(val) = obj.get("value") {
                    extract_days(val, days);
                }
                if let Some(ext) = obj.get("extValue") {
                    extract_days(ext, days);
                }
                for key in [
                    "formComponentValues",
                    "form_component_values",
                    "result",
                    "data",
                    "rowValue",
                ] {
                    if let Some(child) = obj.get(key) {
                        extract_days(child, days);
                    }
                }
            }
            _ => {}
        }
    }

    extract_days(&root, &mut days);
    days.into_iter()
        .map(|day| AppliedOvertimeRecord {
            day,
            instance_id: instance_id.clone(),
            status: status.clone(),
            title: title.clone(),
        })
        .collect()
}

pub fn parse_forecast(data: &[u8]) -> Result<OvertimeForecast, DingTalkError> {
    let root = parse_json(data).ok_or(DingTalkError::UnexpectedResponse)?;
    let root_obj = root.as_object().ok_or(DingTalkError::UnexpectedResponse)?;
    let container = root_obj
        .get("result")
        .and_then(Value::as_object)
        .or_else(|| root_obj.get("data").and_then(Value::as_object))
        .unwrap_or(root_obj);

    let raw_nodes = container
        .get("workflowActivityRuleVOs")
        .and_then(Value::as_array)
        .or_else(|| {
            container
                .get("workflow_activity_rule_vos")
                .and_then(Value::as_array)
        })
        .or_else(|| container.get("activityRules").and_then(Value::as_array))
        .cloned()
        .unwrap_or_default();

    let explicit_success = val_bool(
        container
            .get("forecastSuccess")
            .or_else(|| container.get("success")),
    );
    let success = explicit_success.unwrap_or(!raw_nodes.is_empty());

    let mut nodes = Vec::new();
    for (idx, item) in raw_nodes.iter().enumerate() {
        let Some(obj) = item.as_object() else { continue };
        let id = val_str(obj.get("activityId").or_else(|| obj.get("id")))
            .unwrap_or_else(|| format!("node_{idx}"));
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
        let target_select = explicit_target_select.unwrap_or(semantic_self_select);
        let required = val_bool(obj.get("required").or_else(|| obj.get("isRequired")))
            .unwrap_or_else(|| {
                if target_select {
                    workflow_actor
                        .and_then(|wa| val_bool(wa.get("required")))
                        .unwrap_or(true)
                } else {
                    false
                }
            });

        let mut actors = Vec::new();
        for key in ["actors", "approvers", "users", "userList", "actorList"] {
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

    let has_required_self_select = nodes.iter().any(|n| n.is_required_self_select());
    Ok(OvertimeForecast {
        success,
        nodes,
        has_required_self_select,
    })
}

pub fn parse_created_instance_id(data: &[u8]) -> Option<String> {
    let root = parse_json(data)?;
    let root_obj = root.as_object()?;
    let containers = [
        root_obj.get("result").and_then(Value::as_object),
        root_obj.get("data").and_then(Value::as_object),
        Some(root_obj),
    ];
    for obj in containers.into_iter().flatten() {
        if let Some(id) = val_str(
            obj.get("instanceId")
                .or_else(|| obj.get("processInstanceId"))
                .or_else(|| obj.get("id")),
        ) {
            if !id.is_empty() {
                return Some(id);
            }
        }
    }
    None
}
