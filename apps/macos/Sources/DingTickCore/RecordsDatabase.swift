import Foundation
import SQLite3

/// Each operation owns a short-lived connection. No connection crosses an await.
public struct RecordsDatabase: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    private static let schema = """
    CREATE TABLE IF NOT EXISTS attendance_days (
        account_id TEXT NOT NULL, day TEXT NOT NULL,
        clock_in_ms INTEGER, clock_out_ms INTEGER, planned_end_ms INTEGER,
        snapshot BLOB NOT NULL, PRIMARY KEY (account_id, day)
    );
    CREATE TABLE IF NOT EXISTS overtime_submissions (
        account_id TEXT NOT NULL, process_code TEXT NOT NULL,
        day TEXT NOT NULL, start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
        initiated_ms INTEGER NOT NULL, instance_id TEXT,
        PRIMARY KEY (account_id, process_code, start_ms, end_ms),
        CHECK (start_ms < end_ms)
    );
    CREATE TABLE IF NOT EXISTS overtime_applications (
        account_id TEXT NOT NULL, process_code TEXT NOT NULL,
        day TEXT NOT NULL, start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
        instance_id TEXT NOT NULL, status TEXT NOT NULL,
        PRIMARY KEY (account_id, process_code, instance_id, start_ms, end_ms),
        CHECK (start_ms < end_ms)
    );
    CREATE INDEX IF NOT EXISTS application_days ON overtime_applications(account_id, day);
    CREATE TABLE IF NOT EXISTS record_versions (name TEXT PRIMARY KEY, revision INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS overtime_preview (
        account_id TEXT PRIMARY KEY, rule BLOB, process_code TEXT, template_name TEXT
    );
    PRAGMA user_version = 2;
    """

    private func read<T>(_ body: (Connection) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let db = try Connection(url: url)
        try db.exec("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
        let version = try db.query("PRAGMA user_version") { sqlite3_column_int($0, 0) }.first
        switch version {
        case 0, 1:
            try db.transaction {
                let current = try db.query("PRAGMA user_version") { sqlite3_column_int($0, 0) }.first
                if current == 0 || current == 1 {
                    try db.exec(Self.schema)
                }
            }
        case 2: break
        default: throw DatabaseError.incompatible
        }
        return try body(db)
    }

    public func save(_ snapshots: [Snapshot], importing: Bool = false) throws {
        guard !snapshots.isEmpty else { return }
        try read { db in
            try db.transaction {
                let insert = importing ? "INSERT OR IGNORE" : "INSERT OR REPLACE"
                for s in snapshots {
                    let end = s.target?.source == .reference ? s.statisticsPlannedEnd ?? s.target?.time
                        : s.target?.time ?? s.statisticsPlannedEnd
                    try db.run("""
                        \(insert) INTO attendance_days
                        (account_id, day, clock_in_ms, clock_out_ms, planned_end_ms, snapshot)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """, [.text(s.accountID), .text(s.day), .date(s.punches[.start]),
                              .date(s.punches[.end]), .date(end), .blob(try JSONEncoder().encode(s))])
                }
            }
        }
    }

    public func snapshots(accountID: String, from first: String, through last: String) throws -> [Snapshot] {
        try read { db in
            try db.query("""
                SELECT day, snapshot FROM attendance_days
                WHERE account_id = ? AND day BETWEEN ? AND ? ORDER BY day
                """, [.text(accountID), .text(first), .text(last)]) { row in
                guard let bytes = sqlite3_column_blob(row, 1) else { throw DatabaseError.invalidRow }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 1)))
                let s = try JSONDecoder().decode(Snapshot.self, from: data)
                guard s.accountID == accountID, s.day == text(row, 0) else { throw DatabaseError.invalidRow }
                return s
            }
        }
    }

    struct Submission {
        let accountID: String
        let processCode: String
        let start: Date
        let end: Date
        let initiated: Date
        let instanceID: String?
    }

    // A missing revision distinguishes first launch from a legitimately empty ledger.
    func submissions() throws -> (revision: Int64, rows: [Submission])? {
        try read { db in
            guard let revision = try db.ledgerRevision() else { return nil }
            let rows = try db.query("""
                SELECT account_id, process_code, start_ms, end_ms, initiated_ms, instance_id
                FROM overtime_submissions
                """) { row in
                let entry = Submission(accountID: text(row, 0), processCode: text(row, 1),
                                       start: date(row, 2), end: date(row, 3), initiated: date(row, 4),
                                       instanceID: sqlite3_column_type(row, 5) == SQLITE_NULL ? nil : text(row, 5))
                guard !entry.accountID.isEmpty, !entry.processCode.isEmpty, entry.start < entry.end,
                      entry.instanceID?.isEmpty != true else { throw DatabaseError.invalidRow }
                return entry
            }
            return (revision, rows)
        }
    }

    func saveSubmissions(_ entries: [Submission], replacing revision: Int64?) throws {
        try read { db in
            try db.transaction {
                // Never overwrite another instance's preflight reservation or receipt.
                guard try db.ledgerRevision() == revision else { throw DatabaseError.staleLedger }
                try db.run("DELETE FROM overtime_submissions")
                for entry in entries {
                    try db.run("""
                        INSERT INTO overtime_submissions
                        (account_id, process_code, day, start_ms, end_ms, initiated_ms, instance_id)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, [.text(entry.accountID), .text(entry.processCode), .text(WorkClock.day(entry.start)),
                              .date(entry.start), .date(entry.end), .date(entry.initiated),
                              entry.instanceID.map(Value.text) ?? .null])
                }
                try db.run("""
                    INSERT INTO record_versions VALUES ('submissions', 1)
                    ON CONFLICT(name) DO UPDATE SET revision = revision + 1
                    """)
            }
        }
    }

    func recordApplications(accountID: String, processCode: String,
                            records: [AppliedOvertimeRecord], inactiveIDs: Set<String>) throws {
        guard !records.isEmpty || !inactiveIDs.isEmpty else { return }
        let key: [Value] = [.text(accountID), .text(processCode)]
        try read { db in
            try db.transaction {
                for record in records {
                    try db.run("""
                        INSERT OR REPLACE INTO overtime_applications
                        (account_id, process_code, day, start_ms, end_ms, instance_id, status)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, key + [.text(record.day), .date(record.start), .date(record.end),
                                    .text(record.instanceID), .text(record.status)])
                }
                for id in inactiveIDs {
                    let args = key + [.text(id)]
                    try db.run("""
                        INSERT OR IGNORE INTO overtime_applications
                        SELECT account_id, process_code, day, start_ms, end_ms, instance_id, 'INACTIVE'
                        FROM overtime_submissions WHERE account_id = ? AND process_code = ? AND instance_id = ?
                        """, args)
                    try db.run("""
                        UPDATE overtime_applications SET status = 'INACTIVE'
                        WHERE account_id = ? AND process_code = ? AND instance_id = ?
                        """, args)
                }
            }
        }
    }

    // Only persist display metadata. Approval forms and submission permissions require a live request.
    public func saveOvertimePreview(accountID: String, rule: OvertimeRule, template: OvertimeTemplate?) throws {
        guard rule.source != .default || template != nil else { return }
        let data: Value = rule.source == .default ? .null : .blob(try JSONEncoder().encode(rule))
        try read { db in
            try db.run("""
                INSERT INTO overtime_preview (account_id, rule, process_code, template_name) VALUES (?, ?, ?, ?)
                ON CONFLICT(account_id) DO UPDATE SET rule = coalesce(excluded.rule, rule),
                    process_code = coalesce(excluded.process_code, process_code),
                    template_name = coalesce(excluded.template_name, template_name)
                """, [.text(accountID), data, template.map { .text($0.processCode) } ?? .null,
                      template.map { .text($0.name) } ?? .null])
        }
    }

    public struct OvertimePreview: Sendable {
        public let rule: OvertimeRule
        public let templateName: String?
        public let records: [AppliedOvertimeRecord]
    }

    public func overtimePreview(accountID: String, month: String, processCode: String?) throws -> OvertimePreview {
        try read { db in
            let saved = try db.query("SELECT rule, process_code, template_name FROM overtime_preview WHERE account_id = ?",
                                     [.text(accountID)]) { row in
                let rule = sqlite3_column_blob(row, 0).flatMap { bytes in
                    try? JSONDecoder().decode(OvertimeRule.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0))))
                }
                return (rule: rule, code: text(row, 1), name: text(row, 2))
            }.first
            let requested = processCode?.isEmpty == false ? processCode : nil
            let savedCode = saved?.code.isEmpty == false ? saved?.code : nil
            let code = requested ?? savedCode
            let records = try applications(in: db, accountID: accountID, month: month, processCode: code)
            let name = (savedCode != nil && savedCode == code && saved?.name.isEmpty == false) ? saved?.name : nil
            return OvertimePreview(rule: saved?.rule ?? .fallback, templateName: name,
                                   records: records.filter { $0.status != "INACTIVE" })
        }
    }

    public struct CacheSummary: Equatable, Sendable {
        public let statisticsDays: Int
        public let overtimeRecords: Int
        public let hasOvertimePreview: Bool

        public init(statisticsDays: Int, overtimeRecords: Int, hasOvertimePreview: Bool) {
            self.statisticsDays = statisticsDays
            self.overtimeRecords = overtimeRecords
            self.hasOvertimePreview = hasOvertimePreview
        }

        public var hasStatisticsCache: Bool { statisticsDays > 0 }
        public var hasOvertimeCache: Bool { overtimeRecords > 0 || hasOvertimePreview }
    }

    public func cacheSummary(accountID: String, beforeDay: String) throws -> CacheSummary {
        try read { db in
            let stats = try db.query(
                "SELECT COUNT(*) FROM attendance_days WHERE account_id = ? AND day < ?",
                [.text(accountID), .text(beforeDay)]
            ) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
            let overtime = try db.query(
                "SELECT COUNT(*) FROM overtime_applications WHERE account_id = ?",
                [.text(accountID)]
            ) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
            let preview = try db.query(
                "SELECT COUNT(*) FROM overtime_preview WHERE account_id = ?",
                [.text(accountID)]
            ) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
            return CacheSummary(statisticsDays: stats, overtimeRecords: overtime, hasOvertimePreview: preview > 0)
        }
    }

    /// Clears historical statistics snapshots strictly before `beforeDay`, preserving today and upcoming schedules.
    @discardableResult
    public func clearStatisticsCache(accountID: String, beforeDay: String) throws -> Int {
        try read { db in
            var removed = 0
            try db.transaction {
                try db.run(
                    "DELETE FROM attendance_days WHERE account_id = ? AND day < ?",
                    [.text(accountID), .text(beforeDay)]
                )
                removed = db.changes()
            }
            return removed
        }
    }

    /// Clears read-only overtime caches only. Never deletes `overtime_submissions` (anti-duplicate ledger).
    @discardableResult
    public func clearOvertimeCache(accountID: String) throws -> Int {
        try read { db in
            var removed = 0
            try db.transaction {
                try db.run("DELETE FROM overtime_applications WHERE account_id = ?", [.text(accountID)])
                removed += db.changes()
                try db.run("DELETE FROM overtime_preview WHERE account_id = ?", [.text(accountID)])
                removed += db.changes()
            }
            return removed
        }
    }

    /// Read-only history. Never use this list to certify a live approval check.
    public func applications(accountID: String, month: String, processCode: String? = nil) throws -> [AppliedOvertimeRecord] {
        try read { db in
            try applications(in: db, accountID: accountID, month: month, processCode: processCode)
        }
    }

    private func applications(in db: Connection, accountID: String, month: String, processCode: String? = nil) throws -> [AppliedOvertimeRecord] {
        try db.query("""
            SELECT day, start_ms, end_ms, instance_id, status
            FROM overtime_applications
            WHERE account_id = ?1 AND day BETWEEN ?2 AND ?3
              AND (?4 IS NULL OR process_code = ?4)
            UNION ALL
            SELECT day, start_ms, end_ms, coalesce(instance_id, ''),
                   CASE WHEN instance_id IS NULL THEN 'PENDING' ELSE 'SUBMITTED' END
            FROM overtime_submissions AS s
            WHERE account_id = ?1 AND day BETWEEN ?2 AND ?3
              AND (?4 IS NULL OR process_code = ?4) AND NOT EXISTS (
                SELECT 1 FROM overtime_applications AS a
                WHERE a.account_id = s.account_id AND a.process_code = s.process_code
                  AND a.instance_id = s.instance_id AND a.start_ms = s.start_ms AND a.end_ms = s.end_ms
            )
            ORDER BY start_ms DESC, end_ms DESC
            """, [.text(accountID), .text(month + "-01"), .text(month + "-31"), processCode.map(Value.text) ?? .null]) { row in
            AppliedOvertimeRecord(start: date(row, 1), end: date(row, 2),
                                  instanceID: text(row, 3), status: text(row, 4))
        }
    }
}

private enum DatabaseError: Error {
    case sqlite(Int32), incompatible, invalidRow, staleLedger
}

private func text(_ row: OpaquePointer, _ index: Int32) -> String {
    sqlite3_column_text(row, index).map { String(cString: $0) } ?? ""
}

private func date(_ row: OpaquePointer, _ index: Int32) -> Date {
    Date(timeIntervalSince1970: Double(sqlite3_column_int64(row, index)) / 1000)
}

private enum Value {
    case text(String), date(Date?), blob(Data), null
}

private final class Connection {
    private let handle: OpaquePointer

    init(url: URL) throws {
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard code == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw DatabaseError.sqlite(code)
        }
        self.handle = handle
        sqlite3_busy_timeout(handle, 5000)
    }

    deinit { sqlite3_close(handle) }

    func exec(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw DatabaseError.sqlite(code) }
    }

    func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try body()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    func ledgerRevision() throws -> Int64? {
        try query("SELECT revision FROM record_versions WHERE name = 'submissions'") {
            sqlite3_column_int64($0, 0)
        }.first
    }

    func run(_ sql: String, _ args: [Value] = []) throws {
        _ = try query(sql, args) { _ in () }
    }

    func changes() -> Int {
        Int(sqlite3_changes(handle))
    }

    func query<T>(_ sql: String, _ args: [Value] = [], map: (OpaquePointer) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw DatabaseError.sqlite(result) }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in args.enumerated() {
            let i = Int32(offset + 1)
            let code: Int32
            switch value {
            case let .text(string): code = sqlite3_bind_text(statement, i, string, -1, transient)
            case let .date(date?):
                guard let ms = Int64(exactly: (date.timeIntervalSince1970 * 1000).rounded()) else {
                    throw DatabaseError.invalidRow
                }
                code = sqlite3_bind_int64(statement, i, ms)
            case let .blob(data):
                code = data.withUnsafeBytes { sqlite3_bind_blob(statement, i, $0.baseAddress, Int32($0.count), transient) }
            case .null, .date(nil): code = sqlite3_bind_null(statement, i)
            }
            guard code == SQLITE_OK else { throw DatabaseError.sqlite(code) }
        }
        var rows = [T]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(try map(statement))
            case SQLITE_DONE: return rows
            default: throw DatabaseError.sqlite(sqlite3_errcode(handle))
            }
        }
    }
}
