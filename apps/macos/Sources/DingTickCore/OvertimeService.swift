import Foundation

private actor SubmissionLedger {
    struct Entry {
        let record: AppliedOvertimeRecord
        let since: Date
    }
    var entries: [String: [Entry]] = [:]

    func reserve(_ key: String, _ confirmation: OvertimeSubmissionConfirmation, since: Date) throws -> Entry {
        guard let interval = confirmation.draft.parsedInterval else { throw OvertimeValidationError.invalidTimeRange }
        if let existing = entries[key]?.first(where: { $0.record.overlaps(confirmation.draft) }) {
            throw OvertimeValidationError.blocked("与在途或已受理时段重叠：" + existing.record.label)
        }
        let entry = Entry(
            record: AppliedOvertimeRecord(
                start: interval.start, end: interval.end,
                instanceID: UUID().uuidString, status: "SENDING"), since: since)
        entries[key, default: []].append(entry)
        return entry
    }

    func release(_ key: String, _ entry: Entry) {
        entries[key]?.removeAll { $0.record == entry.record }
    }

    func finish(_ key: String, _ entry: Entry, id: String?) {
        release(key, entry)
        let record = AppliedOvertimeRecord(
            start: entry.record.start, end: entry.record.end,
            instanceID: id ?? entry.record.instanceID, status: id == nil ? "PENDING" : "SUBMITTED")
        entries[key, default: []].append(Entry(record: record, since: entry.since))
    }

    func pending(_ key: String, month: String) -> [Entry] {
        (entries[key] ?? []).filter { $0.record.status == "PENDING" && $0.record.day.hasPrefix(month) }
    }

    func merge(_ key: String, history: OvertimeHistory, verified: [Entry]) -> OvertimeHistory {
        var result = history
        // A verified match remains protected even if the next list response lags.
        for entry in verified {
            guard entries[key]?.contains(where: { $0.record == entry.record }) == true else { continue }
            entries[key]?.removeAll { $0.record == entry.record }
            if let match = history.records.first(where: { $0.start == entry.record.start && $0.end == entry.record.end }
            ) {
                let accepted = AppliedOvertimeRecord(
                    start: match.start, end: match.end, instanceID: match.instanceID, status: "SUBMITTED")
                entries[key, default: []].append(Entry(record: accepted, since: entry.since))
            }
        }
        for entry in entries[key] ?? [] {
            result.records.removeAll {
                $0.instanceID == entry.record.instanceID && $0.start == entry.record.start && $0.end == entry.record.end
            }
            result.records.insert(entry.record, at: 0)
        }
        if result.state == .verifiedEmpty && !result.records.isEmpty { result.state = .verifiedWithRecords }
        return result
    }
}

public struct OvertimeService: Sendable {
    private let ledger = SubmissionLedger()
    private let runner: any DingTalkCommandRunner

    private let now: @Sendable () -> Date

    public init(runner: any DingTalkCommandRunner = DingTalk(), now: @escaping @Sendable () -> Date = { Date() }) {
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
        let key = account.id + "|" + processCode
        let month = String(monthStartISO.prefix(7))
        let pending = verifyPending ? await ledger.pending(key, month: month) : []
        guard let start = WorkClock.parseAbsolute(monthStartISO), let end = WorkClock.parseAbsolute(monthEndISO) else {
            return await ledger.merge(key, history: .init(), verified: [])
        }
        // The API filters by initiation time, not by the overtime interval.
        let current = now()
        var lower = start.addingTimeInterval(-35 * 86400)
        var upper = min(current.addingTimeInterval(86400), end.addingTimeInterval(35 * 86400))
        for entry in pending {
            lower = min(lower, entry.since.addingTimeInterval(-300))
            upper = max(upper, current.addingTimeInterval(300), entry.since.addingTimeInterval(300))
        }
        var records = [AppliedOvertimeRecord]()
        var failed = false, truncated = false, listed = false
        var seen = Set<String>()
        let iso = ISO8601DateFormatter()
        iso.timeZone = WorkClock.calendar.timeZone
        var from = lower
        while from < upper && !truncated && !Task.isCancelled {
            let to = min(upper, from.addingTimeInterval(119 * 86400))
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
        let covered = pending.filter { lower <= $0.since && $0.since < from }
        return await ledger.merge(key, history: history, verified: history.warning == nil ? covered : [])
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
        let key = account.id + "|" + processCode
        let entry = try await ledger.reserve(key, confirmation, since: now())
        let id: String?
        do {
            let data = try await runProfile(
                [
                    "oa", "approval", "create-instance", "--process-code", processCode,
                    "--dept-id", deptID, "--form-values", rebuilt, "--yes",
                ], account: account, timeout: 30)
            id = try OvertimeResponse.creationReceipt(data)
        } catch let error as DingTalkError where [.missingCLI, .denied, .authentication, .commandFailed].contains(error) {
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
