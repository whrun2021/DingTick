use std::collections::BTreeMap;
use std::future::Future;
use std::pin::Pin;
use std::time::Duration;

use crate::core::model::{Account, DingTalkError};
use crate::core::overtime::{
    self, AppliedOvertimeRecord, OvertimeDraft, OvertimeForecast, OvertimeFormSchema, OvertimeRule,
    OvertimeSubmissionConfirmation, OvertimeTemplate, OvertimeTemplateSource,
    OvertimeValidationError,
};
use crate::core::response;

pub trait CommandRunner: Send + Sync {
    fn run_command<'a>(
        &'a self,
        args: &'a [&'a str],
        timeout: Duration,
    ) -> Pin<Box<dyn Future<Output = Result<Vec<u8>, DingTalkError>> + Send + 'a>>;
}

pub struct OvertimeService<R: CommandRunner> {
    runner: R,
}

impl<R: CommandRunner> OvertimeService<R> {
    pub fn new(runner: R) -> Self {
        Self { runner }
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
            .run_profile(
                &["contact", "user", "get-self"],
                account,
                Duration::from_secs(15),
            )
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
        "-1".to_string()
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
            let primary =
                overtime::parse_approve_templates(&data, OvertimeTemplateSource::Attendance);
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
    ) -> (BTreeMap<String, AppliedOvertimeRecord>, Option<String>) {
        let list_res = self
            .run_profile(
                &[
                    "oa",
                    "approval",
                    "list-initiated",
                    "--process-code",
                    process_code,
                    "--start",
                    month_start_iso,
                    "--end",
                    month_end_iso,
                    "--cursor",
                    "0",
                    "--limit",
                    "20",
                ],
                account,
                Duration::from_secs(15),
            )
            .await;

        let Ok(list_data) = list_res else {
            return (
                BTreeMap::new(),
                Some("本月已提交单据防重检查暂不可用（不影响填写）。".to_string()),
            );
        };
        let instances = overtime::parse_initiated_instances(&list_data);
        if instances.is_empty() {
            return (BTreeMap::new(), None);
        }

        let mut by_day = BTreeMap::new();
        let mut detail_failures = 0usize;
        for (inst_id, status, _) in instances {
            match self
                .run_profile(
                    &["oa", "approval", "detail", "--instance-id", &inst_id],
                    account,
                    Duration::from_secs(12),
                )
                .await
            {
                Ok(detail_data) => {
                    for rec in overtime::parse_applied_days_from_detail(
                        &detail_data,
                        &inst_id,
                        &status,
                    ) {
                        by_day.entry(rec.day.clone()).or_insert(rec);
                    }
                }
                Err(_) => {
                    detail_failures += 1;
                }
            }
        }
        let warning = if detail_failures > 0 {
            Some("部分历史加班单详情未能读取，防重标记可能不完整。".to_string())
        } else {
            None
        };
        (by_day, warning)
    }

    pub async fn forecast_process(
        &self,
        account: &Account,
        process_code: &str,
        dept_id: &str,
        draft: &OvertimeDraft,
        schema: &OvertimeFormSchema,
    ) -> Result<OvertimeForecast, String> {
        let form_values = overtime::serialize_form_values(draft, schema, true)
            .map_err(|e| e.to_string())?;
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
    ) -> Result<Option<String>, String> {
        if confirmation.reason.trim().is_empty() {
            return Err(OvertimeValidationError::EmptyReason.to_string());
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
            .await
            .map_err(|e| e.to_string())?;
        Ok(overtime::parse_created_instance_id(&data))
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
                    DingTalkError::Authentication
                        | DingTalkError::CommandFailed
                        | DingTalkError::Denied
                ) =>
            {
                if let Ok(status) = self
                    .runner
                    .run_command(
                        &["--profile", account.id.as_str(), "auth", "status", "--format", "json"],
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
