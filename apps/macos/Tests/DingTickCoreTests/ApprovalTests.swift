import Foundation
import Testing
@testable import DingTickCore

private actor MockApprovalRunner: DingTalkCommandRunner {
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

private var approvalsFixturesRoot: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "spec/fixtures/approvals")
}

private func loadApprovalFixture(_ name: String) throws -> Data {
    try Data(contentsOf: approvalsFixturesRoot.appending(path: name))
}

@Test func approvalListSubmittedParsesTimestampsPreviewsAndFiltersUnsafeURL() throws {
    let page = try ApprovalResponse.page(loadApprovalFixture("list-submitted.json"), page: 1)
    #expect(page.hasMore == true)
    #expect(page.page == 1)
    #expect(page.items.count == 2)

    let first = page.items[0]
    #expect(first.id == "INST-DEMO-SUB-001")
    #expect(first.instanceID == "INST-DEMO-SUB-001")
    #expect(first.title == "张演示提交的加班申请")
    #expect(first.status == "COMPLETED")
    #expect(first.createTimeMs == 1_781_100_000_000)
    #expect(first.endTimeMs == 1_781_110_800_000)
    #expect(first.previewLines.count == 5)
    #expect(first.previewLines[2] == "加班原因:版本发布&联调")
    #expect(first.url == "https://aflow.dingtalk.com/dingtalk/mobile/homepage.htm?corpid=corp_demo&procInstId=INST-DEMO-SUB-001#approval")

    let second = page.items[1]
    #expect(second.createTimeMs == 1_781_200_000_000)
    #expect(second.endTimeMs == nil)
    #expect(second.previewLines == ["请假类型:年假", "时长:1天"])
    #expect(second.url == nil)

    #expect(ApprovalResponse.sanitizeApprovalURL("https://dingtalk.com@evil.example/x") == nil)
    #expect(ApprovalResponse.sanitizeApprovalURL("https://evil.example/dingtalk.com") == nil)
    #expect(ApprovalResponse.sanitizeApprovalURL("dingtalk://dingtalkclient/action/openapp") != nil)
}

@Test func approvalListExecutedAcceptsDingOpenErrcodeZeroAndBuildsCompositeKeys() throws {
    let page = try ApprovalResponse.page(loadApprovalFixture("list-executed.json"), page: 1)
    #expect(page.hasMore == false)
    #expect(page.items.count == 2)
    #expect(page.items[0].id == "INST-DEMO-EXE-001:10001")
    #expect(page.items[1].id == "INST-DEMO-EXE-001:10002")
    #expect(page.items[0].instanceID == page.items[1].instanceID)
}

@Test func approvalDetailCompleteFlattensTableMasksAttachmentsAndCountsCC() throws {
    let detail = try ApprovalResponse.detail(
        loadApprovalFixture("detail-complete.json"),
        fallbackInstanceID: "INST-DEMO-SUB-001"
    )
    #expect(detail.instanceID == "INST-DEMO-SUB-001")
    #expect(detail.businessID == "202606101830000001")
    #expect(detail.originatorDeptName == "研发组")
    #expect(detail.title == nil)
    #expect(detail.status == "COMPLETED")
    #expect(detail.result == "agree")

    #expect(detail.formFields.count == 5)
    #expect(detail.formFields[0].groupTitle == "明细")
    #expect(detail.formFields[0].value == "2026-06-10 18:30 – 2026-06-10 20:30")
    #expect(detail.formFields[1].label == "加班核算方式")
    #expect(detail.formFields[1].value == "申请调休")
    #expect(detail.formFields[2].value == "版本发布联调")
    #expect(detail.formFields[3].label == "申请人签字")
    #expect(detail.formFields[3].value == "已签字")
    #expect(detail.formFields[4].label == "现场图片")
    #expect(detail.formFields[4].value == "共 2 项图片")

    #expect(detail.operationRecords.count == 3)
    #expect(detail.operationRecords[1].remark == "同意调休")
    #expect(detail.operationRecords[1].ccCount == 0)
    #expect(detail.operationRecords[2].ccCount == 2)

    #expect(detail.tasks.count == 2)
    #expect(detail.tasks[0].status == "COMPLETED")
    #expect(detail.tasks[1].status == "RUNNING")
}

@Test func approvalDetailRefusedPreservesRefuseResult() throws {
    let detail = try ApprovalResponse.detail(
        loadApprovalFixture("detail-refused.json"),
        fallbackInstanceID: "INST-DEMO-REF-001"
    )
    #expect(detail.status == "COMPLETED")
    #expect(detail.result == "refuse")
    #expect(detail.businessID == "202606110900000002")
    #expect(detail.formFields.count == 1)
    #expect(detail.operationRecords.first?.operationResult == "REFUSE")
    #expect(detail.operationRecords.first?.remark == "项目上线期间暂缓")
    #expect(detail.tasks.isEmpty)
}

@Test func approvalServiceBuildsExpectedCLIFlagsPerCategory() async throws {
    let submittedData = try loadApprovalFixture("list-submitted.json")
    let runner = MockApprovalRunner { _, _ in submittedData }
    let service = ApprovalService(runner: runner)
    let account = Account(id: "corp_demo:user_demo", organization: "示例公司", name: "张演示")!

    _ = try await service.list(
        for: account,
        query: ApprovalListQuery(category: .submitted, page: 2, limit: 20, query: "加班", status: "COMPLETED", unreadOnly: true)
    )
    _ = try await service.list(
        for: account,
        query: ApprovalListQuery(category: .pending, page: 1, limit: 20, query: "请假", status: "RUNNING", unreadOnly: true)
    )
    _ = try await service.list(
        for: account,
        query: ApprovalListQuery(category: .executed, page: 1, limit: 20, query: nil, status: "RUNNING", unreadOnly: false)
    )
    _ = try await service.list(
        for: account,
        query: ApprovalListQuery(category: .cc, page: 1, limit: 20, query: "发布", status: "COMPLETED", unreadOnly: true)
    )

    let cmds = await runner.commands()
    #expect(cmds.count == 4)
    #expect(cmds[0] == [
        "--profile", "corp_demo:user_demo", "oa", "approval", "list-submitted",
        "--limit", "20", "--page", "2", "--query", "加班", "--process-instance-status", "COMPLETED", "--format", "json",
    ])
    #expect(cmds[1] == [
        "--profile", "corp_demo:user_demo", "oa", "approval", "list-pending",
        "--limit", "20", "--page", "1", "--query", "请假", "--format", "json",
    ])
    #expect(cmds[2] == [
        "--profile", "corp_demo:user_demo", "oa", "approval", "list-executed",
        "--limit", "20", "--page", "1", "--process-instance-status", "RUNNING", "--format", "json",
    ])
    #expect(cmds[3] == [
        "--profile", "corp_demo:user_demo", "oa", "approval", "list-cc",
        "--limit", "20", "--page", "1", "--query", "发布", "--unread-only", "--format", "json",
    ])
}

@Test func approvalDetailAndSanitizerHardening() throws {
    // Reject empty-authority dingtalk:// URLs
    #expect(ApprovalResponse.sanitizeApprovalURL("dingtalk:///evil") == nil)
    #expect(ApprovalResponse.sanitizeApprovalURL("dingtalk://?url=https://evil.example") == nil)

    // Reject explicit result: null or empty object
    #expect(throws: DingTalkError.self) {
        _ = try ApprovalResponse.detail(Data(#"{"success":true,"result":null}"#.utf8), fallbackInstanceID: "INST-1")
    }
    #expect(throws: DingTalkError.self) {
        _ = try ApprovalResponse.detail(Data(#"{}"#.utf8), fallbackInstanceID: "INST-1")
    }

    // Parse ISO strings, epoch seconds, reject 0 and huge floats without trapping, and expand untyped TableField
    let payload = #"""
    {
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
          {
            "showName": "提交",
            "type": "START_PROCESS_INSTANCE",
            "result": "NONE",
            "date": 1e25
          },
          {
            "showName": "完成",
            "type": "FINISH_PROCESS_INSTANCE",
            "result": "NONE",
            "date": 0
          }
        ]
      }
    }
    """#
    let detail = try ApprovalResponse.detail(Data(payload.utf8), fallbackInstanceID: "INST-HARD-1")
    #expect(detail.createTimeMs != nil)
    #expect(detail.finishTimeMs == 1_781_089_200_000)
    #expect(detail.operationRecords.count == 2)
    #expect(detail.operationRecords[0].dateMs == nil)
    #expect(detail.operationRecords[1].dateMs == nil)
    #expect(detail.formFields.count == 1)
    #expect(detail.formFields[0].groupTitle == "加班明细")
    #expect(detail.formFields[0].value == "2026-06-10 18:30")

    // Deeply nested table recursion must terminate cleanly
    var nested = #"[{"name":"叶","value":"ok"}]"#
    for _ in 0..<20 {
        let escaped = nested.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        nested = #"[{"componentType":"TableField","name":"层","value":"[\#(escaped)]"}]"#
    }
    let wrapped = #"{"result":{"status":"RUNNING","formValueVOS":\#(nested)}}"#
    let deep = try ApprovalResponse.detail(Data(wrapped.utf8), fallbackInstanceID: "INST-DEEP")
    #expect(deep.formFields.isEmpty)
}
