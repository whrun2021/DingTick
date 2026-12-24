use dingtick_windows_lib::core::clock;
use dingtick_windows_lib::core::model::{Account, DingTalkError, Punch, Schedule, Shift, Snapshot};
use dingtick_windows_lib::core::overtime::{
    self, OvertimeCandidate, OvertimeDraft, OvertimeDurationRule, OvertimeRule, OvertimeRuleSource,
    OvertimeSubmissionState, OvertimeSubmissionStateMachine, OvertimeTemplate, OvertimeTemplateSource,
    OvertimeValidationError, FORECAST_PLACEHOLDER_REASON,
};
use dingtick_windows_lib::core::statistics::StatisticsDay;
use dingtick_windows_lib::dingtalk::overtime::{
    CommandRunner, OvertimeService, SubmissionLedger, SubmitOutcome,
};
use serde::Deserialize;
use std::collections::BTreeMap;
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
        .join("overtime")
}

fn load_fixture(name: &str) -> Vec<u8> {
    let path = fixtures_dir().join(name);
    std::fs::read(&path).unwrap_or_else(|e| panic!("failed to read {}: {e}", path.display()))
}

fn demo_account() -> Account {
    Account::parse("corp_demo:user_demo", Some("示例公司"), Some("张示例")).unwrap()
}

struct MockRunner<F> {
    handler: F,
    commands: Arc<Mutex<Vec<Vec<String>>>>,
}

impl<F> MockRunner<F>
where
    F: Fn(&[String]) -> Result<Vec<u8>, DingTalkError> + Send + Sync,
{
    fn new(handler: F) -> (Self, Arc<Mutex<Vec<Vec<String>>>>) {
        let commands = Arc::new(Mutex::new(Vec::new()));
        (
            Self {
                handler,
                commands: Arc::clone(&commands),
            },
            commands,
        )
    }
}

impl<F> CommandRunner for MockRunner<F>
where
    F: Fn(&[String]) -> Result<Vec<u8>, DingTalkError> + Send + Sync,
{
    fn run_command<'a>(
        &'a self,
        args: &'a [&'a str],
        _timeout: Duration,
    ) -> Pin<Box<dyn Future<Output = Result<Vec<u8>, DingTalkError>> + Send + 'a>> {
        let owned: Vec<String> = args.iter().map(|s| (*s).to_string()).collect();
        self.commands.lock().unwrap().push(owned.clone());
        let res = (self.handler)(&owned);
        Box::pin(async move { res })
    }
}

#[test]
fn shared_overtime_duration_cases_match_rust() {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Fixture {
        rule: OvertimeDurationRule,
        cases: Vec<Case>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Case {
        name: String,
        start: String,
        end: String,
        meets_threshold: bool,
        raw_minutes: i64,
        skipped_minutes: i64,
        effective_minutes: i64,
        rounded_hours: f64,
    }

    let fixture: Fixture =
        serde_json::from_slice(&load_fixture("duration-cases.json")).expect("valid fixture");
    for item in fixture.cases {
        let start = clock::parse_absolute(&item.start).unwrap();
        let end = clock::parse_absolute(&item.end).unwrap();
        let bd = overtime::calculate_duration(start, end, &fixture.rule);
        assert_eq!(bd.meets_threshold, item.meets_threshold, "{}", item.name);
        assert_eq!(bd.raw_minutes, item.raw_minutes, "{}", item.name);
        assert_eq!(bd.skipped_minutes, item.skipped_minutes, "{}", item.name);
        assert_eq!(bd.effective_minutes, item.effective_minutes, "{}", item.name);
        assert!(
            (bd.rounded_hours - item.rounded_hours).abs() < 0.001,
            "{}: got {} expected {}",
            item.name,
            bd.rounded_hours,
            item.rounded_hours
        );
    }
}

#[tokio::test]
async fn enterprise_rule_parsing_and_default_fallback() {
    let account = demo_account();
    let parsed = overtime::parse_overtime_rule(&load_fixture("rule-enterprise.json")).unwrap();
    assert_eq!(parsed.source, OvertimeRuleSource::Enterprise);
    assert_eq!(parsed.work_day.start_time, 30);
    assert_eq!(parsed.work_day.skip_time_by_frames.len(), 2);
    assert_eq!(parsed.work_day.step_value, 0.5);
    assert_eq!(parsed.work_day.overtime_redress_by, "vacation");

    let (runner, _) = MockRunner::new(|_| Err(DingTalkError::Denied));
    let service = OvertimeService::new(runner);
    let fallback = service.fetch_rule(&account).await;
    assert_eq!(fallback.source, OvertimeRuleSource::Default);
    assert_eq!(fallback.work_day.start_time, 30);
}

#[tokio::test]
async fn dept_id_extraction_and_fallbacks() {
    let account = demo_account();
    assert_eq!(
        overtime::parse_dept_id(&load_fixture("dept-self.json")).as_deref(),
        Some("900101")
    );
    let obj_payload = br#"{"ok":true,"result":{"orgEmployeeModel":{"depts":[{"deptId":8080}]}}}"#;
    assert_eq!(overtime::parse_dept_id(obj_payload).as_deref(), Some("8080"));

    let (runner, _) = MockRunner::new(|args| {
        if args.iter().any(|a| a == "get-self") {
            return Err(DingTalkError::Denied);
        }
        if args.iter().any(|a| a == "--ids") {
            return Ok(br#"{"ok":true,"result":[{"deptIdList":[77701]}]}"#.to_vec());
        }
        Err(DingTalkError::CommandFailed)
    });
    let service = OvertimeService::new(runner);
    assert_eq!(service.fetch_dept_id(&account).await, "77701");

    let (fail_runner, _) = MockRunner::new(|_| Err(DingTalkError::CommandFailed));
    assert_eq!(
        OvertimeService::new(fail_runner).fetch_dept_id(&account).await,
        ""
    );
}

#[tokio::test]
async fn dual_path_template_discovery_falls_back_to_oa_search() {
    let account = demo_account();
    let empty_data = load_fixture("templates-empty.json");
    let search_data = load_fixture("templates-search.json");

    let (runner, cmds) = MockRunner::new(move |args| {
        if args.iter().any(|a| a == "+get-approve-template") {
            return Ok(empty_data.clone());
        }
        if args.iter().any(|a| a == "+search-forms") {
            return Ok(search_data.clone());
        }
        Err(DingTalkError::CommandFailed)
    });
    let service = OvertimeService::new(runner);
    let templates = service.discover_templates(&account).await.unwrap();
    assert_eq!(templates.len(), 2);
    assert_eq!(templates[0].process_code, "PROC-DEMO-OT-CLASSIC");
    assert_eq!(templates[0].source, OvertimeTemplateSource::OaSearch);

    let recorded = cmds.lock().unwrap();
    assert_eq!(recorded.len(), 2);
    assert_eq!(
        recorded[0],
        vec![
            "--profile",
            "corp_demo:user_demo",
            "attendance",
            "+get-approve-template",
            "--type",
            "overtime",
            "--format",
            "json"
        ]
    );
    assert_eq!(
        recorded[1],
        vec![
            "--profile",
            "corp_demo:user_demo",
            "oa",
            "+search-forms",
            "--query",
            "加班",
            "--format",
            "json"
        ]
    );
}

#[test]
fn classic_and_degraded_schemas_and_table_serialization() {
    let classic = overtime::parse_form_schema(
        &load_fixture("schema-classic.json"),
        "PROC-DEMO-OT-CLASSIC",
        "加班申请单",
    )
    .unwrap();
    assert!(classic.is_full_support);
    assert_eq!(
        classic.date_range.as_ref().and_then(|d| d.table_label.as_deref()),
        Some("明细")
    );
    assert_eq!(classic.select_fields.len(), 2);
    assert_eq!(
        classic.reason_field.as_ref().map(|r| r.label.as_str()),
        Some("加班原因")
    );

    let degraded = overtime::parse_form_schema(
        &load_fixture("schema-degraded.json"),
        "PROC-DEMO-OT-SUITE",
        "复杂套件",
    )
    .unwrap();
    assert!(!degraded.is_full_support);
    assert!(degraded.degraded_reasons.len() >= 2);

    let start_ms = clock::parse_absolute("2026-06-10 18:05").unwrap();
    let end_ms = clock::parse_absolute("2026-06-10 19:45").unwrap();
    let candidate = OvertimeCandidate {
        day: "2026-06-10".into(),
        start_ms,
        end_ms,
        start_text: "2026-06-10 18:05".into(),
        end_text: "2026-06-10 19:45".into(),
        is_overnight: false,
        is_live_ongoing: false,
        breakdown: overtime::calculate_duration(start_ms, end_ms, &OvertimeDurationRule::default()),
        applied_record: None,
    };

    let mut draft = OvertimeDraft::prefilled(&candidate, &classic, &OvertimeRule::fallback());
    assert!(draft.reason.is_empty());

    // Empty reason blocks submission
    assert_eq!(
        overtime::serialize_form_values(&draft, &classic, false),
        Err(OvertimeValidationError::EmptyReason)
    );

    // Forecast injects placeholder without mutating draft.reason
    let forecast_json = overtime::serialize_form_values(&draft, &classic, true).unwrap();
    assert!(draft.reason.is_empty());
    let map: BTreeMap<String, String> = serde_json::from_str(&forecast_json).unwrap();
    assert_eq!(
        map.get("加班原因").map(String::as_str),
        Some(FORECAST_PLACEHOLDER_REASON)
    );
    assert!(!map.contains_key("多人加班"));

    // TableField value must be a JSON string containing array-of-arrays
    let table_str = map.get("明细").expect("table string");
    let decoded_table: Vec<Vec<BTreeMap<String, String>>> =
        serde_json::from_str(table_str).expect("valid nested json string");
    assert_eq!(decoded_table[0][0]["name"], r#"["开始时间","结束时间"]"#);
    assert_eq!(
        decoded_table[0][0]["value"],
        r#"["2026-06-10 18:05","2026-06-10 19:45"]"#
    );

    // User fills reason -> valid submit JSON
    draft.reason = "版本发布保障".into();
    let submit_json = overtime::serialize_form_values(&draft, &classic, false).unwrap();
    let submit_map: BTreeMap<String, String> = serde_json::from_str(&submit_json).unwrap();
    assert_eq!(
        submit_map.get("加班原因").map(String::as_str),
        Some("版本发布保障")
    );
    assert_eq!(submit_map.get("是否法定假日").map(String::as_str), Some("否"));
    assert_eq!(
        submit_map.get("加班核算方式").map(String::as_str),
        Some("申请调休")
    );
}

#[tokio::test]
async fn forecast_self_select_and_mock_create_instance_state_machine() {
    let account = demo_account();
    let classic = overtime::parse_form_schema(
        &load_fixture("schema-classic.json"),
        "PROC-DEMO-OT-CLASSIC",
        "加班申请单",
    )
    .unwrap();
    let forecast_ok = overtime::parse_forecast(&load_fixture("forecast-ok.json")).unwrap();
    assert!(forecast_ok.success);
    assert!(!forecast_ok.has_required_self_select);
    assert_eq!(forecast_ok.nodes.len(), 2);

    let forecast_self = overtime::parse_forecast(&load_fixture("forecast-self-select.json")).unwrap();
    assert!(forecast_self.has_required_self_select);

    let mut select_values = BTreeMap::new();
    select_values.insert("是否法定假日".into(), "否".into());
    select_values.insert("加班核算方式".into(), "申请调休".into());
    let mut draft = OvertimeDraft {
        day: "2026-06-12".into(),
        start_text: "2026-06-12 18:20".into(),
        end_text: "2026-06-12 21:10".into(),
        select_values,
        extra_text_values: BTreeMap::new(),
        reason: "故障排查".into(),
    };

    let mut machine = OvertimeSubmissionStateMachine::default();
    assert_eq!(
        machine.begin_submit(),
        Err(OvertimeValidationError::ConfirmationRequired)
    );
    assert_eq!(
        machine.request_confirmation(
            &draft,
            &classic,
            Some(&forecast_self),
            &OvertimeDurationRule::default(),
            demo_context()
        ),
        Err(OvertimeValidationError::RequiredSelfSelectNotSupported)
    );

    machine
        .request_confirmation(
            &draft,
            &classic,
            Some(&forecast_ok),
            &OvertimeDurationRule::default(),
            demo_context(),
        )
        .unwrap();
    draft.reason = "故障排查与修复".into();
    machine.invalidate_confirmation();
    assert_eq!(
        machine.begin_submit(),
        Err(OvertimeValidationError::ConfirmationRequired)
    );

    machine
        .request_confirmation(
            &draft,
            &classic,
            Some(&forecast_ok),
            &OvertimeDurationRule::default(),
            demo_context(),
        )
        .unwrap();
    let confirmed = machine.begin_submit().unwrap();
    assert_eq!(
        machine.begin_submit(),
        Err(OvertimeValidationError::AlreadySubmitting)
    );

    let (runner, cmds) = MockRunner::new(|args| {
        if args.iter().any(|a| a == "create-instance") {
            return Ok(br#"{"ok":true,"result":{"instanceId":"INST-MOCK-888"}}"#.to_vec());
        }
        Err(DingTalkError::CommandFailed)
    });
    let service = OvertimeService::new(runner);
    let created = service
        .submit_confirmed(&account, "PROC-DEMO-OT-CLASSIC", "900101", &confirmed, false)
        .await
        .unwrap();
    assert_eq!(
        created,
        SubmitOutcome::Submitted {
            instance_id: "INST-MOCK-888".into()
        }
    );
    assert!(service
        .submit_confirmed(&account, "PROC-DEMO-OT-CLASSIC", "900101", &confirmed, false)
        .await
        .is_err());
    let SubmitOutcome::Submitted { instance_id } = created else {
        panic!("missing receipt")
    };
    machine.mark_succeeded(Some(instance_id));
    assert_eq!(
        machine.state(),
        &OvertimeSubmissionState::Succeeded(Some("INST-MOCK-888".into()))
    );

    let recorded = cmds.lock().unwrap();
    assert_eq!(recorded.len(), 1);
    let cmd = &recorded[0];
    assert!(cmd.contains(&"create-instance".to_string()));
    assert!(cmd.contains(&"--yes".to_string()));
    assert!(cmd.contains(&"900101".to_string()));
    assert!(!cmd.iter().any(|a| a.contains(FORECAST_PLACEHOLDER_REASON)));
}

#[tokio::test]
async fn dedup_extraction_external_url_security_and_candidates() {
    let account = demo_account();
    let active = overtime::parse_initiated_instances(&load_fixture("list-initiated.json"));
    assert_eq!(
        active.iter().map(|i| i.0.as_str()).collect::<Vec<_>>(),
        vec!["INST-DEMO-001", "INST-DEMO-004"]
    );

    let records = overtime::parse_applied_days_from_detail(
        &load_fixture("detail-applied.json"),
        "INST-DEMO-001",
        "RUNNING",
    );
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].day, "2026-06-10");

    // Non-blocking dedup failure
    let (timeout_runner, _) = MockRunner::new(|_| Err(DingTalkError::Timeout));
    let history = OvertimeService::new(timeout_runner)
        .fetch_applied_records(
            &account,
            "PROC-DEMO-OT-CLASSIC",
            "2026-06-01T00:00:00+08:00",
            "2026-06-30T23:59:59+08:00",
        )
        .await;
    assert!(history.records.is_empty());
    assert!(!history.complete());

    // AppLink and external URL scheme validation
    let link = overtime::build_app_link("corp_demo", "PROC-DEMO-OT-CLASSIC").unwrap();
    assert_eq!(
        link,
        "https://applink.dingtalk.com/approval/create?corpId=corp_demo&processCode=PROC-DEMO-OT-CLASSIC"
    );
    assert!(overtime::validate_external_url(&link).is_ok());
    assert!(overtime::validate_external_url(
        "dingtalk://dingtalkclient/page/link?url=https%3A%2F%2Fexample.com"
    )
    .is_ok());
    assert!(overtime::validate_external_url("http://insecure.example.com").is_err());
    assert!(overtime::validate_external_url("file:///C:/Windows/System32/cmd.exe").is_err());
    assert!(overtime::validate_external_url("javascript:alert(1)").is_err());
    assert!(overtime::validate_external_url("https://example.com/a\"b").is_err());
    assert!(overtime::validate_external_url("https://example.com\\foo").is_err());
    assert!(overtime::validate_external_url("dingtalk://page\\bad").is_err());

    let unsafe_tpl = OvertimeTemplate {
        process_code: "PROC-DEMO-OT-CLASSIC".into(),
        name: "加班".into(),
        source: OvertimeTemplateSource::OaSearch,
        submit_url: Some("file:///etc/passwd".into()),
    };
    assert_eq!(
        overtime::open_dingtalk_url(&account, Some(&unsafe_tpl)).as_deref(),
        Some(link.as_str())
    );

    // Candidate scanning: noise filtered, live ongoing included
    let mut snap_noise = Snapshot::new(&account.id, "2026-06-09");
    snap_noise
        .punches
        .insert(Punch::Start, clock::date_on_day("09:00", "2026-06-09").unwrap());
    snap_noise
        .punches
        .insert(Punch::End, clock::date_on_day("18:02", "2026-06-09").unwrap());
    let stats_noise = StatisticsDay::from_snapshot(
        &snap_noise,
        "2026-06-12",
        vec![],
        clock::date_on_day("18:00", "2026-06-09"),
    );

    let mut snap_today = Snapshot::new(&account.id, "2026-06-12");
    snap_today.schedule = Schedule::Work(Shift {
        start_ms: clock::date_on_day("09:00", "2026-06-12").unwrap(),
        end_ms: clock::date_on_day("18:00", "2026-06-12").unwrap(),
        adjusted_end_ms: clock::date_on_day("18:10", "2026-06-12"),
        class_id: None,
    });
    snap_today
        .punches
        .insert(Punch::Start, clock::date_on_day("09:10", "2026-06-12").unwrap());
    let now_ms = clock::date_on_day("19:30", "2026-06-12").unwrap();

    let candidates = overtime::collect_candidates(
        &[stats_noise],
        Some(&snap_today),
        now_ms,
        &OvertimeRule::fallback(),
        &BTreeMap::new(),
    );
    assert_eq!(candidates.len(), 1);
    assert_eq!(candidates[0].day, "2026-06-12");
    assert!(candidates[0].is_live_ongoing);
}

#[test]
fn skip_frame_zero_width_and_pre_midnight_overnight_overlap() {
    use dingtick_windows_lib::core::overtime::{OvertimeRoundType, OvertimeSkipFrame};
    let rule = OvertimeDurationRule {
        enable_after_off_duty: true,
        start_time: 30,
        skip_time_by_frames: vec![
            OvertimeSkipFrame {
                start_time: "20:00".into(),
                end_time: "20:00".into(),
            },
            OvertimeSkipFrame {
                start_time: "23:30".into(),
                end_time: "00:30".into(),
            },
        ],
        round_type: OvertimeRoundType::Floor,
        step_value: 0.5,
        overtime_redress_by: "vacation".into(),
    };
    let start = clock::parse_absolute("2026-06-19 00:10").unwrap();
    let end = clock::parse_absolute("2026-06-19 01:30").unwrap();
    let bd = overtime::calculate_duration(start, end, &rule);
    assert_eq!(bd.raw_minutes, 80);
    assert_eq!(bd.skipped_minutes, 20);
    assert_eq!(bd.effective_minutes, 60);
    assert!((bd.rounded_hours - 1.0).abs() < 0.001);
}

#[test]
fn forecast_multi_approver_allowed_multi_is_not_self_select() {
    let payload = r#"{
      "ok": true,
      "result": {
        "forecastSuccess": true,
        "workflowActivityRuleVOs": [
          {
            "activityId": "act_multi_1",
            "activityName": "部门会签",
            "activityType": "APPROVAL",
            "workflowActor": {
              "allowedMulti": true,
              "actorType": "APPROVER",
              "required": true
            },
            "actors": [{"name": "张经理"}, {"name": "李总监"}]
          }
        ]
      }
    }"#
    .as_bytes();
    let fc = overtime::parse_forecast(payload).unwrap();
    assert!(fc.success);
    assert!(!fc.has_required_self_select);
    assert_eq!(fc.nodes.len(), 1);
    assert!(!fc.nodes[0].target_select);
}

#[tokio::test]
async fn dedup_skips_text_fields_and_submit_lock_and_placeholder_guards() {
    use dingtick_windows_lib::core::overtime::{OvertimeSubmissionConfirmation, SubmitLockGuard};
    use std::sync::atomic::AtomicBool;

    let detail = r#"{
      "ok": true,
      "result": {
        "processInstanceId": "INST-TXT-1",
        "status": "RUNNING",
        "formComponentValues": [
          {
            "name": "明细",
            "componentType": "TableField",
            "value": "[[{\"name\":\"[\\\"开始时间\\\",\\\"结束时间\\\"]\",\"value\":\"[\\\"2026-06-10 18:05\\\",\\\"2026-06-10 19:45\\\"]\"}]]"
          },
          {
            "name": "加班原因",
            "componentType": "TextareaField",
            "value": "2026-06-20 紧急版本演练"
          },
          {
            "name": "备注",
            "value": "2026-06-22 复盘"
          }
        ]
      }
    }"#.as_bytes();
    let records = overtime::parse_applied_days_from_detail(detail, "INST-TXT-1", "RUNNING");
    assert_eq!(
        records.iter().map(|r| r.day.as_str()).collect::<Vec<_>>(),
        vec!["2026-06-10"]
    );

    // Concurrent SubmitLockGuard rejects second acquire and releases automatically on drop
    let lock = Arc::new(AtomicBool::new(false));
    {
        let _guard1 = SubmitLockGuard::try_acquire(&lock).expect("first lock succeeds");
        assert_eq!(
            SubmitLockGuard::try_acquire(&lock).err(),
            Some(OvertimeValidationError::AlreadySubmitting)
        );
    }
    let _guard2 = SubmitLockGuard::try_acquire(&lock).expect("lock released after drop");

    // submit_confirmed rejects placeholder reason inside form_values_json with 0 CLI calls
    let account = demo_account();
    let (runner, cmds) = MockRunner::new(|_| Ok(b"{}".to_vec()));
    let service = OvertimeService::new(runner);
    let bad_confirm = OvertimeSubmissionConfirmation {
        draft_version: 0,
        context: demo_context(),
        schema: classic_schema(),
        forecast: good_preview(),
        draft: demo_draft(),
        day: "2026-06-10".into(),
        start_text: "2026-06-10 18:05".into(),
        end_text: "2026-06-10 19:45".into(),
        rounded_hours_text: "1.5h".into(),
        reason: "正常理由".into(),
        form_values_json: r#"{"加班原因":"（预演占位）"}"#.into(),
        summary_text: String::new(),
    };
    assert!(service
        .submit_confirmed(&account, "PROC-DEMO-OT-CLASSIC", "900101", &bad_confirm, false)
        .await
        .is_err());
    assert!(cmds.lock().unwrap().is_empty());

    let empty_reason_in_json = OvertimeSubmissionConfirmation {
        form_values_json: r#"{"加班原因":"   "}"#.into(),
        ..bad_confirm
    };
    assert!(service
        .submit_confirmed(
            &account,
            "PROC-DEMO-OT-CLASSIC",
            "900101",
            &empty_reason_in_json,
            false
        )
        .await
        .is_err());
    assert!(cmds.lock().unwrap().is_empty());
}

fn demo_context() -> overtime::SubmissionContext {
    overtime::SubmissionContext {
        account_id: demo_account().id,
        corp_id: "corp_demo".into(),
        dept_id: "900101".into(),
        month: "2026-06".into(),
        generation: 1,
        history: overtime::OvertimeHistory {
            state: overtime::HistoryState::VerifiedEmpty,
            ..Default::default()
        },
    }
}
fn classic_schema() -> overtime::OvertimeFormSchema {
    overtime::parse_form_schema(&load_fixture("schema-classic.json"), "demo", "demo").unwrap()
}
fn good_preview() -> overtime::OvertimeForecast {
    overtime::parse_forecast(&load_fixture("forecast-ok.json")).unwrap()
}
fn demo_draft() -> OvertimeDraft {
    OvertimeDraft {
        day: "2026-06-10".into(),
        start_text: "2026-06-10 18:05".into(),
        end_text: "2026-06-10 19:45".into(),
        select_values: classic_schema().default_select_values(&Default::default(), false),
        extra_text_values: BTreeMap::new(),
        reason: "正常理由".into(),
    }
}
fn confirmation() -> overtime::OvertimeSubmissionConfirmation {
    OvertimeSubmissionStateMachine::default()
        .request_confirmation(
            &demo_draft(),
            &classic_schema(),
            Some(&good_preview()),
            &Default::default(),
            demo_context(),
        )
        .unwrap()
}
#[tokio::test]
async fn pages_intervals_and_truncation() {
    for truncated in [false, true] {
        let (runner, cmds) = MockRunner::new(move |args| {
            if args.iter().any(|a| a == "detail") {
                return Ok(load_fixture(if args.iter().any(|a| a == "INST-DEMO-001") {
                    "detail-applied.json"
                } else {
                    "detail-multiple.json"
                }));
            }
            Ok(load_fixture(if truncated || args.iter().any(|a| a == "0") {
                "list-initiated.json"
            } else {
                "list-last.json"
            }))
        });
        let history = OvertimeService::new(runner)
            .fetch_applied_records(
                &demo_account(),
                "demo",
                "2026-06-01T00:00:00+08:00",
                "2026-06-30T23:59:59+08:00",
            )
            .await;
        assert_eq!(history.history_truncated, truncated);
        assert_eq!(history.records.len(), 3);
        assert!(history.records.iter().all(|r| r.day == "2026-06-10"));
        assert_eq!(cmds.lock().unwrap().len(), if truncated { 7 } else { 4 });
        let mut draft = demo_draft();
        assert!(history.records.iter().any(|r| r.overlaps(&draft)));
        draft.start_text = "2026-06-10 19:45".into();
        draft.end_text = "2026-06-10 20:05".into();
        assert!(!history.records.iter().any(|r| r.overlaps(&draft)));
    }
    assert!(overtime::history_page(b"{").is_none());
    assert!(
        overtime::history_detail(&load_fixture("detail-malformed.json"), "demo", "RUNNING")
            .unwrap()
            .1
    );
}
#[tokio::test]
async fn reject_tampering_and_lock_unconfirmed_result() {
    let (runner, cmds) = MockRunner::new(|args| {
        if args.iter().any(|a| a == "list-initiated") {
            Ok(br#"{"result":{"processInstanceList":[],"hasMore":false}}"#.to_vec())
        } else {
            Err(DingTalkError::Timeout)
        }
    });
    let svc = OvertimeService::new(runner);
    let mut snap = confirmation();
    let acct = demo_account();
    let code = classic_schema().process_code;
    for bad in [
        "null",
        "{}",
        r#"{"加班原因":null}"#,
        r#"{"加班原因":"正常理由","明细":"[[]]"}"#,
    ] {
        snap.form_values_json = bad.into();
        assert!(svc
            .submit_confirmed(&acct, &code, "900101", &snap, false)
            .await
            .is_err());
    }
    assert!(cmds.lock().unwrap().is_empty());
    let snap = confirmation();
    assert_eq!(
        svc.submit_confirmed(&acct, &code, "900101", &snap, false)
            .await
            .unwrap(),
        SubmitOutcome::PendingVerification
    );
    assert!(svc
        .submit_confirmed(&acct, &code, "900101", &snap, false)
        .await
        .is_err());
    for verify in [false, true] {
        let h = svc
            .history(
                &acct,
                &code,
                "2026-06-01T00:00:00+08:00",
                "2026-06-30T23:59:59+08:00",
                verify,
            )
            .await;
        assert!(h.records.iter().any(|r| r.status == "PENDING"));
    }
}
#[test]
fn strict_schema_preview_and_time() {
    let mut draft = demo_draft();
    draft.end_text = "2026-06-10 18:05:59".into();
    assert!(draft.parsed_interval().is_none());
    assert!(
        !overtime::parse_forecast(br#"{"result":{"workflowActivityRuleVOs":[{}]}}"#)
            .unwrap()
            .success
    );
    let schema = classic_schema();
    assert!(OvertimeSubmissionStateMachine::default()
        .request_confirmation(&demo_draft(), &schema, None, &Default::default(), demo_context())
        .is_err());
    for component in ["TextField", "DDDateRangeField"] {
        let obj = serde_json::json!({"items":[{"componentName":"DDDateRangeField","props":{"label":["开始","结束"]}},{"componentName":component,"props":{"label":"备注","required":true}}]});
        assert!(
            !overtime::parse_form_schema(&serde_json::to_vec(&obj).unwrap(), "demo", "demo")
                .unwrap()
                .is_full_support
        );
    }
    let mut draft = demo_draft();
    draft.reason = "a\"b\\c".into();
    let payload = overtime::serialize_form_values(&draft, &schema, false).unwrap();
    assert_eq!(
        serde_json::from_str::<serde_json::Value>(&payload).unwrap()["加班原因"],
        draft.reason
    );
    draft.select_values.insert("是否法定假日".into(), "无效".into());
    assert!(overtime::serialize_form_values(&draft, &schema, false).is_err());
}

#[test]
fn boundary_and_detail_status() {
    let raw = String::from_utf8(load_fixture("detail-applied.json")).unwrap();
    for flag in ["TERMINATED", "CANCELED", "REVOKED", "REFUSED"] {
        assert!(overtime::parse_applied_days_from_detail(
            raw.replace("RUNNING", flag).as_bytes(),
            "demo",
            "RUNNING"
        )
        .is_empty());
    }
    let mut h = demo_context().history;
    h.boundary_records = overtime::parse_applied_days_from_detail(raw.as_bytes(), "demo", "RUNNING");
    assert!(h.overlaps(&demo_draft()));
    assert!(!h.needs_confirmation(&demo_draft().day));
    assert!(overtime::parse_created_instance_id(br#"{"id":"request-only"}"#).is_none());
    assert!(overtime::parse_forecast(
        br#"{"result":{"forecastSuccess":true,"workflowActivityRuleVOs":[null]}}"#
    )
    .is_err());
}

#[tokio::test]
async fn mismatched_context_and_missing_ack_never_reach_runner() {
    let (runner, cmds) = MockRunner::new(|_| Err(DingTalkError::Timeout));
    let svc = OvertimeService::new(runner);
    let mut snap = confirmation();
    let account = demo_account();
    let code = snap.schema.process_code.clone();
    assert!(svc
        .submit_confirmed(&account, "other", "900101", &snap, false)
        .await
        .is_err());
    for state in [overtime::HistoryState::Partial, overtime::HistoryState::Unknown] {
        snap.context.history.state = state;
        assert!(svc
            .submit_confirmed(&account, &code, "900101", &snap, false)
            .await
            .is_err());
    }
    assert!(cmds.lock().unwrap().is_empty());
}

#[tokio::test]
async fn previous_month_initiation_blocks_overnight_overlap() {
    let (runner, _) = MockRunner::new(|args| {
        if args.iter().any(|a| a == "detail") {
            return Ok(br#"{"result":{"status":"RUNNING","formValueVOS":[{"componentType":"DDDateRangeField","value":["2026-05-31 23:00","2026-06-01 01:00",null]}]}}"#.to_vec());
        }
        assert!(args.iter().any(|a| a == "2026-04-27T00:00:00+08:00"));
        Ok(br#"{"result":{"processInstanceList":[{"processInstanceId":"synthetic-cross","processInstanceStatus":"RUNNING","processInstanceCreateTime":"2026-05-31 20:00"}],"hasMore":false}}"#.to_vec())
    });
    let h = OvertimeService::new(runner)
        .fetch_applied_records(
            &demo_account(),
            "demo",
            "2026-06-01T00:00:00+08:00",
            "2026-06-30T23:59:59+08:00",
        )
        .await;
    assert!(h.records.is_empty());
    assert_eq!(h.boundary_records[0].day, "2026-05-31");
    let draft = OvertimeDraft {
        day: "2026-06-01".into(),
        start_text: "2026-06-01 00:45".into(),
        end_text: "2026-06-01 02:00".into(),
        ..demo_draft()
    };
    assert!(h.overlaps(&draft));
}

#[tokio::test]
async fn pending_requires_complete_coverage_of_initiation() {
    let snap = confirmation();
    let account = demo_account();
    let clocks: [fn() -> i64; 3] = [
        || clock::parse_absolute("2026-05-31T23:59:00+08:00").unwrap(),
        || clock::parse_absolute("2026-04-01T12:00:00+08:00").unwrap(),
        || clock::parse_absolute("2026-11-30T23:59:00+08:00").unwrap(),
    ];
    for now in clocks {
        for truncated in [false, true] {
            let (runner, commands) = MockRunner::new(move |args| {
                if !args.iter().any(|a| a == "list-initiated") {
                    return Err(DingTalkError::Timeout);
                }
                Ok(serde_json::to_vec(
                    &serde_json::json!({"result":{"processInstanceList":[],"hasMore":truncated}}),
                )
                .unwrap())
            });
            let svc = OvertimeService::new(runner).with_clock(now);
            let code = &snap.schema.process_code;
            let outcome = svc
                .submit_confirmed(&account, code, &snap.context.dept_id, &snap, false)
                .await
                .unwrap();
            assert_eq!(outcome, SubmitOutcome::PendingVerification);
            let h = svc
                .history(
                    &account,
                    code,
                    "2026-06-01T00:00:00+08:00",
                    "2026-06-30T23:59:59+08:00",
                    true,
                )
                .await;
            assert_eq!(h.history_truncated, truncated);
            assert!(h.records.iter().any(|r| r.status == "PENDING"));
            let mut covered = false;
            for args in commands
                .lock()
                .unwrap()
                .iter()
                .filter(|args| args.iter().any(|a| a == "list-initiated"))
            {
                let time = |key: &str| {
                    clock::parse_absolute(&args[args.iter().position(|a| a == key).unwrap() + 1]).unwrap()
                };
                let (lower, upper) = (time("--start"), time("--end"));
                assert!(upper - lower <= 119 * 86_400_000i64);
                covered |= (lower..upper).contains(&now());
            }
            assert!(truncated || covered);
        }
    }
}

#[test]
fn editing_immediately_revokes_previews_and_rejects_rebuilt_tampered_forms() {
    let mut gate = overtime::DraftGate::default();
    let mut snap = confirmation();
    snap.schema.select_fields.push(overtime::OvertimeSelectField {
        id: "opt_s1".into(),
        label: "可选分类".into(),
        required: false,
        options: vec!["甲".into(), "乙".into()],
    });
    snap.draft.select_values.insert("可选分类".into(), "甲".into());
    snap.form_values_json =
        overtime::serialize_form_values(&snap.draft, &snap.schema, false).unwrap();
    snap.draft_version = 7;
    gate.edited(7);
    let mut preview_draft = snap.draft.clone();
    preview_draft.start_text.push_str(":39");
    gate.finish_preview(7, &snap.context, &snap.schema, &preview_draft, &snap.forecast)
        .unwrap();
    assert!(gate.validate_submit(7, &snap).is_ok());
    for field in [
        "start", "end", "option", "optional_select", "dept", "account", "template", "version", "forecast",
    ] {
        let mut changed = snap.clone();
        match field {
            "start" => {
                changed.start_text = "2026-06-10 18:20".into();
                changed.draft.start_text = changed.start_text.clone();
            }
            "end" => {
                changed.end_text = "2026-06-10 22:00".into();
                changed.draft.end_text = changed.end_text.clone();
            }
            "option" => {
                changed
                    .draft
                    .select_values
                    .insert("是否法定假日".into(), "是".into());
            }
            "optional_select" => {
                changed
                    .draft
                    .select_values
                    .insert("可选分类".into(), "乙".into());
            }
            "dept" => changed.context.dept_id = "other".into(),
            "account" => changed.context.account_id = "other".into(),
            "template" => changed.schema.process_code = "other".into(),
            "version" => changed.draft_version += 1,
            "forecast" => {
                changed.forecast.nodes.clear();
            }
            _ => unreachable!(),
        }
        changed.form_values_json =
            overtime::serialize_form_values(&changed.draft, &changed.schema, false).unwrap();
        assert!(
            overtime::validate_confirmation_payload(&changed).is_ok(),
            "{field}"
        );
        assert!(gate.validate_submit(7, &changed).is_err(), "{field}");
    }
    // Non-routing text fields stay bound to the verified route while full payload validation remains strict.
    for field in ["text", "reason"] {
        let mut changed = snap.clone();
        match field {
            "text" => {
                changed
                    .draft
                    .extra_text_values
                    .insert("多人加班".into(), "合成组".into());
            }
            "reason" => {
                changed.reason = "合成原因".into();
                changed.draft.reason = changed.reason.clone();
            }
            _ => unreachable!(),
        }
        changed.form_values_json =
            overtime::serialize_form_values(&changed.draft, &changed.schema, false).unwrap();
        assert!(
            overtime::validate_confirmation_payload(&changed).is_ok(),
            "{field}"
        );
        assert!(gate.validate_submit(7, &changed).is_ok(), "{field}");
    }
    let mut bad_optional = snap.clone();
    bad_optional
        .draft
        .select_values
        .insert("可选分类".into(), "非法".into());
    assert!(overtime::validate_confirmation_payload(&bad_optional).is_err());
    let mut empty_reason = snap.clone();
    empty_reason.reason = String::new();
    empty_reason.draft.reason = String::new();
    assert!(overtime::validate_confirmation_payload(&empty_reason).is_err());
    let mut placeholder_reason = snap.clone();
    placeholder_reason.reason = overtime::FORECAST_PLACEHOLDER_REASON.into();
    placeholder_reason.draft.reason = placeholder_reason.reason.clone();
    assert!(overtime::validate_confirmation_payload(&placeholder_reason).is_err());
    gate.edited(8);
    gate.edited(7); // Delayed IPC must not restore the old version.
    assert!(gate.validate_submit(7, &snap).is_err());
    assert!(gate
        .finish_preview(7, &snap.context, &snap.schema, &snap.draft, &snap.forecast)
        .is_err());
    snap.draft_version = 8;
    assert!(gate.validate_submit(8, &snap).is_err());
    let mut blocked = snap.forecast.clone();
    blocked.has_required_self_select = true;
    gate.finish_preview(8, &snap.context, &snap.schema, &snap.draft, &blocked)
        .unwrap();
    assert!(gate.validate_submit(8, &snap).is_err());
    gate.finish_preview(8, &snap.context, &snap.schema, &snap.draft, &snap.forecast)
        .unwrap();
    assert!(gate.validate_submit(8, &snap).is_ok());
    gate.clear();
    assert!(gate.validate_submit(8, &snap).is_err());
}

#[tokio::test]
async fn explicit_rejection_releases_reservation_and_uncertain_receipt_locks_it() {
    let snap = confirmation();
    let account = demo_account();
    assert_eq!(
        dingtick_windows_lib::dingtalk::classify_error("permissiondenied"),
        DingTalkError::Denied
    );
    for (response, uncertain) in [
        (Err(DingTalkError::Denied), true),
        (Ok(br#"{"code":"PermissionDenied"}"#.to_vec()), false),
        (
            Ok(br#"{"success":false,"code":"PermissionDenied"}"#.to_vec()),
            false,
        ),
        (Ok(br#"{"ok":false,"error":"timeout"}"#.to_vec()), true),
        (Err(DingTalkError::Authentication), true),
        (Err(DingTalkError::CommandFailed), true),
        (
            Ok(br#"{"result":{"success":false,"instanceId":"ignore"}}"#.to_vec()),
            false,
        ),
        (Ok(br#"{"code":503}"#.to_vec()), true),
        (Ok(br#"{"ok":false,"message":"HTTP 500"}"#.to_vec()), true),
        (
            Ok(br#"{"error":{"code":"ServiceUnavailable"}}"#.to_vec()),
            true,
        ),
        (Ok(br#"{"code":"InternalError"}"#.to_vec()), true),
        (Err(DingTalkError::Offline), true),
        (Err(DingTalkError::Timeout), true),
        (Err(DingTalkError::UnexpectedResponse), true),
        (Ok(Vec::new()), true),
        (
            Ok(br#"{"success":true,"result":{"instanceId":" "}}"#.to_vec()),
            true,
        ),
    ] {
        let (runner, commands) = MockRunner::new(move |_| response.clone());
        let svc = OvertimeService::new(runner);
        let submit = || {
            svc.submit_confirmed(
                &account,
                &snap.schema.process_code,
                &snap.context.dept_id,
                &snap,
                false,
            )
        };
        let first = submit().await;
        if uncertain {
            assert_eq!(
                serde_json::to_value(first.unwrap()).unwrap(),
                serde_json::json!({"status":"pending_verification"})
            );
        } else {
            assert!(first.is_err());
        }
        assert!(submit().await.is_err());
        let attempts = commands
            .lock()
            .unwrap()
            .iter()
            .filter(|args| args.iter().any(|a| a == "create-instance"))
            .count();
        assert_eq!(attempts, if uncertain { 1 } else { 2 });
    }
    let submitted = SubmitOutcome::Submitted {
        instance_id: "synthetic".into(),
    };
    assert_eq!(
        serde_json::to_value(submitted).unwrap(),
        serde_json::json!({"status":"submitted","instanceId":"synthetic"})
    );
}

#[tokio::test]
async fn matching_pending_verification_keeps_accepted_interval_locked() {
    let snap = confirmation();
    let account = demo_account();
    let (runner, _) = MockRunner::new(|args| {
        if args.iter().any(|a| a == "detail") {
            return Ok(load_fixture("detail-applied.json"));
        }
        if args.iter().any(|a| a == "list-initiated") {
            return Ok(br#"{"result":{"processInstanceList":[{"processInstanceId":"INST-DEMO-001","processInstanceStatus":"RUNNING"}],"hasMore":false}}"#.to_vec());
        }
        Err(DingTalkError::Timeout)
    });
    let svc = OvertimeService::new(runner)
        .with_clock(|| clock::parse_absolute("2026-05-31T23:59:00+08:00").unwrap());
    let code = &snap.schema.process_code;
    let submit = || svc.submit_confirmed(&account, code, &snap.context.dept_id, &snap, false);
    assert_eq!(submit().await.unwrap(), SubmitOutcome::PendingVerification);
    let h = svc
        .history(
            &account,
            code,
            "2026-06-01T00:00:00+08:00",
            "2026-06-30T23:59:59+08:00",
            true,
        )
        .await;
    assert_eq!(h.records.len(), 1);
    assert_eq!(h.records[0].status, "SUBMITTED");
    assert!(submit().await.is_err());
}

#[tokio::test]
async fn structured_receipt_controls_reservation_and_retry() {
    let cases: BTreeMap<String, Vec<serde_json::Value>> =
        serde_json::from_slice(&load_fixture("receipt-cases.json")).unwrap();
    let snap = confirmation();
    let account = demo_account();
    for (expected, group) in cases {
        for receipt in group {
            let data = match &receipt {
                serde_json::Value::String(raw) => raw.as_bytes().to_vec(),
                json => serde_json::to_vec(json).unwrap(),
            };
            let (runner, commands) = MockRunner::new(move |_| Ok(data.clone()));
            let service = OvertimeService::new(runner);
            let submit = || {
                service.submit_confirmed(
                    &account,
                    &snap.schema.process_code,
                    &snap.context.dept_id,
                    &snap,
                    false,
                )
            };
            let first = submit().await;
            match expected.as_str() {
                "pending" => assert_eq!(first, Ok(SubmitOutcome::PendingVerification), "{receipt}"),
                "rejected" => assert!(first.is_err(), "{receipt}"),
                "submitted" => assert_eq!(
                    first,
                    Ok(SubmitOutcome::Submitted {
                        instance_id: "synthetic".into()
                    }),
                    "{receipt}"
                ),
                _ => panic!("unexpected case {expected}"),
            }
            assert!(submit().await.is_err(), "{receipt}");
            let attempts = commands
                .lock()
                .unwrap()
                .iter()
                .filter(|args| args.iter().any(|a| a == "create-instance"))
                .count();
            assert_eq!(
                attempts,
                if expected == "rejected" { 2 } else { 1 },
                "{receipt}"
            );
        }
    }
    for (payload, expected_id) in [
        (r#"{"success":true,"result":{"instance_id":"INST-SNAKE-1"}}"#, Some("INST-SNAKE-1")),
        (r#"{"ok":true,"data":{"process_instance_id":"INST-SNAKE-2"}}"#, Some("INST-SNAKE-2")),
        (r#"{"success":true,"result":[{"instanceId":"INST-ARRAY-1"}]}"#, Some("INST-ARRAY-1")),
        (r#"{"success":true,"result":{"data":{"processInstanceId":"INST-NESTED-1"}}}"#, Some("INST-NESTED-1")),
        (r#"{"ok":true,"data":{"result":{"instance_id":"INST-NESTED-2"}}}"#, Some("INST-NESTED-2")),
        (r#"{"ok":true,"data":[{"process_instance_id":"INST-ARRAY-2"}]}"#, Some("INST-ARRAY-2")),
        (r#"{"success":true,"result":{"id":"bare-id"}}"#, None),
    ] {
        assert_eq!(
            overtime::parse_created_instance_id(payload.as_bytes()).as_deref(),
            expected_id,
            "{payload}"
        );
    }
}

#[tokio::test]
async fn durable_preflight_survives_crash_empty_history_and_restart() {
    let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    let file = dir.join("reservations.json");
    let snap = confirmation();
    let account = demo_account();
    let code = &snap.schema.process_code;
    let since = || clock::parse_absolute("2026-12-10 09:00").unwrap();
    let (runner, _) = MockRunner::new(|args| {
        assert!(args.iter().any(|a| a == "create-instance"));
        // This runner is called only after a durable reservation, before a receipt.
        let raw = std::fs::read_to_string(&file).unwrap();
        assert!(!raw.contains(&snap.reason) && !raw.contains("title") && !raw.contains("form"));
        let rows: serde_json::Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(rows[0].as_object().unwrap().len(), 6);
        assert!(rows[0]["instance"].is_null());
        std::fs::copy(&file, dir.join("crash.json")).unwrap();
        Err(DingTalkError::CommandFailed)
    });
    let svc = OvertimeService::shared(runner, &SubmissionLedger::open(Some(file.clone())))
        .with_clock(since);
    assert_eq!(
        svc.submit_confirmed(&account, code, &snap.context.dept_id, &snap, false)
            .await
            .unwrap(),
        SubmitOutcome::PendingVerification
    );
    drop(svc);
    for path in [file.clone(), dir.join("crash.json")] {
        let (runner, cmds) = MockRunner::new(|args| {
            assert!(args.iter().any(|a| a == "list-initiated"));
            Ok(br#"{"result":{"processInstanceList":[],"hasMore":false}}"#.to_vec())
        });
        let svc =
            OvertimeService::shared(runner, &SubmissionLedger::open(Some(path))).with_clock(since);
        for verify in [false, true] {
            cmds.lock().unwrap().clear();
            let h = svc
                .history(
                    &account,
                    code,
                    "2026-06-01T00:00:00+08:00",
                    "2026-06-30T23:59:59+08:00",
                    verify,
                )
                .await;
            assert_eq!(h.records[0].status, "PENDING");
            assert!(h.overlaps(&snap.draft));
            assert!(cmds.lock().unwrap().iter().any(|args| {
                let at = |key: &str| {
                    clock::parse_absolute(&args[args.iter().position(|v| v == key).unwrap() + 1])
                        .unwrap()
                };
                (at("--start")..at("--end")).contains(&since())
            }));
            assert!(svc
                .submit_confirmed(&account, code, &snap.context.dept_id, &snap, false)
                .await
                .is_err());
        }
    }
    let (runner, _) = MockRunner::new(|args| {
        if args.iter().any(|a| a == "detail") {
            return Ok(load_fixture("detail-applied.json"));
        }
        Ok(br#"{"result":{"processInstanceList":[{"processInstanceId":"INST-DEMO-001","status":"RUNNING"}],"hasMore":false}}"#.to_vec())
    });
    let svc = OvertimeService::shared(runner, &SubmissionLedger::open(Some(file.clone())));
    let h = svc
        .fetch_applied_records(
            &account,
            code,
            "2026-06-01T00:00:00+08:00",
            "2026-06-30T23:59:59+08:00",
        )
        .await;
    assert_eq!(h.records[0].status, "SUBMITTED");
    let (runner, _) = MockRunner::new(|_| {
        Ok(br#"{"result":{"processInstanceList":[{"processInstanceId":"INST-DEMO-001","status":"REJECTED"}],"hasMore":false}}"#.to_vec())
    });
    let svc = OvertimeService::shared(runner, &SubmissionLedger::open(Some(file.clone())));
    assert!(svc
        .submit_confirmed(&account, code, &snap.context.dept_id, &snap, false)
        .await
        .is_err());
    let h = svc
        .fetch_applied_records(
            &account,
            code,
            "2026-06-01T00:00:00+08:00",
            "2026-06-30T23:59:59+08:00",
        )
        .await;
    assert!(!h.overlaps(&snap.draft));
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "[]");
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn storage_failure_prevents_dispatch_and_known_success_survives_reopen() {
    let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    std::fs::create_dir(&dir).unwrap();
    let f = dir.join("ledger.json");
    std::fs::write(&f, "corrupt").unwrap();
    let snap = confirmation();
    let account = demo_account();
    let code = &snap.schema.process_code;
    for path in [None, Some(f.clone()), Some(f.join("invalid"))] {
        let (runner, cmds) = MockRunner::new(|_| Ok(vec![]));
        let svc = OvertimeService::shared(runner, &SubmissionLedger::open(path));
        assert!(svc
            .submit_confirmed(&account, code, &snap.context.dept_id, &snap, false)
            .await
            .is_err());
        assert!(cmds.lock().unwrap().is_empty());
    }
    assert_eq!(std::fs::read_to_string(&f).unwrap(), "corrupt");
    std::fs::remove_file(&f).unwrap();
    for response in [
        br#"{"code":"InvalidParameter"}"#.to_vec(),
        br#"{"instanceId":"known"}"#.to_vec(),
    ] {
        let (runner, cmds) = MockRunner::new(move |_| Ok(response.clone()));
        let svc = OvertimeService::shared(runner, &SubmissionLedger::open(Some(f.clone())));
        let _ = svc
            .submit_confirmed(&account, code, &snap.context.dept_id, &snap, false)
            .await;
        assert_eq!(cmds.lock().unwrap().len(), 1);
    }
    let (runner, cmds) = MockRunner::new(|_| Ok(vec![]));
    let svc = OvertimeService::shared(runner, &SubmissionLedger::open(Some(f.clone())));
    assert!(svc
        .submit_confirmed(&account, code, &snap.context.dept_id, &snap, false)
        .await
        .is_err());
    assert!(cmds.lock().unwrap().is_empty());
    assert!(std::fs::read_to_string(&f).unwrap().contains("known"));
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn candidate_eligibility_tracks_complete_punches_and_rest_schedule() {
    let day = "2026-06-10";
    let at = |time| clock::date_on_day(time, day).unwrap();
    let mut rule = OvertimeRule::fallback();
    rule.rest_day.step_value = 0.25;
    let mut snap = Snapshot::new("corp:user", day);
    let stats = |s: &Snapshot| StatisticsDay::from_snapshot(s, day, vec![], Some(at("18:00")));
    let list = |s: &Snapshot, r: &OvertimeRule| {
        overtime::collect_candidates(&[stats(s)], None, at("22:00"), r, &BTreeMap::new())
    };
    snap.punches.insert(Punch::End, at("21:00"));
    assert!(list(&snap, &rule).is_empty());
    snap.punches.insert(Punch::Start, at("21:30"));
    assert!(list(&snap, &rule).is_empty());
    snap.punches.insert(Punch::Start, at("19:30"));
    assert_eq!(list(&snap, &rule)[0].start_ms, at("19:30"));
    assert_eq!(stats(&snap).overtime, Some(90 * 60));
    snap.punches.insert(Punch::End, at("19:55"));
    assert!(list(&snap, &rule).is_empty());
    snap.punches.insert(Punch::End, at("20:00"));
    assert_eq!(list(&snap, &rule).len(), 1);
    rule.work_day.step_value = 1.;
    assert!(list(&snap, &rule).is_empty());
    snap.schedule = Schedule::Rest;
    snap.punches.insert(Punch::Start, at("09:15"));
    assert_eq!(stats(&snap).overtime, Some(645 * 60));
    assert_eq!(list(&snap, &rule)[0].breakdown.rounded_hours, 10.75);
    let mut stale = snap.clone();
    stale.punches.remove(&Punch::End);
    stale.schedule = Schedule::Work(Shift {
        start_ms: at("09:00"),
        end_ms: at("18:00"),
        adjusted_end_ms: Some(at("18:00")),
        class_id: None,
    });
    let result = overtime::collect_candidates(
        &[stats(&snap)],
        Some(&stale),
        at("22:00"),
        &rule,
        &BTreeMap::new(),
    );
    assert_eq!(result[0].end_ms, at("20:00"));
    assert!(!result[0].is_live_ongoing);
    assert_eq!(
        overtime::parse_overtime_rule(br#"{"durationSettings":{"workDay":{}}}"#)
            .unwrap()
            .source,
        OvertimeRuleSource::Partial
    );
}

#[tokio::test]
async fn sqlite_migrates_once_and_retains_revocations_without_blocking() {
    use dingtick_windows_lib::records::RecordsDatabase;
    let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    let db = RecordsDatabase::new(dir.join("records.sqlite3"));
    let file = dir.join("reservations.json");
    let account = demo_account();
    let snap = confirmation();
    let code = &snap.schema.process_code;
    let (runner, _) = MockRunner::new(|_| Ok(br#"{"instanceId":"old-01"}"#.to_vec()));
    let old = OvertimeService::shared(runner, &SubmissionLedger::open(Some(file.clone())));
    old.submit_confirmed(&account, code, "900101", &snap, false).await.unwrap();
    let reopen = || SubmissionLedger::open_with_database(Some(file.clone()), Some(db.clone()));
    let (runner, commands) = MockRunner::new(|_| {
        Ok(br#"{"result":{"processInstanceList":[{"processInstanceId":"old-01","status":"REVOKED"}],"hasMore":false}}"#.to_vec())
    });
    let service = OvertimeService::shared(runner, &reopen());
    assert_eq!(db.applications(&account.id, "2026-06").unwrap()[0].status, "SUBMITTED");
    assert!(service.submit_confirmed(&account, code, "900101", &snap, false).await.is_err());
    assert!(commands.lock().unwrap().is_empty());
    let history = service.fetch_applied_records(
        &account, code, "2026-06-01T00:00:00+08:00", "2026-06-30T23:59:59+08:00",
    ).await;
    assert!(!history.overlaps(&snap.draft));
    let (runner, _) = MockRunner::new(|_| Ok(br#"{"result":{"processInstanceList":[],"hasMore":false}}"#.to_vec()));
    let latest = OvertimeService::shared(runner, &reopen()).fetch_applied_records(
        &account, code, "2026-06-01T00:00:00+08:00", "2026-06-30T23:59:59+08:00",
    ).await;
    assert!(!latest.overlaps(&snap.draft));
    assert_eq!(db.applications(&account.id, "2026-06").unwrap()[0].status, "INACTIVE");
    assert!(db.applications("other:me", "2026-06").unwrap().is_empty());
    assert!(db.applications(&account.id, "2026-07").unwrap().is_empty());
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn sqlite_reserves_before_dispatch_and_reconciles_without_form_data() {
    use dingtick_windows_lib::records::RecordsDatabase;
    let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    let file = dir.join("records.sqlite3");
    let db = RecordsDatabase::new(file.clone());
    let path = dir.join("reservations.json");
    let account = demo_account();
    let snap = confirmation();
    let code = &snap.schema.process_code;
    let reopen = || SubmissionLedger::open_with_database(Some(path.clone()), Some(db.clone()));
    let (runner, _) = MockRunner::new(|_| {
        let local = db.applications(&account.id, "2026-06").unwrap();
        assert_eq!(local.len(), 1);
        assert_eq!(local[0].status, "PENDING");
        assert!(local[0].instance_id.is_empty());
        Err(DingTalkError::Timeout)
    });
    let service = OvertimeService::shared(runner, &reopen());
    let (other, calls) = MockRunner::new(|_| Ok(vec![]));
    let stale = OvertimeService::shared(other, &reopen());
    assert_eq!(
        service.submit_confirmed(&account, code, "900101", &snap, false).await.unwrap(),
        SubmitOutcome::PendingVerification
    );
    assert!(stale.submit_confirmed(&account, code, "900101", &snap, false).await.is_err());
    assert!(calls.lock().unwrap().is_empty());
    let (runner, _) = MockRunner::new(|args| {
        if args.iter().any(|v| v == "detail") {
            return Ok(load_fixture("detail-applied.json"));
        }
        Ok(br#"{"result":{"processInstanceList":[{"processInstanceId":"INST-DEMO-001","status":"RUNNING"}],"hasMore":false}}"#.to_vec())
    });
    let restarted = OvertimeService::shared(runner, &reopen());
    for _ in 0..2 {
        let h = restarted.fetch_applied_records(
            &account, code, "2026-06-01T00:00:00+08:00", "2026-06-30T23:59:59+08:00",
        ).await;
        assert!(h.overlaps(&snap.draft));
    }
    let local = db.applications(&account.id, "2026-06").unwrap();
    assert_eq!(local.len(), 1);
    assert_eq!(local[0].status, "RUNNING");
    assert_eq!(local[0].instance_id, "INST-DEMO-001");
    assert!(local[0].title.is_none());
    let raw = std::fs::read(&file).unwrap();
    assert!(!String::from_utf8_lossy(&raw).contains(&snap.reason));
    let invalid = RecordsDatabase::new(file.join("unwritable"));
    let ledger = SubmissionLedger::open_with_database(Some(path), Some(invalid));
    assert!(!ledger.available());
    let (runner, cmds) = MockRunner::new(|_| Ok(vec![]));
    assert!(OvertimeService::shared(runner, &ledger)
        .submit_confirmed(&account, code, "900101", &snap, false).await.is_err());
    assert!(cmds.lock().unwrap().is_empty());
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn forecast_serialization_and_draft_gate_cache_scope_to_routing_fields() {
    let mut snap = confirmation();
    snap.schema.select_fields.push(overtime::OvertimeSelectField {
        id: "opt_s1".into(),
        label: "可选分类".into(),
        required: false,
        options: vec!["甲".into(), "乙".into()],
    });
    snap.schema.extra_text_fields.push(overtime::OvertimeTextFieldSpec {
        id: "req_t1".into(),
        label: "必填补充文本".into(),
        placeholder: None,
        required: true,
        is_multiline: false,
    });
    snap.draft.reason = "真实原因".into();
    snap.draft.select_values.insert("可选分类".into(), "甲".into());
    snap.draft.extra_text_values.insert("多人加班".into(), "合成组".into());
    snap.draft.extra_text_values.insert("必填补充文本".into(), "补充A".into());

    let forecast_json = overtime::serialize_form_values(&snap.draft, &snap.schema, true).unwrap();
    let forecast_map: BTreeMap<String, String> = serde_json::from_str(&forecast_json).unwrap();
    assert_eq!(
        forecast_map.get("加班原因").map(String::as_str),
        Some(FORECAST_PLACEHOLDER_REASON)
    );
    assert_eq!(forecast_map.get("可选分类").map(String::as_str), Some("甲"));
    assert!(!forecast_map.contains_key("多人加班"));
    assert!(!forecast_map.contains_key("必填补充文本"));
    assert_eq!(forecast_map.get("是否法定假日").map(String::as_str), Some("否"));

    let mut gate = overtime::DraftGate::default();
    gate.edited(1);
    assert!(gate
        .cached_preview(&snap.context, &snap.schema, &snap.draft)
        .unwrap()
        .is_none());

    // Unsuccessful forecast must never be cached.
    let mut failed = snap.forecast.clone();
    failed.success = false;
    gate.finish_preview(1, &snap.context, &snap.schema, &snap.draft, &failed)
        .unwrap();
    assert!(gate
        .cached_preview(&snap.context, &snap.schema, &snap.draft)
        .unwrap()
        .is_none());

    // Successful forecast hits across non-routing edits and survives clear().
    gate.finish_preview(1, &snap.context, &snap.schema, &snap.draft, &snap.forecast)
        .unwrap();
    let mut alt_draft = snap.draft.clone();
    alt_draft.start_text.push_str(":42");
    alt_draft.reason = "另一个原因".into();
    alt_draft.extra_text_values.insert("多人加班".into(), "另一组".into());
    alt_draft.extra_text_values.insert("必填补充文本".into(), "补充B".into());
    gate.clear();
    assert_eq!(
        gate.cached_preview(&snap.context, &snap.schema, &alt_draft)
            .unwrap(),
        Some(snap.forecast.clone())
    );
    let mut changed_optional = alt_draft.clone();
    changed_optional.select_values.insert("可选分类".into(), "乙".into());
    assert!(gate
        .cached_preview(&snap.context, &snap.schema, &changed_optional)
        .unwrap()
        .is_none());

    // Cache misses when generation, dept_id, or schema change.
    let mut other_gen = snap.context.clone();
    other_gen.generation += 1;
    assert!(gate
        .cached_preview(&other_gen, &snap.schema, &alt_draft)
        .unwrap()
        .is_none());
    let mut other_dept = snap.context.clone();
    other_dept.dept_id = "900102".into();
    assert!(gate
        .cached_preview(&other_dept, &snap.schema, &alt_draft)
        .unwrap()
        .is_none());
    let mut other_schema = snap.schema.clone();
    other_schema.name = "不同名称".into();
    assert!(gate
        .cached_preview(&snap.context, &other_schema, &alt_draft)
        .unwrap()
        .is_none());

    // Self-select successful forecast IS cached while still blocking submit.
    let mut holiday_draft = snap.draft.clone();
    holiday_draft.select_values.insert("是否法定假日".into(), "是".into());
    holiday_draft.reason = "假日加班".into();
    let mut self_select = snap.forecast.clone();
    self_select.has_required_self_select = true;
    gate.edited(2);
    gate.finish_preview(2, &snap.context, &snap.schema, &holiday_draft, &self_select)
        .unwrap();
    assert_eq!(
        gate.cached_preview(&snap.context, &snap.schema, &holiday_draft)
            .unwrap(),
        Some(self_select.clone())
    );
    let mut self_snap = snap.clone();
    self_snap.draft_version = 2;
    self_snap.draft = holiday_draft;
    self_snap.reason = "假日加班".into();
    self_snap.forecast = self_select;
    self_snap.form_values_json =
        overtime::serialize_form_values(&self_snap.draft, &self_snap.schema, false).unwrap();
    assert!(gate.validate_submit(2, &self_snap).is_err());
}
