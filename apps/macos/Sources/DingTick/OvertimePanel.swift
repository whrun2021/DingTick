import AppKit
import SwiftUI
import DingTickCore

struct OvertimePanel: View {
    let model: AppModel
    let navigation: Int
    let account: Account
    let today: Date
    let initialDay: String?
    let preloadedDays: [StatisticsDay]
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var activeMonth: Date
    @State private var rule: OvertimeRule = .fallback
    @State private var deptID = ""
    @State private var templates: [OvertimeTemplate] = []
    @State private var selectedProcessCode = ""
    @State private var schema: OvertimeFormSchema?
    @State private var statsDays: [StatisticsDay] = []
    @State private var appliedByDay: [String: AppliedOvertimeRecord] = [:]
    @State private var history = OvertimeHistory()
    @State private var checkedMonth = ""
    @State private var verifyRevision = 0
    @State private var verifyRequested = false
    @State private var previewRevision = 0
    private enum PanelFocus: Hashable { case reason, submit, cancelConfirmation }
    @FocusState private var focusedField: PanelFocus?
    @State private var returnFocus: PanelFocus?
    @State private var initialDraft = OvertimeDraft(day: "", startText: "", endText: "")
    @State private var acknowledge = false
    @State private var attendanceErrors = [String]()
    @State private var lastValidDay = ""
    @State private var preferredDay: String?
    @State private var focusRevision = 0
    private var draftMonth: String { draft.day.isEmpty ? currentMonthKey : String(draft.day.prefix(7)) }
    private var pending: [AppliedOvertimeRecord] {
        history.records.filter { ["PENDING", "SENDING"].contains($0.status) && $0.day.hasPrefix(draftMonth) }
    }
    private var dedupWarning: String? { history.conflict(draft) ?? history.notice(draft) }
    private var activeRule: OvertimeDurationRule { draft.durationRule(rule) }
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
        model: AppModel, navigation: Int,
        account: Account,
        today: Date,
        initialDay: String?,
        preloadedDays: [StatisticsDay],
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.navigation = navigation
        self.account = account
        self.today = today
        self.initialDay = initialDay
        self.preloadedDays = preloadedDays
        self.onClose = onClose
        _preferredDay = State(initialValue: initialDay?.count == 10 ? initialDay : nil)
        let initialDate = initialDay.flatMap { WorkClock.date("00:00", on: $0.count == 7 ? $0 + "-01" : $0) } ?? today
        _activeMonth = State(initialValue: StatisticsMonth(containing: initialDate).first)
    }

    private var monthInfo: StatisticsMonth { StatisticsMonth(containing: activeMonth) }
    private var todayDay: String { WorkClock.day(today) }
    private var currentMonthKey: String { String(WorkClock.day(monthInfo.first).prefix(7)) }
    private var isCurrentMonth: Bool { monthInfo.first == StatisticsMonth(containing: today).first }

    private var selectedTemplate: OvertimeTemplate? {
        templates.first { $0.processCode == selectedProcessCode }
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
        return OvertimeCalculator.calculate(start: interval.start, end: interval.end, rule: activeRule)
    }

    private var disabledReason: String? {
        if model.overtimeSubmitting || submission.isSubmitting { return "提交中，请勿重复操作" }
        if case .succeeded = submission.state { return "已提交到钉钉" }
        if loading { return "正在加载考勤与模板" }
        guard let schema, schema.supportLevel.isFull, schema.processCode == selectedProcessCode else {
            return "需在钉钉中打开"
        }
        guard !deptID.isEmpty, deptID != "-1" else { return "部门未知，请刷新核实" }
        guard checkedMonth == draftMonth else { return "正在核验历史申请" }
        if !pending.isEmpty { return "结果待核实，请勿重复提交" }
        guard let duration = currentBreakdown else { return "请填写有效起止时间，最长 31 天" }
        if let conflict = history.conflict(draft) { return conflict }
        if !duration.meetsThreshold { return "未达到起算门槛 \(activeRule.startTime) 分钟" }
        if duration.roundedHours <= 0 { return "扣除或取整后时长为零" }
        if draft.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请填写加班原因" }
        do {
            _ = try OvertimeSerializer.serializeFormValues(draft: draft, schema: schema, forForecast: false)
        } catch let error as OvertimeValidationError { return error.message } catch { return "表单无效" }
        if forecastError != nil || forecast?.success == false { return "预演失败，请刷新或在钉钉中打开" }
        guard let forecast, !forecasting else { return "审批流预演中" }
        if forecast.hasRequiredSelfSelect { return "需自选审批人，请在钉钉中打开" }
        return nil
    }

    private var confirming: Bool {
        if case .awaitingConfirmation = submission.state { return true }
        return false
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
                if !attendanceErrors.isEmpty {
                    HStack {
                        ScrollView {
                            Text("考勤缺段 · " + attendanceErrors.joined(separator: "；")).font(.caption).foregroundStyle(
                                .orange)
                        }.frame(maxHeight: 48)
                        Button("重试缺段") { resetContext(target: selectedCandidateDay) }
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    leftColumn
                        .frame(width: 270)
                    rightColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity)
                .disabled(loading)
                feedbackBar
                footerBar
            }
            .padding(12)
            .disabled(model.overtimeSubmitting || confirming)

            if case let .awaitingConfirmation(confirmation) = submission.state {
                confirmationOverlay(confirmation)
            }
        }
        .frame(minWidth: 780, minHeight: 600)
        .task(id: "\(currentMonthKey)-\(reloadToken)") {
            await loadMonthContext()
        }
        .task(id: "\(reloadToken)-\(draftMonth)-\(verifyRevision)-\(loading)") {
            guard !loading, checkedMonth != draftMonth else { return }
            await refreshHistory()
        }
        .task(id: previewRevision) { await runForecastDebounced() }
        .onChange(of: confirming || model.overtimeSubmitting) { _, busy in
            guard !busy, let target = returnFocus else { return }
            returnFocus = nil
            focusedField = disabledReason == nil ? target : .reason
        }
        .onChange(of: navigation) {
            guard !model.overtimeSubmitting, let target = initialDay else { return }
            if target.count == 10, let item = candidates.first(where: { $0.day == target }) {
                selectCandidate(item)
            } else if let date = WorkClock.date("00:00", on: target.count == 7 ? target + "-01" : target) {
                resetContext(month: date, target: target.count == 10 ? target : nil)
            }
        }
        .onChange(of: model.overtimeSubmitting) { _, busy in
            if !busy, history.records.contains(where: { $0.status == "SENDING" }) {
                checkedMonth = ""
                verifyRevision += 1
            }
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
                resetContext(target: selectedCandidateDay)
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
                        Text(loading ? "正在扫描本月打卡记录…" : !attendanceErrors.isEmpty ? "考勤不完整，请重试缺段" : "本月暂无满足起算门槛（≥\(rule.workDay.startTime) 分钟）的加班记录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 20)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(candidates) { candidate in
                                    candidateRow(candidate).id(candidate.day)
                                }
                            }
                        }
                        .onChange(of: focusRevision, initial: true) {
                            if let selectedCandidateDay { proxy.scrollTo(selectedCandidateDay, anchor: .center) }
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
                    Text(badge(candidate))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.primary.opacity(0.09), in: Capsule())
                }
                ForEach(history.records.filter { $0.day == candidate.day }, id: \.start) { item in
                    Text(
                        "审批时段 · \(WorkClock.time(item.start)) – \(WorkClock.day(item.end) == item.day ? WorkClock.time(item.end) : OvertimeCalculator.formatDateTime(item.end))"
                    )
                    .font(.caption2).monospacedDigit()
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

    private func badge(_ candidate: OvertimeCandidate) -> String {
        switch candidate.appliedRecord?.status {
        case "SUBMITTED": "已提交"
        case "SENDING", "PENDING": "核验未知"
        case nil: history.warning != nil || checkedMonth != currentMonthKey ? "核验未知" : "未申请"
        default: "已申请"
        }
    }

    private var ruleSummaryCard: some View {
        let work = activeRule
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
                    banner(icon: "exclamationmark.triangle.fill", color: .orange, text: dedupWarning)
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
                            resetContext(target: selectedCandidateDay, processCode: newCode)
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
                Text("自动填充 · 时间可微调")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let candidate = selectedCandidate {
                    Button("恢复打卡时间") {
                        guard updateStart(OvertimeCalculator.formatDateTime(candidate.start)) else { return }
                        draft.endText = OvertimeCalculator.formatDateTime(candidate.end)
                        invalidate()
                        validationMessage = nil
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(accent)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(schema?.dateRange?.startLabel ?? "开始时间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        TextField("yyyy-MM-dd HH:mm", text: Binding(
                            get: { draft.startText },
                            set: {
                                    guard updateStart($0) else { return }
                                    invalidate()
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
                                invalidate()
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135))], spacing: 8) {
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
                .fixedSize(horizontal: false, vertical: true)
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
                            invalidate()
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
                            invalidate()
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
                Text("需你填写 · 必填")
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
                    invalidate()
                    validationMessage = nil
                }
            ))
            .font(.system(size: 13))
            .focused($focusedField, equals: .reason)
            .frame(height: 76)
            .padding(4)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(trimmedEmpty ? Color.orange.opacity(0.55) : Color.primary.opacity(0.14))
            }
            Text("系统不会代填原因。请填写具体事项，核对后再确认提交。")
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

    @ViewBuilder private var feedbackBar: some View {
        if !pending.isEmpty {
            HStack {
                ScrollView {
                    Text("结果待核实 · 请勿重复提交 " + pending.map(\.label).joined(separator: "、")).font(.callout.bold())
                }.frame(maxHeight: 40)
                Button("核实历史状态") {
                    invalidate()
                    verifyRequested = true
                    checkedMonth = ""
                    verifyRevision += 1
                }.disabled(checkedMonth.isEmpty)
            }.padding(8).background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
        } else if validationMessage != nil || history.notice(draft) != nil {
            ScrollView {
                Text([validationMessage, history.notice(draft)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption.weight(.semibold)).foregroundStyle(.orange).frame(
                        maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 38)
        }
    }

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
            .disabled(draft.parsedInterval == nil)

            Button {
                openInDingTalk()
            } label: {
                Label("在钉钉打开", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.bordered)
            .disabled(loading || !pending.isEmpty || history.conflict(draft) != nil || OvertimeSerializer.openDingTalkURL(account: account, template: selectedTemplate) == nil)

            Spacer()
            if let disabledReason {
                ScrollView { Text(disabledReason).font(.caption).frame(maxWidth: .infinity, alignment: .trailing) }
                    .frame(maxHeight: 36)
            }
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
            .focused($focusedField, equals: .submit)
            .disabled(disabledReason != nil)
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

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(confirmation.summaryText)
                            .font(.system(size: 12.5))
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                            .textSelection(.enabled)

                        ForEach(confirmation.forecast.nodes) { node in
                            Text(
                                "\(node.kind.label) · \(node.name)（\(node.actors.count) 人） \(node.actors.joined(separator: "、"))"
                            )
                        }
                        Text("抄送共 \(confirmation.forecast.nodes.filter { $0.kind == .cc }.flatMap(\.actors).count) 人")
                        Text("历史核验 · " + historyLabel(confirmation.history.state))
                        if let notice = confirmation.history.notice(confirmation.draft) {
                            Text(notice).fontWeight(.semibold).foregroundStyle(.orange)
                            Toggle("我已核对，确认没有重复提交", isOn: $acknowledge)
                        }
                    }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 310)

                HStack {
                    Spacer()
                    Button("返回修改") {
                        guard !model.overtimeSubmitting, !submission.isSubmitting else { return }
                        submission.cancelConfirmation()
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.overtimeSubmitting || submission.isSubmitting)
                    .focused($focusedField, equals: .cancelConfirmation)
                    .onAppear { focusedField = .cancelConfirmation }
                    .buttonStyle(.bordered)
                    Button("确认提交到钉钉") {
                        Task { await executeConfirmedSubmit() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .disabled(
                        disabledReason != nil
                            || (confirmation.history.notice(confirmation.draft) != nil && !acknowledge))
                }
            }
            .padding(18)
            .frame(width: 490)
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

    private func historyLabel(_ state: OvertimeHistory.State) -> String {
        switch state {
        case .verifiedEmpty: "未发现申请"
        case .verifiedWithRecords: "已核验，有历史申请"
        case .partial: "部分完成"
        case .unknown: "未知"
        }
    }

    private func invalidate() {
        submission.invalidateConfirmation()
        forecast = nil
        forecasting = false
        forecastError = nil
        validationMessage = nil
        acknowledge = false
        copiedNotice = false
        previewRevision += 1
    }

    private func installDraft(_ value: OvertimeDraft) {
        initialDraft = value
        draft = value
    }

    private func mayDiscard() -> Bool {
        guard !model.overtimeSubmitting else { return false }
        if case .succeeded = submission.state { return true }
        guard draft.isDirty(comparedTo: initialDraft) else { return true }
        let alert = NSAlert()
        alert.messageText = "放弃当前加班申请的所有修改？"
        alert.addButton(withTitle: "继续填写")
        alert.addButton(withTitle: "放弃草稿")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func resetContext(month: Date? = nil, target: String? = nil, processCode: String? = nil) {
        guard mayDiscard() else { return }
        invalidate()
        loading = true
        if let month { activeMonth = StatisticsMonth(containing: month).first }
        if let processCode { model.setSelectedOvertimeProcessCode(processCode, for: account.id) }
        lastValidDay = ""
        preferredDay = target
        selectedCandidateDay = nil
        selectedProcessCode = ""
        schema = nil
        deptID = ""
        templates = []
        statsDays = []
        attendanceErrors = []
        history = .init()
        checkedMonth = ""
        verifyRevision = 0
        verifyRequested = false
        appliedByDay = [:]
        loadError = nil
        installDraft(OvertimeDraft(day: "", startText: "", endText: ""))
        reloadToken += 1
    }

    private func moveMonth(_ delta: Int) {
        guard let next = WorkClock.calendar.date(byAdding: .month, value: delta, to: monthInfo.first) else { return }
        resetContext(month: next)
    }

    private func selectCandidate(_ candidate: OvertimeCandidate) {
        focusRevision += 1
        guard candidate.day != selectedCandidateDay, mayDiscard() else { return }
        lastValidDay = candidate.day
        selectedCandidateDay = candidate.day
        installDraft(OvertimeDraft(
            day: candidate.day,
            startText: OvertimeCalculator.formatDateTime(candidate.start),
            endText: OvertimeCalculator.formatDateTime(candidate.end),
            selectValues: schema?.defaultSelectValues(for: rule.workDay) ?? [:]))
        invalidate()
    }

    private func updateStart(_ text: String) -> Bool {
        if let start = OvertimeCalculator.parseDateTime(text) {
            let day = WorkClock.day(start)
            if !lastValidDay.isEmpty && lastValidDay != day && draft.hasEnteredText {
                guard mayDiscard() else { return false }
                draft.reason = ""
                draft.extraTextValues = [:]
            }
            lastValidDay = day
        }
        draft.startText = text
        return true
    }

    private func adjustDraftTime(isStart: Bool, minutes: Int) {
        let current = isStart ? draft.startText : draft.endText
        guard let parsed = OvertimeCalculator.parseDateTime(current) else { return }
        let updated = OvertimeCalculator.formatDateTime(parsed.addingTimeInterval(TimeInterval(minutes * 60)))
        if isStart {
            guard updateStart(updated) else { return }
        } else {
            draft.endText = updated
        }
        invalidate()
        validationMessage = nil
    }

    private func requestConfirmation() {
        guard disabledReason == nil, let schema else { return }
        acknowledge = false
        validationMessage = nil
        let opener = focusedField ?? .submit
        let result = submission.requestConfirmation(
            draft: draft,
            schema: schema,
            forecast: forecast,
            rule: activeRule, account: account, deptID: deptID, month: draftMonth,
            generation: reloadToken, history: history
        )
        if case let .failure(error) = result {
            validationMessage = error.message
        } else {
            returnFocus = opener
        }
    }

    private func executeConfirmedSubmit() async {
        guard case let .awaitingConfirmation(snapshot) = submission.state, disabledReason == nil,
            model.account?.id == snapshot.accountID, snapshot.processCode == selectedProcessCode,
            snapshot.deptID == deptID, snapshot.generation == reloadToken, snapshot.month == draftMonth,
            snapshot.history == history, snapshot.schema == schema, snapshot.forecast == forecast,
            snapshot.history.notice(snapshot.draft) == nil || acknowledge,
            snapshot.formValuesJSON
                == (try? OvertimeSerializer.serializeFormValues(
                    draft: draft, schema: snapshot.schema, forForecast: false)),
            case .success = submission.beginSubmit()
        else { return }
        model.overtimeSubmitting = true
        defer { model.overtimeSubmitting = false }
        do {
            let id = try await model.overtimeService.submitConfirmed(
                for: account,
                processCode: snapshot.processCode, deptID: snapshot.deptID, confirmation: snapshot,
                warningsAcknowledged: acknowledge)
            guard model.account?.id == snapshot.accountID, let interval = snapshot.draft.parsedInterval else { return }
            if let id { submission.markSucceeded(instanceID: id) } else { submission = .init() }
            let record = AppliedOvertimeRecord(
                start: interval.start, end: interval.end,
                instanceID: id ?? "pending", status: id == nil ? "PENDING" : "SUBMITTED")
            history.records.insert(record, at: 0)
            if history.state == .verifiedEmpty { history.state = .verifiedWithRecords }
            appliedByDay[record.day] = record
        } catch {
            let text = (error as? OvertimeValidationError)?.message ?? "请核实历史状态"
            submission.markFailed(text)
            validationMessage = text
        }
    }

    @discardableResult
    private func copySummary() -> Bool {
        guard draft.parsedInterval != nil else { validationMessage = "请先核实起止时间"; return false }
        let text = OvertimeSerializer.formatSummary(
            draft: draft,
            schema: schema,
            breakdown: currentBreakdown,
            templateName: selectedTemplate?.name
        )
        NSPasteboard.general.clearContents()
        copiedNotice = NSPasteboard.general.setString(text, forType: .string)
        validationMessage = copiedNotice ? "已复制摘要" : "复制失败，请手动复制"
        return copiedNotice
    }

    private func openInDingTalk() {
        guard !model.overtimeSubmitting, pending.isEmpty, history.conflict(draft) == nil,
            let url = OvertimeSerializer.openDingTalkURL(account: account, template: selectedTemplate)
        else {
            validationMessage = "暂时无法打开，请核实历史及模板"
            return
        }
        validationMessage = (copiedNotice ? "已复制摘要 · " : "") + (NSWorkspace.shared.open(url) ? "已请求打开钉钉" : "打开钉钉失败")
    }

    private func copySummaryAndOpenDingTalk() {
        if copySummary() { openInDingTalk() }
    }

    private func loadMonthContext() async {
        loading = true
        loadError = nil
        let generation = reloadToken

        let service = model.overtimeService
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
        var failures = [String]()
        if existingForMonth.count == monthGroups.flatMap({ $0 }).count && reloadToken == 0 {
            fetchedStats = existingForMonth
        } else {
            var collected: [String: StatisticsDay] = [:]
            for group in monthGroups {
                guard !Task.isCancelled else { return }
                do {
                    let weekRows = try await cli.statistics(for: account, days: group, today: todayDay, cached: cache)
                    for row in weekRows { collected[row.day] = row }
                } catch {
                    failures.append(
                        [group.first, group.last].compactMap { $0 }.joined(separator: " – ") + "："
                            + ((error as? DingTalkError)?.message ?? "读取失败"))
                }
            }
            fetchedStats = Array(collected.values)
        }

        let (resolvedRule, resolvedDept, templatesResult) = await (fetchedRule, fetchedDept, fetchedTemplates)
        guard !Task.isCancelled else { return }

        guard generation == reloadToken else { return }
        attendanceErrors = failures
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

        await loadTemplateDetails(generation: generation)
        guard !Task.isCancelled, generation == reloadToken else { return }
        loading = false
        previewRevision += 1
    }

    private func loadTemplateDetails(generation: Int) async {
        guard let template = selectedTemplate else {
            schema = nil
            applyInitialCandidateSelection()
            return
        }
        loadError = nil
        let service = model.overtimeService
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

        guard generation == reloadToken, template.processCode == selectedProcessCode else { return }
        install(dedupResult, month: currentMonthKey)
        switch schemaResult {
        case let .success(parsed):
            schema = parsed
        case let .failure(error):
            schema = nil
            loadError = (error as? DingTalkError)?.message ?? "读取加班表单结构失败。"
        }

        applyInitialCandidateSelection()
    }

    private func install(_ result: OvertimeHistory, month: String) {
        checkedMonth = month
        history = result
        appliedByDay = Dictionary(result.records.map { ($0.day, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func refreshHistory() async {
        guard let date = WorkClock.date("00:00", on: draftMonth + "-01"), let template = selectedTemplate else {
            return
        }
        let month = StatisticsMonth(containing: date)
        let key = draftMonth, generation = reloadToken
        let verify = verifyRequested
        verifyRequested = false
        checkedMonth = ""
        let result = await model.overtimeService.fetchAppliedRecords(
            for: account, processCode: template.processCode,
            monthStartISO: key + "-01T00:00:00+08:00",
            monthEndISO: WorkClock.day(month.dates.last ?? date) + "T23:59:59+08:00", verifyPending: verify)
        guard !Task.isCancelled, generation == reloadToken, draftMonth == key else { return }
        install(result, month: key)
        invalidate()
        if verify { validationMessage = pending.isEmpty ? "历史已更新，请核对时段" : "结果待核实，请稍后再查" }
    }

    private func applyInitialCandidateSelection() {
        let list = candidates
        if let preferredDay {
            if let match = list.first(where: { $0.day == preferredDay }) { selectCandidate(match); return }
            validationMessage = preferredDay + " 无候选记录，请核对考勤或手动填写"
        } else if let pick = list.first(where: { !$0.isAlreadyApplied }) ?? list.first {
            selectCandidate(pick)
            return
        }
        installDraft(OvertimeDraft(
            day: "", startText: "", endText: "", selectValues: schema?.defaultSelectValues(for: rule.workDay) ?? [:]))
    }

    private func runForecastDebounced() async {
        guard !loading, checkedMonth == draftMonth, !deptID.isEmpty, deptID != "-1",
            let template = selectedTemplate, let schema, schema.supportLevel.isFull, draft.parsedInterval != nil
        else { return }
        let revision = previewRevision
        forecasting = true
        do {
            try await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, revision == previewRevision else { return }
            let result = try await model.overtimeService.forecastProcess(
                for: account, processCode: template.processCode,
                deptID: deptID, draft: draft, schema: schema)
            guard !Task.isCancelled, revision == previewRevision else { return }
            forecast = result
        } catch {
            guard !Task.isCancelled, revision == previewRevision else { return }
            forecastError = (error as? DingTalkError)?.message ?? "审批流预演失败"
        }
        forecasting = false
    }
}
