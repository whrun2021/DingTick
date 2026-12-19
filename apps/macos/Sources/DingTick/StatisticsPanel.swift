import SwiftUI
import DingTickCore

struct StatisticsPanel: View {
    let model: AppModel
    let account: Account
    let today: Date
    let openOvertime: (String?, [StatisticsDay]) -> Void
    private let accent = Color.indigo
    @Environment(\.colorScheme) private var scheme
    @State private var selected: Date
    @State private var rows: [String: StatisticsDay] = [:]
    @State private var fetchedWeeks: Set<String> = []
    @State private var loadingWeeks: Set<String> = []
    @State private var progress: (done: Int, total: Int)?
    @State private var loading = true
    @State private var error: String?
    @State private var failedWeeks = 0
    @State private var revision = 0
    @State private var loadedRevision = -1
    @State private var hoveredDay: String?
    @State private var hoveredAnomaly: String?

    init(
        model: AppModel,
        account: Account,
        today: Date,
        openOvertime: @escaping (String?, [StatisticsDay]) -> Void = { _, _ in }
    ) {
        self.model = model
        self.account = account
        self.today = today
        self.openOvertime = openOvertime
        _selected = State(initialValue: today)
    }

    private var month: StatisticsMonth { StatisticsMonth(containing: selected) }
    private var todayDay: String { WorkClock.day(today) }
    private var selectedDay: String { WorkClock.day(selected) }
    private var isCurrentMonth: Bool { month.first == StatisticsMonth(containing: today).first }
    private var monthNumber: Int { WorkClock.calendar.component(.month, from: month.first) }
    private var key: String { WorkClock.day(month.first) + "-\(revision)" }
    private var days: [StatisticsDay] { month.dates.compactMap { rows[WorkClock.day($0)] } }
    private var selectedWeekDays: [String] {
        month.weeks(through: today).first { $0.contains(selectedDay) } ?? []
    }
    private var isCurrentWeek: Bool { selectedWeekDays.contains(todayDay) }
    private var week: [StatisticsDay] { selectedWeekDays.compactMap { rows[$0] } }

    private func load() async {
        let cache = model.statisticsCache
        let day = todayDay
        let forceRefresh = revision != loadedRevision
        if forceRefresh {
            fetchedWeeks.removeAll()
            loadedRevision = revision
        }
        // Seed un-fetched days from local cache without wiping already-fetched live data.
        for (cachedDay, snapshot) in cache where rows[cachedDay] == nil || forceRefresh {
            if rows[cachedDay] == nil {
                rows[cachedDay] = StatisticsDay(snapshot, today: day, cached: true)
            }
        }

        let groups = month.weeks(through: today)
        let pending = groups.filter { group in
            guard let first = group.first else { return false }
            return forceRefresh || !fetchedWeeks.contains(first)
        }
        guard !pending.isEmpty else {
            loading = false
            loadingWeeks.removeAll()
            progress = nil
            return
        }

        error = nil
        failedWeeks = 0
        loading = true
        let ordered = pending.filter { $0.contains(selectedDay) } + pending.filter { !$0.contains(selectedDay) }
        let weekKeys = Set(ordered.compactMap(\.first))
        loadingWeeks = weekKeys
        progress = (0, ordered.count)

        let cli = DingTalk()
        let concurrency = 3
        var completed = 0

        await withTaskGroup(of: (String, Result<[StatisticsDay], Error>).self) { taskGroup in
            var iterator = ordered.makeIterator()

            func enqueueNext() {
                guard let group = iterator.next(), let first = group.first else { return }
                taskGroup.addTask {
                    do {
                        let result = try await cli.statistics(for: account, days: group, today: day, cached: cache)
                        return (first, .success(result))
                    } catch {
                        return (first, .failure(error))
                    }
                }
            }

            for _ in 0..<min(concurrency, ordered.count) {
                enqueueNext()
            }

            while let (weekKey, outcome) = await taskGroup.next() {
                guard !Task.isCancelled, model.account?.id == account.id else {
                    taskGroup.cancelAll()
                    return
                }
                completed += 1
                loadingWeeks.remove(weekKey)
                progress = (completed, ordered.count)

                switch outcome {
                case .success(let result):
                    for item in result { rows[item.day] = item }
                    fetchedWeeks.insert(weekKey)
                case .failure(let err):
                    failedWeeks += 1
                    if self.error == nil {
                        self.error = (err as? DingTalkError)?.message ?? "读取失败"
                    }
                }
                enqueueNext()
            }
        }

        guard !Task.isCancelled else { return }
        loading = false
        loadingWeeks.removeAll()
        progress = nil
    }

    private func syncLiveToday(_ snapshot: Snapshot?) {
        guard let snapshot, snapshot.accountID == account.id, snapshot.day == todayDay else { return }
        let existingFlags = (rows[todayDay]?.issues ?? []).filter { $0 == "迟到" || $0 == "早退" }
        rows[todayDay] = StatisticsDay(snapshot, today: todayDay, flags: existingFlags)
    }

    private func durationText(_ seconds: Int?, numberSize: CGFloat, unitSize: CGFloat) -> Text {
        guard let segments = StatisticsFormat.durationSegments(seconds) else {
            return Text("—")
                .font(.system(size: numberSize, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        let rendered = segments.map { segment in
            let numPart = Text(segment.value)
                .font(.system(size: numberSize, weight: .semibold, design: .rounded))
                .monospacedDigit()
            let unitPart = Text("\u{2009}" + segment.unit)
                .font(.system(size: unitSize, weight: .medium))
                .foregroundStyle(.secondary)
            return Text("\(numPart)\(unitPart)")
        }
        if rendered.count == 1 {
            return rendered[0]
        }
        return Text("\(rendered[0])\(Text(" "))\(rendered[1])")
    }

    private func clockTimeText(_ date: Date?, layout: LayoutMetrics) -> Text {
        guard let parts = StatisticsFormat.clockTimeParts(date) else {
            return Text("—")
                .font(.system(size: layout.px(17.5), weight: .medium, design: .rounded))
                .monospacedDigit()
        }
        let hmText = Text(parts.hm)
            .font(.system(size: layout.px(17.5), weight: .semibold, design: .rounded))
            .monospacedDigit()
        if let seconds = parts.seconds {
            let secText = Text(seconds)
                .font(.system(size: layout.px(12), weight: .regular, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            return Text("\(hmText)\(secText)")
        }
        return hmText
    }

    private func averageCaption(_ values: [Int]) -> String {
        guard !values.isEmpty else { return "暂无完整记录" }
        let avg = values.reduce(0, +) / values.count
        return "出勤 \(values.count) 天 · 日均 \(StatisticsFormat.inlineDuration(avg))"
    }

    private func overtimeCaption(_ values: [Int]) -> String {
        guard !values.isEmpty else { return "缺少卡点依据" }
        let overtimeDays = values.filter { $0 > 0 }.count
        return overtimeDays > 0 ? "加班 \(overtimeDays) 天" : (isCurrentMonth ? "本月暂无加班" : "当月暂无加班")
    }

    private func move(_ delta: Int) {
        let first = WorkClock.calendar.date(byAdding: .month, value: delta, to: month.first)!
        let dates = StatisticsMonth(containing: first).dates
        let index = WorkClock.calendar.component(.day, from: selected) - 1
        selected = min(today, dates[min(index, dates.count - 1)])
    }

    private func dayTooltip(date: Date, item: StatisticsDay?) -> String {
        let title = StatisticsFormat.detailDateTitle(for: date, relativeTo: today)
        guard let item else { return "\(title) · 无记录" }
        if !item.issues.isEmpty {
            return "\(title) · \(item.status)"
        }
        if let work = item.work {
            var parts = ["\(title) · 工时 \(StatisticsFormat.inlineDuration(work))"]
            if let overtime = item.overtime, overtime > 0 {
                parts.append("加班 \(StatisticsFormat.inlineDuration(overtime))")
            }
            return parts.joined(separator: " · ")
        }
        return "\(title) · \(item.status)"
    }

    var body: some View {
        let weekWorks = week.compactMap(\.work)
        let monthWorks = days.compactMap(\.work)
        let monthOvertimes = days.compactMap(\.overtime)
        let bgColor = scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color(red: 0.952, green: 0.961, blue: 0.98)

        GeometryReader { proxy in
            let layout = LayoutMetrics(size: proxy.size)
            ZStack {
                bgColor.ignoresSafeArea()
                VStack(spacing: layout.px(12)) {
                    toolbar(layout: layout)
                    HStack(spacing: layout.px(12)) {
                        metric(
                            isCurrentWeek ? "本周工时" : "所选周工时",
                            weekWorks,
                            caption: averageCaption(weekWorks),
                            symbol: "clock.fill",
                            color: accent,
                            layout: layout
                        )
                        metric(
                            isCurrentMonth ? "本月工时" : "\(monthNumber)月工时",
                            monthWorks,
                            caption: averageCaption(monthWorks),
                            symbol: "calendar",
                            color: .teal,
                            layout: layout
                        )
                        metric(
                            isCurrentMonth ? "本月加班" : "\(monthNumber)月加班",
                            monthOvertimes,
                            caption: overtimeCaption(monthOvertimes),
                            symbol: "moon.stars.fill",
                            color: .orange,
                            layout: layout
                        )
                    }
                    if let error {
                        HStack(spacing: layout.px(10)) {
                            Label(
                                failedWeeks > 1
                                    ? "\(error)（\(failedWeeks) 周未完成），仅显示已获取或缓存的记录。"
                                    : "\(error)，仅显示已获取或缓存的记录。",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(.orange)
                            .font(.system(size: layout.px(12.5)))
                            .lineLimit(2)
                            Spacer()
                            Button("重试") { revision += 1 }
                                .buttonStyle(ScaledStatisticsButtonStyle(scale: layout.scale, tint: .orange))
                                .disabled(loading)
                                .fixedSize()
                        }
                        .padding(.horizontal, layout.px(14))
                        .padding(.vertical, layout.px(9))
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: layout.px(10)))
                        .overlay { RoundedRectangle(cornerRadius: layout.px(10)).stroke(Color.orange.opacity(0.22)) }
                    }
                    HStack(alignment: .top, spacing: layout.px(12)) {
                        calendarView(layout: layout)
                        VStack(spacing: layout.px(12)) {
                            detail(layout: layout)
                            anomalies(layout: layout)
                        }
                        .frame(width: layout.sidebarWidth)
                        .frame(maxHeight: .infinity)
                    }
                    .frame(maxHeight: .infinity)
                    Text("北京时间 · 周一至周日 · 工时扣除已知休息时段，无排班缓存的日期将在明细中标注。加班按确认卡点或打卡结果中的计划时间估算，缺少依据时不计入。")
                        .font(.system(size: layout.px(11.5)))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(layout.px(16))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 960, minHeight: 680)
        .task(id: key) { await load() }
        .onChange(of: model.snapshot) { _, newValue in syncLiveToday(newValue) }
    }

    private func toolbar(layout: LayoutMetrics) -> some View {
        HStack(spacing: layout.px(12)) {
            Image(systemName: "chart.bar.fill")
                .font(.system(size: layout.px(18)))
                .foregroundStyle(.white)
                .frame(width: layout.px(38), height: layout.px(38))
                .background(accent.gradient, in: RoundedRectangle(cornerRadius: layout.px(11)))
            VStack(alignment: .leading, spacing: layout.px(2)) {
                Text("考勤统计")
                    .font(.system(size: layout.px(20), weight: .bold))
                Text(account.label)
                    .font(.system(size: layout.px(12.5)))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 0, alignment: .leading)
            Spacer()
            if loading {
                HStack(spacing: layout.px(6)) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(min(1.25, 0.72 * layout.scale))
                        .frame(width: layout.px(16), height: layout.px(16))
                    if let progress, progress.total > 1 {
                        Text("同步中 \(progress.done)/\(progress.total)")
                            .font(.system(size: layout.px(12)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .fixedSize()
            }
            Button {
                openOvertime(String(WorkClock.day(month.first).prefix(7)), days)
            } label: {
                Label("加班申请", systemImage: "moon.stars.fill")
            }
            .buttonStyle(ScaledStatisticsButtonStyle(scale: layout.scale, tint: .orange))
            .fixedSize()
            Button("今天") { selected = today }
                .buttonStyle(ScaledStatisticsButtonStyle(scale: layout.scale))
                .disabled(selectedDay == todayDay)
                .fixedSize()
            Button { revision += 1 } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .buttonStyle(ScaledStatisticsButtonStyle(scale: layout.scale))
                .disabled(loading).keyboardShortcut("r")
                .fixedSize()
        }
    }

    private func metric(
        _ title: String,
        _ values: [Int],
        caption: String,
        symbol: String,
        color: Color,
        layout: LayoutMetrics
    ) -> some View {
        HStack(alignment: .center, spacing: layout.px(10)) {
            VStack(alignment: .leading, spacing: layout.px(4)) {
                Text(title)
                    .font(.system(size: layout.px(13), weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                durationText(
                    values.isEmpty ? nil : values.reduce(0, +),
                    numberSize: layout.px(24),
                    unitSize: layout.px(13)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                Text(caption)
                    .font(.system(size: layout.px(12)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .help(caption)
            }
            Spacer(minLength: layout.px(4))
            Image(systemName: symbol)
                .font(.system(size: layout.px(18)))
                .foregroundStyle(color)
                .frame(width: layout.px(38), height: layout.px(38))
                .background(color.opacity(0.12), in: Circle())
        }.statisticsCard(padding: layout.px(14), radius: layout.px(14))
    }

    private func calendarView(layout: LayoutMetrics) -> some View {
        let page = month
        let grid = page.gridDates
        let count = grid.count / 7
        let currentMonthPrefix = String(WorkClock.day(page.first).prefix(7))
        return VStack(spacing: layout.px(10)) {
            HStack(spacing: layout.px(10)) {
                Button { move(-1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(ScaledStatisticsButtonStyle(scale: layout.scale, iconOnly: true))
                    .help("上个月").keyboardShortcut("[", modifiers: .command)
                    .fixedSize()
                Text(StatisticsFormat.monthTitle(for: page.first))
                    .font(.system(size: layout.px(17), weight: .semibold))
                    .monospacedDigit()
                    .fixedSize()
                Button { move(1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(ScaledStatisticsButtonStyle(scale: layout.scale, iconOnly: true))
                    .disabled(page.first >= StatisticsMonth(containing: today).first)
                    .help("下个月").keyboardShortcut("]", modifiers: .command)
                    .fixedSize()
                Spacer()
                HStack(spacing: layout.px(10)) {
                    legend("完整", .green, layout: layout)
                    legend("在岗", accent, layout: layout)
                    legend("异常", .orange, layout: layout)
                }
                .fixedSize()
            }
            HStack(spacing: layout.px(5)) {
                ForEach(Array(Array("一二三四五六日").enumerated()), id: \.offset) { idx, name in
                    Text(String(name))
                        .font(.system(size: layout.px(13.5), weight: .medium))
                        .foregroundStyle(idx >= 5 ? Color.secondary.opacity(0.65) : Color.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            VStack(spacing: layout.px(4)) {
                ForEach(0..<count, id: \.self) { row in
                    let rowDates = Array(grid[(row * 7)..<(row * 7 + 7)])
                    let rowDays = rowDates.map(WorkClock.day)
                    let isSelectedRow = rowDays.contains(selectedDay)
                    let isRowLoading = rowDays.first.map { loadingWeeks.contains($0) } ?? false
                    HStack(spacing: layout.px(5)) {
                        ForEach(0..<7, id: \.self) { col in
                            let date = rowDates[col]
                            let inMonth = WorkClock.day(date).hasPrefix(currentMonthPrefix)
                            dayButton(
                                date,
                                inMonth: inMonth,
                                isWeekend: col >= 5,
                                isRowLoading: isRowLoading,
                                layout: layout
                            )
                        }
                    }
                    .padding(layout.px(3))
                    .background(
                        isSelectedRow ? accent.opacity(scheme == .dark ? 0.14 : 0.065) : Color.clear,
                        in: RoundedRectangle(cornerRadius: layout.px(11))
                    )
                    .frame(maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .statisticsCard(padding: layout.px(14), radius: layout.px(14))
    }

    private func legend(_ title: String, _ color: Color, layout: LayoutMetrics) -> some View {
        HStack(spacing: layout.px(5)) {
            Circle().fill(color).frame(width: layout.px(7), height: layout.px(7))
            Text(title).font(.system(size: layout.px(12))).foregroundStyle(.secondary)
        }
    }

    private func dayButton(
        _ date: Date,
        inMonth: Bool,
        isWeekend: Bool,
        isRowLoading: Bool,
        layout: LayoutMetrics
    ) -> some View {
        let day = WorkClock.day(date)
        let item = rows[day]
        let active = day == selectedDay
        let isToday = day == todayDay
        let isFuture = date > today
        let issue = item?.issues.isEmpty == false
        let inProgress = !issue && item?.work == nil && item?.status == "待补全"
        let hovered = hoveredDay == day && !isFuture

        let dotColor: Color? = {
            if issue { return active ? Color(red: 1.0, green: 0.82, blue: 0.4) : .orange }
            if item?.work != nil { return active ? Color(red: 0.55, green: 0.96, blue: 0.68) : .green }
            if inProgress { return active ? .white.opacity(0.9) : accent }
            return nil
        }()

        let subtitle: String = {
            if let work = item?.work { return StatisticsFormat.compactDuration(work) }
            if issue { return "异常" }
            if inProgress { return "在岗" }
            if item?.status == "休息" { return "休" }
            if isRowLoading && !isFuture && item == nil { return "…" }
            return " "
        }()

        let cellBackground: Color = {
            if active { return accent }
            if hovered { return accent.opacity(scheme == .dark ? 0.24 : 0.12) }
            if isFuture { return Color.secondary.opacity(0.025) }
            if !inMonth { return Color.secondary.opacity(0.03) }
            return Color.secondary.opacity(0.065)
        }()

        return Button { selected = date } label: {
            VStack(spacing: layout.px(2.5)) {
                Text(String(WorkClock.calendar.component(.day, from: date)))
                    .font(.system(size: layout.px(17), weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: layout.px(12.5), weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
                    .foregroundStyle(
                        active ? Color.white.opacity(0.92)
                        : issue ? Color.orange
                        : inProgress ? accent
                        : Color.secondary
                    )
            }
            .foregroundStyle(
                active ? Color.white
                : isToday ? accent
                : isWeekend ? Color.primary.opacity(0.68)
                : Color.primary
            )
            .padding(.horizontal, layout.px(3))
            .padding(.vertical, layout.px(4))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(cellBackground, in: RoundedRectangle(cornerRadius: layout.px(9)))
            .overlay(alignment: .topTrailing) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: layout.px(6.5), height: layout.px(6.5))
                        .padding(layout.px(5))
                }
            }
            .overlay {
                if isToday && !active {
                    RoundedRectangle(cornerRadius: layout.px(9))
                        .stroke(accent, lineWidth: max(1.5, layout.px(1.5)))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isFuture)
        .opacity(isFuture ? 0.34 : inMonth ? 1 : 0.48)
        .onHover { inside in hoveredDay = inside ? day : (hoveredDay == day ? nil : hoveredDay) }
        .help(dayTooltip(date: date, item: item))
        .accessibilityLabel(day + " " + (item?.status ?? "无记录"))
    }

    private func detail(layout: LayoutMetrics) -> some View {
        let day = selectedDay
        let row = rows[day]
        let hasIssue = row?.issues.isEmpty == false
        let statusText = row?.status ?? (loading ? "同步中" : error == nil ? "无记录" : "待确认")

        return VStack(spacing: layout.px(11)) {
            HStack(alignment: .center, spacing: layout.px(8)) {
                Text(StatisticsFormat.detailDateTitle(for: selected, relativeTo: today))
                    .font(.system(size: layout.px(15.5), weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(statusText)
                    .font(.system(size: layout.px(12), weight: .medium))
                    .foregroundStyle(
                        hasIssue ? Color.orange
                        : row?.work != nil ? Color.green
                        : row?.status == "待补全" ? accent
                        : Color.secondary
                    )
                    .padding(.horizontal, layout.px(9))
                    .padding(.vertical, layout.px(3))
                    .background(
                        (hasIssue ? Color.orange
                         : row?.work != nil ? Color.green
                         : row?.status == "待补全" ? accent
                         : Color.secondary).opacity(0.12),
                        in: Capsule()
                    )
                    .lineLimit(1)
                    .fixedSize()
            }
            HStack(alignment: .top, spacing: layout.px(12)) {
                clockTimeField("上班打卡", date: row?.start, nextDay: false, layout: layout)
                clockTimeField("下班打卡", date: row?.end, nextDay: row?.endNextDay == true, layout: layout)
            }
            Divider()
            HStack(alignment: .top, spacing: layout.px(12)) {
                durationField("工作时长", seconds: row?.work, layout: layout)
                durationField("加班时长", seconds: row?.overtime, layout: layout)
            }
            if row?.work != nil {
                HStack(spacing: layout.px(5)) {
                    if let deducted = row?.breakDeducted {
                        Image(systemName: "cup.and.saucer")
                        Text(deducted > 0 ? "已扣除休息 \(StatisticsFormat.inlineDuration(deducted))" : "当日无休息时段")
                    } else {
                        Image(systemName: "info.circle")
                        Text("未扣休息时段（无当日排班缓存）")
                    }
                }
                .font(.system(size: layout.px(12)))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let overtime = row?.overtime, overtime > 0 {
                Button {
                    openOvertime(day, days)
                } label: {
                    Label("申请当日加班", systemImage: "moon.stars.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(ScaledStatisticsButtonStyle(scale: layout.scale, tint: .orange))
            }
        }.statisticsCard(padding: layout.px(14), radius: layout.px(14))
    }

    private func clockTimeField(_ name: String, date: Date?, nextDay: Bool, layout: LayoutMetrics) -> some View {
        VStack(alignment: .leading, spacing: layout.px(4)) {
            Text(name)
                .font(.system(size: layout.px(12.5)))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: layout.px(5)) {
                clockTimeText(date, layout: layout)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                    .textSelection(.enabled)
                if nextDay && date != nil {
                    Text("次日")
                        .font(.system(size: layout.px(10.5), weight: .medium))
                        .foregroundStyle(accent)
                        .padding(.horizontal, layout.px(5.5))
                        .padding(.vertical, layout.px(2))
                        .background(accent.opacity(0.12), in: Capsule())
                        .fixedSize()
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func durationField(_ name: String, seconds: Int?, layout: LayoutMetrics) -> some View {
        VStack(alignment: .leading, spacing: layout.px(4)) {
            Text(name)
                .font(.system(size: layout.px(12.5)))
                .foregroundStyle(.secondary)
            durationText(seconds, numberSize: layout.px(17.5), unitSize: layout.px(12))
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func anomalies(layout: LayoutMetrics) -> some View {
        let flagged = days.filter { !$0.issues.isEmpty }
        return VStack(spacing: layout.px(10)) {
            HStack {
                Text("缺卡与异常")
                    .font(.system(size: layout.px(15.5), weight: .semibold))
                Spacer()
                Text("\(flagged.count) 天")
                    .font(.system(size: layout.px(13)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if flagged.isEmpty {
                Text(loading ? "同步中…" : error == nil ? "本月暂无异常记录" : "暂无可确认的异常记录")
                    .font(.system(size: layout.px(13)))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: layout.px(4)) {
                        ForEach(flagged.reversed(), id: \.day) { item in
                            let isSelected = selectedDay == item.day
                            let isHovered = hoveredAnomaly == item.day
                            Button {
                                if let date = WorkClock.date("00:00", on: item.day) { selected = date }
                            } label: {
                                HStack(spacing: layout.px(6)) {
                                    Text(StatisticsFormat.anomalyDateLabel(for: item.day))
                                        .font(.system(size: layout.px(13.5), weight: .medium))
                                        .monospacedDigit()
                                    Text(StatisticsFormat.weekdayShort(for: item.day))
                                        .font(.system(size: layout.px(12)))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(item.status)
                                        .font(.system(size: layout.px(13)))
                                        .foregroundStyle(.orange)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: layout.px(11.5)))
                                        .foregroundStyle(.secondary)
                                }.padding(layout.px(9))
                                    .background(
                                        isSelected ? accent.opacity(0.14)
                                        : isHovered ? accent.opacity(0.07)
                                        : Color.clear,
                                        in: RoundedRectangle(cornerRadius: layout.px(7))
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in hoveredAnomaly = inside ? item.day : (hoveredAnomaly == item.day ? nil : hoveredAnomaly) }
                        }
                    }
                }
            }
        }
        .frame(minHeight: layout.px(140), maxHeight: .infinity, alignment: .top)
        .statisticsCard(padding: layout.px(14), radius: layout.px(14))
    }
}

private struct ScaledStatisticsButtonStyle: ButtonStyle {
    let scale: CGFloat
    var iconOnly = false
    var tint: Color? = nil

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let baseFill: Color = if let tint {
            tint.opacity(hovered ? 0.24 : 0.14)
        } else {
            Color.primary.opacity(scheme == .dark ? (hovered ? 0.14 : 0.09) : (hovered ? 0.09 : 0.055))
        }
        let strokeColor: Color = if let tint {
            tint.opacity(0.28)
        } else {
            Color.primary.opacity(scheme == .dark ? 0.14 : 0.08)
        }
        return configuration.label
            .font(.system(size: 13 * scale, weight: .medium))
            .foregroundStyle(tint ?? Color.primary)
            .padding(.horizontal, iconOnly ? 0 : 12 * scale)
            .padding(.vertical, iconOnly ? 0 : 6 * scale)
            .frame(
                width: iconOnly ? 30 * scale : nil,
                height: iconOnly ? 28 * scale : nil
            )
            .background(baseFill, in: RoundedRectangle(cornerRadius: 8 * scale))
            .overlay {
                RoundedRectangle(cornerRadius: 8 * scale)
                    .stroke(strokeColor, lineWidth: 1)
            }
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.72 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 8 * scale))
            .onHover { hovered = $0 }
    }
}

private struct LayoutMetrics {
    static let baseWidth: CGFloat = 960
    static let baseHeight: CGFloat = 680

    let scale: CGFloat
    let sidebarWidth: CGFloat

    init(size: CGSize) {
        let width = max(size.width, Self.baseWidth)
        let height = max(size.height, Self.baseHeight)
        let s = min(max(min(width / Self.baseWidth, height / Self.baseHeight), 1.0), 2.0)
        scale = s
        let outerPad = 16 * s
        let gap = 12 * s
        let available = max(0, width - outerPad * 2 - gap)
        let minSidebar = 320 * s
        let maxSidebar = max(minSidebar, available - 580 * s)
        sidebarWidth = min(maxSidebar, max(minSidebar, available * 0.32))
    }

    func px(_ base: CGFloat) -> CGFloat { base * scale }
}

private extension View {
    func statisticsCard(padding cardPadding: CGFloat = 14, radius: CGFloat = 14) -> some View {
        padding(cardPadding)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).stroke(Color.primary.opacity(0.07)) }
    }
}
