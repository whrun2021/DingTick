import Foundation

public enum WorkClock {
    public static let zone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt

    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    public static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day().dateSeparator(.dash))
    }

    public static func time(_ date: Date, seconds: Bool = false) -> String {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hm = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        return seconds ? hm + String(format: ":%02d", parts.second ?? 0) : hm
    }

    public static func countdown(until target: Date, from now: Date) -> String {
        let seconds = Int(max(0, ceil(target.timeIntervalSince(now))))
        return duration(seconds)
    }

    public static func duration(_ seconds: Int) -> String {
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    public static func date(_ value: String, on day: String) -> Date? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ $0.count == 2 && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              hour < 24, minute < 60 else { return nil }
        let second = parts.count == 3 ? Int(parts[2]) ?? 60 : 0
        guard second < 60 else { return nil }
        return parseAbsolute(day + " " + String(format: "%02d:%02d:%02d", hour, minute, second))
    }

    public static func normalizeManualTime(_ input: String) -> String? {
        var mapped = ""
        mapped.reserveCapacity(input.count)
        var lastWasSpace = false
        for scalar in input.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            if scalar.value >= 0xFF10 && scalar.value <= 0xFF19 {
                mapped.unicodeScalars.append(UnicodeScalar(scalar.value - 0xFF10 + 0x30)!)
                lastWasSpace = false
            } else if scalar == "：" || scalar == "." || scalar == "。" {
                mapped.append(":")
                lastWasSpace = false
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace {
                    mapped.append(" ")
                    lastWasSpace = true
                }
            } else {
                mapped.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }

        mapped = mapped
            .replacingOccurrences(of: " :", with: ":")
            .replacingOccurrences(of: ": ", with: ":")
            .trimmingCharacters(in: .whitespaces)

        if !mapped.contains(":") {
            let spaceParts = mapped.split(separator: " ", omittingEmptySubsequences: false)
            if spaceParts.count == 2,
               !spaceParts[0].isEmpty, !spaceParts[1].isEmpty,
               spaceParts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) {
                mapped = "\(spaceParts[0]):\(spaceParts[1])"
            }
        }

        let hour: Int
        let minute: Int
        if mapped.contains(":") {
            let parts = mapped.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  (1...2).contains(parts[0].count),
                  parts[1].count == 2,
                  parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let h = Int(parts[0]), let m = Int(parts[1]) else {
                return nil
            }
            hour = h
            minute = m
        } else {
            guard (3...4).contains(mapped.count),
                  mapped.utf8.allSatisfy({ (48...57).contains($0) }) else {
                return nil
            }
            let splitIndex = mapped.index(mapped.endIndex, offsetBy: -2)
            guard let h = Int(mapped[..<splitIndex]),
                  let m = Int(mapped[splitIndex...]) else {
                return nil
            }
            hour = h
            minute = m
        }

        guard (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return String(format: "%02d:%02d", hour, minute)
    }

    static func parseAbsolute(_ value: String) -> Date? {
        if let number = Double(value), number.isFinite, number >= 1_000_000_000 {
            let seconds = number >= 1_000_000_000_000 ? number / 1000 : number
            guard seconds < 4_102_444_800 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        if let date = try? Date(value, strategy: .iso8601) { return date }
        if let date = try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }

        let formatters = ["yyyy-MM-dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"]
        let local = value.replacingOccurrences(of: "T", with: " ")
        for format in formatters where local.count == format.count {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = zone
            formatter.dateFormat = format
            if let date = formatter.date(from: local), formatter.string(from: date) == local { return date }
        }
        return nil
    }
}

public struct Account: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let userID: String
    public let organization: String
    public let name: String

    public var corpID: String {
        String(id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    public var label: String { [organization, name].filter { !$0.isEmpty }.joined(separator: " · ") }

    init?(id: String, organization: String?, name: String?) {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
              !id.contains(","), !id.contains(where: \.isWhitespace) else { return nil }
        self.id = id
        userID = String(parts[1])
        self.organization = organization ?? String(parts[0])
        self.name = name ?? userID
    }
}

public struct Shift: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date
    public let adjustedEnd: Date?
    public let classID: String?

    public var flexibleUntil: Date { start.addingTimeInterval(30 * 60) }
}

public enum Schedule: Codable, Equatable, Sendable {
    case pending
    case rest
    case work(Shift)
}

public enum Punch: String, Codable, CaseIterable, Sendable {
    case start = "OnDuty"
    case end = "OffDuty"
}

public struct Snapshot: Codable, Equatable, Sendable {
    public let accountID: String
    public let day: String
    public var schedule = Schedule.pending
    public var scheduleCheckedAt: Date?
    public var breakPeriods: [DateInterval]?
    public var breaksCheckedAt: Date?
    public var punches: [Punch: Date] = [:]
    public var punchesCheckedAt: Date?
    public var statisticsFlags: [String]?
    public var statisticsPlannedEnd: Date?
    public var manualEnd: Date?
    public var sent: Set<Punch> = []
    private var dismissedOverlays: Set<Punch>?

    public init(accountID: String, day: String) {
        self.accountID = accountID
        self.day = day
    }

    public var shift: Shift? {
        if case let .work(shift) = schedule { return shift }
        return nil
    }

    public var target: Target? {
        guard let shift else { return nil }
        if let time = shift.adjustedEnd { return Target(time: time, source: .dingtalk) }
        if let time = manualEnd, time > shift.start { return Target(time: time, source: .manual) }
        return Target(time: shift.end, source: .reference)
    }

    public var suggestedManualEnd: Date? {
        guard let shift, target?.source != .dingtalk,
              let actualStart = punches[.start],
              actualStart > shift.start, actualStart <= shift.flexibleUntil else {
            return nil
        }
        let suggested = shift.end.addingTimeInterval(actualStart.timeIntervalSince(shift.start))
        guard WorkClock.day(suggested) == day, suggested > shift.start else { return nil }
        return suggested
    }

    public static let defaultStartReminderLeadMinutes = 60
    public static let maxStartReminderLeadMinutes = 720
    public static let startReminderLeadOptions = [0, 5, 15, 30, 60, 120, 180]

    public static func clampedStartReminderLeadMinutes(_ minutes: Int) -> Int {
        min(max(minutes, 0), maxStartReminderLeadMinutes)
    }

    public func needsStartReminder(
        at now: Date,
        leadMinutes: Int = Self.defaultStartReminderLeadMinutes
    ) -> Bool {
        guard WorkClock.day(now) == day, let shift, let target else { return false }
        let leadSeconds = TimeInterval(Self.clampedStartReminderLeadMinutes(leadMinutes) * 60)
        return punches[.start] == nil
            && punches[.end] == nil
            && now >= shift.start.addingTimeInterval(-leadSeconds)
            && now < target.time
    }

    public func canRemindOffline(at now: Date, scheduleError: DingTalkError?, punchError: DingTalkError?) -> Bool {
        let errors = [scheduleError, punchError].compactMap { $0 }
        guard !errors.isEmpty, errors.allSatisfy({ $0 == .offline || $0 == .timeout }),
              let scheduleCheckedAt, scheduleCheckedAt <= now, let shift else { return false }
        return day == WorkClock.day(now) && day == WorkClock.day(shift.start)
    }

    public func overlay(
        at now: Date,
        startAlertActive: Bool = false,
        leadMinutes: Int = Self.defaultStartReminderLeadMinutes
    ) -> AttendanceOverlay? {
        guard WorkClock.day(now) == day, shift != nil, punches[.end] == nil else { return nil }
        if let target, target.source != .reference {
            let remaining = target.time.timeIntervalSince(now)
            if remaining <= 10 {
                guard dismissedOverlays?.contains(.end) != true else { return nil }
                return remaining > 0 ? .countdown(seconds: Int(ceil(remaining))) : .end
            }
        }
        guard startAlertActive, needsStartReminder(at: now, leadMinutes: leadMinutes) else { return nil }
        return .start(canDismiss: true)
    }

    @discardableResult
    public mutating func dismissOverlay(at now: Date) -> Bool {
        guard let punch = overlay(at: now)?.dismissiblePunch else { return false }
        var dismissed = dismissedOverlays ?? []
        dismissed.insert(punch)
        dismissedOverlays = dismissed
        return true
    }

    public func dueReminders(at now: Date) -> [Reminder] {
        guard WorkClock.day(now) == day, shift != nil, let target else { return [] }
        let endReminder = Reminder(punch: .end, time: target.time, reference: target.source == .reference)
        return [endReminder].filter {
            punches[$0.punch] == nil && !sent.contains($0.punch)
                && $0.time <= now && now.timeIntervalSince($0.time) < 300
        }
    }

    public func pollingInterval(at now: Date) -> TimeInterval? {
        guard schedule != .rest else { return nil }
        guard let shift, let target else { return 300 }
        if punches[.end] != nil { return target.source == .reference ? 300 : nil }
        let morning = now.timeIntervalSince(shift.start)
        let nearingEnd = target.time.timeIntervalSince(now)
        if (-1800...2700).contains(morning) { return 300 }
        if (-900...1200).contains(nearingEnd) { return 120 }
        if now < shift.start || target.source != .dingtalk { return 900 }
        return 1800
    }
}

public enum AttendanceOverlay: Equatable, Sendable {
    case start(canDismiss: Bool)
    case countdown(seconds: Int)
    case end

    public var dismissiblePunch: Punch? {
        switch self {
        case .start(true): .start
        case .end: .end
        case .start(false), .countdown: nil
        }
    }
}

public struct Target: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case dingtalk, manual, reference }
    public let time: Date
    public let source: Source
}

public struct Reminder: Equatable, Sendable {
    public let punch: Punch
    public let time: Date
    public let reference: Bool

    public var title: String {
        if punch == .start { return "上班打卡提醒" }
        return reference ? "请核对钉钉下班时间" : "到了下班打卡时间"
    }

    public var body: String {
        if punch == .start { return "今天的上班卡点是 \(WorkClock.time(time.addingTimeInterval(300)))。" }
        let end = WorkClock.time(time)
        return reference
            ? "班次参考为 \(end)，请在钉钉确认今天的实际下班卡点。"
            : "今天的下班卡点是 \(end)。"
    }
}

public struct StartCheckState: Equatable, Sendable {
    public static let maxQuickRetries = 2
    public static let quickRetryDelay: TimeInterval = 8

    public private(set) var isAlertActive = false
    public private(set) var isCheckPending = false
    public private(set) var remainingQuickRetries = 0
    public private(set) var nextQuickRetryAt: Date?
    public private(set) var handledWindowLeadMinutes: Int?

    public init() {}

    public mutating func requestCheck() {
        isAlertActive = false
        isCheckPending = true
        remainingQuickRetries = Self.maxQuickRetries
        nextQuickRetryAt = nil
    }

    public mutating func clearAlert() {
        isAlertActive = false
        isCheckPending = false
        remainingQuickRetries = 0
        nextQuickRetryAt = nil
    }

    public mutating func reset() {
        clearAlert()
        handledWindowLeadMinutes = nil
    }

    public mutating func dismissAlert(leadMinutes: Int = Snapshot.defaultStartReminderLeadMinutes) {
        clearAlert()
        handledWindowLeadMinutes = Snapshot.clampedStartReminderLeadMinutes(leadMinutes)
    }

    public func shouldRequestWindowEntryCheck(
        snapshot: Snapshot?,
        now: Date,
        leadMinutes: Int = Snapshot.defaultStartReminderLeadMinutes
    ) -> Bool {
        let clamped = Snapshot.clampedStartReminderLeadMinutes(leadMinutes)
        guard !isAlertActive, !isCheckPending, handledWindowLeadMinutes != clamped,
              let snapshot else { return false }
        return snapshot.needsStartReminder(at: now, leadMinutes: clamped)
    }

    public mutating func requestWindowEntryCheck(
        leadMinutes: Int = Snapshot.defaultStartReminderLeadMinutes
    ) {
        handledWindowLeadMinutes = Snapshot.clampedStartReminderLeadMinutes(leadMinutes)
        requestCheck()
    }

    public mutating func handleLeadMinutesChanged(
        snapshot: Snapshot?,
        now: Date,
        leadMinutes: Int
    ) {
        let clamped = Snapshot.clampedStartReminderLeadMinutes(leadMinutes)
        let inWindow = snapshot?.needsStartReminder(at: now, leadMinutes: clamped) ?? false
        if !inWindow {
            isAlertActive = false
            handledWindowLeadMinutes = nil
        } else if isAlertActive || handledWindowLeadMinutes != nil {
            handledWindowLeadMinutes = clamped
        }
    }

    public func needsQuickRetry(at now: Date) -> Bool {
        isCheckPending && (nextQuickRetryAt.map { now >= $0 } ?? false)
    }

    public mutating func markSyncStarted() {
        nextQuickRetryAt = nil
    }

    public mutating func handleSyncResult(
        snapshot: Snapshot?,
        now: Date,
        leadMinutes: Int = Snapshot.defaultStartReminderLeadMinutes,
        scheduleError: DingTalkError?,
        punchError: DingTalkError?,
        punchesOnly: Bool
    ) {
        guard let snapshot, snapshot.day == WorkClock.day(now) else {
            reset()
            return
        }
        let clamped = Snapshot.clampedStartReminderLeadMinutes(leadMinutes)
        let needsReminder = snapshot.needsStartReminder(at: now, leadMinutes: clamped)
        if !needsReminder {
            isAlertActive = false
        }
        guard isCheckPending else { return }

        let punchesVerified = punchError == nil && snapshot.punchesCheckedAt != nil
        let conclusive: Bool
        switch snapshot.schedule {
        case .work:
            conclusive = scheduleError == nil && punchesVerified
        case .rest:
            conclusive = scheduleError == nil
        case .pending:
            conclusive = !punchesOnly && scheduleError == nil && punchesVerified
        }

        // A dated shift is enough for a local reminder. Keep sync verification separate.
        let offline = snapshot.canRemindOffline(at: now, scheduleError: scheduleError, punchError: punchError)
        isAlertActive = needsReminder && (conclusive || offline)
        if isAlertActive { handledWindowLeadMinutes = clamped }
        // Before the window, release the check so a retry delay cannot block entry.
        if conclusive || (offline && !needsReminder) {
            isCheckPending = false
            remainingQuickRetries = 0
            nextQuickRetryAt = nil
            return
        }

        if scheduleError == .authentication || punchError == .authentication
            || scheduleError == .denied || punchError == .denied
            || scheduleError == .missingCLI || punchError == .missingCLI
        {
            remainingQuickRetries = 0
            nextQuickRetryAt = nil
        } else if remainingQuickRetries > 0 {
            remainingQuickRetries -= 1
            nextQuickRetryAt = now.addingTimeInterval(Self.quickRetryDelay)
        } else {
            nextQuickRetryAt = nil
        }
    }
}
