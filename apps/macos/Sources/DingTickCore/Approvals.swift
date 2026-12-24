import Foundation

public enum ApprovalCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case submitted
    case pending
    case executed
    case cc

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .submitted: "我发起的"
        case .pending: "待我审批"
        case .executed: "我已处理"
        case .cc: "抄送我的"
        }
    }

    public var cliSubcommand: String {
        switch self {
        case .submitted: "list-submitted"
        case .pending: "list-pending"
        case .executed: "list-executed"
        case .cc: "list-cc"
        }
    }

    public var supportsStatusFilter: Bool {
        self == .submitted || self == .executed
    }

    public var supportsUnreadOnly: Bool {
        self == .cc
    }
}

public struct ApprovalListQuery: Equatable, Sendable {
    public var category: ApprovalCategory
    public var page: Int
    public var limit: Int
    public var query: String?
    public var status: String?
    public var unreadOnly: Bool

    public init(
        category: ApprovalCategory,
        page: Int = 1,
        limit: Int = 20,
        query: String? = nil,
        status: String? = nil,
        unreadOnly: Bool = false
    ) {
        self.category = category
        self.page = max(1, page)
        self.limit = min(100, max(1, limit))
        self.query = query
        self.status = status
        self.unreadOnly = unreadOnly
    }
}

public struct ApprovalSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let instanceID: String
    public let taskID: String?
    public let activityID: String?
    public let title: String
    public let status: String
    public let result: String?
    public let originatorID: String
    public let originatorName: String
    public let createTimeMs: Int64?
    public let endTimeMs: Int64?
    public let previewLines: [String]
    public let url: String?

    public init(
        id: String,
        instanceID: String,
        taskID: String? = nil,
        activityID: String? = nil,
        title: String,
        status: String,
        result: String? = nil,
        originatorID: String = "",
        originatorName: String = "",
        createTimeMs: Int64? = nil,
        endTimeMs: Int64? = nil,
        previewLines: [String] = [],
        url: String? = nil
    ) {
        self.id = id
        self.instanceID = instanceID
        self.taskID = taskID
        self.activityID = activityID
        self.title = title
        self.status = status
        self.result = result
        self.originatorID = originatorID
        self.originatorName = originatorName
        self.createTimeMs = createTimeMs
        self.endTimeMs = endTimeMs
        self.previewLines = previewLines
        self.url = url
    }
}

public struct ApprovalPage: Codable, Equatable, Sendable {
    public let items: [ApprovalSummary]
    public let hasMore: Bool
    public let page: Int

    public init(items: [ApprovalSummary], hasMore: Bool, page: Int) {
        self.items = items
        self.hasMore = hasMore
        self.page = page
    }
}

public struct ApprovalFormField: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let value: String
    public let componentType: String
    public let groupTitle: String?

    public init(
        id: String,
        label: String,
        value: String,
        componentType: String,
        groupTitle: String? = nil
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.componentType = componentType
        self.groupTitle = groupTitle
    }
}

public struct ApprovalOperationRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let showName: String
    public let operationType: String
    public let operationResult: String
    public let remark: String?
    public let dateMs: Int64?
    public let userID: String?
    public let ccCount: Int

    public init(
        id: String,
        showName: String,
        operationType: String,
        operationResult: String,
        remark: String? = nil,
        dateMs: Int64? = nil,
        userID: String? = nil,
        ccCount: Int = 0
    ) {
        self.id = id
        self.showName = showName
        self.operationType = operationType
        self.operationResult = operationResult
        self.remark = remark
        self.dateMs = dateMs
        self.userID = userID
        self.ccCount = ccCount
    }
}

public struct ApprovalTaskItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let taskID: String
    public let userID: String?
    public let status: String
    public let result: String

    public init(taskID: String, userID: String? = nil, status: String, result: String) {
        self.id = taskID
        self.taskID = taskID
        self.userID = userID
        self.status = status
        self.result = result
    }
}

public struct ApprovalDetail: Codable, Equatable, Sendable {
    public let instanceID: String
    public let businessID: String?
    public let processCode: String?
    public let title: String?
    public let status: String
    public let result: String?
    public let originatorUserID: String?
    public let originatorDeptName: String?
    public let createTimeMs: Int64?
    public let finishTimeMs: Int64?
    public let formFields: [ApprovalFormField]
    public let operationRecords: [ApprovalOperationRecord]
    public let tasks: [ApprovalTaskItem]

    public init(
        instanceID: String,
        businessID: String? = nil,
        processCode: String? = nil,
        title: String? = nil,
        status: String,
        result: String? = nil,
        originatorUserID: String? = nil,
        originatorDeptName: String? = nil,
        createTimeMs: Int64? = nil,
        finishTimeMs: Int64? = nil,
        formFields: [ApprovalFormField] = [],
        operationRecords: [ApprovalOperationRecord] = [],
        tasks: [ApprovalTaskItem] = []
    ) {
        self.instanceID = instanceID
        self.businessID = businessID
        self.processCode = processCode
        self.title = title
        self.status = status
        self.result = result
        self.originatorUserID = originatorUserID
        self.originatorDeptName = originatorDeptName
        self.createTimeMs = createTimeMs
        self.finishTimeMs = finishTimeMs
        self.formFields = formFields
        self.operationRecords = operationRecords
        self.tasks = tasks
    }
}

public enum ApprovalResponse {
    private typealias Object = [String: Any]

    public static func sanitizeApprovalURL(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= 2048
        else { return nil }
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || "\"'<>`\\".unicodeScalars.contains(scalar)
            {
                return nil
            }
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("dingtalk://") {
            let afterScheme = String(lower.dropFirst("dingtalk://".count))
            let authority = afterScheme.split(
                maxSplits: 1,
                omittingEmptySubsequences: false,
                whereSeparator: { $0 == "/" || $0 == "?" || $0 == "#" }
            ).first ?? ""
            guard !authority.isEmpty, !authority.contains("@") else { return nil }
            return trimmed
        }
        guard lower.hasPrefix("https://"),
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              let host = components.host?.lowercased(),
              !host.isEmpty
        else { return nil }
        guard host == "dingtalk.com" || host.hasSuffix(".dingtalk.com") else { return nil }
        return trimmed
    }

    public static func parsePreviewLines(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        var normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if let brRegex = try? NSRegularExpression(pattern: "<br\\s*/?>", options: [.caseInsensitive]) {
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            normalized = brRegex.stringByReplacingMatches(in: normalized, options: [], range: range, withTemplate: "\n")
        }
        let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: [])
        let lines = normalized.components(separatedBy: "\n").compactMap { segment -> String? in
            var line = segment
            if let tagRegex {
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                line = tagRegex.stringByReplacingMatches(in: line, options: [], range: range, withTemplate: "")
            }
            line = decodeHTMLEntities(line).trimmingCharacters(in: .whitespacesAndNewlines)
            return line.isEmpty ? nil : line
        }
        return Array(lines.prefix(8))
    }

    public static func page(_ data: Data, page: Int) throws -> ApprovalPage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              !Response.hasBusinessError(data)
        else {
            throw DingTalkError.unexpectedResponse
        }
        let container = root["result"] as? Object ?? root["data"] as? Object
        let rawList: [Any]
        let hasMore: Bool
        if let container {
            rawList = (container["values"] ?? container["list"] ?? container["items"] ?? []) as? [Any] ?? []
            hasMore = boolValue(container["hasMore"]) ?? false
        } else if let direct = root["result"] as? [Any] {
            rawList = direct
            hasMore = false
        } else {
            throw DingTalkError.unexpectedResponse
        }

        let items = rawList.compactMap { entry -> ApprovalSummary? in
            guard let row = entry as? Object else { return nil }
            guard let instanceID = nonEmptyString(row["processInstanceId"] ?? row["instanceId"] ?? row["id"]) else {
                return nil
            }
            let taskID = nonEmptyString(row["taskId"])
            let activityID = nonEmptyString(row["activityId"])
            let id = taskID.map { "\(instanceID):\($0)" } ?? instanceID
            let originatorID = nonEmptyString(row["originatorId"] ?? row["originatorUserId"]) ?? ""
            let originatorName = nonEmptyString(row["originatorName"]) ?? originatorID
            let title = nonEmptyString(row["title"] ?? row["processInstanceTitle"]) ?? "审批单"
            let status = (nonEmptyString(row["status"] ?? row["processInstanceStatus"]) ?? "UNKNOWN").uppercased()
            let result = nonEmptyString(row["processInstanceResult"] ?? row["result"])?.lowercased()
            let createTimeMs = parseEpochMs(row["processCreateTime"] ?? row["createTime"])
            let endTimeMs = parseEpochMs(row["processEndTime"] ?? row["finishTime"] ?? row["endTime"])
            let previewLines = parsePreviewLines(nonEmptyString(row["formMassage"] ?? row["formMessage"]))
            let url = sanitizeApprovalURL(nonEmptyString(row["url"]))
            return ApprovalSummary(
                id: id,
                instanceID: instanceID,
                taskID: taskID,
                activityID: activityID,
                title: title,
                status: status,
                result: result,
                originatorID: originatorID,
                originatorName: originatorName,
                createTimeMs: createTimeMs,
                endTimeMs: endTimeMs,
                previewLines: previewLines,
                url: url
            )
        }
        return ApprovalPage(items: items, hasMore: hasMore, page: max(1, page))
    }

    public static func detail(_ data: Data, fallbackInstanceID: String) throws -> ApprovalDetail {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              !Response.hasBusinessError(data)
        else {
            throw DingTalkError.unexpectedResponse
        }
        if root["result"] is NSNull || (root["result"] == nil && root["data"] is NSNull) {
            throw DingTalkError.unexpectedResponse
        }
        let obj = root["result"] as? Object ?? root["data"] as? Object ?? root
        let expectedKeys = [
            "status", "processInstanceStatus", "processInstanceId", "instanceId",
            "businessId", "formValueVOS", "formComponentValues", "form_component_values",
            "operationRecords", "tasks",
        ]
        guard expectedKeys.contains(where: { obj[$0] != nil && !(obj[$0] is NSNull) }) else {
            throw DingTalkError.unexpectedResponse
        }
        let instanceID = nonEmptyString(obj["processInstanceId"] ?? obj["instanceId"]) ?? fallbackInstanceID
        let rawTitle = nonEmptyString(obj["processInstanceTitle"] ?? obj["title"])
        let title = (rawTitle == instanceID) ? nil : rawTitle
        let status = (nonEmptyString(obj["status"] ?? obj["processInstanceStatus"]) ?? "UNKNOWN").uppercased()
        let result = nonEmptyString(obj["processInstanceResult"] ?? obj["result"])?.lowercased()

        var formFields: [ApprovalFormField] = []
        if let rawFields = decodeJSON(obj["formValueVOS"] ?? obj["formComponentValues"] ?? obj["form_component_values"]) as? [Any] {
            for (idx, entry) in rawFields.enumerated() {
                guard let field = entry as? Object else { continue }
                appendFormField(field, indexPath: "\(idx)", groupTitle: nil, into: &formFields)
            }
        }

        var operationRecords: [ApprovalOperationRecord] = []
        if let rawOps = obj["operationRecords"] as? [Any] {
            for (idx, entry) in rawOps.enumerated() {
                guard let op = entry as? Object else { continue }
                let opType = (nonEmptyString(op["type"] ?? op["operationType"]) ?? "").uppercased()
                let opResult = (nonEmptyString(op["result"] ?? op["operationResult"]) ?? "NONE").uppercased()
                let dateMs = parseEpochMs(op["date"] ?? op["operationTime"])
                let showName = nonEmptyString(op["showName"]) ?? fallbackOperationTitle(opType)
                let remark = nonEmptyString(op["remark"])
                let userID = nonEmptyString(op["userId"])
                let ccCount: Int = {
                    guard let ccList = op["ccUserIds"] as? [Any] else { return 0 }
                    return ccList.compactMap { nonEmptyString($0) }.count
                }()
                operationRecords.append(
                    ApprovalOperationRecord(
                        id: "\(idx)-\(opType)-\(dateMs ?? 0)",
                        showName: showName,
                        operationType: opType,
                        operationResult: opResult,
                        remark: remark,
                        dateMs: dateMs,
                        userID: userID,
                        ccCount: ccCount
                    )
                )
            }
        }

        var tasks: [ApprovalTaskItem] = []
        if let rawTasks = obj["tasks"] as? [Any] {
            for entry in rawTasks {
                guard let task = entry as? Object,
                      let taskID = nonEmptyString(task["taskId"] ?? task["id"])
                else { continue }
                let userID = nonEmptyString(task["userId"])
                let taskStatus = (nonEmptyString(task["taskStatus"] ?? task["status"]) ?? "UNKNOWN").uppercased()
                let taskResult = (nonEmptyString(task["taskResult"] ?? task["result"]) ?? "NONE").uppercased()
                tasks.append(ApprovalTaskItem(taskID: taskID, userID: userID, status: taskStatus, result: taskResult))
            }
        }

        return ApprovalDetail(
            instanceID: instanceID,
            businessID: nonEmptyString(obj["businessId"]),
            processCode: nonEmptyString(obj["processCode"]),
            title: title,
            status: status,
            result: result,
            originatorUserID: nonEmptyString(obj["originatorUserid"] ?? obj["originatorUserId"]),
            originatorDeptName: nonEmptyString(obj["originatorDeptName"]),
            createTimeMs: parseEpochMs(obj["createTime"] ?? obj["processCreateTime"]),
            finishTimeMs: parseEpochMs(obj["finishTime"] ?? obj["processEndTime"]),
            formFields: formFields,
            operationRecords: operationRecords,
            tasks: tasks
        )
    }

    private static func isUntypedTableFieldValue(_ raw: Any?) -> Bool {
        guard let rows = decodeJSON(raw) as? [Any], !rows.isEmpty else { return false }
        return rows.allSatisfy { row in
            if let rowObj = row as? Object, rowObj["rowValue"] is [Any] {
                return true
            }
            if let cells = row as? [Any], !cells.isEmpty, cells.allSatisfy({ $0 is Object }) {
                return true
            }
            return false
        }
    }

    private static func appendFormField(
        _ field: Object,
        indexPath: String,
        groupTitle: String?,
        into output: inout [ApprovalFormField],
        depth: Int = 0
    ) {
        guard depth < 12 else { return }
        let componentType = nonEmptyString(
            field["componentType"] ?? field["componentName"] ?? field["component_type"] ?? field["key"]
        ) ?? ""
        let rawLabel = field["name"] ?? field["label"]
        let label = formatFieldLabel(rawLabel)
        let rawValue = field["value"]

        if componentType == "TableField"
            || componentType.hasPrefix("TableField-")
            || componentType.hasPrefix("TableField_")
            || (componentType.isEmpty && isUntypedTableFieldValue(rawValue))
        {
            let tableTitle = label.isEmpty ? "明细" : label
            if let rows = decodeJSON(rawValue) as? [Any] {
                for (rowIdx, rowEntry) in rows.enumerated() {
                    let rowGroup = rows.count > 1 ? "\(tableTitle) \(rowIdx + 1)" : tableTitle
                    if let rowObj = rowEntry as? Object, let cells = decodeJSON(rowObj["rowValue"]) as? [Any] {
                        for (cellIdx, cellEntry) in cells.enumerated() {
                            guard let cell = cellEntry as? Object else { continue }
                            appendFormField(cell, indexPath: "\(indexPath)-\(rowIdx)-\(cellIdx)", groupTitle: rowGroup, into: &output, depth: depth + 1)
                        }
                    } else if let cells = rowEntry as? [Any] {
                        for (cellIdx, cellEntry) in cells.enumerated() {
                            guard let cell = cellEntry as? Object else { continue }
                            appendFormField(cell, indexPath: "\(indexPath)-\(rowIdx)-\(cellIdx)", groupTitle: rowGroup, into: &output, depth: depth + 1)
                        }
                    }
                }
            }
            return
        }

        let formattedValue = formatFieldValue(rawValue, componentType: componentType, rawLabel: rawLabel)
        guard !formattedValue.isEmpty else { return }
        output.append(
            ApprovalFormField(
                id: "\(indexPath)-\(componentType)-\(label)",
                label: label.isEmpty ? "字段" : label,
                value: formattedValue,
                componentType: componentType,
                groupTitle: groupTitle
            )
        )
    }

    private static func formatFieldLabel(_ raw: Any?) -> String {
        let decoded = decodeJSON(raw)
        if let list = decoded as? [Any] {
            let parts = list.compactMap { nonEmptyString($0) }
            return parts.joined(separator: " / ")
        }
        return nonEmptyString(decoded) ?? ""
    }

    private static func formatFieldValue(_ raw: Any?, componentType: String, rawLabel: Any?) -> String {
        guard let raw, !(raw is NSNull) else { return "" }
        let typeLower = componentType.lowercased()
        let decoded = decodeJSON(raw)

        if typeLower.contains("signature") {
            return (nonEmptyString(raw) != nil) ? "已签字" : ""
        }

        let isDateRange = componentType == "DDDateRangeField"
            || componentType.hasPrefix("DDDateRangeField-")
            || componentType.hasPrefix("DDDateRangeField_")
            || ((decodeJSON(rawLabel) as? [Any])?.compactMap { nonEmptyString($0) } == ["开始时间", "结束时间"])

        if isDateRange, let list = decoded as? [Any] {
            let parts = list.compactMap { nonEmptyString($0) }
            if parts.count >= 2 { return "\(parts[0]) – \(parts[1])" }
            if let first = parts.first { return first }
            return ""
        }

        if typeLower.contains("photo") || typeLower.contains("image") {
            if let list = decoded as? [Any] {
                let count = list.compactMap { nonEmptyString($0) }.count
                return count > 0 ? "共 \(count) 项图片" : ""
            }
            return nonEmptyString(decoded) != nil ? "共 1 项图片" : ""
        }

        if typeLower.contains("attachment") {
            if let list = decoded as? [Any] {
                let valid = list.filter { !($0 is NSNull) }
                guard !valid.isEmpty else { return "" }
                let names = valid.compactMap { entry -> String? in
                    if let obj = entry as? Object {
                        return nonEmptyString(obj["fileName"] ?? obj["name"])
                    }
                    return nil
                }
                if !names.isEmpty && names.count <= 3 && names.count == valid.count {
                    return names.joined(separator: "、")
                }
                return "共 \(valid.count) 项附件"
            }
            return nonEmptyString(decoded) != nil ? "共 1 项附件" : ""
        }

        if let list = decoded as? [Any] {
            let parts = list.compactMap { item -> String? in
                if let str = nonEmptyString(item) { return str }
                if let obj = item as? Object {
                    return nonEmptyString(obj["label"] ?? obj["name"] ?? obj["title"] ?? obj["value"])
                }
                return nil
            }
            return parts.joined(separator: "、")
        }

        if let obj = decoded as? Object {
            if let label = nonEmptyString(obj["label"] ?? obj["name"] ?? obj["title"] ?? obj["value"]) {
                return label
            }
            return ""
        }

        guard let text = nonEmptyString(decoded) else { return "" }
        if text == "null" || text == "[]" || text == "{}" { return "" }
        return text
    }

    private static func fallbackOperationTitle(_ opType: String) -> String {
        switch opType {
        case "START_PROCESS_INSTANCE": "发起申请"
        case "EXECUTE_TASK_NORMAL": "审批处理"
        case "PROCESS_CC": "抄送"
        case "TERMINATE_PROCESS_INSTANCE": "撤销审批"
        case "ADD_REMARK": "添加评论"
        case "REDIRECT_TASK": "转交审批"
        default: "流程节点"
        }
    }

    private static func decodeJSON(_ raw: Any?) -> Any? {
        guard let text = raw as? String else { return raw }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count < 4_000_000,
              (trimmed.hasPrefix("[") || trimmed.hasPrefix("{")),
              let parsed = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))
        else { return raw }
        return parsed
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        return nil
    }

    private static func boolValue(_ raw: Any?) -> Bool? {
        if let bool = raw as? Bool { return bool }
        if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            return num.boolValue
        }
        if let str = nonEmptyString(raw)?.lowercased() {
            if str == "true" { return true }
            if str == "false" { return false }
        }
        return nil
    }

    private static func normalizeEpochMs(_ value: Int64) -> Int64? {
        guard value > 0 else { return nil }
        if value < 10_000_000_000 {
            let (scaled, overflow) = value.multipliedReportingOverflow(by: 1000)
            return overflow ? nil : scaled
        }
        return value
    }

    private static func parseEpochMs(_ raw: Any?) -> Int64? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            let val = num.doubleValue
            guard val.isFinite, let rounded = Int64(exactly: val.rounded()) else { return nil }
            return normalizeEpochMs(rounded)
        }
        if let str = nonEmptyString(raw) {
            if let val = Int64(str) {
                return normalizeEpochMs(val)
            }
            if let parsed = WorkClock.parseAbsolute(str) {
                let ms = (parsed.timeIntervalSince1970 * 1000).rounded()
                guard ms.isFinite, let exact = Int64(exactly: ms) else { return nil }
                return normalizeEpochMs(exact)
            }
        }
        return nil
    }
}

public struct ApprovalService: Sendable {
    private let runner: any DingTalkCommandRunner

    public init(runner: any DingTalkCommandRunner = DingTalk()) {
        self.runner = runner
    }

    public static func buildListArgs(accountID: String, query: ApprovalListQuery) -> [String] {
        var args = [
            "--profile", accountID,
            "oa", "approval", query.category.cliSubcommand,
            "--limit", String(min(100, max(1, query.limit))),
            "--page", String(max(1, query.page)),
        ]
        if let keyword = query.query?.trimmingCharacters(in: .whitespacesAndNewlines), !keyword.isEmpty {
            args.append(contentsOf: ["--query", keyword])
        }
        if query.category.supportsStatusFilter,
           let status = query.status?.trimmingCharacters(in: .whitespacesAndNewlines),
           !status.isEmpty
        {
            args.append(contentsOf: ["--process-instance-status", status])
        }
        if query.category.supportsUnreadOnly && query.unreadOnly {
            args.append("--unread-only")
        }
        args.append(contentsOf: ["--format", "json"])
        return args
    }

    public func list(for account: Account, query: ApprovalListQuery) async throws -> ApprovalPage {
        let args = Self.buildListArgs(accountID: account.id, query: query)
        let data = try await runWithAuthCheck(args, account: account, timeout: 18)
        return try ApprovalResponse.page(data, page: query.page)
    }

    public func detail(for account: Account, instanceID: String) async throws -> ApprovalDetail {
        let trimmed = instanceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DingTalkError.unexpectedResponse }
        let args = [
            "--profile", account.id,
            "oa", "approval", "detail",
            "--instance-id", trimmed,
            "--format", "json",
        ]
        let data = try await runWithAuthCheck(args, account: account, timeout: 15)
        return try ApprovalResponse.detail(data, fallbackInstanceID: trimmed)
    }

    private func runWithAuthCheck(_ args: [String], account: Account, timeout: Int) async throws -> Data {
        do {
            return try await runner.runCommand(args, timeout: timeout)
        } catch let error as DingTalkError
            where error == .authentication || error == .commandFailed || error == .denied
        {
            if let status = try? await runner.runCommand(
                ["--profile", account.id, "auth", "status", "--format", "json"],
                timeout: 10
            ), Response.confirmedLogout(status) {
                throw DingTalkError.authentication
            }
            throw error
        }
    }
}
