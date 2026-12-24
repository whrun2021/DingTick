use std::time::Duration;

use crate::core::approvals::{
    build_list_args, parse_approval_detail, parse_approval_page, ApprovalDetail, ApprovalListQuery,
    ApprovalPage,
};
use crate::core::model::{Account, DingTalkError};
use crate::core::response;
use crate::dingtalk::overtime::CommandRunner;

pub struct ApprovalService<R: CommandRunner> {
    runner: R,
}

impl<R: CommandRunner> ApprovalService<R> {
    pub fn new(runner: R) -> Self {
        Self { runner }
    }

    pub async fn list(
        &self,
        account: &Account,
        query: &ApprovalListQuery,
    ) -> Result<ApprovalPage, DingTalkError> {
        let owned_args = build_list_args(&account.id, query);
        let arg_refs: Vec<&str> = owned_args.iter().map(String::as_str).collect();
        let data = self
            .run_with_auth_check(&arg_refs, account, Duration::from_secs(18))
            .await?;
        parse_approval_page(&data, query.page)
    }

    pub async fn detail(
        &self,
        account: &Account,
        instance_id: &str,
    ) -> Result<ApprovalDetail, DingTalkError> {
        let trimmed = instance_id.trim();
        if trimmed.is_empty() {
            return Err(DingTalkError::UnexpectedResponse);
        }
        let args = [
            "--profile",
            account.id.as_str(),
            "oa",
            "approval",
            "detail",
            "--instance-id",
            trimmed,
            "--format",
            "json",
        ];
        let data = self
            .run_with_auth_check(&args, account, Duration::from_secs(15))
            .await?;
        parse_approval_detail(&data, trimmed)
    }

    async fn run_with_auth_check(
        &self,
        args: &[&str],
        account: &Account,
        timeout: Duration,
    ) -> Result<Vec<u8>, DingTalkError> {
        match self.runner.run_command(args, timeout).await {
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
