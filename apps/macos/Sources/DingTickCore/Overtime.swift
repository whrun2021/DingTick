import Foundation

// MARK: - Rule & Duration Models

public enum OvertimeRuleSource: String, Codable, Equatable, Sendable {
    case enterprise
    case `default`

    public var label: String {
        switch self {
        case .enterprise: "企业规则"
        case .default: "默认规则"
        }
    }
}

public enum OvertimeRoundType: String, Codable, Equatable, Sendable {
    case floor
    case ceil
    case round
    case none

    public static func parse(_ raw: String?) -> OvertimeRoundType {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else {
            return .floor
        }
        switch value {
        case "floor", "down", "round_down", "rounddown", "0":
            return .floor
        case "ceil", "up", "round_up", "roundup", "1":
            return .ceil
        case "round", "nearest", "half_up", "halfup", "2":
            return .round
        case "none", "exact", "off":
            return .none
        default:
            return .floor
        }
    }

    public var displayName: String {
        switch self {
        case .floor: "向下取整"
        case .ceil: "向上取整"
        case .round: "四舍五入"
        case .none: "精确计时"
        }
    }
}

public struct OvertimeSkipFrame: Codable, Equatable, Hashable, Sendable {
    public let startTime: String
    public let endTime: String

    public init(startTime: String, endTime: String) {
        self.startTime = startTime
        self.endTime = endTime
    }

    public var label: String { "\(startTime)–\(endTime)" }
}

public struct OvertimeDurationRule: Codable, Equatable, Sendable {
    public let enableAfterOffDuty: Bool
    public let startTime: Int
    public let skipTimeByFrames: [OvertimeSkipFrame]
    public let roundType: OvertimeRoundType
    public let stepValue: Double
    public let overtimeRedressBy: String

    public init(
        enableAfterOffDuty: Bool = true,
        startTime: Int = 30,
        skipTimeByFrames: [OvertimeSkipFrame] = [],
        roundType: OvertimeRoundType = .floor,
        stepValue: Double = 0.5,
        overtimeRedressBy: String = "vacation"
    ) {
        self.enableAfterOffDuty = enableAfterOffDuty
        self.startTime = max(0, startTime)
        self.skipTimeByFrames = skipTimeByFrames
        self.roundType = roundType
        self.stepValue = stepValue > 0 ? stepValue : 0.5
        self.overtimeRedressBy = overtimeRedressBy.isEmpty ? "vacation" : overtimeRedressBy
    }

    public static let fallback = OvertimeDurationRule()
}

public struct OvertimeRule: Codable, Equatable, Sendable {
    public let source: OvertimeRuleSource
    public let workDay: OvertimeDurationRule
    public let restDay: OvertimeDurationRule
    public let holiday: OvertimeDurationRule

    public init(
        source: OvertimeRuleSource,
        workDay: OvertimeDurationRule,
        restDay: OvertimeDurationRule,
        holiday: OvertimeDurationRule
    ) {
        self.source = source
        self.workDay = workDay
        self.restDay = restDay
        self.holiday = holiday
    }

    public static let fallback = OvertimeRule(
        source: .default,
        workDay: .fallback,
        restDay: .fallback,
        holiday: .fallback
    )
}

public struct OvertimeDurationBreakdown: Codable, Equatable, Sendable {
    public let rawMinutes: Int
    public let skippedMinutes: Int
    public let effectiveMinutes: Int
    public let roundedHours: Double
    public let meetsThreshold: Bool
    public let deductedFrames: [OvertimeSkipFrame]

    public var formattedHours: String {
        if roundedHours == floor(roundedHours) {
            return String(format: "%.1fh", roundedHours)
        }
        let oneDecimal = (roundedHours * 10).rounded() / 10
        if abs(roundedHours - oneDecimal) < 0.001 {
            return String(format: "%.1fh", oneDecimal)
        }
        return String(format: "%.2fh", roundedHours)
    }
}

public struct AppliedOvertimeRecord: Codable, Equatable, Sendable {
    public let day: String
    public let instanceID: String
    public let status: String
    public let title: String?

    public init(day: String, instanceID: String, status: String, title: String? = nil) {
        self.day = day
        self.instanceID = instanceID
        self.status = status
        self.title = title
    }

    public var statusLabel: String {
        switch status.uppercased() {
        case "RUNNING", "NEW": "审批中"
        case "COMPLETED": "已通过"
        default: "已申请"
        }
    }
}

public struct OvertimeCandidate: Equatable, Sendable, Identifiable {
    public var id: String { day }
    public let day: String
    public let start: Date
    public let end: Date
    public let isLiveOngoing: Bool
    public let breakdown: OvertimeDurationBreakdown
    public let appliedRecord: AppliedOvertimeRecord?

    public init(
        day: String,
        start: Date,
        end: Date,
        isLiveOngoing: Bool,
        breakdown: OvertimeDurationBreakdown,
        appliedRecord: AppliedOvertimeRecord? = nil
    ) {
        self.day = day
        self.start = start
        self.end = end
        self.isLiveOngoing = isLiveOngoing
        self.breakdown = breakdown
        self.appliedRecord = appliedRecord
    }

    public var isAlreadyApplied: Bool { appliedRecord != nil }
    public var isOvernight: Bool { WorkClock.day(end) > WorkClock.day(start) }
}

// MARK: - Calculator

public enum OvertimeCalculator {
    public static func formatDateTime(_ date: Date) -> String {
        let parts = WorkClock.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d",
            parts.year ?? 1970,
            parts.month ?? 1,
            parts.day ?? 1,
            parts.hour ?? 0,
            parts.minute ?? 0
        )
    }

    public static func parseDateTime(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return WorkClock.parseAbsolute(trimmed)
    }

    public static func truncateToMinute(_ date: Date) -> Date {
        let seconds = floor(date.timeIntervalSince1970 / 60.0) * 60.0
        return Date(timeIntervalSince1970: seconds)
    }

    public static func calculate(
        start rawStart: Date,
        end rawEnd: Date,
        rule: OvertimeDurationRule
    ) -> OvertimeDurationBreakdown {
        let start = truncateToMinute(rawStart)
        let end = truncateToMinute(rawEnd)
        guard end > start else {
            return OvertimeDurationBreakdown(
                rawMinutes: 0,
                skippedMinutes: 0,
                effectiveMinutes: 0,
                roundedHours: 0,
                meetsThreshold: false,
                deductedFrames: []
            )
        }

        let rawMinutes = max(0, Int(floor(end.timeIntervalSince(start) / 60.0)))
        let meetsThreshold = rawMinutes >= rule.startTime

        var frameIntervals: [(interval: DateInterval, frame: OvertimeSkipFrame)] = []
        let startDay = WorkClock.day(start)
        let endDay = WorkClock.day(end)
        if let startMidnight = WorkClock.date("00:00", on: startDay),
           let endMidnight = WorkClock.date("00:00", on: endDay) {
            var cursorDay = WorkClock.calendar.date(byAdding: .day, value: -1, to: startMidnight) ?? startMidnight
            var guardSteps = 0
            while cursorDay <= endMidnight && guardSteps < 10 {
                let dayKey = WorkClock.day(cursorDay)
                for frame in rule.skipTimeByFrames {
                    guard let frameStart = WorkClock.date(frame.startTime, on: dayKey),
                          let rawFrameEnd = WorkClock.date(frame.endTime, on: dayKey),
                          rawFrameEnd != frameStart else {
                        continue
                    }
                    let frameEnd = rawFrameEnd > frameStart
                        ? rawFrameEnd
                        : rawFrameEnd.addingTimeInterval(86_400)
                    let interval = DateInterval(start: frameStart, end: frameEnd)
                    if interval.end > start && interval.start < end {
                        frameIntervals.append((interval, frame))
                    }
                }
                guard let next = WorkClock.calendar.date(byAdding: .day, value: 1, to: cursorDay) else {
                    break
                }
                cursorDay = next
                guardSteps += 1
            }
        }

        var deductedFrames: [OvertimeSkipFrame] = []
        let sorted = frameIntervals.sorted { $0.interval.start < $1.interval.start }
        var mergeCursor = start
        var skippedSeconds = 0.0
        for item in sorted {
            let clippedStart = max(mergeCursor, item.interval.start)
            let clippedEnd = min(end, item.interval.end)
            if clippedEnd > clippedStart {
                skippedSeconds += clippedEnd.timeIntervalSince(clippedStart)
                if !deductedFrames.contains(item.frame) {
                    deductedFrames.append(item.frame)
                }
            }
            mergeCursor = max(mergeCursor, item.interval.end)
        }

        let skippedMinutes = Int(floor(skippedSeconds / 60.0))
        let effectiveMinutes = max(0, rawMinutes - skippedMinutes)
        let roundedHours = roundHours(effectiveMinutes: effectiveMinutes, rule: rule)

        return OvertimeDurationBreakdown(
            rawMinutes: rawMinutes,
            skippedMinutes: skippedMinutes,
            effectiveMinutes: effectiveMinutes,
            roundedHours: roundedHours,
            meetsThreshold: meetsThreshold,
            deductedFrames: deductedFrames
        )
    }

    private static func roundHours(effectiveMinutes: Int, rule: OvertimeDurationRule) -> Double {
        guard effectiveMinutes > 0 else { return 0 }
        let stepMinutes = rule.stepValue * 60.0
        guard stepMinutes > 0, rule.roundType != .none else {
            return ((Double(effectiveMinutes) / 60.0) * 100.0).rounded() / 100.0
        }
        let steps = Double(effectiveMinutes) / stepMinutes
        let value: Double = switch rule.roundType {
        case .floor: floor(steps + 1e-9) * rule.stepValue
        case .ceil: ceil(steps - 1e-9) * rule.stepValue
        case .round: steps.rounded() * rule.stepValue
        case .none: Double(effectiveMinutes) / 60.0
        }
        return (value * 100.0).rounded() / 100.0
    }

    public static func candidates(
        days: [StatisticsDay],
        todaySnapshot: Snapshot?,
        now: Date,
        rule: OvertimeRule,
        appliedByDay: [String: AppliedOvertimeRecord] = [:]
    ) -> [OvertimeCandidate] {
        let workRule = rule.workDay
        var byDay: [String: OvertimeCandidate] = [:]

        for item in days {
            guard let otStart = item.overtimeStart, let actualEnd = item.end else { continue }
            let breakdown = calculate(start: otStart, end: actualEnd, rule: workRule)
            guard breakdown.meetsThreshold else { continue }
            byDay[item.day] = OvertimeCandidate(
                day: item.day,
                start: truncateToMinute(otStart),
                end: truncateToMinute(actualEnd),
                isLiveOngoing: false,
                breakdown: breakdown,
                appliedRecord: appliedByDay[item.day]
            )
        }

        if let snapshot = todaySnapshot, snapshot.day == WorkClock.day(now),
           let target = snapshot.target, target.source != .reference {
            let actualEnd = snapshot.punches[.end] ?? now
            let isLive = snapshot.punches[.end] == nil
            let breakdown = calculate(start: target.time, end: actualEnd, rule: workRule)
            if breakdown.meetsThreshold {
                byDay[snapshot.day] = OvertimeCandidate(
                    day: snapshot.day,
                    start: truncateToMinute(target.time),
                    end: truncateToMinute(actualEnd),
                    isLiveOngoing: isLive,
                    breakdown: breakdown,
                    appliedRecord: appliedByDay[snapshot.day]
                )
            }
        }

        return byDay.values.sorted { $0.day > $1.day }
    }
}

// MARK: - Template, Schema, Draft, Forecast

public enum OvertimeTemplateSource: String, Codable, Equatable, Sendable {
    case attendance
    case oaSearch

    public var label: String {
        switch self {
        case .attendance: "考勤加班模板"
        case .oaSearch: "OA 检索模板"
        }
    }
}

public struct OvertimeTemplate: Codable, Equatable, Identifiable, Sendable {
    public var id: String { processCode }
    public let processCode: String
    public let name: String
    public let source: OvertimeTemplateSource
    public let submitUrl: String?

    public init(
        processCode: String,
        name: String,
        source: OvertimeTemplateSource,
        submitUrl: String? = nil
    ) {
        self.processCode = processCode
        self.name = name
        self.source = source
        self.submitUrl = submitUrl
    }
}

public enum OvertimeSchemaSupportLevel: Equatable, Sendable {
    case full
    case degraded(reasons: [String])

    public var isFull: Bool {
        if case .full = self { return true }
        return false
    }

    public var degradedReasons: [String] {
        if case let .degraded(reasons) = self { return reasons }
        return []
    }
}

public struct OvertimeDateRangeSpec: Equatable, Sendable {
    public let tableLabel: String?
    public let startLabel: String
    public let endLabel: String
    public let format: String

    public init(
        tableLabel: String?,
        startLabel: String = "开始时间",
        endLabel: String = "结束时间",
        format: String = "yyyy-MM-dd HH:mm"
    ) {
        self.tableLabel = tableLabel
        self.startLabel = startLabel
        self.endLabel = endLabel
        self.format = format
    }
}

public struct OvertimeSelectField: Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let required: Bool
    public let options: [String]

    public init(id: String, label: String, required: Bool, options: [String]) {
        self.id = id
        self.label = label
        self.required = required
        self.options = options
    }
}

public struct OvertimeTextFieldSpec: Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let placeholder: String?
    public let required: Bool
    public let isMultiline: Bool

    public init(
        id: String,
        label: String,
        placeholder: String? = nil,
        required: Bool,
        isMultiline: Bool
    ) {
        self.id = id
        self.label = label
        self.placeholder = placeholder
        self.required = required
        self.isMultiline = isMultiline
    }
}

public struct OvertimeFormSchema: Equatable, Sendable {
    public let processCode: String
    public let name: String
    public let supportLevel: OvertimeSchemaSupportLevel
    public let dateRange: OvertimeDateRangeSpec?
    public let selectFields: [OvertimeSelectField]
    public let reasonField: OvertimeTextFieldSpec?
    public let extraTextFields: [OvertimeTextFieldSpec]

    public init(
        processCode: String,
        name: String,
        supportLevel: OvertimeSchemaSupportLevel,
        dateRange: OvertimeDateRangeSpec?,
        selectFields: [OvertimeSelectField],
        reasonField: OvertimeTextFieldSpec?,
        extraTextFields: [OvertimeTextFieldSpec]
    ) {
        self.processCode = processCode
        self.name = name
        self.supportLevel = supportLevel
        self.dateRange = dateRange
        self.selectFields = selectFields
        self.reasonField = reasonField
        self.extraTextFields = extraTextFields
    }

    public func defaultSelectValues(
        for rule: OvertimeDurationRule,
        isHoliday: Bool = false
    ) -> [String: String] {
        var values: [String: String] = [:]
        for field in selectFields {
            guard !field.options.isEmpty else { continue }
            let label = field.label
            if label.contains("法定假日") || label.contains("节假日") || label.contains("假日") {
                let target = isHoliday ? "是" : "否"
                if let exact = field.options.first(where: { $0 == target }) {
                    values[field.label] = exact
                    continue
                }
            }
            if label.contains("核算") || label.contains("补偿") || label.contains("结算") || label.contains("折算") {
                let redress = rule.overtimeRedressBy.lowercased()
                let preferredKeywords = redress.contains("money") || redress.contains("salary")
                    ? ["加班费", "工资", "薪资"]
                    : ["调休", "补休", "休假"]
                if let match = field.options.first(where: { opt in
                    preferredKeywords.contains(where: opt.contains)
                }) {
                    values[field.label] = match
                    continue
                }
            }
            if field.required, let first = field.options.first {
                values[field.label] = first
            }
        }
        return values
    }
}

public struct OvertimeDraft: Equatable, Sendable {
    public var day: String
    public var startText: String
    public var endText: String
    public var selectValues: [String: String]
    public var extraTextValues: [String: String]
    /// Always starts empty; must be typed manually by the user.
    public var reason: String

    public init(
        day: String,
        startText: String,
        endText: String,
        selectValues: [String: String] = [:],
        extraTextValues: [String: String] = [:],
        reason: String = ""
    ) {
        self.day = day
        self.startText = startText
        self.endText = endText
        self.selectValues = selectValues
        self.extraTextValues = extraTextValues
        self.reason = reason
    }

    public static func prefilled(
        candidate: OvertimeCandidate,
        schema: OvertimeFormSchema,
        rule: OvertimeRule
    ) -> OvertimeDraft {
        OvertimeDraft(
            day: candidate.day,
            startText: OvertimeCalculator.formatDateTime(candidate.start),
            endText: OvertimeCalculator.formatDateTime(candidate.end),
            selectValues: schema.defaultSelectValues(for: rule.workDay, isHoliday: false),
            extraTextValues: [:],
            reason: ""
        )
    }

    public var parsedInterval: (start: Date, end: Date)? {
        guard let start = OvertimeCalculator.parseDateTime(startText),
              let end = OvertimeCalculator.parseDateTime(endText),
              end > start else {
            return nil
        }
        return (OvertimeCalculator.truncateToMinute(start), OvertimeCalculator.truncateToMinute(end))
    }
}

public enum OvertimeNodeKind: String, Codable, Equatable, Sendable {
    case approval
    case cc
    case other

    public var label: String {
        switch self {
        case .approval: "审批"
        case .cc: "抄送"
        case .other: "节点"
        }
    }
}

public struct OvertimeForecastNode: Equatable, Identifiable, Sendable {
    public var id: String { activityID }
    public let activityID: String
    public let name: String
    public let kind: OvertimeNodeKind
    public let targetSelect: Bool
    public let required: Bool
    public let actors: [String]

    public init(
        activityID: String,
        name: String,
        kind: OvertimeNodeKind,
        targetSelect: Bool,
        required: Bool,
        actors: [String]
    ) {
        self.activityID = activityID
        self.name = name
        self.kind = kind
        self.targetSelect = targetSelect
        self.required = required
        self.actors = actors
    }

    public var isRequiredSelfSelect: Bool { targetSelect && required }
}

public struct OvertimeForecast: Equatable, Sendable {
    public let success: Bool
    public let nodes: [OvertimeForecastNode]
    public let hasRequiredSelfSelect: Bool

    public init(success: Bool, nodes: [OvertimeForecastNode]) {
        self.success = success
        self.nodes = nodes
        self.hasRequiredSelfSelect = nodes.contains(where: \.isRequiredSelfSelect)
    }
}

// MARK: - Validation, Serialization & AppLink

public enum OvertimeValidationError: Error, Equatable, Sendable {
    case degradedSchema([String])
    case missingDateRange
    case invalidTimeRange
    case emptyReason
    case missingRequiredField(String)
    case requiredSelfSelectNotSupported
    case confirmationRequired
    case alreadySubmitting
    case serializationFailed

    public var message: String {
        switch self {
        case .degradedSchema(let reasons):
            return reasons.isEmpty
                ? "当前审批模板包含暂不支持的控件，请在钉钉中打开提交。"
                : "模板暂不支持直提：" + reasons.joined(separator: "；")
        case .missingDateRange:
            return "审批模板缺少加班起止时间控件。"
        case .invalidTimeRange:
            return "请检查加班起止时间（格式 yyyy-MM-dd HH:mm，且结束时间须晚于开始时间）。"
        case .emptyReason:
            return "请先由本人填写「加班原因」，系统不会自动代填。"
        case .missingRequiredField(let label):
            return "请填写必填项「\(label)」。"
        case .requiredSelfSelectNotSupported:
            return "当前审批流包含必填自选审批人，暂不支持自动选人，请在钉钉中打开完成提交。"
        case .confirmationRequired:
            return "请先在二次确认弹窗中确认加班信息后再提交。"
        case .alreadySubmitting:
            return "正在提交加班申请，请勿重复操作。"
        case .serializationFailed:
            return "表单数据序列化失败。"
        }
    }
}

public enum OvertimeSerializer {
    public static let forecastPlaceholderReason = "（预演占位）"

    public static func serializeFormValues(
        draft: OvertimeDraft,
        schema: OvertimeFormSchema,
        forForecast: Bool
    ) throws -> String {
        if !forForecast, !schema.supportLevel.isFull {
            throw OvertimeValidationError.degradedSchema(schema.supportLevel.degradedReasons)
        }
        guard let dateRange = schema.dateRange else {
            throw OvertimeValidationError.missingDateRange
        }
        guard let interval = draft.parsedInterval else {
            throw OvertimeValidationError.invalidTimeRange
        }
        let formattedStart = OvertimeCalculator.formatDateTime(interval.start)
        let formattedEnd = OvertimeCalculator.formatDateTime(interval.end)

        var map: [String: String] = [:]

        let labelPairJSON = try jsonString([dateRange.startLabel, dateRange.endLabel])
        let valuePairJSON = try jsonString([formattedStart, formattedEnd])
        if let tableLabel = dateRange.tableLabel, !tableLabel.isEmpty {
            let row: [[String: String]] = [["name": labelPairJSON, "value": valuePairJSON]]
            map[tableLabel] = try jsonString([row])
        } else {
            map[labelPairJSON] = valuePairJSON
        }

        for field in schema.selectFields {
            let value = (draft.selectValues[field.label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                if !forForecast && field.required {
                    throw OvertimeValidationError.missingRequiredField(field.label)
                }
            } else {
                map[field.label] = value
            }
        }

        let trimmedReason = draft.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reasonField = schema.reasonField {
            if trimmedReason.isEmpty {
                if forForecast {
                    map[reasonField.label] = forecastPlaceholderReason
                } else {
                    throw OvertimeValidationError.emptyReason
                }
            } else {
                map[reasonField.label] = trimmedReason
            }
        } else if !forForecast && trimmedReason.isEmpty {
            throw OvertimeValidationError.emptyReason
        } else if !trimmedReason.isEmpty {
            map["加班原因"] = trimmedReason
        }

        for extra in schema.extraTextFields {
            let value = (draft.extraTextValues[extra.label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                if !forForecast && extra.required {
                    throw OvertimeValidationError.missingRequiredField(extra.label)
                }
                // Optional empty text fields are omitted from payload.
            } else {
                map[extra.label] = value
            }
        }

        return try jsonString(map)
    }

    public static func buildAppLink(corpID: String, processCode: String) -> URL? {
        let trimmedCorp = corpID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = processCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCorp.isEmpty, !trimmedCode.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "applink.dingtalk.com"
        components.path = "/approval/create"
        components.queryItems = [
            URLQueryItem(name: "corpId", value: trimmedCorp),
            URLQueryItem(name: "processCode", value: trimmedCode),
        ]
        return components.url
    }

    public static func openDingTalkURL(account: Account, template: OvertimeTemplate?) -> URL? {
        if let raw = template?.submitUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw),
           let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "dingtalk" {
            return url
        }
        guard let code = template?.processCode else { return nil }
        return buildAppLink(corpID: account.corpID, processCode: code)
    }

    public static func formatSummary(
        draft: OvertimeDraft,
        schema: OvertimeFormSchema?,
        breakdown: OvertimeDurationBreakdown?,
        templateName: String? = nil
    ) -> String {
        var lines: [String] = []
        if let templateName, !templateName.isEmpty {
            lines.append("审批表单：\(templateName)")
        }
        lines.append("加班日期：\(draft.day)")
        lines.append("加班时间：\(draft.startText) 至 \(draft.endText)")
        if let breakdown {
            var detail = "原始 \(breakdown.rawMinutes) 分钟"
            if breakdown.skippedMinutes > 0 {
                detail += "，扣除 \(breakdown.skippedMinutes) 分钟"
            }
            detail += "，有效 \(breakdown.effectiveMinutes) 分钟（折算 \(breakdown.formattedHours)）"
            lines.append("时长明细：\(detail)")
        }
        if let schema {
            for field in schema.selectFields {
                if let val = draft.selectValues[field.label], !val.isEmpty {
                    lines.append("\(field.label)：\(val)")
                }
            }
        }
        let trimmedReason = draft.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("加班原因：\(trimmedReason.isEmpty ? "（待填写）" : trimmedReason)")
        return lines.joined(separator: "\n")
    }

    private static func jsonString(_ object: Any) throws -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let text = String(data: data, encoding: .utf8) else {
            throw OvertimeValidationError.serializationFailed
        }
        return text
    }
}

// MARK: - Submission Confirmation State Machine

public struct OvertimeSubmissionConfirmation: Equatable, Sendable {
    public let day: String
    public let startText: String
    public let endText: String
    public let roundedHoursText: String
    public let reason: String
    public let formValuesJSON: String
    public let summaryText: String
}

public struct OvertimeSubmissionStateMachine: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case awaitingConfirmation(OvertimeSubmissionConfirmation)
        case submitting(OvertimeSubmissionConfirmation)
        case succeeded(instanceID: String?)
        case failed(message: String, canFallbackToDingTalk: Bool)
    }

    public private(set) var state: State = .idle

    public init() {}

    public var isSubmitting: Bool {
        if case .submitting = state { return true }
        return false
    }

    public mutating func requestConfirmation(
        draft: OvertimeDraft,
        schema: OvertimeFormSchema,
        forecast: OvertimeForecast?,
        rule: OvertimeDurationRule
    ) -> Result<OvertimeSubmissionConfirmation, OvertimeValidationError> {
        if case .submitting = state {
            return .failure(.alreadySubmitting)
        }
        if let forecast, forecast.hasRequiredSelfSelect {
            return .failure(.requiredSelfSelectNotSupported)
        }
        do {
            let formValues = try OvertimeSerializer.serializeFormValues(
                draft: draft,
                schema: schema,
                forForecast: false
            )
            guard let interval = draft.parsedInterval else {
                return .failure(.invalidTimeRange)
            }
            let breakdown = OvertimeCalculator.calculate(
                start: interval.start,
                end: interval.end,
                rule: rule
            )
            let confirmation = OvertimeSubmissionConfirmation(
                day: draft.day,
                startText: OvertimeCalculator.formatDateTime(interval.start),
                endText: OvertimeCalculator.formatDateTime(interval.end),
                roundedHoursText: breakdown.formattedHours,
                reason: draft.reason.trimmingCharacters(in: .whitespacesAndNewlines),
                formValuesJSON: formValues,
                summaryText: OvertimeSerializer.formatSummary(
                    draft: draft,
                    schema: schema,
                    breakdown: breakdown,
                    templateName: schema.name
                )
            )
            state = .awaitingConfirmation(confirmation)
            return .success(confirmation)
        } catch let error as OvertimeValidationError {
            return .failure(error)
        } catch {
            return .failure(.serializationFailed)
        }
    }

    public mutating func invalidateConfirmation() {
        switch state {
        case .awaitingConfirmation, .failed, .succeeded:
            state = .idle
        case .idle, .submitting:
            break
        }
    }

    public mutating func cancelConfirmation() {
        if case .awaitingConfirmation = state {
            state = .idle
        }
    }

    public mutating func beginSubmit() -> Result<OvertimeSubmissionConfirmation, OvertimeValidationError> {
        switch state {
        case let .awaitingConfirmation(confirmation):
            state = .submitting(confirmation)
            return .success(confirmation)
        case .submitting:
            return .failure(.alreadySubmitting)
        default:
            return .failure(.confirmationRequired)
        }
    }

    public mutating func markSucceeded(instanceID: String?) {
        state = .succeeded(instanceID: instanceID)
    }

    public mutating func markFailed(_ message: String) {
        state = .failed(message: message, canFallbackToDingTalk: true)
    }
}

// MARK: - Response Parsers

public enum OvertimeResponse {
    private typealias Object = [String: Any]

    public static func overtimeRule(_ data: Data) -> OvertimeRule? {
        guard let root = parseJSON(data) else { return nil }
        guard let durationSettings = findObject(named: "durationSettings", in: root) else {
            return nil
        }
        let workDay = parseDurationRule(durationSettings["workDay"] as? Object) ?? .fallback
        let restDay = parseDurationRule(durationSettings["restDay"] as? Object) ?? workDay
        let holiday = parseDurationRule(durationSettings["holiday"] as? Object) ?? restDay
        return OvertimeRule(
            source: .enterprise,
            workDay: workDay,
            restDay: restDay,
            holiday: holiday
        )
    }

    private static func parseDurationRule(_ object: Object?) -> OvertimeDurationRule? {
        guard let object else { return nil }
        let enable = boolValue(object["enableAfterOffDuty"]) ?? true
        let startTime = intValue(object["startTime"]) ?? 30
        let roundType = OvertimeRoundType.parse(stringValue(object["roundType"]))
        let stepValue = doubleValue(object["stepValue"]) ?? 0.5
        let redress = stringValue(object["overtimeRedressBy"]) ?? "vacation"
        var frames: [OvertimeSkipFrame] = []
        if let rawFrames = object["skipTimeByFrames"] as? [Object] {
            for item in rawFrames {
                if let start = normalizeFrameTime(item["startTime"]),
                   let end = normalizeFrameTime(item["endTime"]) {
                    frames.append(OvertimeSkipFrame(startTime: start, endTime: end))
                }
            }
        }
        return OvertimeDurationRule(
            enableAfterOffDuty: enable,
            startTime: startTime,
            skipTimeByFrames: frames,
            roundType: roundType,
            stepValue: stepValue,
            overtimeRedressBy: redress
        )
    }

    private static func normalizeFrameTime(_ raw: Any?) -> String? {
        if let text = stringValue(raw)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            if let minutes = Int(text), (0..<1440).contains(minutes), !text.contains(":") {
                return String(format: "%02d:%02d", minutes / 60, minutes % 60)
            }
            let parts = text.split(separator: ":")
            if parts.count >= 2,
               let h = Int(parts[0]), let m = Int(parts[1]),
               (0..<24).contains(h), (0..<60).contains(m) {
                return String(format: "%02d:%02d", h, m)
            }
        }
        return nil
    }

    public static func deptID(_ data: Data) -> String? {
        guard let root = parseJSON(data) else { return nil }
        func extract(from value: Any) -> String? {
            if let array = value as? [Any] {
                for item in array {
                    if let found = extract(from: item) { return found }
                }
                return nil
            }
            guard let obj = value as? Object else { return nil }
            if let employee = obj["orgEmployeeModel"] as? Object {
                if let depts = employee["depts"] as? [Object] {
                    for dept in depts {
                        if let id = validDeptID(dept["deptId"] ?? dept["id"]) { return id }
                    }
                }
                if let id = validDeptID(employee["deptId"]) { return id }
            }
            if let depts = obj["depts"] as? [Object] {
                for dept in depts {
                    if let id = validDeptID(dept["deptId"] ?? dept["id"]) { return id }
                }
            }
            for listKey in ["deptIdList", "dept_id_list"] {
                if let ids = obj[listKey] as? [Any] {
                    for item in ids {
                        if let id = validDeptID(item) { return id }
                    }
                }
            }
            if let id = validDeptID(obj["deptId"] ?? obj["dept_id"]) { return id }
            for key in ["result", "data", "user", "users", "list"] {
                if let child = obj[key], let found = extract(from: child) { return found }
            }
            return nil
        }
        return extract(from: root)
    }

    private static func validDeptID(_ raw: Any?) -> String? {
        guard let value = stringValue(raw)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value != "0" else {
            return nil
        }
        return value
    }

    public static func approveTemplates(_ data: Data, source: OvertimeTemplateSource) -> [OvertimeTemplate] {
        guard let root = parseJSON(data) else { return [] }
        var templates: [OvertimeTemplate] = []
        var seen = Set<String>()

        func visit(_ value: Any) {
            if let array = value as? [Any] {
                for item in array { visit(item) }
                return
            }
            guard let obj = value as? Object else { return }
            if let code = stringValue(obj["processCode"] ?? obj["process_code"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !code.isEmpty {
                if !seen.contains(code) {
                    seen.insert(code)
                    let name = stringValue(obj["name"] ?? obj["formName"] ?? obj["title"])?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let submitUrl = stringValue(obj["submitUrl"] ?? obj["submit_url"] ?? obj["url"])?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    templates.append(OvertimeTemplate(
                        processCode: code,
                        name: (name?.isEmpty == false ? name! : "加班申请"),
                        source: source,
                        submitUrl: submitUrl?.isEmpty == false ? submitUrl : nil
                    ))
                }
            }
            for key in ["templates", "forms", "list", "items", "result", "data"] {
                if let child = obj[key] { visit(child) }
            }
        }

        visit(root)
        return templates
    }

    public static func formSchema(
        _ data: Data,
        fallbackProcessCode: String,
        fallbackName: String = "加班申请"
    ) throws -> OvertimeFormSchema {
        guard let root = parseJSON(data) as? Object else {
            throw DingTalkError.unexpectedResponse
        }
        let container = root["result"] as? Object ?? root["data"] as? Object ?? root
        let processCode = stringValue(container["processCode"] ?? container["process_code"]) ?? fallbackProcessCode
        let name = stringValue(container["name"] ?? container["formName"] ?? container["title"]) ?? fallbackName

        let contentRaw = container["content"] ?? container["schemaContent"] ?? container["schema"]
        let contentObj: Object?
        if let str = contentRaw as? String,
           let contentData = str.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: contentData) as? Object {
            contentObj = parsed
        } else if let obj = contentRaw as? Object {
            contentObj = obj
        } else {
            contentObj = container
        }

        guard let items = contentObj?["items"] as? [Object] else {
            throw DingTalkError.unexpectedResponse
        }

        var degradedReasons: [String] = []
        var dateRange: OvertimeDateRangeSpec?
        var selectFields: [OvertimeSelectField] = []
        var reasonField: OvertimeTextFieldSpec?
        var textCandidates: [OvertimeTextFieldSpec] = []

        for item in items {
            let component = stringValue(item["componentName"] ?? item["type"]) ?? ""
            let props = item["props"] as? Object ?? [:]
            let label = primaryLabel(props["label"]) ?? component
            let id = stringValue(props["id"] ?? item["id"]) ?? label
            let required = boolValue(props["required"]) ?? false

            if component.localizedCaseInsensitiveContains("BizSuite")
                || component.localizedCaseInsensitiveContains("Yida") {
                degradedReasons.append("包含复杂套件/宜搭控件「\(label)」(\(component))")
                continue
            }

            switch component {
            case "TableField":
                let children = (item["children"] as? [Object]) ?? (props["children"] as? [Object]) ?? []
                var tableRange: OvertimeDateRangeSpec?
                for child in children {
                    let childComp = stringValue(child["componentName"] ?? child["type"]) ?? ""
                    let childProps = child["props"] as? Object ?? [:]
                    let childRequired = boolValue(childProps["required"]) ?? false
                    let childLabel = primaryLabel(childProps["label"]) ?? childComp
                    if childComp == "DDDateRangeField" {
                        let pair = pairLabels(childProps["label"])
                        let format = stringValue(childProps["format"]) ?? "yyyy-MM-dd HH:mm"
                        let pushTag = stringValue((childProps["push"] as? Object)?["pushTag"])
                        let spec = OvertimeDateRangeSpec(
                            tableLabel: label,
                            startLabel: pair.0,
                            endLabel: pair.1,
                            format: format
                        )
                        if pushTag == "加班" || tableRange == nil {
                            tableRange = spec
                        }
                    } else if childRequired {
                        degradedReasons.append("明细内包含暂不支持的必填子控件「\(childLabel)」(\(childComp))")
                    }
                }
                if let tableRange, dateRange == nil {
                    dateRange = tableRange
                } else if tableRange == nil && required {
                    degradedReasons.append("必填明细「\(label)」未包含时间区间控件")
                }

            case "DDDateRangeField":
                if dateRange == nil {
                    let pair = pairLabels(props["label"])
                    let format = stringValue(props["format"]) ?? "yyyy-MM-dd HH:mm"
                    dateRange = OvertimeDateRangeSpec(
                        tableLabel: nil,
                        startLabel: pair.0,
                        endLabel: pair.1,
                        format: format
                    )
                }

            case "DDSelectField", "RadioField":
                let options = parseSelectOptions(props["options"])
                selectFields.append(OvertimeSelectField(
                    id: id,
                    label: label,
                    required: required,
                    options: options
                ))

            case "TextField", "TextareaField":
                let placeholder = stringValue(props["placeholder"])
                let spec = OvertimeTextFieldSpec(
                    id: id,
                    label: label,
                    placeholder: placeholder,
                    required: required,
                    isMultiline: component == "TextareaField"
                )
                let bizAlias = (stringValue(props["bizAlias"]) ?? "").lowercased()
                let isReason = label.contains("加班原因")
                    || label.contains("事由")
                    || label.contains("原因")
                    || bizAlias.contains("reason")
                if isReason && reasonField == nil {
                    reasonField = OvertimeTextFieldSpec(
                        id: spec.id,
                        label: spec.label,
                        placeholder: spec.placeholder,
                        required: true,
                        isMultiline: true
                    )
                } else {
                    textCandidates.append(spec)
                }

            case "DDAttachment", "DDPhotoField", "ImageField", "AttachmentField":
                if required {
                    degradedReasons.append("包含必填附件/图片控件「\(label)」")
                }

            case "TextNote", "CalculateField":
                break

            default:
                if required {
                    degradedReasons.append("包含暂不支持的必填控件「\(label)」(\(component))")
                }
            }
        }

        if reasonField == nil, let idx = textCandidates.firstIndex(where: \.required) {
            let picked = textCandidates.remove(at: idx)
            reasonField = OvertimeTextFieldSpec(
                id: picked.id,
                label: picked.label,
                placeholder: picked.placeholder,
                required: true,
                isMultiline: true
            )
        }

        if dateRange == nil {
            degradedReasons.append("未识别到加班起止时间控件")
        }

        let supportLevel: OvertimeSchemaSupportLevel = degradedReasons.isEmpty
            ? .full
            : .degraded(reasons: degradedReasons)

        return OvertimeFormSchema(
            processCode: processCode,
            name: name,
            supportLevel: supportLevel,
            dateRange: dateRange,
            selectFields: selectFields,
            reasonField: reasonField,
            extraTextFields: textCandidates
        )
    }

    public static func initiatedInstances(
        _ data: Data
    ) -> [(instanceID: String, status: String, title: String?)] {
        guard let root = parseJSON(data) else { return [] }
        var output: [(String, String, String?)] = []
        var seen = Set<String>()

        func visit(_ value: Any) {
            if let array = value as? [Any] {
                for item in array { visit(item) }
                return
            }
            guard let obj = value as? Object else { return }
            if let id = stringValue(obj["processInstanceId"] ?? obj["instanceId"] ?? obj["id"])?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !id.isEmpty,
               obj["status"] != nil || obj["processInstanceId"] != nil || obj["instanceId"] != nil {
                let status = (stringValue(obj["status"]) ?? "RUNNING").uppercased()
                let result = (stringValue(obj["result"] ?? obj["bizAction"]) ?? "").lowercased()
                let title = stringValue(obj["title"])
                let ignoredStatuses: Set<String> = ["TERMINATED", "CANCELED", "CANCELLED", "ABORTED", "DELETED"]
                let ignoredResults: Set<String> = ["refuse", "refused", "rejected", "revoke", "revoked"]
                if !ignoredStatuses.contains(status), !ignoredResults.contains(result), !seen.contains(id) {
                    seen.insert(id)
                    output.append((id, status, title))
                }
            }
            for key in ["list", "instances", "items", "result", "data"] {
                if let child = obj[key] { visit(child) }
            }
        }

        visit(root)
        return output
    }

    public static func appliedDaysFromDetail(
        _ data: Data,
        fallbackInstanceID: String,
        fallbackStatus: String
    ) -> [AppliedOvertimeRecord] {
        guard let root = parseJSON(data) else { return [] }
        let container = (root as? Object)?["result"] as? Object
            ?? (root as? Object)?["data"] as? Object
            ?? (root as? Object)
        let instanceID = stringValue(container?["processInstanceId"] ?? container?["instanceId"]) ?? fallbackInstanceID
        let status = stringValue(container?["status"]) ?? fallbackStatus
        let title = stringValue(container?["title"])

        var days = Set<String>()

        let skippedComponentTypes: Set<String> = [
            "textfield", "textareafield", "ddselectfield", "ddmultiselectfield",
            "radiofield", "textnote", "numberfield", "moneyfield",
            "ddattachment", "ddphotofield", "imagefield", "attachmentfield",
        ]
        let skippedFieldNameKeywords = ["原因", "事由", "备注", "说明", "假日", "核算", "多人"]

        func isSkippedComponent(_ obj: Object) -> Bool {
            if let rawType = stringValue(obj["componentType"] ?? obj["component_type"] ?? obj["componentName"])?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !rawType.isEmpty {
                return skippedComponentTypes.contains(rawType)
            }
            if let fieldName = stringValue(obj["name"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !fieldName.isEmpty,
               !fieldName.hasPrefix("[") {
                return skippedFieldNameKeywords.contains(where: fieldName.contains)
            }
            return false
        }

        func extractDays(from value: Any) {
            if let str = value as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if (trimmed.hasPrefix("[") || trimmed.hasPrefix("{")),
                   let innerData = trimmed.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: innerData) {
                    extractDays(from: parsed)
                    return
                }
                if let day = extractLeadingDate(trimmed) {
                    days.insert(day)
                }
                return
            }
            if let array = value as? [Any] {
                // Date range pair ["2026-06-18 18:30", "2026-06-19 00:10"] -> take start date only
                if array.count == 2,
                   let first = array[0] as? String,
                   let second = array[1] as? String,
                   let startDay = extractLeadingDate(first),
                   extractLeadingDate(second) != nil {
                    days.insert(startDay)
                    return
                }
                for item in array { extractDays(from: item) }
                return
            }
            if let obj = value as? Object {
                if isSkippedComponent(obj) {
                    return
                }
                if let val = obj["value"] {
                    extractDays(from: val)
                }
                if let ext = obj["extValue"] {
                    extractDays(from: ext)
                }
                for key in ["formComponentValues", "form_component_values", "result", "data", "rowValue"] {
                    if let child = obj[key] { extractDays(from: child) }
                }
            }
        }

        extractDays(from: root)
        return days.sorted().map {
            AppliedOvertimeRecord(day: $0, instanceID: instanceID, status: status, title: title)
        }
    }

    public static func forecast(_ data: Data) throws -> OvertimeForecast {
        guard let root = parseJSON(data) as? Object else {
            throw DingTalkError.unexpectedResponse
        }
        let container = root["result"] as? Object ?? root["data"] as? Object ?? root
        let rawNodes = (container["workflowActivityRuleVOs"] as? [Object])
            ?? (container["workflow_activity_rule_vos"] as? [Object])
            ?? (container["activityRules"] as? [Object])
            ?? []
        let explicitSuccess = boolValue(container["forecastSuccess"] ?? container["success"])
        let success = explicitSuccess ?? !rawNodes.isEmpty

        let nodes: [OvertimeForecastNode] = rawNodes.enumerated().map { index, item in
            let id = stringValue(item["activityId"] ?? item["id"]) ?? "node_\(index)"
            let name = stringValue(item["activityName"] ?? item["name"] ?? item["title"]) ?? "审批节点"
            let rawType = (stringValue(item["activityType"] ?? item["type"] ?? item["nodeType"]) ?? "").uppercased()
            let kind: OvertimeNodeKind = if rawType.contains("CC") || rawType.contains("NOTIF") || name.contains("抄送") {
                .cc
            } else if rawType.contains("APPROV") || rawType.contains("AUDIT") || rawType.contains("TARGET") || rawType.isEmpty {
                .approval
            } else {
                .other
            }
            let workflowActor = item["workflowActor"] as? Object
            let explicitTargetSelect = boolValue(
                item["targetSelect"] ?? item["isTargetSelect"] ?? item["selfSelect"]
                    ?? workflowActor?["targetSelect"] ?? workflowActor?["isTargetSelect"] ?? workflowActor?["selfSelect"]
            )
            let semanticSelfSelect: Bool = {
                let candidates = [
                    rawType,
                    (stringValue(item["actorType"]) ?? "").uppercased(),
                    (stringValue(item["actorSelectionType"]) ?? "").uppercased(),
                    (stringValue(workflowActor?["actorType"]) ?? "").uppercased(),
                    (stringValue(workflowActor?["actorSelectionType"]) ?? "").uppercased(),
                ]
                let selfSelectTokens = [
                    "TARGET_SELECT", "SELF_SELECT", "INITIATOR_SELECT",
                    "START_USER_SELECT", "OPTIONAL_USER", "MANUAL_SELECT",
                ]
                return candidates.contains { value in
                    selfSelectTokens.contains(where: value.contains)
                }
            }()
            let targetSelect = explicitTargetSelect ?? semanticSelfSelect
            let required = boolValue(item["required"] ?? item["isRequired"])
                ?? (targetSelect ? (boolValue(workflowActor?["required"]) ?? true) : false)
            var actors: [String] = []
            for key in ["actors", "approvers", "users", "userList", "actorList"] {
                if let list = item[key] as? [Any] {
                    for entry in list {
                        if let name = entry as? String, !name.isEmpty {
                            actors.append(name)
                        } else if let dict = entry as? Object,
                                  let name = stringValue(dict["name"] ?? dict["userName"] ?? dict["nick"] ?? dict["displayName"]),
                                  !name.isEmpty {
                            actors.append(name)
                        }
                    }
                }
            }
            if actors.isEmpty, let actorNames = item["userNames"] as? [String] {
                actors.append(contentsOf: actorNames.filter { !$0.isEmpty })
            }
            return OvertimeForecastNode(
                activityID: id,
                name: name,
                kind: kind,
                targetSelect: targetSelect,
                required: required,
                actors: actors
            )
        }

        return OvertimeForecast(success: success, nodes: nodes)
    }

    public static func createdInstanceID(_ data: Data) -> String? {
        guard let root = parseJSON(data) as? Object else { return nil }
        let containers = [root["result"] as? Object, root["data"] as? Object, root].compactMap { $0 }
        for obj in containers {
            if let id = stringValue(obj["instanceId"] ?? obj["processInstanceId"] ?? obj["id"]),
               !id.isEmpty {
                return id
            }
        }
        return nil
    }

    // MARK: - Private JSON Helpers

    private static func parseJSON(_ data: Data) -> Any? {
        guard !Response.hasBusinessError(data),
              let root = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed),
              root is Object || root is [Any] else {
            return nil
        }
        return root
    }

    private static func findObject(named targetKey: String, in value: Any) -> Object? {
        if let obj = value as? Object {
            if let direct = obj[targetKey] as? Object {
                return direct
            }
            if let str = obj[targetKey] as? String,
               let data = str.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? Object {
                return parsed
            }
            for (_, child) in obj {
                if let str = child as? String,
                   str.contains(targetKey),
                   let data = str.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data),
                   let found = findObject(named: targetKey, in: parsed) {
                    return found
                }
                if let found = findObject(named: targetKey, in: child) {
                    return found
                }
            }
        } else if let array = value as? [Any] {
            for item in array {
                if let found = findObject(named: targetKey, in: item) {
                    return found
                }
            }
        }
        return nil
    }

    private static func parseSelectOptions(_ raw: Any?) -> [String] {
        guard let array = raw as? [Any] else { return [] }
        var options: [String] = []
        for item in array {
            if let str = item as? String, !str.isEmpty {
                options.append(str)
            } else if let obj = item as? Object,
                      let val = stringValue(obj["value"] ?? obj["label"] ?? obj["name"] ?? obj["key"]),
                      !val.isEmpty {
                options.append(val)
            }
        }
        return options
    }

    private static func primaryLabel(_ raw: Any?) -> String? {
        if let str = raw as? String, !str.isEmpty { return str }
        if let arr = raw as? [String], let first = arr.first, !first.isEmpty { return first }
        return nil
    }

    private static func pairLabels(_ raw: Any?) -> (String, String) {
        if let arr = raw as? [Any] {
            let strings = arr.compactMap(stringValue).filter { !$0.isEmpty }
            if strings.count >= 2 { return (strings[0], strings[1]) }
        }
        if let str = raw as? String {
            let parts = str.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if parts.count >= 2 { return (parts[0], parts[1]) }
        }
        return ("开始时间", "结束时间")
    }

    private static func extractLeadingDate(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        let prefix = String(trimmed.prefix(10))
        let parts = prefix.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              WorkClock.date("00:00", on: prefix) != nil else {
            return nil
        }
        return prefix
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let str = value as? String { return str }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return num.boolValue }
            return num.intValue != 0
        }
        if let str = value as? String {
            switch str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let num = value as? NSNumber { return num.intValue }
        if let str = value as? String { return Int(str.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let num = value as? NSNumber { return num.doubleValue }
        if let str = value as? String { return Double(str.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}
