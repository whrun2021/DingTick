import DingTickCore

extension AttendanceTimer {
    var title: String {
        switch self {
        case .disconnected: "未连接钉钉"
        case .pending: "待同步"
        case .rest: "休息"
        case .beforeStart: "距上班"
        case .startDue: "上班到点"
        case .flexibleStart: "已过上班卡点"
        case .pastFlexibleStart: "已超过弹性时段"
        case .beforeEnd: "距下班"
        case .needsEndConfirmation: "待核对"
        case .endDue: "下班到点"
        case .overtime: "加班中"
        case .completed: "已打卡"
        }
    }

    var symbol: String {
        switch self {
        case .disconnected: "clock"
        case .pending: "arrow.clockwise"
        case .rest: "moon.zzz"
        case .beforeStart: "sunrise"
        case .startDue, .endDue: "bell"
        case .flexibleStart: "hourglass"
        case .pastFlexibleStart: "exclamationmark.circle"
        case .beforeEnd(_, .reference), .needsEndConfirmation: "clock.badge.questionmark"
        case .beforeEnd: "sunset"
        case .overtime: "stopwatch"
        case .completed: "checkmark.circle"
        }
    }

    var showsEndBasis: Bool {
        switch self {
        case .beforeEnd, .needsEndConfirmation, .endDue, .overtime, .completed: true
        default: false
        }
    }

    var timeText: String? {
        switch self {
        case let .beforeStart(seconds): WorkClock.duration(seconds)
        case let .beforeEnd(seconds, source):
            (source == .reference ? "≈ " : "") + WorkClock.duration(seconds)
        case .startDue, .endDue: "00:00:00"
        case let .flexibleStart(seconds), let .pastFlexibleStart(seconds), let .overtime(seconds):
            WorkClock.duration(seconds)
        default: nil
        }
    }

    var accessibilityText: String {
        switch self {
        case let .beforeStart(seconds):
            "距上班还有" + Self.spokenDuration(seconds)
        case .startDue:
            "已到上班卡点，计时归零"
        case let .flexibleStart(seconds):
            "已过上班卡点" + Self.spokenDuration(seconds) + "，仍在弹性时段内"
        case let .pastFlexibleStart(seconds):
            "已过上班卡点" + Self.spokenDuration(seconds) + "，已超过弹性时段"
        case let .beforeEnd(seconds, source):
            (source == .reference ? "暂估距下班还有" : "距下班还有") + Self.spokenDuration(seconds)
        case .needsEndConfirmation:
            "下班卡点待核对"
        case .endDue:
            "已到下班卡点，计时归零"
        case let .overtime(seconds):
            "已加班" + Self.spokenDuration(seconds)
        case .completed:
            "下班已打卡"
        default:
            title
        }
    }

    static func spokenDuration(_ seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = seconds / 60 % 60
        let remainder = seconds % 60
        return (hours > 0 ? "\(hours)小时" : "")
            + (minutes > 0 ? "\(minutes)分钟" : "")
            + (remainder > 0 || hours + minutes == 0 ? "\(remainder)秒" : "")
    }
}
