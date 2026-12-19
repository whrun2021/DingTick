import AppKit
import SwiftUI
import DingTickCore

struct OvertimePanel: View {
    let model: AppModel
    let account: Account
    let today: Date
    let initialDay: String?
    let preloadedDays: [StatisticsDay]
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var activeMonth: Date
    @State private var rule: OvertimeRule = .fallback
    @State private var deptID = "-1"
    @State private var templates: [OvertimeTemplate] = []
    @State private var selectedProcessCode = ""
    @State private var schema: OvertimeFormSchema?
    @State private var statsDays: [StatisticsDay] = []
    @State private var appliedByDay: [String: AppliedOvertimeRecord] = [:]
    @State private var dedupWarning: String?
    @State private var loadError: String?
    @State private var loading = true

    @State private var selectedCandidateDay: String?
    @State private var draft = OvertimeDraft(day: "", startText: "", endText: "", reason: "")
    @State private var forecast: OvertimeForecast?
    @State private var forecasting = false
    @State private var forecastError: String?
    @State private var submission = OvertimeSubmissionStateMachine()
    @State private var validationMessage: String?
    @State private var copiedNotice = false
    @State private var reloadToken = 0

    private let accent = Color.orange

    init(
        model: AppModel,
        account: Account,
        today: Date,
        initialDay: String?,
        preloadedDays: [StatisticsDay],
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.account = account
        self.today = today
        self.initialDay = initialDay
        self.preloadedDays = preloadedDays
        self.onClose = onClose
        let initialDate = initialDay.flatMap { WorkClock.date("00:00", on: $0) } ?? today
        _activeMonth = State(initialValue: StatisticsMonth(containing: initialDate).first)
    }

    private var monthInfo: StatisticsMonth { StatisticsMonth(containing: activeMonth) }
    private var todayDay: String { WorkClock.day(today) }
    private var currentMonthKey: String { String(WorkClock.day(monthInfo.first).prefix(7)) }
    private var isCurrentMonth: Bool { monthInfo.first == StatisticsMonth(containing: today).first }

    private var selectedTemplate: OvertimeTemplate? {
        templates.first { $0.processCode == selectedProcessCode } ?? templates.first
    }

    private var candidates: [OvertimeCandidate] {
        let monthDays = statsDays.filter { $0.day.hasPrefix(currentMonthKey) }
        let liveSnapshot = isCurrentMonth ? model.snapshot : nil
        return OvertimeCalculator.candidates(
            days: monthDays,
            todaySnapshot: liveSnapshot,
            now: model.now,
            rule: rule,
            appliedByDay: appliedByDay
        )
    }

    private var selectedCandidate: OvertimeCandidate? {
        candidates.first { $0.day == selectedCandidateDay }
    }

    private var currentBreakdown: OvertimeDurationBreakdown? {
        guard let interval = draft.parsedInterval else { return nil }
        return OvertimeCalculator.calculate(start: interval.start, end: interval.end, rule: rule.workDay)
    }

    private var forecastTriggerKey: String {
        let selects = draft.selectValues.sorted(by: { $0.key < $1.key })
            .map { "\($0.key)=\($0.value)" }.joined(separator: "|")
        return "\(selectedProcessCode)|\(deptID)|\(draft.startText)|\(draft.endText)|\(selects)|\(schema?.supportLevel.isFull ?? false)"
    }

    private var canRequestConfirmation: Bool {
        guard let schema, schema.supportLevel.isFull,
              !submission.isSubmitting,
              draft.parsedInterval != nil,
              !draft.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              forecast?.hasRequiredSelfSelect != true else {
            return false
        }
        for field in schema.selectFields where field.required {
            if (draft.selectValues[field.label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return false
            }
        }
        for extra in schema.extraTextFields where extra.required {
            if (draft.extraTextValues[extra.label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return false
            }
        }
        return true
    }

    var body: some View {
        let bgColor = scheme == .dark
            ? Color(nsColor: .windowBackgroundColor)
            : Color(red: 0.955, green: 0.962, blue: 0.98)

        ZStack {
            bgColor.ignoresSafeArea()
            VStack(spacing: 12) {
                headerBar
                if let loadError {
                    banner(icon: "exclamationmark.triangle.fill", color: .orange, text: loadError)
                }
                HStack(alignment: .top, spacing: 12) {
                    leftColumn
                        .frame(width: 270)
                    rightColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity)
                footerBar
            }
            .padding(16)

            if case let .awaitingConfirmation(confirmation) = submission.state {
                confirmationOverlay(confirmation)
            }
        }
        .frame(minWidth: 780, minHeight: 600)
        .task(id: "\(currentMonthKey)-\(reloadToken)") {
            await loadMonthContext()
        }
        .task(id: forecastTriggerKey) {
            await runForecastDebounced()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(accent.gradient, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text("加班申请")
                    .font(.system(size: 19, weight: .bold))
                Text("\(account.label) · 自动填充数据，原因由本人填写，确认后再提交")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if loading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("读取中…").font(.caption).foregroundStyle(.secondary)
                }
            }
            Button {
                reloadToken += 1
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(loading || submission.isSubmitting)
        }
    }

    // MARK: - Left Column (Month, Candidates, Rule)

    private var leftColumn: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button { moveMonth(-1) } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    .disabled(loading)

                    Spacer()
                    Text(StatisticsFormat.monthTitle(for: monthInfo.first))
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                    Spacer()

                    Button { moveMonth(1) } label: {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.borderless)
                    .disabled(loading || isCurrentMonth)
                }

                Divider()

                HStack {
                    Text("候选加班日")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(candidates.count) 天")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if candidates.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "calendar.badge.clock")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                        Text(loading ? "正在扫描本月打卡记录…" : "本月暂无满足起算门槛（≥\(rule.workDay.startTime) 分钟）的加班记录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 20)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(candidates) { candidate in
                                candidateRow(candidate)
                            }
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)) }

            ruleSummaryCard
        }
    }

    private func candidateRow(_ candidate: OvertimeCandidate) -> some View {
        let isSelected = candidate.day == selectedCandidateDay
        return Button {
            selectCandidate(candidate)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(StatisticsFormat.anomalyDateLabel(for: candidate.day))
                        .font(.system(size: 13.5, weight: .semibold))
                        .monospacedDigit()
                    Text(StatisticsFormat.weekdayShort(for: candidate.day))
                        .font(.caption)
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                    Spacer()
                    if let applied = candidate.appliedRecord {
                        Text(applied.statusLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                isSelected ? Color.white.opacity(0.22) : Color.green.opacity(0.14),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? .white : .green)
                    } else if candidate.isLiveOngoing {
                        Text("进行中")
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                isSelected ? Color.white.opacity(0.22) : Color.orange.opacity(0.15),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? .white : .orange)
                    }
                }

                HStack(spacing: 4) {
                    Text("\(WorkClock.time(candidate.start))–\(WorkClock.time(candidate.end))")
                        .font(.system(size: 12))
                        .monospacedDigit()
                    if candidate.isOvernight {
                        Text("次日")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                isSelected ? Color.white.opacity(0.2) : Color.indigo.opacity(0.14),
                                in: Capsule()
                            )
                    }
                    Spacer()
                    Text("\(candidate.breakdown.effectiveMinutes)m · \(candidate.breakdown.formattedHours)")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(isSelected ? Color.white.opacity(0.92) : .secondary)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? accent : Color.primary.opacity(scheme == .dark ? 0.06 : 0.04),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var ruleSummaryCard: some View {
        let work = rule.workDay
        let framesText = work.skipTimeByFrames.isEmpty
            ? "无扣除时段"
            : work.skipTimeByFrames.map(\.label).joined(separator: "、")
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("加班计算规则")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(rule.source.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (rule.source == .enterprise ? Color.indigo : Color.secondary).opacity(0.15),
                        in: Capsule()
                    )
                    .foregroundStyle(rule.source == .enterprise ? Color.indigo : Color.secondary)
            }
            Text("起算门槛：\(work.startTime) 分钟 · \(work.roundType.displayName)（步长 \(String(format: "%.1f", work.stepValue))h）")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("扣除时段：\(framesText)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)) }
    }

    // MARK: - Right Column (Form + Forecast)

    private var rightColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                templateCard

                if let dedupWarning {
                    banner(icon: "info.circle.fill", color: .secondary, text: dedupWarning)
                }

                if let schema, !schema.supportLevel.isFull {
                    degradedCard(schema.supportLevel.degradedReasons)
                }

                timeAndDurationCard

                if let schema, (!schema.selectFields.isEmpty || !schema.extraTextFields.isEmpty) {
                    dynamicFieldsCard(schema)
                }

                reasonCard

                forecastCard

                if let validationMessage {
                    banner(icon: "exclamationmark.circle.fill", color: .orange, text: validationMessage)
                }

                submissionOutcomeCard
            }
            .padding(2)
        }
    }

    private var templateCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("审批模板")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if templates.count > 1 {
                    Picker("审批模板", selection: Binding(
                        get: { selectedProcessCode },
                        set: { newCode in
                            guard newCode != selectedProcessCode else { return }
                            selectedProcessCode = newCode
                            model.setSelectedOvertimeProcessCode(newCode, for: account.id)
                            Task { await loadTemplateDetails() }
                        }
                    )) {
                        ForEach(templates) { tpl in
                            Text(tpl.name).tag(tpl.processCode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                } else {
                    Text(selectedTemplate?.name ?? (loading ? "正在发现加班审批模板…" : "未找到加班审批模板"))
                        .font(.system(size: 13.5, weight: .semibold))
                }
            }
            Spacer()
            if let tpl = selectedTemplate {
                Text(tpl.source.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)) }
    }

    private func degradedCard(_ reasons: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("当前模板需在钉钉客户端提交（已自动启用降级模式）", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
            ForEach(reasons, id: \.self) { reason in
                Text("• \(reason)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                copySummaryAndOpenDingTalk()
            } label: {
                Label("复制摘要并在钉钉打开", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.28)) }
    }

    private var timeAndDurationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("加班时间区间")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let candidate = selectedCandidate {
                    Button("恢复打卡时间") {
                        draft.startText = OvertimeCalculator.formatDateTime(candidate.start)
                        draft.endText = OvertimeCalculator.formatDateTime(candidate.end)
                        submission.invalidateConfirmation()
                        validationMessage = nil
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(accent)
                }
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(schema?.dateRange?.startLabel ?? "开始时间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        TextField("yyyy-MM-dd HH:mm", text: Binding(
                            get: { draft.startText },
                            set: {
                                draft.startText = $0
                                submission.invalidateConfirmation()
                                validationMessage = nil
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        Button("−15") { adjustDraftTime(isStart: true, minutes: -15) }.buttonStyle(.bordered).controlSize(.small)
                        Button("+15") { adjustDraftTime(isStart: true, minutes: 15) }.buttonStyle(.bordered).controlSize(.small)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(schema?.dateRange?.endLabel ?? "结束时间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        TextField("yyyy-MM-dd HH:mm", text: Binding(
                            get: { draft.endText },
                            set: {
                                draft.endText = $0
                                submission.invalidateConfirmation()
                                validationMessage = nil
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        Button("−15") { adjustDraftTime(isStart: false, minutes: -15) }.buttonStyle(.bordered).controlSize(.small)
                        Button("+15") { adjustDraftTime(isStart: false, minutes: 15) }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }

            if let breakdown = currentBreakdown {
                HStack(spacing: 12) {
                    metricPill(title: "原始时长", value: "\(breakdown.rawMinutes) 分钟")
                    metricPill(
                        title: breakdown.deductedFrames.isEmpty
                            ? "扣除时段"
                            : "扣除（\(breakdown.deductedFrames.map(\.label).joined(separator: "、"))）",
                        value: "-\(breakdown.skippedMinutes) 分钟"
                    )
                    metricPill(title: "有效时长", value: "\(breakdown.effectiveMinutes) 分钟")
                    metricPill(title: "折算时长", value: breakdown.formattedHours, highlight: true)
                }
            } else if !draft.startText.isEmpty || !draft.endText.isEmpty {
                Text("时间格式须为 yyyy-MM-dd HH:mm，且结束时间晚于开始时间（支持跨午夜）。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)) }
    }

    private func metricPill(title: String, value: String, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(highlight ? accent : .primary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            highlight ? accent.opacity(0.11) : Color.primary.opacity(scheme == .dark ? 0.05 : 0.035),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }

    private func dynamicFieldsCard(_ schema: OvertimeFormSchema) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("表单选项")
                .font(.system(size: 13, weight: .semibold))
            ForEach(schema.selectFields) { field in
                HStack {
                    HStack(spacing: 3) {
                        Text(field.label).font(.system(size: 12.5, weight: .medium))
                        if field.required {
                            Text("*").foregroundStyle(.red)
                        }
                    }
                    Spacer()
                    Picker(field.label, selection: Binding(
                        get: { draft.selectValues[field.label] ?? "" },
                        set: {
                            draft.selectValues[field.label] = $0
                            submission.invalidateConfirmation()
                            validationMessage = nil
                        }
                    )) {
                        if !field.required {
                            Text("不填").tag("")
                        }
                        ForEach(field.options, id: \.self) { opt in
                            Text(opt).tag(opt)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                }
            }
            ForEach(schema.extraTextFields) { extra in
                HStack {
                    HStack(spacing: 3) {
                        Text(extra.label).font(.system(size: 12.5, weight: .medium))
                        Text(extra.required ? "*" : "选填")
                            .font(.caption2)
                            .foregroundStyle(extra.required ? .red : .secondary)
                    }
                    Spacer()
                    TextField(extra.placeholder ?? (extra.required ? "请填写" : "留空则不提交"), text: Binding(
                        get: { draft.extraTextValues[extra.label] ?? "" },
                        set: {
                            draft.extraTextValues[extra.label] = $0
                            submission.invalidateConfirmation()
                            validationMessage = nil
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)) }
    }

    private var reasonCard: some View {
        let label = schema?.reasonField?.label ?? "加班原因"
        let trimmedEmpty = draft.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                Text("必填 · 由本人填写")
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((trimmedEmpty ? Color.orange : Color.green).opacity(0.14), in: Capsule())
                    .foregroundStyle(trimmedEmpty ? .orange : .green)
                Spacer()
            }
            TextEditor(text: Binding(
                get: { draft.reason },
                set: {
                    draft.reason = $0
                    submission.invalidateConfirmation()
                    validationMessage = nil
                }
            ))
            .font(.system(size: 13))
            .frame(height: 76)
            .padding(4)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(trimmedEmpty ? Color.orange.opacity(0.55) : Color.primary.opacity(0.14))
            }
            Text("加班原因始终留空，由您本人填写具体事项；点击提交后还需二次确认才会发起审批。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)) }
    }

    private var forecastCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("审批流预览")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if forecasting {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text("预演中…").font(.caption).foregroundStyle(.secondary)
                    }
                } else if let forecast {
                    Text(forecast.success ? "预演通过" : "预演未返回完整节点")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(forecast.success ? .green : .orange)
                }
            }

            if let forecast {
                if forecast.hasRequiredSelfSelect {
                    banner(
                        icon: "person.badge.plus",
                        color: .orange,
                        text: "当前流程包含必填自选审批人，当前版本暂不支持自动选人，请点击「在钉钉打开」完成提交。"
                    )
                }
                if forecast.nodes.isEmpty {
                    Text("审批节点将按企业审批流自动路由。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(forecast.nodes) { node in
                            HStack(spacing: 8) {
                                Text(node.kind.label)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (node.kind == .cc ? Color.teal : Color.indigo).opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(node.kind == .cc ? .teal : .indigo)
                                Text(node.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                if !node.actors.isEmpty {
                                    Text(node.actors.joined(separator: "、"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else if node.isRequiredSelfSelect {
                                    Text("需自选（必填）")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                            }
                        }
                    }
                }
            } else if let forecastError {
                Text("审批流预演暂不可用：\(forecastError)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("选择候选加班日后自动预演审批人与抄送节点。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)) }
    }

    @ViewBuilder
    private var submissionOutcomeCard: some View {
        switch submission.state {
        case let .succeeded(instanceID):
            VStack(alignment: .leading, spacing: 6) {
                Label("加班申请已提交到钉钉", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.green)
                if let instanceID, !instanceID.isEmpty {
                    Text("审批实例编号：\(instanceID)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.green.opacity(0.28)) }

        case let .failed(message, _):
            VStack(alignment: .leading, spacing: 8) {
                Label("提交失败：\(message)", systemImage: "xmark.octagon.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.red)
                Button {
                    copySummaryAndOpenDingTalk()
                } label: {
                    Label("复制摘要并在钉钉打开", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.28)) }

        default:
            EmptyView()
        }
    }

    // MARK: - Footer & Secondary Confirmation

    private var footerBar: some View {
        HStack(spacing: 10) {
            Button("取消", action: onClose)
                .buttonStyle(.bordered)
                .disabled(submission.isSubmitting)

            Button {
                copySummary()
            } label: {
                Label(copiedNotice ? "已复制摘要" : "复制加班摘要", systemImage: copiedNotice ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .disabled(draft.startText.isEmpty || draft.endText.isEmpty)

            Button {
                openInDingTalk()
            } label: {
                Label("在钉钉打开", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.bordered)
            .disabled(OvertimeSerializer.openDingTalkURL(account: account, template: selectedTemplate) == nil)

            Spacer()

            Button {
                requestConfirmation()
            } label: {
                if submission.isSubmitting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("提交中…")
                    }
                } else {
                    Text("提交加班申请")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)
            .disabled(!canRequestConfirmation)
        }
    }

    private func confirmationOverlay(_ confirmation: OvertimeSubmissionConfirmation) -> some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                Label("二次确认 · 提交加班申请", systemImage: "checkmark.shield.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(accent)

                Text("请最后核对以下加班申请信息。点击「确认提交到钉钉」后将正式发起审批单。")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Text(confirmation.summaryText)
                    .font(.system(size: 12.5))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    .textSelection(.enabled)

                if let forecast, !forecast.nodes.isEmpty {
                    let preview = forecast.nodes.map { "\($0.kind.label)：\($0.name)" }.joined(separator: " → ")
                    Text("审批路径：\(preview)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Spacer()
                    Button("返回修改") {
                        submission.cancelConfirmation()
                    }
                    .buttonStyle(.bordered)
                    Button("确认提交到钉钉") {
                        Task { await executeConfirmedSubmit() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                }
            }
            .padding(18)
            .frame(width: 440)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.14)) }
            .shadow(radius: 18)
        }
    }

    private func banner(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.caption).foregroundStyle(color == .secondary ? .secondary : color)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
    }

    // MARK: - Actions & Async Loaders

    private func moveMonth(_ delta: Int) {
        guard let next = WorkClock.calendar.date(byAdding: .month, value: delta, to: monthInfo.first) else { return }
        activeMonth = next
        selectedCandidateDay = nil
        submission.invalidateConfirmation()
    }

    private func selectCandidate(_ candidate: OvertimeCandidate) {
        selectedCandidateDay = candidate.day
        if let schema {
            draft = OvertimeDraft.prefilled(candidate: candidate, schema: schema, rule: rule)
        } else {
            draft = OvertimeDraft(
                day: candidate.day,
                startText: OvertimeCalculator.formatDateTime(candidate.start),
                endText: OvertimeCalculator.formatDateTime(candidate.end),
                reason: ""
            )
        }
        submission.invalidateConfirmation()
        validationMessage = nil
    }

    private func adjustDraftTime(isStart: Bool, minutes: Int) {
        let current = isStart ? draft.startText : draft.endText
        guard let parsed = OvertimeCalculator.parseDateTime(current) else { return }
        let updated = OvertimeCalculator.formatDateTime(parsed.addingTimeInterval(TimeInterval(minutes * 60)))
        if isStart {
            draft.startText = updated
        } else {
            draft.endText = updated
        }
        submission.invalidateConfirmation()
        validationMessage = nil
    }

    private func requestConfirmation() {
        guard let schema else { return }
        validationMessage = nil
        let result = submission.requestConfirmation(
            draft: draft,
            schema: schema,
            forecast: forecast,
            rule: rule.workDay
        )
        if case let .failure(error) = result {
            validationMessage = error.message
        }
    }

    private func executeConfirmedSubmit() async {
        guard let template = selectedTemplate else { return }
        let beginResult = submission.beginSubmit()
        guard case let .success(confirmation) = beginResult else {
            if case let .failure(error) = beginResult {
                validationMessage = error.message
            }
            return
        }
        let service = OvertimeService()
        do {
            let instanceID = try await service.submitConfirmed(
                for: account,
                processCode: template.processCode,
                deptID: deptID,
                confirmation: confirmation
            )
            submission.markSucceeded(instanceID: instanceID)
            appliedByDay[confirmation.day] = AppliedOvertimeRecord(
                day: confirmation.day,
                instanceID: instanceID ?? "submitted",
                status: "RUNNING"
            )
        } catch let error as OvertimeValidationError {
            submission.markFailed(error.message)
        } catch let error as DingTalkError {
            submission.markFailed(error.message)
        } catch {
            submission.markFailed("提交失败，请在钉钉中手动发起。")
        }
    }

    private func copySummary() {
        let text = OvertimeSerializer.formatSummary(
            draft: draft,
            schema: schema,
            breakdown: currentBreakdown,
            templateName: selectedTemplate?.name
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedNotice = true
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            copiedNotice = false
        }
    }

    private func openInDingTalk() {
        guard let url = OvertimeSerializer.openDingTalkURL(account: account, template: selectedTemplate) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func copySummaryAndOpenDingTalk() {
        copySummary()
        openInDingTalk()
    }

    private func loadMonthContext() async {
        loading = true
        loadError = nil
        dedupWarning = nil

        let service = OvertimeService()
        let cli = DingTalk()
        let cache = model.statisticsCache
        let monthGroups = monthInfo.weeks(through: today)

        async let fetchedRule = service.fetchRule(for: account)
        async let fetchedDept = service.fetchDeptID(for: account)
        async let fetchedTemplates: Result<[OvertimeTemplate], Error> = {
            do { return .success(try await service.discoverTemplates(for: account)) }
            catch { return .failure(error) }
        }()

        // Fetch month statistics weeks if not preloaded for this month
        let existingForMonth = preloadedDays.filter { $0.day.hasPrefix(currentMonthKey) }
        let fetchedStats: [StatisticsDay]
        if !existingForMonth.isEmpty && reloadToken == 0 {
            fetchedStats = existingForMonth
        } else {
            var collected: [String: StatisticsDay] = [:]
            for group in monthGroups {
                if let weekRows = try? await cli.statistics(for: account, days: group, today: todayDay, cached: cache) {
                    for row in weekRows { collected[row.day] = row }
                }
            }
            fetchedStats = Array(collected.values)
        }

        let (resolvedRule, resolvedDept, templatesResult) = await (fetchedRule, fetchedDept, fetchedTemplates)
        guard !Task.isCancelled else { return }

        rule = resolvedRule
        deptID = resolvedDept
        statsDays = fetchedStats

        switch templatesResult {
        case let .success(found):
            templates = found
            let persisted = model.selectedOvertimeProcessCode(for: account.id)
            if let persisted, found.contains(where: { $0.processCode == persisted }) {
                selectedProcessCode = persisted
            } else if let first = found.first {
                selectedProcessCode = first.processCode
            } else {
                loadError = "未发现可用的加班审批模板，请确认钉钉 OA 权限或模板名称。"
            }
        case let .failure(error):
            templates = []
            loadError = (error as? DingTalkError)?.message ?? "发现加班审批模板失败。"
        }

        await loadTemplateDetails()
        loading = false
    }

    private func loadTemplateDetails() async {
        guard let template = selectedTemplate else {
            schema = nil
            applyInitialCandidateSelection()
            return
        }
        loadError = nil
        let service = OvertimeService()
        let firstDay = WorkClock.day(monthInfo.first)
        let lastDay = WorkClock.day(monthInfo.dates.last ?? today)
        let monthStartISO = "\(firstDay)T00:00:00+08:00"
        let monthEndISO = "\(lastDay)T23:59:59+08:00"

        async let fetchedSchema: Result<OvertimeFormSchema, Error> = {
            do { return .success(try await service.fetchFormSchema(for: account, template: template)) }
            catch { return .failure(error) }
        }()
        async let fetchedDedup = service.fetchAppliedRecords(
            for: account,
            processCode: template.processCode,
            monthStartISO: monthStartISO,
            monthEndISO: monthEndISO
        )

        let (schemaResult, dedupResult) = await (fetchedSchema, fetchedDedup)
        guard !Task.isCancelled else { return }

        appliedByDay = dedupResult.records
        dedupWarning = dedupResult.warning
        switch schemaResult {
        case let .success(parsed):
            schema = parsed
        case let .failure(error):
            schema = nil
            loadError = (error as? DingTalkError)?.message ?? "读取加班表单结构失败。"
        }

        applyInitialCandidateSelection()
    }

    private func applyInitialCandidateSelection() {
        let list = candidates
        guard !list.isEmpty else {
            selectedCandidateDay = nil
            draft = OvertimeDraft(day: "", startText: "", endText: "", reason: "")
            forecast = nil
            forecastError = nil
            validationMessage = nil
            submission.invalidateConfirmation()
            return
        }
        if let current = selectedCandidateDay, let match = list.first(where: { $0.day == current }) {
            selectCandidate(match)
        } else if let preferred = initialDay, let match = list.first(where: { $0.day == preferred }) {
            selectCandidate(match)
        } else if let firstUnapplied = list.first(where: { !$0.isAlreadyApplied }) {
            selectCandidate(firstUnapplied)
        } else if let first = list.first {
            selectCandidate(first)
        }
    }

    private func runForecastDebounced() async {
        guard let template = selectedTemplate,
              let schema, schema.supportLevel.isFull,
              draft.parsedInterval != nil else {
            forecasting = false
            forecast = nil
            forecastError = nil
            return
        }
        forecasting = false
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else {
            forecasting = false
            return
        }

        forecasting = true
        forecastError = nil
        defer { forecasting = false }
        let service = OvertimeService()
        do {
            let result = try await service.forecastProcess(
                for: account,
                processCode: template.processCode,
                deptID: deptID,
                draft: draft,
                schema: schema
            )
            guard !Task.isCancelled else { return }
            forecast = result
        } catch let error as DingTalkError {
            guard !Task.isCancelled else { return }
            forecast = nil
            forecastError = error.message
        } catch {
            guard !Task.isCancelled else { return }
            forecast = nil
            forecastError = "审批流预演失败"
        }
    }
}
