pub mod approvals;
pub mod overtime;

use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;
use tokio::process::Command;
use uuid::Uuid;

use crate::core::model::{Account, BreakInterval, DingTalkError, Punch, Schedule, Snapshot};
use crate::core::{clock, response};

#[cfg(windows)]
const EXE_NAME: &str = "dws.exe";
#[cfg(not(windows))]
const EXE_NAME: &str = "dws";

#[derive(Debug, Clone)]
pub struct DingTalkClient {
    executable: Option<PathBuf>,
    resource_dir: Option<PathBuf>,
}

impl DingTalkClient {
    pub fn new(resource_dir: Option<PathBuf>) -> Self {
        let executable = Self::find_executable(resource_dir.as_deref());
        Self {
            executable,
            resource_dir,
        }
    }

    pub fn with_executable(executable: PathBuf) -> Self {
        Self {
            executable: Some(executable),
            resource_dir: None,
        }
    }

    pub fn has_executable(&self) -> bool {
        self.executable.is_some()
    }

    pub fn find_executable(resource_dir: Option<&Path>) -> Option<PathBuf> {
        for var in ["DINGTICK_DWS", "WORKTERMINAL_DWS"] {
            if let Ok(path) = std::env::var(var) {
                let candidate = PathBuf::from(path);
                if candidate.is_file() {
                    return Some(candidate);
                }
            }
        }

        let mut search_dirs: Vec<PathBuf> = Vec::new();
        if let Some(home) = dirs::home_dir() {
            search_dirs.push(home.join(".local").join("bin"));
            search_dirs.push(home.join(".dws").join("bin"));
            search_dirs.push(home.join("bin"));
        }
        #[cfg(windows)]
        if let Some(local_app_data) = dirs::data_local_dir() {
            search_dirs.push(local_app_data.join("Microsoft").join("WinGet").join("Links"));
            search_dirs.push(local_app_data.join("dws").join("bin"));
        }
        #[cfg(not(windows))]
        {
            search_dirs.push(PathBuf::from("/opt/homebrew/bin"));
            search_dirs.push(PathBuf::from("/usr/local/bin"));
        }
        if let Some(path_var) = std::env::var_os("PATH") {
            search_dirs.extend(std::env::split_paths(&path_var));
        }

        for dir in search_dirs {
            let candidate = dir.join(EXE_NAME);
            if candidate.is_file() {
                return Some(candidate);
            }
        }

        if let Some(res_dir) = resource_dir {
            let bundled = res_dir.join(EXE_NAME);
            if bundled.is_file() {
                return Some(bundled);
            }
        }

        None
    }

    pub async fn login(&self) -> Result<(), DingTalkError> {
        let _ = self.run(&["auth", "login"], Duration::from_secs(300)).await?;
        Ok(())
    }

    pub async fn accounts(&self) -> Result<Vec<Account>, DingTalkError> {
        let data = self
            .run(&["profile", "list", "--format", "json"], Duration::from_secs(20))
            .await?;
        response::accounts(&data)
    }

    pub async fn schedule(&self, account: &Account, day: &str) -> Result<Schedule, DingTalkError> {
        let data = self.schedule_range(account, day, day).await?;
        response::schedule(&data, &account.user_id, day)
    }

    pub async fn upcoming_schedules(
        &self,
        account: &Account,
        now_ms: i64,
    ) -> Result<Vec<Snapshot>, DingTalkError> {
        let days: Vec<_> = (1..=7).map(|i| clock::day(now_ms + i * 86_400_000)).collect();
        let data = self.schedule_range(account, &days[0], &days[days.len() - 1]).await?;
        response::upcoming_schedules(&data, account, &days, now_ms)
    }

    async fn schedule_range(
        &self,
        account: &Account,
        start: &str,
        end: &str,
    ) -> Result<Vec<u8>, DingTalkError> {
        self.read(
            &["schedule", "get", "--users", &account.user_id, "--start", start, "--end", end],
            account,
        ).await
    }

    pub async fn punch_history(&self, account: &Account, start: &str, end: &str) -> Result<Vec<u8>, DingTalkError> {
        self.read(&["+check-result", "--users", &account.user_id, "--start", start, "--end", end], account).await
    }

    pub async fn punches(
        &self,
        account: &Account,
        day: &str,
    ) -> Result<std::collections::BTreeMap<Punch, i64>, DingTalkError> {
        let data = self.punch_history(account, day, day).await?;
        response::punches(&data, &account.user_id, day)
    }

    pub async fn breaks(
        &self,
        account: &Account,
        class_id: &str,
        day: &str,
    ) -> Result<Vec<BreakInterval>, DingTalkError> {
        let data = self
            .read(&["class", "get", "--class-id", class_id], account)
            .await?;
        response::breaks(&data, class_id, day)
    }

    async fn read(&self, args: &[&str], account: &Account) -> Result<Vec<u8>, DingTalkError> {
        let mut full = vec!["--profile", account.id.as_str(), "attendance"];
        full.extend_from_slice(args);
        full.extend_from_slice(&["--format", "json"]);

        match self.run(&full, Duration::from_secs(20)).await {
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
                    .run(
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

    async fn run(&self, args: &[&str], timeout: Duration) -> Result<Vec<u8>, DingTalkError> {
        let Some(ref raw_exe) = self.executable else {
            return Err(DingTalkError::MissingCLI);
        };
        let exe = {
            let raw_exe = raw_exe.clone();
            let res_dir = self.resource_dir.clone();
            tokio::task::spawn_blocking(move || Self::resolve_runtime_executable_in(res_dir.as_deref(), &raw_exe))
                .await
                .map_err(|_| DingTalkError::CommandFailed)??
        };

        let mut cmd = Command::new(&exe);
        cmd.args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .env("TZ", "Asia/Shanghai");

        #[cfg(windows)]
        {
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            cmd.creation_flags(CREATE_NO_WINDOW);
        }

        let mut child = cmd.spawn().map_err(|_| DingTalkError::CommandFailed)?;
        let stdout_pipe = child.stdout.take();
        let stderr_pipe = child.stderr.take();

        let command = match args {
            ["--profile", _, rest @ ..] => rest,
            _ => args,
        };
        let creating = command.starts_with(&["oa", "approval", "create-instance"]);
        let wait_result = tokio::time::timeout(timeout, async {
            use tokio::io::AsyncReadExt;
            let mut out_buf = Vec::new();
            let mut err_buf = Vec::new();
            let out_fut = async {
                if let Some(mut s) = stdout_pipe {
                    if s.read_to_end(&mut out_buf).await.is_err() && creating {
                        return None;
                    }
                }
                Some(out_buf)
            };
            let err_fut = async {
                if let Some(mut s) = stderr_pipe {
                    if s.read_to_end(&mut err_buf).await.is_err() && creating {
                        return None;
                    }
                }
                Some(err_buf)
            };
            let (out, err, status) = tokio::join!(out_fut, err_fut, child.wait());
            (out, err, status)
        })
        .await;

        let (stdout, stderr, status) = match wait_result {
            Ok((Some(out), Some(err), Ok(status))) => (out, err, status),
            Ok(_) if !creating => return Err(DingTalkError::CommandFailed),
            Ok(_) => return Err(DingTalkError::UnexpectedResponse),
            Err(_) => {
                let _ = child.kill().await;
                return Err(DingTalkError::Timeout);
            }
        };

        Self::command_output(creating, status.success(), stdout, stderr)
    }

    fn command_output(
        creating: bool,
        success: bool,
        stdout: Vec<u8>,
        stderr: Vec<u8>,
    ) -> Result<Vec<u8>, DingTalkError> {
        // Creation has its own structured receipt parser, even after a nonzero exit.
        if creating {
            return Ok(if !success && stdout.iter().all(u8::is_ascii_whitespace) {
                stderr
            } else {
                stdout
            });
        }
        if !success || response::has_business_error(&stdout) {
            let combined = format!(
                "{} {}",
                String::from_utf8_lossy(&stdout),
                String::from_utf8_lossy(&stderr)
            )
            .to_lowercase();
            return Err(classify_error(&combined));
        }

        Ok(stdout)
    }

    fn resolve_runtime_executable_in(
        resource_dir: Option<&Path>,
        exe: &Path,
    ) -> Result<PathBuf, DingTalkError> {
        let Some(res_dir) = resource_dir else {
            return Ok(exe.to_path_buf());
        };
        let bundled = res_dir.join(EXE_NAME);
        if exe != bundled {
            return Ok(exe.to_path_buf());
        }

        let runtime_id_path = res_dir.join("RuntimeID.txt");
        let runtime_id = if let Ok(content) = std::fs::read_to_string(&runtime_id_path) {
            let trimmed = content.trim().to_string();
            if trimmed.len() == 64 && trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
                trimmed.to_lowercase()
            } else {
                return Err(DingTalkError::CommandFailed);
            }
        } else {
            let bytes = std::fs::read(exe).map_err(|_| DingTalkError::CommandFailed)?;
            hex::encode(Sha256::digest(&bytes))
        };

        let base_dir = dirs::data_local_dir()
            .or_else(dirs::cache_dir)
            .ok_or(DingTalkError::CommandFailed)?;
        let cache_dir = base_dir
            .join("DingTick")
            .join("DingTalk")
            .join(runtime_id);
        std::fs::create_dir_all(&cache_dir).map_err(|_| DingTalkError::CommandFailed)?;

        let installed = cache_dir.join(EXE_NAME);
        if installed.is_file() {
            return Ok(installed);
        }

        let staging = cache_dir.join(format!("{}.tmp", Uuid::new_v4()));
        std::fs::copy(exe, &staging).map_err(|_| DingTalkError::CommandFailed)?;
        if std::fs::rename(&staging, &installed).is_err() {
            let _ = std::fs::remove_file(&staging);
            if !installed.is_file() {
                return Err(DingTalkError::CommandFailed);
            }
        }
        Ok(installed)
    }
}

impl overtime::CommandRunner for DingTalkClient {
    fn run_command<'a>(
        &'a self,
        args: &'a [&'a str],
        timeout: Duration,
    ) -> std::pin::Pin<
        Box<dyn std::future::Future<Output = Result<Vec<u8>, DingTalkError>> + Send + 'a>,
    > {
        Box::pin(async move { self.run(args, timeout).await })
    }
}

pub fn classify_error(error: &str) -> DingTalkError {
    if error.contains("not found")
        && (error.contains("organization") || error.contains("profile"))
    {
        return DingTalkError::Authentication;
    }
    if [
        "not logged in",
        "please run dws auth login",
        "login_required",
        "unauthenticated",
        "invalid_grant",
        "refresh token expired",
        "未登录",
        "请重新登录",
        "登录已过期",
    ]
    .iter()
    .any(|needle| error.contains(needle))
    {
        return DingTalkError::Authentication;
    }
    if [
        "no such host",
        "network is unreachable",
        "not connected to the internet",
        "connection refused",
        "connection reset",
        "dial tcp",
        "network_error",
        "network is down",
        "no route to host",
        "unreachable network",
        "temporary failure in name resolution",
        "network connection was lost",
        "网络不可用",
        "网络连接失败",
        "无网络连接",
    ]
    .iter()
    .any(|needle| error.contains(needle))
    {
        return DingTalkError::Offline;
    }
    if ["timeout", "timed out", "deadline exceeded", "超时"]
        .iter()
        .any(|needle| error.contains(needle))
    {
        return DingTalkError::Timeout;
    }
    if [
        "permission denied",
        "permissiondenied",
        "forbidden",
        "accessdenied",
        "permission_denied",
        "无权限",
    ]
    .iter()
    .any(|needle| error.contains(needle))
    {
        return DingTalkError::Denied;
    }
    DingTalkError::CommandFailed
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn creation_output_preserves_json_even_on_unsuccessful_exit() {
        let no_id = r#"{"success":true,"result":{"instanceId":"","title":"修复 Forbidden 报错"}}"#.as_bytes();
        let invalid = br#"{"code":"InvalidParameter"}"#;
        for success in [true, false] {
            for raw in [no_id, invalid.as_slice()] {
                let output = DingTalkClient::command_output(
                    true, success, raw.to_vec(), b"PermissionDenied".to_vec(),
                )
                .unwrap();
                assert_eq!(output, raw);
            }
        }
        let diagnostic = DingTalkClient::command_output(true, false, Vec::new(), invalid.to_vec()).unwrap();
        assert_eq!(diagnostic, invalid);
    }
}
