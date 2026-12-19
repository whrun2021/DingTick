import Foundation

public struct OvertimeService: Sendable {
    private let runner: any DingTalkCommandRunner

    public init(runner: any DingTalkCommandRunner = DingTalk()) {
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
        return "-1"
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
        monthEndISO: String
    ) async -> (records: [String: AppliedOvertimeRecord], warning: String?) {
        do {
            let listData = try await runProfile(
                [
                    "oa", "approval", "list-initiated",
                    "--process-code", processCode,
                    "--start", monthStartISO,
                    "--end", monthEndISO,
                    "--cursor", "0",
                    "--limit", "20",
                ],
                account: account,
                timeout: 15
            )
            let instances = OvertimeResponse.initiatedInstances(listData)
            guard !instances.isEmpty else { return ([:], nil) }

            var byDay: [String: AppliedOvertimeRecord] = [:]
            var detailFailures = 0
            for item in instances {
                do {
                    let detailData = try await runProfile(
                        ["oa", "approval", "detail", "--instance-id", item.instanceID],
                        account: account,
                        timeout: 12
                    )
                    let records = OvertimeResponse.appliedDaysFromDetail(
                        detailData,
                        fallbackInstanceID: item.instanceID,
                        fallbackStatus: item.status
                    )
                    for record in records where byDay[record.day] == nil {
                        byDay[record.day] = record
                    }
                } catch {
                    detailFailures += 1
                }
            }
            let warning = detailFailures > 0
                ? "部分历史加班单详情未能读取，防重标记可能不完整。"
                : nil
            return (byDay, warning)
        } catch {
            return ([:], "本月已提交单据防重检查暂不可用（不影响填写）。")
        }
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
        confirmation: OvertimeSubmissionConfirmation
    ) async throws -> String? {
        let trimmedReason = confirmation.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedReason.isEmpty,
              !trimmedReason.contains(OvertimeSerializer.forecastPlaceholderReason) else {
            throw OvertimeValidationError.emptyReason
        }
        guard let payloadData = confirmation.formValuesJSON.data(using: .utf8),
              let payloadMap = try? JSONSerialization.jsonObject(with: payloadData) as? [String: String] else {
            throw OvertimeValidationError.serializationFailed
        }
        for (key, value) in payloadMap {
            let trimmedVal = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedVal.contains(OvertimeSerializer.forecastPlaceholderReason) {
                throw OvertimeValidationError.emptyReason
            }
            if (key.contains("原因") || key.contains("事由")) && trimmedVal.isEmpty {
                throw OvertimeValidationError.emptyReason
            }
        }
        let data = try await runProfile(
            [
                "oa", "approval", "create-instance",
                "--process-code", processCode,
                "--dept-id", deptID,
                "--form-values", confirmation.formValuesJSON,
                "--yes",
            ],
            account: account,
            timeout: 30
        )
        return OvertimeResponse.createdInstanceID(data)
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
