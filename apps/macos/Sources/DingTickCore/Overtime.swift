import Foundation

// MARK: - Rule & Duration Models

public enum OvertimeRuleSource: String, Codable, Equatable, Sendable {
    case enterprise
    case partial
    case `default`

    public var label: String {
        switch self {
        case .enterprise: "企业规则"
        case .partial: "企业规则 · 部分使用默认值"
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

    public let start: Date
    public let end: Date
    public var label: String {
        OvertimeCalculator.formatDateTime(start) + " – " + OvertimeCalculator.formatDateTime(end)
    }
    public func overlaps(_ draft: OvertimeDraft) -> Bool {
        guard let interval = draft.parsedInterval else { return false }
        return interval.start < end && start < interval.end
    }

    public init(start: Date, end: Date, instanceID: String, status: String, title: String? = nil) {
        self.start = OvertimeCalculator.truncateToMinute(start)
        self.end = OvertimeCalculator.truncateToMinute(end)
        self.day = WorkClock.day(start)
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
        guard [16, 19].contains(trimmed.count) else { return nil }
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
        guard end > start, end.timeIntervalSince(start) <= 31 * 86400 else {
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
            while cursorDay <= endMidnight {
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
        let live = todaySnapshot.flatMap { $0.day == WorkClock.day(now) ? $0 : nil }
        var candidates: [OvertimeCandidate] = []

        func add(day: String, start: Date, end: Date, isLive: Bool, isRest: Bool) {
            let start = truncateToMinute(start), end = truncateToMinute(end)
            let breakdown = calculate(start: start, end: end, rule: isRest ? rule.restDay : rule.workDay)
            guard breakdown.meetsThreshold, breakdown.roundedHours > 0 else { return }
            candidates.append(OvertimeCandidate(
                day: day, start: start, end: end, isLiveOngoing: isLive,
                breakdown: breakdown, appliedRecord: appliedByDay[day]))
        }

        for item in days where item.day != live?.day {
            guard let start = item.observedOvertimeStart, let end = item.end else { continue }
            add(day: item.day, start: start, end: end, isLive: false, isRest: item.isRestDay == true)
        }

        if let live {
            let fetched = days.first { $0.day == live.day }
            let confirmedTarget = live.target.flatMap { $0.source == .reference ? nil : $0.time }
            let isRest = live.schedule == .pending ? fetched?.isRestDay == true : live.schedule == .rest
            let arrival = [live.punches[.start], fetched?.start].compactMap { $0 }.max()
            let actualEnd = [live.punches[.end], fetched?.end].compactMap { $0 }.max()
            if let arrival, let baseline = isRest ? arrival : (confirmedTarget ?? fetched?.overtimeStart) {
                add(day: live.day, start: max(arrival, baseline), end: actualEnd ?? now,
                    isLive: actualEnd == nil, isRest: isRest)
            }
        }

        return candidates.sorted { $0.day > $1.day }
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
                let preferredKeywords: [String]
                if redress.contains("money") || redress.contains("salary") {
                    preferredKeywords = ["加班费", "工资", "薪资"]
                } else if redress.contains("vacation") || redress.contains("rest") {
                    preferredKeywords = ["调休", "补休", "休假"]
                } else { continue }
                if let match = field.options.first(where: { opt in
                    preferredKeywords.contains(where: opt.contains)
                }) {
                    values[field.label] = match
                    continue
                }
            }
        }
        return values
    }
}

public struct OvertimeDraft: Equatable, Sendable {
    public private(set) var day: String
    public var startText: String {
        didSet { day = OvertimeCalculator.parseDateTime(startText).map(WorkClock.day) ?? "" }
    }
    public func isDirty(comparedTo initial: Self) -> Bool {
        startText != initial.startText || endText != initial.endText || reason != initial.reason
            || selectValues.filter { !$0.value.isEmpty } != initial.selectValues.filter { !$0.value.isEmpty }
            || extraTextValues.filter { !$0.value.isEmpty } != initial.extraTextValues.filter { !$0.value.isEmpty }
    }

    public var hasEnteredText: Bool { !reason.isEmpty || extraTextValues.values.contains { !$0.isEmpty } }
    public func durationRule(_ rule: OvertimeRule, isRestDay: Bool = false) -> OvertimeDurationRule {
        if selectValues.contains(where: { $0.key.contains("假日") && $0.value == "是" }) { return rule.holiday }
        return isRestDay ? rule.restDay : rule.workDay
    }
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
        self.day = OvertimeCalculator.parseDateTime(startText).map(WorkClock.day) ?? ""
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
            OvertimeCalculator.truncateToMinute(end) > OvertimeCalculator.truncateToMinute(start),
            OvertimeCalculator.truncateToMinute(end).timeIntervalSince(OvertimeCalculator.truncateToMinute(start)) <= 31
                * 86400
        else {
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

    public init(success: Bool, nodes: [OvertimeForecastNode], requiredSelfSelect: Bool = false) {
        self.success = success
        self.nodes = nodes
        self.hasRequiredSelfSelect = requiredSelfSelect || nodes.contains(where: \.isRequiredSelfSelect)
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
    case blocked(String)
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
            return "请检查加班起止时间（格式 yyyy-MM-dd HH:mm，结束须晚于开始，最长 31 天）。"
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
        case let .blocked(reason): return reason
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
                guard field.options.contains(value) else { throw OvertimeValidationError.missingRequiredField(field.label) }
                map[field.label] = value
            }
        }

        let trimmedReason = draft.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reasonField = schema.reasonField {
            if forForecast {
                map[reasonField.label] = forecastPlaceholderReason
            } else if trimmedReason.isEmpty {
                throw OvertimeValidationError.emptyReason
            } else {
                map[reasonField.label] = trimmedReason
            }
        } else { throw OvertimeValidationError.missingRequiredField("加班原因") }

        if !forForecast {
            for extra in schema.extraTextFields {
                let value = (draft.extraTextValues[extra.label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if value.isEmpty {
                    if extra.required {
                        throw OvertimeValidationError.missingRequiredField(extra.label)
                    }
                    // Optional empty text fields are omitted from payload.
                } else {
                    map[extra.label] = value
                }
            }
        }

        if !forForecast && map.values.contains(where: { $0.contains(forecastPlaceholderReason) }) {
            throw OvertimeValidationError.emptyReason
        }
        return try jsonString(map)
    }

    public static func forecastKey(
        accountID: String,
        deptID: String,
        draft: OvertimeDraft,
        schema: OvertimeFormSchema
    ) -> String? {
        guard !accountID.isEmpty, !deptID.isEmpty, deptID != "-1", schema.supportLevel.isFull,
              let formJSON = try? serializeFormValues(draft: draft, schema: schema, forForecast: true)
        else { return nil }
        return try? jsonString([accountID, schema.processCode, deptID, formJSON])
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
        for (key, value) in draft.extraTextValues.sorted(by: { $0.key < $1.key }) where !value.isEmpty {
            lines.append("\(key)：\(value)")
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

public struct OvertimeHistory: Equatable, Sendable {
    public enum State: String, Sendable { case verifiedEmpty, verifiedWithRecords, partial, unknown }
    public var state: State
    public var records: [AppliedOvertimeRecord]
    // Adjacent-month rows can overlap a draft without marking this month's candidate days.
    public var boundaryRecords: [AppliedOvertimeRecord] = []
    public var historyTruncated: Bool
    public init(state: State = .unknown, records: [AppliedOvertimeRecord] = [], historyTruncated: Bool = false) {
        self.state = state
        self.records = records
        self.historyTruncated = historyTruncated
    }
    public var warning: String? {
        guard state == .unknown || state == .partial else { return nil }
        return (historyTruncated ? "历史列表已截断。" : "") + "未能完整核验历史申请，请自行确认勿重复提交"
    }
    public func conflict(_ draft: OvertimeDraft) -> String? {
        let matches = (records + boundaryRecords).filter { $0.overlaps(draft) }
        return matches.isEmpty ? nil : "与已有时段重叠：" + matches.map(\.label).joined(separator: "、")
    }
    public func notice(_ draft: OvertimeDraft) -> String? {
        guard conflict(draft) == nil else { return nil }
        let matches = records.filter { $0.day == draft.day }
        let sameDay = matches.isEmpty ? nil : "同日已有申请，请确认分段提交：" + matches.map(\.label).joined(separator: "、")
        let text = [warning, sameDay].compactMap { $0 }.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }
}

public struct OvertimeSubmissionConfirmation: Equatable, Sendable {
    public let accountID: String
    public let corpID: String
    public let deptID: String
    public let month: String
    public let generation: Int
    public let draft: OvertimeDraft
    public let schema: OvertimeFormSchema
    public let forecast: OvertimeForecast
    public let history: OvertimeHistory
    public var processCode: String { schema.processCode }
    public var formName: String { schema.name }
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
        rule: OvertimeDurationRule,
        account: Account, deptID: String, month: String, generation: Int,
        history: OvertimeHistory
    ) -> Result<OvertimeSubmissionConfirmation, OvertimeValidationError> {
        if case .submitting = state {
            return .failure(.alreadySubmitting)
        }
        if case .succeeded = state { return .failure(.blocked("已提交")) }
        state = .idle
        guard let forecast, forecast.success else { return .failure(.blocked("请先完成审批流预演")) }
        guard month.count == 7, draft.day.hasPrefix(month), !schema.processCode.isEmpty else {
            return .failure(.confirmationRequired)
        }
        guard !deptID.isEmpty, deptID != "-1" else { return .failure(.blocked("部门未知，请刷新")) }
        if let conflict = history.conflict(draft) { return .failure(.blocked(conflict)) }
        if forecast.hasRequiredSelfSelect {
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
            guard breakdown.meetsThreshold, breakdown.roundedHours > 0 else {
                return .failure(.blocked("不足起算门槛或折算时长为零"))
            }
            var draft = draft
            draft.startText = OvertimeCalculator.formatDateTime(interval.start)
            draft.endText = OvertimeCalculator.formatDateTime(interval.end)
            let confirmation = OvertimeSubmissionConfirmation(
                accountID: account.id, corpID: account.corpID, deptID: deptID, month: month, generation: generation,
                draft: draft, schema: schema, forecast: forecast, history: history,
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
        let work = durationSettings["workDay"] as? Object
        let rest = durationSettings["restDay"] as? Object
        let statutory = durationSettings["holiday"] as? Object
        let workDay = parseDurationRule(work) ?? .fallback
        let restDay = parseDurationRule(rest) ?? workDay
        let holiday = parseDurationRule(statutory) ?? restDay
        let full = [work, rest, statutory].allSatisfy { day in
            guard let day else { return false }
            return intValue(day["startTime"]).map { $0 >= 0 } == true
                && doubleValue(day["stepValue"]).map { $0 > 0 } == true
                && stringValue(day["roundType"]) != nil
                && stringValue(day["overtimeRedressBy"]).map { !$0.isEmpty } == true
        }
        return OvertimeRule(
            source: full ? .enterprise : .partial,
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
              !value.isEmpty, value != "0", value != "-1" else {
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

        var labels = Set<String>()
        for item in items {
            let component = stringValue(item["componentName"] ?? item["type"]) ?? ""
            let props = item["props"] as? Object ?? [:]
            let label = primaryLabel(props["label"]) ?? component
            let id = stringValue(props["id"] ?? item["id"]) ?? label
            let required = boolValue(props["required"]) ?? false

            if ["TableField", "DDSelectField", "RadioField", "TextField", "TextareaField", "DDDateRangeField"].contains(
                component),
                primaryLabel(props["label"]) == nil
                    || !labels.insert(label.trimmingCharacters(in: .whitespaces)).inserted
            {
                degradedReasons.append("缺失或重复的字段标签")
            }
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
                    if childComp.isEmpty { degradedReasons.append("明细子控件缺少类型") }
                    let childRequired = boolValue(childProps["required"]) ?? false
                    let childLabel = primaryLabel(childProps["label"]) ?? childComp
                    if childComp == "DDDateRangeField" {
                        guard let pair = pairLabels(childProps["label"]) else {
                            degradedReasons.append("明细时间标签无效")
                            continue
                        }
                        let format = stringValue(childProps["format"]) ?? "yyyy-MM-dd HH:mm"
                        if tableRange != nil || dateRange != nil { degradedReasons.append("包含多个时间区间") }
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
                if dateRange != nil { degradedReasons.append("包含多个时间区间") }
                if dateRange == nil {
                    guard let pair = pairLabels(props["label"]) else {
                        degradedReasons.append("时间标签无效")
                        continue
                    }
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
                if options.isEmpty { degradedReasons.append("缺少可选项") }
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
                if isReason && reasonField != nil { degradedReasons.append("多个原因字段") }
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

        if let range = dateRange {
            if range.tableLabel != nil && !labels.insert(range.startLabel).inserted
                || !labels.insert(range.endLabel).inserted
            {
                degradedReasons.append("时间标签重复")
            }
        }
        if reasonField == nil { degradedReasons.append("缺少明确的加班原因字段") }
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

    public struct Instance: Sendable {
        public let instanceID: String
        public let status: String
        public let title: String?
        public let createTime: String?
    }

    private static func inactive(_ obj: Object, status: String) -> Bool {
        let excluded = [
            "TERMINATED", "CANCELED", "CANCELLED", "ABORTED", "DELETED", "REFUSE", "REFUSED", "REJECTED", "REVOKE",
            "REVOKED",
        ]
        return [
            status, stringValue(obj["status"]), stringValue(obj["processInstanceStatus"]),
            stringValue(obj["processInstanceResult"]), stringValue(obj["result"]), stringValue(obj["bizAction"]),
        ]
        .compactMap { $0 }.contains {
            excluded.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
        }
    }

    public static func initiatedInstances(_ data: Data) -> [Instance] { page(data)?.items ?? [] }

    public static func page(_ data: Data) -> (items: [Instance], more: Bool, cursor: String?, incomplete: Bool, inactiveIDs: Set<String>)? {
        guard let root = parseJSON(data) as? Object else { return nil }
        let obj = root["result"] as? Object ?? root["data"] as? Object ?? root
        guard let rows = (obj["processInstanceList"] ?? obj["list"] ?? obj["instances"] ?? obj["items"]) as? [Any],
            obj["hasMore"] == nil || boolValue(obj["hasMore"]) != nil
        else { return nil }
        var seen = Set<String>(), items = [Instance]()
        var incomplete = false
        var inactiveIDs = Set<String>()
        for row in rows {
            guard let item = row as? Object,
                let id = stringValue(item["processInstanceId"] ?? item["instanceId"] ?? item["id"]), !id.isEmpty,
                let status = (stringValue(item["processInstanceStatus"]) ?? stringValue(item["status"]))?.uppercased(),
                !status.isEmpty
            else { incomplete = true; continue }
            if inactive(item, status: status) { inactiveIDs.insert(id); continue }
            guard seen.insert(id).inserted else { continue }
            items.append(
                Instance(
                    instanceID: id, status: status,
                    title: stringValue(item["processInstanceTitle"]) ?? stringValue(item["title"]),
                    createTime: stringValue(item["processInstanceCreateTime"])))
        }
        return (
            items, boolValue(obj["hasMore"]) ?? false, stringValue(obj["nextCursor"] ?? obj["nextToken"]), incomplete, inactiveIDs
        )
    }

    public static func appliedDaysFromDetail(_ data: Data, fallbackInstanceID: String, fallbackStatus: String)
        -> [AppliedOvertimeRecord]
    {
        detail(data, id: fallbackInstanceID, status: fallbackStatus)?.records ?? []
    }

    static func detail(_ data: Data, id: String, status fallback: String) -> (
        records: [AppliedOvertimeRecord], incomplete: Bool, inactive: Bool
    )? {
        guard let root = parseJSON(data) as? Object else { return nil }
        let obj = root["result"] as? Object ?? root["data"] as? Object ?? root
        let status = (stringValue(obj["status"]) ?? stringValue(obj["processInstanceStatus"]) ?? fallback).uppercased()
        if inactive(obj, status: fallback) {
            if let returnedID = stringValue(obj["processInstanceId"] ?? obj["instanceId"]), returnedID != id { return nil }
            return ([], false, true)
        }
        guard let fields = obj["formValueVOS"] ?? obj["formComponentValues"] ?? obj["form_component_values"] else {
            return nil
        }
        var records = [AppliedOvertimeRecord]()
        var bad = false
        func decode(_ raw: Any?) -> Any? {
            guard let text = raw as? String, text.utf8.count < 4_000_000 else { return raw }
            return try? JSONSerialization.jsonObject(with: Data(text.utf8))
        }
        func visit(_ value: Any?, depth: Int) {
            guard depth < 12 else { bad = true; return }
            if let rows = value as? [Any] {
                for row in rows { visit(row, depth: depth + 1) }
                return
            }
            guard let field = value as? Object else { bad = true; return }
            let type =
                stringValue(field["componentType"] ?? field["componentName"] ?? field["component_type"] ?? field["key"])
                ?? ""
            let name = stringValue(field["name"]) ?? ""
            if type == "TableField" || (type.isEmpty && name == "明细") {
                visit(decode(field["value"] ?? field["rowValue"]), depth: depth + 1)
            } else if type.isEmpty, let rows = field["rowValue"] {
                visit(decode(rows), depth: depth + 1)
            } else if type == "DDDateRangeField" || type.hasPrefix("DDDateRangeField-")
                || type.hasPrefix("DDDateRangeField_")
                || (type.isEmpty && depth > 1 && decode(name) as? [String] == ["开始时间", "结束时间"])
            {
                guard let pair = decode(field["value"]) as? [Any],
                    pair.count == 2 || (pair.count == 3 && pair[2] is NSNull),
                    let a = pair[0] as? String, let b = pair[1] as? String, a.count >= 16, b.count >= 16,
                    let start = WorkClock.parseAbsolute(a), let end = WorkClock.parseAbsolute(b),
                    OvertimeCalculator.truncateToMinute(start) < OvertimeCalculator.truncateToMinute(end)
                else { bad = true; return }
                let record = AppliedOvertimeRecord(
                    start: start, end: end, instanceID: stringValue(obj["processInstanceId"]) ?? id,
                    status: status, title: stringValue(obj["processInstanceTitle"] ?? obj["title"]))
                if !records.contains(record) { records.append(record) }
            }
        }
        visit(decode(fields), depth: 0)
        return (records, bad || records.isEmpty, false)
    }

    public static func forecast(_ data: Data) throws -> OvertimeForecast {
        guard let root = parseJSON(data) as? Object else {
            throw DingTalkError.unexpectedResponse
        }
        let container = root["result"] as? Object ?? root["data"] as? Object ?? root
        let nodeValue =
            container["workflowActivityRuleVOs"] ?? container["workflow_activity_rule_vos"]
            ?? container["activityRules"]
        guard let rawNodes = (nodeValue ?? []) as? [Object] else { throw DingTalkError.unexpectedResponse }
        let success =
            (container["forecastSuccess"] as? NSNumber).map {
                CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue
            } ?? false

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
            let targetSelect =
                explicitTargetSelect == true || semanticSelfSelect || boolValue(workflowActor?["targetSelect"]) == true
            let required =
                (boolValue(item["required"] ?? item["isRequired"])
                    ?? (targetSelect && workflowActor?["required"] == nil))
                || (targetSelect && boolValue(workflowActor?["required"]) == true)
            var actors: [String] = []
            for key in ["activityActioners", "actors", "approvers", "users", "userList", "actorList"] {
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

        let explicitBlock = boolValue(container["hasRequiredSelfSelect"]) == true
        return OvertimeForecast(success: success, nodes: nodes, requiredSelfSelect: explicitBlock)
    }

    public static func createdInstanceID(_ data: Data) -> String? {
        try? creationReceipt(data)
    }

    /// Only a structured rejection may release a reservation. A success without
    /// an instance ID is still pending, regardless of any text in the form.
    static func creationReceipt(_ data: Data) throws -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object else { return nil }
        let resultObj = root["result"] as? Object
        let dataObj = root["data"] as? Object
        let containers = [
            resultObj,
            resultObj?["data"] as? Object,
            (root["result"] as? [Object])?.first,
            dataObj,
            dataObj?["result"] as? Object,
            (root["data"] as? [Object])?.first,
            root,
        ].compactMap { $0 }
        var errors = [String]()
        var hasRejection = false
        var serverFailure = false
        var instanceID: String?
        for obj in containers {
            for key in ["instanceId", "processInstanceId", "instance_id", "process_instance_id"] where instanceID == nil {
                if let id = (obj[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                    instanceID = id
                }
            }
            var rejected = boolValue(obj["ok"]) == false || boolValue(obj["success"]) == false
            let nested = obj["error"] as? Object
            for source in [obj, nested].compactMap({ $0 }) {
                for key in ["errcode", "errCode", "dingOpenErrcode", "code", "errorCode", "subCode"] {
                    if let code = stringValue(source[key])?.trimmingCharacters(in: .whitespacesAndNewlines),
                        !code.isEmpty, code != "0" {
                        // A rejected parameter may itself be named "timeout".
                        switch code.lowercased() {
                        case "invalidparameter": throw DingTalkError.commandFailed
                        case "permissiondenied", "accessdenied", "forbidden": throw DingTalkError.denied
                        case "unauthenticated", "loginrequired": throw DingTalkError.authentication
                        default: break
                        }
                        serverFailure = serverFailure || Int(code).map { (500...599).contains($0) } == true
                        rejected = true
                        errors.append(code)
                    }
                }
            }
            for text in [obj["error"] as? String, nested?["message"] as? String].compactMap({ $0 })
            where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rejected = true
                errors.append(text)
            }
            if rejected {
                hasRejection = true
                for key in ["errmsg", "errMsg", "dingOpenErrmsg", "message", "errorMessage", "subMsg"] {
                    if let text = obj[key] as? String { errors.append(text) }
                }
            }
        }
        guard hasRejection else { return instanceID }
        let detail = errors.joined(separator: "\n").lowercased().filter { !" -_".contains($0) }
        if serverFailure || ["internalerror", "internalservererror", "serviceunavailable", "badgateway", "gatewayerror",
            "timeout", "timedout", "deadlineexceeded", "network", "offline", "transport",
            "connectionreset", "connectionrefused", "connectionclosed", "econn", "ioerror", "i/o", "eof",
            "connectionaborted", "interrupted", "disconnected", "socket", "epipe",
            "nosuchhost", "dialtcp", "brokenpipe", "超时", "网络", "连接中断"].contains(where: detail.contains) {
            return nil
        }
        if ["permissiondenied", "forbidden", "accessdenied", "无权限"].contains(where: detail.contains) {
            throw DingTalkError.denied
        }
        if ["unauthenticated", "loginrequired", "notloggedin", "invalidgrant", "tokenexpired", "未登录", "登录已过期"]
            .contains(where: detail.contains) {
            throw DingTalkError.authentication
        }
        throw DingTalkError.commandFailed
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

    private static func pairLabels(_ raw: Any?) -> (String, String)? {
        let values = (raw as? [String]) ?? (raw as? String)?.components(separatedBy: ",") ?? []
        let parts = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2, !parts.contains(""), parts[0] != parts[1] else { return nil }
        return (parts[0], parts[1])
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
