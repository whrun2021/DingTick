import AppKit
import SwiftUI
import DingTickCore

struct ApprovalsPanel: View {
    let model: AppModel
    let account: Account
    let today: Date

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var categoryThumbNamespace

    private var dark: Bool { scheme == .dark }
    private var palette: SkinPalette { SkinPalette(skin: .standard, colorScheme: scheme) }
    private var brandTextColor: Color { dark ? Color(hex: 0x60A5FA) : palette.brandPrimary }
    private var referenceYear: String { String(WorkClock.day(today).prefix(4)) }

    @State private var category: ApprovalCategory = .submitted
    @State private var searchInput = ""
    @State private var committedQuery = ""
    @State private var statusFilter = ""
    @State private var unreadOnly = false

    @State private var items: [ApprovalSummary] = []
    @State private var currentPage = 1
    @State private var hasMore = false
    @State private var loadingList = false
    @State private var loadingMore = false
    @State private var listError: String?
    @State private var loadMoreError: String?
    @State private var listRequestID = 0
    @State private var listRefreshToken = 0

    @State private var selectedItemID: String?
    @State private var detailCache: [String: ApprovalDetail] = [:]
    @State private var loadingDetail = false
    @State private var detailError: String?
    @State private var detailRequestID = 0
    @State private var detailRefreshToken = 0

    @State private var localMonth: Date
    @State private var localRecords: [AppliedOvertimeRecord] = []
    @State private var localRecordsFailed = false

    @State private var copiedTarget: String?
    @State private var copyTask: Task<Void, Never>?
    @State private var debounceTask: Task<Void, Never>?
    @State private var loadMoreTask: Task<Void, Never>?

    init(model: AppModel, account: Account, today: Date) {
        self.model = model
        self.account = account
        self.today = today
        _localMonth = State(initialValue: StatisticsMonth(containing: today).first)
    }

    private var selectedItem: ApprovalSummary? {
        items.first { $0.id == selectedItemID }
    }

    private var activeDetail: ApprovalDetail? {
        guard let item = selectedItem else { return nil }
        return detailCache[item.instanceID]
    }

    private var hasActiveFilter: Bool {
        !committedQuery.isEmpty
            || (category.supportsStatusFilter && !statusFilter.isEmpty)
            || (category.supportsUnreadOnly && unreadOnly)
    }

    private var localMonthKey: String {
        String(WorkClock.day(localMonth).prefix(7))
    }

    private var isLocalCurrentMonth: Bool {
        StatisticsMonth(containing: localMonth).first >= StatisticsMonth(containing: today).first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar
            toolbarBar
            GeometryReader { geometry in
                let available = max(0, geometry.size.width - 12)
                let listWidth = min(400, max(320, available * 0.38))
                HStack(alignment: .top, spacing: 12) {
                    listColumn
                        .frame(width: listWidth)
                        .frame(maxHeight: .infinity)
                    detailColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 0)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(account.id)|\(category.rawValue)|\(committedQuery)|\(statusFilter)|\(unreadOnly)|\(listRefreshToken)") {
            await fetchList(page: 1, append: false)
        }
        .task(id: "\(account.id)|\(selectedItem?.instanceID ?? "")|\(detailRefreshToken)") {
            guard let item = selectedItem else {
                detailRequestID += 1
                loadingDetail = false
                detailError = nil
                return
            }
            if detailCache[item.instanceID] == nil {
                await fetchDetail(for: item.instanceID, force: false)
            } else {
                detailRequestID += 1
                detailError = nil
                loadingDetail = false
            }
        }
        .task(id: "\(account.id)|\(localMonthKey)") {
            reloadLocalRecords()
        }
        .onChange(of: searchInput) { _, next in
            debounceTask?.cancel()
            let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == committedQuery { return }
            debounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                committedQuery = trimmed
            }
        }
        .onDisappear {
            copyTask?.cancel()
            copyTask = nil
            debounceTask?.cancel()
            debounceTask = nil
            loadMoreTask?.cancel()
            loadMoreTask = nil
        }
    }

    // MARK: - Header & Toolbar

    private var headerBar: some View {
        HStack(spacing: 10) {
            DesktopPageIcon(symbol: "doc.plaintext.fill", size: 28, cornerRadius: 8, iconSize: 13.5)
            Text("我的审批")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .lineLimit(1)
            Text("只读")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background { Capsule().fill(palette.pillFill) }
                .overlay { Capsule().strokeBorder(palette.pillBorder, lineWidth: 0.6) }
            Spacer()
            if loadingList {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("加载中…").font(.caption).foregroundStyle(.secondary)
                }
            }
            Button {
                detailCache.removeAll()
                listRefreshToken += 1
                detailRefreshToken += 1
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(TactileActionButtonStyle(variant: .secondary))
            .disabled(loadingList || loadingMore)
        }
    }

    private var toolbarBar: some View {
        HStack(spacing: 10) {
            categorySegmentedControl
            searchField
            contextualFilter
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 30)
    }

    private var categorySegmentedControl: some View {
        let trackShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return HStack(spacing: 0) {
            ForEach(ApprovalCategory.allCases) { tab in
                let selected = category == tab
                Button {
                    guard !selected else { return }
                    let switchAction = {
                        loadMoreTask?.cancel()
                        loadMoreTask = nil
                        category = tab
                        items = []
                        hasMore = false
                        currentPage = 1
                        selectedItemID = nil
                        detailError = nil
                        listError = nil
                        loadMoreError = nil
                        if !tab.supportsStatusFilter { statusFilter = "" }
                        if !tab.supportsUnreadOnly { unreadOnly = false }
                    }
                    if reduceMotion {
                        switchAction()
                    } else {
                        withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)) {
                            switchAction()
                        }
                    }
                } label: {
                    Text(tab.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? brandTextColor : .secondary)
                        .padding(.horizontal, 12)
                        .frame(maxHeight: .infinity)
                        .background {
                            if selected {
                                thumbShape
                                    .fill(palette.brandPrimary.opacity(dark ? 0.24 : 0.14))
                                    .overlay {
                                        thumbShape.strokeBorder(
                                            palette.brandPrimary.opacity(dark ? 0.42 : 0.30),
                                            lineWidth: 0.75
                                        )
                                    }
                                    .matchedGeometryEffect(id: "approvalsCategoryThumb", in: categoryThumbNamespace)
                            }
                        }
                        .contentShape(thumbShape)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2.5)
        .frame(height: 30)
        .background { trackShape.fill(Color.primary.opacity(dark ? 0.05 : 0.04)) }
        .overlay { trackShape.strokeBorder(palette.divider, lineWidth: 0.75) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("审批分类")
    }

    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            TextField("搜索标题、发起人或关键词", text: $searchInput)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .onSubmit {
                    debounceTask?.cancel()
                    committedQuery = searchInput.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            if !searchInput.isEmpty {
                Button {
                    debounceTask?.cancel()
                    searchInput = ""
                    committedQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 250, height: 30)
        .background { shape.fill(palette.pillFill) }
        .overlay { shape.strokeBorder(palette.pillBorder, lineWidth: 0.75) }
    }

    @ViewBuilder
    private var contextualFilter: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if category.supportsStatusFilter {
            Menu {
                Button("全部状态") { statusFilter = "" }
                Button("审批中") { statusFilter = "RUNNING" }
                Button("已完成") { statusFilter = "COMPLETED" }
                Button("已撤销") { statusFilter = "TERMINATED" }
            } label: {
                HStack(spacing: 4) {
                    Text(statusFilterLabel)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(statusFilter.isEmpty ? .primary : brandTextColor)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background { shape.fill(palette.pillFill) }
                .overlay {
                    shape
                        .strokeBorder(statusFilter.isEmpty ? palette.pillBorder : palette.brandPrimary.opacity(0.45), lineWidth: 0.75)
                }
                .contentShape(shape)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .transition(.opacity)
        } else if category.supportsUnreadOnly {
            Button {
                unreadOnly.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: unreadOnly ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11))
                    Text("仅看未读")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(unreadOnly ? brandTextColor : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background {
                    shape
                        .fill(unreadOnly ? palette.brandPrimary.opacity(dark ? 0.20 : 0.12) : palette.pillFill)
                }
                .overlay {
                    shape
                        .strokeBorder(unreadOnly ? palette.brandPrimary.opacity(0.42) : palette.pillBorder, lineWidth: 0.75)
                }
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .transition(.opacity)
        }
    }

    private var statusFilterLabel: String {
        switch statusFilter {
        case "RUNNING": "审批中"
        case "COMPLETED": "已完成"
        case "TERMINATED": "已撤销"
        default: "全部状态"
        }
    }

    // MARK: - Left List Column

    private var listColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let listError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.warning)
                    Text(listError)
                        .font(.caption)
                        .foregroundStyle(palette.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试") {
                        listRefreshToken += 1
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.warning), compact: true))
                    .disabled(loadingList)
                }
                .padding(9)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.warning.opacity(dark ? 0.14 : 0.09))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.warning.opacity(0.28), lineWidth: 0.6)
                }

                if category == .submitted {
                    offlineLocalOvertimeFallback
                } else {
                    Spacer()
                }
            } else if loadingList && items.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取\(category.title)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text(emptyMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if hasActiveFilter {
                        Button("清除筛选") {
                            debounceTask?.cancel()
                            searchInput = ""
                            committedQuery = ""
                            statusFilter = ""
                            unreadOnly = false
                        }
                        .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in
                            summaryCard(item)
                        }
                        if let loadMoreError {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(palette.warning)
                                Text(loadMoreError)
                                    .font(.caption)
                                    .foregroundStyle(palette.warning)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button("重试") {
                                    startLoadMore()
                                }
                                .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.warning), compact: true))
                                .disabled(loadingMore || loadingList)
                            }
                            .padding(8)
                            .background {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(palette.warning.opacity(dark ? 0.14 : 0.09))
                            }
                        }
                        if hasMore {
                            Button {
                                startLoadMore()
                            } label: {
                                HStack(spacing: 6) {
                                    if loadingMore { ProgressView().controlSize(.small) }
                                    Text(loadingMore ? "加载中…" : "加载更多")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                            }
                            .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                            .disabled(loadingMore || loadingList)
                            .padding(.top, 2)
                        }
                    }
                    .padding(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bentoCard(cornerRadius: 15)
    }

    private func summaryCard(_ item: ApprovalSummary) -> some View {
        let isSelected = item.id == selectedItemID
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let statusMeta = approvalStatusMeta(status: item.status, result: item.result)

        return Button {
            selectedItemID = item.id
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    statusCapsule(statusMeta, onSelected: isSelected)
                }

                HStack(spacing: 6) {
                    if !item.originatorName.isEmpty {
                        Text(item.originatorName)
                            .lineLimit(1)
                    }
                    if let created = item.createTimeMs {
                        Text(formatTimestamp(created))
                            .monospacedDigit()
                    }
                    Spacer()
                }
                .font(.system(size: 11))
                .foregroundStyle(isSelected ? Color.white.opacity(0.84) : .secondary)

                if !item.previewLines.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(item.previewLines.prefix(2).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .foregroundStyle(isSelected ? Color.white.opacity(0.78) : .secondary)
                        }
                    }
                    .padding(.top, 1)
                }
            }
            .padding(10)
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

    private var offlineLocalOvertimeFallback: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(palette.divider).frame(height: 0.5)
            HStack(spacing: 6) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("本机保存的加班申请记录")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button { moveLocalMonth(-1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true, iconOnly: true))
                    .accessibilityLabel("上个月")
                Text(StatisticsFormat.monthTitle(for: localMonth))
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                Button { moveLocalMonth(1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true, iconOnly: true))
                    .accessibilityLabel("下个月")
                    .disabled(isLocalCurrentMonth)
            }
            Text("离线回退仅展示本机加班记录，状态以钉钉为准。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if localRecordsFailed || localRecords.isEmpty {
                Text(localRecordsFailed ? "无法读取本地加班记录" : "本月暂无本地加班申请记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(localRecords.enumerated()), id: \.offset) { index, record in
                            localOvertimeCard(record, key: "\(record.instanceID)-\(index)")
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func localOvertimeCard(_ record: AppliedOvertimeRecord, key: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let meta = localOvertimeStatusMeta(record.status)
        let isCopied = copiedTarget == "local:\(key)"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(StatisticsFormat.anomalyDateLabel(for: record.day))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                Text(StatisticsFormat.weekdayShort(for: record.day))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                statusCapsule(meta, onSelected: false)
            }
            Text("\(WorkClock.time(record.start))–\(WorkClock.time(record.end))")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if !record.instanceID.isEmpty {
                HStack(spacing: 4) {
                    Text(record.instanceID)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        copyText(record.instanceID, target: "local:\(key)")
                    } label: {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isCopied ? palette.success : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("复制实例编号")
                }
            }
        }
        .padding(8)
        .background { shape.fill(palette.pillFill) }
        .overlay { shape.strokeBorder(palette.pillBorder, lineWidth: 0.5) }
        .opacity(record.status.uppercased() == "INACTIVE" ? 0.62 : 1)
    }

    // MARK: - Right Detail Column

    private var detailColumn: some View {
        Group {
            if let item = selectedItem {
                detailContent(item: item, detail: activeDetail)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "doc.plaintext")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                    Text("选择左侧审批单查看表单详情与审批记录")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bentoCard(cornerRadius: 15)
    }

    private func detailContent(item: ApprovalSummary, detail: ApprovalDetail?) -> some View {
        let effectiveStatus = detail?.status ?? item.status
        let effectiveResult = detail?.result ?? item.result
        let statusMeta = approvalStatusMeta(status: effectiveStatus, result: effectiveResult)
        let copyValue = detail?.businessID ?? item.instanceID
        let isCopied = copiedTarget == "detail:\(item.instanceID)"
        let runningTasks = (detail?.tasks ?? []).filter { $0.status == "RUNNING" }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(detail?.title ?? item.title)
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        statusCapsule(statusMeta, onSelected: false)
                    }

                    HStack(spacing: 8) {
                        Button {
                            copyText(copyValue, target: "detail:\(item.instanceID)")
                        } label: {
                            Label(isCopied ? "已复制" : "复制单号", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))

                        if let urlString = item.url, let url = URL(string: urlString) {
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Label("在钉钉中打开", systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.brandPrimary), compact: true))
                        }

                        Button {
                            detailCache.removeValue(forKey: item.instanceID)
                            detailRefreshToken += 1
                        } label: {
                            Label("刷新详情", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                        .disabled(loadingDetail)
                    }

                    metaGrid(item: item, detail: detail)
                }

                Rectangle().fill(palette.divider).frame(height: 0.5)

                if let detailError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.warning)
                        Text("详情加载失败：\(detailError)")
                            .font(.caption)
                            .foregroundStyle(palette.warning)
                        Spacer()
                        Button("重试") {
                            detailCache.removeValue(forKey: item.instanceID)
                            detailRefreshToken += 1
                        }
                        .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.warning), compact: true))
                    }
                    .padding(10)
                    .background {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(palette.warning.opacity(dark ? 0.14 : 0.08))
                    }
                }

                if loadingDetail && detail == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在加载完整表单与审批记录…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let detail {
                    formFieldsSection(detail.formFields)
                    Rectangle().fill(palette.divider).frame(height: 0.5)
                    operationTimelineSection(detail.operationRecords, runningTasks: runningTasks)
                } else if !item.previewLines.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("摘要预览")
                            .font(.system(size: 13, weight: .semibold))
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(item.previewLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.pillFill) }
                    }
                }
            }
            .padding(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func metaGrid(item: ApprovalSummary, detail: ApprovalDetail?) -> some View {
        let originator = item.originatorName.isEmpty ? (detail?.originatorUserID ?? "—") : item.originatorName
        let createdText = (detail?.createTimeMs ?? item.createTimeMs).map(formatTimestamp)
        let finishedText = (detail?.finishTimeMs ?? item.endTimeMs).map(formatTimestamp)
        let rawPairs: [(String, String?)] = [
            ("发起人", originator),
            ("发起部门", detail?.originatorDeptName),
            ("发起时间", createdText),
            ("完成时间", finishedText),
            ("审批编号", detail?.businessID),
            ("实例编号", detail?.instanceID ?? item.instanceID),
        ]
        let pairs: [(String, String)] = rawPairs.compactMap { label, value in
            guard let value, !value.isEmpty else { return nil }
            return (label, value)
        }

        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)],
            alignment: .leading,
            spacing: 6
        ) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(pair.0)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(pair.1)
                        .font(.system(size: 11.5, design: pair.0.contains("编号") ? .monospaced : .default))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(pair.1)
                }
            }
        }
        .padding(.top, 2)
    }

    private func formFieldsSection(_ fields: [ApprovalFormField]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("表单内容")
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
            if fields.isEmpty {
                Text("暂无可展示的表单字段")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                let groups = groupedFormFields(fields)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 6) {
                            if let title = group.title {
                                Text(title)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(brandTextColor)
                            }
                            ForEach(group.fields) { field in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(field.label)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 112, alignment: .leading)
                                    Text(field.value)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(group.title == nil ? 0 : 10)
                        .background {
                            if group.title != nil {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.pillFill)
                            }
                        }
                        .overlay {
                            if group.title != nil {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(palette.pillBorder, lineWidth: 0.5)
                            }
                        }
                    }
                }
            }
        }
    }

    private func operationTimelineSection(
        _ records: [ApprovalOperationRecord],
        runningTasks: [ApprovalTaskItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("审批记录")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                if !runningTasks.isEmpty {
                    Text("当前待处理（\(runningTasks.count) 人）")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.warning)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background { Capsule().fill(palette.warning.opacity(dark ? 0.18 : 0.11)) }
                        .overlay { Capsule().strokeBorder(palette.warning.opacity(0.28), lineWidth: 0.5) }
                }
            }

            if records.isEmpty {
                Text("暂无审批操作记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                        let actionMeta = operationActionMeta(record)
                        let isLast = index == records.count - 1
                        HStack(alignment: .top, spacing: 10) {
                            VStack(spacing: 0) {
                                Circle()
                                    .fill(actionMeta.tint ?? Color.secondary.opacity(0.6))
                                    .frame(width: 8, height: 8)
                                    .padding(.top, 5)
                                if !isLast {
                                    Rectangle()
                                        .fill(palette.divider)
                                        .frame(width: 1)
                                        .frame(maxHeight: .infinity)
                                        .padding(.top, 3)
                                }
                            }
                            .frame(width: 10)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(record.showName)
                                        .font(.system(size: 12.5, weight: .semibold))
                                    statusCapsule(actionMeta, onSelected: false)
                                    Spacer()
                                    if let dateMs = record.dateMs {
                                        Text(formatTimestamp(dateMs))
                                            .font(.system(size: 11))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let remark = record.remark, !remark.isEmpty {
                                    Text(remark)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                if record.ccCount > 0 {
                                    Text("抄送 \(record.ccCount) 人")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.bottom, isLast ? 0 : 12)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Networking & Helpers

    private func startLoadMore() {
        guard !loadingMore, !loadingList else { return }
        loadMoreTask?.cancel()
        loadMoreTask = Task {
            await fetchList(page: currentPage + 1, append: true)
        }
    }

    private func fetchList(page: Int, append: Bool) async {
        listRequestID += 1
        let reqID = listRequestID
        if append {
            loadingMore = true
            loadMoreError = nil
        } else {
            loadMoreTask?.cancel()
            loadMoreTask = nil
            loadingList = true
            loadingMore = false
            items = []
            hasMore = false
            currentPage = 1
            listError = nil
            loadMoreError = nil
        }
        defer {
            if reqID == listRequestID {
                loadingList = false
                loadingMore = false
            }
        }
        let query = ApprovalListQuery(
            category: category,
            page: page,
            limit: 20,
            query: committedQuery.isEmpty ? nil : committedQuery,
            status: category.supportsStatusFilter && !statusFilter.isEmpty ? statusFilter : nil,
            unreadOnly: category.supportsUnreadOnly && unreadOnly
        )
        do {
            let result = try await model.approvalService.list(for: account, query: query)
            guard !Task.isCancelled, reqID == listRequestID else { return }
            currentPage = result.page
            hasMore = result.hasMore
            if append {
                let existingIDs = Set(items.map(\.id))
                items.append(contentsOf: result.items.filter { !existingIDs.contains($0.id) })
                loadMoreError = nil
            } else {
                items = result.items
                if let selectedItemID, items.contains(where: { $0.id == selectedItemID }) {
                    // keep current selection
                } else {
                    selectedItemID = items.first?.id
                }
                listError = nil
            }
        } catch let error as DingTalkError {
            guard !Task.isCancelled, reqID == listRequestID else { return }
            if append {
                loadMoreError = error.message
            } else {
                items = []; selectedItemID = nil; hasMore = false
                listError = error.message
            }
        } catch {
            guard !Task.isCancelled, reqID == listRequestID else { return }
            if append {
                loadMoreError = "读取审批列表失败"
            } else {
                items = []; selectedItemID = nil; hasMore = false
                listError = "读取审批列表失败"
            }
        }
    }

    private func fetchDetail(for instanceID: String, force: Bool) async {
        if !force, detailCache[instanceID] != nil { return }
        detailRequestID += 1
        let reqID = detailRequestID
        loadingDetail = true
        detailError = nil
        defer {
            if reqID == detailRequestID { loadingDetail = false }
        }
        do {
            let detail = try await model.approvalService.detail(for: account, instanceID: instanceID)
            guard !Task.isCancelled, reqID == detailRequestID else { return }
            detailCache[instanceID] = detail
            detailError = nil
        } catch let error as DingTalkError {
            guard !Task.isCancelled, reqID == detailRequestID else { return }
            detailError = error.message
        } catch {
            guard !Task.isCancelled, reqID == detailRequestID else { return }
            detailError = "读取审批详情失败"
        }
    }

    private func reloadLocalRecords() {
        do {
            localRecords = try model.database.applications(accountID: account.id, month: localMonthKey)
            localRecordsFailed = false
        } catch {
            localRecords = []
            localRecordsFailed = true
        }
    }

    private func moveLocalMonth(_ delta: Int) {
        if let next = WorkClock.calendar.date(byAdding: .month, value: delta, to: localMonth) {
            localMonth = next
        }
    }

    private func copyText(_ text: String, target: String) {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else { return }
        copyTask?.cancel()
        copiedTarget = target
        copyTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled else { return }
            if copiedTarget == target { copiedTarget = nil }
        }
    }

    private var emptyMessage: String {
        if hasActiveFilter { return "没有找到符合筛选条件的审批单" }
        return switch category {
        case .submitted: "暂无我发起的审批单"
        case .pending: "太棒了，当前没有待我审批的单据"
        case .executed: "暂无我已处理的审批单"
        case .cc: "暂无抄送我的审批单"
        }
    }

    private func formatTimestamp(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let day = WorkClock.day(date)
        let clock = WorkClock.time(date)
        if day.hasPrefix(referenceYear) {
            return "\(day.dropFirst(5)) \(clock)"
        }
        return "\(day) \(clock)"
    }

    private struct StatusMeta {
        let label: String
        let tint: Color?
        let foreground: Color
    }

    private func approvalStatusMeta(status: String, result: String?) -> StatusMeta {
        let normalizedStatus = status.uppercased()
        let normalizedResult = (result ?? "").lowercased()
        if normalizedStatus == "COMPLETED" {
            if normalizedResult == "refuse" {
                return StatusMeta(label: "已拒绝", tint: palette.danger, foreground: palette.danger)
            }
            if normalizedResult == "agree" || normalizedResult.isEmpty {
                return StatusMeta(label: "已通过", tint: palette.success, foreground: palette.success)
            }
            return StatusMeta(label: "已完成", tint: palette.success, foreground: palette.success)
        }
        return switch normalizedStatus {
        case "RUNNING": StatusMeta(label: "审批中", tint: palette.brandPrimary, foreground: brandTextColor)
        case "NEW": StatusMeta(label: "待处理", tint: palette.warning, foreground: palette.warning)
        case "TERMINATED": StatusMeta(label: "已撤销", tint: nil, foreground: .secondary)
        case "CANCELED": StatusMeta(label: "已取消", tint: nil, foreground: .secondary)
        default: StatusMeta(label: "处理中", tint: palette.brandPrimary, foreground: brandTextColor)
        }
    }

    private func localOvertimeStatusMeta(_ status: String) -> StatusMeta {
        switch status.uppercased() {
        case "PENDING", "SENDING": StatusMeta(label: "待核实", tint: palette.warning, foreground: palette.warning)
        case "SUBMITTED": StatusMeta(label: "已提交", tint: palette.brandPrimary, foreground: brandTextColor)
        case "RUNNING", "NEW": StatusMeta(label: "审批中", tint: palette.brandPrimary, foreground: brandTextColor)
        case "COMPLETED": StatusMeta(label: "已通过", tint: palette.success, foreground: palette.success)
        case "INACTIVE": StatusMeta(label: "已失效", tint: nil, foreground: .secondary)
        default: StatusMeta(label: "已申请", tint: palette.brandPrimary, foreground: brandTextColor)
        }
    }

    private func operationActionMeta(_ record: ApprovalOperationRecord) -> StatusMeta {
        let result = record.operationResult.uppercased()
        let opType = record.operationType.uppercased()
        if result == "AGREE" {
            return StatusMeta(label: "同意", tint: palette.success, foreground: palette.success)
        }
        if result == "REFUSE" {
            return StatusMeta(label: "拒绝", tint: palette.danger, foreground: palette.danger)
        }
        if opType == "START_PROCESS_INSTANCE" {
            return StatusMeta(label: "发起", tint: palette.brandPrimary, foreground: brandTextColor)
        }
        if opType == "PROCESS_CC" {
            return StatusMeta(label: record.ccCount > 0 ? "抄送" : "抄送节点", tint: nil, foreground: .secondary)
        }
        if opType == "TERMINATE_PROCESS_INSTANCE" {
            return StatusMeta(label: "撤销", tint: nil, foreground: .secondary)
        }
        return StatusMeta(label: "记录", tint: palette.brandPrimary, foreground: brandTextColor)
    }

    private func statusCapsule(_ meta: StatusMeta, onSelected: Bool) -> some View {
        Text(meta.label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(onSelected ? .white : meta.foreground)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background {
                Capsule().fill(
                    onSelected
                        ? Color.white.opacity(0.22)
                        : (meta.tint.map { $0.opacity(dark ? 0.18 : 0.11) } ?? palette.pillFill)
                )
            }
            .overlay {
                Capsule().strokeBorder(
                    onSelected
                        ? Color.white.opacity(0.28)
                        : (meta.tint.map { $0.opacity(0.28) } ?? palette.pillBorder),
                    lineWidth: 0.5
                )
            }
    }

    private func groupedFormFields(_ fields: [ApprovalFormField]) -> [(title: String?, fields: [ApprovalFormField])] {
        var groups: [(title: String?, fields: [ApprovalFormField])] = []
        for field in fields {
            if let last = groups.last, last.title == field.groupTitle {
                groups[groups.count - 1].fields.append(field)
            } else {
                groups.append((field.groupTitle, [field]))
            }
        }
        return groups
    }
}
