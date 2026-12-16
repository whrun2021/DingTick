import Foundation

/// Success timestamps survive relaunch. Verification only applies to the current session and day.
public struct SyncHealth: Sendable {
    public private(set) var scheduleVerified = false
    public private(set) var punchesVerified = false
    public private(set) var retryDelay: TimeInterval?

    public init() {}

    public mutating func record(schedule: Schedule, scheduleError: DingTalkError?,
                                punchError: DingTalkError?, punchesOnly: Bool) {
        if !punchesOnly {
            scheduleVerified = scheduleError == nil && schedule != .pending
        }
        punchesVerified = punchError == nil
        let errors = [scheduleError, punchError]
        if errors.contains(.offline) || errors.contains(.timeout) {
            if !punchesOnly || retryDelay == nil {
                retryDelay = min(300, (retryDelay ?? 15) * 2)
            }
        } else {
            retryDelay = nil
        }
    }
}

public extension DingTalkError {
    var recoveryMessage: String {
        switch self {
        case .offline: "网络不可用，请检查连接。恢复后可立即刷新。"
        case .timeout: "连接超时，请检查网络或稍后刷新。"
        case .denied: "权限不足，请联系组织管理员开通考勤接口权限。"
        case .authentication: "钉钉登录已失效，请重新登录。"
        default: message
        }
    }
}
