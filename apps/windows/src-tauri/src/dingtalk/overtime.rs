use crate::core::{
    clock,
    overtime::{HistoryState, OvertimeHistory},
};
use std::collections::{BTreeMap, BTreeSet};
use std::sync::{Arc, Mutex};

#[derive(Clone, Default)]
pub struct SubmissionLedger(Arc<Mutex<BTreeMap<(String, String), Vec<(AppliedOvertimeRecord, i64)>>>>);

use std::future::Future;
use std::pin::Pin;
use std::time::Duration;

use crate::core::model::{Account, DingTalkError};
use crate::core::overtime::{
    self, AppliedOvertimeRecord, OvertimeDraft, OvertimeForecast, OvertimeFormSchema, OvertimeRule,
    OvertimeSubmissionConfirmation, OvertimeTemplate, OvertimeTemplateSource,
};
use crate::core::response;

pub trait CommandRunner: Send + Sync {
    fn run_command<'a>(
        &'a self,
        args: &'a [&'a str],
        timeout: Duration,
    ) -> Pin<Box<dyn Future<Output = Result<Vec<u8>, DingTalkError>> + Send + 'a>>;
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum SubmitOutcome {
    Submitted {
        #[serde(rename = "instanceId")]
        instance_id: String,
    },
    PendingVerification,
}

fn submission_outcome(data: Result<Vec<u8>, DingTalkError>) -> Result<SubmitOutcome, String> {
    let error = match data {
        Ok(raw) => {
            let rejected = response::has_business_error(&raw);
            if !rejected {
                if let Some(instance_id) = overtime::parse_created_instance_id(&raw) {
                    return Ok(SubmitOutcome::Submitted { instance_id });
                }
            }
            // Some CLI errors only contain a code, without an explicit success flag.
            let error = super::classify_error(&String::from_utf8_lossy(&raw).to_lowercase());
            if !rejected && error == DingTalkError::CommandFailed {
                return Ok(SubmitOutcome::PendingVerification);
            }
            error
        }
        Err(error) => error,
    };
    match error {
        DingTalkError::Timeout | DingTalkError::Offline | DingTalkError::UnexpectedResponse => {
            Ok(SubmitOutcome::PendingVerification)
        }
        DingTalkError::Denied => Err("无权提交此审批，请核实权限或在钉钉中打开".into()),
        DingTalkError::CommandFailed => Err("无法提交申请，请核对表单和权限".into()),
        other => Err(other.to_string()),
    }
}

pub struct OvertimeService<R: CommandRunner> {
    runner: R,
    ledger: SubmissionLedger,
    now: fn() -> i64,
}

impl<R: CommandRunner> OvertimeService<R> {
    pub fn new(runner: R) -> Self {
        Self {
            runner,
            now: clock::now_ms,
            ledger: SubmissionLedger::default(),
        }
    }

    pub fn shared(runner: R, ledger: &SubmissionLedger) -> Self {
        Self {
            runner,
            now: clock::now_ms,
            ledger: ledger.clone(),
        }
    }

    pub fn with_clock(mut self, now: fn() -> i64) -> Self {
        self.now = now;
        self
    }

    pub async fn fetch_rule(&self, account: &Account) -> OvertimeRule {
        let res = self
            .run_profile(
                &[
                    "attendance",
                    "+get-complex-overtime-setting",
                    "--users",
                    &account.user_id,
                ],
                account,
                Duration::from_secs(20),
            )
            .await;
        match res {
            Ok(data) => overtime::parse_overtime_rule(&data).unwrap_or_else(OvertimeRule::fallback),
            Err(_) => OvertimeRule::fallback(),
        }
    }

    pub async fn fetch_dept_id(&self, account: &Account) -> String {
        if let Ok(data) = self
            .run_profile(&["contact", "user", "get-self"], account, Duration::from_secs(15))
            .await
        {
            if let Some(dept) = overtime::parse_dept_id(&data) {
                return dept;
            }
        }
        if let Ok(data) = self
            .run_profile(
                &["contact", "user", "get", "--ids", &account.user_id],
                account,
                Duration::from_secs(15),
            )
            .await
        {
            if let Some(dept) = overtime::parse_dept_id(&data) {
                return dept;
            }
        }
        String::new()
    }

    pub async fn discover_templates(
        &self,
        account: &Account,
    ) -> Result<Vec<OvertimeTemplate>, DingTalkError> {
        if let Ok(data) = self
            .run_profile(
                &["attendance", "+get-approve-template", "--type", "overtime"],
                account,
                Duration::from_secs(20),
            )
            .await
        {
            let primary = overtime::parse_approve_templates(&data, OvertimeTemplateSource::Attendance);
            if !primary.is_empty() {
                return Ok(primary);
            }
        }

        let fallback = self
            .run_profile(
                &["oa", "+search-forms", "--query", "加班"],
                account,
                Duration::from_secs(20),
            )
            .await?;
        Ok(overtime::parse_approve_templates(
            &fallback,
            OvertimeTemplateSource::OaSearch,
        ))
    }

    pub async fn fetch_form_schema(
        &self,
        account: &Account,
        template: &OvertimeTemplate,
    ) -> Result<OvertimeFormSchema, DingTalkError> {
        let data = self
            .run_profile(
                &[
                    "oa",
                    "approval",
                    "form-schema",
                    "--process-code",
                    &template.process_code,
                ],
                account,
                Duration::from_secs(20),
            )
            .await?;
        overtime::parse_form_schema(&data, &template.process_code, &template.name)
    }

    pub async fn fetch_applied_records(
        &self,
        account: &Account,
        process_code: &str,
        month_start_iso: &str,
        month_end_iso: &str,
    ) -> OvertimeHistory {
        self.history(account, process_code, month_start_iso, month_end_iso, false)
            .await
    }

    pub async fn history(
        &self,
        account: &Account,
        process_code: &str,
        start_iso: &str,
        end_iso: &str,
        verify: bool,
    ) -> OvertimeHistory {
        let (Some(start), Some(end)) = (clock::parse_absolute(start_iso), clock::parse_absolute(end_iso))
        else {
            return OvertimeHistory::default();
        };
        let month = &clock::day(start)[..7];
        let key = (account.id.clone(), process_code.to_string());
        let pending: Vec<_> = self
            .ledger
            .0
            .lock()
            .unwrap()
            .get(&key)
            .into_iter()
            .flatten()
            .filter(|(r, _)| verify && r.status == "PENDING" && r.day.starts_with(month))
            .cloned()
            .collect();
        // An application can be initiated before or after the overtime month.
        let now = (self.now)();
        let day = 86_400_000;
        let mut lower = start - 35 * day;
        let mut upper = (now + day).min(end + 35 * day);
        for (_, since) in &pending {
            lower = lower.min(since - 300_000);
            upper = upper.max(now + 300_000).max(since + 300_000);
        }
        let mut seen = BTreeSet::new();
        let mut history = OvertimeHistory::default();
        let (mut failed, mut listed) = (false, false);
        let mut from = lower;
        while from < upper && !history.history_truncated {
            let to = upper.min(from + 119 * day);
            let mut cursor = "0".to_owned();
            for index in 0..5 {
                let raw = self
                    .run_profile(
                        &[
                            "oa",
                            "approval",
                            "list-initiated",
                            "--process-code",
                            process_code,
                            "--start",
                            &clock::to_beijing(from).to_rfc3339(),
                            "--end",
                            &clock::to_beijing(to).to_rfc3339(),
                            "--cursor",
                            &cursor,
                            "--limit",
                            "20",
                        ],
                        account,
                        Duration::from_secs(15),
                    )
                    .await;
                let Some(page) = raw.ok().and_then(|v| overtime::history_page(&v)) else {
                    failed = true;
                    break;
                };
                listed = true;
                failed |= page.incomplete;
                for (id, status, _, _) in page.items {
                    if !seen.insert(id.clone()) {
                        continue;
                    }
                    let raw = self
                        .run_profile(
                            &["oa", "approval", "detail", "--instance-id", &id],
                            account,
                            Duration::from_secs(12),
                        )
                        .await;
                    if let Some((records, bad)) =
                        raw.ok().and_then(|v| overtime::history_detail(&v, &id, &status))
                    {
                        failed |= bad;
                        history.records.extend(records);
                    } else {
                        failed = true;
                    }
                }
                if !page.more {
                    break;
                }
                history.history_truncated = index == 4;
                cursor = page.cursor.unwrap_or_else(|| ((index + 1) * 20).to_string());
            }
            from = to;
        }
        let empty = history.records.is_empty();
        history.boundary_records = history
            .records
            .iter()
            .filter(|r| !r.day.starts_with(month) && r.end_ms > start)
            .cloned()
            .collect();
        history.records.retain(|r| r.day.starts_with(month));
        history.state = if history.history_truncated {
            HistoryState::Partial
        } else if !listed || (failed && empty) {
            HistoryState::Unknown
        } else if failed {
            HistoryState::Partial
        } else if history.records.is_empty() {
            HistoryState::VerifiedEmpty
        } else {
            HistoryState::VerifiedWithRecords
        };
        let mut ledger = self.ledger.0.lock().unwrap();
        let entries = ledger.entry(key).or_default();
        if history.complete() {
            for (record, since) in pending {
                if !(lower..from).contains(&since) {
                    continue;
                }
                let Some(index) = entries.iter().position(|(r, _)| r == &record) else {
                    continue;
                };
                entries.remove(index);
                if let Some(found) = history
                    .records
                    .iter()
                    .find(|r| r.start_ms == record.start_ms && r.end_ms == record.end_ms)
                {
                    entries.push((
                        AppliedOvertimeRecord {
                            status: "SUBMITTED".into(),
                            ..found.clone()
                        },
                        since,
                    ));
                }
            }
        }
        for (entry, _) in entries.iter() {
            history.records.retain(|r| {
                r.instance_id != entry.instance_id || r.start_ms != entry.start_ms || r.end_ms != entry.end_ms
            });
            history.records.insert(0, entry.clone());
        }
        if history.state == HistoryState::VerifiedEmpty && !history.records.is_empty() {
            history.state = HistoryState::VerifiedWithRecords
        }
        history
    }

    pub async fn forecast_process(
        &self,
        account: &Account,
        process_code: &str,
        dept_id: &str,
        draft: &OvertimeDraft,
        schema: &OvertimeFormSchema,
    ) -> Result<OvertimeForecast, String> {
        let form_values = overtime::serialize_form_values(draft, schema, true).map_err(|e| e.to_string())?;
        let data = self
            .run_profile(
                &[
                    "oa",
                    "approval",
                    "forecast-process",
                    "--process-code",
                    process_code,
                    "--dept-id",
                    dept_id,
                    "--form-values",
                    &form_values,
                ],
                account,
                Duration::from_secs(20),
            )
            .await
            .map_err(|e| e.to_string())?;
        overtime::parse_forecast(&data).map_err(|e| e.to_string())
    }

    pub async fn submit_confirmed(
        &self,
        account: &Account,
        process_code: &str,
        dept_id: &str,
        confirmation: &OvertimeSubmissionConfirmation,
        warnings_acknowledged: bool,
    ) -> Result<SubmitOutcome, String> {
        overtime::validate_confirmation_payload(confirmation).map_err(|e| e.to_string())?;
        let context = &confirmation.context;
        if context.account_id != account.id
            || Some(context.corp_id.as_str()) != account.id.split(':').next()
            || context.dept_id != dept_id
            || dept_id.is_empty()
            || dept_id == "-1"
            || confirmation.schema.process_code != process_code
            || process_code.is_empty()
        {
            return Err("提交上下文已失效".into());
        }
        if !warnings_acknowledged && context.history.needs_confirmation(&confirmation.day) {
            return Err("请明确确认历史核验提示".into());
        }
        let key = (account.id.clone(), process_code.to_owned());
        let (start_ms, end_ms) = confirmation.draft.parsed_interval().ok_or("时间无效")?;
        let token = uuid::Uuid::new_v4().to_string();
        {
            let mut ledger = self.ledger.0.lock().unwrap();
            let entries = ledger.entry(key.clone()).or_default();
            if let Some((r, _)) = entries.iter().find(|(r, _)| r.overlaps(&confirmation.draft)) {
                return Err(format!(
                    "与在途或已受理时段重叠：{} – {}",
                    clock::format_date_time(r.start_ms),
                    clock::format_date_time(r.end_ms)
                ));
            }
            entries.push((
                AppliedOvertimeRecord {
                    start_ms,
                    end_ms,
                    day: confirmation.day.clone(),
                    instance_id: token.clone(),
                    status: "SENDING".into(),
                    title: None,
                },
                (self.now)(),
            ));
        }
        let data = self
            .run_profile(
                &[
                    "oa",
                    "approval",
                    "create-instance",
                    "--process-code",
                    process_code,
                    "--dept-id",
                    dept_id,
                    "--form-values",
                    &confirmation.form_values_json,
                    "--yes",
                ],
                account,
                Duration::from_secs(30),
            )
            .await;
        let outcome = submission_outcome(data);
        let mut ledger = self.ledger.0.lock().unwrap();
        let entries = ledger.entry(key).or_default();
        if let Some(index) = entries.iter().position(|(r, _)| r.instance_id == token) {
            match &outcome {
                Ok(SubmitOutcome::Submitted { instance_id }) => {
                    entries[index].0.status = "SUBMITTED".into();
                    entries[index].0.instance_id = instance_id.clone();
                }
                Ok(SubmitOutcome::PendingVerification) => entries[index].0.status = "PENDING".into(),
                Err(_) => {
                    entries.remove(index);
                }
            }
        }
        outcome
    }

    async fn run_profile(
        &self,
        args: &[&str],
        account: &Account,
        timeout: Duration,
    ) -> Result<Vec<u8>, DingTalkError> {
        let mut full = Vec::with_capacity(args.len() + 4);
        full.push("--profile");
        full.push(account.id.as_str());
        full.extend_from_slice(args);
        full.push("--format");
        full.push("json");

        match self.runner.run_command(&full, timeout).await {
            Ok(data) => Ok(data),
            Err(err)
                if matches!(
                    err,
                    DingTalkError::Authentication | DingTalkError::CommandFailed | DingTalkError::Denied
                ) =>
            {
                if let Ok(status) = self
                    .runner
                    .run_command(
                        &[
                            "--profile",
                            account.id.as_str(),
                            "auth",
                            "status",
                            "--format",
                            "json",
                        ],
                        Duration::from_secs(10),
                    )
                    .await
                {
                    if response::confirmed_logout(&status) {
                        return Err(DingTalkError::Authentication);
                    }
                }
                Err(err)
            }
            Err(err) => Err(err),
        }
    }
}
