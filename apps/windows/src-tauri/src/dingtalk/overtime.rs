use crate::core::{
    clock,
    overtime::{HistoryState, OvertimeHistory},
};
use crate::records::{RecordsDatabase, Reservation};
use std::collections::{BTreeMap, BTreeSet};
use std::io::{self, Write};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

type Entries = BTreeMap<(String, String), Vec<(AppliedOvertimeRecord, i64)>>;

#[derive(Default)]
struct LedgerState {
    entries: Entries,
    revision: i64,
}

#[derive(Clone, Default)]
pub struct SubmissionLedger {
    state: Arc<Mutex<LedgerState>>,
    database: Option<RecordsDatabase>,
    path: Option<PathBuf>,
    unavailable: bool,
}

impl SubmissionLedger {
    // The legacy writer is kept for standalone clients. The app always supplies a database.
    pub fn open(path: Option<PathBuf>) -> Self {
        Self::open_with_database(path, None)
    }

    pub fn open_with_database(path: Option<PathBuf>, database: Option<RecordsDatabase>) -> Self {
        let Some(path) = path else {
            return Self {
                unavailable: true,
                ..Self::default()
            };
        };
        let mut entries = Entries::new();
        let read = || -> io::Result<Vec<Reservation>> {
            match std::fs::read(&path) {
                Ok(raw) => Ok(serde_json::from_slice(&raw)?),
                Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(vec![]),
                Err(e) => Err(e),
            }
        };
        let unavailable = || Self {
            unavailable: true,
            ..Self::default()
        };
        let (rows, revision) = match database.as_ref().map(|db| db.submissions()).transpose() {
            Ok(Some(Some((revision, rows)))) => (rows, Some(revision)),
            Ok(_) => match read() {
                Ok(rows) => (rows, None),
                Err(_) => return unavailable(),
            },
            Err(_) => return unavailable(),
        };
        for r in &rows {
            if r.account.trim().is_empty()
                || r.process.trim().is_empty()
                || r.start >= r.end
                || r.end.saturating_sub(r.start) > 31 * 86_400_000
                || [r.start, r.end, r.initiated]
                    .iter()
                    .any(|&ms| chrono::DateTime::from_timestamp_millis(ms).is_none())
                || r.instance.as_ref().is_some_and(|id| id.trim().is_empty())
            {
                return unavailable();
            }
        }
        if revision.is_none() && database.as_ref().is_some_and(|db| db.save_submissions(&rows, None).is_err()) {
            return unavailable();
        }
        for r in rows {
            let status = if r.instance.is_some() {
                "SUBMITTED"
            } else {
                "PENDING"
            };
            entries.entry((r.account, r.process)).or_default().push((
                AppliedOvertimeRecord {
                    start_ms: r.start,
                    end_ms: r.end,
                    day: clock::day(r.start),
                    instance_id: r
                        .instance
                        .unwrap_or_else(|| uuid::Uuid::new_v4().to_string()),
                    status: status.into(),
                    title: None,
                },
                r.initiated,
            ));
        }
        Self {
            state: Arc::new(Mutex::new(LedgerState { entries, revision: revision.unwrap_or(1) })),
            database,
            path: Some(path),
            unavailable: false,
        }
    }

    pub fn available(&self) -> bool {
        !self.unavailable
    }

    fn persist(&self, state: &mut LedgerState) -> io::Result<()> {
        if self.unavailable {
            return Err(io::Error::other("加班记录不可用"));
        }
        let Some(path) = &self.path else {
            return Ok(());
        };
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let mut rows = vec![];
        for ((account, process), records) in &state.entries {
            for (r, initiated) in records {
                rows.push(Reservation {
                    account: account.clone(),
                    process: process.clone(),
                    start: r.start_ms,
                    end: r.end_ms,
                    initiated: *initiated,
                    instance: (r.status == "SUBMITTED").then(|| r.instance_id.clone()),
                });
            }
        }
        if let Some(db) = &self.database {
            db.save_submissions(&rows, Some(state.revision)).map_err(io::Error::other)?;
            state.revision += 1;
            return Ok(());
        }
        let tmp = path.with_extension(format!("{}.tmp", uuid::Uuid::new_v4()));
        let mut file = std::fs::File::create_new(&tmp)?;
        let result = (|| {
            file.write_all(&serde_json::to_vec(&rows)?)?;
            file.sync_all()?;
            drop(file);
            std::fs::rename(&tmp, path)
        })();
        if result.is_err() {
            let _ = std::fs::remove_file(tmp);
        }
        result
    }
}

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
    // A runner failure carries no structured rejection. The server may have accepted the request.
    let raw = match data {
        Ok(raw) => raw,
        Err(DingTalkError::MissingCLI) => return Err(DingTalkError::MissingCLI.to_string()),
        Err(_) => return Ok(SubmitOutcome::PendingVerification),
    };
    let error = match overtime::creation_receipt(&raw) {
        Ok(Some(instance_id)) => return Ok(SubmitOutcome::Submitted { instance_id }),
        Ok(None) => return Ok(SubmitOutcome::PendingVerification),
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
        let (Some(start), Some(end)) = (
            clock::parse_absolute(start_iso),
            clock::parse_absolute(end_iso),
        ) else {
            return OvertimeHistory::default();
        };
        let month = &clock::day(start)[..7];
        let key = (account.id.clone(), process_code.to_string());
        let day = 86_400_000;
        let tracked: Vec<_> = self
            .ledger
            .state
            .lock()
            .unwrap()
            .entries
            .get(&key)
            .into_iter()
            .flatten()
            .filter(|(r, _)| r.end_ms > start && r.start_ms < end + 31 * day)
            .cloned()
            .collect();
        // An application can be initiated before or after the overtime month.
        let now = (self.now)();
        // Cover late backfills even on ordinary reload. Query initiation windows first,
        // without walking every intervening month for an old application.
        let lower = start - 35 * day;
        let upper = (now + day).min(end + 35 * day);
        let mut windows = BTreeSet::new();
        for (_, since) in &tracked {
            if verify || !(lower..upper).contains(since) {
                let anchor = since.div_euclid(day) * day;
                windows.insert((anchor - day, anchor + 2 * day));
            }
        }
        if lower < upper {
            windows.insert((lower, upper));
        }
        let mut inactive = BTreeSet::new();
        let mut seen = BTreeSet::new();
        let mut history = OvertimeHistory::default();
        let (mut failed, mut listed) = (false, false);
        for (from, to) in windows {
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
                inactive.extend(page.inactive_ids);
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
                    if let Some((records, bad)) = raw
                        .ok()
                        .and_then(|v| overtime::history_detail(&v, &id, &status))
                    {
                        // Only an explicitly inactive detail returns an empty, complete result.
                        if !bad && records.is_empty() {
                            inactive.insert(id.clone());
                        }
                        failed |= bad;
                        history.records.extend(records);
                    } else {
                        failed = true;
                    }
                }
                if !page.more {
                    break;
                }
                history.history_truncated |= index == 4;
                cursor = page
                    .cursor
                    .unwrap_or_else(|| ((index + 1) * 20).to_string());
            }
        }
        history
            .records
            .retain(|r| !inactive.contains(&r.instance_id));
        let storage_failed = self.ledger.database.as_ref().is_some_and(|db| {
            db.record_applications(&account.id, process_code, &history.records, &inactive).is_err()
        });
        let empty = history.records.is_empty();
        history.boundary_records = history
            .records
            .iter()
            .filter(|r| !r.day.starts_with(month) && r.end_ms > start)
            .cloned()
            .collect();
        history.records.retain(|r| r.day.starts_with(month));
        history.state = if storage_failed {
            HistoryState::Unknown
        } else if history.history_truncated {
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
        let mut ledger = self.ledger.state.lock().unwrap_or_else(|e| e.into_inner());
        let entries = ledger.entries.entry(key.clone()).or_default();
        let previous = entries.clone();
        entries.retain(|(r, _)| r.status != "SUBMITTED" || !inactive.contains(&r.instance_id));
        for (entry, _) in entries.iter_mut().filter(|(r, _)| r.status == "PENDING") {
            // A complete but empty list is not proof of rejection (replication lag).
            if let Some(found) = history.records.iter().chain(&history.boundary_records).find(|r| {
                r.start_ms == entry.start_ms
                    && r.end_ms == entry.end_ms
                    && !r.instance_id.trim().is_empty()
            }) {
                entry.instance_id.clone_from(&found.instance_id);
                entry.status = "SUBMITTED".into();
            }
        }
        let changed = *entries != previous;
        if self.ledger.unavailable || (changed && self.ledger.persist(&mut ledger).is_err()) {
            ledger.entries.insert(key.clone(), previous);
            history.state = HistoryState::Unknown;
        }
        for (entry, _) in &ledger.entries[&key] {
            let records = if entry.day.starts_with(month) {
                &mut history.records
            } else if entry.end_ms > start && entry.start_ms < end + 31 * day {
                &mut history.boundary_records
            } else {
                continue;
            };
            records.retain(|r| {
                r.instance_id != entry.instance_id
                    || r.start_ms != entry.start_ms
                    || r.end_ms != entry.end_ms
            });
            records.insert(0, entry.clone());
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
            let mut ledger = self.ledger.state.lock().unwrap_or_else(|e| e.into_inner());
            let entries = ledger.entries.entry(key.clone()).or_default();
            if let Some((r, _)) = entries
                .iter()
                .find(|(r, _)| r.overlaps(&confirmation.draft))
            {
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
            if self.ledger.persist(&mut ledger).is_err() {
                ledger.entries.get_mut(&key).unwrap().pop();
                return Err(
                    "无法安全保存加班防重记录，未发送申请。请检查磁盘权限或重启后再试。".into(),
                );
            }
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
        let mut ledger = self.ledger.state.lock().unwrap_or_else(|e| e.into_inner());
        let entries = ledger.entries.entry(key.clone()).or_default();
        if let Some(index) = entries.iter().position(|(r, _)| r.instance_id == token) {
            let mut reserved = entries[index].clone();
            match &outcome {
                Ok(SubmitOutcome::Submitted { instance_id }) => {
                    entries[index].0.status = "SUBMITTED".into();
                    entries[index].0.instance_id = instance_id.clone();
                }
                Ok(SubmitOutcome::PendingVerification) => {
                    entries[index].0.status = "PENDING".into()
                }
                Err(_) => {
                    entries.remove(index);
                }
            }
            if self.ledger.persist(&mut ledger).is_err() && outcome.is_err() {
                // Retain the preflight lock if durable release failed.
                reserved.0.status = "PENDING".into();
                ledger.entries.entry(key).or_default().push(reserved);
                return Ok(SubmitOutcome::PendingVerification);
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
                if !args.starts_with(&["oa", "approval", "create-instance"])
                    && matches!(
                        err,
                        DingTalkError::Authentication
                            | DingTalkError::CommandFailed
                            | DingTalkError::Denied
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
