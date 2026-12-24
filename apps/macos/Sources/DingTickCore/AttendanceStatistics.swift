import Foundation

public struct StatisticsDay: Sendable {
    public let day: String
    public let start: Date?
    public let end: Date?
    public let endNextDay: Bool
    public let overtimeStart: Date?
    public let isRestDay: Bool?
    public let cached: Bool

    public var observedOvertimeStart: Date? {
        guard let start else { return nil }
        if isRestDay == true { return start }
        return overtimeStart.map { max(start, $0) }
    }
    public let work: Int?
    public let overtime: Int?
    public let breakDeducted: Int?
    public let issues: [String]
    public let status: String

    public static func fromHistory(_ snapshot: Snapshot, today: String, cached: Bool) -> StatisticsDay {
        StatisticsDay(snapshot, today: today, flags: snapshot.statisticsFlags ?? [],
                      plannedEnd: snapshot.statisticsPlannedEnd, cached: cached)
    }

    public init(_ snapshot: Snapshot, today: String, flags: [String] = [], plannedEnd: Date? = nil, cached: Bool = false) {
        let a = snapshot.punches[.start], b = snapshot.punches[.end]
        day = snapshot.day
        start = a
        end = b
        endNextDay = b.map { WorkClock.day($0) > snapshot.day } ?? false
        let confirmed = snapshot.target.flatMap { $0.source == .reference ? nil : $0.time }
        let baselineEnd = confirmed ?? plannedEnd
        overtimeStart = baselineEnd
        self.cached = cached
        switch snapshot.schedule {
        case .rest: isRestDay = true
        case .work: isRestDay = false
        case .pending: isRestDay = plannedEnd == nil ? nil : false
        }
        var problems = flags
        if let a, let b, b > a {
            problems.removeAll { $0 == "缺卡" }
            // Clip breaks to the punch interval and subtract their union only once.
            var cursor = a
            var seconds = b.timeIntervalSince(a)
            if let periods = snapshot.breakPeriods {
                var deducted = 0.0
                for period in periods.sorted(by: { $0.start < $1.start }) {
                    let overlap = max(0, min(b, period.end).timeIntervalSince(max(cursor, period.start)))
                    seconds -= overlap
                    deducted += overlap
                    cursor = max(cursor, period.end)
                }
                breakDeducted = Int(deducted)
            } else {
                breakDeducted = nil
            }
            work = Int(seconds)
            overtime = (snapshot.schedule == .rest ? a : baselineEnd.map { max(a, $0) })
                .map { max(0, Int(b.timeIntervalSince($0))) }
        } else {
            work = nil
            overtime = nil
            breakDeducted = nil
            let checkedDay = snapshot.punchesCheckedAt.map(WorkClock.day) ?? ""
            let verifiedAfterDay = snapshot.statisticsFlags != nil && checkedDay > day
            if a != nil && b != nil { problems.append("时间异常") }
            else if (!cached || verifiedAfterDay) && day < today
                && (flags.contains("缺卡") || (snapshot.schedule != .rest && (a != nil || b != nil))) {
                problems.removeAll { $0 == "缺卡" }
                problems.append(a == nil && b == nil ? "全天缺卡" : a == nil ? "缺上班卡" : "缺下班卡")
            }
        }
        issues = problems
        if !problems.isEmpty { status = problems.joined(separator: " · ") }
        else if work != nil { status = "已完成" }
        else if snapshot.schedule == .rest { status = "休息" }
        else if a != nil || b != nil { status = cached ? "待确认" : "待补全" }
        else { status = "无记录" }
    }
}

public enum WeekStartDay: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case monday
    case sunday

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .monday: "周一"
        case .sunday: "周日"
        }
    }

    public var rangeLabel: String {
        switch self {
        case .monday: "周一至周日"
        case .sunday: "周日至周六"
        }
    }

    public var weekdayHeaders: [String] {
        switch self {
        case .monday: ["一", "二", "三", "四", "五", "六", "日"]
        case .sunday: ["日", "一", "二", "三", "四", "五", "六"]
        }
    }

    public func isWeekendColumn(_ column: Int) -> Bool {
        switch self {
        case .monday: column >= 5
        case .sunday: column == 0 || column == 6
        }
    }

    public static func resolve(_ rawValue: String?) -> WeekStartDay {
        rawValue.flatMap(Self.init(rawValue:)) ?? .monday
    }
}

public struct StatisticsMonth: Sendable {
    public let first: Date
    public let offset: Int
    public let dates: [Date]
    public let weekStartDay: WeekStartDay

    public init(containing date: Date, weekStartDay: WeekStartDay = .monday) {
        let calendar = WorkClock.calendar
        let beginning = calendar.dateInterval(of: .month, for: date)!.start
        first = beginning
        self.weekStartDay = weekStartDay
        let weekday = calendar.component(.weekday, from: beginning)
        offset = weekStartDay == .sunday ? (weekday - 1) : (weekday + 5) % 7
        dates = calendar.range(of: .day, in: .month, for: beginning)!.map {
            calendar.date(byAdding: .day, value: $0 - 1, to: beginning)!
        }
    }

    public var gridDates: [Date] {
        let count = (offset + dates.count + 6) / 7
        return (0..<(count * 7)).map { index in
            WorkClock.calendar.date(byAdding: .day, value: index - offset, to: first)!
        }
    }

    public func weeks(through today: Date) -> [[String]] {
        let count = (offset + dates.count + 6) / 7
        return (0..<count).map { week in
            (0..<7).compactMap { index -> String? in
                let date = first.addingTimeInterval(Double(7 * week + index - offset) * 86400)
                return date <= today ? WorkClock.day(date) : nil
            }
        }.filter { !$0.isEmpty }
    }
}

public enum StatisticsFormat {
    public struct DurationSegment: Sendable, Equatable {
        public let value: String
        public let unit: String

        public init(value: String, unit: String) {
            self.value = value
            self.unit = unit
        }
    }

    public static func durationSegments(_ seconds: Int?) -> [DurationSegment]? {
        guard let seconds else { return nil }
        if seconds <= 0 {
            return [DurationSegment(value: "0", unit: "分钟")]
        }
        if seconds < 60 {
            return [DurationSegment(value: "<1", unit: "分钟")]
        }
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        if hours == 0 {
            return [DurationSegment(value: "\(minutes)", unit: "分钟")]
        }
        if minutes == 0 {
            return [DurationSegment(value: "\(hours)", unit: "小时")]
        }
        return [
            DurationSegment(value: "\(hours)", unit: "小时"),
            DurationSegment(value: "\(minutes)", unit: "分"),
        ]
    }

    public static func inlineDuration(_ seconds: Int?) -> String {
        guard let segments = durationSegments(seconds) else { return "—" }
        return segments.map { $0.value + $0.unit }.joined()
    }

    public static func compactDuration(_ seconds: Int?) -> String {
        guard let seconds else { return "—" }
        if seconds <= 0 { return "0m" }
        if seconds < 60 { return "<1m" }
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        if hours == 0 { return "\(minutes)m" }
        if minutes == 0 { return "\(hours)h" }
        return "\(hours)h\(minutes)m"
    }

    public static func clockTimeParts(_ date: Date?) -> (hm: String, seconds: String?)? {
        guard let date else { return nil }
        let hm = WorkClock.time(date, seconds: false)
        let sec = WorkClock.calendar.component(.second, from: date)
        return (hm, sec == 0 ? nil : String(format: ":%02d", sec))
    }

    public static func weekdayShort(for date: Date) -> String {
        let idx = (WorkClock.calendar.component(.weekday, from: date) + 5) % 7
        return "周" + String(Array("一二三四五六日")[idx])
    }

    public static func weekdayShort(for dayString: String) -> String {
        guard let date = WorkClock.date("00:00", on: dayString) else { return "" }
        return weekdayShort(for: date)
    }

    public static func monthTitle(for date: Date) -> String {
        let parts = WorkClock.calendar.dateComponents([.year, .month], from: date)
        return "\(parts.year ?? 0)年\(parts.month ?? 0)月"
    }

    public static func detailDateTitle(for date: Date, relativeTo today: Date) -> String {
        let calendar = WorkClock.calendar
        let selectedParts = calendar.dateComponents([.year, .month, .day], from: date)
        let todayParts = calendar.dateComponents([.year], from: today)
        let base = "\(selectedParts.month ?? 0)月\(selectedParts.day ?? 0)日 \(weekdayShort(for: date))"
        if selectedParts.year == todayParts.year {
            return base
        }
        return "\(selectedParts.year ?? 0)年\(base)"
    }

    public static func anomalyDateLabel(for dayString: String) -> String {
        let parts = dayString.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].count == 2, parts[2].count == 2 else {
            return String(dayString.suffix(5))
        }
        return "\(parts[1])月\(parts[2])日"
    }
}
