import SwiftUI
import DingTickCore

struct StatisticsPanel: View {
    let model: AppModel
    let account: Account
    let today: Date
    let active: Bool
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }
    private var palette: SkinPalette { SkinPalette(skin: .standard, colorScheme: scheme) }
    private var brandTextColor: Color { dark ? Color(hex: 0x60A5FA) : palette.brandPrimary }
    @State private var selected: Date
    @State private var rows: [String: StatisticsDay] = [:]
    @State private var fetchedWeeks: [String: String] = [:]
    @State private var loadingWeeks: Set<String> = []
    @State private var progress: (done: Int, total: Int)?
    @State private var loading = true
    @State private var weekFailures: [String: [String: String]] = [:]
    @State private var revision = 0
    @State private var needsReload = false
    @State private var hoveredDay: String?
    @State private var hoveredAnomaly: String?

    init(
        model: AppModel,
        account: Account,
        today: Date,
        active: Bool = true
    ) {
        self.model = model
        self.account = account
        self.today = today
        self.active = active
        _selected = State(initialValue: today)
    }

    private var month: StatisticsMonth { StatisticsMonth(containing: selected, weekStartDay: model.weekStartDay) }
    private var todayDay: String { WorkClock.day(today) }
    private var selectedDay: String { WorkClock.day(selected) }
    private var isCurrentMonth: Bool { month.first == StatisticsMonth(containing: today, weekStartDay: model.weekStartDay).first }
    private var monthNumber: Int { WorkClock.calendar.component(.month, from: month.first) }
    private var monthKey: String { WorkClock.day(month.first) }
    private var key: String { "\(monthKey)-\(todayDay)-\(revision)-\(active)" }
    private var monthWeeks: [[String]] { month.weeks(through: today) }
    private var currentFailures: [String: String] { weekFailures[monthKey] ?? [:] }
    private var failedWeeks: Int { currentFailures.count }
    private var error: String? { currentFailures.sorted { $0.key < $1.key }.first?.value }

    private func isFetched(_ week: [String]) -> Bool {
        guard let first = week.first, let last = week.last, let fetchedThrough = fetchedWeeks[first] else { return false }
        return fetchedThrough >= last
    }

    private func refreshMonth() {
        for week in monthWeeks {
            if let first = week.first { fetchedWeeks.removeValue(forKey: first) }
        }
        revision += 1
    }
    private var days: [StatisticsDay] { month.dates.compactMap { rows[WorkClock.day($0)] } }
    private var selectedWeekDays: [String] {
        month.weeks(through: today).first { $0.contains(selectedDay) } ?? []
    }
    private var isCurrentWeek: Bool { selectedWeekDays.contains(todayDay) }
    private var week: [StatisticsDay] { selectedWeekDays.compactMap { rows[$0] } }

    private func load() async {
        guard active else { return }
        let cache = model.statisticsCache(for: monthWeeks)
        let day = todayDay
        let monthKey = self.monthKey
        for (cachedDay, snapshot) in cache where rows[cachedDay] == nil {
            rows[cachedDay] = .fromHistory(snapshot, today: day, cached: true)
        }

        let pending = monthWeeks.filter { !isFetched($0) }
        guard !pending.isEmpty else {
            loading = false
            loadingWeeks.removeAll()
            progress = nil
            return
        }

        loading = true
        let ordered = pending.filter { $0.contains(selectedDay) } + pending.filter { !$0.contains(selectedDay) }
        loadingWeeks = Set(ordered.compactMap(\.first))
        progress = (0, ordered.count)

        let cli = DingTalk()
        let concurrency = 3
        var completed = 0

        await withTaskGroup(of: (String, String, Result<[Snapshot], Error>).self) { taskGroup in
            var iterator = ordered.makeIterator()

            func enqueueNext() {
                guard let group = iterator.next(), let first = group.first, let last = group.last else { return }
                taskGroup.addTask {
                    do {
                        let result = try await cli.statisticsSnapshots(for: account, days: group, today: day, cached: cache)
                        return (first, last, .success(result))
                    } catch {
                        return (first, last, .failure(error))
                    }
                }
            }

            for _ in 0..<min(concurrency, ordered.count) {
                enqueueNext()
            }

            while let (weekKey, weekEnd, outcome) = await taskGroup.next() {
                guard !Task.isCancelled, model.account?.id == account.id else {
                    taskGroup.cancelAll()
                    return
                }
                completed += 1
                loadingWeeks.remove(weekKey)
                progress = (completed, ordered.count)

                switch outcome {
                case .success(let result):
                    for item in model.storeStatistics(result) { rows[item.day] = item }
                    fetchedWeeks[weekKey] = weekEnd
                    for period in Array(weekFailures.keys) { weekFailures[period]?.removeValue(forKey: weekKey) }
                case .failure(let err):
                    weekFailures[monthKey, default: [:]][weekKey] =
                        (err as? DingTalkError)?.message ?? "读取失败"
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
        guard var snapshot, snapshot.accountID == account.id, snapshot.day == todayDay else { return }
        let existing = rows[todayDay]
        let existingFlags = (existing?.issues ?? []).filter { $0 == "迟到" || $0 == "早退" }
        if existing?.cached == false {
            if snapshot.punches[.start] == nil { snapshot.punches[.start] = existing?.start }
            if snapshot.punches[.end] == nil { snapshot.punches[.end] = existing?.end }
        }
        rows[todayDay] = StatisticsDay(snapshot, today: todayDay, flags: existingFlags, plannedEnd: snapshot.statisticsPlannedEnd)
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
        return "完整打卡 \(values.count) 天 · 日均 \(StatisticsFormat.inlineDuration(avg))"
    }

    private func coverageCaption(rows: [StatisticsDay], weeks: [[String]], includeBreaks: Bool = true) -> String {
        let synced = weeks.filter(isFetched).count
        let cached = rows.filter(\.cached).count
        let noBreaks = rows.filter { $0.work != nil && $0.breakDeducted == nil }.count
        let coverage = "已同步 \(synced)/\(weeks.count) 周 · 缓存 \(cached) 天"
        return includeBreaks ? coverage + " · 未扣休息 \(noBreaks) 天" : coverage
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

        GeometryReader { proxy in
            let layout = LayoutMetrics(size: proxy.size)
            VStack(spacing: layout.px(10)) {
                toolbar(layout: layout)
                HStack(spacing: layout.px(12)) {
                    metric(
                        isCurrentWeek ? "本周工时" : "所选周工时",
                        weekWorks,
                        caption: averageCaption(weekWorks),
                        coverage: coverageCaption(rows: week, weeks: selectedWeekDays.isEmpty ? [] : [selectedWeekDays]),
                        symbol: "clock.fill",
                        color: palette.brandPrimary,
                        layout: layout
                    )
                    metric(
                        isCurrentMonth ? "本月工时" : "\(monthNumber)月工时",
                        monthWorks,
                        caption: averageCaption(monthWorks),
                        coverage: coverageCaption(rows: days, weeks: monthWeeks),
                        symbol: "calendar",
                        color: palette.teal,
                        layout: layout
                    )
                    metric(
                        isCurrentMonth ? "本月打卡加班估算" : "\(monthNumber)月打卡加班估算",
                        monthOvertimes,
                        caption: overtimeCaption(monthOvertimes),
                        coverage: coverageCaption(rows: days, weeks: monthWeeks, includeBreaks: false),
                        symbol: "moon.stars.fill",
                        color: palette.overtime,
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
                        .foregroundStyle(palette.warning)
                        .font(.system(size: layout.px(12.5)))
                        .lineLimit(2)
                        Spacer()
                        Button("重试") { revision += 1 }
                            .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.warning), compact: true, scale: layout.scale))
                            .disabled(loading)
                            .fixedSize()
                    }
                    .padding(.horizontal, layout.px(14))
                    .padding(.vertical, layout.px(9))
                    .bentoCard(cornerRadius: layout.px(12), tint: palette.warning)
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
                Text("北京时间 · \(model.weekStartDay.rangeLabel) · 工时扣除已知休息时段，无排班缓存的日期将在明细中标注。工作日加班按确认卡点或计划下班时间估算，已知休息日按完整打卡时段估算。")
                    .font(.system(size: layout.px(11.5)))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, layout.px(14))
            .padding(.top, 0)
            .padding(.bottom, layout.px(12))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 960, minHeight: 650)
        .task(id: key) { await load() }
        .onChange(of: active) { _, isActive in
            if isActive && needsReload {
                needsReload = false
                revision += 1
            }
        }
        .onChange(of: model.snapshot) { _, newValue in syncLiveToday(newValue) }
        .onChange(of: model.weekStartDay) {
            fetchedWeeks.removeAll()
            weekFailures.removeAll()
            if active {
                revision += 1
            } else {
                needsReload = true
            }
        }
        .onChange(of: model.cacheRevision) {
            fetchedWeeks.removeAll()
            weekFailures.removeAll()
            rows = rows.filter { $0.key >= todayDay }
            if active {
                revision += 1
            } else {
                needsReload = true
            }
        }
    }

    private func toolbar(layout: LayoutMetrics) -> some View {
        HStack(spacing: layout.px(10)) {
            DesktopPageIcon(
                symbol: "chart.bar.fill",
                size: layout.px(28),
                cornerRadius: layout.px(8),
                iconSize: layout.px(13.5)
            )
            Text("考勤统计")
                .font(.system(size: layout.px(17), weight: .bold, design: .rounded))
                .lineLimit(1)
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
            Button("今天") { selected = today }
                .buttonStyle(TactileActionButtonStyle(variant: .secondary, scale: layout.scale))
                .disabled(selectedDay == todayDay)
                .fixedSize()
            Button { refreshMonth() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .buttonStyle(TactileActionButtonStyle(variant: .secondary, scale: layout.scale))
                .disabled(loading).keyboardShortcut("r")
                .fixedSize()
        }
    }

    private func metric(
        _ title: String,
        _ values: [Int],
        caption: String,
        coverage: String,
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
                Text(coverage)
                    .font(.system(size: layout.px(10.5)))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: layout.px(4))
            let iconShape = RoundedRectangle(cornerRadius: layout.px(11), style: .continuous)
            Image(systemName: symbol)
                .font(.system(size: layout.px(18), weight: .semibold))
                .foregroundStyle(color)
                .frame(width: layout.px(38), height: layout.px(38))
                .background { iconShape.fill(color.opacity(dark ? 0.16 : 0.11)) }
                .overlay { iconShape.strokeBorder(color.opacity(0.24), lineWidth: 0.75) }
        }
        .padding(layout.px(14))
        .bentoCard(cornerRadius: layout.px(15), tint: color)
    }

    private func calendarView(layout: LayoutMetrics) -> some View {
        let page = month
        let grid = page.gridDates
        let count = grid.count / 7
        let currentMonthPrefix = String(WorkClock.day(page.first).prefix(7))
        return VStack(spacing: layout.px(10)) {
            HStack(spacing: layout.px(10)) {
                Button { move(-1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, scale: layout.scale, iconOnly: true))
                    .help("上个月").keyboardShortcut("[", modifiers: .command)
                    .fixedSize()
                Text(StatisticsFormat.monthTitle(for: page.first))
                    .font(.system(size: layout.px(17), weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .fixedSize()
                Button { move(1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, scale: layout.scale, iconOnly: true))
                    .disabled(page.first >= StatisticsMonth(containing: today, weekStartDay: model.weekStartDay).first)
                    .help("下个月").keyboardShortcut("]", modifiers: .command)
                    .fixedSize()
                Spacer()
                HStack(spacing: layout.px(10)) {
                    legend("完整", palette.success, layout: layout)
                    legend("在岗", palette.brandPrimary, layout: layout)
                    legend("异常", palette.warning, layout: layout)
                }
                .fixedSize()
            }
            HStack(spacing: layout.px(5)) {
                ForEach(Array(model.weekStartDay.weekdayHeaders.enumerated()), id: \.offset) { idx, name in
                    Text(name)
                        .font(.system(size: layout.px(13.5), weight: .medium))
                        .foregroundStyle(model.weekStartDay.isWeekendColumn(idx) ? Color.secondary.opacity(0.65) : Color.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            VStack(spacing: layout.px(4)) {
                ForEach(0..<count, id: \.self) { row in
                    let rowDates = Array(grid[(row * 7)..<(row * 7 + 7)])
                    let rowDays = rowDates.map(WorkClock.day)
                    let isSelectedRow = rowDays.contains(selectedDay)
                    let isRowLoading = rowDays.first.map { loadingWeeks.contains($0) } ?? false
                    let rowShape = RoundedRectangle(cornerRadius: layout.px(11), style: .continuous)
                    HStack(spacing: layout.px(5)) {
                        ForEach(0..<7, id: \.self) { col in
                            let date = rowDates[col]
                            let inMonth = WorkClock.day(date).hasPrefix(currentMonthPrefix)
                            dayButton(
                                date,
                                inMonth: inMonth,
                                isWeekend: model.weekStartDay.isWeekendColumn(col),
                                isRowLoading: isRowLoading,
                                layout: layout
                            )
                        }
                    }
                    .padding(layout.px(3))
                    .background {
                        if isSelectedRow {
                            rowShape.fill(palette.brandPrimary.opacity(dark ? 0.14 : 0.075))
                        }
                    }
                    .overlay {
                        if isSelectedRow {
                            rowShape.strokeBorder(palette.brandPrimary.opacity(dark ? 0.24 : 0.14), lineWidth: 0.5)
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
        .padding(layout.px(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .bentoCard(cornerRadius: layout.px(16))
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
            if issue { return active ? Color(hex: 0xFDE047) : palette.warning }
            if item?.work != nil { return active ? Color(hex: 0x6EE7B7) : palette.success }
            if inProgress { return active ? .white.opacity(0.92) : palette.brandPrimary }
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

        let cellShape = RoundedRectangle(cornerRadius: layout.px(10), style: .continuous)
        let nonActiveFill: Color = {
            if hovered { return palette.brandPrimary.opacity(dark ? 0.22 : 0.11) }
            if isFuture || !inMonth { return palette.pillFill.opacity(0.45) }
            return palette.pillFill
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
                        : issue ? palette.warning
                        : inProgress ? brandTextColor
                        : Color.secondary
                    )
            }
            .foregroundStyle(
                active ? Color.white
                : isToday ? brandTextColor
                : isWeekend ? Color.primary.opacity(0.68)
                : Color.primary
            )
            .padding(.horizontal, layout.px(3))
            .padding(.vertical, layout.px(4))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if active {
                    ZStack {
                        cellShape.fill(
                            LinearGradient(
                                colors: [palette.brandPrimary, palette.brandSecondary],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        cellShape.fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.18), .clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                    .shadow(color: palette.brandPrimary.opacity(dark ? 0.34 : 0.24), radius: 6, x: 0, y: 2)
                } else {
                    cellShape.fill(nonActiveFill)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: layout.px(6.5), height: layout.px(6.5))
                        .padding(layout.px(5))
                }
            }
            .overlay {
                if active {
                    cellShape.strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                } else if isToday {
                    cellShape.strokeBorder(palette.brandPrimary, lineWidth: max(1.5, layout.px(1.5)))
                } else if inMonth && !isFuture {
                    cellShape.strokeBorder(palette.pillBorder, lineWidth: 0.5)
                }
            }
            .contentShape(cellShape)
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
        let detailTint: Color? = hasIssue ? palette.warning : (row?.work != nil ? palette.success : nil)
        let statusColor: Color = hasIssue
            ? palette.warning
            : row?.work != nil ? palette.success
            : row?.status == "待补全" ? palette.brandPrimary
            : Color.secondary

        return VStack(spacing: layout.px(11)) {
            HStack(alignment: .center, spacing: layout.px(8)) {
                Text(StatisticsFormat.detailDateTitle(for: selected, relativeTo: today))
                    .font(.system(size: layout.px(15.5), weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Spacer()
                Text(statusText)
                    .font(.system(size: layout.px(12), weight: .semibold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, layout.px(9))
                    .padding(.vertical, layout.px(3))
                    .background { Capsule().fill(statusColor.opacity(dark ? 0.16 : 0.10)) }
                    .overlay { Capsule().strokeBorder(statusColor.opacity(0.28), lineWidth: 0.6) }
                    .lineLimit(1)
                    .fixedSize()
            }
            HStack(alignment: .top, spacing: layout.px(12)) {
                clockTimeField("上班打卡", symbol: "sunrise.fill", iconTint: palette.startPunchAccent, date: row?.start, nextDay: false, layout: layout)
                clockTimeField("下班打卡", symbol: "sunset.fill", iconTint: palette.endPunchAccent, date: row?.end, nextDay: row?.endNextDay == true, layout: layout)
            }
            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)
            HStack(alignment: .top, spacing: layout.px(12)) {
                durationField("工作时长", seconds: row?.work, layout: layout)
                durationField("打卡加班估算", seconds: row?.overtime, layout: layout)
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
        }
        .padding(layout.px(14))
        .bentoCard(cornerRadius: layout.px(15), tint: detailTint)
    }

    private func clockTimeField(
        _ name: String,
        symbol: String,
        iconTint: Color,
        date: Date?,
        nextDay: Bool,
        layout: LayoutMetrics
    ) -> some View {
        VStack(alignment: .leading, spacing: layout.px(4)) {
            HStack(spacing: layout.px(5)) {
                ZStack {
                    RoundedRectangle(cornerRadius: layout.px(5), style: .continuous)
                        .fill(iconTint.opacity(dark ? 0.18 : 0.12))
                    Image(systemName: symbol)
                        .font(.system(size: layout.px(9.5), weight: .semibold))
                        .foregroundStyle(iconTint)
                }
                .frame(width: layout.px(18), height: layout.px(18))
                Text(name)
                    .font(.system(size: layout.px(12.5), weight: .medium))
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: layout.px(5)) {
                clockTimeText(date, layout: layout)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                    .textSelection(.enabled)
                if nextDay && date != nil {
                    Text("次日")
                        .font(.system(size: layout.px(10.5), weight: .semibold))
                        .foregroundStyle(brandTextColor)
                        .padding(.horizontal, layout.px(5.5))
                        .padding(.vertical, layout.px(2))
                        .background { Capsule().fill(palette.brandPrimary.opacity(dark ? 0.18 : 0.12)) }
                        .overlay { Capsule().strokeBorder(palette.brandPrimary.opacity(0.28), lineWidth: 0.5) }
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
                            let rowShape = RoundedRectangle(cornerRadius: layout.px(8), style: .continuous)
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
                                        .font(.system(size: layout.px(13), weight: .medium))
                                        .foregroundStyle(palette.warning)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: layout.px(11.5)))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(layout.px(9))
                                .background {
                                    rowShape.fill(
                                        isSelected ? palette.brandPrimary.opacity(dark ? 0.18 : 0.11)
                                        : isHovered ? palette.brandPrimary.opacity(dark ? 0.10 : 0.06)
                                        : Color.clear
                                    )
                                }
                                .overlay {
                                    if isSelected {
                                        rowShape.strokeBorder(palette.brandPrimary.opacity(0.28), lineWidth: 0.75)
                                    }
                                }
                                .contentShape(rowShape)
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in hoveredAnomaly = inside ? item.day : (hoveredAnomaly == item.day ? nil : hoveredAnomaly) }
                        }
                    }
                }
            }
        }
        .padding(layout.px(14))
        .frame(minHeight: layout.px(140), maxHeight: .infinity, alignment: .top)
        .bentoCard(cornerRadius: layout.px(15))
    }
}

private struct LayoutMetrics {
    static let baseWidth: CGFloat = 960
    static let baseHeight: CGFloat = 660

    let scale: CGFloat
    let sidebarWidth: CGFloat

    init(size: CGSize) {
        let width = max(size.width, Self.baseWidth)
        let height = max(size.height, Self.baseHeight)
        let s = min(max(min(width / Self.baseWidth, height / Self.baseHeight), 1.0), 2.0)
        scale = s
        let outerPad = 14 * s
        let gap = 10 * s
        let available = max(0, width - outerPad * 2 - gap)
        let minSidebar = 320 * s
        let maxSidebar = max(minSidebar, available - 580 * s)
        sidebarWidth = min(maxSidebar, max(minSidebar, available * 0.32))
    }

    func px(_ base: CGFloat) -> CGFloat { base * scale }
}
