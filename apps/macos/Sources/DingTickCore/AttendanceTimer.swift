import Foundation

public enum AttendanceTimer: Equatable, Sendable {
    case disconnected
    case pending
    case rest
    case beforeStart(seconds: Int)
    case startDue
    case flexibleStart(seconds: Int)
    case pastFlexibleStart(seconds: Int)
    case beforeEnd(seconds: Int, source: Target.Source)
    case needsEndConfirmation
    case endDue
    case overtime(seconds: Int)
    case completed(punch: Date, overtime: Int?)

    public init(snapshot: Snapshot?, now: Date) {
        guard let snapshot else { self = .disconnected; return }
        guard snapshot.day == WorkClock.day(now) else { self = .pending; return }
        let target = snapshot.target
        let confirmedEnd = target.flatMap { $0.source == .reference ? nil : $0.time }

        if let punch = snapshot.punches[.end] {
            let overtime = confirmedEnd.map { Int(max(0, punch.timeIntervalSince($0))) }
            self = .completed(punch: punch, overtime: overtime)
            return
        }
        guard snapshot.schedule != .rest else { self = .rest; return }
        guard let shift = snapshot.shift, let target else { self = .pending; return }

        if now >= target.time {
            if confirmedEnd == nil {
                self = .needsEndConfirmation
            } else {
                let elapsed = Int(now.timeIntervalSince(target.time))
                self = elapsed == 0 ? .endDue : .overtime(seconds: elapsed)
            }
        } else if snapshot.punches[.start] != nil {
            let remaining = Int(ceil(target.time.timeIntervalSince(now)))
            self = .beforeEnd(seconds: remaining, source: target.source)
        } else if now < shift.start {
            self = .beforeStart(seconds: Int(ceil(shift.start.timeIntervalSince(now))))
        } else {
            let elapsed = Int(now.timeIntervalSince(shift.start))
            let flexibleSeconds = Int(shift.flexibleUntil.timeIntervalSince(shift.start))
            if elapsed == 0 {
                self = .startDue
            } else if elapsed <= flexibleSeconds {
                self = .flexibleStart(seconds: elapsed)
            } else {
                self = .pastFlexibleStart(seconds: elapsed)
            }
        }
    }
}
