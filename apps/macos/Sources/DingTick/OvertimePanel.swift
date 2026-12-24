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
    private var dark: Bool { scheme == .dark }
    private var palette: SkinPalette { SkinPalette(skin: .standard, colorScheme: scheme) }
    private var brandTextColor: Color { dark ? Color(hex: 0x60A5FA) : palette.brandPrimary }
    @State private var activeMonth: Date
    @State private var rule: OvertimeRule = .fallback
    @State private var deptID = ""
    @State private var templates: [OvertimeTemplate] = []
    @State private var selectedProcessCode = ""
    @State private var schema: OvertimeFormSchema?
    @State private var statsDays: [StatisticsDay] = []
    @State private var cachedPreview: RecordsDatabase.OvertimePreview?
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
    @State private var preferredDay: String?
    @State private var selectedEstimateEnd: Date?
    @State private var editedSelectFields: Set<String> = []
    @State private var reviewSelectFields: Set<String> = []
    @State private var receiptDate: Date?
    @State private var submittedReceiptInterval = ""
    @State private var focusRevision = 0
    @State private var candidatesAsOf = Date()
    @State private var composingFields: Set<String> = []
    @State private var draftResetToken = 0
    @State private var reasonFocused = false
    @State private var reasonFocusRequestToken = 0
    private var isComposingTime: Bool { composingFields.contains("start") || composingFields.contains("end") }
    private var draftMonth: String { draft.day.isEmpty ? currentMonthKey : String(draft.day.prefix(7)) }
    private var pending: [AppliedOvertimeRecord] {
        history.records.filter {
            ["PENDING", "SENDING"].contains($0.status)
                && ($0.overlaps(draft) || (draft.parsedInterval == nil && $0.day.hasPrefix(draftMonth)))
        }
    }
    private var dedupWarning: String? { history.conflict(draft) ?? history.notice(draft) }
    private func isRestDay(_ day: String) -> Bool? {
        if let snapshot = model.snapshot, snapshot.accountID == account.id, snapshot.day == day {
            switch snapshot.schedule {
            case .work: return false
            case .rest: return true
            case .pending: break
            }
        }
        return statsDays.first { $0.day == day }?.isRestDay
    }
    private var activeRule: OvertimeDurationRule { draft.durationRule(rule, isRestDay: isRestDay(draft.day) == true) }
    private var submitted: Bool {
        if case .succeeded = submission.state { return true }
        return false
    }
    private var draftReadyToDiscard: Bool { !draft.isDirty(comparedTo: initialDraft) || submitted }
    @State private var loadError: String?
    @State private var loading = true

    @State private var selectedCandidateDay: String?
    @State private var draft = OvertimeDraft(day: "", startText: "", endText: "", reason: "")
    @State private var forecast: OvertimeForecast?
    @State private var forecastKey: String?
    @State private var forecastCache: [String: OvertimeForecast] = [:]
    @State private var forecastRetryToken = 0
    @State private var forecasting = false
    @State private var forecastError: String?
    @State private var submission = OvertimeSubmissionStateMachine()
    @State private var validationMessage: String?
    @State private var copiedNotice = false
    @State private var reloadToken = 0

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

    // Cached approvals annotate the list only. They never become a verified history or a submission context.
    private var previewRecords: [AppliedOvertimeRecord] {
        guard loading || (history.warning != nil && draftMonth == currentMonthKey) else { return [] }
        return cachedPreview?.records ?? []
    }

    private var showingCache: Bool {
        statsDays.contains { $0.cached && $0.day.hasPrefix(currentMonthKey) && ($0.start != nil || $0.end != nil) }
            || !previewRecords.isEmpty || (selectedTemplate == nil && cachedPreview?.templateName != nil)
    }

    private var candidates: [OvertimeCandidate] {
        let monthDays = statsDays.filter { $0.day.hasPrefix(currentMonthKey) }
        let liveSnapshot = isCurrentMonth && model.snapshot?.accountID == account.id ? model.snapshot : nil
        var displayRecords = appliedByDay
        for record in previewRecords where displayRecords[record.day] == nil { displayRecords[record.day] = record }
        return OvertimeCalculator.candidates(
            days: monthDays,
            todaySnapshot: liveSnapshot,
            now: candidatesAsOf,
            rule: rule,
            appliedByDay: displayRecords
        )
    }

    private var selectedCandidate: OvertimeCandidate? {
        candidates.first { $0.day == selectedCandidateDay }
    }

    private var confirmedEndForDraft: Date? {
        let fetched = statsDays.first { $0.day == draft.day }?.end
        let snapshot = model.snapshot
        let live = snapshot?.accountID == account.id && snapshot?.day == draft.day ? snapshot?.punches[.end] : nil
        return [fetched, live].compactMap { $0 }.max()
    }

    private var currentBreakdown: OvertimeDurationBreakdown? {
        guard let interval = draft.parsedInterval else { return nil }
        return OvertimeCalculator.calculate(start: interval.start, end: interval.end, rule: activeRule)
    }

    private var desiredForecastKey: String? {
        guard !submitted, !loading, checkedMonth == draftMonth, !deptID.isEmpty, deptID != "-1",
              let schema, schema.supportLevel.isFull, schema.processCode == selectedProcessCode,
              let breakdown = currentBreakdown, breakdown.meetsThreshold, breakdown.roundedHours > 0,
              history.conflict(draft) == nil
        else { return nil }
        return OvertimeSerializer.forecastKey(
            accountID: account.id, deptID: deptID, draft: draft, schema: schema
        )
    }

    private var forecastMatchesCurrent: Bool {
        desiredForecastKey != nil && forecastKey == desiredForecastKey
    }

    private var activeForecast: OvertimeForecast? {
        forecastMatchesCurrent ? forecast : nil
    }

    private var activeForecastError: String? {
        forecastMatchesCurrent ? forecastError : nil
    }

    private var forecastTaskID: String {
        "\(desiredForecastKey ?? "")|\(forecastRetryToken)|\(isComposingTime)"
    }

    private var disabledReason: String? {
        if model.overtimeSubmitting || submission.isSubmitting { return "提交中，请勿重复操作" }
        if submitted { return "已提交到钉钉" }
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
        if activeForecastError != nil || activeForecast?.success == false { return "预演失败，请刷新或在钉钉中打开" }
        guard let activeForecast, !forecasting else { return "审批流预演中" }
        if activeForecast.hasRequiredSelfSelect { return "需自选审批人，请在钉钉中打开" }
        return nil
    }

    private var confirming: Bool {
        if case .awaitingConfirmation = submission.state { return true }
        return false
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    headerBar
                    if let loadError {
                        banner(icon: "exclamationmark.triangle.fill", color: palette.warning, text: loadError)
                    }
                    if !attendanceErrors.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(palette.warning)
                            ScrollView {
                                Text("考勤缺段 · " + attendanceErrors.joined(separator: "；"))
                                    .font(.caption)
                                    .foregroundStyle(palette.warning)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 48)
                            Button("重试缺段") { resetContext(target: selectedCandidateDay) }
                                .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.warning), compact: true))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(palette.warning.opacity(dark ? 0.12 : 0.08))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(palette.warning.opacity(0.28), lineWidth: 0.75)
                        }
                    }
                    GeometryReader { geometry in
                        let available = max(0, geometry.size.width - 24)
                        let candidateWidth = min(272, max(232, available * 0.25))
                        let previewWidth = min(360, max(280, available * 0.315))
                        HStack(alignment: .top, spacing: 12) {
                            if submitted {
                                submissionOutcomeCard.frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                candidatesColumn
                                    .frame(width: candidateWidth)
                                    .frame(maxHeight: .infinity)
                                applicationColumn.frame(maxWidth: .infinity)
                                previewColumn.frame(width: previewWidth)
                            }
                        }
                    }
                    .disabled(loading)
                }
                .padding(.horizontal, 14)
                .padding(.top, 0)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !submitted {
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(palette.divider)
                            .frame(height: 0.5)
                        VStack(spacing: 8) {
                            feedbackBar
                            footerBar
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .background(palette.footerBackground)
                }
            }
            .disabled(model.overtimeSubmitting || confirming)

            if case let .awaitingConfirmation(confirmation) = submission.state {
                confirmationOverlay(confirmation)
            }
        }
        .frame(minWidth: 780, minHeight: 580)
        .task(id: "\(currentMonthKey)-\(reloadToken)") {
            await loadMonthContext()
        }
        .task(id: "\(reloadToken)-\(draftMonth)-\(verifyRevision)-\(loading)") {
            guard !loading, checkedMonth != draftMonth else { return }
            await refreshHistory()
        }
        .task(id: forecastTaskID) { await runForecastDebounced() }
        .onAppear { model.approveOvertimeWindowClose = { !confirming && mayDiscard() } }
        .onDisappear { model.approveOvertimeWindowClose = nil }
        .onChange(of: model.snapshot) {
            candidatesAsOf = Date()
        }
        .onChange(of: confirmedEndForDraft) { _, confirmedEnd in
            guard let confirmedEnd, let selectedEstimateEnd, !submitted, !model.overtimeSubmitting else { return }
            if draft.endText == OvertimeCalculator.formatDateTime(selectedEstimateEnd) {
                let updated = OvertimeCalculator.formatDateTime(confirmedEnd)
                if initialDraft.endText == draft.endText { initialDraft.endText = updated }
                draft.endText = updated
                invalidateSubmissionState()
                syncForecastFromCacheIfAvailable()
            }
            self.selectedEstimateEnd = nil
        }
        .onChange(of: todayDay) {
            guard !submitted, !model.overtimeSubmitting else { return }
            invalidateSubmissionState()
            resetForecast(clearCache: true)
            checkedMonth = ""
            verifyRevision += 1
        }
        .onChange(of: confirming || model.overtimeSubmitting) { _, busy in
            guard !busy, let target = returnFocus else { return }
            returnFocus = nil
            let destination: PanelFocus = disabledReason == nil ? target : .reason
            if destination == .reason {
                focusedField = nil
                reasonFocusRequestToken += 1
            } else {
                focusedField = destination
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
        HStack(spacing: 10) {
            DesktopPageIcon(symbol: "moon.stars.fill", size: 28, cornerRadius: 8, iconSize: 13.5)
            Text("加班申请")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .lineLimit(1)
            Spacer()
            if loading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(showingCache ? "已显示缓存，正在更新…" : "读取中…").font(.caption).foregroundStyle(.secondary)
                }
            } else if showingCache {
                Text("部分数据来自本地缓存").font(.caption).foregroundStyle(.secondary)
            }
            Button {
                resetContext(target: selectedCandidateDay)
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(TactileActionButtonStyle(variant: .secondary))
            .disabled(loading || submission.isSubmitting)
        }
    }

    // MARK: - Candidates Column

    private var candidatesColumn: some View {
        let historyVerified = history.warning == nil && checkedMonth == currentMonthKey
        let unappliedCount = historyVerified ? candidates.filter { $0.appliedRecord == nil }.count : 0
        let manualShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("候选加班日")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                Spacer(minLength: 4)
                if unappliedCount > 0 {
                    Text("待申请 \(unappliedCount)/\(candidates.count)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(brandTextColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background { Capsule().fill(palette.brandPrimary.opacity(dark ? 0.18 : 0.11)) }
                        .overlay { Capsule().strokeBorder(palette.brandPrimary.opacity(0.28), lineWidth: 0.6) }
                } else {
                    Text("\(candidates.count) 天")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background { Capsule().fill(palette.pillFill) }
                        .overlay { Capsule().strokeBorder(palette.pillBorder, lineWidth: 0.6) }
                }
            }

            HStack {
                Button { moveMonth(-1) } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true, iconOnly: true))
                .accessibilityLabel("上个月")
                .disabled(loading)

                Spacer()
                Text(StatisticsFormat.monthTitle(for: monthInfo.first))
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Spacer()

                Button { moveMonth(1) } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true, iconOnly: true))
                .accessibilityLabel("下个月")
                .disabled(loading || isCurrentMonth)
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            if !draft.day.isEmpty && draft.day != selectedCandidateDay {
                HStack(spacing: 5) {
                    Image(systemName: "pencil.line")
                        .font(.system(size: 10, weight: .semibold))
                    Text("手动时段 · \(draft.day)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundStyle(brandTextColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { manualShape.fill(palette.brandPrimary.opacity(dark ? 0.14 : 0.08)) }
                .overlay { manualShape.strokeBorder(palette.brandPrimary.opacity(0.24), lineWidth: 0.6) }
            }

            if candidates.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text(loading ? "正在扫描本月打卡记录…" : !attendanceErrors.isEmpty ? "考勤不完整，请重试缺段" : "本月暂无满足起算门槛（≥\(rule.workDay.startTime) 分钟）的加班记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(candidates) { candidate in
                                candidateRow(candidate).id(candidate.day)
                            }
                        }
                        .padding(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: focusRevision, initial: true) {
                        if let selectedCandidateDay { proxy.scrollTo(selectedCandidateDay, anchor: .center) }
                    }
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bentoCard(cornerRadius: 15)
    }

    private func candidateRow(_ candidate: OvertimeCandidate) -> some View {
        let isSelected = candidate.day == selectedCandidateDay
        let isCached = statsDays.contains { $0.day == candidate.day && $0.cached }
        let records = appliedByDay[candidate.day] == nil ? previewRecords : history.records
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let statusLabel = badge(candidate)
        let statusTint: Color = switch statusLabel {
        case "未申请": palette.brandPrimary
        case "已提交", "已申请": palette.success
        default: palette.warning
        }
        let statusForeground: Color = isSelected ? .white : (statusLabel == "未申请" ? brandTextColor : statusTint)

        return Button {
            selectCandidate(candidate)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(StatisticsFormat.anomalyDateLabel(for: candidate.day))
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(StatisticsFormat.weekdayShort(for: candidate.day))
                        .font(.caption)
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                    Spacer(minLength: 4)
                    Text(statusLabel)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(statusForeground)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background {
                            Capsule().fill(isSelected ? Color.white.opacity(0.22) : statusTint.opacity(dark ? 0.18 : 0.11))
                        }
                        .overlay {
                            Capsule().strokeBorder(isSelected ? Color.white.opacity(0.28) : statusTint.opacity(0.28), lineWidth: 0.5)
                        }
                }
                ForEach(Array(records.filter { $0.day == candidate.day }.enumerated()), id: \.offset) { _, item in
                    Text(
                        "审批时段 · \(WorkClock.time(item.start)) – \(WorkClock.day(item.end) == item.day ? WorkClock.time(item.end) : OvertimeCalculator.formatDateTime(item.end))"
                    )
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                }

                HStack(spacing: 4) {
                    Text("\(WorkClock.time(candidate.start))–\(WorkClock.time(candidate.end))")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                    if isCached { Text("缓存").font(.caption2) }
                    if candidate.isOvernight {
                        Text("次日")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isSelected ? .white : brandTextColor)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background {
                                Capsule().fill(isSelected ? Color.white.opacity(0.22) : palette.brandPrimary.opacity(dark ? 0.18 : 0.12))
                            }
                    }
                    if candidate.isLiveOngoing {
                        Text("暂估")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isSelected ? .white : palette.warning)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background {
                                Capsule().fill(isSelected ? Color.white.opacity(0.22) : palette.warning.opacity(dark ? 0.18 : 0.12))
                            }
                    }
                    Spacer(minLength: 4)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(candidate.breakdown.formattedHours)
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundStyle(isSelected ? .white : .primary)
                        Text("(\(candidate.breakdown.effectiveMinutes)m)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.8) : .secondary)
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                }
                .foregroundStyle(isSelected ? Color.white.opacity(0.92) : .secondary)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isSelected {
                    ZStack {
                        shape.fill(
                            LinearGradient(
                                colors: [palette.brandPrimary, palette.brandSecondary],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        shape.fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.18), .clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                    .shadow(color: palette.brandPrimary.opacity(dark ? 0.32 : 0.22), radius: 5, x: 0, y: 2)
                } else {
                    shape.fill(palette.pillFill)
                }
            }
            .overlay {
                shape.strokeBorder(
                    isSelected ? Color.white.opacity(0.22) : palette.pillBorder,
                    lineWidth: isSelected ? 0.75 : 0.5
                )
            }
            .foregroundStyle(isSelected ? .white : .primary)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private func badge(_ candidate: OvertimeCandidate) -> String {
        if appliedByDay[candidate.day] == nil, let record = candidate.appliedRecord {
            return ["PENDING", "SENDING"].contains(record.status) ? "待核实" : "本地有申请"
        }
        return switch candidate.appliedRecord?.status {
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
                    .background {
                        Capsule().fill((rule.source == .enterprise ? palette.brandPrimary : Color.secondary).opacity(dark ? 0.18 : 0.12))
                    }
                    .overlay {
                        Capsule().strokeBorder((rule.source == .enterprise ? palette.brandPrimary : Color.secondary).opacity(0.26), lineWidth: 0.6)
                    }
                    .foregroundStyle(rule.source == .enterprise ? brandTextColor : Color.secondary)
            }
            Text("起算门槛：\(work.startTime) 分钟 · \(work.roundType.displayName)（步长 \(String(format: "%.1f", work.stepValue))h）")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("扣除时段：\(framesText)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bentoCard(cornerRadius: 15)
    }

    // MARK: - Application and Preview

    private var applicationColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                templateCard

                if !loading, let dedupWarning {
                    banner(icon: "exclamationmark.triangle.fill", color: palette.warning, text: dedupWarning)
                }

                if let schema, !schema.supportLevel.isFull {
                    degradedCard(schema.supportLevel.degradedReasons)
                }

                timeCard
                if isRestDay(draft.day) == nil, !draft.day.isEmpty {
                    Text("排班日类型未核实，暂按工作日时长规则。请核对企业排班及假日设置。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if let schema, (!schema.selectFields.isEmpty || !schema.extraTextFields.isEmpty) {
                    dynamicFieldsCard(schema)
                }

                reasonCard
            }
            .padding(2)
        }
    }

    private var templateCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("审批模板")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(templates.count > 1 ? .primary : .secondary)
                    if let tpl = selectedTemplate {
                        Text(tpl.source.label)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background { Capsule().fill(palette.pillFill) }
                            .overlay { Capsule().strokeBorder(palette.pillBorder, lineWidth: 0.6) }
                    }
                }
                if templates.count <= 1 {
                    Text(selectedTemplate?.name ?? cachedPreview?.templateName.map { $0 + "（缓存）" }
                        ?? (loading ? "正在发现加班审批模板…" : "未找到加班审批模板"))
                        .font(.system(size: 13.5, weight: .semibold))
                }
            }
            Spacer(minLength: 8)
            if templates.count > 1 {
                GlassSelectControl(
                    label: "审批模板",
                    selection: Binding(
                        get: { selectedProcessCode },
                        set: { newCode in
                            guard newCode != selectedProcessCode else { return }
                            resetContext(target: selectedCandidateDay, processCode: newCode)
                        }
                    ),
                    placeholder: "请选择模板",
                    options: templates.map { (value: $0.processCode, title: $0.name) },
                    allowEmpty: false,
                    width: 204
                )
            }
        }
        .padding(13)
        .bentoCard(cornerRadius: 15)
    }

    private func degradedCard(_ reasons: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("当前模板需在钉钉客户端提交（已自动启用降级模式）", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.warning)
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
            .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.overtime)))
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bentoCard(cornerRadius: 15, tint: palette.warning)
    }

    private var timeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("加班时段")
                    .font(.system(size: 13, weight: .semibold))
                if !draft.day.isEmpty {
                    Text("\(StatisticsFormat.anomalyDateLabel(for: draft.day)) \(StatisticsFormat.weekdayShort(for: draft.day))")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(brandTextColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background { Capsule().fill(palette.brandPrimary.opacity(dark ? 0.16 : 0.10)) }
                        .overlay { Capsule().strokeBorder(palette.brandPrimary.opacity(0.24), lineWidth: 0.5) }
                }
                Spacer()
                if let candidate = selectedCandidate {
                    Button(candidate.isLiveOngoing ? "使用最新暂估时间" : "恢复打卡时间") {
                        let resolved: OvertimeCandidate
                        if candidate.isLiveOngoing {
                            candidatesAsOf = Date()
                            resolved = candidates.first { $0.day == candidate.day } ?? candidate
                        } else {
                            resolved = candidate
                        }
                        guard updateStart(OvertimeCalculator.formatDateTime(resolved.start)) else { return }
                        draft.endText = OvertimeCalculator.formatDateTime(resolved.end)
                        selectedEstimateEnd = resolved.isLiveOngoing ? resolved.end : nil
                        invalidateSubmissionState()
                        syncForecastFromCacheIfAvailable()
                        validationMessage = nil
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.brandPrimary), compact: true))
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(schema?.dateRange?.startLabel ?? "开始时间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 5) {
                        GlassTextField(
                            placeholder: "yyyy-MM-dd HH:mm",
                            text: Binding(
                                get: { draft.startText },
                                set: {
                                    guard updateStart($0) else { return }
                                    invalidateSubmissionState()
                                    syncForecastFromCacheIfAvailable()
                                    validationMessage = nil
                                }
                            ),
                            alignment: .leading,
                            monospaced: true,
                            width: nil,
                            accessibilityLabel: schema?.dateRange?.startLabel ?? "开始时间",
                            resetToken: draftResetToken,
                            onComposingChange: { setComposing($0, field: "start") }
                        )
                        Button("−15") { adjustDraftTime(isStart: true, minutes: -15) }
                            .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                        Button("+15") { adjustDraftTime(isStart: true, minutes: 15) }
                            .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(schema?.dateRange?.endLabel ?? "结束时间")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 5) {
                        GlassTextField(
                            placeholder: "yyyy-MM-dd HH:mm",
                            text: Binding(
                                get: { draft.endText },
                                set: {
                                    draft.endText = $0
                                    invalidateSubmissionState()
                                    syncForecastFromCacheIfAvailable()
                                    validationMessage = nil
                                }
                            ),
                            alignment: .leading,
                            monospaced: true,
                            width: nil,
                            accessibilityLabel: schema?.dateRange?.endLabel ?? "结束时间",
                            resetToken: draftResetToken,
                            onComposingChange: { setComposing($0, field: "end") }
                        )
                        Button("−15") { adjustDraftTime(isStart: false, minutes: -15) }
                            .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                        Button("+15") { adjustDraftTime(isStart: false, minutes: 15) }
                            .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                    }
                }
            }

            if let selectedEstimateEnd, draft.endText == OvertimeCalculator.formatDateTime(selectedEstimateEnd) {
                Text("下班尚未打卡 · 暂估至 \(WorkClock.time(selectedEstimateEnd))（北京时间）")
                    .font(.caption).foregroundStyle(palette.warning)
            }
            if currentBreakdown == nil && (!draft.startText.isEmpty || !draft.endText.isEmpty) {
                Text(draft.startText.trimmingCharacters(in: .whitespaces).count == 10
                     ? "请补全开始时分（HH:mm）。"
                     : "时间格式须为 yyyy-MM-dd HH:mm，且结束时间晚于开始时间（支持跨午夜）。")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
            }
        }
        .padding(13)
        .bentoCard(cornerRadius: 15)
    }

    private var previewColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                submissionOutcomeCard
                durationPreviewCard
                forecastCard
                ruleSummaryCard
            }
            .padding(2)
        }
    }

    private var durationPreviewCard: some View {
        let interval = draft.parsedInterval
        let breakdown = currentBreakdown
        let heroShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("可申请折算时长")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(breakdown.map { $0.meetsThreshold ? String($0.formattedHours.dropLast()) + " 小时" : "0 小时" } ?? "—")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(brandTextColor)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { heroShape.fill(palette.brandPrimary.opacity(dark ? 0.14 : 0.08)) }
            .overlay { heroShape.strokeBorder(palette.brandPrimary.opacity(0.26), lineWidth: 0.75) }

            Text("申请时段预览")
                .font(.system(size: 13, weight: .semibold))
            if let interval, let breakdown {
                LabeledContent("开始", value: OvertimeCalculator.formatDateTime(interval.start))
                    .monospacedDigit()
                LabeledContent("结束", value: OvertimeCalculator.formatDateTime(interval.end))
                    .monospacedDigit()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 74))], spacing: 6) {
                    metricPill(title: "原始时长", value: "\(breakdown.rawMinutes) 分钟")
                    metricPill(title: "扣除时长", value: "−\(breakdown.skippedMinutes) 分钟")
                    metricPill(title: "有效时长", value: "\(breakdown.effectiveMinutes) 分钟")
                }
                if !breakdown.deductedFrames.isEmpty {
                    Text("已扣除：\(breakdown.deductedFrames.map(\.label).joined(separator: "、"))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("填写有效的起止时间后显示预览。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bentoCard(cornerRadius: 15, tint: palette.brandPrimary)
    }

    private func metricPill(title: String, value: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { shape.fill(palette.pillFill) }
        .overlay { shape.strokeBorder(palette.pillBorder, lineWidth: 0.5) }
    }

    private func dynamicFieldsCard(_ schema: OvertimeFormSchema) -> some View {
        let totalRows = schema.selectFields.count + schema.extraTextFields.count
        return VStack(alignment: .leading, spacing: 8) {
            Text("表单选项")
                .font(.system(size: 13, weight: .semibold))
            VStack(spacing: 0) {
                ForEach(Array(schema.selectFields.enumerated()), id: \.element.id) { idx, field in
                    HStack(alignment: .center, spacing: 12) {
                        HStack(spacing: 3) {
                            Text(field.label)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(2)
                            if field.required {
                                Text("*").foregroundStyle(palette.danger)
                            }
                        }
                        Spacer(minLength: 12)
                        GlassSelectControl(
                            label: field.label,
                            selection: Binding(
                                get: { draft.selectValues[field.label] ?? "" },
                                set: { updateSelectValue($0, for: field.label) }
                            ),
                            placeholder: field.required ? "请选择" : "不填",
                            options: field.options.map { (value: $0, title: $0) },
                            allowEmpty: !field.required,
                            width: 204
                        )
                    }
                    .padding(.vertical, 6)
                    if idx < totalRows - 1 {
                        Rectangle().fill(palette.divider).frame(height: 0.5)
                    }
                }
                ForEach(Array(schema.extraTextFields.enumerated()), id: \.element.id) { idx, extra in
                    let globalIndex = schema.selectFields.count + idx
                    HStack(alignment: .center, spacing: 12) {
                        HStack(spacing: 4) {
                            Text(extra.label)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(2)
                            Text(extra.required ? "*" : "选填")
                                .font(.system(size: 10.5))
                                .foregroundStyle(extra.required ? palette.danger : .secondary)
                        }
                        Spacer(minLength: 12)
                        GlassTextField(
                            placeholder: extra.placeholder ?? (extra.required ? "请填写" : "留空则不提交"),
                            text: Binding(
                                get: { draft.extraTextValues[extra.label] ?? "" },
                                set: {
                                    draft.extraTextValues[extra.label] = $0
                                    invalidateSubmissionState()
                                    validationMessage = nil
                                }
                            ),
                            alignment: .trailing,
                            width: 204,
                            accessibilityLabel: extra.label,
                            resetToken: draftResetToken,
                            onComposingChange: { setComposing($0, field: "extra:\(extra.label)") }
                        )
                    }
                    .padding(.vertical, 6)
                    if globalIndex < totalRows - 1 {
                        Rectangle().fill(palette.divider).frame(height: 0.5)
                    }
                }
            }
            if !reviewSelectFields.isEmpty {
                Text("核算规则已变化，请复核已手动填写的选项：" + reviewSelectFields.sorted().joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(palette.warning)
            }
        }
        .padding(13)
        .bentoCard(cornerRadius: 15)
    }

    private var reasonCard: some View {
        let label = schema?.reasonField?.label ?? "加班原因"
        let placeholder = schema?.reasonField?.placeholder ?? "请由本人填写具体加班事由（必填）"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                Text("必填").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            GlassTextEditor(
                placeholder: placeholder,
                text: Binding(
                    get: { draft.reason },
                    set: {
                        draft.reason = $0
                        invalidateSubmissionState()
                        validationMessage = nil
                    }
                ),
                accessibilityLabel: label,
                resetToken: draftResetToken,
                focusRequestToken: reasonFocusRequestToken,
                isComposing: composingFields.contains("reason"),
                onComposingChange: { setComposing($0, field: "reason") },
                onFocusChange: {
                    reasonFocused = $0
                    if $0 { focusedField = .reason }
                    else if focusedField == .reason { focusedField = nil }
                }
            )
        }
        .padding(13)
        .bentoCard(cornerRadius: 15)
    }

    private var forecastCard: some View {
        let isUpdating = desiredForecastKey != nil && !forecastMatchesCurrent
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("审批流预览")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if forecasting || isUpdating {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text(forecast != nil ? "更新中…" : "预演中…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(brandTextColor)
                    }
                } else if let activeForecast {
                    HStack(spacing: 6) {
                        Text(activeForecast.success ? "预演通过" : "预演未返回完整节点")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(activeForecast.success ? palette.success : palette.warning)
                        if activeForecast.success {
                            Button { retryForecast() } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true, iconOnly: true))
                            .accessibilityLabel("重新预演")
                            .help("重新预演审批流")
                            .disabled(submission.isSubmitting)
                        } else {
                            Button("重试预演") { retryForecast() }
                                .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.warning), compact: true))
                                .disabled(submission.isSubmitting)
                        }
                    }
                }
            }

            if let activeForecast {
                forecastNodesView(activeForecast)
            } else if let activeForecastError {
                VStack(alignment: .leading, spacing: 6) {
                    Text("审批流预演暂不可用：\(activeForecastError)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("重试预演") { retryForecast() }
                        .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.warning), compact: true))
                        .disabled(submission.isSubmitting)
                }
            } else if desiredForecastKey != nil {
                if let stale = forecast {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("正在按当前时段与选项刷新审批流…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        forecastNodesView(stale).opacity(0.45)
                    }
                } else {
                    Text("输入完成后将自动预演审批流…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if history.conflict(draft) != nil {
                Text("当前时段与已有申请重叠，调整时段后将自动预演审批流。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let breakdown = currentBreakdown, !breakdown.meetsThreshold || breakdown.roundedHours <= 0 {
                Text("达到起算门槛且折算时长大于零后将自动预演审批流。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("填写有效的加班时段后自动预演审批人与抄送节点。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bentoCard(cornerRadius: 15)
    }

    @ViewBuilder
    private func forecastNodesView(_ item: OvertimeForecast) -> some View {
        if item.hasRequiredSelfSelect {
            banner(
                icon: "person.badge.plus",
                color: palette.warning,
                text: "当前流程包含必填自选审批人，当前版本暂不支持自动选人，请点击「在钉钉打开」完成提交。"
            )
        }
        if item.nodes.isEmpty {
            Text("审批节点将按企业审批流自动路由。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(item.nodes) { node in
                    let nodeTint = node.kind == .cc ? palette.teal : palette.brandPrimary
                    let nodeText = node.kind == .cc ? palette.teal : brandTextColor
                    HStack(spacing: 8) {
                        Text(node.kind.label)
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background { Capsule().fill(nodeTint.opacity(dark ? 0.18 : 0.12)) }
                            .overlay { Capsule().strokeBorder(nodeTint.opacity(0.28), lineWidth: 0.6) }
                            .foregroundStyle(nodeText)
                        Text(node.name)
                            .font(.system(size: 12.5, weight: .medium))
                        if !node.actors.isEmpty {
                            Text(node.actors.joined(separator: "、"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if node.isRequiredSelfSelect {
                            Text("需自选（必填）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.warning)
                        }
                        Spacer()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var submissionOutcomeCard: some View {
        switch submission.state {
        case let .succeeded(instanceID):
            VStack(alignment: .leading, spacing: 8) {
                Label("加班申请已提交到钉钉", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.success)
                Text("申请时段：\(submittedReceiptInterval.isEmpty ? "\(draft.startText) – \(draft.endText)" : submittedReceiptInterval)")
                if let receiptDate { Text("提交时间：\(OvertimeCalculator.formatDateTime(receiptDate))（北京时间）") }
                if let instanceID, !instanceID.isEmpty {
                    Text("审批实例编号：\(instanceID)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Button("返回考勤统计") { onClose() }
                        .buttonStyle(TactileActionButtonStyle(variant: .secondary))
                    Button("继续填写下一笔") {
                        let next = candidates.first { !$0.isAlreadyApplied && !$0.isLiveOngoing }
                        resetContext(target: next?.day)
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.brandPrimary)))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .bentoCard(cornerRadius: 15, tint: palette.success)

        case let .failed(message, _):
            VStack(alignment: .leading, spacing: 8) {
                Label("提交失败：\(message)", systemImage: "xmark.octagon.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.danger)
                Button {
                    copySummaryAndOpenDingTalk()
                } label: {
                    Label("复制摘要并在钉钉打开", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.overtime)))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .bentoCard(cornerRadius: 15, tint: palette.danger)

        default:
            EmptyView()
        }
    }

    // MARK: - Footer & Secondary Confirmation

    @ViewBuilder private var feedbackBar: some View {
        if !pending.isEmpty {
            HStack(spacing: 10) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("结果待核实 · 请勿重复提交 " + pending.map(\.label).joined(separator: "、"))
                            .font(.callout.bold())
                            .foregroundStyle(palette.warning)
                        if let validationMessage { Text(validationMessage).font(.caption) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 50)
                Button(checkedMonth.isEmpty ? "正在核实…" : "核实历史状态") {
                    invalidateSubmissionState()
                    verifyRequested = true
                    checkedMonth = ""
                    verifyRevision += 1
                }
                .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.warning), compact: true))
                .disabled(checkedMonth.isEmpty)
            }
            .padding(10)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.warning.opacity(dark ? 0.14 : 0.09))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.warning.opacity(0.30), lineWidth: 0.75)
            }
        } else if let validationMessage {
            ScrollView {
                Text(validationMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 38)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let disabledReason {
                ScrollView {
                    Text(disabledReason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 36)
            }
            Spacer(minLength: 0)
            Button {
                copySummary()
            } label: {
                Label(copiedNotice ? "已复制摘要" : "复制加班摘要", systemImage: copiedNotice ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(TactileActionButtonStyle(variant: .secondary))
            .disabled(draft.parsedInterval == nil)

            Button {
                openInDingTalk()
            } label: {
                Label("在钉钉打开", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(TactileActionButtonStyle(variant: .secondary))
            .disabled(loading || !pending.isEmpty || history.conflict(draft) != nil || OvertimeSerializer.openDingTalkURL(account: account, template: selectedTemplate) == nil)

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
            .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.brandPrimary)))
            .focused($focusedField, equals: .submit)
            .disabled(disabledReason != nil)
        }
    }

    private func confirmationOverlay(_ confirmation: OvertimeSubmissionConfirmation) -> some View {
        let sheetShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let summaryShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack {
            Color.black.opacity(dark ? 0.52 : 0.34).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                Label("二次确认 · 提交加班申请", systemImage: "checkmark.shield.fill")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(brandTextColor)

                Text("请最后核对以下加班申请信息。点击「确认提交到钉钉」后将正式发起审批单。")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(confirmation.summaryText)
                            .font(.system(size: 12.5))
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background { summaryShape.fill(palette.pillFill) }
                            .overlay { summaryShape.strokeBorder(palette.pillBorder, lineWidth: 0.5) }
                            .textSelection(.enabled)

                        ForEach(confirmation.forecast.nodes) { node in
                            Text(
                                "\(node.kind.label) · \(node.name)（\(node.actors.count) 人） \(node.actors.joined(separator: "、"))"
                            )
                        }
                        Text("抄送共 \(confirmation.forecast.nodes.filter { $0.kind == .cc }.flatMap(\.actors).count) 人")
                        Text("历史核验 · " + historyLabel(confirmation.history.state))
                        if let notice = confirmation.history.notice(confirmation.draft) {
                            Text(notice).fontWeight(.semibold).foregroundStyle(palette.warning)
                            Toggle("我已核对，确认没有重复提交", isOn: $acknowledge)
                        }
                    }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 310)

                HStack(spacing: 8) {
                    Spacer()
                    Button("返回修改") {
                        guard !model.overtimeSubmitting, !submission.isSubmitting else { return }
                        submission.cancelConfirmation()
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.overtimeSubmitting || submission.isSubmitting)
                    .focused($focusedField, equals: .cancelConfirmation)
                    .onAppear { focusedField = .cancelConfirmation }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary))
                    Button("确认提交到钉钉") {
                        Task { await executeConfirmedSubmit() }
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.brandPrimary)))
                    .disabled(
                        disabledReason != nil
                            || (confirmation.history.notice(confirmation.draft) != nil && !acknowledge))
                }
            }
            .padding(18)
            .frame(width: 490)
            .background {
                ZStack {
                    sheetShape.fill(.regularMaterial)
                    sheetShape.fill(palette.cardFill(reduceTransparency: true).opacity(dark ? 0.78 : 0.88))
                }
            }
            .overlay {
                sheetShape.strokeBorder(
                    LinearGradient(
                        colors: palette.cardBorderColors,
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            }
            .shadow(color: Color.black.opacity(dark ? 0.45 : 0.18), radius: 24, x: 0, y: 10)
        }
    }

    private func banner(icon: String, color: Color, text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.caption).foregroundStyle(color == .secondary ? .secondary : color)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background { shape.fill(color.opacity(dark ? 0.12 : 0.08)) }
        .overlay { shape.strokeBorder(color.opacity(0.28), lineWidth: 0.75) }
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

    private func invalidateSubmissionState() {
        submission.invalidateConfirmation()
        validationMessage = nil
        acknowledge = false
        copiedNotice = false
    }

    private func syncForecastFromCacheIfAvailable() {
        guard let key = desiredForecastKey, let cached = forecastCache[key] else { return }
        forecast = cached
        forecastKey = key
        forecastError = nil
        forecasting = false
    }

    private func resetForecast(clearCache: Bool) {
        forecast = nil
        forecastKey = nil
        forecastError = nil
        forecasting = false
        previewRevision += 1
        if clearCache {
            forecastCache.removeAll()
            forecastRetryToken += 1
        }
    }

    private func retryForecast() {
        guard let key = desiredForecastKey, !submission.isSubmitting else { return }
        forecastCache.removeValue(forKey: key)
        forecastKey = nil
        forecastError = nil
        forecasting = false
        forecastRetryToken += 1
    }

    private func setComposing(_ active: Bool, field: String) {
        if active {
            composingFields.insert(field)
        } else {
            composingFields.remove(field)
        }
    }

    private func installDraft(_ value: OvertimeDraft) {
        initialDraft = value
        draft = value
        composingFields.removeAll()
        draftResetToken += 1
        editedSelectFields = []
        reviewSelectFields = []
        selectedEstimateEnd = nil
    }

    private func mayDiscard() -> Bool {
        guard !model.overtimeSubmitting else { return false }
        guard !draftReadyToDiscard else { return true }
        let alert = NSAlert()
        alert.messageText = "放弃当前加班申请的所有修改？"
        alert.addButton(withTitle: "继续填写")
        alert.addButton(withTitle: "放弃草稿")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func resetContext(month: Date? = nil, target: String? = nil, processCode: String? = nil) {
        guard mayDiscard() else { return }
        submission = .init()
        receiptDate = nil
        submittedReceiptInterval = ""
        invalidateSubmissionState()
        resetForecast(clearCache: true)
        loading = true
        if let month { activeMonth = StatisticsMonth(containing: month).first }
        if let processCode { model.setSelectedOvertimeProcessCode(processCode, for: account.id) }
        preferredDay = target
        selectedCandidateDay = nil
        selectedProcessCode = ""
        schema = nil
        deptID = ""
        templates = []
        statsDays = []
        cachedPreview = nil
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
        selectedCandidateDay = candidate.day
        installDraft(OvertimeDraft(
            day: candidate.day,
            startText: OvertimeCalculator.formatDateTime(candidate.start),
            endText: OvertimeCalculator.formatDateTime(candidate.end),
            selectValues: defaults(for: candidate.day)))
        selectedEstimateEnd = candidate.isLiveOngoing ? candidate.end : nil
        invalidateSubmissionState()
        syncForecastFromCacheIfAvailable()
    }

    private func defaults(for day: String) -> [String: String] {
        let isRest = isRestDay(day) == true
        return schema?.defaultSelectValues(for: isRest ? rule.restDay : rule.workDay) ?? [:]
    }

    private func updateSelectValue(_ value: String, for label: String) {
        let oldRule = activeRule
        draft.selectValues[label] = value
        editedSelectFields.insert(label)
        reviewSelectFields.remove(label)
        updateSelectDefaults(from: oldRule)
        invalidateSubmissionState()
        syncForecastFromCacheIfAvailable()
    }

    private func updateSelectDefaults(from oldRule: OvertimeDurationRule) {
        guard let schema, activeRule != oldRule else { return }
        let isHoliday = draft.selectValues.contains { $0.key.contains("假日") && $0.value == "是" }
        let values = schema.defaultSelectValues(for: activeRule, isHoliday: isHoliday)
        let oldValues = schema.defaultSelectValues(for: oldRule, isHoliday: isHoliday)
        for field in schema.selectFields where values[field.label] != oldValues[field.label] {
            if editedSelectFields.contains(field.label) {
                if draft.selectValues[field.label] != values[field.label] {
                    reviewSelectFields.insert(field.label)
                } else {
                    reviewSelectFields.remove(field.label)
                }
            } else {
                draft.selectValues[field.label] = values[field.label]
            }
        }
    }

    private func updateStart(_ text: String) -> Bool {
        let oldRule = activeRule
        draft.startText = text
        updateSelectDefaults(from: oldRule)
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
        invalidateSubmissionState()
        syncForecastFromCacheIfAvailable()
        validationMessage = nil
    }

    private func requestConfirmation() {
        guard disabledReason == nil, let schema else { return }
        acknowledge = false
        validationMessage = nil
        let opener: PanelFocus = reasonFocused ? .reason : (focusedField ?? .submit)
        let result = submission.requestConfirmation(
            draft: draft,
            schema: schema,
            forecast: activeForecast,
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
            snapshot.history == history, snapshot.schema == schema,
            forecastMatchesCurrent, snapshot.forecast == activeForecast,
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
            var cleaned = draft
            cleaned.reason = ""
            cleaned.extraTextValues = [:]
            installDraft(cleaned)
            resetForecast(clearCache: false)
            if let id {
                receiptDate = Date()
                submittedReceiptInterval = "\(snapshot.startText) – \(snapshot.endText)"
                submission.markSucceeded(instanceID: id)
            } else { submission = .init() }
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
        let monthGroups = monthInfo.weeks(through: today)
        let cache = model.statisticsCache(for: monthGroups)
        guard !Task.isCancelled, model.account?.id == account.id else { return }
        let persisted = model.selectedOvertimeProcessCode(for: account.id)
        cachedPreview = try? model.database.overtimePreview(accountID: account.id, month: currentMonthKey,
                                                           processCode: persisted)
        rule = cachedPreview?.rule ?? .fallback
        statsDays = cache.values.filter { $0.day.hasPrefix(currentMonthKey) }
            .map { .fromHistory($0, today: todayDay, cached: true) }
        candidatesAsOf = Date()
        if showingCache { applyInitialCandidateSelection() }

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
        let expectedDays = Set(monthGroups.flatMap { $0 }.filter { $0.hasPrefix(currentMonthKey) })
        if Set(existingForMonth.filter { !$0.cached }.map(\.day)) == expectedDays && reloadToken == 0 {
            fetchedStats = existingForMonth
        } else {
            var collected = Dictionary(uniqueKeysWithValues: statsDays.map { ($0.day, $0) })
            for group in monthGroups {
                guard !Task.isCancelled else { return }
                do {
                    let weekRows = try await cli.statisticsSnapshots(for: account, days: group, today: todayDay, cached: cache)
                    guard !Task.isCancelled, generation == reloadToken, model.account?.id == account.id else { return }
                    for row in model.storeStatistics(weekRows) { collected[row.day] = row }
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

        guard generation == reloadToken, model.account?.id == account.id else { return }
        attendanceErrors = failures
        rule = resolvedRule
        deptID = resolvedDept
        statsDays = fetchedStats

        switch templatesResult {
        case let .success(found):
            templates = found
            if let persisted, found.contains(where: { $0.processCode == persisted }) {
                selectedProcessCode = persisted
            } else if let first = found.first {
                selectedProcessCode = first.processCode
            } else {
                cachedPreview = nil
                loadError = "未发现可用的加班审批模板，请确认钉钉 OA 权限或模板名称。"
            }
        case let .failure(error):
            templates = []
            if resolvedRule.source == .default { rule = cachedPreview?.rule ?? .fallback }
            loadError = (error as? DingTalkError)?.message ?? "发现加班审批模板失败。"
        }

        try? model.database.saveOvertimePreview(accountID: account.id, rule: resolvedRule, template: selectedTemplate)
        if let selectedTemplate {
            cachedPreview = try? model.database.overtimePreview(accountID: account.id, month: currentMonthKey,
                                                               processCode: selectedTemplate.processCode)
        }
        await loadTemplateDetails(generation: generation)
        guard !Task.isCancelled, generation == reloadToken else { return }
        candidatesAsOf = Date()
        loading = false
        syncForecastFromCacheIfAvailable()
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
        if month == currentMonthKey {
            cachedPreview = result.warning == nil ? nil : try? model.database.overtimePreview(
                accountID: account.id, month: month, processCode: selectedProcessCode)
        }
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
        if !submitted {
            invalidateSubmissionState()
            syncForecastFromCacheIfAvailable()
        }
        if verify {
            validationMessage = pending.isEmpty
                ? "历史已更新，请核对时段"
                : "钉钉尚无可确认的结果，该时段继续保护，请稍后再查。"
        }
    }

    private func applyInitialCandidateSelection() {
        // Refresh schema defaults and corrected times even when the preview picked the same day.
        selectedCandidateDay = nil
        validationMessage = nil
        let list = candidates
        if let preferredDay {
            if let match = list.first(where: { $0.day == preferredDay }) { selectCandidate(match); return }
            let row = statsDays.first { $0.day == preferredDay }
            let start = row?.observedOvertimeStart.flatMap { start in
                row?.end.map { $0 > start ? OvertimeCalculator.formatDateTime(start) : preferredDay + " " }
            } ?? preferredDay + " "
            let end = row?.end.map(OvertimeCalculator.formatDateTime) ?? ""
            installDraft(OvertimeDraft(day: preferredDay, startText: start, endText: end,
                                       selectValues: defaults(for: preferredDay)))
            if let breakdown = currentBreakdown, !breakdown.meetsThreshold {
                validationMessage = "打卡估算未达到起算门槛 \(activeRule.startTime) 分钟，可核对并调整时间。"
            } else if currentBreakdown?.roundedHours == 0 {
                validationMessage = "扣除或取整后可申请时长为零，可核对并调整时间。"
            } else {
                validationMessage = preferredDay + " 打卡不完整、时间异常或缺少核算依据，请核对后手动填写。"
            }
        } else if let pick = list.first(where: { !$0.isAlreadyApplied && !$0.isLiveOngoing }) {
            selectCandidate(pick)
        } else {
            installDraft(OvertimeDraft(day: "", startText: "", endText: "", selectValues: defaults(for: "")))
        }
    }

    private func runForecastDebounced() async {
        guard !isComposingTime, let key = desiredForecastKey, let template = selectedTemplate, let schema else {
            forecasting = false
            return
        }
        if forecastKey == key && (forecast != nil || forecastError != nil) { return }
        if let cached = forecastCache[key] {
            forecast = cached
            forecastKey = key
            forecastError = nil
            forecasting = false
            return
        }
        previewRevision += 1
        let reqID = previewRevision
        do {
            try await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, reqID == previewRevision, desiredForecastKey == key, !isComposingTime else { return }
            forecasting = true
            defer {
                if reqID == previewRevision {
                    forecasting = false
                }
            }
            let result = try await model.overtimeService.forecastProcess(
                for: account, processCode: template.processCode,
                deptID: deptID, draft: draft, schema: schema)
            guard !Task.isCancelled, reqID == previewRevision, desiredForecastKey == key else { return }
            if result.success {
                forecastCache[key] = result
            }
            forecast = result
            forecastKey = key
            forecastError = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, reqID == previewRevision, desiredForecastKey == key else { return }
            forecast = nil
            forecastKey = key
            forecastError = (error as? DingTalkError)?.message ?? "审批流预演失败"
        }
    }
}

private struct GlassSelectControl: View {
    let label: String
    @Binding var selection: String
    let placeholder: String
    let options: [(value: String, title: String)]
    var allowEmpty: Bool = true
    var width: CGFloat? = 204

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        let palette = SkinPalette(skin: .standard, colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let selectedOption = options.first { $0.value == selection }
        let displayText = selectedOption?.title ?? placeholder
        let hasValue = selectedOption != nil

        Menu {
            Picker(label, selection: $selection) {
                if allowEmpty {
                    Text(placeholder).tag("")
                }
                ForEach(options, id: \.value) { opt in
                    Text(opt.title).tag(opt.value)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Text(displayText)
                    .font(.system(size: 12.5, weight: hasValue ? .medium : .regular))
                    .foregroundStyle(hasValue ? .primary : .secondary)
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: 30)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .background {
                shape.fill(hovered ? palette.buttonSecondaryFill(hovered: true) : palette.pillFill)
            }
            .overlay {
                shape.strokeBorder(hovered ? palette.buttonSecondaryBorder : palette.pillBorder, lineWidth: 0.75)
            }
            .contentShape(shape)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
        .accessibilityValue(displayText)
    }
}

private final class IMEAwareTextView: NSTextView {
    var onMarkedTextChange: ((Bool) -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onMarkedTextChange?(hasMarkedText())
    }

    override func unmarkText() {
        super.unmarkText()
        onMarkedTextChange?(hasMarkedText())
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        onMarkedTextChange?(hasMarkedText())
    }
}

private struct GlassTextEditor: View {
    let placeholder: String
    @Binding var text: String
    var accessibilityLabel: String
    var resetToken: Int = 0
    var focusRequestToken: Int = 0
    var isComposing: Bool = false
    var onComposingChange: ((Bool) -> Void)? = nil
    var onFocusChange: ((Bool) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var isFocused = false
    @State private var hovered = false

    var body: some View {
        let palette = SkinPalette(skin: .standard, colorScheme: colorScheme)
        let editorShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        ZStack(alignment: .topLeading) {
            if text.isEmpty && !isComposing {
                Text(placeholder)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary.opacity(0.65))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            AppKitTextEditor(
                text: $text,
                accessibilityLabel: accessibilityLabel,
                resetToken: resetToken,
                focusRequestToken: focusRequestToken,
                onComposingChange: onComposingChange,
                onFocusChange: { focused in
                    isFocused = focused
                    onFocusChange?(focused)
                }
            )
            .frame(height: 88)
        }
        .background { editorShape.fill(palette.pillFill) }
        .overlay {
            editorShape.strokeBorder(
                isFocused
                    ? palette.brandPrimary.opacity(0.85)
                    : (hovered ? palette.buttonSecondaryBorder : palette.pillBorder),
                lineWidth: isFocused ? 1.25 : 0.75
            )
        }
        .contentShape(editorShape)
        .onHover { hovered = $0 }
    }
}

private struct AppKitTextEditor: NSViewRepresentable {
    @Binding var text: String
    let accessibilityLabel: String
    let resetToken: Int
    let focusRequestToken: Int
    let onComposingChange: ((Bool) -> Void)?
    let onFocusChange: ((Bool) -> Void)?
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textView = IMEAwareTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 4
        textView.isEditable = isEnabled
        textView.isSelectable = true
        textView.setAccessibilityLabel(accessibilityLabel)
        textView.string = text
        textView.onMarkedTextChange = { [weak coordinator = context.coordinator, weak textView] _ in
            guard let textView else { return }
            coordinator?.syncIfUnmarked(textView)
        }

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? IMEAwareTextView else { return }

        if textView.isEditable != isEnabled {
            textView.isEditable = isEnabled
        }
        if textView.accessibilityLabel() != accessibilityLabel {
            textView.setAccessibilityLabel(accessibilityLabel)
        }
        if focusRequestToken != context.coordinator.lastFocusRequestToken {
            context.coordinator.lastFocusRequestToken = focusRequestToken
            if let window = textView.window {
                window.makeFirstResponder(textView)
            }
        }
        if resetToken != context.coordinator.lastResetToken {
            context.coordinator.lastResetToken = resetToken
            context.coordinator.isResetting = true
            defer { context.coordinator.isResetting = false }
            if textView.hasMarkedText() {
                textView.unmarkText()
            }
            if textView.string != text {
                textView.string = text
            }
            textView.undoManager?.removeAllActions()
            context.coordinator.lastCommittedText = text
            context.coordinator.lastComposing = false
            return
        }
        if !context.coordinator.isUpdatingFromAppKit,
           !textView.hasMarkedText(),
           text != context.coordinator.lastCommittedText {
            if textView.string != text {
                let maxLength = (text as NSString).length
                let clampedRanges = textView.selectedRanges.compactMap { value -> NSValue? in
                    let range = value.rangeValue
                    let location = min(range.location, maxLength)
                    let length = min(range.length, maxLength - location)
                    return NSValue(range: NSRange(location: location, length: length))
                }
                textView.string = text
                if !clampedRanges.isEmpty {
                    textView.selectedRanges = clampedRanges
                }
            }
            context.coordinator.lastCommittedText = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AppKitTextEditor
        var lastCommittedText: String
        var lastResetToken: Int
        var lastFocusRequestToken: Int
        var lastComposing = false
        var isUpdatingFromAppKit = false
        var isResetting = false

        init(_ parent: AppKitTextEditor) {
            self.parent = parent
            self.lastCommittedText = parent.text
            self.lastResetToken = parent.resetToken
            self.lastFocusRequestToken = parent.focusRequestToken
        }

        func reportComposing(_ active: Bool) {
            guard active != lastComposing else { return }
            lastComposing = active
            parent.onComposingChange?(active)
        }

        func syncIfUnmarked(_ textView: NSTextView, forceEndComposing: Bool = false) {
            guard !isResetting else { return }
            let composing = forceEndComposing ? false : textView.hasMarkedText()
            reportComposing(composing)
            guard !composing else { return }
            let current = textView.string
            guard current != lastCommittedText else { return }
            lastCommittedText = current
            isUpdatingFromAppKit = true
            parent.text = current
            isUpdatingFromAppKit = false
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.onFocusChange?(true)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            syncIfUnmarked(textView)
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.onFocusChange?(false)
            guard let textView = notification.object as? NSTextView else {
                reportComposing(false)
                return
            }
            syncIfUnmarked(textView, forceEndComposing: true)
        }
    }
}

private final class FocusableTextFieldContainer: NSView {
    let textField = NSTextField()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        textField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textField)
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            textField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        if textField.isEditable, let window {
            window.makeFirstResponder(textField)
        } else {
            super.mouseDown(with: event)
        }
    }
}

private struct AppKitTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let alignment: TextAlignment
    let monospaced: Bool
    let accessibilityLabel: String
    let resetToken: Int
    let onComposingChange: ((Bool) -> Void)?
    let onFocusChange: ((Bool) -> Void)?
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> FocusableTextFieldContainer {
        let container = FocusableTextFieldContainer()
        let field = container.textField
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingTail
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.alignment = alignment == .trailing ? .right : (alignment == .center ? .center : .left)
        field.font = monospaced
            ? .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
            : .systemFont(ofSize: 12.5)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .vertical)
        field.isEditable = isEnabled
        field.isSelectable = true
        field.setAccessibilityLabel(accessibilityLabel)
        field.stringValue = text
        return container
    }

    func updateNSView(_ container: FocusableTextFieldContainer, context: Context) {
        context.coordinator.parent = self
        let field = container.textField
        if field.isEditable != isEnabled {
            field.isEditable = isEnabled
        }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        if field.accessibilityLabel() != accessibilityLabel {
            field.setAccessibilityLabel(accessibilityLabel)
        }
        let targetAlignment: NSTextAlignment = alignment == .trailing ? .right : (alignment == .center ? .center : .left)
        if field.alignment != targetAlignment {
            field.alignment = targetAlignment
        }

        let editor = field.currentEditor() as? NSTextView
        let hasMarked = editor?.hasMarkedText() ?? false

        if resetToken != context.coordinator.lastResetToken {
            context.coordinator.lastResetToken = resetToken
            context.coordinator.isResetting = true
            defer { context.coordinator.isResetting = false }
            if hasMarked {
                editor?.unmarkText()
            }
            if let editor, editor.string != text {
                editor.string = text
            }
            if field.stringValue != text {
                field.stringValue = text
            }
            editor?.undoManager?.removeAllActions()
            context.coordinator.lastCommittedText = text
            context.coordinator.lastComposing = false
            return
        }
        if !context.coordinator.isUpdatingFromAppKit,
           !hasMarked,
           text != context.coordinator.lastCommittedText {
            if field.stringValue != text {
                field.stringValue = text
            }
            context.coordinator.lastCommittedText = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AppKitTextField
        var lastCommittedText: String
        var lastResetToken: Int
        var lastComposing = false
        var isUpdatingFromAppKit = false
        var isResetting = false

        init(_ parent: AppKitTextField) {
            self.parent = parent
            self.lastCommittedText = parent.text
            self.lastResetToken = parent.resetToken
        }

        func reportComposing(_ active: Bool) {
            guard active != lastComposing else { return }
            lastComposing = active
            parent.onComposingChange?(active)
        }

        private func syncIfUnmarked(_ field: NSTextField, forceEndComposing: Bool = false) {
            guard !isResetting else { return }
            let hasMarked = forceEndComposing ? false : ((field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false)
            reportComposing(hasMarked)
            guard !hasMarked else { return }
            let current = field.stringValue
            guard current != lastCommittedText else { return }
            lastCommittedText = current
            isUpdatingFromAppKit = true
            parent.text = current
            isUpdatingFromAppKit = false
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.onFocusChange?(true)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            syncIfUnmarked(field)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onFocusChange?(false)
            guard let field = notification.object as? NSTextField else {
                reportComposing(false)
                return
            }
            syncIfUnmarked(field, forceEndComposing: true)
        }
    }
}

private struct GlassTextField: View {
    let placeholder: String
    @Binding var text: String
    var alignment: TextAlignment = .trailing
    var monospaced: Bool = false
    var width: CGFloat? = 204
    var accessibilityLabel: String? = nil
    var resetToken: Int = 0
    var onComposingChange: ((Bool) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var isFocused = false
    @State private var hovered = false

    var body: some View {
        let palette = SkinPalette(skin: .standard, colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        AppKitTextField(
            placeholder: placeholder,
            text: $text,
            alignment: alignment,
            monospaced: monospaced,
            accessibilityLabel: accessibilityLabel ?? placeholder,
            resetToken: resetToken,
            onComposingChange: onComposingChange,
            onFocusChange: { isFocused = $0 }
        )
        .frame(width: width, height: 30)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background { shape.fill(palette.pillFill) }
        .overlay {
            shape.strokeBorder(
                isFocused
                    ? palette.brandPrimary.opacity(0.85)
                    : (hovered ? palette.buttonSecondaryBorder : palette.pillBorder),
                lineWidth: isFocused ? 1.25 : 0.75
            )
        }
        .contentShape(shape)
        .onHover { hovered = $0 }
    }
}
