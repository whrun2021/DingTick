use dingtick_windows_lib::core::approvals::{
    parse_approval_detail, parse_approval_page, parse_preview_lines, sanitize_approval_url,
    ApprovalCategory, ApprovalListQuery,
};
use dingtick_windows_lib::core::model::{Account, DingTalkError};
use dingtick_windows_lib::dingtalk::approvals::ApprovalService;
use dingtick_windows_lib::dingtalk::overtime::CommandRunner;
use std::future::Future;
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::{Arc, Mutex};
use std::time::Duration;

fn fixtures_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("..")
        .join("..")
        .join("spec")
        .join("fixtures")
        .join("approvals")
}

fn load_fixture(name: &str) -> Vec<u8> {
    let path = fixtures_dir().join(name);
    std::fs::read(&path).unwrap_or_else(|e| panic!("failed to read {}: {e}", path.display()))
}

struct MockRunner {
    commands: Arc<Mutex<Vec<Vec<String>>>>,
    payload: Vec<u8>,
}

impl CommandRunner for MockRunner {
    fn run_command<'a>(
        &'a self,
        args: &'a [&'a str],
        _timeout: Duration,
    ) -> Pin<Box<dyn Future<Output = Result<Vec<u8>, DingTalkError>> + Send + 'a>> {
        let captured: Vec<String> = args.iter().map(|s| (*s).to_string()).collect();
        self.commands.lock().unwrap().push(captured);
        let payload = self.payload.clone();
        Box::pin(async move { Ok(payload) })
    }
}

#[test]
fn list_submitted_parses_timestamps_previews_and_filters_unsafe_urls() {
    let page = parse_approval_page(&load_fixture("list-submitted.json"), 1).unwrap();
    assert!(page.has_more);
    assert_eq!(page.page, 1);
    assert_eq!(page.items.len(), 2);

    let first = &page.items[0];
    assert_eq!(first.key, "INST-DEMO-SUB-001");
    assert_eq!(first.instance_id, "INST-DEMO-SUB-001");
    assert_eq!(first.title, "张演示提交的加班申请");
    assert_eq!(first.status, "COMPLETED");
    assert_eq!(first.create_time_ms, Some(1_781_100_000_000));
    assert_eq!(first.end_time_ms, Some(1_781_110_800_000));
    assert_eq!(first.preview_lines.len(), 5);
    assert_eq!(first.preview_lines[2], "加班原因:版本发布&联调");
    assert_eq!(
        first.url.as_deref(),
        Some("https://aflow.dingtalk.com/dingtalk/mobile/homepage.htm?corpid=corp_demo&procInstId=INST-DEMO-SUB-001#approval")
    );

    let second = &page.items[1];
    assert_eq!(second.create_time_ms, Some(1_781_200_000_000));
    assert_eq!(second.end_time_ms, None);
    assert_eq!(second.preview_lines, vec!["请假类型:年假", "时长:1天"]);
    assert_eq!(second.url, None);

    assert_eq!(
        sanitize_approval_url(Some("https://dingtalk.com@evil.example/x")),
        None
    );
    assert_eq!(
        sanitize_approval_url(Some("https://evil.example/dingtalk.com")),
        None
    );
    assert!(sanitize_approval_url(Some("dingtalk://dingtalkclient/action/openapp")).is_some());
}

#[test]
fn list_executed_accepts_ding_open_errcode_zero_and_builds_composite_keys() {
    let page = parse_approval_page(&load_fixture("list-executed.json"), 1).unwrap();
    assert!(!page.has_more);
    assert_eq!(page.items.len(), 2);
    assert_eq!(page.items[0].key, "INST-DEMO-EXE-001:10001");
    assert_eq!(page.items[1].key, "INST-DEMO-EXE-001:10002");
    assert_eq!(page.items[0].instance_id, page.items[1].instance_id);
}

#[test]
fn detail_complete_flattens_table_masks_attachments_and_counts_cc() {
    let detail =
        parse_approval_detail(&load_fixture("detail-complete.json"), "INST-DEMO-SUB-001").unwrap();
    assert_eq!(detail.instance_id, "INST-DEMO-SUB-001");
    assert_eq!(detail.business_id.as_deref(), Some("202606101830000001"));
    assert_eq!(detail.originator_dept_name.as_deref(), Some("研发组"));
    assert_eq!(detail.title, None);
    assert_eq!(detail.status, "COMPLETED");
    assert_eq!(detail.result.as_deref(), Some("agree"));

    assert_eq!(detail.form_fields.len(), 5);
    assert_eq!(detail.form_fields[0].group_title.as_deref(), Some("明细"));
    assert_eq!(detail.form_fields[0].value, "2026-06-10 18:30 – 2026-06-10 20:30");
    assert_eq!(detail.form_fields[1].label, "加班核算方式");
    assert_eq!(detail.form_fields[1].value, "申请调休");
    assert_eq!(detail.form_fields[2].value, "版本发布联调");
    assert_eq!(detail.form_fields[3].label, "申请人签字");
    assert_eq!(detail.form_fields[3].value, "已签字");
    assert_eq!(detail.form_fields[4].label, "现场图片");
    assert_eq!(detail.form_fields[4].value, "共 2 项图片");

    assert_eq!(detail.operation_records.len(), 3);
    assert_eq!(detail.operation_records[1].remark.as_deref(), Some("同意调休"));
    assert_eq!(detail.operation_records[1].cc_count, 0);
    assert_eq!(detail.operation_records[2].cc_count, 2);

    assert_eq!(detail.tasks.len(), 2);
    assert_eq!(detail.tasks[0].status, "COMPLETED");
    assert_eq!(detail.tasks[1].status, "RUNNING");
}

#[test]
fn detail_refused_preserves_refuse_result() {
    let detail =
        parse_approval_detail(&load_fixture("detail-refused.json"), "INST-DEMO-REF-001").unwrap();
    assert_eq!(detail.status, "COMPLETED");
    assert_eq!(detail.result.as_deref(), Some("refuse"));
    assert_eq!(detail.business_id.as_deref(), Some("202606110900000002"));
    assert_eq!(detail.form_fields.len(), 1);
    assert_eq!(detail.operation_records[0].operation_result, "REFUSE");
    assert_eq!(
        detail.operation_records[0].remark.as_deref(),
        Some("项目上线期间暂缓")
    );
    assert!(detail.tasks.is_empty());
}

#[tokio::test]
async fn approval_service_builds_expected_cli_flags_per_category() {
    let commands = Arc::new(Mutex::new(Vec::new()));
    let service = ApprovalService::new(MockRunner {
        commands: commands.clone(),
        payload: load_fixture("list-submitted.json"),
    });
    let account = Account::parse("corp_demo:user_demo", Some("示例公司"), Some("张演示")).unwrap();

    service
        .list(
            &account,
            &ApprovalListQuery {
                category: ApprovalCategory::Submitted,
                page: 2,
                limit: 20,
                query: Some("加班".into()),
                status: Some("COMPLETED".into()),
                unread_only: true,
            },
        )
        .await
        .unwrap();
    service
        .list(
            &account,
            &ApprovalListQuery {
                category: ApprovalCategory::Pending,
                page: 1,
                limit: 20,
                query: Some("请假".into()),
                status: Some("RUNNING".into()),
                unread_only: true,
            },
        )
        .await
        .unwrap();
    service
        .list(
            &account,
            &ApprovalListQuery {
                category: ApprovalCategory::Executed,
                page: 1,
                limit: 20,
                query: None,
                status: Some("RUNNING".into()),
                unread_only: false,
            },
        )
        .await
        .unwrap();
    service
        .list(
            &account,
            &ApprovalListQuery {
                category: ApprovalCategory::Cc,
                page: 1,
                limit: 20,
                query: Some("发布".into()),
                status: Some("COMPLETED".into()),
                unread_only: true,
            },
        )
        .await
        .unwrap();

    let cmds = commands.lock().unwrap();
    assert_eq!(cmds.len(), 4);
    assert_eq!(
        cmds[0],
        vec![
            "--profile", "corp_demo:user_demo", "oa", "approval", "list-submitted",
            "--limit", "20", "--page", "2", "--query", "加班", "--process-instance-status", "COMPLETED", "--format", "json"
        ]
    );
    assert_eq!(
        cmds[1],
        vec![
            "--profile", "corp_demo:user_demo", "oa", "approval", "list-pending",
            "--limit", "20", "--page", "1", "--query", "请假", "--format", "json"
        ]
    );
    assert_eq!(
        cmds[2],
        vec![
            "--profile", "corp_demo:user_demo", "oa", "approval", "list-executed",
            "--limit", "20", "--page", "1", "--process-instance-status", "RUNNING", "--format", "json"
        ]
    );
    assert_eq!(
        cmds[3],
        vec![
            "--profile", "corp_demo:user_demo", "oa", "approval", "list-cc",
            "--limit", "20", "--page", "1", "--query", "发布", "--unread-only", "--format", "json"
        ]
    );
}

#[test]
fn approval_detail_and_preview_hardening() {
    // Preserve unclosed '<' in preview lines
    assert_eq!(
        parse_preview_lines(Some("预算<5000元<br/>审批人: 张三")),
        vec!["预算<5000元", "审批人: 张三"]
    );

    // Reject explicit result: null or empty object
    assert!(parse_approval_detail(br#"{"success":true,"result":null}"#, "INST-1").is_err());
    assert!(parse_approval_detail(br#"{}"#, "INST-1").is_err());

    // Parse ISO datetime string, epoch seconds, reject 0/overflow, and expand untyped TableField
    let payload = r#"{
        "success": true,
        "result": {
            "processInstanceId": "INST-HARD-1",
            "status": "COMPLETED",
            "createTime": "2026-06-10 18:30:00",
            "finishTime": 1781089200,
            "formValueVOS": [
                {
                    "name": "加班明细",
                    "value": "[{\"rowValue\":[{\"name\":\"开始\",\"value\":\"2026-06-10 18:30\"}]}]"
                }
            ],
            "operationRecords": [
                { "showName": "提交", "type": "START_PROCESS_INSTANCE", "result": "NONE", "date": 1e25 },
                { "showName": "完成", "type": "FINISH_PROCESS_INSTANCE", "result": "NONE", "date": 0 }
            ]
        }
    }"#;
    let detail = parse_approval_detail(payload.as_bytes(), "INST-HARD-1").unwrap();
    assert!(detail.create_time_ms.is_some());
    assert_eq!(detail.finish_time_ms, Some(1_781_089_200_000));
    assert_eq!(detail.operation_records[0].date_ms, None);
    assert_eq!(detail.operation_records[1].date_ms, None);
    assert_eq!(detail.form_fields.len(), 1);
    assert_eq!(detail.form_fields[0].group_title.as_deref(), Some("加班明细"));
    assert_eq!(detail.form_fields[0].value, "2026-06-10 18:30");

    // Deeply nested table recursion terminates cleanly
    let mut nested = r#"[{"name":"叶","value":"ok"}]"#.to_string();
    for _ in 0..20 {
        let escaped = nested.replace('\\', r"\\").replace('"', r#"\""#);
        nested = format!(r#"[{{"componentType":"TableField","name":"层","value":"[{escaped}]"}}]"#);
    }
    let wrapped = format!(r#"{{"result":{{"status":"RUNNING","formValueVOS":{nested}}}}}"#);
    let deep = parse_approval_detail(wrapped.as_bytes(), "INST-DEEP").unwrap();
    assert!(deep.form_fields.is_empty());
}
