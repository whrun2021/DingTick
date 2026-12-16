import Foundation

package struct AttendanceDialState {
    package struct Marker: Equatable {
        package enum Status: Equatable {
            case recorded
            case pending
            case due
            case unverified
        }

        package let time: Date
        package let status: Status
    }

    package let shift: Shift?
    package let breaks: [DateInterval]
    package let endTarget: Target?
    package let start: Marker?
    package let end: Marker?
    package let now: Date

    package var shiftProgress: Double? {
        guard let shift else { return nil }
        let effectiveEnd = max(shift.end, endTarget?.time ?? shift.end)
        let total = effectiveEnd.timeIntervalSince(shift.start)
        guard total > 0 else { return nil }
        let ratio = now.timeIntervalSince(shift.start) / total
        return min(max(ratio, 0), 1)
    }

    package init?(snapshot: Snapshot, now: Date, punchSyncFailed: Bool) {
        guard snapshot.day == WorkClock.day(now),
              snapshot.shift != nil || !snapshot.punches.isEmpty else { return nil }

        let shift = snapshot.shift
        let target = snapshot.target
        let verified = snapshot.punchesCheckedAt != nil && !punchSyncFailed
        self.shift = shift
        breaks = snapshot.breakPeriods ?? []
        endTarget = target
        self.now = now
        start = Self.marker(actual: snapshot.punches[.start], target: shift?.start, now: now, verified: verified)

        // A reference time can locate an unverified record, but can't establish that a punch is due.
        let endTime = target?.source == .reference && verified ? nil : target?.time
        end = Self.marker(actual: snapshot.punches[.end], target: endTime, now: now, verified: verified)
    }

    private static func marker(actual: Date?, target: Date?, now: Date, verified: Bool) -> Marker? {
        if let actual { return Marker(time: actual, status: .recorded) }
        guard let target else { return nil }
        let status: Marker.Status = if !verified {
            .unverified
        } else if now >= target {
            .due
        } else {
            .pending
        }
        return Marker(time: target, status: status)
    }
}
