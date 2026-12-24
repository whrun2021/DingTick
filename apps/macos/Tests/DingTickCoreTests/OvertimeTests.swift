import Foundation
import Testing
@testable import DingTickCore

private actor MockCommandRunner: DingTalkCommandRunner {
    private let handler: @Sendable ([String], Int) throws -> Data
    private(set) var recordedCommands: [[String]] = []

    init(handler: @escaping @Sendable ([String], Int) throws -> Data) {
        self.handler = handler
    }

    func runCommand(_ arguments: [String], timeout: Int) async throws -> Data {
        recordedCommands.append(arguments)
        return try handler(arguments, timeout)
    }

    func commands() -> [[String]] {
        recordedCommands
    }
}

private var overtimeFixturesRoot: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "spec/fixtures/overtime")
}

private func loadOvertimeFixture(_ name: String) throws -> Data {
    try Data(contentsOf: overtimeFixturesRoot.appending(path: name))
}

private func makeDemoAccount() throws -> Account {
    let data = Data(#"{"profiles":[{"profile":"corp_demo:user_demo","corpName":"示例公司","userName":"张示例"}]}"#.utf8)
    return try #require(try Response.accounts(data).first)
}

@Test func sharedOvertimeDurationCasesMatchCalculator() throws {
    struct Fixture: Decodable {
        struct Case: Decodable {
            let name: String
            let start: String
            let end: String
            let meetsThreshold: Bool
            let rawMinutes: Int
            let skippedMinutes: Int
            let effectiveMinutes: Int
            let roundedHours: Double
        }
        let rule: OvertimeDurationRule
        let cases: [Case]
    }

    let fixture = try JSONDecoder().decode(Fixture.self, from: loadOvertimeFixture("duration-cases.json"))
    for item in fixture.cases {
        let start = try #require(OvertimeCalculator.parseDateTime(item.start), Comment(rawValue: item.name))
        let end = try #require(OvertimeCalculator.parseDateTime(item.end), Comment(rawValue: item.name))
        let breakdown = OvertimeCalculator.calculate(start: start, end: end, rule: fixture.rule)
        #expect(breakdown.meetsThreshold == item.meetsThreshold, Comment(rawValue: item.name))
        #expect(breakdown.rawMinutes == item.rawMinutes, Comment(rawValue: item.name))
        #expect(breakdown.skippedMinutes == item.skippedMinutes, Comment(rawValue: item.name))
        #expect(breakdown.effectiveMinutes == item.effectiveMinutes, Comment(rawValue: item.name))
        #expect(abs(breakdown.roundedHours - item.roundedHours) < 0.001, Comment(rawValue: item.name))
    }
}

@Test func enterpriseRuleParsingAndDefaultFallback() async throws {
    let account = try makeDemoAccount()
    let ruleData = try loadOvertimeFixture("rule-enterprise.json")
    let parsed = try #require(OvertimeResponse.overtimeRule(ruleData))
    #expect(parsed.source == .enterprise)
    #expect(parsed.workDay.startTime == 30)
    #expect(parsed.workDay.skipTimeByFrames.count == 2)
    #expect(parsed.workDay.roundType == .floor)
    #expect(parsed.workDay.stepValue == 0.5)
    #expect(parsed.workDay.overtimeRedressBy == "vacation")

    let deniedRunner = MockCommandRunner { _, _ in throw DingTalkError.denied }
    let service = OvertimeService(runner: deniedRunner)
    let fallback = await service.fetchRule(for: account)
    #expect(fallback.source == .default)
    #expect(fallback.workDay.startTime == 30)
    #expect(fallback.workDay.roundType == .floor)
    #expect(fallback.workDay.stepValue == 0.5)
}

@Test func deptIDExtractionAndFallbacks() async throws {
    let account = try makeDemoAccount()
    let selfData = try loadOvertimeFixture("dept-self.json")
    #expect(OvertimeResponse.deptID(selfData) == "900101")

    // Object form compatibility
    let objectForm = Data(#"{"ok":true,"result":{"orgEmployeeModel":{"depts":[{"deptId":8080}]}}}"#.utf8)
    #expect(OvertimeResponse.deptID(objectForm) == "8080")

    // Fallback to contact user get when get-self fails
    let fallbackRunner = MockCommandRunner { args, _ in
        if args.contains("get-self") { throw DingTalkError.denied }
        if args.contains("get") && args.contains("--ids") {
            return Data(#"{"ok":true,"result":[{"deptIdList":[77701]}]}"#.utf8)
        }
        throw DingTalkError.commandFailed
    }
    let service = OvertimeService(runner: fallbackRunner)
    let resolved = await service.fetchDeptID(for: account)
    #expect(resolved == "77701")

    // Missing department blocks submission
    let failingRunner = MockCommandRunner { _, _ in throw DingTalkError.commandFailed }
    let failingService = OvertimeService(runner: failingRunner)
    #expect(await failingService.fetchDeptID(for: account) == "")
}

@Test func dualPathTemplateDiscoveryFallsBackToOASearch() async throws {
    let account = try makeDemoAccount()
    let emptyData = try loadOvertimeFixture("templates-empty.json")
    let searchData = try loadOvertimeFixture("templates-search.json")

    let runner = MockCommandRunner { args, _ in
        if args.contains("+get-approve-template") { return emptyData }
        if args.contains("+search-forms") { return searchData }
        throw DingTalkError.commandFailed
    }
    let service = OvertimeService(runner: runner)
    let templates = try await service.discoverTemplates(for: account)

    #expect(templates.count == 2)
    #expect(templates[0].processCode == "PROC-DEMO-OT-CLASSIC")
    #expect(templates[0].source == .oaSearch)
    #expect(templates[1].processCode == "PROC-DEMO-OT-WEEKEND")

    let cmds = await runner.commands()
    #expect(cmds.count == 2)
    #expect(cmds[0] == ["--profile", "corp_demo:user_demo", "attendance", "+get-approve-template", "--type", "overtime", "--format", "json"])
    #expect(cmds[1] == ["--profile", "corp_demo:user_demo", "oa", "+search-forms", "--query", "加班", "--format", "json"])
}

@Test func classicAndDegradedSchemaParsing() throws {
    let classic = try OvertimeResponse.formSchema(
        loadOvertimeFixture("schema-classic.json"),
        fallbackProcessCode: "PROC-DEMO-OT-CLASSIC"
    )
    #expect(classic.supportLevel.isFull)
    #expect(classic.dateRange?.tableLabel == "明细")
    #expect(classic.dateRange?.startLabel == "开始时间")
    #expect(classic.dateRange?.endLabel == "结束时间")
    #expect(classic.selectFields.count == 2)
    #expect(classic.reasonField?.label == "加班原因")
    #expect(classic.extraTextFields.count == 1)
    #expect(classic.extraTextFields[0].label == "多人加班")
    #expect(!classic.extraTextFields[0].required)

    let defaults = classic.defaultSelectValues(for: .fallback, isHoliday: false)
    #expect(defaults["是否法定假日"] == "否")
    #expect(defaults["加班核算方式"] == "申请调休")

    let degraded = try OvertimeResponse.formSchema(
        loadOvertimeFixture("schema-degraded.json"),
        fallbackProcessCode: "PROC-DEMO-OT-SUITE"
    )
    #expect(!degraded.supportLevel.isFull)
    #expect(degraded.supportLevel.degradedReasons.count >= 2)
}

@Test func tableFieldSerializationAndEmptyReasonBlocking() throws {
    let classic = try OvertimeResponse.formSchema(
        loadOvertimeFixture("schema-classic.json"),
        fallbackProcessCode: "PROC-DEMO-OT-CLASSIC"
    )
    let start = try #require(OvertimeCalculator.parseDateTime("2026-06-10 18:05"))
    let end = try #require(OvertimeCalculator.parseDateTime("2026-06-10 19:45"))
    let candidate = OvertimeCandidate(
        day: "2026-06-10",
        start: start,
        end: end,
        isLiveOngoing: false,
        breakdown: OvertimeCalculator.calculate(start: start, end: end, rule: .fallback)
    )

    var draft = OvertimeDraft.prefilled(candidate: candidate, schema: classic, rule: .fallback)
    // Reason MUST always start blank
    #expect(draft.reason.isEmpty)

    // Submitting with empty reason MUST throw emptyReason
    #expect(throws: OvertimeValidationError.emptyReason) {
        _ = try OvertimeSerializer.serializeFormValues(draft: draft, schema: classic, forForecast: false)
    }

    // Read-only forecast injects internal placeholder WITHOUT mutating draft.reason
    let forecastJSON = try OvertimeSerializer.serializeFormValues(draft: draft, schema: classic, forForecast: true)
    #expect(draft.reason.isEmpty)
    let forecastMap = try #require(
        try JSONSerialization.jsonObject(with: Data(forecastJSON.utf8)) as? [String: String]
    )
    #expect(forecastMap["加班原因"] == OvertimeSerializer.forecastPlaceholderReason)
    #expect(forecastMap["多人加班"] == nil) // optional empty field omitted

    // TableField value MUST be a JSON string (not a raw array) matching dws map[string]string
    let tableString = try #require(forecastMap["明细"])
    #expect(tableString == #"[[{\"name\":\"[\\\"开始时间\\\",\\\"结束时间\\\"]\",\"value\":\"[\\\"2026-06-10 18:05\\\",\\\"2026-06-10 19:45\\\"]\"}]]"#.replacingOccurrences(of: #"\""#, with: #"""#) || tableString.contains(#""name":"[\"开始时间\",\"结束时间\"]""#))
    let decodedTable = try #require(
        try JSONSerialization.jsonObject(with: Data(tableString.utf8)) as? [[[String: String]]]
    )
    #expect(decodedTable.count == 1)
    #expect(decodedTable[0].count == 1)
    #expect(decodedTable[0][0]["name"] == #"["开始时间","结束时间"]"#)
    #expect(decodedTable[0][0]["value"] == #"["2026-06-10 18:05","2026-06-10 19:45"]"#)

    // After user fills reason, submission serialization succeeds cleanly with user's exact reason
    draft.reason = "完成版本联调与验证"
    let submitJSON = try OvertimeSerializer.serializeFormValues(draft: draft, schema: classic, forForecast: false)
    let submitMap = try #require(
        try JSONSerialization.jsonObject(with: Data(submitJSON.utf8)) as? [String: String]
    )
    #expect(submitMap["加班原因"] == "完成版本联调与验证")
    #expect(submitMap["是否法定假日"] == "否")
    #expect(submitMap["加班核算方式"] == "申请调休")
    #expect(submitMap["多人加班"] == nil)
}

@Test func forecastParsingSelfSelectBlockingAndMockCreateInstanceStateMachine() async throws {
    let account = try makeDemoAccount()
    let classic = try OvertimeResponse.formSchema(
        loadOvertimeFixture("schema-classic.json"),
        fallbackProcessCode: "PROC-DEMO-OT-CLASSIC"
    )
    let forecastOK = try OvertimeResponse.forecast(loadOvertimeFixture("forecast-ok.json"))
    #expect(forecastOK.success)
    #expect(!forecastOK.hasRequiredSelfSelect)
    #expect(forecastOK.nodes.count == 2)
    #expect(forecastOK.nodes[0].kind == .approval)
    #expect(forecastOK.nodes[1].kind == .cc)

    let forecastSelfSelect = try OvertimeResponse.forecast(loadOvertimeFixture("forecast-self-select.json"))
    #expect(forecastSelfSelect.hasRequiredSelfSelect)

    var draft = OvertimeDraft(
        day: "2026-06-12",
        startText: "2026-06-12 18:20",
        endText: "2026-06-12 21:10",
        selectValues: ["是否法定假日": "否", "加班核算方式": "申请调休"],
        extraTextValues: [:],
        reason: "线上故障排查"
    )

    var machine = OvertimeSubmissionStateMachine()
    // Cannot submit before confirmation
    #expect(machine.beginSubmit() == .failure(.confirmationRequired))

    // Self-select required blocks confirmation
    #expect(machine.requestConfirmation(
        draft: draft, schema: classic, forecast: forecastSelfSelect, rule: .fallback, account: account, deptID: "900101", month: "2026-06", generation: 1, history: .init(state: .verifiedEmpty)
    ) == .failure(.requiredSelfSelectNotSupported))

    // Valid confirmation request
    let confirmResult = machine.requestConfirmation(
        draft: draft, schema: classic, forecast: forecastOK, rule: .fallback, account: account, deptID: "900101", month: "2026-06", generation: 1, history: .init(state: .verifiedEmpty)
    )
    guard case .success = confirmResult else {
        Issue.record("Expected confirmation to succeed")
        return
    }

    // Editing draft invalidates confirmation so stale data cannot be submitted
    draft.reason = "线上故障排查与回归测试"
    machine.invalidateConfirmation()
    #expect(machine.beginSubmit() == .failure(.confirmationRequired))

    // Re-confirm and submit via MockCommandRunner (NEVER calls real dws)
    _ = machine.requestConfirmation(
        draft: draft, schema: classic, forecast: forecastOK, rule: .fallback, account: account, deptID: "900101", month: "2026-06", generation: 1, history: .init(state: .verifiedEmpty)
    )
    guard case let .success(confirmation) = machine.beginSubmit() else {
        Issue.record("Expected beginSubmit to succeed from awaitingConfirmation")
        return
    }
    // Escape cannot dismiss an in-flight submission.
    machine.cancelConfirmation()
    // Double submit is blocked while submitting
    #expect(machine.beginSubmit() == .failure(.alreadySubmitting))
    #expect(machine.isSubmitting)

    let mockRunner = MockCommandRunner { args, _ in
        if args.contains("create-instance") {
            return Data(#"{"ok":true,"result":{"instanceId":"INST-MOCK-999"}}"#.utf8)
        }
        throw DingTalkError.commandFailed
    }
    let service = OvertimeService(runner: mockRunner)
    let createdID = try await service.submitConfirmed(
        for: account,
        processCode: "PROC-DEMO-OT-CLASSIC",
        deptID: "900101",
        confirmation: confirmation
    )
    #expect(createdID == "INST-MOCK-999")
    await #expect(throws: OvertimeValidationError.self) {
        _ = try await service.submitConfirmed(
            for: account, processCode: confirmation.processCode, deptID: confirmation.deptID, confirmation: confirmation
        )
    }
    machine.markSucceeded(instanceID: createdID)
    #expect(machine.state == .succeeded(instanceID: "INST-MOCK-999"))

    let commands = await mockRunner.commands()
    #expect(commands.count == 1)
    let cmd = commands[0]
    #expect(cmd.prefix(6) == ["--profile", "corp_demo:user_demo", "oa", "approval", "create-instance", "--process-code"])
    #expect(cmd.contains("PROC-DEMO-OT-CLASSIC"))
    #expect(cmd.contains("--dept-id"))
    #expect(cmd.contains("900101"))
    #expect(cmd.contains("--form-values"))
    #expect(cmd.contains("--yes"))
    #expect(!cmd.contains(OvertimeSerializer.forecastPlaceholderReason))
}

@Test func dedupListAndDetailExtractionAndNonBlockingFailure() async throws {
    let account = try makeDemoAccount()
    let listData = try loadOvertimeFixture("list-initiated.json")
    let detailData = try loadOvertimeFixture("detail-applied.json")

    let active = OvertimeResponse.initiatedInstances(listData)
    #expect(active.map(\.instanceID) == ["INST-DEMO-001", "INST-DEMO-004"])

    let records = OvertimeResponse.appliedDaysFromDetail(
        detailData,
        fallbackInstanceID: "INST-DEMO-001",
        fallbackStatus: "RUNNING"
    )
    #expect(records.count == 1)
    #expect(records[0].day == "2026-06-10")
    #expect(records[0].status == "RUNNING")

    // Overnight detail should attribute to start date only
    let overnightDetail = Data(#"{"ok":true,"result":{"processInstanceId":"INST-NIGHT","status":"RUNNING","formComponentValues":[{"name":"明细","value":"[[{\"name\":\"[\\\"开始时间\\\",\\\"结束时间\\\"]\",\"value\":\"[\\\"2026-06-18 18:30\\\",\\\"2026-06-19 00:10\\\"]\"}]]"}]}}"#.utf8)
    let nightRecords = OvertimeResponse.appliedDaysFromDetail(
        overnightDetail,
        fallbackInstanceID: "INST-NIGHT",
        fallbackStatus: "RUNNING"
    )
    #expect(nightRecords.map(\.day) == ["2026-06-18"])

    // Non-blocking on failure
    let timeoutRunner = MockCommandRunner { _, _ in throw DingTalkError.timeout }
    let service = OvertimeService(runner: timeoutRunner)
    let dedup = await service.fetchAppliedRecords(
        for: account,
        processCode: "PROC-DEMO-OT-CLASSIC",
        monthStartISO: "2026-06-01T00:00:00+08:00",
        monthEndISO: "2026-06-30T23:59:59+08:00"
    )
    #expect(dedup.records.isEmpty)
    #expect(dedup.warning != nil)
}

@Test func appLinkConstructionAndCandidateScanning() throws {
    let account = try makeDemoAccount()
    #expect(account.corpID == "corp_demo")

    let url = try #require(OvertimeSerializer.buildAppLink(corpID: account.corpID, processCode: "PROC-DEMO-OT-CLASSIC"))
    #expect(url.absoluteString == "https://applink.dingtalk.com/approval/create?corpId=corp_demo&processCode=PROC-DEMO-OT-CLASSIC")

    let unsafeTpl = OvertimeTemplate(
        processCode: "PROC-DEMO-OT-CLASSIC",
        name: "加班",
        source: .oaSearch,
        submitUrl: "javascript:alert(1)"
    )
    // Unsafe submitUrl is ignored and falls back to official AppLink
    let safeURL = try #require(OvertimeSerializer.openDingTalkURL(account: account, template: unsafeTpl))
    #expect(safeURL.scheme == "https")
    #expect(safeURL.host == "applink.dingtalk.com")

    // Candidate scanning: filters out 2m noise, keeps valid workday + live ongoing today
    let dayNoise = "2026-06-09"
    var snapNoise = Snapshot(accountID: account.id, day: dayNoise)
    snapNoise.punches = [
        .start: try #require(WorkClock.date("09:00", on: dayNoise)),
        .end: try #require(WorkClock.date("18:02", on: dayNoise)),
    ]
    let statsNoise = StatisticsDay(
        snapNoise,
        today: "2026-06-12",
        plannedEnd: WorkClock.date("18:00", on: dayNoise)
    )

    let dayValid = "2026-06-10"
    var snapValid = Snapshot(accountID: account.id, day: dayValid)
    snapValid.punches = [
        .start: try #require(WorkClock.date("09:05", on: dayValid)),
        .end: try #require(WorkClock.date("19:45", on: dayValid)),
    ]
    let statsValid = StatisticsDay(
        snapValid,
        today: "2026-06-12",
        plannedEnd: WorkClock.date("18:05", on: dayValid)
    )

    let today = "2026-06-12"
    var snapToday = Snapshot(accountID: account.id, day: today)
    snapToday.schedule = .work(Shift(
        start: try #require(WorkClock.date("09:00", on: today)),
        end: try #require(WorkClock.date("18:00", on: today)),
        adjustedEnd: WorkClock.date("18:10", on: today),
        classID: nil
    ))
    snapToday.punches = [.start: try #require(WorkClock.date("09:10", on: today))]
    let now = try #require(WorkClock.date("19:30", on: today))

    let candidates = OvertimeCalculator.candidates(
        days: [statsNoise, statsValid],
        todaySnapshot: snapToday,
        now: now,
        rule: .fallback
    )
    #expect(candidates.map(\.day) == ["2026-06-12", "2026-06-10"])
    #expect(candidates[0].isLiveOngoing)
    #expect(!candidates[1].isLiveOngoing)
}

@Test func candidateBoundsMatchStatisticsAndRespectRestDayRule() throws {
    let day = "2026-06-10"
    let now = try #require(WorkClock.date("23:30", on: day))
    let planned = try #require(WorkClock.date("18:00", on: day))
    var snapshot = Snapshot(accountID: "test", day: day)
    snapshot.punches[.start] = WorkClock.date("19:30", on: day)
    snapshot.punches[.end] = WorkClock.date("21:00", on: day)
    let full = StatisticsDay(snapshot, today: day, plannedEnd: planned)
    snapshot.punches[.end] = nil
    let missingEnd = StatisticsDay(snapshot, today: day, plannedEnd: planned)
    #expect(OvertimeCalculator.candidates(days: [missingEnd], todaySnapshot: nil, now: now, rule: .fallback).isEmpty)
    let candidates = OvertimeCalculator.candidates(days: [full], todaySnapshot: snapshot, now: now, rule: .fallback)
    #expect(candidates.first?.breakdown.rawMinutes == 90)
    #expect(candidates.first?.breakdown.rawMinutes == full.overtime.map { $0 / 60 })
    #expect(candidates.first?.isLiveOngoing == false)

    snapshot.schedule = .rest
    snapshot.punches[.end] = full.end
    let rest = StatisticsDay(snapshot, today: day, plannedEnd: planned)
    let rule = OvertimeRule(source: .enterprise, workDay: .fallback,
                            restDay: OvertimeDurationRule(startTime: 120), holiday: .fallback)
    #expect(OvertimeCalculator.candidates(days: [rest], todaySnapshot: nil, now: now, rule: rule).isEmpty)
    let deduction = OvertimeDurationRule(skipTimeByFrames: [OvertimeSkipFrame(startTime: "19:30", endTime: "21:00")])
    let zeroRule = OvertimeRule(source: .enterprise, workDay: deduction, restDay: deduction, holiday: deduction)
    #expect(OvertimeCalculator.candidates(days: [full], todaySnapshot: nil, now: now, rule: zeroRule).isEmpty)
}

@Test func skipFrameEdgeCasesZeroWidthAndOvernightPreMidnightOverlap() throws {
    let rule = OvertimeDurationRule(
        enableAfterOffDuty: true,
        startTime: 30,
        skipTimeByFrames: [
            OvertimeSkipFrame(startTime: "20:00", endTime: "20:00"),
            OvertimeSkipFrame(startTime: "23:30", endTime: "00:30"),
        ],
        roundType: .floor,
        stepValue: 0.5,
        overtimeRedressBy: "vacation"
    )
    // Early-morning overtime 00:10-01:30 overlaps previous day's 23:30-00:30 frame by 20m;
    // zero-width 20:00-20:00 frame must be ignored.
    let start = try #require(OvertimeCalculator.parseDateTime("2026-06-19 00:10"))
    let end = try #require(OvertimeCalculator.parseDateTime("2026-06-19 01:30"))
    let bd = OvertimeCalculator.calculate(start: start, end: end, rule: rule)
    #expect(bd.rawMinutes == 80)
    #expect(bd.skippedMinutes == 20)
    #expect(bd.effectiveMinutes == 60)
    #expect(abs(bd.roundedHours - 1.0) < 0.001)
}

@Test func forecastMultiApproverAllowedMultiIsNotSelfSelect() throws {
    let payload = Data("""
    {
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
    }
    """.utf8)
    let forecast = try OvertimeResponse.forecast(payload)
    #expect(forecast.success)
    #expect(!forecast.hasRequiredSelfSelect)
    #expect(forecast.nodes.count == 1)
    #expect(!forecast.nodes[0].targetSelect)
}

@Test func dedupSkipsTextFieldsContainingDatesAndSubmitRejectsPlaceholder() async throws {
    let detailWithDateInReason = Data("""
    {
      "ok": true,
      "result": {
        "processInstanceId": "INST-TXT-1",
        "status": "RUNNING",
        "formComponentValues": [
          {
            "name": "明细",
            "componentType": "TableField",
            "value": "[[{\\"name\\":\\"[\\\\\\"开始时间\\\\\\",\\\\\\"结束时间\\\\\\"]\\",\\"value\\":\\"[\\\\\\"2026-06-10 18:05\\\\\\",\\\\\\"2026-06-10 19:45\\\\\\"]\\"}]]"
          },
          {
            "name": "加班原因",
            "componentType": "TextareaField",
            "value": "2026-06-20 紧急发版演练准备"
          },
          {
            "name": "备注",
            "value": "2026-06-22 同步复盘"
          }
        ]
      }
    }
    """.utf8)
    let records = OvertimeResponse.appliedDaysFromDetail(
        detailWithDateInReason,
        fallbackInstanceID: "INST-TXT-1",
        fallbackStatus: "RUNNING"
    )
    #expect(records.map(\.day) == ["2026-06-10"])

    let account = try makeDemoAccount()
    let runner = MockCommandRunner { _, _ in
        Issue.record("Runner must not be invoked when placeholder reason is detected")
        return Data()
    }
    let service = OvertimeService(runner: runner)
    let valid = try exampleConfirmation()
    for payload in ["null", "{}", #"{"加班原因":null}"#, #"{"加班原因":"（预演占位）"}"#, #"{"明细":"[[]]","加班原因":"合成"}"#] {
        let bad = OvertimeSubmissionConfirmation(
            accountID: account.id, corpID: account.corpID, deptID: valid.deptID,
            month: valid.month, generation: valid.generation, draft: valid.draft, schema: valid.schema,
            forecast: valid.forecast, history: valid.history, day: valid.day, startText: valid.startText,
            endText: valid.endText, roundedHoursText: valid.roundedHoursText, reason: valid.reason,
            formValuesJSON: payload, summaryText: valid.summaryText)
        await #expect(throws: OvertimeValidationError.serializationFailed) {
            _ = try await service.submitConfirmed(
                for: account, processCode: bad.processCode, deptID: bad.deptID, confirmation: bad)
        }
    }
    #expect(await runner.commands().isEmpty)
}

private func exampleConfirmation() throws -> OvertimeSubmissionConfirmation {
    let schema = try OvertimeResponse.formSchema(
        loadOvertimeFixture("schema-classic.json"), fallbackProcessCode: "demo")
    let draft = OvertimeDraft(
        day: "", startText: "2026-06-10 18:05", endText: "2026-06-10 19:45",
        selectValues: schema.defaultSelectValues(for: .fallback), extraTextValues: ["多人加班": "合成组"], reason: "a\"b\\c")
    var machine = OvertimeSubmissionStateMachine()
    return try machine.requestConfirmation(
        draft: draft, schema: schema, forecast: OvertimeResponse.forecast(loadOvertimeFixture("forecast-ok.json")),
        rule: .fallback, account: makeDemoAccount(), deptID: "900101", month: "2026-06", generation: 1,
        history: .init(state: .verifiedEmpty)
    ).get()
}

@Test func historyPaginationAndOverlap() async throws {
    for truncate in [false, true] {
        let runner = MockCommandRunner { args, _ in
            if args.contains("detail") {
                return try loadOvertimeFixture(
                    args.contains("INST-DEMO-001") ? "detail-applied.json" : "detail-multiple.json")
            }
            return try loadOvertimeFixture(truncate || args.contains("0") ? "list-initiated.json" : "list-last.json")
        }
        let h = await OvertimeService(runner: runner).fetchAppliedRecords(
            for: try makeDemoAccount(), processCode: "demo",
            monthStartISO: "2026-06-01T00:00:00+08:00", monthEndISO: "2026-06-30T23:59:59+08:00")
        #expect(h.historyTruncated == truncate)
        #expect(h.state == (truncate ? .partial : .verifiedWithRecords))
        #expect(h.records.count == 3)
        #expect(Set(h.records.map(\.day)) == ["2026-06-10"])
        #expect(await runner.commands().count == (truncate ? 7 : 4))
        var draft = try exampleConfirmation().draft
        #expect(h.conflict(draft) != nil)
        draft.startText = "2026-06-10 19:45"
        draft.endText = "2026-06-10 20:05"
        #expect(h.conflict(draft) == nil)
        #expect(h.notice(draft)?.contains("同日已有申请") == true)
        draft.startText = "2026-06-11 00:10"
        draft.endText = "2026-06-11 01:10"
        #expect(h.conflict(draft) != nil)
    }
    #expect(OvertimeResponse.page(Data("{".utf8)) == nil)
    let bad = try loadOvertimeFixture("detail-malformed.json")
    #expect(OvertimeResponse.detail(bad, id: "demo", status: "RUNNING")?.incomplete == true)
}

@Test func uncertainReceiptSurvivesRestartAndEmptyVerification() async throws {
    let account = try makeDemoAccount(), snap = try exampleConfirmation()
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "submissions.json")
    let interruptedURL = directory.appending(path: "interrupted.json")
    let since = try #require(WorkClock.parseAbsolute("2026-11-30T23:59:00+08:00"))
    let runner = MockCommandRunner { args, _ in
        if args.contains("list-initiated") {
            return Data(#"{"result":{"processInstanceList":[],"hasMore":false}}"#.utf8)
        }
        let preflight = try String(contentsOf: url, encoding: .utf8)
        #expect(preflight.contains("SENDING"))
        #expect(!preflight.contains(snap.reason))
        try Data(preflight.utf8).write(to: interruptedURL)
        throw DingTalkError.commandFailed
    }
    let service = OvertimeService(runner: runner, ledgerURL: url, now: { since })
    let id = try await service.submitConfirmed(
        for: account, processCode: snap.processCode, deptID: snap.deptID, confirmation: snap)
    #expect(id == nil)

    for recoveredURL in [url, interruptedURL] {
        let recovered = OvertimeService(runner: runner, ledgerURL: recoveredURL, now: { since })
        for verify in [false, true] {
            let h = await recovered.fetchAppliedRecords(
                for: account, processCode: snap.processCode,
                monthStartISO: "2026-06-01T00:00:00+08:00", monthEndISO: "2026-06-30T23:59:59+08:00", verifyPending: verify)
            #expect(h.records.map(\.status) == ["PENDING"])
            #expect(h.conflict(snap.draft) != nil)
            await #expect(throws: OvertimeValidationError.self) {
                _ = try await recovered.submitConfirmed(
                    for: account, processCode: snap.processCode, deptID: snap.deptID, confirmation: snap)
            }
        }
    }
    let commands = await runner.commands()
    #expect(commands.filter { $0.contains("create-instance") }.count == 1)
}

@Test func confirmedReceiptSurvivesRestartUntilInstanceIsExplicitlyRevoked() async throws {
    let account = try makeDemoAccount(), snap = try exampleConfirmation()
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "submissions.json")
    let runner = MockCommandRunner { _, _ in Data(#"{"result":{"instanceId":"receipt-01"}}"#.utf8) }
    let service = OvertimeService(runner: runner, ledgerURL: url)
    let result = try await service.submitConfirmed(
        for: account, processCode: snap.processCode, deptID: snap.deptID, confirmation: snap)
    #expect(result == "receipt-01")

    func history(with list: String) async -> OvertimeHistory {
        let runner = MockCommandRunner { _, _ in Data(list.utf8) }
        let restarted = OvertimeService(runner: runner, ledgerURL: url)
        return await restarted.fetchAppliedRecords(
            for: account, processCode: snap.processCode,
            monthStartISO: "2026-06-01T00:00:00+08:00", monthEndISO: "2026-06-30T23:59:59+08:00")
    }
    let empty = #"{"result":{"processInstanceList":[],"hasMore":false}}"#
    let delayed = await history(with: empty)
    #expect(delayed.records.first?.instanceID == "receipt-01")
    #expect(delayed.conflict(snap.draft) != nil)
    let revoked = await history(with: #"{"result":{"processInstanceList":[{"processInstanceId":"receipt-01","status":"REVOKED"}],"hasMore":false}}"#)
    #expect(revoked.conflict(snap.draft) == nil)
    #expect(await history(with: empty).records.isEmpty)
}

@Test func unwritableReservationStopsSubmissionBeforeCallingCli() async throws {
    let account = try makeDemoAccount(), snap = try exampleConfirmation()
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "submissions.json")
    let runner = MockCommandRunner { _, _ in Data() }
    let service = OvertimeService(runner: runner, ledgerURL: url)
    try Data("not a directory".utf8).write(to: directory)
    await #expect(throws: OvertimeValidationError.self) {
        _ = try await service.submitConfirmed(
            for: account, processCode: snap.processCode, deptID: snap.deptID, confirmation: snap)
    }
    #expect(await runner.commands().isEmpty)
}

@Test func draftNormalizationSchemaAndPreviewGates() throws {
    let snap = try exampleConfirmation()
    var draft = snap.draft
    #expect(draft.hasEnteredText && snap.summaryText.contains("合成组"))
    #expect(
        try (JSONSerialization.jsonObject(with: Data(snap.formValuesJSON.utf8)) as? [String: String])?["加班原因"]
            == draft.reason)
    var machine = OvertimeSubmissionStateMachine()
    let missing = try OvertimeResponse.forecast(Data(#"{"result":{"workflowActivityRuleVOs":[{}]}}"#.utf8))
    #expect(!missing.success)
    for forecast in [nil, missing] {
        let result = machine.requestConfirmation(
            draft: draft, schema: snap.schema, forecast: forecast, rule: .fallback,
            account: try makeDemoAccount(), deptID: snap.deptID, month: snap.month, generation: 1, history: snap.history
        )
        #expect((try? result.get()) == nil)
    }
    draft.selectValues["是否法定假日"] = "非法"
    #expect(throws: OvertimeValidationError.self) {
        try OvertimeSerializer.serializeFormValues(draft: draft, schema: snap.schema, forForecast: false)
    }
    draft.startText = "2026-07-01 00:00:11"
    draft.endText = "2026-07-01 00:00:59"
    #expect(draft.day == "2026-07-01" && draft.parsedInterval == nil)
    let items =
        #"[{"componentName":"DDDateRangeField","props":{"label":["开始","结束"]}},{"componentName":"TextField","props":{"label":"备注","required":true}}]"#
    let schema = try OvertimeResponse.formSchema(Data("{\"items\":\(items)}".utf8), fallbackProcessCode: "demo")
    #expect(!schema.supportLevel.isFull && schema.reasonField == nil)
}

@Test func historyBoundaryAndDetailStatus() throws {
    let detail = try loadOvertimeFixture("detail-applied.json")
    for flag in ["TERMINATED", "CANCELED", "REVOKED", "REFUSED"] {
        let cancelled = Data(
            String(decoding: detail, as: UTF8.self).replacingOccurrences(of: "RUNNING", with: flag).utf8)
        #expect(
            OvertimeResponse.appliedDaysFromDetail(cancelled, fallbackInstanceID: "demo", fallbackStatus: "RUNNING")
                .isEmpty)
    }
    let snap = try exampleConfirmation()
    var history = OvertimeHistory(state: .verifiedEmpty)
    history.boundaryRecords = OvertimeResponse.appliedDaysFromDetail(
        detail, fallbackInstanceID: "demo", fallbackStatus: "RUNNING")
    #expect(history.conflict(snap.draft) != nil)
    #expect(history.notice(snap.draft) == nil)
    #expect(OvertimeResponse.createdInstanceID(Data(#"{"id":"request-only"}"#.utf8)) == nil)
    let malformed = Data(#"{"result":{"forecastSuccess":true,"workflowActivityRuleVOs":[null]}}"#.utf8)
    #expect(throws: DingTalkError.self) { try OvertimeResponse.forecast(malformed) }
}

@Test func warningAndAccountMismatchNeverReachRunner() async throws {
    let snap = try exampleConfirmation()
    let account = try makeDemoAccount()
    let runner = MockCommandRunner { _, _ in throw DingTalkError.timeout }
    let service = OvertimeService(runner: runner)
    var machine = OvertimeSubmissionStateMachine()
    for state in [OvertimeHistory.State.partial, .unknown] {
        let unverified = try machine.requestConfirmation(
            draft: snap.draft, schema: snap.schema, forecast: snap.forecast,
            rule: .fallback, account: account, deptID: snap.deptID, month: snap.month, generation: 1,
            history: .init(state: state)
        ).get()
        await #expect(throws: OvertimeValidationError.confirmationRequired) {
            _ = try await service.submitConfirmed(
                for: account, processCode: snap.processCode, deptID: snap.deptID, confirmation: unverified)
        }
    }
    let other = try #require(Account(id: "demo:other", organization: nil, name: nil))
    await #expect(throws: OvertimeValidationError.confirmationRequired) {
        _ = try await service.submitConfirmed(
            for: other, processCode: snap.processCode, deptID: snap.deptID, confirmation: snap)
    }
    #expect(await runner.commands().isEmpty)
}

@Test func draftChangesComparedToCandidateDefaults() throws {
    var initial = try exampleConfirmation().draft
    initial.reason = ""
    initial.extraTextValues = [:]
    var draft = initial
    #expect(!draft.isDirty(comparedTo: initial))
    draft.startText = "2026-06-10 18:20"
    #expect(draft.isDirty(comparedTo: initial))
    draft = initial
    draft.endText = "2026-06-10 22:00"
    #expect(draft.isDirty(comparedTo: initial))
    draft = initial
    draft.selectValues["是否法定假日"] = "是"
    #expect(draft.isDirty(comparedTo: initial))
    draft = initial
    draft.reason = "合成原因"
    #expect(draft.isDirty(comparedTo: initial))
    draft.reason = ""
    draft.extraTextValues["多人加班"] = "合成组"
    #expect(draft.isDirty(comparedTo: initial))
    draft.extraTextValues["多人加班"] = ""
    #expect(!draft.isDirty(comparedTo: initial))
}

@Test func previousMonthInitiationBlocksOvernightOverlap() async throws {
    let runner = MockCommandRunner { args, _ in
        if args.contains("detail") {
            return Data(#"{"result":{"status":"RUNNING","formValueVOS":[{"componentType":"DDDateRangeField","value":["2026-05-31 23:00","2026-06-01 01:00",null]}]}}"#.utf8)
        }
        guard args.contains("2026-04-27T00:00:00+08:00") else { throw DingTalkError.unexpectedResponse }
        return Data(#"{"result":{"processInstanceList":[{"processInstanceId":"synthetic-cross","processInstanceStatus":"RUNNING","processInstanceCreateTime":"2026-05-31 20:00"}],"hasMore":false}}"#.utf8)
    }
    let history = await OvertimeService(runner: runner).fetchAppliedRecords(
        for: try makeDemoAccount(), processCode: "demo",
        monthStartISO: "2026-06-01T00:00:00+08:00", monthEndISO: "2026-06-30T23:59:59+08:00")
    let draft = OvertimeDraft(day: "", startText: "2026-06-01 00:45", endText: "2026-06-01 02:00")
    #expect(history.records.isEmpty)
    #expect(history.boundaryRecords.first?.day == "2026-05-31")
    #expect(history.conflict(draft) != nil)
}

@Test func pendingVerificationCoversInitiationAndKeepsUnconfirmedRecords() async throws {
    let account = try makeDemoAccount(), snap = try exampleConfirmation()
    for timestamp in ["2026-05-31T23:59:00+08:00", "2026-04-01T12:00:00+08:00", "2026-11-30T23:59:00+08:00"] {
        let since = try #require(WorkClock.parseAbsolute(timestamp))
        for truncated in [true, false] {
            let runner = MockCommandRunner { args, _ in
                guard args.contains("list-initiated") else { throw DingTalkError.timeout }
                return Data(#"{"result":{"processInstanceList":[],"hasMore":\#(truncated)}}"#.utf8)
            }
            let service = OvertimeService(runner: runner, now: { since })
            let id = try await service.submitConfirmed(
                for: account, processCode: snap.processCode, deptID: snap.deptID, confirmation: snap)
            #expect(id == nil)
            let h = await service.fetchAppliedRecords(
                for: account, processCode: snap.processCode,
                monthStartISO: "2026-06-01T00:00:00+08:00", monthEndISO: "2026-06-30T23:59:59+08:00",
                verifyPending: true)
            #expect(h.historyTruncated == truncated)
            #expect(h.records.first?.status == "PENDING")
            let queries = await runner.commands().filter { $0.contains("list-initiated") }
            var covered = false
            for args in queries {
                let lower = try #require(WorkClock.parseAbsolute(args[args.firstIndex(of: "--start")! + 1]))
                let upper = try #require(WorkClock.parseAbsolute(args[args.firstIndex(of: "--end")! + 1]))
                #expect(upper.timeIntervalSince(lower) <= 119 * 86400)
                if lower <= since && since < upper { covered = true }
            }
            #expect(covered)
        }
    }
}

@Test func cancelConfirmationReturnsToEditingWithoutAuthorizingSubmission() throws {
    let snap = try exampleConfirmation()
    var machine = OvertimeSubmissionStateMachine()
    _ = try machine.requestConfirmation(
        draft: snap.draft, schema: snap.schema, forecast: snap.forecast, rule: .fallback,
        account: makeDemoAccount(), deptID: snap.deptID, month: snap.month, generation: 1, history: snap.history
    ).get()
    machine.cancelConfirmation()
    #expect(machine.state == .idle)
    #expect(machine.beginSubmit() == .failure(.confirmationRequired))
}

@Test func matchingPendingVerificationKeepsAcceptedIntervalLocked() async throws {
    let snap = try exampleConfirmation(), account = try makeDemoAccount()
    let since = try #require(WorkClock.parseAbsolute("2026-05-31T23:59:00+08:00"))
    let runner = MockCommandRunner { args, _ in
        if args.contains("detail") { return try loadOvertimeFixture("detail-applied.json") }
        if args.contains("list-initiated") {
            return Data(#"{"result":{"processInstanceList":[{"processInstanceId":"INST-DEMO-001","processInstanceStatus":"RUNNING"}],"hasMore":false}}"#.utf8)
        }
        throw DingTalkError.timeout
    }
    let service = OvertimeService(runner: runner, now: { since })
    let id = try await service.submitConfirmed(
        for: account, processCode: snap.processCode, deptID: snap.deptID, confirmation: snap)
    #expect(id == nil)
    let h = await service.fetchAppliedRecords(
        for: account, processCode: snap.processCode, monthStartISO: "2026-06-01T00:00:00+08:00",
        monthEndISO: "2026-06-30T23:59:59+08:00", verifyPending: true)
    #expect(h.records.map(\.status) == ["SUBMITTED"])
    await #expect(throws: OvertimeValidationError.self) {
        _ = try await service.submitConfirmed(
            for: account, processCode: snap.processCode, deptID: snap.deptID, confirmation: snap)
    }
}

@Test func structuredReceiptControlsReservationAndRetry() async throws {
    let cases = try #require(
        try JSONSerialization.jsonObject(with: loadOvertimeFixture("receipt-cases.json")) as? [String: [Any]])
    let account = try makeDemoAccount(), snap = try exampleConfirmation()
    for (expected, group) in cases {
        for receipt in group {
            let data = try (receipt as? String).map { Data($0.utf8) } ?? JSONSerialization.data(withJSONObject: receipt)
            for success in [true, false] {
                let runner = MockCommandRunner { args, _ in
                    try DingTalk.commandOutput(
                        args, success: success, stdout: data, stderr: Data("PermissionDenied".utf8))
                }
                let service = OvertimeService(runner: runner)
                func submit() async throws -> String? {
                    try await service.submitConfirmed(
                        for: account, processCode: snap.processCode, deptID: snap.deptID, confirmation: snap)
                }
                switch expected {
                case "pending": #expect(try await submit() == nil)
                case "rejected": await #expect(throws: OvertimeValidationError.self) { _ = try await submit() }
                case "submitted": #expect(try await submit() == "synthetic")
                default: Issue.record("Unexpected fixture group")
                }
                await #expect(throws: OvertimeValidationError.self) { _ = try await submit() }
                let attempts = await runner.commands().filter { $0.contains("create-instance") }.count
                #expect(attempts == (expected == "rejected" ? 2 : 1))
            }
        }
    }
    let args = ["oa", "approval", "create-instance"]
    let invalid = Data(#"{"code":"InvalidParameter"}"#.utf8)
    #expect(try DingTalk.commandOutput(args, success: false, stdout: Data(), stderr: invalid) == invalid)

    for payload in [
        #"{"success":true,"result":{"instance_id":"INST-SNAKE-1"}}"#,
        #"{"ok":true,"data":{"process_instance_id":"INST-SNAKE-2"}}"#,
        #"{"success":true,"result":[{"instanceId":"INST-ARRAY-1"}]}"#,
        #"{"success":true,"result":{"data":{"processInstanceId":"INST-NESTED-1"}}}"#,
        #"{"ok":true,"data":{"result":{"instance_id":"INST-NESTED-2"}}}"#,
        #"{"ok":true,"data":[{"process_instance_id":"INST-ARRAY-2"}]}"#,
    ] {
        #expect(OvertimeResponse.createdInstanceID(Data(payload.utf8)) != nil)
    }
    #expect(OvertimeResponse.createdInstanceID(Data(#"{"success":true,"result":{"id":"bare-id"}}"#.utf8)) == nil)
}

@Test func overtimePreviewRestoresOnlyActiveIntervalsForThisAccountMonthAndTemplate() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = RecordsDatabase(url: dir.appending(path: "records.sqlite3"))
    let rule = try #require(OvertimeResponse.overtimeRule(loadOvertimeFixture("rule-enterprise.json")))
    let template = OvertimeTemplate(processCode: "work", name: "工作日加班", source: .attendance,
                                    submitUrl: "https://example.org/never-cache")
    let day = "2026-06-10"
    let start = try #require(WorkClock.date("18:00", on: day))
    let end = try #require(WorkClock.date("20:00", on: day))
    let item = AppliedOvertimeRecord(start: start, end: end, instanceID: "known", status: "RUNNING")
    let other = AppliedOvertimeRecord(start: start, end: end, instanceID: "other", status: "RUNNING")
    try db.saveOvertimePreview(accountID: "org:me", rule: rule, template: template)
    try db.saveOvertimePreview(accountID: "org:me", rule: .fallback, template: nil)
    try db.recordApplications(accountID: "org:me", processCode: "work", records: [item], inactiveIDs: [])
    try db.recordApplications(accountID: "org:me", processCode: "rest", records: [other], inactiveIDs: [])
    let reopened = RecordsDatabase(url: db.url)
    let preview = try reopened.overtimePreview(accountID: "org:me", month: "2026-06", processCode: nil)
    #expect(preview.rule == rule && preview.templateName == template.name && preview.records == [item])
    let switched = try db.overtimePreview(accountID: "org:me", month: "2026-06", processCode: "rest")
    #expect(switched.templateName == nil && switched.records == [other])
    #expect(try db.overtimePreview(accountID: "org:me", month: "2026-05", processCode: nil).records.isEmpty)
    let different = try db.overtimePreview(accountID: "org:other", month: "2026-06", processCode: nil)
    #expect(different.rule == .fallback && different.templateName == nil && different.records.isEmpty)
    try db.recordApplications(accountID: "org:me", processCode: "work", records: [], inactiveIDs: ["known"])
    #expect(try db.overtimePreview(accountID: "org:me", month: "2026-06", processCode: nil).records.isEmpty)
    #expect(try Data(contentsOf: db.url).range(of: Data("never-cache".utf8)) == nil)
}

@Test func sqliteMigratesLedgerOnceAndKeepsRevocationsReadOnly() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = RecordsDatabase(url: dir.appending(path: "records.sqlite3"))
    let legacy = dir.appending(path: "submissions.json")
    let account = try makeDemoAccount(), snap = try exampleConfirmation()
    let runner = MockCommandRunner { _, _ in Data(#"{"instanceId":"receipt-01"}"#.utf8) }
    let old = OvertimeService(runner: runner, ledgerURL: legacy)
    _ = try await old.submitConfirmed(for: account, processCode: snap.processCode,
                                      deptID: snap.deptID, confirmation: snap)
    let revoked = MockCommandRunner { _, _ in
        Data(#"{"result":{"processInstanceList":[{"processInstanceId":"receipt-01","status":"REVOKED"}],"hasMore":false}}"#.utf8)
    }
    let migrated = OvertimeService(runner: revoked, ledgerURL: legacy, database: db)
    #expect(try db.applications(accountID: account.id, month: "2026-06").first?.status == "SUBMITTED")
    await #expect(throws: OvertimeValidationError.self) {
        _ = try await migrated.submitConfirmed(for: account, processCode: snap.processCode,
                                               deptID: snap.deptID, confirmation: snap)
    }
    #expect(await revoked.commands().isEmpty)
    let h = await migrated.fetchAppliedRecords(for: account, processCode: snap.processCode,
        monthStartISO: "2026-06-01T00:00:00+08:00", monthEndISO: "2026-06-30T23:59:59+08:00")
    #expect(h.conflict(snap.draft) == nil)
    _ = OvertimeService(runner: revoked, ledgerURL: legacy, database: db)
    #expect(try db.submissions()?.rows.isEmpty == true)
    #expect(try db.applications(accountID: account.id, month: "2026-06").map(\.status) == ["INACTIVE"])
    #expect(try db.applications(accountID: "other:me", month: "2026-06").isEmpty)
    #expect(try db.applications(accountID: account.id, month: "2026-07").isEmpty)
}

@Test func sqliteReservesBeforeDispatchAndReconcilesWithoutStoringFormData() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = RecordsDatabase(url: dir.appending(path: "records.sqlite3"))
    let account = try makeDemoAccount(), snap = try exampleConfirmation()
    let runner = MockCommandRunner { args, _ in
        if args.contains("create-instance") {
            let local = try db.applications(accountID: account.id, month: "2026-06")
            #expect(local.count == 1 && local.first?.status == "PENDING")
            #expect(local.first?.instanceID == "")
            throw DingTalkError.timeout
        }
        if args.contains("detail") { return try loadOvertimeFixture("detail-applied.json") }
        return Data(#"{"result":{"processInstanceList":[{"processInstanceId":"INST-DEMO-001","status":"RUNNING"}],"hasMore":false}}"#.utf8)
    }
    let service = OvertimeService(runner: runner, database: db)
    let staleRunner = MockCommandRunner { _, _ in Data() }
    let stale = OvertimeService(runner: staleRunner, database: db)
    let receipt = try await service.submitConfirmed(for: account, processCode: snap.processCode,
                                                    deptID: snap.deptID, confirmation: snap)
    #expect(receipt == nil)
    await #expect(throws: OvertimeValidationError.self) {
        _ = try await stale.submitConfirmed(for: account, processCode: snap.processCode,
                                            deptID: snap.deptID, confirmation: snap)
    }
    #expect(await staleRunner.commands().isEmpty)
    let restarted = OvertimeService(runner: runner, database: db)
    for _ in 0..<2 {
        let history = await restarted.fetchAppliedRecords(for: account, processCode: snap.processCode,
            monthStartISO: "2026-06-01T00:00:00+08:00", monthEndISO: "2026-06-30T23:59:59+08:00")
        #expect(history.conflict(snap.draft) != nil)
    }
    let local = try db.applications(accountID: account.id, month: "2026-06")
    #expect(local.count == 1 && local.first?.status == "RUNNING")
    #expect(local.first?.instanceID == "INST-DEMO-001" && local.first?.title == nil)
    let raw = try Data(contentsOf: db.url)
    #expect(raw.range(of: Data(snap.reason.utf8)) == nil)
    #expect(raw.range(of: Data("合成组".utf8)) == nil)

    let invalid = RecordsDatabase(url: db.url.appending(path: "unwritable"))
    let never = MockCommandRunner { _, _ in Data() }
    let blocked = OvertimeService(runner: never, database: invalid)
    await #expect(throws: OvertimeValidationError.self) {
        _ = try await blocked.submitConfirmed(for: account, processCode: snap.processCode,
                                              deptID: snap.deptID, confirmation: snap)
    }
    #expect(await never.commands().isEmpty)
}

@Test func forecastSerializationAndKeyIgnoreNonRoutingFields() throws {
    let base = try OvertimeResponse.formSchema(
        loadOvertimeFixture("schema-classic.json"),
        fallbackProcessCode: "PROC-DEMO-OT-CLASSIC"
    )
    let schema = OvertimeFormSchema(
        processCode: base.processCode,
        name: base.name,
        supportLevel: base.supportLevel,
        dateRange: base.dateRange,
        selectFields: base.selectFields + [
            OvertimeSelectField(id: "opt_s1", label: "可选分类", required: false, options: ["甲", "乙"])
        ],
        reasonField: base.reasonField,
        extraTextFields: base.extraTextFields + [
            OvertimeTextFieldSpec(id: "req_t1", label: "必填补充文本", required: true, isMultiline: false)
        ]
    )
    let draftA = OvertimeDraft(
        day: "2026-06-10",
        startText: "2026-06-10 18:05:12",
        endText: "2026-06-10 19:45:59",
        selectValues: ["是否法定假日": "否", "加班核算方式": "申请调休", "可选分类": "甲"],
        extraTextValues: ["多人加班": "合成组", "必填补充文本": "补充A"],
        reason: "合成原因A"
    )
    let draftB = OvertimeDraft(
        day: "2026-06-10",
        startText: "2026-06-10 18:05:45",
        endText: "2026-06-10 19:45:01",
        selectValues: ["是否法定假日": "否", "加班核算方式": "申请调休", "可选分类": "甲"],
        extraTextValues: ["多人加班": "另一组", "必填补充文本": "补充B"],
        reason: "合成原因B"
    )
    let forecastJSON = try OvertimeSerializer.serializeFormValues(draft: draftA, schema: schema, forForecast: true)
    let forecastMap = try #require(try JSONSerialization.jsonObject(with: Data(forecastJSON.utf8)) as? [String: String])
    #expect(forecastMap["加班原因"] == OvertimeSerializer.forecastPlaceholderReason)
    #expect(forecastMap["可选分类"] == "甲")
    #expect(forecastMap["多人加班"] == nil)
    #expect(forecastMap["必填补充文本"] == nil)
    #expect(forecastMap["是否法定假日"] == "否")
    #expect(forecastMap["加班核算方式"] == "申请调休")

    let keyA = try #require(OvertimeSerializer.forecastKey(accountID: "corp_demo:user_demo", deptID: "900101", draft: draftA, schema: schema))
    let keyB = try #require(OvertimeSerializer.forecastKey(accountID: "corp_demo:user_demo", deptID: "900101", draft: draftB, schema: schema))
    #expect(keyA == keyB)

    var changedOptionalSelect = draftB
    changedOptionalSelect.selectValues["可选分类"] = "乙"
    #expect(OvertimeSerializer.forecastKey(accountID: "corp_demo:user_demo", deptID: "900101", draft: changedOptionalSelect, schema: schema) != keyA)

    var changedMinute = draftB
    changedMinute.endText = "2026-06-10 19:46"
    #expect(OvertimeSerializer.forecastKey(accountID: "corp_demo:user_demo", deptID: "900101", draft: changedMinute, schema: schema) != keyA)

    var changedRequiredSelect = draftB
    changedRequiredSelect.selectValues["是否法定假日"] = "是"
    #expect(OvertimeSerializer.forecastKey(accountID: "corp_demo:user_demo", deptID: "900101", draft: changedRequiredSelect, schema: schema) != keyA)

    #expect(OvertimeSerializer.forecastKey(accountID: "corp_demo:user_demo", deptID: "900102", draft: draftB, schema: schema) != keyA)

    let otherTemplate = OvertimeFormSchema(
        processCode: "PROC-OTHER",
        name: schema.name,
        supportLevel: schema.supportLevel,
        dateRange: schema.dateRange,
        selectFields: schema.selectFields,
        reasonField: schema.reasonField,
        extraTextFields: schema.extraTextFields
    )
    #expect(OvertimeSerializer.forecastKey(accountID: "corp_demo:user_demo", deptID: "900101", draft: draftB, schema: otherTemplate) != keyA)
}

@Test func ledgerMergeIsolatesMonthsAndRoutesBoundaryRecords() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = RecordsDatabase(url: dir.appending(path: "records.sqlite3"))
    let account = try makeDemoAccount()
    let juneSnap = try exampleConfirmation()
    let julyRunner = MockCommandRunner { args, _ in
        if args.contains("create-instance") {
            return Data(#"{"instanceId":"INST-JUNE-01"}"#.utf8)
        }
        return Data(#"{"result":{"processInstanceList":[],"hasMore":false}}"#.utf8)
    }
    let service = OvertimeService(runner: julyRunner, database: db)
    _ = try await service.submitConfirmed(
        for: account, processCode: juneSnap.processCode, deptID: juneSnap.deptID, confirmation: juneSnap
    )
    // Query July: June entry must not leak into July's records (and state stays verifiedEmpty).
    let july = await service.fetchAppliedRecords(
        for: account,
        processCode: juneSnap.processCode,
        monthStartISO: "2026-07-01T00:00:00+08:00",
        monthEndISO: "2026-07-31T23:59:59+08:00"
    )
    #expect(july.records.isEmpty)
    #expect(july.boundaryRecords.isEmpty)
    #expect(july.state == .verifiedEmpty)
}

@Test func overtimePreviewTreatsEmptyProcessCodeAsSavedTemplate() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = RecordsDatabase(url: dir.appending(path: "records.sqlite3"))
    let rule = try #require(OvertimeResponse.overtimeRule(loadOvertimeFixture("rule-enterprise.json")))
    let template = OvertimeTemplate(processCode: "work", name: "工作日加班", source: .attendance, submitUrl: nil)
    let start = try #require(WorkClock.date("18:00", on: "2026-06-10"))
    let end = try #require(WorkClock.date("20:00", on: "2026-06-10"))
    let workItem = AppliedOvertimeRecord(start: start, end: end, instanceID: "w1", status: "RUNNING")
    let restItem = AppliedOvertimeRecord(start: start, end: end, instanceID: "r1", status: "RUNNING")
    try db.saveOvertimePreview(accountID: "org:me", rule: rule, template: template)
    try db.recordApplications(accountID: "org:me", processCode: "work", records: [workItem], inactiveIDs: [])
    try db.recordApplications(accountID: "org:me", processCode: "rest", records: [restItem], inactiveIDs: [])

    let preview = try db.overtimePreview(accountID: "org:me", month: "2026-06", processCode: "")
    #expect(preview.templateName == "工作日加班")
    #expect(preview.records == [workItem])
}
