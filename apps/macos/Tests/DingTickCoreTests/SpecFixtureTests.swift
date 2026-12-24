import Foundation
import Testing
@testable import DingTickCore

private struct TimerFixturesFile: Decodable {
    struct DefaultShift: Decodable {
        let start: String
        let end: String
        let classId: String?
    }

    struct SnapshotInput: Decodable {
        let accountId: String
        let day: String
        let schedule: String
        let adjustedEnd: String?
        let manualEnd: String?
        let startPunch: String?
        let endPunch: String?
    }

    struct ExpectedTimer: Decodable {
        let kind: String
        let seconds: Int?
        let source: String?
        let punch: String?
        let overtime: Int?
    }

    struct TimerCase: Decodable {
        let name: String
        let snapshot: SnapshotInput?
        let now: String
        let expected: ExpectedTimer
    }

    let day: String
    let defaultShift: DefaultShift
    let cases: [TimerCase]
}

private var specFixturesRoot: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "spec/fixtures")
}

private func loadFixture(_ relativePath: String) throws -> Data {
    try Data(contentsOf: specFixturesRoot.appending(path: relativePath))
}

private func requireDate(_ value: String, on day: String) throws -> Date {
    let parsed: Date? = WorkClock.date(value, on: day)
    return try #require(parsed)
}

private func makeTimer(from expected: TimerFixturesFile.ExpectedTimer, day: String) throws -> AttendanceTimer {
    switch expected.kind {
    case "disconnected":
        return .disconnected
    case "pending":
        return .pending
    case "rest":
        return .rest
    case "beforeStart":
        return .beforeStart(seconds: try #require(expected.seconds))
    case "startDue":
        return .startDue
    case "flexibleStart":
        return .flexibleStart(seconds: try #require(expected.seconds))
    case "pastFlexibleStart":
        return .pastFlexibleStart(seconds: try #require(expected.seconds))
    case "beforeEnd":
        let rawSource = try #require(expected.source)
        let source: Target.Source
        switch rawSource {
        case "dingtalk": source = .dingtalk
        case "manual": source = .manual
        case "reference": source = .reference
        default:
            Issue.record("Unknown target source: \(rawSource)")
            return .pending
        }
        return .beforeEnd(seconds: try #require(expected.seconds), source: source)
    case "needsEndConfirmation":
        return .needsEndConfirmation
    case "endDue":
        return .endDue
    case "overtime":
        return .overtime(seconds: try #require(expected.seconds))
    case "completed":
        let rawPunch = try #require(expected.punch)
        let punch = try requireDate(rawPunch, on: day)
        return .completed(punch: punch, overtime: expected.overtime)
    default:
        Issue.record("Unknown timer kind: \(expected.kind)")
        return .pending
    }
}

@Test func sharedSpecTimerCasesMatchDingTickCore() throws {
    let fixture = try JSONDecoder().decode(TimerFixturesFile.self, from: loadFixture("timer-cases.json"))
    let day = fixture.day
    let defaultStart = try requireDate(fixture.defaultShift.start, on: day)
    let defaultEnd = try requireDate(fixture.defaultShift.end, on: day)

    for item in fixture.cases {
        let now = try #require(WorkClock.parseAbsolute(item.now), Comment(rawValue: item.name))
        let snapshot: Snapshot? = try item.snapshot.map { input in
            var value = Snapshot(accountID: input.accountId, day: input.day)
            switch input.schedule {
            case "pending":
                value.schedule = .pending
            case "rest":
                value.schedule = .rest
            case "work":
                let adjustedEnd = try input.adjustedEnd.map { try requireDate($0, on: input.day) }
                value.schedule = .work(Shift(
                    start: defaultStart,
                    end: defaultEnd,
                    adjustedEnd: adjustedEnd,
                    classID: fixture.defaultShift.classId
                ))
            default:
                Issue.record("Unknown schedule kind: \(input.schedule)")
            }
            if let manual = input.manualEnd {
                value.manualEnd = try requireDate(manual, on: input.day)
            }
            if let startPunch = input.startPunch {
                value.punches[.start] = try requireDate(startPunch, on: input.day)
            }
            if let endPunch = input.endPunch {
                value.punches[.end] = try requireDate(endPunch, on: input.day)
            }
            return value
        }

        let actual = AttendanceTimer(snapshot: snapshot, now: now)
        let expected = try makeTimer(from: item.expected, day: day)
        #expect(actual == expected, Comment(rawValue: item.name))
    }
}

@Test func sharedSpecDwsFixturesParseAccurately() throws {
    let day = "2026-12-08"

    let accounts = try Response.accounts(loadFixture("dws/accounts.json"))
    #expect(accounts.count == 1)
    #expect(accounts.first?.id == "corp:me")
    #expect(accounts.first?.organization == "Company")
    #expect(accounts.first?.name == "Tester")

    let adjusted = try Response.schedule(loadFixture("dws/schedule-adjusted.json"), userID: "me", day: day)
    guard case let .work(shift) = adjusted else {
        Issue.record("Expected working shift")
        return
    }
    #expect(shift.start == (try requireDate("09:00:00", on: day)))
    #expect(shift.end == (try requireDate("18:00:00", on: day)))
    #expect(shift.adjustedEnd == (try requireDate("18:16:02", on: day)))
    #expect(shift.classID == "42")

    let rest = try Response.schedule(loadFixture("dws/schedule-rest.json"), userID: "me", day: day)
    #expect(rest == .rest)

    let breaks = try Response.breaks(loadFixture("dws/breaks-standard.json"), classID: "42", day: day)
    #expect(breaks == [
        DateInterval(
            start: try requireDate("11:50:00", on: day),
            end: try requireDate("12:50:00", on: day)
        )
    ])

    let punches = try Response.punches(loadFixture("dws/punches-mixed.json"), userID: "me", day: day)
    #expect(punches == [.start: try requireDate("09:16:02", on: day)])
}

@Test func prefetchedShiftsSurviveAnOfflineRestart() async throws {
    let fixture = try loadFixture("dws/schedule-upcoming.json")
    let cli = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cli) }
    let script = """
    #!/bin/sh
    [ "$*" = "--profile corp:me attendance schedule get --users me --start 2026-12-09 --end 2026-12-15 --format json" ] || exit 2
    cat <<'JSON'
    \(String(decoding: fixture, as: UTF8.self))
    JSON
    """
    try script.write(to: cli, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    let account = try #require(Account(id: "corp:me", organization: nil, name: nil))
    let checkedAt = try requireDate("23:59", on: "2026-12-08")
    let upcoming = try await DingTalk(executable: cli).upcomingSchedules(for: account, after: checkedAt)
    let restored = try JSONDecoder().decode([Snapshot].self, from: JSONEncoder().encode(upcoming))
    try #require(restored.map(\.day) == ["2026-12-09", "2026-12-10", "2026-12-15"])
    #expect(restored.allSatisfy { $0.accountID == account.id && $0.scheduleCheckedAt == checkedAt })
    #expect(restored[1].schedule == .rest)
    #expect(restored[2].shift?.start == (try requireDate("08:30", on: "2026-12-15")))

    let tomorrow = try #require(restored.first)
    let now = try requireDate("08:00", on: tomorrow.day)
    var check = StartCheckState()
    check.requestCheck()
    check.handleSyncResult(snapshot: tomorrow, now: now, scheduleError: .offline, punchError: .offline, punchesOnly: false)
    #expect(check.isAlertActive)
    #expect(tomorrow.punchesCheckedAt == nil && tomorrow.punches.isEmpty)
    let end = try requireDate("18:10", on: tomorrow.day)
    #expect(tomorrow.overlay(at: end.addingTimeInterval(-10)) == .countdown(seconds: 10))
    #expect(tomorrow.overlay(at: end) == .end)
    let reference = try requireDate("17:30", on: "2026-12-15")
    #expect(restored[2].dueReminders(at: reference).first?.reference == true)
}

@Test func sharedOverlayCases() throws {
    struct Input: Decodable {
        let now, expected: String
        let end, punched: String?
        let armed, rest, nextDay, dismissed: Bool?
        let lead: Int?
    }
    let day = "2026-12-08"
    let cases = try JSONDecoder().decode([Input].self, from: loadFixture("overlay-cases.json"))
    for item in cases {
        let now = try requireDate(item.now, on: item.nextDay == true ? "2026-12-09" : day)
        var snapshot = Snapshot(accountID: "fixture", day: day)
        snapshot.schedule = item.rest == true ? .rest : .work(Shift(
            start: try requireDate("09:00", on: day), end: try requireDate("18:00", on: day),
            adjustedEnd: try item.end.map { try requireDate($0, on: day) }, classID: nil
        ))
        if let punch = item.punched { snapshot.punches[punch == "start" ? .start : .end] = now }
        if item.dismissed == true {
            let dismissed = snapshot.dismissOverlay(at: now)
            #expect(dismissed)
        }
        let actual = snapshot.overlay(at: now, startAlertActive: item.armed == true, leadMinutes: item.lead ?? 60)
        let value = switch actual {
        case .start(true): "start"
        case .start(false): "not-dismissible"
        case .end: "end"
        case .countdown(let seconds): String(seconds)
        case nil: "none"
        }
        #expect(value == item.expected, Comment(rawValue: item.now))
    }
}

@Test func sharedStatisticsWeek() throws {
    let data = try loadFixture("dws/statistics.json")
    let today = "2026-12-06"
    let date = try requireDate("12:00", on: today)
    let month = StatisticsMonth(containing: date)
    let weeks = month.weeks(through: date)
    #expect(weeks.count == 1)
    #expect(weeks[0].first == "2026-11-30")
    #expect(weeks[0].last == today)
    let days = try weeks[0].map { day in
        let result = try Response.punchResult(data, userID: "me", day: day, today: today)
        var snapshot = Snapshot(accountID: "corp:me", day: day)
        snapshot.punches = result.punches
        if day == "2026-11-30" {
            snapshot.breakPeriods = try [("12:00", "13:00"), ("12:30", "13:30")].map {
                DateInterval(start: try requireDate($0.0, on: day), end: try requireDate($0.1, on: day))
            }
        }
        return StatisticsDay(snapshot, today: today, flags: result.flags, plannedEnd: result.plannedEnd)
    }
    #expect(days[0].work == 28800)
    #expect(days[0].overtime == 1800)
    #expect(days[0].breakDeducted == 5400)
    #expect(!days[0].endNextDay)
    #expect(days[1].overtime == nil)
    #expect(days[1].breakDeducted == nil)
    #expect(Set(days[1].issues) == ["迟到", "早退"])
    #expect(days[2].status == "缺下班卡")
    #expect(days[3].status == "时间异常")
    #expect(days[4].status == "全天缺卡")
    #expect(days[5].status == "无记录")
    #expect(days[6].status == "待补全")
    #expect(days.compactMap(\.work).reduce(0, +) == 58200)
    #expect(days.filter { $0.day.hasPrefix("2026-12") }.compactMap(\.work).reduce(0, +) == 29400)
}

@Test func statisticsLeapMonthAndConfirmedOvertime() throws {
    let day = "2024-02-29"
    let date = try requireDate("18:00", on: day)
    let month = StatisticsMonth(containing: date)
    #expect(month.dates.count == 29)
    #expect(month.weeks(through: date).last?.last == day)
    var snapshot = Snapshot(accountID: "corp:me", day: day)
    let start = try requireDate("09:00", on: day)
    snapshot.schedule = .work(Shift(start: start, end: date, adjustedEnd: date.addingTimeInterval(600), classID: nil))
    snapshot.punches = [.start: start, .end: date.addingTimeInterval(900)]
    #expect(StatisticsDay(snapshot, today: day, plannedEnd: date).overtime == 300)
}

@Test func statisticsOvernightOffDutyAndGridDates() throws {
    let payload = Data("""
    {"ok":true,"data":{"records":[
      {"userId":"me","workDate":"2026-12-13","checkType":"OnDuty","userCheckTime":"2026-12-13 09:00:00","timeResult":"Normal"},
      {"userId":"me","workDate":"2026-12-13","checkType":"OffDuty","userCheckTime":"2026-12-14 00:30:00","baseCheckTime":"2026-12-13 18:00:00","timeResult":"Normal"}
    ]}}
    """.utf8)
    let result = try Response.punchResult(payload, userID: "me", day: "2026-12-13", today: "2026-12-14")
    var snapshot = Snapshot(accountID: "corp:me", day: "2026-12-13")
    snapshot.punches = result.punches
    snapshot.breakPeriods = [
        DateInterval(start: try requireDate("12:00", on: "2026-12-13"), end: try requireDate("13:00", on: "2026-12-13"))
    ]
    let stats = StatisticsDay(snapshot, today: "2026-12-14", flags: result.flags, plannedEnd: result.plannedEnd)
    #expect(stats.endNextDay)
    #expect(stats.work == 52200) // 15.5h - 1h break = 14.5h
    #expect(stats.overtime == 23400) // 6.5h after 18:00
    #expect(stats.breakDeducted == 3600)
    #expect(stats.status == "已完成")

    let month = StatisticsMonth(containing: try requireDate("12:00", on: "2026-12-14"))
    #expect(month.gridDates.count == 35)
    #expect(WorkClock.day(month.gridDates.first!) == "2026-11-30")
    #expect(WorkClock.day(month.gridDates.last!) == "2027-01-03")
}
