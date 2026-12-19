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

    // Final fallback to "-1"
    let failingRunner = MockCommandRunner { _, _ in throw DingTalkError.commandFailed }
    let failingService = OvertimeService(runner: failingRunner)
    #expect(await failingService.fetchDeptID(for: account) == "-1")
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
        draft: draft, schema: classic, forecast: forecastSelfSelect, rule: .fallback
    ) == .failure(.requiredSelfSelectNotSupported))

    // Valid confirmation request
    let confirmResult = machine.requestConfirmation(
        draft: draft, schema: classic, forecast: forecastOK, rule: .fallback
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
        draft: draft, schema: classic, forecast: forecastOK, rule: .fallback
    )
    guard case let .success(confirmation) = machine.beginSubmit() else {
        Issue.record("Expected beginSubmit to succeed from awaitingConfirmation")
        return
    }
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
        plannedEnd: try #require(WorkClock.date("18:00", on: dayNoise))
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
        plannedEnd: try #require(WorkClock.date("18:05", on: dayValid))
    )

    let today = "2026-06-12"
    var snapToday = Snapshot(accountID: account.id, day: today)
    snapToday.schedule = .work(Shift(
        start: try #require(WorkClock.date("09:00", on: today)),
        end: try #require(WorkClock.date("18:00", on: today)),
        adjustedEnd: try #require(WorkClock.date("18:10", on: today)),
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
    let badConfirm = OvertimeSubmissionConfirmation(
        day: "2026-06-10",
        startText: "2026-06-10 18:05",
        endText: "2026-06-10 19:45",
        roundedHoursText: "1.5h",
        reason: "正常理由",
        formValuesJSON: #"{"加班原因":"（预演占位）"}"#,
        summaryText: ""
    )
    await #expect(throws: OvertimeValidationError.emptyReason) {
        _ = try await service.submitConfirmed(
            for: account,
            processCode: "PROC-DEMO-OT-CLASSIC",
            deptID: "900101",
            confirmation: badConfirm
        )
    }
    #expect(await runner.commands().isEmpty)
}
