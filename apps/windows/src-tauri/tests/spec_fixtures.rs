use dingtick_windows_lib::core::clock;
use dingtick_windows_lib::core::model::{
    Account, AttendanceOverlay, BreakInterval, DingTalkError, Punch, Schedule, Shift, Snapshot,
    TargetSource,
};
use dingtick_windows_lib::core::response;
use dingtick_windows_lib::core::timer::AttendanceTimer;
use dingtick_windows_lib::state::AppState;
use serde::Deserialize;
use std::path::PathBuf;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TimerFixturesFile {
    day: String,
    default_shift: DefaultShift,
    cases: Vec<TimerCase>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DefaultShift {
    start: String,
    end: String,
    class_id: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TimerCase {
    name: String,
    snapshot: Option<SnapshotInput>,
    now: String,
    expected: ExpectedTimer,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SnapshotInput {
    account_id: String,
    day: String,
    schedule: String,
    adjusted_end: Option<String>,
    manual_end: Option<String>,
    start_punch: Option<String>,
    end_punch: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ExpectedTimer {
    kind: String,
    seconds: Option<i64>,
    source: Option<String>,
    punch: Option<String>,
    overtime: Option<i64>,
}

fn spec_fixtures_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("..")
        .join("..")
        .join("spec")
        .join("fixtures")
}

fn load_fixture(rel: &str) -> Vec<u8> {
    let path = spec_fixtures_dir().join(rel);
    std::fs::read(&path).unwrap_or_else(|e| panic!("failed to read {}: {e}", path.display()))
}

fn make_expected(expected: &ExpectedTimer, day: &str) -> AttendanceTimer {
    match expected.kind.as_str() {
        "disconnected" => AttendanceTimer::Disconnected,
        "pending" => AttendanceTimer::Pending,
        "rest" => AttendanceTimer::Rest,
        "beforeStart" => AttendanceTimer::BeforeStart {
            seconds: expected.seconds.expect("seconds"),
        },
        "startDue" => AttendanceTimer::StartDue,
        "flexibleStart" => AttendanceTimer::FlexibleStart {
            seconds: expected.seconds.expect("seconds"),
        },
        "pastFlexibleStart" => AttendanceTimer::PastFlexibleStart {
            seconds: expected.seconds.expect("seconds"),
        },
        "beforeEnd" => {
            let source = match expected.source.as_deref().expect("source") {
                "dingtalk" => TargetSource::Dingtalk,
                "manual" => TargetSource::Manual,
                "reference" => TargetSource::Reference,
                other => panic!("unknown source {other}"),
            };
            AttendanceTimer::BeforeEnd {
                seconds: expected.seconds.expect("seconds"),
                source,
            }
        }
        "needsEndConfirmation" => AttendanceTimer::NeedsEndConfirmation,
        "endDue" => AttendanceTimer::EndDue,
        "overtime" => AttendanceTimer::Overtime {
            seconds: expected.seconds.expect("seconds"),
        },
        "completed" => {
            let punch_str = expected.punch.as_deref().expect("punch");
            let punch_ms = clock::date_on_day(punch_str, day).expect("valid punch time");
            AttendanceTimer::Completed {
                punch_ms,
                overtime: expected.overtime,
            }
        }
        other => panic!("unknown timer kind {other}"),
    }
}

#[test]
fn shared_spec_timer_cases_match_rust_core() {
    let data = load_fixture("timer-cases.json");
    let fixture: TimerFixturesFile = serde_json::from_slice(&data).expect("valid timer-cases.json");
    let day = &fixture.day;
    let default_start = clock::date_on_day(&fixture.default_shift.start, day).expect("default start");
    let default_end = clock::date_on_day(&fixture.default_shift.end, day).expect("default end");

    for case in &fixture.cases {
        let now_ms = clock::parse_absolute(&case.now)
            .unwrap_or_else(|| panic!("invalid now in case {}", case.name));
        let snapshot = case.snapshot.as_ref().map(|input| {
            let mut snap = Snapshot::new(&input.account_id, &input.day);
            snap.schedule = match input.schedule.as_str() {
                "pending" => Schedule::Pending,
                "rest" => Schedule::Rest,
                "work" => {
                    let adjusted = input
                        .adjusted_end
                        .as_deref()
                        .map(|t| clock::date_on_day(t, &input.day).expect("adjustedEnd"));
                    Schedule::Work(Shift {
                        start_ms: default_start,
                        end_ms: default_end,
                        adjusted_end_ms: adjusted,
                        class_id: fixture.default_shift.class_id.clone(),
                    })
                }
                other => panic!("unknown schedule {other}"),
            };
            if let Some(ref manual) = input.manual_end {
                snap.manual_end_ms = Some(clock::date_on_day(manual, &input.day).expect("manualEnd"));
            }
            if let Some(ref sp) = input.start_punch {
                snap.punches.insert(
                    Punch::Start,
                    clock::date_on_day(sp, &input.day).expect("startPunch"),
                );
            }
            if let Some(ref ep) = input.end_punch {
                snap.punches.insert(
                    Punch::End,
                    clock::date_on_day(ep, &input.day).expect("endPunch"),
                );
            }
            snap
        });

        let actual = AttendanceTimer::from_snapshot(snapshot.as_ref(), now_ms);
        let expected = make_expected(&case.expected, day);
        assert_eq!(actual, expected, "case failed: {}", case.name);
    }
}

#[test]
fn prefetched_shifts_survive_an_offline_restart() {
    let dir = std::env::temp_dir().join(format!("dingtick-{}", uuid::Uuid::new_v4()));
    let path = dir.join("state.json");
    let now = clock::date_on_day("23:59", "2026-12-08").unwrap();
    let account = Account::parse("corp:me", None, None).unwrap();
    let mut state = AppState::load(Some(path.clone()), false);
    state.update_clock(now);
    state.bind_account(account.clone());
    assert_eq!(state.begin_schedule_prefetch(), Some(now));
    assert_eq!(state.begin_schedule_prefetch(), None);
    let days: Vec<_> = (1..=7).map(|i| clock::day(now + i * 86_400_000)).collect();
    let data = load_fixture("dws/schedule-upcoming.json");
    let upcoming = response::upcoming_schedules(&data, &account, &days, now).unwrap();
    let dates: Vec<_> = upcoming.iter().map(|s| s.day.as_str()).collect();
    assert_eq!(dates, ["2026-12-09", "2026-12-10", "2026-12-15"]);
    assert_eq!(upcoming[1].schedule, Schedule::Rest);
    let reference = clock::date_on_day("17:30", "2026-12-15").unwrap();
    assert!(upcoming[2].due_reminders(reference)[0].reference);
    state.persist_upcoming(upcoming);
    state.persist_upcoming(Vec::new());
    assert!(state.statistics_cache("2026-12-01", "2026-12-31").is_empty());
    drop(state);

    let mut state = AppState::load(Some(path.clone()), false);
    let morning = clock::date_on_day("08:00", "2026-12-09").unwrap();
    state.update_clock(morning);
    state.request_start_check();
    let snap = state.snapshot.as_ref().unwrap();
    assert_eq!(snap.schedule_checked_at_ms, Some(now));
    assert!(snap.punches.is_empty() && snap.punches_checked_at_ms.is_none());
    state.issue = Some(DingTalkError::Offline);
    state.punch_issue = Some(DingTalkError::Offline);
    state.record_sync(false);
    state.start_check.handle_sync_result(
        state.snapshot.as_ref(), morning, 60, state.issue, state.punch_issue, false,
    );
    assert_eq!(state.current_overlay(), Some(AttendanceOverlay::Start { can_dismiss: true }));
    let dto = state.to_dto();
    assert!(dto.offline_reminders && !dto.schedule_verified && !dto.punches_verified);
    assert_eq!(dto.schedule_checked_label.as_deref(), Some("12-08 23:59"));
    state.clear_start_alert();
    assert_eq!(state.current_overlay(), None);
    state.request_start_check();
    state.syncing = true;
    assert_eq!(state.current_overlay(), Some(AttendanceOverlay::Start { can_dismiss: true }));
    state.dismiss_overlay(morning);
    state.syncing = false;
    state.start_check.handle_sync_result(
        state.snapshot.as_ref(), morning, 60, state.issue, state.punch_issue, false,
    );
    assert_eq!(state.current_overlay(), None);
    let end = clock::date_on_day("18:10", "2026-12-09").unwrap();
    state.update_clock(end - 10_000);
    assert_eq!(state.current_overlay(), Some(AttendanceOverlay::Countdown { seconds: 10 }));
    state.update_clock(end);
    assert_eq!(state.current_overlay(), Some(AttendanceOverlay::End));
    state.clear_start_alert();
    assert_eq!(state.current_overlay(), None);
    state.request_start_check();
    assert_eq!(state.current_overlay(), Some(AttendanceOverlay::End));
    state.bind_account(Account::parse("other:me", None, None).unwrap());
    assert_eq!(state.snapshot.as_ref().unwrap().schedule, Schedule::Pending);
    state.bind_account(account);
    state.update_clock(morning + 86_400_000);
    assert_eq!(state.snapshot.as_ref().unwrap().schedule, Schedule::Rest);
    assert!(state.current_overlay().is_none());
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn shared_spec_dws_fixtures_parse_accurately() {
    let day = "2026-12-08";

    let accounts = response::accounts(&load_fixture("dws/accounts.json")).expect("accounts");
    assert_eq!(accounts.len(), 1);
    assert_eq!(accounts[0].id, "corp:me");
    assert_eq!(accounts[0].organization, "Company");
    assert_eq!(accounts[0].name, "Tester");

    let adjusted =
        response::schedule(&load_fixture("dws/schedule-adjusted.json"), "me", day).expect("schedule");
    match adjusted {
        Schedule::Work(shift) => {
            assert_eq!(shift.start_ms, clock::date_on_day("09:00:00", day).unwrap());
            assert_eq!(shift.end_ms, clock::date_on_day("18:00:00", day).unwrap());
            assert_eq!(
                shift.adjusted_end_ms,
                clock::date_on_day("18:16:02", day)
            );
            assert_eq!(shift.class_id.as_deref(), Some("42"));
        }
        other => panic!("expected Work shift, got {other:?}"),
    }

    let rest = response::schedule(&load_fixture("dws/schedule-rest.json"), "me", day).expect("rest");
    assert_eq!(rest, Schedule::Rest);

    let breaks =
        response::breaks(&load_fixture("dws/breaks-standard.json"), "42", day).expect("breaks");
    assert_eq!(
        breaks,
        vec![BreakInterval {
            start_ms: clock::date_on_day("11:50:00", day).unwrap(),
            end_ms: clock::date_on_day("12:50:00", day).unwrap(),
        }]
    );

    let punches =
        response::punches(&load_fixture("dws/punches-mixed.json"), "me", day).expect("punches");
    assert_eq!(punches.len(), 1);
    assert_eq!(
        punches.get(&Punch::Start).copied(),
        clock::date_on_day("09:16:02", day)
    );
}

#[test]
fn shared_overlay_cases() {
    use dingtick_windows_lib::core::model::AttendanceOverlay;
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Input {
        now: String,
        expected: String,
        end: Option<String>,
        punched: Option<String>,
        lead: Option<i64>,
        armed: Option<bool>,
        rest: Option<bool>,
        next_day: Option<bool>,
        dismissed: Option<bool>,
    }
    let day = "2026-12-08";
    let time = |t: &str| clock::date_on_day(t, day).unwrap();
    let cases: Vec<Input> = serde_json::from_slice(&load_fixture("overlay-cases.json")).unwrap();
    for item in cases {
        let now = time(&item.now) + if item.next_day == Some(true) { 86_400_000 } else { 0 };
        let mut snap = Snapshot::new("fixture", day);
        snap.schedule = if item.rest == Some(true) {
            Schedule::Rest
        } else {
            Schedule::Work(Shift {
                start_ms: time("09:00"),
                end_ms: time("18:00"),
                adjusted_end_ms: item.end.as_deref().map(time),
                class_id: None,
            })
        };
        if let Some(punch) = item.punched {
            snap.punches.insert(if punch == "start" { Punch::Start } else { Punch::End }, now);
        }
        if item.dismissed == Some(true) {
            assert!(snap.dismiss_overlay(now));
        }
        let actual = snap.overlay(now, item.armed.unwrap_or(false), item.lead.unwrap_or(60));
        let value = match actual {
            Some(AttendanceOverlay::Start { can_dismiss: true }) => "start".to_owned(),
            Some(AttendanceOverlay::Start { can_dismiss: false }) => panic!("not dismissible"),
            Some(AttendanceOverlay::Countdown { seconds }) => seconds.to_string(),
            Some(AttendanceOverlay::End) => "end".to_owned(),
            None => "none".to_owned(),
        };
        assert_eq!(value, item.expected, "{}", item.now);
    }
}

#[test]
fn shared_statistics_week() {
    use dingtick_windows_lib::core::statistics::StatisticsDay;
    let data = load_fixture("dws/statistics.json");
    let today = "2026-12-06";
    let first = clock::date_on_day("00:00", "2026-11-30").unwrap();
    let days: Vec<_> = (0..7).map(|i| {
        let day = clock::day(first + i * 86_400_000);
        let result = response::punch_result(&data, "me", &day, today).unwrap();
        let mut snap = Snapshot::new("corp:me", &day);
        snap.punches = result.punches;
        if i == 0 {
            snap.break_periods = Some([("12:00", "13:00"), ("12:30", "13:30")].iter()
                .map(|(a, b)| BreakInterval {
                    start_ms: clock::date_on_day(a, &day).unwrap(),
                    end_ms: clock::date_on_day(b, &day).unwrap(),
                }).collect());
        }
        StatisticsDay::from_snapshot(&snap, today, result.flags, result.planned_end)
    }).collect();
    assert_eq!(days[0].work, Some(28800));
    assert_eq!(days[0].overtime, Some(1800));
    assert_eq!(days[0].break_deducted, Some(5400));
    assert!(!days[0].end_next_day);
    assert_eq!(days[1].overtime, None);
    assert_eq!(days[1].break_deducted, None);
    assert!(days[1].issues.contains(&"迟到".into()) && days[1].issues.contains(&"早退".into()));
    assert_eq!(days[2].status, "缺下班卡");
    assert_eq!(days[3].status, "时间异常");
    assert_eq!(days[4].status, "全天缺卡");
    assert_eq!(days[5].status, "无记录");
    assert_eq!(days[6].status, "待补全");
    assert_eq!(days.iter().filter_map(|row| row.work).sum::<i64>(), 58200);
    assert_eq!(days.iter().filter(|r| r.day.starts_with("2026-12")).filter_map(|r| r.work).sum::<i64>(), 29400);
}

#[test]
fn statistics_overnight_off_duty_and_break_deduction() {
    use dingtick_windows_lib::core::statistics::StatisticsDay;
    let payload = br#"{"ok":true,"data":{"records":[
      {"userId":"me","workDate":"2026-12-13","checkType":"OnDuty","userCheckTime":"2026-12-13 09:00:00","timeResult":"Normal"},
      {"userId":"me","workDate":"2026-12-13","checkType":"OffDuty","userCheckTime":"2026-12-14 00:30:00","baseCheckTime":"2026-12-13 18:00:00","timeResult":"Normal"}
    ]}}"#;
    let result = response::punch_result(payload, "me", "2026-12-13", "2026-12-14").unwrap();
    let mut snap = Snapshot::new("corp:me", "2026-12-13");
    snap.punches = result.punches;
    snap.break_periods = Some(vec![BreakInterval {
        start_ms: clock::date_on_day("12:00", "2026-12-13").unwrap(),
        end_ms: clock::date_on_day("13:00", "2026-12-13").unwrap(),
    }]);
    let stats = StatisticsDay::from_snapshot(&snap, "2026-12-14", result.flags, result.planned_end);
    assert!(stats.end_next_day);
    assert_eq!(stats.end.as_deref(), Some("00:30:00"));
    assert_eq!(stats.work, Some(52200));
    assert_eq!(stats.overtime, Some(23400));
    assert_eq!(stats.break_deducted, Some(3600));
    assert_eq!(stats.status, "已完成");
}

#[test]
fn sqlite_keeps_weekly_punches_flags_and_manual_settings_after_restart() {
    let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    let path = dir.join("state.json");
    let account = Account::parse("corp:me", None, None).unwrap();
    let start = clock::date_on_day("00:00", "2026-11-30").unwrap();
    let end = clock::date_on_day("00:00", "2026-12-06").unwrap();
    let mut state = AppState::load(Some(path.clone()), false);
    state.update_clock(end + 43_200_000);
    state.bind_account(account.clone());
    let mut old = Snapshot::new(&account.id, "2026-11-30");
    old.schedule = Schedule::Pending;
    state.database.as_ref().unwrap().save(&[old.clone()], true).unwrap();
    let week = response::statistics_week(
        &load_fixture("dws/statistics.json"), &account, start, end, "2026-12-06",
        &state.statistics_cache("2026-11-30", "2026-12-06"), end + 43_200_000,
    ).unwrap();
    let live = state.snapshot.as_mut().unwrap();
    live.manual_end_ms = Some(end + 66_600_000);
    live.sent.insert(Punch::End);
    state.store_statistics(week);
    assert_eq!(state.snapshot.as_ref().unwrap().manual_end_ms, Some(end + 66_600_000));
    assert!(state.snapshot.as_ref().unwrap().sent.contains(&Punch::End));
    state.database.as_ref().unwrap().save(&[old], true).unwrap();
    drop(state);
    let mut restored = AppState::load(Some(path), false);
    restored.update_clock(end + 90 * 86_400_000);
    let cached = restored.statistics_cache("2026-11-30", "2026-12-06");
    assert_eq!(cached.len(), 7);
    assert_eq!(restored.statistics_cache("2026-12-02", "2026-12-03").len(), 2);
    let row = |i| dingtick_windows_lib::core::statistics::StatisticsDay::from_history(&cached[i], "2027-03-06", true);
    assert_eq!(row(0).overtime, Some(1800));
    assert!(row(1).issues.contains(&"迟到".to_string()));
    assert!(row(2).issues.contains(&"缺下班卡".to_string()));
    restored.bind_account(Account::parse("other:me", None, None).unwrap());
    assert!(restored.statistics_cache("2026-11-30", "2026-12-06").is_empty());
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn sqlite_retries_failed_writes_without_reverting_to_the_legacy_day() {
    let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("state.json");
    let file = dir.join("records.sqlite3");
    let account = Account::parse("corp:me", None, None).unwrap();
    let day = "2026-12-08";
    let start = clock::date_on_day("09:00", day).unwrap();
    let end = clock::date_on_day("18:00", day).unwrap();
    let mut initial = Snapshot::new(&account.id, day);
    initial.punches.insert(Punch::Start, start);
    initial.punches_checked_at_ms = Some(start);
    initial.statistics_flags = Some(vec![]);
    let partial = dingtick_windows_lib::core::statistics::StatisticsDay::from_history(
        &initial, "2026-12-09", true,
    );
    assert_eq!(partial.status, "待确认");
    let legacy = serde_json::json!({ "account": account, "days": [initial] });
    std::fs::write(&path, legacy.to_string()).unwrap();
    let mut state = AppState::load(Some(path.clone()), false);
    state.update_clock(end);
    assert_eq!(state.snapshot.as_ref().unwrap().punches[&Punch::Start], start);
    std::fs::rename(&file, dir.join("backup")).unwrap();
    std::fs::create_dir(&file).unwrap();
    state.snapshot.as_mut().unwrap().punches.insert(Punch::End, end);
    state.persist_current_snapshot();
    assert!(state.to_dto().database_issue.is_some());
    drop(state);
    std::fs::remove_dir(&file).unwrap();
    std::fs::rename(dir.join("backup"), &file).unwrap();
    for _ in 0..2 {
        let mut state = AppState::load(Some(path.clone()), false);
        state.update_clock(end);
        assert!(state.to_dto().database_issue.is_none());
        let stored = state.database.as_ref().unwrap().snapshots(&account.id, day, day).unwrap();
        assert_eq!(stored[0].punches[&Punch::End], end);
        assert_eq!(stored[0].punches[&Punch::Start], start);
        assert!(!std::fs::read_to_string(&path).unwrap().contains("pendingDays"));
    }
    std::fs::remove_dir_all(dir).unwrap();
}
