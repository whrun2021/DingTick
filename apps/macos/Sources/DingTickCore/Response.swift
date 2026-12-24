import Foundation

enum Response {
    private typealias Object = [String: Any]

    static func accounts(_ data: Data) throws -> [Account] {
        let root = try json(data)
        var accounts: [Account] = []
        func visit(_ value: Any) {
            if let array = value as? [Any] {
                array.forEach(visit)
            } else if let row = value as? Object {
                if let id = string(row["profile"]),
                   let account = Account(id: id, organization: string(row["corpName"]), name: string(row["userName"])),
                   !accounts.contains(where: { $0.id == id }) {
                    accounts.append(account)
                }
                for key in ["profiles", "result", "data"] {
                    if let child = row[key] { visit(child) }
                }
            }
        }
        visit(root)
        return accounts
    }

    static func confirmedLogout(_ data: Data) -> Bool {
        guard let object = try? json(data) as? Object else { return false }
        let status = object["data"] as? Object ?? object["result"] as? Object ?? object
        return status["authenticated"] as? Bool == false
            && (string(status["reason"]) ?? "").isEmpty
            && !["unknown", "not_checked"].contains(string(status["verification"]) ?? "")
    }

    static func hasBusinessError(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object else { return false }
        for object in [root, root["data"] as? Object, root["result"] as? Object].compactMap({ $0 }) {
            if object["ok"] as? Bool == false || object["success"] as? Bool == false { return true }
            if let error = object["error"], !(error is NSNull), string(error) != "" { return true }
            if let code = first(object, ["errcode", "errCode", "errorCode", "dingOpenErrcode"]),
               let code = string(code), code != "0" { return true }
        }
        return false
    }

    static func schedule(_ data: Data, userID: String, day: String) throws -> Schedule {
        if data.allSatisfy({ [9, 10, 13, 32].contains($0) }) { return .pending }
        return try schedule(in: json(data), userID: userID, day: day, requireDate: false)
    }

    static func upcomingSchedules(_ data: Data, account: Account, days: [String], checkedAt: Date) throws -> [Snapshot] {
        let root = try json(data)
        return days.compactMap { day in
            let schedule = schedule(in: root, userID: account.userID, day: day, requireDate: true)
            guard schedule != .pending else { return nil }
            var snapshot = Snapshot(accountID: account.id, day: day)
            snapshot.schedule = schedule
            snapshot.scheduleCheckedAt = checkedAt
            return snapshot
        }
    }

    private static func schedule(in root: Any, userID: String, day: String, requireDate: Bool) -> Schedule {
        var starts = Set<Date>()
        var ends = Set<Date>()
        var adjustments = Set<Date>()
        var classIDs = Set<String>()
        var explicitRest = false
        rows(root, userID: userID, day: day, requireDate: requireDate) { row, keyedPunch in
            if let rest = first(row, ["isRest", "rest", "isRestDay"]),
               ["true", "1", "yes", "y"].contains((string(rest) ?? "").lowercased()) {
                explicitRest = true
                return
            }
            if let id = string(first(row, ["classId"])), let number = Int64(id), number > 0 {
                classIDs.insert(String(number))
            }
            guard let punch = punch(row, keyedPunch),
                  let planned = time(first(row, ["checkDateTime", "planCheckTime"]), on: day) else { return }
            switch punch {
            case .start: starts.insert(planned)
            case .end:
                ends.insert(planned)
                if let changed = time(first(row, ["changedCheckTime"]), on: day) { adjustments.insert(changed) }
            }
        }
        if starts.isEmpty, ends.isEmpty { return explicitRest ? .rest : .pending }
        guard !explicitRest, starts.count == 1, ends.count == 1, adjustments.count <= 1,
              let start = starts.first, let end = ends.first, start < end else { return .pending }
        return .work(Shift(
            start: start, end: end, adjustedEnd: adjustments.first.flatMap { $0 > start ? $0 : nil },
            classID: classIDs.count == 1 ? classIDs.first : nil
        ))
    }

    static func breaks(_ data: Data, classID: String, day: String) throws -> [DateInterval] {
        let root = try json(data)
        guard let envelope = root as? Object, let result = envelope["result"] as? Object,
              let shift = result["shiftVO"] as? Object,
              let sections = shift["sections"] as? [Object], !sections.isEmpty else {
            throw DingTalkError.unexpectedResponse
        }
        if let returnedID = string(shift["id"] ?? shift["classId"]), returnedID != classID {
            throw DingTalkError.unexpectedResponse
        }

        var periods: [DateInterval] = []
        for section in sections {
            guard let rests = section["rests"], !(rests is NSNull) else { continue }
            guard let marks = rests as? [Object] else { throw DingTalkError.unexpectedResponse }
            let endpoints = try marks.map { row -> (kind: Punch, date: Date) in
                guard let kind = punch(row, nil), let value = string(first(row, ["checkTime"])),
                      let date = templateTime(value, on: day) else {
                    throw DingTalkError.unexpectedResponse
                }
                return (kind, date)
            }.sorted { $0.date < $1.date }
            guard endpoints.count.isMultiple(of: 2) else { throw DingTalkError.unexpectedResponse }
            for index in stride(from: 0, to: endpoints.count, by: 2) {
                let (begin, end) = (endpoints[index], endpoints[index + 1])
                guard begin.kind == .start, end.kind == .end, begin.date < end.date else {
                    throw DingTalkError.unexpectedResponse
                }
                periods.append(DateInterval(start: begin.date, end: end.date))
            }
        }
        return Array(Set(periods)).sorted { $0.start < $1.start }
    }

    private static func templateTime(_ value: String, on day: String) -> Date? {
        // The CLI encodes recurring shift clock times as milliseconds on the Unix epoch date.
        if let milliseconds = Double(value), (0..<86_400_000).contains(milliseconds) {
            let template = Date(timeIntervalSince1970: milliseconds / 1000)
            return WorkClock.date(WorkClock.time(template, seconds: true), on: day)
        }
        return time(value, on: day)
    }

    static func punches(_ data: Data, userID: String, day: String) throws -> [Punch: Date] {
        try punchResult(data, userID: userID, day: day, today: day).punches
    }

    static func punchResult(_ data: Data, userID: String, day: String, today: String) throws
        -> (punches: [Punch: Date], flags: [String], plannedEnd: Date?) {
        let root = try json(data)
        guard let envelope = root as? Object, let payload = envelope["data"] as? Object,
              let records = payload["records"] as? [Object] else {
            throw DingTalkError.unexpectedResponse
        }
        var punches: [Punch: Date] = [:]
        var flags = Set<String>()
        var targets = Set<Date>()
        for row in records {
            let name = string(first(row, ["timeResult"]))?.lowercased() ?? ""
            guard string(first(row, ["userId"])) == userID,
                  let workDate = string(first(row, ["workDate"])),
                  WorkClock.parseAbsolute(workDate).map(WorkClock.day) == day,
                  let punch = punch(row, nil) else { continue }
            if punch == .end, let target = time(first(row, ["baseCheckTime", "planCheckTime"]), on: day, allowNextMorning: true) {
                targets.insert(target)
            }
            switch name {
            case "late", "seriouslate": flags.insert("迟到")
            case "early": flags.insert("早退")
            case "absenteeism" where day < today: flags.insert("旷工")
            case "notsigned" where day < today: flags.insert("缺卡")
            default: break
            }
            guard name != "notsigned",
                  let actual = time(first(row, ["userCheckTime", "actualCheckTime"]), on: day, allowNextMorning: punch == .end) else { continue }
            if name == "absenteeism" {
                // A result can have a default timestamp even when no associated punch exists.
                guard let recordID = string(first(row, ["recordId"])), let value = Int64(recordID),
                      value > 0 else { continue }
            }
            if let existing = punches[punch] {
                punches[punch] = punch == .start ? min(actual, existing) : max(actual, existing)
            } else {
                punches[punch] = actual
            }
        }
        return (punches, flags.sorted(), targets.count == 1 ? targets.first : nil)
    }

    private static func rows(_ value: Any, userID: String, day: String, requireDate: Bool, keyedPunch: Punch? = nil,
                             use: (Object, Punch?) -> Void) {
        if let array = value as? [Any] {
            for item in array {
                rows(item, userID: userID, day: day, requireDate: requireDate, keyedPunch: keyedPunch, use: use)
            }
            return
        }
        guard let row = value as? Object else { return }
        if let user = string(first(row, ["userId", "userid", "staffId"])), user != userID { return }
        let workDate = string(first(row, ["workDate", "workDay", "scheduleDate", "attendanceDate"]))
        if let workDate, WorkClock.parseAbsolute(workDate).map(WorkClock.day) != day { return }
        // In a range query a bare time or rest flag must never be applied to every date.
        let needsDate = requireDate && workDate == nil
        if !needsDate || string(first(row, ["checkDateTime", "planCheckTime"]))
            .flatMap(WorkClock.parseAbsolute).map(WorkClock.day) == day {
            use(row, keyedPunch)
        }
        for (key, child) in row where child is [Any] || child is Object {
            rows(child, userID: userID, day: day, requireDate: needsDate,
                 keyedPunch: Punch(rawValue: key) ?? keyedPunch, use: use)
        }
    }

    private static func json(_ data: Data) throws -> Any {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed),
              root is Object || root is [Any] || root is NSNull,
              !hasBusinessError(data) else { throw DingTalkError.unexpectedResponse }
        return root
    }

    private static func punch(_ row: Object, _ fallback: Punch?) -> Punch? {
        if let kind = string(first(row, ["checkType", "checkTimeType"])) {
            return Punch.allCases.first { $0.rawValue.caseInsensitiveCompare(kind) == .orderedSame }
        }
        return fallback
    }

    private static func time(_ value: Any?, on day: String, allowNextMorning: Bool = false) -> Date? {
        guard let value = string(value),
              let date = WorkClock.parseAbsolute(value) ?? WorkClock.date(value, on: day) else { return nil }
        if WorkClock.day(date) == day { return date }
        if allowNextMorning, let dayStart = WorkClock.date("00:00", on: day) {
            let offset = date.timeIntervalSince(dayStart)
            if offset >= 86_400 && offset < 36 * 3600 { return date }
        }
        return nil
    }

    private static func first(_ row: Object, _ keys: [String]) -> Any? {
        for key in keys {
            let snake = key.reduce(into: "") {
                $0 += $1.isUppercase ? "_" + $1.lowercased() : String($1)
            }
            for spelling in [key, snake] {
                if let value = row[spelling], !(value is NSNull), string(value) != "" { return value }
            }
        }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        return (value as? NSNumber)?.stringValue
    }
}
