import Foundation
import Testing
@testable import DingTickCore

private let day = "2026-12-08"

private func time(_ value: String) throws -> Date {
    try #require(WorkClock.date(value, on: day))
}

private func schedule(_ json: String) throws -> Schedule {
    try Response.schedule(Data(json.utf8), userID: "me", day: day)
}

@Test func dialSeparatesReferenceTargetsFromActualPunches() throws {
    var snapshot = Snapshot(accountID: "corp:me", day: day)
    snapshot.schedule = try schedule("""
    {"OnDuty":{"check_date_time":"09:00"},"OffDuty":{"check_date_time":"18:00"}}
    """)
    let start = try time("09:00")
    let actualStart = try time("09:12")
    let originalEnd = try time("18:00")
    let confirmedEnd = try time("18:12")
    let actualEnd = try time("18:24")

    let unchecked = try #require(AttendanceDialState(snapshot: snapshot, now: start, punchSyncFailed: false))
    #expect(unchecked.start?.status == .unverified)
    #expect(unchecked.end?.status == .unverified)

    snapshot.punchesCheckedAt = start
    let waiting = try #require(AttendanceDialState(
        snapshot: snapshot, now: start.addingTimeInterval(-1), punchSyncFailed: false
    ))
    #expect(waiting.start?.status == .pending)
    let due = try #require(AttendanceDialState(snapshot: snapshot, now: start, punchSyncFailed: false))
    #expect(due.start?.status == .due)

    snapshot.punches[.start] = actualStart
    let reference = try #require(AttendanceDialState(snapshot: snapshot, now: actualEnd, punchSyncFailed: false))
    #expect(reference.start?.status == .recorded)
    #expect(reference.start?.time == actualStart)
    #expect(reference.end == nil)
    #expect(reference.endTarget?.source == .reference)
    #expect(reference.endTarget?.time == originalEnd)

    snapshot.manualEnd = confirmedEnd
    let overdue = try #require(AttendanceDialState(snapshot: snapshot, now: actualEnd, punchSyncFailed: false))
    #expect(overdue.end?.status == .due)
    #expect(overdue.end?.time == confirmedEnd)

    let stale = try #require(AttendanceDialState(snapshot: snapshot, now: actualEnd, punchSyncFailed: true))
    #expect(stale.start?.status == .recorded)
    #expect(stale.end?.status == .unverified)

    snapshot.punches[.end] = actualEnd
    let complete = try #require(AttendanceDialState(snapshot: snapshot, now: actualEnd, punchSyncFailed: true))
    #expect(complete.end?.status == .recorded)
    #expect(complete.end?.time == actualEnd)
    #expect(complete.endTarget?.time == confirmedEnd)
    #expect(AttendanceDialState(snapshot: snapshot, now: actualEnd.addingTimeInterval(86400), punchSyncFailed: false) == nil)
}

@Test func adjustedEndKeepsSecondsAndFiltersOtherUsersAndDays() throws {
    let shift = try schedule("""
    {"ok":true,"result":{"schedules":[
        {"userId":"me","workDate":"2026-12-08","classId":42,"checkPoints":[
            {"checkType":"OnDuty","checkDateTime":"2026-12-08 09:00:00"},
            {"checkType":"OffDuty","checkDateTime":"2026-12-08 18:00:00",
             "changedCheckTime":"2026-12-08T10:16:02Z"}
        ]},
        {"userId":"else","checkType":"OffDuty","checkDateTime":"2026-12-08 19:00:00"},
        {"userId":"me","workDate":"2026-12-07","checkType":"OffDuty","checkDateTime":"20:00"}
    ]}}
    """)
    var snapshot = Snapshot(accountID: "corp:me", day: day)
    snapshot.schedule = shift
    snapshot.manualEnd = try time("18:30")
    #expect(snapshot.target?.source == .dingtalk)
    #expect(snapshot.target?.time == (try time("18:16:02")))
    #expect(snapshot.shift?.end == (try time("18:00")))
    #expect(snapshot.shift?.classID == "42")
    #expect(WorkClock.time(try #require(snapshot.target).time) == "18:16")
}

@Test func countdownShowsSecondsAndReachesZeroAtTheTarget() throws {
    let target = try time("18:16:02")
    #expect(WorkClock.countdown(until: target, from: try time("16:15:59")) == "02:00:03")
    #expect(WorkClock.countdown(until: target, from: target.addingTimeInterval(-0.2)) == "00:00:01")
    #expect(WorkClock.countdown(until: target, from: target) == "00:00:00")
    #expect(WorkClock.countdown(until: target, from: target.addingTimeInterval(1)) == "00:00:00")
}

@Test func emptyAndExplicitRestHaveDifferentMeanings() throws {
    #expect(try schedule("") == .pending)
    #expect(try schedule("[]") == .pending)
    #expect(try schedule("null") == .pending)
    #expect(try schedule(#"{"result":[{"userId":"me","isRest":true,"workDate":"2026-12-08"}]}"#) == .rest)
    #expect(try schedule(#"{"result":[{"userId":"me","isRest":"Y","workDate":"2026-12-08"}]}"#) == .rest)
    #expect(try schedule(#"{"result":[{"userId":"me","isRest":true,"workDate":"2026-12-07"}]}"#) == .pending)
    #expect(throws: DingTalkError.unexpectedResponse) {
        try schedule(#"{"result":{"success":false,"errCode":"AccessDenied"}}"#)
    }
}

@Test func classBreaksUseBeijingClockTimesAndRejectIncompletePairs() throws {
    let response = Data("""
    {"success":true,"result":{"shiftVO":{"id":42,"sections":[{"rests":[
      {"checkType":"OffDuty","checkTime":17400000},
      {"checkType":"OnDuty","checkTime":13800000}
    ]}]}}}
    """.utf8)
    let expected = DateInterval(start: try time("11:50"), end: try time("12:50"))
    #expect(try Response.breaks(response, classID: "42", day: day) == [expected])
    #expect(throws: DingTalkError.unexpectedResponse) {
        try Response.breaks(response, classID: "99", day: day)
    }
    let noBreak = Data(#"{"result":{"shiftVO":{"sections":[{"rests":[]}]}}}"#.utf8)
    #expect(try Response.breaks(noBreak, classID: "42", day: day).isEmpty)
    let partial = Data(#"{"result":{"shiftVO":{"sections":[{"rests":[{"checkType":"OnDuty","checkTime":13800000}]}]}}}"#.utf8)
    #expect(throws: DingTalkError.unexpectedResponse) {
        try Response.breaks(partial, classID: "42", day: day)
    }
}

@Test func crossDayAndMultipleShiftsDoNotCreateTargets() throws {
    #expect(try schedule("""
    [{"checkType":"OnDuty","checkDateTime":"2026-12-08 22:00:00"},
     {"checkType":"OffDuty","checkDateTime":"2026-12-09 06:00:00"}]
    """) == .pending)
    #expect(try schedule("""
    [{"checkType":"OnDuty","checkDateTime":"09:00"},
     {"checkType":"OffDuty","checkDateTime":"12:00"},
     {"checkType":"OnDuty","checkDateTime":"14:00"},
     {"checkType":"OffDuty","checkDateTime":"18:00"}]
    """) == .pending)
}

@Test func actualPunchesIgnorePlannedTimesAndUnrelatedRows() throws {
    let data = Data("""
    {"ok":true,"data":{"records":[
        {"userId":"me","workDate":1796659200000,"checkType":"OnDuty","userCheckTime":1796692562000,
         "timeResult":"Normal","recordId":123,"record":{"checkType":"OnDuty","userCheckTime":1796692562000}},
        {"userId":"me","workDate":"2026-12-08","checkType":"OffDuty","planCheckTime":"2026-12-08 18:16:02"},
        {"userId":"me","workDate":"2026-12-08","checkType":"OffDuty","userCheckTime":"18:01","timeResult":"NotSigned",
         "record":{"userId":"me","workDate":"2026-12-08","checkType":"OffDuty","userCheckTime":"18:01"}},
        {"userId":"me","workDate":"2026-12-08","checkType":"OffDuty","userCheckTime":"18:12","timeResult":"Absenteeism","recordId":0},
        {"userId":"else","workDate":"2026-12-08","checkType":"OffDuty","userCheckTime":"2026-12-08 18:20:00"}
    ]}}
    """.utf8)
    #expect(try Response.punches(data, userID: "me", day: day) == [.start: time("09:16:02")])
}

@Test func reminderTracksNewTargetAndKeepsOneReceiptPerPunch() throws {
    var snapshot = Snapshot(accountID: "corp:me", day: day)
    snapshot.schedule = try schedule("""
    {"OnDuty":{"check_date_time":"09:00"},"OffDuty":{"check_date_time":"18:00"}}
    """)
    #expect(snapshot.pollingInterval(at: try time("09:16")) == 300)
    #expect(snapshot.pollingInterval(at: try time("17:50")) == 120)
    #expect(snapshot.dueReminders(at: try time("08:54:59")).isEmpty)
    #expect(snapshot.dueReminders(at: try time("08:55")).isEmpty)
    snapshot.punches[.start] = try time("08:50")
    #expect(snapshot.dueReminders(at: try time("08:55")).isEmpty)

    #expect(snapshot.dueReminders(at: try time("18:00")).first?.reference == true)
    snapshot.manualEnd = try time("18:16:02")
    #expect(snapshot.dueReminders(at: try time("18:00")).isEmpty)
    #expect(snapshot.dueReminders(at: try time("18:16:02")).first?.reference == false)
    snapshot.sent.insert(.end)
    let restarted = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(snapshot))
    #expect(restarted.dueReminders(at: try time("18:16:02")).isEmpty)
    #expect(restarted.dueReminders(at: try time("18:16:02").addingTimeInterval(86400)).isEmpty)
    snapshot.sent.remove(.end)
    snapshot.punches[.end] = try time("18:15")
    #expect(snapshot.dueReminders(at: try time("18:16:02")).isEmpty)
}

@Test func macTimezoneDoesNotChangeAttendanceDate() throws {
    let instant = try #require(WorkClock.parseAbsolute("2026-12-07T16:01:00Z"))
    #expect(WorkClock.day(instant) == day)
    #expect(WorkClock.time(instant) == "00:01")
    #expect(WorkClock.date("24:00", on: day) == nil)
    #expect(WorkClock.date("18:60", on: day) == nil)
}

@Test func startOverlayTriggersOnlyWhenArmedAndIsImmediatelyDismissible() throws {
    var snapshot = Snapshot(accountID: "corp:me", day: day)
    snapshot.schedule = try schedule("""
    {"OnDuty":{"check_date_time":"09:00"},"OffDuty":{"check_date_time":"18:00"}}
    """)
    for hhmm in ["05:00", "07:59:59", "18:00:00"] {
        let instant = try time(hhmm)
        #expect(!snapshot.needsStartReminder(at: instant))
        #expect(snapshot.overlay(at: instant, startAlertActive: true) == nil)
    }
    for hhmm in ["08:00:00", "08:55", "09:00", "09:30", "10:30"] {
        let instant = try time(hhmm)
        #expect(snapshot.needsStartReminder(at: instant))
        #expect(snapshot.overlay(at: instant) == nil)
        #expect(snapshot.overlay(at: instant, startAlertActive: true) == .start(canDismiss: true))
    }

    // Legacy persisted start dismissal in JSON does not suppress event-driven startAlertActive
    let encodedData = try JSONEncoder().encode(snapshot)
    var jsonObject = try #require(JSONSerialization.jsonObject(with: encodedData) as? [String: Any])
    jsonObject["dismissedOverlays"] = ["OnDuty"]
    let legacyData = try JSONSerialization.data(withJSONObject: jsonObject)
    let decoded = try JSONDecoder().decode(Snapshot.self, from: legacyData)
    #expect(decoded.overlay(at: try time("09:15"), startAlertActive: true) == .start(canDismiss: true))

    var startPunched = snapshot
    startPunched.punches[.start] = try time("09:12")
    #expect(startPunched.overlay(at: try time("09:12:01"), startAlertActive: true) == nil)

    var endPunched = snapshot
    endPunched.punches[.end] = try time("18:00")
    #expect(endPunched.overlay(at: try time("18:00"), startAlertActive: true) == nil)

    var restDay = Snapshot(accountID: "corp:me", day: day)
    restDay.schedule = .rest
    #expect(restDay.overlay(at: try time("09:15"), startAlertActive: true) == nil)

    #expect(snapshot.overlay(at: try time("09:15").addingTimeInterval(86400), startAlertActive: true) == nil)
}

@Test func endCountdownFollowsConfirmedTimeAndStopsOnPunchOrDismissal() throws {
    var snapshot = Snapshot(accountID: "corp:me", day: day)
    snapshot.schedule = try schedule("""
    {"OnDuty":{"check_date_time":"09:00"},"OffDuty":{"check_date_time":"18:00"}}
    """)
    snapshot.punches[.start] = try time("09:00")
    #expect(snapshot.overlay(at: try time("17:59:50")) == nil)
    #expect(snapshot.overlay(at: try time("18:00")) == nil)
    snapshot.manualEnd = try time("18:16:02")

    let end = try #require(snapshot.target?.time)
    #expect(snapshot.overlay(at: end.addingTimeInterval(-11)) == nil)
    #expect(snapshot.overlay(at: end.addingTimeInterval(-10)) == .countdown(seconds: 10))
    let dismissedDuringCountdown = snapshot.dismissOverlay(at: end.addingTimeInterval(-10))
    #expect(!dismissedDuringCountdown)
    #expect(snapshot.overlay(at: end.addingTimeInterval(-0.2)) == .countdown(seconds: 1))
    #expect(snapshot.overlay(at: end) == .end)
    #expect(snapshot.overlay(at: end.addingTimeInterval(120)) == .end)

    var punched = snapshot
    punched.punches[.end] = end.addingTimeInterval(-5)
    #expect(punched.overlay(at: end.addingTimeInterval(-5)) == nil)
    #expect(punched.overlay(at: end) == nil)

    let dismissedAtEnd = snapshot.dismissOverlay(at: end)
    #expect(dismissedAtEnd)
    let restarted = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(snapshot))
    #expect(restarted.overlay(at: end.addingTimeInterval(120)) == nil)
}

@Test func endAlertTakesPriorityAndRecalculatesWhenTheTargetChanges() throws {
    var snapshot = Snapshot(accountID: "corp:me", day: day)
    let end = try time("18:00")
    #expect(snapshot.overlay(at: end) == nil)
    snapshot.schedule = .rest
    #expect(snapshot.overlay(at: end) == nil)
    snapshot.schedule = try schedule("""
    {"OnDuty":{"check_date_time":"09:00"},"OffDuty":{"check_date_time":"18:00"}}
    """)
    snapshot.manualEnd = end
    #expect(snapshot.overlay(at: end.addingTimeInterval(-11), startAlertActive: true) == .start(canDismiss: true))
    #expect(snapshot.overlay(at: end.addingTimeInterval(-10), startAlertActive: true) == .countdown(seconds: 10))
    snapshot.manualEnd = end.addingTimeInterval(60)
    #expect(snapshot.overlay(at: end, startAlertActive: true) == .start(canDismiss: true))
    #expect(snapshot.overlay(at: end.addingTimeInterval(50), startAlertActive: true) == .countdown(seconds: 10))
    let dismissedAtNewTarget = snapshot.dismissOverlay(at: end.addingTimeInterval(60))
    #expect(dismissedAtNewTarget)
    #expect(snapshot.overlay(at: end.addingTimeInterval(61), startAlertActive: false) == nil)
}

@Test func startCheckStateArmsOnVerifiedEmptyPunchesAndRetriesTransientFailures() throws {
    var check = StartCheckState()
    var snapshot = try workday()
    let t0 = try time("08:30")

    // Initial startup/unlock check requested
    check.requestCheck()
    #expect(check.isCheckPending)
    #expect(!check.isAlertActive)

    // Transient offline error schedules 2 quick retries (+8s each)
    check.markSyncStarted()
    check.handleSyncResult(snapshot: snapshot, now: t0, scheduleError: .offline, punchError: .offline, punchesOnly: false)
    #expect(check.isCheckPending)
    #expect(!check.isAlertActive)
    #expect(check.remainingQuickRetries == 1)
    #expect(!check.needsQuickRetry(at: t0.addingTimeInterval(7)))
    #expect(check.needsQuickRetry(at: t0.addingTimeInterval(8)))

    let t1 = t0.addingTimeInterval(8)
    check.markSyncStarted()
    check.handleSyncResult(snapshot: snapshot, now: t1, scheduleError: nil, punchError: .timeout, punchesOnly: false)
    #expect(check.isCheckPending)
    #expect(!check.isAlertActive)
    #expect(check.remainingQuickRetries == 0)
    #expect(check.needsQuickRetry(at: t1.addingTimeInterval(8)))

    // Third attempt succeeds -> alert becomes active
    let t2 = t1.addingTimeInterval(8)
    check.markSyncStarted()
    snapshot.punchesCheckedAt = t2
    check.handleSyncResult(snapshot: snapshot, now: t2, scheduleError: nil, punchError: nil, punchesOnly: false)
    #expect(!check.isCheckPending)
    #expect(check.isAlertActive)

    // Subsequent punchesOnly poll with a start punch auto-clears the alert
    var punched = snapshot
    punched.punches[.start] = try time("08:40")
    check.handleSyncResult(snapshot: punched, now: try time("08:40:15"), scheduleError: nil, punchError: nil, punchesOnly: true)
    #expect(!check.isAlertActive)

    // Dismissing clears alert and periodic sync does not re-trigger; next unlock re-triggers
    check.requestCheck()
    check.markSyncStarted()
    check.handleSyncResult(snapshot: snapshot, now: t2, scheduleError: nil, punchError: nil, punchesOnly: false)
    #expect(check.isAlertActive)
    check.dismissAlert()
    #expect(!check.isAlertActive)
    check.handleSyncResult(snapshot: snapshot, now: try time("09:05"), scheduleError: nil, punchError: nil, punchesOnly: false)
    #expect(!check.isAlertActive)

    check.requestCheck()
    check.markSyncStarted()
    check.handleSyncResult(snapshot: snapshot, now: try time("09:10"), scheduleError: nil, punchError: nil, punchesOnly: false)
    #expect(check.isAlertActive)

    // Lock/sleep clearAlert preserves handledWindowLeadMinutes while reset clears all
    check.clearAlert()
    #expect(!check.isAlertActive)
    check.requestCheck()
    check.markSyncStarted()
    check.handleSyncResult(snapshot: snapshot, now: t0, scheduleError: .authentication, punchError: nil, punchesOnly: false)
    #expect(check.remainingQuickRetries == 0)
    #expect(!check.needsQuickRetry(at: t0.addingTimeInterval(100)))
}

@Test func customStartLeadTimeAndStayAwakeWindowEntryFallback() throws {
    var snapshot = try workday()
    snapshot.punchesCheckedAt = try time("05:00")

    // Lead time clamping & boundary checks
    #expect(Snapshot.clampedStartReminderLeadMinutes(-10) == 0)
    #expect(Snapshot.clampedStartReminderLeadMinutes(9999) == Snapshot.maxStartReminderLeadMinutes)
    #expect(!snapshot.needsStartReminder(at: try time("08:59:59"), leadMinutes: 0))
    #expect(snapshot.needsStartReminder(at: try time("09:00:00"), leadMinutes: 0))
    #expect(!snapshot.needsStartReminder(at: try time("08:29:59"), leadMinutes: 30))
    #expect(snapshot.needsStartReminder(at: try time("08:30:00"), leadMinutes: 30))
    #expect(!snapshot.needsStartReminder(at: try time("06:59:59"), leadMinutes: 120))
    #expect(snapshot.needsStartReminder(at: try time("07:00:00"), leadMinutes: 120))

    // Boot at 05:00 (outside 60m window) -> no alert, window not marked handled
    var check = StartCheckState()
    check.requestCheck()
    check.markSyncStarted()
    check.handleSyncResult(
        snapshot: snapshot,
        now: try time("05:00"),
        leadMinutes: 60,
        scheduleError: nil,
        punchError: nil,
        punchesOnly: false
    )
    #expect(!check.isAlertActive)
    #expect(check.handledWindowLeadMinutes == nil)

    // Still outside window at 07:59:59
    #expect(!check.shouldRequestWindowEntryCheck(snapshot: snapshot, now: try time("07:59:59"), leadMinutes: 60))

    // Entering 08:00 while awake triggers one-time window-entry check
    #expect(check.shouldRequestWindowEntryCheck(snapshot: snapshot, now: try time("08:00:00"), leadMinutes: 60))
    check.requestWindowEntryCheck(leadMinutes: 60)
    check.markSyncStarted()
    check.handleSyncResult(
        snapshot: snapshot,
        now: try time("08:00:00"),
        leadMinutes: 60,
        scheduleError: nil,
        punchError: nil,
        punchesOnly: false
    )
    #expect(check.isAlertActive)
    #expect(check.handledWindowLeadMinutes == 60)

    // Manual dismissal suppresses window-entry fallback for 60m, while unlock re-triggers
    check.dismissAlert(leadMinutes: 60)
    #expect(!check.isAlertActive)
    #expect(!check.shouldRequestWindowEntryCheck(snapshot: snapshot, now: try time("08:05:00"), leadMinutes: 60))

    // Changing leadMinutes from 60 -> 30 at 08:15 clears handledWindowLeadMinutes and waits for 08:30
    check.requestCheck()
    check.markSyncStarted()
    check.handleSyncResult(
        snapshot: snapshot,
        now: try time("08:15:00"),
        leadMinutes: 60,
        scheduleError: nil,
        punchError: nil,
        punchesOnly: false
    )
    #expect(check.isAlertActive)
    check.handleLeadMinutesChanged(snapshot: snapshot, now: try time("08:15:00"), leadMinutes: 30)
    #expect(!check.isAlertActive)
    #expect(check.handledWindowLeadMinutes == nil)
    #expect(!check.shouldRequestWindowEntryCheck(snapshot: snapshot, now: try time("08:29:59"), leadMinutes: 30))
    #expect(check.shouldRequestWindowEntryCheck(snapshot: snapshot, now: try time("08:30:00"), leadMinutes: 30))
}

@Test(arguments: [
    ("Network is down", DingTalkError.offline),
    ("No route to host", .offline),
    ("connectex: A socket operation was attempted to an unreachable network", .offline),
    ("Connection timed out", .timeout),
    ("网络连接失败", .offline),
])
func networkErrorsEnableOfflineRecovery(_ message: String, expected: DingTalkError) {
    #expect(throws: expected) {
        try DingTalk.commandOutput(["attendance", "schedule", "get"], success: false,
                                   stdout: Data(), stderr: Data(message.utf8))
    }
}

@Test func cliPinsExactAccountAndSurfacesSyncFailures() async throws {
    let fileManager = FileManager.default
    let directory = fileManager.temporaryDirectory.appending(path: UUID().uuidString)
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? fileManager.removeItem(at: directory) }
    let executable = directory.appending(path: "dws")
    let script = """
    #!/bin/sh
    case "$*" in
      'profile list --format json')
        printf '%s' '{"profiles":[{"profile":"corp:me","corpName":"Company","userName":"Tester"}]}' ;;
      '--profile corp:me attendance schedule get --users me --start 2026-12-08 --end 2026-12-08 --format json')
        printf '%s' '{"result":[{"isRest":true,"workDate":"2026-12-08","userId":"me"}]}' ;;
      '--profile corp:me attendance +check-result --users me --start 2026-12-08 --end 2026-12-08 --format json')
        printf '%s' 'dial tcp: no such host' >&2
        exit 1 ;;
      '--profile corp:me attendance class get --class-id 42 --format json')
        printf '%s' '{"result":{"shiftVO":{"id":42,"sections":[{"rests":[]}]}}}' ;;
      '--profile corp:me attendance schedule get --users me --start 2026-12-09 --end 2026-12-09 --format json')
        printf '%s' '{"error":{"code":"UNKNOWN"}}' ;;
      '--profile corp:me auth status --format json')
        printf '%s' '{"authenticated":false}' ;;
      *) exit 2 ;;
    esac
    """
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let cli = DingTalk(executable: executable)
    let account = try #require(try await cli.accounts().first)
    #expect(account.id == "corp:me")
    #expect(try await cli.schedule(for: account, day: day) == .rest)
    #expect(try await cli.breaks(for: account, classID: "42", day: day).isEmpty)
    await #expect(throws: DingTalkError.offline) { try await cli.punches(for: account, day: day) }
    await #expect(throws: DingTalkError.authentication) { try await cli.schedule(for: account, day: "2026-12-09") }
}

private func workday(adjustedEnd: String? = nil) throws -> Snapshot {
    var snapshot = Snapshot(accountID: "corp:me", day: day)
    snapshot.schedule = .work(Shift(
        start: try time("09:00"), end: try time("18:00"),
        adjustedEnd: try adjustedEnd.map(time), classID: "42"
    ))
    return snapshot
}

@Test(arguments: [
    ("08:45:00", AttendanceTimer.beforeStart(seconds: 900)),
    ("08:59:59", .beforeStart(seconds: 1)),
    ("09:00:00", .startDue),
    ("09:00:01", .flexibleStart(seconds: 1)),
    ("09:30:00", .flexibleStart(seconds: 1800)),
    ("09:30:01", .pastFlexibleStart(seconds: 1801)),
])
func morningTimerUsesSecondBoundaries(value: String, expected: AttendanceTimer) throws {
    let snapshot = try workday()
    #expect(try AttendanceTimer(snapshot: snapshot, now: time(value)) == expected)
}

@Test(arguments: ["08:50", "09:00", "09:12", "09:32"])
func actualStartPunchSwitchesToEndCountdown(value: String) throws {
    var snapshot = try workday()
    let actual = try time(value)
    snapshot.punches[.start] = actual
    #expect(try AttendanceTimer(snapshot: snapshot, now: time("10:00"))
        == .beforeEnd(seconds: 28_800, source: .reference))
    #expect(snapshot.punches[.start] == actual)
}

@Test func referencePausesAndLateConfirmationRecalculatesOvertime() throws {
    var snapshot = try workday()
    let lateSync = try time("18:20")
    snapshot.punches[.start] = try time("09:12")
    #expect(try AttendanceTimer(snapshot: snapshot, now: time("17:59:59"))
        == .beforeEnd(seconds: 1, source: .reference))
    #expect(try AttendanceTimer(snapshot: snapshot, now: time("18:00")) == .needsEndConfirmation)
    #expect(AttendanceTimer(snapshot: snapshot, now: lateSync) == .needsEndConfirmation)
    snapshot.manualEnd = try time("18:12")
    #expect(AttendanceTimer(snapshot: snapshot, now: lateSync) == .overtime(seconds: 480))
    snapshot.schedule = try workday(adjustedEnd: "18:21").schedule
    #expect(AttendanceTimer(snapshot: snapshot, now: lateSync) == .beforeEnd(seconds: 60, source: .dingtalk))
}

@Test func confirmedEndTakesPriorityOverMissingStartPunch() throws {
    var snapshot = try workday(adjustedEnd: "18:12")
    #expect(try AttendanceTimer(snapshot: snapshot, now: time("18:12")) == .endDue)
    #expect(try AttendanceTimer(snapshot: snapshot, now: time("18:12").addingTimeInterval(0.75)) == .endDue)
    #expect(try AttendanceTimer(snapshot: snapshot, now: time("18:12:01")) == .overtime(seconds: 1))
    let actual = try time("18:24")
    snapshot.punches[.end] = actual
    #expect(try AttendanceTimer(snapshot: snapshot, now: time("18:30")) == .completed(punch: actual, overtime: 720))
}

@Test(arguments: [("18:11", 0), ("18:12", 0), ("18:12:02", 2), ("18:24", 720)])
func completionUsesActualPunchAndCanBeCalculatedLater(value: String, overtime: Int) throws {
    var snapshot = try workday()
    let actual = try time(value)
    let now = try time("18:30")
    snapshot.punches[.end] = actual
    #expect(AttendanceTimer(snapshot: snapshot, now: now) == .completed(punch: actual, overtime: nil))
    #expect(snapshot.pollingInterval(at: now) == 300)
    snapshot.manualEnd = try time("18:12")
    #expect(AttendanceTimer(snapshot: snapshot, now: now) == .completed(punch: actual, overtime: overtime))
    #expect(snapshot.pollingInterval(at: now) == nil)
    snapshot.schedule = .pending
    #expect(AttendanceTimer(snapshot: snapshot, now: now) == .completed(punch: actual, overtime: nil))
}

@Test func timersRespectRestPendingAndTheAttendanceDay() throws {
    let now = try time("18:30")
    var snapshot = Snapshot(accountID: "corp:me", day: day)
    #expect(AttendanceTimer(snapshot: nil, now: now) == .disconnected)
    #expect(AttendanceTimer(snapshot: snapshot, now: now) == .pending)
    snapshot.schedule = .rest
    #expect(AttendanceTimer(snapshot: snapshot, now: now) == .rest)

    snapshot = try workday(adjustedEnd: "18:12")
    snapshot.punches[.end] = try time("18:24")
    let tomorrow = now.addingTimeInterval(86_400)
    #expect(AttendanceTimer(snapshot: snapshot, now: tomorrow) == .pending)
}

@Test func dialTracksNowAndShiftProgress() throws {
    var snapshot = try workday()
    let before = try time("08:30")
    let beforeDial = try #require(AttendanceDialState(snapshot: snapshot, now: before, punchSyncFailed: false))
    #expect(beforeDial.now == before)
    #expect(beforeDial.shiftProgress == 0)

    let midday = try time("13:30")
    let middayDial = try #require(AttendanceDialState(snapshot: snapshot, now: midday, punchSyncFailed: false))
    #expect(middayDial.now == midday)
    #expect(middayDial.shiftProgress == 0.5)

    // Flexible extension widens the denominator when endTarget > shift.end.
    snapshot.manualEnd = try time("19:00") // 10 hours total (09:00 -> 19:00)
    let extendedTime = try time("14:00") // 5 hours elapsed
    let extendedDial = try #require(AttendanceDialState(snapshot: snapshot, now: extendedTime, punchSyncFailed: false))
    #expect(extendedDial.shiftProgress == 0.5)

    let after = try time("20:00")
    let afterDial = try #require(AttendanceDialState(snapshot: snapshot, now: after, punchSyncFailed: false))
    #expect(afterDial.shiftProgress == 1)

    var punchesOnly = Snapshot(accountID: "corp:me", day: day)
    let punchAt = try time("09:15")
    punchesOnly.punches[.start] = punchAt
    let noShiftDial = try #require(AttendanceDialState(snapshot: punchesOnly, now: punchAt, punchSyncFailed: false))
    #expect(noShiftDial.now == punchAt)
    #expect(noShiftDial.shiftProgress == nil)
}

@Test func syncHealthTracksIndependentFailuresAndRecovery() {
    var health = SyncHealth()
    #expect(!health.scheduleVerified && !health.punchesVerified)
    for delay in [30, 60, 120, 240, 300, 300] {
        health.record(schedule: .rest, scheduleError: .offline, punchError: nil, punchesOnly: false)
        #expect(health.retryDelay == Double(delay))
        #expect(!health.scheduleVerified && health.punchesVerified)
    }
    health.record(schedule: .rest, scheduleError: .offline, punchError: nil, punchesOnly: true)
    #expect(!health.scheduleVerified)
    health.record(schedule: .rest, scheduleError: nil, punchError: nil, punchesOnly: false)
    #expect(health.scheduleVerified && health.punchesVerified)
    #expect(health.retryDelay == nil)
    health.record(schedule: .rest, scheduleError: nil, punchError: .timeout, punchesOnly: true)
    #expect(health.scheduleVerified && !health.punchesVerified)
    #expect(health.retryDelay == 30)
}

@Test func incompleteShiftIsDifferentFromRestAndAccessFailure() {
    var health = SyncHealth()
    health.record(schedule: .pending, scheduleError: nil, punchError: .denied, punchesOnly: false)
    #expect(!health.scheduleVerified && !health.punchesVerified)
    #expect(health.retryDelay == nil)
    #expect(DingTalkError.denied.recoveryMessage.contains("管理员"))
    #expect(DingTalkError.authentication.recoveryMessage.contains("重新登录"))
}

@Test(arguments: [DingTalkError.offline, .timeout])
func cachedShiftRemindsOfflineAndReconcilesOnRecovery(_ error: DingTalkError) throws {
    var snapshot = try workday()
    let morning = try time("08:00")
    snapshot.scheduleCheckedAt = morning.addingTimeInterval(-86_400)
    var check = StartCheckState()
    check.requestCheck()
    check.handleSyncResult(snapshot: snapshot, now: morning.addingTimeInterval(-1),
                           scheduleError: error, punchError: error, punchesOnly: false)
    #expect(!check.isAlertActive)
    #expect(check.shouldRequestWindowEntryCheck(snapshot: snapshot, now: morning))
    check.requestWindowEntryCheck()
    check.handleSyncResult(snapshot: snapshot, now: morning, scheduleError: error,
                           punchError: error, punchesOnly: false)
    #expect(check.isAlertActive)
    #expect(snapshot.punchesCheckedAt == nil)
    #expect(snapshot.overlay(at: morning, startAlertActive: check.isAlertActive) == .start(canDismiss: true))

    check.dismissAlert()
    check.handleSyncResult(snapshot: snapshot, now: morning, scheduleError: error,
                           punchError: error, punchesOnly: false)
    #expect(!check.isAlertActive)
    #expect(!check.shouldRequestWindowEntryCheck(snapshot: snapshot, now: morning))
    check.requestCheck()
    check.handleSyncResult(snapshot: snapshot, now: morning, scheduleError: nil,
                           punchError: error, punchesOnly: false)
    #expect(check.isAlertActive)
    snapshot.punchesCheckedAt = morning
    snapshot.punches[.start] = morning
    check.handleSyncResult(snapshot: snapshot, now: morning, scheduleError: nil,
                           punchError: nil, punchesOnly: true)
    #expect(!check.isAlertActive)
    check.requestCheck()
    check.handleSyncResult(snapshot: snapshot, now: morning, scheduleError: error,
                           punchError: error, punchesOnly: false)
    #expect(!check.isAlertActive)
}

@Test func offlineReminderRequiresADatedWorkShiftAndNetworkErrorsOnly() throws {
    var snapshot = try workday()
    let morning = try time("08:30")
    snapshot.scheduleCheckedAt = morning
    func alerts(_ value: Snapshot, _ error: DingTalkError?, now: Date) -> Bool {
        var check = StartCheckState()
        check.requestCheck()
        check.handleSyncResult(snapshot: value, now: now, scheduleError: .offline,
                               punchError: error, punchesOnly: false)
        return check.isAlertActive
    }
    for error in [DingTalkError.authentication, .denied, .missingCLI, .commandFailed, .unexpectedResponse] {
        #expect(!alerts(snapshot, error, now: morning))
    }
    #expect(!alerts(snapshot, .offline, now: morning.addingTimeInterval(86_400)))
    snapshot.punchesCheckedAt = morning
    #expect(alerts(snapshot, nil, now: morning))
    snapshot.schedule = .rest
    #expect(!alerts(snapshot, .offline, now: morning))
    snapshot.schedule = .pending
    #expect(!alerts(snapshot, .offline, now: morning))
}

@Test func recoveryRequiresCurrentScheduleAndPreservesDismissal() throws {
    var snapshot = try workday(adjustedEnd: "18:00")
    let morning = try time("08:30")
    snapshot.punchesCheckedAt = morning
    var check = StartCheckState()
    check.requestCheck()
    check.handleSyncResult(snapshot: snapshot, now: morning, scheduleError: .offline,
                           punchError: nil, punchesOnly: false)
    #expect(!check.isAlertActive && check.isCheckPending)
    check.handleSyncResult(snapshot: snapshot, now: morning, scheduleError: nil,
                           punchError: nil, punchesOnly: false)
    #expect(check.isAlertActive)

    snapshot.punches[.start] = try time("09:10")
    let oldEnd = try time("18:00")
    #expect(snapshot.overlay(at: oldEnd) == .end)
    snapshot.schedule = try workday(adjustedEnd: "18:10").schedule
    #expect(snapshot.overlay(at: oldEnd) == nil)
    let newEnd = try time("18:10")
    let dismissed = snapshot.dismissOverlay(at: newEnd)
    #expect(dismissed)
    snapshot.schedule = try workday(adjustedEnd: "18:10").schedule
    #expect(snapshot.overlay(at: newEnd) == nil)
    snapshot.sent.insert(.end)
    #expect(snapshot.dueReminders(at: newEnd).isEmpty)
}

@Test func manualTimeNormalizerHandlesRelaxedAndInvalidInputs() {
    #expect(WorkClock.normalizeManualTime("18:30") == "18:30")
    #expect(WorkClock.normalizeManualTime("18：30") == "18:30")
    #expect(WorkClock.normalizeManualTime("１８：３０") == "18:30")
    #expect(WorkClock.normalizeManualTime("18.30") == "18:30")
    #expect(WorkClock.normalizeManualTime("1830") == "18:30")
    #expect(WorkClock.normalizeManualTime("9:30") == "09:30")
    #expect(WorkClock.normalizeManualTime("930") == "09:30")
    #expect(WorkClock.normalizeManualTime("18 30") == "18:30")

    for invalid in ["24:00", "18:60", "18:5", "18", "18:30:00", "abc"] {
        #expect(WorkClock.normalizeManualTime(invalid) == nil)
    }
}

@Test func suggestedManualEndTracksFlexibleStartWithinWindow() throws {
    var early = try workday(adjustedEnd: nil)
    early.punches[.start] = try time("08:55:00")
    #expect(early.suggestedManualEnd == nil)

    var flexible = try workday(adjustedEnd: nil)
    flexible.punches[.start] = try time("09:12:35")
    let suggested = try #require(flexible.suggestedManualEnd)
    #expect(suggested == (try time("18:12:35")))
    #expect(WorkClock.time(suggested) == "18:12")

    var pastFlexible = try workday(adjustedEnd: nil)
    pastFlexible.punches[.start] = try time("09:35:00")
    #expect(pastFlexible.suggestedManualEnd == nil)

    var dingtalkAdjusted = try workday(adjustedEnd: "18:15:00")
    dingtalkAdjusted.punches[.start] = try time("09:12:35")
    #expect(dingtalkAdjusted.suggestedManualEnd == nil)
}

@Test func statisticsFormattingCoversDurationsClocksAndDates() throws {
    #expect(StatisticsFormat.durationSegments(nil) == nil)
    #expect(StatisticsFormat.durationSegments(0) == [StatisticsFormat.DurationSegment(value: "0", unit: "分钟")])
    #expect(StatisticsFormat.durationSegments(30) == [StatisticsFormat.DurationSegment(value: "<1", unit: "分钟")])
    #expect(StatisticsFormat.durationSegments(1200) == [StatisticsFormat.DurationSegment(value: "20", unit: "分钟")])
    #expect(StatisticsFormat.durationSegments(3600) == [StatisticsFormat.DurationSegment(value: "1", unit: "小时")])
    #expect(StatisticsFormat.durationSegments(28800) == [StatisticsFormat.DurationSegment(value: "8", unit: "小时")])
    #expect(StatisticsFormat.durationSegments(30300) == [
        StatisticsFormat.DurationSegment(value: "8", unit: "小时"),
        StatisticsFormat.DurationSegment(value: "25", unit: "分"),
    ])
    #expect(StatisticsFormat.durationSegments(36300) == [
        StatisticsFormat.DurationSegment(value: "10", unit: "小时"),
        StatisticsFormat.DurationSegment(value: "5", unit: "分"),
    ])
    #expect(StatisticsFormat.durationSegments(604800) == [StatisticsFormat.DurationSegment(value: "168", unit: "小时")])

    #expect(StatisticsFormat.inlineDuration(nil) == "—")
    #expect(StatisticsFormat.inlineDuration(0) == "0分钟")
    #expect(StatisticsFormat.inlineDuration(30) == "<1分钟")
    #expect(StatisticsFormat.inlineDuration(1200) == "20分钟")
    #expect(StatisticsFormat.inlineDuration(3600) == "1小时")
    #expect(StatisticsFormat.inlineDuration(28800) == "8小时")
    #expect(StatisticsFormat.inlineDuration(30300) == "8小时25分")
    #expect(StatisticsFormat.inlineDuration(36300) == "10小时5分")
    #expect(StatisticsFormat.inlineDuration(604800) == "168小时")

    #expect(StatisticsFormat.compactDuration(nil) == "—")
    #expect(StatisticsFormat.compactDuration(0) == "0m")
    #expect(StatisticsFormat.compactDuration(30) == "<1m")
    #expect(StatisticsFormat.compactDuration(1200) == "20m")
    #expect(StatisticsFormat.compactDuration(3600) == "1h")
    #expect(StatisticsFormat.compactDuration(28800) == "8h")
    #expect(StatisticsFormat.compactDuration(30300) == "8h25m")
    #expect(StatisticsFormat.compactDuration(36300) == "10h5m")
    #expect(StatisticsFormat.compactDuration(604800) == "168h")

    #expect(StatisticsFormat.clockTimeParts(nil) == nil)
    let onZero = try #require(StatisticsFormat.clockTimeParts(try time("09:00:00")))
    #expect(onZero.hm == "09:00")
    #expect(onZero.seconds == nil)
    let withSec = try #require(StatisticsFormat.clockTimeParts(try time("09:02:17")))
    #expect(withSec.hm == "09:02")
    #expect(withSec.seconds == ":17")

    let wednesday2026 = try #require(WorkClock.date("00:00", on: "2026-12-16"))
    let wednesday2025 = try #require(WorkClock.date("00:00", on: "2025-12-17"))
    #expect(StatisticsFormat.monthTitle(for: wednesday2026) == "2026年12月")
    #expect(StatisticsFormat.detailDateTitle(for: wednesday2026, relativeTo: wednesday2026) == "12月16日 周三")
    #expect(StatisticsFormat.detailDateTitle(for: wednesday2025, relativeTo: wednesday2026) == "2025年12月17日 周三")
    #expect(StatisticsFormat.anomalyDateLabel(for: "2026-12-04") == "12月04日")
    #expect(StatisticsFormat.weekdayShort(for: "2026-12-04") == "周五")
}

@Test func sqliteRetainsHistoricalAttendanceAndKeepsAccountsSeparate() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "records.sqlite3")
    let db = RecordsDatabase(url: url)
    let early = try workday()
    var other = Snapshot(accountID: "other:me", day: day)
    other.schedule = .rest
    try db.save([early, other], importing: true)
    var complete = early
    complete.punches = [.start: try time("09:40"), .end: try time("20:00")]
    complete.statisticsFlags = ["迟到"]
    complete.statisticsPlannedEnd = try time("18:30")
    complete.breakPeriods = [DateInterval(start: try time("12:00"), end: try time("13:00"))]
    try db.save([complete, Snapshot(accountID: early.accountID, day: "2027-06-01")])
    try db.save([early], importing: true)

    let reopened = RecordsDatabase(url: url)
    let rows = try reopened.snapshots(accountID: early.accountID, from: day, through: day)
    #expect(rows == [complete])
    #expect(try reopened.snapshots(accountID: other.accountID, from: day, through: day) == [other])
    let row = StatisticsDay.fromHistory(try #require(rows.first), today: "2027-06-01", cached: true)
    #expect(row.issues == ["迟到"] && row.overtime == 5400 && row.breakDeducted == 3600)
    #expect(try Data(contentsOf: url).starts(with: Data("SQLite format 3".utf8)))
}

@Test func sqlitePartialShiftRequiresAnAfterDayCheckBeforeReportingMissingPunches() throws {
    var snapshot = try workday()
    snapshot.punches = [.start: try time("09:00")]
    snapshot.statisticsFlags = []
    snapshot.punchesCheckedAt = try time("12:00")
    let tomorrow = "2026-12-09"
    #expect(StatisticsDay.fromHistory(snapshot, today: tomorrow, cached: true).status == "待确认")
    snapshot.punchesCheckedAt = WorkClock.date("08:00", on: tomorrow)
    #expect(StatisticsDay.fromHistory(snapshot, today: tomorrow, cached: true).issues == ["缺下班卡"])
}

@Test func statisticsMonthRespectsWeekStartDay() throws {
    // 2026-12-01 is Tuesday.
    let anchor = try #require(WorkClock.date("00:00", on: "2026-12-15"))
    let mondayMonth = StatisticsMonth(containing: anchor, weekStartDay: .monday)
    let sundayMonth = StatisticsMonth(containing: anchor, weekStartDay: .sunday)

    #expect(mondayMonth.offset == 1)
    #expect(WorkClock.day(try #require(mondayMonth.gridDates.first)) == "2026-11-30")
    #expect(sundayMonth.offset == 2)
    #expect(WorkClock.day(try #require(sundayMonth.gridDates.first)) == "2026-11-29")

    let mondayWeeks = mondayMonth.weeks(through: anchor)
    let sundayWeeks = sundayMonth.weeks(through: anchor)
    #expect(mondayWeeks.first?.first == "2026-11-30")
    #expect(mondayWeeks.first?.last == "2026-12-06")
    #expect(sundayWeeks.first?.first == "2026-11-29")
    #expect(sundayWeeks.first?.last == "2026-12-05")

    #expect(WeekStartDay.monday.weekdayHeaders == ["一", "二", "三", "四", "五", "六", "日"])
    #expect(WeekStartDay.sunday.weekdayHeaders == ["日", "一", "二", "三", "四", "五", "六"])
    #expect(WeekStartDay.monday.isWeekendColumn(5) && WeekStartDay.monday.isWeekendColumn(6))
    #expect(!WeekStartDay.monday.isWeekendColumn(0))
    #expect(WeekStartDay.sunday.isWeekendColumn(0) && WeekStartDay.sunday.isWeekendColumn(6))
    #expect(!WeekStartDay.sunday.isWeekendColumn(5))
}

@Test func clearingCachesProtectsTodayUpcomingSchedulesOtherAccountsAndSubmissionLedger() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = RecordsDatabase(url: dir.appending(path: "records.sqlite3"))

    let today = "2026-12-08"
    let pastDay = "2026-12-07"
    let futureDay = "2026-12-09"
    let account = "org:me"
    let otherAccount = "org2:me"

    var todaySnap = Snapshot(accountID: account, day: today)
    todaySnap.manualEnd = try time("19:30")
    let pastSnap = Snapshot(accountID: account, day: pastDay)
    let futureSnap = Snapshot(accountID: account, day: futureDay)
    let otherPastSnap = Snapshot(accountID: otherAccount, day: pastDay)
    try db.save([pastSnap, todaySnap, futureSnap, otherPastSnap])

    let rule = OvertimeRule(source: .enterprise, workDay: .fallback, restDay: .fallback, holiday: .fallback)
    let template = OvertimeTemplate(processCode: "PROC-1", name: "加班单", source: .oaSearch, submitUrl: nil)
    try db.saveOvertimePreview(accountID: account, rule: rule, template: template)
    try db.saveOvertimePreview(accountID: otherAccount, rule: rule, template: template)

    let record = AppliedOvertimeRecord(
        start: try time("18:30"), end: try time("20:00"), instanceID: "INST-1", status: "RUNNING"
    )
    try db.recordApplications(accountID: account, processCode: "PROC-1", records: [record], inactiveIDs: [])
    try db.recordApplications(accountID: otherAccount, processCode: "PROC-1", records: [record], inactiveIDs: [])

    // Reserve a pending submission in the anti-duplicate ledger.
    let submission = RecordsDatabase.Submission(
        accountID: account, processCode: "PROC-1",
        start: try time("20:30"), end: try time("21:30"),
        initiated: try time("20:30"), instanceID: nil
    )
    try db.saveSubmissions([submission], replacing: nil)

    let beforeSummary = try db.cacheSummary(accountID: account, beforeDay: today)
    #expect(beforeSummary == RecordsDatabase.CacheSummary(statisticsDays: 1, overtimeRecords: 1, hasOvertimePreview: true))

    // Clear statistics cache: only past day for `account` is removed; today, future, and other account remain.
    let removedStats = try db.clearStatisticsCache(accountID: account, beforeDay: today)
    #expect(removedStats == 1)
    #expect(try db.snapshots(accountID: account, from: pastDay, through: futureDay).map(\.day) == [today, futureDay])
    #expect(try db.snapshots(accountID: account, from: today, through: today).first?.manualEnd == todaySnap.manualEnd)
    #expect(try db.snapshots(accountID: otherAccount, from: pastDay, through: pastDay).count == 1)

    // Clear overtime cache: removes applications & preview for `account`, preserves ledger & other account.
    let removedOvertime = try db.clearOvertimeCache(accountID: account)
    #expect(removedOvertime == 2)
    let afterSummary = try db.cacheSummary(accountID: account, beforeDay: today)
    #expect(afterSummary == RecordsDatabase.CacheSummary(statisticsDays: 0, overtimeRecords: 0, hasOvertimePreview: false))
    let preservedLedger = try #require(try db.submissions())
    #expect(preservedLedger.rows.count == 1)
    #expect(preservedLedger.rows.first?.accountID == account)
    let otherSummary = try db.cacheSummary(accountID: otherAccount, beforeDay: today)
    #expect(otherSummary == RecordsDatabase.CacheSummary(statisticsDays: 1, overtimeRecords: 1, hasOvertimePreview: true))
}
