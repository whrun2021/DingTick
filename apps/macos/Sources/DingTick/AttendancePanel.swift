import AppKit
import SwiftUI
import DingTickCore

struct AttendancePanel: View {
    var model: AppModel
    let preview: (Punch) -> Void
    let openStatistics: () -> Void
    let openOvertime: (String?) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editing = false
    @State private var manualTime = ""
    @State private var manualError = false
    @State private var showSettings = false

    private var effectiveColorScheme: ColorScheme {
        model.skin == .springFestival ? .dark : colorScheme
    }

    private var palette: SkinPalette {
        SkinPalette(skin: model.skin, colorScheme: effectiveColorScheme)
    }

    private var phase: PhaseStyle {
        PhaseStyle(timer: model.timer, colorScheme: effectiveColorScheme, skin: model.skin)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showSettings {
                settingsHeader
                panelDivider
                ScrollView(.vertical, showsIndicators: true) {
                    settings
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                }
                settingsFooter
            } else {
                header
                panelDivider
                if let snapshot = model.snapshot {
                    ScrollView(.vertical, showsIndicators: true) {
                        attendance(snapshot, timer: model.timer)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                    }
                    footer(snapshot)
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        onboardingCard
                            .padding(16)
                    }
                    disconnectedFooter
                }
            }
        }
        // AppKit can reenter layout if the menu bar window shrinks with its content.
        .frame(width: 400, height: 568)
        .foregroundStyle(.primary)
        .background { PanelSkinBackdrop(phase: phase) }
        .environment(\.appSkin, model.skin)
        .environment(\.colorScheme, effectiveColorScheme)
        .onAppear { model.refreshSystemSettings() }
        .onChange(of: model.snapshot?.day) { editing = false }
        .onChange(of: model.account?.id) { editing = false }
        .onChange(of: model.canSetManualEnd) { if !model.canSetManualEnd { editing = false } }
    }

    private var panelDivider: some View {
        Rectangle()
            .fill(palette.divider)
            .frame(height: 0.5)
    }

    private func selectSkin(_ newSkin: AppSkin) {
        if reduceMotion {
            model.setSkin(newSkin)
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                model.setSkin(newSkin)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        let iconColors = model.snapshot == nil
            ? [palette.brandPrimary, palette.brandSecondary]
            : [phase.accent, phase.secondaryAccent]
        let iconShadowColor = model.snapshot == nil ? palette.brandPrimary : phase.accent

        return HStack(spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: iconColors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    if model.snapshot == nil {
                        Image(systemName: "clock.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.prominentForeground)
                    } else {
                        MenuBarGlyph.panelIcon(for: model.timer, size: 13)
                            .foregroundStyle(palette.prominentForeground)
                    }
                }
                .frame(width: 24, height: 24)
                .shadow(color: iconShadowColor.opacity(0.28), radius: 4, x: 0, y: 1.5)

                HStack(spacing: 5) {
                    Text("叮刻")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                    Text("·")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(formattedHeaderDate)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                if model.account != nil {
                    Button {
                        openOvertime(nil)
                    } label: {
                        Label("加班", systemImage: "moon.stars.fill")
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                    .help("加班申请（自动填充 · 确认后提交）")

                    Button(action: openStatistics) {
                        Label("统计", systemImage: "chart.bar.fill")
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                    .help("考勤统计")
                }
                HeaderSkinMenu(selectedSkin: model.skin, onSelect: selectSkin)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    private var formattedHeaderDate: String {
        let parts = WorkClock.calendar.dateComponents([.month, .day, .weekday], from: model.now)
        let weekdays = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let month = parts.month ?? 1
        let day = parts.day ?? 1
        let weekday = weekdays.indices.contains(parts.weekday ?? 0) ? weekdays[parts.weekday ?? 0] : ""
        return "\(month)月\(day)日 \(weekday)"
    }

    // MARK: - Main Attendance Kanban

    private func attendance(_ snapshot: Snapshot, timer: AttendanceTimer) -> some View {
        let dial = AttendanceDialState(snapshot: snapshot, now: model.now, punchSyncFailed: model.punchIssue != nil)

        return VStack(alignment: .leading, spacing: 10) {
            heroCard(snapshot, timer: timer, dial: dial)

            if let punch = model.overlay?.dismissiblePunch {
                overlayBanner(for: punch)
            }

            syncStatus(snapshot)

            punchCardsRow(snapshot)

            detailsCard(snapshot)
        }
    }

    private func heroCard(_ snapshot: Snapshot, timer: AttendanceTimer, dial: AttendanceDialState?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 8) {
                    statusPill(timer)
                    Spacer()
                    if let dial, dial.shift != nil {
                        progressSummary(for: timer, dial: dial)
                    }
                }

                heroPrimaryValue(timer)
            }
            .accessibilityElement(children: timer.timeText == nil ? .combine : .ignore)
            .accessibilityLabel(timer.timeText == nil ? completedAccessibility(timer) : timer.accessibilityText)

            timeBasis(snapshot, timer: timer)

            if editing && model.canSetManualEnd {
                inlineManualEditor(snapshot: snapshot)
            }

            if let dial, dial.shift != nil {
                WorkdayTimelineBar(state: dial, accent: phase.accent, secondaryAccent: phase.secondaryAccent)
                    .padding(.top, 2)
            }

            if showsOvertimeQuickAction(timer) {
                HStack(spacing: 8) {
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.overtime)
                    Text("已进入加班时段，可自动填充加班申请单")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("填加班单") {
                        openOvertime(snapshot.day)
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.overtime), compact: true))
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .bentoCard(cornerRadius: 18, tint: phase.accent, isHero: true)
    }

    private func statusPill(_ timer: AttendanceTimer) -> some View {
        let dark = effectiveColorScheme == .dark
        return HStack(spacing: 5) {
            if phase.isLiveCounting {
                LivePulseDot(color: phase.accent, active: true, size: 5)
            }
            MenuBarGlyph.panelIcon(for: timer, size: 12)
                .foregroundStyle(phase.accent)
            Text(timer.title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(phase.accent)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background {
            Capsule()
                .fill(phase.accent.opacity(dark ? 0.16 : 0.10))
        }
        .overlay {
            Capsule()
                .strokeBorder(phase.accent.opacity(0.28), lineWidth: 0.6)
        }
    }

    @ViewBuilder
    private func progressSummary(for timer: AttendanceTimer, dial: AttendanceDialState) -> some View {
        switch timer {
        case .completed:
            Text("今日已完工")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.success)
        case .overtime:
            Text("加班进行中")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.overtime)
        case .endDue:
            Text("已到下班点")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(phase.accent)
        case .needsEndConfirmation:
            Text("待核对下班")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(phase.accent)
        case .beforeEnd:
            if let progress = dial.shiftProgress, progress > 0 {
                HStack(spacing: 3) {
                    Text("今日进度")
                        .foregroundStyle(.secondary)
                    Text("\(min(99, max(1, Int((progress * 100).rounded()))))%")
                        .foregroundStyle(phase.accent)
                        .monospacedDigit()
                }
                .font(.system(size: 11.5, weight: .semibold))
            } else {
                Text("已打卡 · 待开班")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        case .startDue, .flexibleStart:
            Text("待打上班卡")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(phase.accent)
        case .pastFlexibleStart:
            Text("未打上班卡")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(phase.accent)
        case .beforeStart:
            Text("尚未开始")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func heroPrimaryValue(_ timer: AttendanceTimer) -> some View {
        let dark = effectiveColorScheme == .dark
        if let value = timer.timeText {
            Text(value)
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .monospacedDigit()
                .tracking(-0.8)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        } else if case let .completed(punch, overtime) = timer {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(clockTime(punch))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .tracking(-0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)

                let badgeColor = overtime.map { $0 > 0 ? palette.overtime : phase.accent } ?? .secondary
                Text(overtime.map { "加班 +" + WorkClock.duration($0) } ?? "加班时长待确认")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background {
                        Capsule().fill(badgeColor.opacity(dark ? 0.16 : 0.10))
                    }
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(heroHeadline(for: timer))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text(heroSubtitle(for: timer))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func showsOvertimeQuickAction(_ timer: AttendanceTimer) -> Bool {
        switch timer {
        case .overtime:
            return true
        case let .completed(_, overtime):
            return (overtime ?? 0) >= 1800
        default:
            return false
        }
    }

    private func heroHeadline(for timer: AttendanceTimer) -> String {
        switch timer {
        case .rest: "无需考勤打卡"
        case .pending: "等待排班数据"
        case .needsEndConfirmation: "请确认下班时间"
        case .disconnected: "未连接钉钉"
        default: timer.title
        }
    }

    private func heroSubtitle(for timer: AttendanceTimer) -> String {
        switch timer {
        case .rest: "今日为非工作日排班"
        case .pending: "正在从钉钉获取今日班次"
        case .needsEndConfirmation: "已过参考卡点，点击下方按钮手动确认"
        case .disconnected: "连接后开始考勤同步"
        default: ""
        }
    }

    private func completedAccessibility(_ timer: AttendanceTimer) -> String {
        guard case let .completed(punch, overtime) = timer else { return timer.accessibilityText }
        let duration = overtime.map { "，加班" + AttendanceTimer.spokenDuration($0) } ?? "，加班时长待确认"
        return "下班已打卡，\(clockTime(punch))" + duration
    }

    @ViewBuilder
    private func timeBasis(_ snapshot: Snapshot, timer: AttendanceTimer) -> some View {
        if let shift = snapshot.shift, let target = snapshot.target {
            HStack(alignment: .center, spacing: 8) {
                if timer.showsEndBasis {
                    HStack(spacing: 4) {
                        Image(systemName: target.source == .reference ? "questionmark.circle" : "checkmark.seal")
                            .font(.system(size: 10, weight: .medium))
                        Text(basisLabel(target))
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.badge.checkmark")
                            .font(.system(size: 10, weight: .medium))
                        if target.source == .manual {
                            Text("上班 \(WorkClock.time(shift.start)) · 手动下班 \(clockTime(target.time))")
                                .lineLimit(1)
                        } else {
                            Text("上班 \(WorkClock.time(shift.start)) · 弹性至 \(WorkClock.time(shift.flexibleUntil))")
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if !editing && model.canSetManualEnd {
                    if target.source == .manual {
                        HStack(spacing: 6) {
                            Button("修改") { beginEditing(target) }
                                .buttonStyle(TactileActionButtonStyle(variant: .tinted(phase.accent), compact: true))
                            Button("恢复") {
                                editing = false
                                manualError = false
                                model.clearManualEnd()
                            }
                            .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                        }
                    } else if target.source == .reference {
                        Button(timer.showsEndBasis ? "确认今日卡点" : "预设下班") {
                            beginEditing(target)
                        }
                        .buttonStyle(TactileActionButtonStyle(variant: .tinted(phase.accent), compact: true))
                    }
                }
            }
        }
    }

    private func basisLabel(_ target: Target) -> String {
        let time = clockTime(target.time)
        switch target.source {
        case .dingtalk: return "下班卡点 \(time) · 来自钉钉"
        case .manual: return "下班卡点 \(time) · 今日手动确认"
        case .reference: return "暂按 \(time)"
        }
    }

    // MARK: - Overlay & Sync Banners

    private func overlayBanner(for punch: Punch) -> some View {
        let dark = effectiveColorScheme == .dark
        let isStart = punch == .start
        let tint: Color = isStart
            ? (dark ? Color(hex: 0xF87171) : Color(hex: 0xDC2626))
            : (dark ? Color(hex: 0x34D399) : Color(hex: 0x16A34A))

        return HStack(spacing: 10) {
            Image(systemName: isStart ? "bell.and.waves.left.and.right.fill" : "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            Text(isStart ? "上班打卡全屏预警提醒中" : "下班时间已到，全屏提醒中")
                .font(.callout.weight(.medium))
                .lineLimit(1)
            Spacer()
            Button(isStart ? "关闭红色预警" : "停止绿色提醒") {
                model.dismissOverlay()
            }
            .buttonStyle(TactileActionButtonStyle(variant: .tinted(tint), compact: true))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .bentoCard(cornerRadius: 14, tint: tint)
    }

    @ViewBuilder
    private func syncStatus(_ snapshot: Snapshot) -> some View {
        if model.needsReconnect {
            VStack(alignment: .leading, spacing: 10) {
                warning(DingTalkError.authentication.recoveryMessage)
                connection
            }
            .padding(12)
            .bentoCard(cornerRadius: 14, tint: .orange)
        } else {
            let pending = model.issue == nil && snapshot.schedule == .pending &&
                snapshot.scheduleCheckedAt != nil && !model.syncing
            if model.issue != nil || model.punchIssue != nil || pending {
                VStack(alignment: .leading, spacing: 8) {
                    if let error = model.issue {
                        warning((model.punchIssue == error ? "排班和打卡" : "排班") + " · " + error.recoveryMessage)
                    } else if pending {
                        warning("今日排班为空或卡点不完整，请在钉钉核对班次后刷新。")
                    }
                    if let error = model.punchIssue, error != model.issue {
                        warning("打卡记录 · " + error.recoveryMessage)
                    }
                    if model.syncHealth.retryDelay != nil {
                        Text("将自动重试").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .bentoCard(cornerRadius: 14, tint: .orange)
            }
        }
    }

    // MARK: - Punch Record Bento Cards

    private func punchCardsRow(_ snapshot: Snapshot) -> some View {
        HStack(spacing: 10) {
            punchCard("上班打卡", kind: .start, snapshot: snapshot)
            punchCard("下班打卡", kind: .end, snapshot: snapshot)
        }
    }

    private func punchCard(_ title: String, kind: Punch, snapshot: Snapshot) -> some View {
        let dark = effectiveColorScheme == .dark
        let recordedTime = snapshot.punches[kind]
        let statusText = punchStatus(kind, snapshot)
        let detailText = punchDetail(kind, snapshot)
        let isRecorded = recordedTime != nil
        let isPendingVerify = !isRecorded && snapshot.punchesCheckedAt != nil && model.punchIssue != nil

        let emerald = palette.success
        let amber = palette.warning
        let iconTint: Color = kind == .start
            ? palette.startPunchAccent
            : palette.endPunchAccent
        let cardTint: Color? = isRecorded ? emerald : (isPendingVerify ? amber : nil)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(iconTint.opacity(dark ? 0.18 : 0.12))
                    Image(systemName: kind == .start ? "sunrise.fill" : "sunset.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(iconTint)
                }
                .frame(width: 20, height: 20)

                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if isRecorded {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(emerald)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(emerald.opacity(dark ? 0.2 : 0.14)))
                } else {
                    Circle()
                        .fill(isPendingVerify ? amber : Color.secondary.opacity(0.4))
                        .frame(width: 6, height: 6)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(statusText)
                    .font(.system(size: isRecorded ? 21 : 15, weight: isRecorded ? .bold : .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isRecorded ? .primary : .secondary)
                    .lineLimit(1)
                    .frame(height: 24, alignment: .leading)

                if let detailText {
                    Text(detailText)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .bentoCard(cornerRadius: 14, tint: cardTint)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Details Bento Card

    private func detailsCard(_ snapshot: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("考勤详情")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 13)
                .padding(.top, 10)
                .padding(.bottom, 8)

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)
                .padding(.horizontal, 13)

            VStack(alignment: .leading, spacing: 7) {
                detailRow(icon: "calendar.badge.clock", title: "原班次卡点", value: shiftTimes(snapshot))
                detailRow(icon: "cup.and.saucer.fill", title: "午休时段", value: breakStatus(snapshot))
                detailRow(
                    icon: "arrow.triangle.2.circlepath",
                    title: "排班同步",
                    value: syncDetailValue(
                        snapshot.scheduleCheckedAt,
                        verified: model.syncHealth.scheduleVerified,
                        failed: model.issue != nil
                    ),
                    muted: true
                )
                detailRow(
                    icon: "checkmark.circle",
                    title: "打卡同步",
                    value: syncDetailValue(
                        snapshot.punchesCheckedAt,
                        verified: model.syncHealth.punchesVerified,
                        failed: model.punchIssue != nil
                    ),
                    muted: true
                )
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
        }
        .bentoCard(cornerRadius: 15)
    }

    private func detailRow(icon: String, title: String, value: String, muted: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 14)

            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(muted ? .tertiary : .secondary)

            Spacer(minLength: 8)

            Text(value)
                .font(.system(size: 12, weight: muted ? .regular : .medium))
                .monospacedDigit()
                .foregroundStyle(muted ? .secondary : .primary)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - Inline Manual Time Editor

    private func inlineManualEditor(snapshot: Snapshot) -> some View {
        let dark = effectiveColorScheme == .dark
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("HH:mm", text: $manualTime)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .rounded).monospacedDigit())
                    .frame(width: 74)
                    .accessibilityLabel("今日下班卡点")
                    .onSubmit(saveManualTime)
                    .onChange(of: manualTime) { manualError = false }

                Button("−5") { stepManualTime(by: -5, snapshot: snapshot) }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                Button("+5") { stepManualTime(by: 5, snapshot: snapshot) }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))

                Spacer(minLength: 4)

                Button("保存", action: saveManualTime)
                    .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: phase.accent), compact: true))
                Button("取消") {
                    editing = false
                    manualError = false
                }
                .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
            }

            if let suggested = snapshot.suggestedManualEnd {
                let sugText = WorkClock.time(suggested)
                if sugText != WorkClock.normalizeManualTime(manualTime) {
                    Button {
                        manualTime = sugText
                        manualError = false
                    } label: {
                        Label("按打卡推算 \(sugText)", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .tinted(phase.accent), compact: true))
                }
            }

            if manualError {
                warning("请输入同一天内晚于上班卡点的时间（如 18:30 或 1830）。")
            }
        }
        .padding(9)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(phase.accent.opacity(dark ? 0.11 : 0.065))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(phase.accent.opacity(dark ? 0.28 : 0.22), lineWidth: 0.75)
        }
    }

    private func beginEditing(_ target: Target) {
        manualTime = WorkClock.time(target.time)
        manualError = false
        editing = true
    }

    private func stepManualTime(by minutes: Int, snapshot: Snapshot) {
        guard let shift = snapshot.shift else { return }
        let base = WorkClock.normalizeManualTime(manualTime)
            .flatMap { WorkClock.date($0, on: snapshot.day) }
            ?? snapshot.target?.time
            ?? shift.end
        let candidate = base.addingTimeInterval(TimeInterval(minutes * 60))
        let maxDate = WorkClock.date("23:59", on: snapshot.day) ?? candidate
        let minDate = min(shift.start.addingTimeInterval(60), maxDate)
        let clamped = max(minDate, min(candidate, maxDate))
        manualTime = WorkClock.time(clamped)
        manualError = false
    }

    private func saveManualTime() {
        editing = !model.confirmEnd(manualTime)
        manualError = editing
    }

    // MARK: - Footer Dock

    @ViewBuilder
    private func footerSyncStatus(_ snapshot: Snapshot) -> some View {
        let scheduleVerified = model.syncHealth.scheduleVerified
        let punchesVerified = model.syncHealth.punchesVerified
        let scheduleTime = snapshot.scheduleCheckedAt
        let punchesTime = snapshot.punchesCheckedAt
        let schedulePending = !scheduleVerified && (scheduleTime != nil || model.issue != nil)
        let punchesPending = !punchesVerified && (punchesTime != nil || model.punchIssue != nil)
        let closeInTime: Bool = {
            guard let s = scheduleTime, let p = punchesTime else { return false }
            return abs(s.timeIntervalSince(p)) <= 10
        }()
        let tooltip = "排班 " + syncDetailValue(scheduleTime, verified: scheduleVerified, failed: model.issue != nil)
            + " · 打卡 " + syncDetailValue(punchesTime, verified: punchesVerified, failed: model.punchIssue != nil)

        Group {
            if scheduleVerified && punchesVerified,
               let s = scheduleTime, let p = punchesTime, closeInTime {
                syncSummaryRow(dot: palette.success, title: "已同步", label: WorkClock.time(max(s, p), seconds: true), pending: false)
            } else if !schedulePending && !punchesPending && scheduleTime == nil && punchesTime == nil {
                syncSummaryRow(dot: .secondary, title: "尚未同步", label: nil, pending: false)
            } else if schedulePending && punchesPending && ((scheduleTime == nil && punchesTime == nil) || closeInTime) {
                let latest: Date? = switch (scheduleTime, punchesTime) {
                case let (s?, p?): max(s, p)
                case let (s?, nil): s
                case let (nil, p?): p
                case (nil, nil): nil
                }
                syncSummaryRow(
                    dot: palette.warning,
                    title: nil,
                    label: latest.map { WorkClock.time($0, seconds: true) },
                    pending: true
                )
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    syncLine("排班", scheduleTime, verified: scheduleVerified, failed: model.issue != nil)
                    syncLine("打卡", punchesTime, verified: punchesVerified, failed: model.punchIssue != nil)
                }
            }
        }
        .help(tooltip)
    }

    private func syncSummaryRow(dot: Color, title: String?, label: String?, pending: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(dot)
                .frame(width: 5, height: 5)
            if let title { Text(title) }
            if let label { Text(label).monospacedDigit() }
            if pending { Text("待确认").foregroundStyle(palette.warning) }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func syncLine(_ title: String, _ time: Date?, verified: Bool, failed: Bool) -> some View {
        let pending = !verified && (time != nil || failed)
        let label = time.map { WorkClock.time($0, seconds: true) } ?? "尚未同步"
        return HStack(spacing: 5) {
            Circle().fill(pending ? palette.warning : verified ? palette.success : Color.secondary)
                .frame(width: 5, height: 5)
            Text(title)
            Text(label).monospacedDigit()
            if pending { Text("待确认").foregroundStyle(palette.warning) }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func footer(_ snapshot: Snapshot) -> some View {
        VStack(spacing: 0) {
            panelDivider
            HStack(spacing: 8) {
                footerSyncStatus(snapshot)
                Spacer()
                if !model.needsReconnect {
                    refreshButton(model.syncing ? "同步中" : (model.overlay == nil ? "刷新" : "立即同步"))
                        .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: phase.accent)))
                }
                settingsButton
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(palette.footerBackground)
        }
    }

    private var disconnectedFooter: some View {
        VStack(spacing: 0) {
            panelDivider
            HStack {
                Text("未连接账号")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                settingsButton
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(palette.footerBackground)
        }
    }

    private func refreshButton(_ title: String) -> some View {
        Button {
            model.refresh(recheckBreaks: true)
        } label: {
            HStack(spacing: 5) {
                RefreshGlyph(spinning: model.syncing)
                Text(title)
            }
        }
        .disabled(model.syncing || model.connecting)
    }

    private var settingsButton: some View {
        Button {
            editing = false
            manualError = false
            showSettings = true
        } label: {
            Label("设置", systemImage: "gearshape")
        }
        .buttonStyle(TactileActionButtonStyle(variant: .secondary))
    }

    // MARK: - Onboarding & Connection

    private var onboardingCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [palette.brandPrimary, palette.brandSecondary],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: "clock.badge.checkmark.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(palette.prominentForeground)
                }
                .frame(width: 44, height: 44)
                .shadow(color: palette.brandPrimary.opacity(0.28), radius: 8, x: 0, y: 3)

                VStack(alignment: .leading, spacing: 3) {
                    Text("连接钉钉考勤")
                        .font(.title3.weight(.semibold))
                    Text("连接后可查看今日考勤计时与打卡记录。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            connection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .bentoCard(cornerRadius: 18, tint: palette.brandPrimary)
    }

    @ViewBuilder
    private var connection: some View {
        if let accounts = model.accounts, !accounts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("选择要绑定的钉钉账号")
                    .font(.callout.weight(.semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(accounts) { account in
                            Button {
                                model.bind(account)
                                showSettings = false
                            } label: {
                                HStack {
                                    Image(systemName: "person.crop.circle.fill")
                                        .foregroundStyle(phase.accent)
                                    Text(account.label)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Color.primary.opacity(effectiveColorScheme == .dark ? 0.08 : 0.05))
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 130)
                Button("取消选择") { model.hideAccounts() }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
            }
        } else if model.connecting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("请在浏览器完成钉钉扫码和组织选择。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if let message = model.connectionMessage { warning(message) }
                if model.issue == .missingCLI, model.account == nil { warning(DingTalkError.missingCLI.message) }
                HStack(spacing: 8) {
                    Button(model.account == nil ? "扫码连接钉钉" : "重新连接钉钉") {
                        model.discoverAccounts(signIn: true)
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.brandPrimary)))
                    .disabled(model.syncing)

                    if model.account == nil || model.needsReconnect {
                        Button("使用已登录账号") { model.discoverAccounts(signIn: false) }
                            .buttonStyle(TactileActionButtonStyle(variant: .secondary))
                            .disabled(model.syncing)
                    }
                }
                if model.issue == .missingCLI || model.connectionMessage == DingTalkError.missingCLI.message,
                   let url = URL(string: "https://github.com/DingTalk-Real-AI/dingtalk-workspace-cli#installation") {
                    Link(destination: url) {
                        Label("安装官方钉钉 CLI", systemImage: "arrow.up.right.square")
                            .font(.caption.weight(.medium))
                    }
                }
            }
        }
    }

    // MARK: - Settings

    private var settingsHeader: some View {
        HStack {
            Button {
                showSettings = false
            } label: {
                Label("返回考勤", systemImage: "chevron.left")
            }
            .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))

            Spacer()

            Text("设置")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    private var settings: some View {
        let dark = effectiveColorScheme == .dark
        return VStack(alignment: .leading, spacing: 9) {
            SkinPickerCard(selectedSkin: model.skin, onSelect: selectSkin)

            VStack(alignment: .leading, spacing: 8) {
                Text("钉钉账号")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if let account = model.account {
                    HStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(phase.accent.opacity(dark ? 0.20 : 0.14))
                            Image(systemName: "person.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(phase.accent)
                        }
                        .frame(width: 24, height: 24)

                        Text(account.label)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                } else {
                    Text("尚未绑定钉钉账号")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                connection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .bentoCard(cornerRadius: 15)

            VStack(alignment: .leading, spacing: 8) {
                Text("通知与启动")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack {
                    Label("上班打卡提醒", systemImage: "alarm")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Picker(
                        "上班打卡提醒",
                        selection: Binding(
                            get: { model.startReminderLeadMinutes },
                            set: { model.setStartReminderLeadMinutes($0) }
                        )
                    ) {
                        ForEach(Snapshot.startReminderLeadOptions, id: \.self) { minutes in
                            Text(startReminderLeadLabel(minutes)).tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }

                Text("开机、解锁或到达该时段时，若未打上班卡将触发全屏红光提醒。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button { preview(.start) } label: {
                        Label("预览上班提醒", systemImage: "sunrise.fill")
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, fullWidth: true))

                    Button { preview(.end) } label: {
                        Label("预览下班提醒", systemImage: "sunset.fill")
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, fullWidth: true))
                }
                .disabled(model.overlay != nil)

                Text(model.overlay == nil ? "预览会自动结束，不影响实际提醒。下班预览含 3 秒倒计时。" : "当前正在提醒，结束后可预览。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)

                HStack {
                    Label("下班卡点核对通知", systemImage: "bell.badge")
                        .font(.callout.weight(.medium))
                    Spacer()
                    if model.notificationsAllowed {
                        Text("已开启")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.success)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background {
                                Capsule().fill(palette.success.opacity(0.14))
                            }
                    } else {
                        Button(model.notifications == .denied ? "打开系统设置" : "允许通知") {
                            model.requestNotifications()
                        }
                        .buttonStyle(TactileActionButtonStyle(variant: .tinted(phase.accent), compact: true))
                    }
                }

                if !model.notificationsAllowed {
                    Text("下班卡点核对通知未开启，开启后可在到点时收到系统通知。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let message = model.notificationMessage { warning(message) }

                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)

                Toggle("登录时启动", isOn: Binding(get: { model.startsAtLogin }, set: { model.setLogin($0) }))
                    .toggleStyle(.switch)
                    .font(.callout.weight(.medium))

                if model.loginStatus == .requiresApproval {
                    Button("在系统设置中批准登录项") { model.openLoginSettings() }
                        .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.warning), compact: true))
                }
                if let message = model.loginMessage { warning(message) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .bentoCard(cornerRadius: 15)
        }
    }

    private var settingsFooter: some View {
        VStack(spacing: 0) {
            panelDivider
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack {
                    Label("退出叮刻", systemImage: "power")
                    Spacer()
                    Text("⌘Q")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(palette.pillFill)
                        }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(TactileActionButtonStyle(variant: .destructive, fullWidth: true))
            .keyboardShortcut("q", modifiers: .command)
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(palette.footerBackground)
        }
    }

    // MARK: - Helpers

    private func warning(_ message: String) -> some View {
        Label {
            Text(message)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.warning)
        }
        .font(.caption)
    }

    private func punchStatus(_ kind: Punch, _ snapshot: Snapshot) -> String {
        if let time = snapshot.punches[kind] { return clockTime(time) }
        guard snapshot.punchesCheckedAt != nil else { return "待同步" }
        return model.punchIssue == nil ? "未打卡" : "待确认"
    }

    private func punchDetail(_ kind: Punch, _ snapshot: Snapshot) -> String? {
        if snapshot.schedule == .rest {
            return snapshot.punches[kind] != nil ? "非工作日打卡" : "今日休息"
        }
        guard let shift = snapshot.shift else { return "等待排班" }
        switch kind {
        case .start:
            if let actual = snapshot.punches[.start] {
                if actual < shift.start {
                    let earlyMin = Int(shift.start.timeIntervalSince(actual) / 60)
                    return earlyMin >= 1 ? "早到 \(earlyMin) 分" : "准点 · 班次 \(WorkClock.time(shift.start))"
                }
                if actual == shift.start {
                    return "准点 · 班次 \(WorkClock.time(shift.start))"
                }
                if actual <= shift.flexibleUntil {
                    let flexMin = max(1, Int(actual.timeIntervalSince(shift.start) / 60))
                    return "弹性 +\(flexMin) 分"
                }
                let lateMin = max(1, Int(actual.timeIntervalSince(shift.start) / 60))
                return "晚于班次 \(lateMin) 分"
            }
            if model.now < shift.start {
                return "计划 \(WorkClock.time(shift.start))"
            }
            if model.now <= shift.flexibleUntil {
                return "弹性至 \(WorkClock.time(shift.flexibleUntil))"
            }
            return "已过弹性 \(WorkClock.time(shift.flexibleUntil))"
        case .end:
            if let actual = snapshot.punches[.end] {
                if let target = snapshot.target, target.source != .reference {
                    if actual >= target.time {
                        let otMin = Int(actual.timeIntervalSince(target.time) / 60)
                        return otMin >= 1 ? "加班 +\(otMin) 分" : "准点 · 卡点 \(WorkClock.time(target.time))"
                    }
                    return "早于卡点 \(WorkClock.time(target.time))"
                }
                return "参考卡点 \(WorkClock.time(shift.end))"
            }
            guard let target = snapshot.target else { return nil }
            switch target.source {
            case .dingtalk: return "卡点 \(WorkClock.time(target.time))"
            case .manual: return "手动卡点 \(WorkClock.time(target.time))"
            case .reference: return "参考 \(WorkClock.time(target.time))"
            }
        }
    }

    private func syncDetailValue(_ time: Date?, verified: Bool, failed: Bool) -> String {
        let pending = !verified && (time != nil || failed)
        guard let time else { return pending ? "待确认" : "尚未同步" }
        let label = WorkClock.time(time, seconds: true)
        return pending ? "\(label) · 待确认" : label
    }

    private func breakStatus(_ snapshot: Snapshot) -> String {
        if snapshot.schedule == .rest { return "休息" }
        guard let periods = snapshot.breakPeriods else {
            return model.breakIssue == nil ? "待同步" : "读取失败"
        }
        if periods.isEmpty { return "无休息时段" }
        return periods.map { WorkClock.time($0.start) + "–" + WorkClock.time($0.end) }
            .joined(separator: "\n")
    }

    private func shiftTimes(_ snapshot: Snapshot) -> String {
        if let shift = snapshot.shift {
            return WorkClock.time(shift.start) + "–" + WorkClock.time(shift.end)
        }
        return snapshot.schedule == .rest ? "休息" : "待同步"
    }

    private func clockTime(_ date: Date) -> String {
        WorkClock.time(date, seconds: WorkClock.calendar.component(.second, from: date) != 0)
    }

    private func startReminderLeadLabel(_ minutes: Int) -> String {
        if minutes <= 0 { return "上班准点" }
        if minutes >= 60 && minutes % 60 == 0 { return "提前 \(minutes / 60) 小时" }
        return "提前 \(minutes) 分钟"
    }
}

private struct RefreshGlyph: View {
    let spinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shouldSpin = spinning && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldSpin)) { timeline in
            let elapsed = timeline.date.timeIntervalSinceReferenceDate
            let angle = shouldSpin ? (elapsed.truncatingRemainder(dividingBy: 0.9) / 0.9) * 360 : 0
            Image(systemName: "arrow.clockwise")
                .rotationEffect(.degrees(angle))
        }
    }
}
