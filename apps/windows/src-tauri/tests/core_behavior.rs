use dingtick_windows_lib::core::clock;
use dingtick_windows_lib::core::model::{
    clamp_start_reminder_lead_minutes, Account, AttendanceOverlay, DingTalkError, Punch, Schedule,
    Shift, Snapshot, StartCheckState, DEFAULT_START_REMINDER_LEAD_MINUTES,
    MAX_START_REMINDER_LEAD_MINUTES,
};
use dingtick_windows_lib::core::skin::AppSkin;
use dingtick_windows_lib::dingtalk::classify_error;
use dingtick_windows_lib::platform::overlay_render::{
    composite_badge, composite_countdown_mask_bgra, edge_glow_depth, pulse_alpha, render_edge_glow_bgra,
    GlowTint,
};
use dingtick_windows_lib::state::window_layout::{
    resolve_panel_position, resolve_pill_position, MonitorRect, WindowPosition,
};
use dingtick_windows_lib::state::AppState;

#[test]
fn overlay_and_polling_match_contract() {
    let day = "2026-12-08";
    let start_ms = clock::date_on_day("09:00:00", day).unwrap();
    let end_ms = clock::date_on_day("18:00:00", day).unwrap();

    let mut snap = Snapshot::new("corp:me", day);
    snap.schedule = Schedule::Work(Shift {
        start_ms,
        end_ms,
        adjusted_end_ms: None,
        class_id: Some("42".to_string()),
    });

    // Start overlay only appears when armed by startAlertActive within [shift.start - 1h, target.time)
    let very_early = clock::date_on_day("05:00:00", day).unwrap();
    let before_1h = clock::date_on_day("07:59:59", day).unwrap();
    let at_1h = clock::date_on_day("08:00:00", day).unwrap();
    let before_5m = clock::date_on_day("08:54:59", day).unwrap();
    let at_5m = clock::date_on_day("08:55:00", day).unwrap();
    let deadline = clock::date_on_day("09:30:00", day).unwrap();
    let after_deadline = clock::date_on_day("09:30:01", day).unwrap();

    assert_eq!(snap.overlay(very_early, true, 60), None);
    assert_eq!(snap.overlay(before_1h, true, 60), None);
    assert_eq!(snap.overlay(end_ms, true, 60), None);

    assert_eq!(snap.overlay(at_1h, false, 60), None);
    assert_eq!(snap.overlay(before_5m, false, 60), None);
    assert_eq!(snap.overlay(at_5m, false, 60), None);
    assert_eq!(snap.overlay(deadline, false, 60), None);
    assert_eq!(snap.overlay(after_deadline, false, 60), None);

    assert_eq!(snap.overlay(at_1h, true, 60), Some(AttendanceOverlay::Start { can_dismiss: true }));
    assert_eq!(snap.overlay(at_5m, true, 60), Some(AttendanceOverlay::Start { can_dismiss: true }));
    assert_eq!(snap.overlay(after_deadline, true, 60), Some(AttendanceOverlay::Start { can_dismiss: true }));
    assert_eq!(snap.overlay(at_1h, true, 30), None);
    assert_eq!(snap.overlay(at_5m, true, 30), Some(AttendanceOverlay::Start { can_dismiss: true }));
    assert_eq!(clamp_start_reminder_lead_minutes(-5), 0);
    assert_eq!(clamp_start_reminder_lead_minutes(9999), MAX_START_REMINDER_LEAD_MINUTES);
    assert!(snap.due_reminders(at_5m).is_empty());

    // End countdown only activates for confirmed target (dingtalk or manual)
    snap.punches.insert(Punch::Start, clock::date_on_day("09:00:00", day).unwrap());
    assert_eq!(snap.overlay(after_deadline, true, 60), None);
    snap.manual_end_ms = Some(clock::date_on_day("18:16:02", day).unwrap());
    let target_ms = snap.target().unwrap().time_ms;
    assert_eq!(snap.overlay(target_ms - 11_000, false, 60), None);
    assert_eq!(
        snap.overlay(target_ms - 10_000, false, 60),
        Some(AttendanceOverlay::Countdown { seconds: 10 })
    );
    assert_eq!(
        snap.overlay(target_ms - 200, false, 60),
        Some(AttendanceOverlay::Countdown { seconds: 1 })
    );
    assert_eq!(snap.overlay(target_ms, false, 60), Some(AttendanceOverlay::End));
    assert!(snap.dismiss_overlay(target_ms));
    assert_eq!(snap.overlay(target_ms + 60_000, false, 60), None);
}

#[test]
fn start_check_state_and_app_state_lifecycle() {
    let day = "2026-12-08";
    let start_ms = clock::date_on_day("09:00:00", day).unwrap();
    let end_ms = clock::date_on_day("18:00:00", day).unwrap();
    let t0 = clock::date_on_day("08:30:00", day).unwrap();

    let mut snap = Snapshot::new("corp:me", day);
    snap.schedule = Schedule::Work(Shift {
        start_ms,
        end_ms,
        adjusted_end_ms: None,
        class_id: Some("42".to_string()),
    });

    let mut check = StartCheckState::default();
    check.request_check();
    assert!(check.is_check_pending());
    assert!(!check.is_alert_active());

    // Offline on wake/boot schedules up to 2 quick retries spaced 8s apart
    check.mark_sync_started();
    check.handle_sync_result(
        Some(&snap),
        t0,
        DEFAULT_START_REMINDER_LEAD_MINUTES,
        Some(DingTalkError::Offline),
        Some(DingTalkError::Offline),
        false,
    );
    assert!(check.is_check_pending());
    assert!(!check.is_alert_active());
    assert_eq!(check.remaining_quick_retries(), 1);
    assert!(!check.needs_quick_retry(t0 + 7_999));
    assert!(check.needs_quick_retry(t0 + 8_000));

    let t1 = t0 + 8_000;
    check.mark_sync_started();
    snap.punches_checked_at_ms = Some(t1);
    check.handle_sync_result(
        Some(&snap),
        t1,
        DEFAULT_START_REMINDER_LEAD_MINUTES,
        None,
        None,
        false,
    );
    assert!(!check.is_check_pending());
    assert!(check.is_alert_active());

    // AppState integration: dismiss clears alert until next unlock/wake; lock clears alert
    let mut state = AppState::load(None, false);
    assert_eq!(state.start_reminder_lead_minutes(), 60);
    state.now_ms = t1;
    state.bind_account(Account::parse("corp:me", Some("Org"), Some("Me")).unwrap());
    state.snapshot = Some(snap.clone());
    state.request_start_check();
    state.start_check.mark_sync_started();
    state.start_check.handle_sync_result(
        state.snapshot.as_ref(),
        t1,
        state.start_reminder_lead_minutes(),
        None,
        None,
        false,
    );
    assert_eq!(
        state.current_overlay(),
        Some(AttendanceOverlay::Start { can_dismiss: true })
    );

    state.dismiss_overlay(t1);
    assert_eq!(state.current_overlay(), None);
    assert!(!state.start_check.should_request_window_entry_check(
        state.snapshot.as_ref(),
        t1 + 60_000,
        state.start_reminder_lead_minutes()
    ));
    // Regular sync without new unlock does not re-trigger
    state.start_check.handle_sync_result(
        state.snapshot.as_ref(),
        t1 + 300_000,
        state.start_reminder_lead_minutes(),
        None,
        None,
        false,
    );
    assert_eq!(state.current_overlay(), None);

    // Next unlock re-requests and re-triggers if still unpunched
    state.request_start_check();
    state.start_check.mark_sync_started();
    state.start_check.handle_sync_result(
        state.snapshot.as_ref(),
        t1 + 310_000,
        state.start_reminder_lead_minutes(),
        None,
        None,
        false,
    );
    assert_eq!(
        state.current_overlay(),
        Some(AttendanceOverlay::Start { can_dismiss: true })
    );

    // Lock / sleep clears active alert
    state.clear_start_alert();
    assert!(state.system_inactive);
    assert_eq!(state.current_overlay(), None);

    // Stay-awake window-entry fallback: boot at 05:00 -> enter 08:00 -> triggers once
    let t_early = clock::date_on_day("05:00:00", day).unwrap();
    let t_before_win = clock::date_on_day("07:59:59", day).unwrap();
    let t_win = clock::date_on_day("08:00:00", day).unwrap();
    state.system_inactive = false;
    state.start_check.reset();
    state.request_start_check();
    state.start_check.mark_sync_started();
    state.start_check.handle_sync_result(
        state.snapshot.as_ref(),
        t_early,
        state.start_reminder_lead_minutes(),
        None,
        None,
        false,
    );
    assert_eq!(state.current_overlay(), None);
    assert!(!state.start_check.should_request_window_entry_check(
        state.snapshot.as_ref(),
        t_before_win,
        60
    ));
    assert!(state.start_check.should_request_window_entry_check(
        state.snapshot.as_ref(),
        t_win,
        60
    ));
    state.start_check.request_window_entry_check(60);
    state.start_check.mark_sync_started();
    state.start_check.handle_sync_result(
        state.snapshot.as_ref(),
        t_win,
        60,
        None,
        None,
        false,
    );
    state.now_ms = t_win;
    assert_eq!(
        state.current_overlay(),
        Some(AttendanceOverlay::Start { can_dismiss: true })
    );

    // Changing lead time to 30m at 08:15 clears alert and re-arms window entry for 08:30
    let t_0815 = clock::date_on_day("08:15:00", day).unwrap();
    state.set_start_reminder_lead_minutes(30, t_0815);
    assert_eq!(state.start_reminder_lead_minutes(), 30);
    assert_eq!(state.current_overlay(), None);
    assert!(state.start_check.should_request_window_entry_check(
        state.snapshot.as_ref(),
        clock::date_on_day("08:30:00", day).unwrap(),
        30
    ));

    // Punched start clears alert automatically
    state.set_start_reminder_lead_minutes(60, t1 + 320_000);
    state.request_start_check();
    state.start_check.mark_sync_started();
    state.start_check.handle_sync_result(
        state.snapshot.as_ref(),
        t1 + 320_000,
        state.start_reminder_lead_minutes(),
        None,
        None,
        false,
    );
    assert_eq!(
        state.current_overlay(),
        Some(AttendanceOverlay::Start { can_dismiss: true })
    );
    state.snapshot.as_mut().unwrap().punches.insert(Punch::Start, t1 + 330_000);
    state.start_check.handle_sync_result(
        state.snapshot.as_ref(),
        t1 + 335_000,
        state.start_reminder_lead_minutes(),
        None,
        None,
        true,
    );
    assert_eq!(state.current_overlay(), None);
}

#[test]
fn skin_and_error_classification_match_contract() {
    assert_eq!(AppSkin::resolve(Some("default")), AppSkin::Standard);
    assert_eq!(AppSkin::resolve(Some("christmas")), AppSkin::Christmas);
    assert_eq!(AppSkin::resolve(Some("springFestival")), AppSkin::SpringFestival);
    assert_eq!(AppSkin::resolve(Some("unknown")), AppSkin::Standard);
    assert_eq!(AppSkin::resolve(None), AppSkin::Standard);

    assert_eq!(classify_error("dial tcp: no such host"), DingTalkError::Offline);
    assert_eq!(classify_error("network is down"), DingTalkError::Offline);
    assert_eq!(classify_error("no route to host"), DingTalkError::Offline);
    assert_eq!(classify_error("connectex: an unreachable network"), DingTalkError::Offline);
    assert_eq!(classify_error("网络连接失败"), DingTalkError::Offline);
    assert_eq!(classify_error("connection timed out"), DingTalkError::Timeout);
    assert_eq!(classify_error("please run dws auth login"), DingTalkError::Authentication);
    assert_eq!(classify_error("context deadline exceeded timeout"), DingTalkError::Timeout);
    assert_eq!(classify_error("accessdenied"), DingTalkError::Denied);
    assert_eq!(classify_error("something else"), DingTalkError::CommandFailed);
}

#[test]
fn overlay_render_produces_expected_glow_and_countdown_pixels() {
    assert_eq!(edge_glow_depth(1920, 1080), 88.0);
    assert!((edge_glow_depth(500, 400) - 48.0).abs() < 0.01);

    // Pulse opacity bounds & reduced motion constant
    assert_eq!(pulse_alpha(0.0, true), 217);
    assert_eq!(pulse_alpha(0.45, true), 217);
    assert_eq!(pulse_alpha(0.0, false), 242);
    assert_eq!(pulse_alpha(1.35, false), 97);
    assert_eq!(pulse_alpha(2.7, false), 242);

    for tint in [GlowTint::Red, GlowTint::Green] {
        let mut mask = vec![0; 120 * 38 * 4];
        let center = (19 * 120 + 60) * 4;
        mask[center] = 255;
        composite_badge(&mut mask, 120, 38, tint);
        assert_eq!(&mask[..4], &[0; 4]);
        assert_eq!(mask[center + 3], 255);
        assert_eq!(mask[center + 2] > mask[center + 1], tint == GlowTint::Red);
        assert!(mask
            .chunks_exact(4)
            .all(|p| p[..3].iter().all(|c| *c <= p[3])));
    }

    // Edge glow buffer: edge pixels non-zero, center pixel fully transparent
    let w = 100u32;
    let h = 100u32;
    let red_buf = render_edge_glow_bgra(w, h, GlowTint::Red);
    assert_eq!(red_buf.len(), (w * h * 4) as usize);
    // Top-left corner (0, 0) has high red alpha
    assert!(red_buf[3] > 220);
    assert!(red_buf[2] > red_buf[0]); // R > B
    // Center (50, 50) is outside 12px depth -> transparent zero
    let center_idx = ((50 * w + 50) * 4) as usize;
    assert_eq!(&red_buf[center_idx..center_idx + 4], &[0, 0, 0, 0]);

    let green_buf = render_edge_glow_bgra(w, h, GlowTint::Green);
    assert!(green_buf[1] > green_buf[2]); // G > R

    let mut mask = vec![0; 100 * 100 * 4];
    let center = (50 * 100 + 50) * 4;
    mask[center] = 255;
    let full = composite_countdown_mask_bgra(&mask, 100, 10, 10);
    assert_eq!(&full[..4], &[0; 4]);
    assert_eq!(&full[center..center + 4], &[255; 4]);
    let right = (50 * 100 + 95) * 4;
    let left = (50 * 100 + 5) * 4;
    assert_eq!(&full[left..left + 4], &[87, 194, 255, 255]);
    let last = composite_countdown_mask_bgra(&mask, 100, 3, 10);
    assert_eq!(&last[right..right + 4], &[99, 105, 255, 255]);
    assert!(last[left + 2] < 100);
    let preview = composite_countdown_mask_bgra(&mask, 100, 3, 3);
    assert_eq!(&preview[left..left + 4], &[99, 105, 255, 255]);
    assert!(preview.chunks_exact(4).all(|p| p[..3].iter().all(|c| *c <= p[3])));
}

#[test]
fn window_layout_and_pill_position_persistence() {
    let monitors = vec![
        MonitorRect {
            x: 0,
            y: 0,
            width: 1920,
            height: 1040,
        },
        MonitorRect {
            x: 1920,
            y: 0,
            width: 2560,
            height: 1400,
        },
    ];

    // Default pill position lands bottom-right on primary monitor
    let def_pill = resolve_pill_position(None, (156, 38), &monitors, 0).unwrap();
    assert_eq!(def_pill, WindowPosition { x: 1740, y: 978 });

    // Valid position on secondary monitor is preserved
    let sec_pill = resolve_pill_position(
        Some(WindowPosition { x: 2400, y: 500 }),
        (156, 38),
        &monitors,
        0,
    )
    .unwrap();
    assert_eq!(sec_pill, WindowPosition { x: 2400, y: 500 });

    // Detached secondary monitor coordinate clamps back onto attached primary monitor
    let clamped = resolve_pill_position(
        Some(WindowPosition { x: 2400, y: 500 }),
        (156, 38),
        &monitors[..1],
        0,
    )
    .unwrap();
    assert!(clamped.x <= 1920 - 156 - 8);
    assert!(clamped.y >= 8);

    // Panel anchors above pill when space allows, and below pill when pill is near top edge
    let above = resolve_panel_position((400, 504), Some((1700, 960, 156, 38)), &monitors, 0).unwrap();
    assert_eq!(above.y, 960 - 504 - 10);
    let below = resolve_panel_position((400, 504), Some((1700, 20, 156, 38)), &monitors, 0).unwrap();
    assert_eq!(below.y, 20 + 38 + 10);

    // Fallback when pill hidden lands bottom-right of primary
    let fallback = resolve_panel_position((400, 504), None, &monitors, 0).unwrap();
    assert_eq!(
        fallback,
        WindowPosition {
            x: 1920 - 400 - 16,
            y: 1040 - 504 - 16,
        }
    );

    // State persistence round-trip + backward compatibility
    let tmp = std::env::temp_dir().join(format!("dingtick-state-test-{}.json", std::process::id()));
    let _ = std::fs::remove_file(&tmp);
    // Write legacy JSON without pillPosition
    std::fs::write(&tmp, r#"{"skin":"christmas","pillVisible":false}"#).unwrap();
    let mut state = AppState::load(Some(tmp.clone()), false);
    assert_eq!(state.pill_visible(), false);
    assert_eq!(state.pill_position(), None);
    assert_eq!(state.start_reminder_lead_minutes(), 60);

    state.set_pill_position(WindowPosition { x: 1234, y: 567 });
    state.set_start_reminder_lead_minutes(30, clock::date_on_day("08:00:00", "2026-12-08").unwrap());
    let reloaded = AppState::load(Some(tmp.clone()), false);
    assert_eq!(reloaded.pill_position(), Some(WindowPosition { x: 1234, y: 567 }));
    assert_eq!(reloaded.start_reminder_lead_minutes(), 30);
    let _ = std::fs::remove_file(&tmp);
}

#[test]
fn sync_recovery_is_scoped_to_account_and_day() {
    let mut state = AppState::load(None, false);
    let account = |user: &str| Account {
        id: format!("corp:{user}"),
        user_id: user.into(),
        organization: "corp".into(),
        name: user.into(),
    };
    state.bind_account(account("a"));
    let now = state.now_ms;
    let snap = state.snapshot.as_mut().unwrap();
    snap.schedule = Schedule::Rest;
    snap.schedule_checked_at_ms = Some(now - 60_000);
    snap.punches_checked_at_ms = Some(now);
    snap.sent.insert(Punch::End);
    state.persist_current_snapshot();
    state.issue = Some(DingTalkError::Offline);
    for delay in [30, 60, 120, 240, 300, 300] {
        state.record_sync(false);
        assert_eq!(state.retry_interval_secs(), Some(delay));
    }
    let failed = state.to_dto();
    assert!(!failed.schedule_verified && failed.punches_verified && failed.auto_retry);
    assert_ne!(failed.schedule_checked_label, failed.punches_checked_label);
    state.record_sync(true);
    assert!(!state.to_dto().schedule_verified);
    state.issue = None;
    state.record_sync(false);
    let restored = state.to_dto();
    assert!(restored.revision > failed.revision);
    assert!(restored.schedule_verified && !restored.auto_retry);
    assert_eq!(state.retry_interval_secs(), None);
    let generation = state.generation;
    state.bind_account(account("b"));
    assert_ne!(state.generation, generation);
    assert!(state.to_dto().schedule_checked_label.is_none());
    assert!(state.snapshot.as_ref().unwrap().sent.is_empty());
    state.bind_account(account("a"));
    assert!(!state.to_dto().schedule_verified);
    assert!(state.snapshot.as_ref().unwrap().sent.contains(&Punch::End));
    let request = state.break_request;
    assert!(state.update_clock(now + 86_400_000));
    assert_ne!(request, state.break_request);
    assert!(state.to_dto().punches_checked_label.is_none());
    assert!(state.snapshot.as_ref().unwrap().sent.is_empty());
}

#[test]
fn undated_schedule_cannot_arm_start_after_failed_query() {
    let day = "2026-12-08";
    let now = clock::date_on_day("08:30", day).unwrap();
    let mut snap = Snapshot::new("corp:me", day);
    snap.schedule = Schedule::Work(Shift {
        start_ms: clock::date_on_day("09:00", day).unwrap(),
        end_ms: clock::date_on_day("18:00", day).unwrap(),
        adjusted_end_ms: None,
        class_id: None,
    });
    snap.punches_checked_at_ms = Some(now);
    let mut check = StartCheckState::default();
    check.request_check();
    check.handle_sync_result(Some(&snap), now, 60, Some(DingTalkError::Offline), None, false);
    assert!(!check.is_alert_active() && check.is_check_pending());
    check.handle_sync_result(Some(&snap), now, 60, None, None, false);
    assert!(check.is_alert_active());
}

#[test]
fn cached_shift_reminds_offline_and_reconciles_on_recovery() {
    let day = "2026-12-08";
    let now = clock::date_on_day("08:00", day).unwrap();
    let mut snap = Snapshot::new("corp:me", day);
    snap.schedule = Schedule::Work(Shift {
        start_ms: clock::date_on_day("09:00", day).unwrap(),
        end_ms: clock::date_on_day("18:00", day).unwrap(),
        adjusted_end_ms: None,
        class_id: None,
    });
    snap.schedule_checked_at_ms = Some(now - 86_400_000);
    for error in [DingTalkError::Offline, DingTalkError::Timeout] {
        let mut snap = snap.clone();
        let mut check = StartCheckState::default();
        check.request_check();
        check.handle_sync_result(Some(&snap), now - 1, 60, Some(error), Some(error), false);
        assert!(!check.is_alert_active());
        assert!(check.should_request_window_entry_check(Some(&snap), now, 60));
        check.request_window_entry_check(60);
        check.handle_sync_result(Some(&snap), now, 60, Some(error), Some(error), false);
        assert!(check.is_alert_active());
        assert_eq!(snap.punches_checked_at_ms, None);
        assert_eq!(
            snap.overlay(now, check.is_alert_active(), 60),
            Some(AttendanceOverlay::Start { can_dismiss: true })
        );
        check.dismiss_alert(60);
        check.handle_sync_result(Some(&snap), now, 60, Some(error), Some(error), false);
        assert!(!check.is_alert_active());
        assert!(!check.should_request_window_entry_check(Some(&snap), now, 60));
        check.request_check();
        check.handle_sync_result(Some(&snap), now, 60, None, Some(error), false);
        assert!(check.is_alert_active());
        snap.punches_checked_at_ms = Some(now);
        snap.punches.insert(Punch::Start, now);
        check.handle_sync_result(Some(&snap), now, 60, None, None, true);
        assert!(!check.is_alert_active());
        check.request_check();
        check.handle_sync_result(Some(&snap), now, 60, Some(error), Some(error), false);
        assert!(!check.is_alert_active());
    }
    let alerts = |value: &Snapshot, error, at| {
        let mut check = StartCheckState::default();
        check.request_check();
        check.handle_sync_result(Some(value), at, 60, Some(DingTalkError::Offline), error, false);
        check.is_alert_active()
    };
    for error in [DingTalkError::Authentication, DingTalkError::Denied, DingTalkError::MissingCLI,
                  DingTalkError::CommandFailed, DingTalkError::UnexpectedResponse] {
        assert!(!alerts(&snap, Some(error), now));
    }
    assert!(!alerts(&snap, Some(DingTalkError::Offline), now + 86_400_000));
    snap.punches_checked_at_ms = Some(now);
    assert!(alerts(&snap, None, now));
    snap.schedule = Schedule::Rest;
    assert!(!alerts(&snap, Some(DingTalkError::Offline), now));
    snap.schedule = Schedule::Pending;
    assert!(!alerts(&snap, Some(DingTalkError::Offline), now));
}

#[test]
fn relaxed_manual_time_normalization_and_dto_details() {
    assert_eq!(clock::normalize_manual_time("18:30").as_deref(), Some("18:30"));
    assert_eq!(clock::normalize_manual_time("18：30").as_deref(), Some("18:30"));
    assert_eq!(clock::normalize_manual_time("１８：３０").as_deref(), Some("18:30"));
    assert_eq!(clock::normalize_manual_time("18.30").as_deref(), Some("18:30"));
    assert_eq!(clock::normalize_manual_time("1830").as_deref(), Some("18:30"));
    assert_eq!(clock::normalize_manual_time("9:30").as_deref(), Some("09:30"));
    assert_eq!(clock::normalize_manual_time("930").as_deref(), Some("09:30"));
    assert_eq!(clock::normalize_manual_time("18 30").as_deref(), Some("18:30"));

    for invalid in ["24:00", "18:60", "18:5", "18", "18:30:00", "abc"] {
        assert_eq!(clock::normalize_manual_time(invalid), None);
    }

    let day = "2026-12-08";
    let start_ms = clock::date_on_day("09:00:00", day).unwrap();
    let end_ms = clock::date_on_day("18:00:00", day).unwrap();

    let mut snap = Snapshot::new("corp:me", day);
    snap.schedule = Schedule::Work(Shift {
        start_ms,
        end_ms,
        adjusted_end_ms: None,
        class_id: None,
    });
    snap.punches.insert(Punch::Start, clock::date_on_day("08:55:00", day).unwrap());
    assert_eq!(snap.suggested_manual_end_ms(), None);

    snap.punches.insert(Punch::Start, clock::date_on_day("09:12:35", day).unwrap());
    assert_eq!(
        snap.suggested_manual_end_ms(),
        Some(clock::date_on_day("18:12:35", day).unwrap())
    );

    snap.punches.insert(Punch::Start, clock::date_on_day("09:35:00", day).unwrap());
    assert_eq!(snap.suggested_manual_end_ms(), None);

    snap.schedule = Schedule::Work(Shift {
        start_ms,
        end_ms,
        adjusted_end_ms: Some(clock::date_on_day("18:15:00", day).unwrap()),
        class_id: None,
    });
    snap.punches.insert(Punch::Start, clock::date_on_day("09:12:35", day).unwrap());
    assert_eq!(snap.suggested_manual_end_ms(), None);

    let now = clock::date_on_day("08:40:00", day).unwrap();
    let mut state = AppState::load(None, false);
    state.now_ms = now;
    state.bind_account(Account {
        id: "corp:me".into(),
        user_id: "me".into(),
        organization: "corp".into(),
        name: "me".into(),
    });
    {
        let mut s = Snapshot::new("corp:me", day);
        s.schedule = Schedule::Work(Shift {
            start_ms,
            end_ms,
            adjusted_end_ms: None,
            class_id: None,
        });
        s.punches_checked_at_ms = Some(now);
        state.snapshot = Some(s);
    }

    let before_dto = state.to_dto();
    assert_eq!(before_dto.header_date, "12月8日 周二");
    assert_eq!(before_dto.start_punch.detail_text.as_deref(), Some("计划 09:00"));
    assert_eq!(before_dto.end_punch.detail_text.as_deref(), Some("参考 18:00"));
    assert_eq!(before_dto.suggested_end_time, None);

    assert!(state.confirm_manual_end("1830", now));
    assert_eq!(state.to_dto().basis_text.as_deref(), Some("上班 09:00 · 手动下班 18:30"));
    assert!(state.confirm_manual_end("18：15", now));
    let after_dto = state.to_dto();
    assert_eq!(after_dto.basis_text.as_deref(), Some("上班 09:00 · 手动下班 18:15"));
    assert_eq!(after_dto.end_punch.detail_text.as_deref(), Some("手动卡点 18:15"));

    let work_now = clock::date_on_day("16:30:00", day).unwrap();
    state.update_clock(work_now);
    if let Some(s) = state.snapshot.as_mut() {
        s.manual_end_ms = None;
        s.punches.insert(Punch::Start, clock::date_on_day("09:12:35", day).unwrap());
    }
    let work_dto = state.to_dto();
    assert_eq!(work_dto.start_punch.detail_text.as_deref(), Some("弹性 +12 分"));
    assert_eq!(work_dto.end_punch.detail_text.as_deref(), Some("参考 18:00"));
    assert_eq!(work_dto.suggested_end_time.as_deref(), Some("18:12"));
}
