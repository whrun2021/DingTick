import SwiftUI
import DingTickCore

struct WorkdayTimelineBar: View {
    let state: AttendanceDialState
    var accent: Color = .blue
    var secondaryAccent: Color = .cyan

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appSkin) private var skin

    var body: some View {
        if let shift = state.shift {
            let plannedEnd = state.endTarget?.time ?? shift.end
            let total = plannedEnd.timeIntervalSince(shift.start)
            if total > 0 {
                let isCompleted = state.end?.status == .recorded
                let isOvertime = !isCompleted && state.now > plannedEnd
                let progress = isCompleted
                    ? 1.0
                    : min(max(state.now.timeIntervalSince(shift.start) / total, 0), 1)

                VStack(spacing: 6) {
                    track(
                        shift: shift,
                        plannedEnd: plannedEnd,
                        total: total,
                        progress: progress,
                        isCompleted: isCompleted,
                        isOvertime: isOvertime
                    )
                    .frame(height: 14)

                    labelsRow(shift: shift, plannedEnd: plannedEnd, isOvertime: isOvertime)
                }
                .help("横向时间轴展示今日上班至下班的整体进度，琥珀色标注午休时段，竖标为当前时刻。")
                .accessibilityHidden(true)
            }
        }
    }

    private func track(
        shift: Shift,
        plannedEnd: Date,
        total: TimeInterval,
        progress: Double,
        isCompleted: Bool,
        isOvertime: Bool
    ) -> some View {
        let dark = colorScheme == .dark
        let palette = SkinPalette(skin: skin, colorScheme: colorScheme)
        let trackFill = palette.timelineTrackFill
        let trackStroke = palette.timelineTrackStroke
        let surfaceDivider = palette.timelineSurfaceDivider
        let amber = palette.timelineBreakColor
        let overtimeColor = palette.overtime
        let completedBase = palette.timelineCompletedBase
        let cursorRing = palette.timelineCursorRing

        return GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let baseWidth = isOvertime ? width * 0.82 : width

            ZStack(alignment: .leading) {
                // Track & interior clipped segments
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(trackFill)

                    if isOvertime {
                        Rectangle()
                            .fill(completedBase)
                            .frame(width: baseWidth, height: 8)

                        breakOverlays(
                            shift: shift,
                            total: total,
                            spanWidth: baseWidth,
                            isCompleted: true,
                            amber: amber,
                            dividerColor: surfaceDivider
                        )

                        Rectangle()
                            .fill(surfaceDivider)
                            .frame(width: 2, height: 8)
                            .offset(x: max(0, baseWidth - 1))

                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [overtimeColor.opacity(0.85), overtimeColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(0, width - baseWidth - 1), height: 8)
                            .offset(x: baseWidth + 1)
                    } else {
                        if progress > 0 {
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [secondaryAccent, accent],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .overlay(alignment: .top) {
                                    Rectangle()
                                        .fill(Color.white.opacity(0.24))
                                        .frame(height: 3.5)
                                }
                                .frame(width: width * progress, height: 8)
                        }

                        breakOverlays(
                            shift: shift,
                            total: total,
                            spanWidth: width,
                            isCompleted: isCompleted,
                            amber: amber,
                            dividerColor: surfaceDivider
                        )

                        if plannedEnd > shift.end {
                            let shiftEndRatio = min(max(shift.end.timeIntervalSince(shift.start) / total, 0), 1)
                            Rectangle()
                                .fill(Color.primary.opacity(dark ? 0.35 : 0.28))
                                .frame(width: 1, height: 8)
                                .offset(x: width * shiftEndRatio)
                        }
                    }
                }
                .frame(width: width, height: 8)
                .clipShape(Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(trackStroke, lineWidth: 0.5)
                }

                // Current moment cursor
                if isOvertime {
                    cursor(color: overtimeColor, ringColor: cursorRing, dark: dark)
                        .offset(x: max(0, width - 3))
                } else if !isCompleted && progress > 0 && progress < 1 {
                    let cursorX = min(max(width * progress - 1.5, 0), width - 3)
                    cursor(color: accent, ringColor: cursorRing, dark: dark)
                        .offset(x: cursorX)
                }
            }
            .frame(width: width, height: 14, alignment: .leading)
        }
    }

    @ViewBuilder
    private func breakOverlays(
        shift: Shift,
        total: TimeInterval,
        spanWidth: CGFloat,
        isCompleted: Bool,
        amber: Color,
        dividerColor: Color
    ) -> some View {
        ForEach(Array(state.breaks.enumerated()), id: \.offset) { _, period in
            let clampedStart = max(period.start, shift.start)
            let clampedEnd = min(period.end, shift.start.addingTimeInterval(total))
            if clampedEnd > clampedStart {
                let startRatio = clampedStart.timeIntervalSince(shift.start) / total
                let endRatio = clampedEnd.timeIntervalSince(shift.start) / total
                let startX = spanWidth * startRatio
                let segWidth = max(2, spanWidth * (endRatio - startRatio))
                let reached = isCompleted || state.now >= period.start

                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(dividerColor)
                        .frame(width: segWidth + 3, height: 8)
                        .offset(x: startX - 1.5)

                    Rectangle()
                        .fill(amber.opacity(reached ? 0.78 : 0.36))
                        .frame(width: segWidth, height: 8)
                        .offset(x: startX)
                }
            }
        }
    }

    private func cursor(color: Color, ringColor: Color, dark: Bool) -> some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(color)
            .frame(width: 3, height: 14)
            .overlay {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .strokeBorder(ringColor, lineWidth: 0.9)
            }
            .shadow(color: Color.black.opacity(dark ? 0.45 : 0.20), radius: 2, x: 0, y: 0.5)
    }

    private func labelsRow(shift: Shift, plannedEnd: Date, isOvertime: Bool) -> some View {
        let palette = SkinPalette(skin: skin, colorScheme: colorScheme)
        let amber = palette.timelineBreakColor
        let overtimeColor = palette.overtime
        let isReference = state.endTarget?.source == .reference

        return HStack(spacing: 6) {
            Text(WorkClock.time(shift.start))
                .layoutPriority(1)

            Spacer(minLength: 4)

            if !state.breaks.isEmpty {
                HStack(spacing: 4) {
                    Circle()
                        .fill(amber)
                        .frame(width: 4.5, height: 4.5)
                    if state.breaks.count == 1, let first = state.breaks.first {
                        Text("午休 \(WorkClock.time(first.start))–\(WorkClock.time(first.end))")
                    } else {
                        Text("含午休")
                    }
                }
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                Text((isReference ? "≈ " : "") + WorkClock.time(plannedEnd))
                if isOvertime {
                    Text("· 加班")
                        .foregroundStyle(overtimeColor)
                }
            }
            .layoutPriority(1)
        }
        .font(.system(size: 10.5, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
