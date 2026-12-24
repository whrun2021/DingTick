import Foundation

private struct SubmissionKey: Hashable, Codable, Sendable {
    let accountID: String
    let processCode: String
}

private actor SubmissionLedger {
    struct Entry: Codable {
        let record: AppliedOvertimeRecord
        let since: Date
    }
    private let url: URL?
    private let database: RecordsDatabase?
    private var entries: [SubmissionKey: [Entry]] = [:]
    private var revision: Int64 = 1
    private var readable = true

    init(url: URL?, database: RecordsDatabase?) {
        self.url = url
        self.database = database
        do {
            if let stored = try database?.submissions() {
                revision = stored.revision
                for row in stored.rows {
                    let key = SubmissionKey(accountID: row.accountID, processCode: row.processCode)
                    let record = AppliedOvertimeRecord(start: row.start, end: row.end,
                        instanceID: row.instanceID ?? UUID().uuidString,
                        status: row.instanceID == nil ? "PENDING" : "SUBMITTED")
                    entries[key, default: []].append(Entry(record: record, since: row.initiated))
                }
                return
            }
            if let url {
                do { entries = try JSONDecoder().decode([SubmissionKey: [Entry]].self, from: Data(contentsOf: url)) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile { }
            }
            for key in Array(entries.keys) {
                entries[key] = entries[key]?.map { entry in
                    guard entry.record.status == "SENDING" else { return entry }
                    return Entry(record: AppliedOvertimeRecord(
                        start: entry.record.start, end: entry.record.end,
                        instanceID: entry.record.instanceID, status: "PENDING"), since: entry.since)
                }
            }
            try database?.saveSubmissions(Self.rows(entries), replacing: nil)
        } catch {
            readable = false
        }
    }

    private static func rows(_ entries: [SubmissionKey: [Entry]]) -> [RecordsDatabase.Submission] {
        entries.flatMap { key, values in
            values.map { entry in
                RecordsDatabase.Submission(accountID: key.accountID, processCode: key.processCode,
                    start: entry.record.start, end: entry.record.end, initiated: entry.since,
                    instanceID: entry.record.status == "SUBMITTED" ? entry.record.instanceID : nil)
            }
        }
    }

    private func save(_ next: [SubmissionKey: [Entry]]) throws {
        guard readable else { throw OvertimeValidationError.blocked("无法读取本地提交记录，请先核实钉钉审批") }
        if let database {
            do {
                try database.saveSubmissions(Self.rows(next), replacing: revision)
                revision += 1
            } catch { throw OvertimeValidationError.blocked("无法保存本地提交记录，请检查磁盘或重启后再试") }
        } else if let url {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try JSONEncoder().encode(next).write(to: url, options: .atomic)
            } catch {
                throw OvertimeValidationError.blocked("无法保存本地提交记录，暂时无法发起申请")
            }
        }
        entries = next
    }

    func reserve(_ key: SubmissionKey, _ confirmation: OvertimeSubmissionConfirmation, since: Date) throws -> Entry {
        guard let interval = confirmation.draft.parsedInterval else { throw OvertimeValidationError.invalidTimeRange }
        if let existing = entries[key]?.first(where: { $0.record.overlaps(confirmation.draft) }) {
            throw OvertimeValidationError.blocked("与在途或已受理时段重叠：" + existing.record.label)
        }
        let entry = Entry(
            record: AppliedOvertimeRecord(
                start: interval.start, end: interval.end,
                instanceID: UUID().uuidString, status: "SENDING"), since: since)
        var next = entries
        next[key, default: []].append(entry)
        try save(next)
        return entry
    }

    func release(_ key: SubmissionKey, _ entry: Entry) {
        var next = entries
        next[key]?.removeAll { $0.record == entry.record }
        if (try? save(next)) == nil { finish(key, entry, id: nil) }
    }

    func finish(_ key: SubmissionKey, _ entry: Entry, id: String?) {
        var next = entries
        next[key]?.removeAll { $0.record == entry.record }
        let record = AppliedOvertimeRecord(
            start: entry.record.start, end: entry.record.end,
            instanceID: id ?? entry.record.instanceID, status: id == nil ? "PENDING" : "SUBMITTED")
        next[key, default: []].append(Entry(record: record, since: entry.since))
        // The preflight reservation remains on disk if the receipt cannot be saved.
        if (try? save(next)) == nil { entries = next }
    }

    func relevant(_ key: SubmissionKey, start: Date, end: Date) -> [Entry] {
        (entries[key] ?? []).filter { $0.record.status != "SENDING" && $0.record.start <= end && $0.record.end > start }
    }

    func merge(_ key: SubmissionKey, history: OvertimeHistory, verified: [Entry],
               month: String, start: Date, end: Date, inactiveIDs: Set<String> = []) -> OvertimeHistory {
        var result = history
        var next = entries
        next[key]?.removeAll { $0.record.status == "SUBMITTED" && inactiveIDs.contains($0.record.instanceID) }
        for entry in verified where entry.record.status == "PENDING" {
            guard next[key]?.contains(where: { $0.record == entry.record }) == true,
                  let match = (history.records + history.boundaryRecords).first(where: {
                      $0.start == entry.record.start && $0.end == entry.record.end
                  }) else { continue }
            next[key]?.removeAll { $0.record == entry.record }
            let accepted = AppliedOvertimeRecord(
                start: match.start, end: match.end, instanceID: match.instanceID, status: "SUBMITTED")
            next[key, default: []].append(Entry(record: accepted, since: entry.since))
        }
        if !readable || (next[key]?.map(\.record) != entries[key]?.map(\.record) && (try? save(next)) == nil) {
            result.state = .unknown
        }
        let boundaryUpper = end.addingTimeInterval(31 * 86400)
        for entry in entries[key] ?? [] {
            if entry.record.day.hasPrefix(month) {
                result.records.removeAll {
                    $0.instanceID == entry.record.instanceID && $0.start == entry.record.start && $0.end == entry.record.end
                }
                result.records.insert(entry.record, at: 0)
            } else if entry.record.end > start && entry.record.start < boundaryUpper {
                result.boundaryRecords.removeAll {
                    $0.instanceID == entry.record.instanceID && $0.start == entry.record.start && $0.end == entry.record.end
                }
                result.boundaryRecords.insert(entry.record, at: 0)
            }
        }
        if result.state == .verifiedEmpty && !result.records.isEmpty { result.state = .verifiedWithRecords }
        return result
    }
}

public struct OvertimeService: Sendable {
    private let ledger: SubmissionLedger
    private let database: RecordsDatabase?
    private let runner: any DingTalkCommandRunner

    private let now: @Sendable () -> Date

    public init(runner: any DingTalkCommandRunner = DingTalk(), ledgerURL: URL? = nil,
                database: RecordsDatabase? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.ledger = SubmissionLedger(url: ledgerURL, database: database)
        self.now = now
        self.runner = runner
    }

    public func fetchRule(for account: Account) async -> OvertimeRule {
        do {
            let data = try await runProfile(
                ["attendance", "+get-complex-overtime-setting", "--users", account.userID],
                account: account
            )
            return OvertimeResponse.overtimeRule(data) ?? .fallback
        } catch {
            return .fallback
        }
    }

    public func fetchDeptID(for account: Account) async -> String {
        if let data = try? await runProfile(["contact", "user", "get-self"], account: account),
           let dept = OvertimeResponse.deptID(data) {
            return dept
        }
        if let data = try? await runProfile(
            ["contact", "user", "get", "--ids", account.userID],
            account: account
        ),
           let dept = OvertimeResponse.deptID(data) {
            return dept
        }
        return ""
    }

    public func discoverTemplates(for account: Account) async throws -> [OvertimeTemplate] {
        if let data = try? await runProfile(
            ["attendance", "+get-approve-template", "--type", "overtime"],
            account: account
        ) {
            let primary = OvertimeResponse.approveTemplates(data, source: .attendance)
            if !primary.isEmpty {
                return primary
            }
        }

        let fallbackData = try await runProfile(
            ["oa", "+search-forms", "--query", "加班"],
            account: account
        )
        return OvertimeResponse.approveTemplates(fallbackData, source: .oaSearch)
    }

    public func fetchFormSchema(
        for account: Account,
        template: OvertimeTemplate
    ) async throws -> OvertimeFormSchema {
        let data = try await runProfile(
            ["oa", "approval", "form-schema", "--process-code", template.processCode],
            account: account
        )
        return try OvertimeResponse.formSchema(
            data,
            fallbackProcessCode: template.processCode,
            fallbackName: template.name
        )
    }

    public func fetchAppliedRecords(
        for account: Account,
        processCode: String,
        monthStartISO: String,
        monthEndISO: String,
        verifyPending: Bool = false
    ) async -> OvertimeHistory {
        let key = SubmissionKey(accountID: account.id, processCode: processCode)
        let month = String(monthStartISO.prefix(7))
        guard let start = WorkClock.parseAbsolute(monthStartISO), let end = WorkClock.parseAbsolute(monthEndISO) else {
            return await ledger.merge(key, history: .init(), verified: [],
                                      month: month, start: .distantFuture, end: .distantPast)
        }
        // The API filters by initiation time, not by the overtime interval.
        let local = await ledger.relevant(key, start: start, end: end)
        let current = now()
        let lower = start.addingTimeInterval(-35 * 86400)
        let upper = min(current.addingTimeInterval(86400), end.addingTimeInterval(35 * 86400))
        var ranges = [(lower, upper)]
        let initiationDays = Set(local.compactMap { entry in
            verifyPending || entry.since < lower || entry.since >= upper
                ? WorkClock.calendar.startOfDay(for: entry.since) : nil
        })
        ranges += initiationDays.sorted().map {
            ($0.addingTimeInterval(-86400), $0.addingTimeInterval(2 * 86400))
        }
        var records = [AppliedOvertimeRecord]()
        var failed = false, truncated = false, listed = false
        var seen = Set<String>()
        var inactiveIDs = Set<String>()
        let iso = ISO8601DateFormatter()
        iso.timeZone = WorkClock.calendar.timeZone
        for (lowerBound, upperBound) in ranges {
            var from = lowerBound
            while from < upperBound && !Task.isCancelled {
                let to = min(upperBound, from.addingTimeInterval(119 * 86400))
                var cursor = "0"
                for index in 0..<5 {
                    do {
                        let data = try await runProfile(
                            [
                                "oa", "approval", "list-initiated", "--process-code", processCode,
                                "--start", iso.string(from: from), "--end", iso.string(from: to), "--cursor", cursor,
                                "--limit", "20",
                            ],
                            account: account, timeout: 15)
                        guard let page = OvertimeResponse.page(data) else { failed = true; break }
                        inactiveIDs.formUnion(page.inactiveIDs)
                        listed = true
                        failed = failed || page.incomplete
                        for item in page.items where seen.insert(item.instanceID).inserted {
                            if Task.isCancelled { failed = true; break }
                            guard
                                let raw = try? await runProfile(
                                    ["oa", "approval", "detail", "--instance-id", item.instanceID],
                                    account: account, timeout: 12),
                                let detail = OvertimeResponse.detail(raw, id: item.instanceID, status: item.status)
                            else { failed = true; continue }
                            if detail.inactive { inactiveIDs.insert(item.instanceID) }
                            failed = failed || detail.incomplete
                            records += detail.records
                        }
                        if !page.more { break }
                        if index == 4 { truncated = true }
                        cursor = page.cursor ?? String((index + 1) * 20)
                    } catch { failed = true; break }
                }
                from = to
            }
        }
        records.removeAll { inactiveIDs.contains($0.instanceID) }
        let matching = records.filter { $0.day.hasPrefix(month) }
        let state: OvertimeHistory.State
        if truncated {
            state = .partial
        } else if !listed || Task.isCancelled || (failed && records.isEmpty) {
            state = .unknown
        } else if failed {
            state = .partial
        } else {
            state = matching.isEmpty ? .verifiedEmpty : .verifiedWithRecords
        }
        var history = OvertimeHistory(state: state, records: matching, historyTruncated: truncated)
        history.boundaryRecords = records.filter { !$0.day.hasPrefix(month) && $0.end > start }
        do {
            try database?.recordApplications(accountID: account.id, processCode: processCode,
                                             records: records, inactiveIDs: inactiveIDs)
        } catch { history.state = .unknown }
        return await ledger.merge(key, history: history, verified: local,
                                  month: month, start: start, end: end, inactiveIDs: inactiveIDs)
    }

    public func forecastProcess(
        for account: Account,
        processCode: String,
        deptID: String,
        draft: OvertimeDraft,
        schema: OvertimeFormSchema
    ) async throws -> OvertimeForecast {
        let formValues = try OvertimeSerializer.serializeFormValues(
            draft: draft,
            schema: schema,
            forForecast: true
        )
        let data = try await runProfile(
            [
                "oa", "approval", "forecast-process",
                "--process-code", processCode,
                "--dept-id", deptID,
                "--form-values", formValues,
            ],
            account: account
        )
        return try OvertimeResponse.forecast(data)
    }

    /// Executes `oa approval create-instance` ONLY from an explicit confirmed snapshot produced by
    /// `OvertimeSubmissionStateMachine.beginSubmit()`.
    public func submitConfirmed(
        for account: Account,
        processCode: String,
        deptID: String,
        confirmation: OvertimeSubmissionConfirmation, warningsAcknowledged: Bool = false
    ) async throws -> String? {
        guard confirmation.accountID == account.id, confirmation.corpID == account.corpID,
            confirmation.processCode == processCode, !processCode.isEmpty,
            confirmation.deptID == deptID, !deptID.isEmpty, deptID != "-1",
            confirmation.forecast.success, !confirmation.forecast.hasRequiredSelfSelect,
            confirmation.draft.reason.trimmingCharacters(in: .whitespacesAndNewlines) == confirmation.reason,
            confirmation.draft.day == confirmation.day,
            confirmation.draft.startText == confirmation.startText, confirmation.draft.endText == confirmation.endText
        else { throw OvertimeValidationError.confirmationRequired }
        if let conflict = confirmation.history.conflict(confirmation.draft) {
            throw OvertimeValidationError.blocked(conflict)
        }
        guard warningsAcknowledged || confirmation.history.notice(confirmation.draft) == nil else {
            throw OvertimeValidationError.confirmationRequired
        }
        let rebuilt = try OvertimeSerializer.serializeFormValues(
            draft: confirmation.draft, schema: confirmation.schema, forForecast: false)
        guard rebuilt == confirmation.formValuesJSON else { throw OvertimeValidationError.serializationFailed }
        let key = SubmissionKey(accountID: account.id, processCode: processCode)
        let entry = try await ledger.reserve(key, confirmation, since: now())
        let data: Data
        do {
            data = try await runProfile(
                [
                    "oa", "approval", "create-instance", "--process-code", processCode,
                    "--dept-id", deptID, "--form-values", rebuilt, "--yes",
                ], account: account, timeout: 30)
        } catch DingTalkError.missingCLI {
            await ledger.release(key, entry)
            throw OvertimeValidationError.blocked(DingTalkError.missingCLI.message)
        } catch {
            await ledger.finish(key, entry, id: nil)
            return nil
        }
        let id: String?
        do {
            id = try OvertimeResponse.creationReceipt(data)
        } catch let error as DingTalkError {
            await ledger.release(key, entry)
            switch error {
            case .denied: throw OvertimeValidationError.blocked("无权提交此审批，请核实权限或在钉钉中打开")
            case .commandFailed: throw OvertimeValidationError.blocked("无法提交申请，请核对表单和权限")
            default: throw OvertimeValidationError.blocked(error.message)
            }
        } catch {
            // Timeout, I/O failure or an interrupted process may follow a successful write.
            id = nil
        }
        await ledger.finish(key, entry, id: id)
        return id
    }

    private func runProfile(
        _ arguments: [String],
        account: Account,
        timeout: Int = 20
    ) async throws -> Data {
        let full = ["--profile", account.id] + arguments + ["--format", "json"]
        do {
            return try await runner.runCommand(full, timeout: timeout)
        } catch let error as DingTalkError where [.authentication, .commandFailed, .denied].contains(error) {
            if let status = try? await runner.runCommand(
                ["--profile", account.id, "auth", "status", "--format", "json"],
                timeout: 10
            ),
               Response.confirmedLogout(status) {
                throw DingTalkError.authentication
            }
            throw error
        }
    }
}
