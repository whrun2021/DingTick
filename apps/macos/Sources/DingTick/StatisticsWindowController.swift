import AppKit
import Observation
import SwiftUI
import DingTickCore

@MainActor
final class StatisticsWindowController: NSObject, NSWindowDelegate {
    enum Page {
        case statistics, overtime, approvals, settings
    }

    @Observable
    final class Navigator {
        var requestedPage: Page?
        var requestNonce = 0

        func request(_ page: Page) {
            requestedPage = page
            requestNonce += 1
        }
    }

    private static let minContentSize = NSSize(width: 1140, height: 708)
    private static let defaultContentSize = NSSize(width: 1300, height: 808)

    private var window: NSWindow?
    private weak var model: AppModel?
    private let navigator = Navigator()
    weak var menuAnchor: NSView?

    func show(model: AppModel, preview: @escaping (Punch) -> Void, initialPage: Page? = nil) {
        self.model = model
        menuAnchor?.window?.orderOut(nil)
        if window == nil {
            let desktop = NSWindow(
                contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            desktop.title = "叮刻 · 工作台"
            desktop.titleVisibility = .hidden
            desktop.titlebarAppearsTransparent = true
            desktop.isReleasedWhenClosed = false
            desktop.delegate = self

            // Wrap NSHostingView in an NSVisualEffectView container so sizingOptions = []
            // does not cause AppKit/SwiftUI to reset NSWindow.contentMinSize to zero.
            let container = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.defaultContentSize))
            container.material = .underWindowBackground
            container.blendingMode = .behindWindow
            container.state = .followsWindowActiveState
            let hostingView = NSHostingView(
                rootView: WorkbenchView(
                    model: model,
                    preview: preview,
                    navigator: navigator,
                    initialPage: initialPage
                )
            )
            hostingView.sizingOptions = []
            hostingView.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(hostingView)
            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                hostingView.topAnchor.constraint(equalTo: container.topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            desktop.contentView = container

            desktop.contentMinSize = Self.minContentSize
            desktop.minSize = desktop.frameRect(
                forContentRect: NSRect(origin: .zero, size: Self.minContentSize)
            ).size
            desktop.center()
            desktop.setFrameAutosaveName("DingTickStatistics")
            let contentSize = desktop.contentRect(forFrameRect: desktop.frame).size
            if contentSize.width < Self.minContentSize.width || contentSize.height < Self.minContentSize.height {
                desktop.setContentSize(NSSize(
                    width: max(contentSize.width, Self.minContentSize.width),
                    height: max(contentSize.height, Self.minContentSize.height)
                ))
            }
            window = desktop
        } else if let initialPage {
            navigator.request(initialPage)
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let minFrame = sender.frameRect(
            forContentRect: NSRect(origin: .zero, size: Self.minContentSize)
        ).size
        return NSSize(
            width: max(frameSize.width, minFrame.width),
            height: max(frameSize.height, minFrame.height)
        )
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model?.overtimeSubmitting != true, model?.installingUpdate != true else { return false }
        return model?.approveOvertimeWindowClose?() ?? true
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        window = nil
        model?.approveOvertimeWindowClose = nil
        let hasOtherToolWindow = NSApp.windows.contains {
            $0 !== closing && $0.isVisible && $0.title.hasPrefix("叮刻 · ")
        }
        if !hasOtherToolWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

private struct WorkbenchView: View {
    typealias Page = StatisticsWindowController.Page

    let model: AppModel
    let preview: (Punch) -> Void
    let navigator: StatisticsWindowController.Navigator
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var page: Page
    @State private var accountCardHovered = false

    init(
        model: AppModel,
        preview: @escaping (Punch) -> Void,
        navigator: StatisticsWindowController.Navigator,
        initialPage: Page?
    ) {
        self.model = model
        self.preview = preview
        self.navigator = navigator
        let defaultPage: Page = model.account == nil ? .settings : .statistics
        let resolved: Page = switch initialPage {
        case .overtime where model.account == nil, .approvals where model.account == nil: .settings
        case let target?: target
        case nil: defaultPage
        }
        _page = State(initialValue: resolved)
    }

    private var showingStatistics: Bool { if case .statistics = page { true } else { false } }
    private var showingOvertime: Bool { if case .overtime = page { true } else { false } }
    private var showingApprovals: Bool { if case .approvals = page { true } else { false } }
    private var showingSettings: Bool { if case .settings = page { true } else { false } }

    private var palette: SkinPalette {
        SkinPalette(skin: .standard, colorScheme: colorScheme)
    }

    var body: some View {
        let today = model.todayStart

        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(palette.divider)
                .frame(width: 0.5)
                .ignoresSafeArea(.container, edges: .top)
            ZStack {
                if let account = model.account {
                    StatisticsPanel(model: model, account: account, today: today, active: showingStatistics)
                        .id(account.id)
                        .opacity(showingStatistics ? 1 : 0)
                        .allowsHitTesting(showingStatistics)
                        .disabled(!showingStatistics)
                        .accessibilityHidden(!showingStatistics)

                    if showingOvertime {
                        OvertimePanel(model: model, account: account, today: today, initialDay: nil, preloadedDays: []) {
                            page = .statistics
                        }
                        .id("\(account.id)-\(model.overtimeCacheRevision)")
                    }

                    if showingApprovals {
                        ApprovalsPanel(model: model, account: account, today: today)
                            .id(account.id)
                    }
                } else if showingStatistics {
                    ContentUnavailableView {
                        Label("尚未连接钉钉账号", systemImage: "person.crop.circle")
                    } description: {
                        Text("前往设置连接钉钉账号后，即可查看考勤统计与发起加班申请。")
                    } actions: {
                        Button("前往设置") { navigate(to: .settings) }
                            .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.brandPrimary)))
                    }
                }

                SettingsPanel(model: model, preview: preview, active: showingSettings)
                    .opacity(showingSettings ? 1 : 0)
                    .allowsHitTesting(showingSettings)
                    .disabled(!showingSettings)
                    .accessibilityHidden(!showingSettings)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .background { DesktopGlassBackdrop().ignoresSafeArea() }
        .environment(\.appSkin, .standard)
        .onChange(of: model.account?.id) {
            if showingOvertime || showingApprovals { page = model.account == nil ? .settings : .statistics }
        }
        .onChange(of: navigator.requestNonce) {
            guard let target = navigator.requestedPage else { return }
            let resolved: Page = ((target == .overtime || target == .approvals) && model.account == nil) ? .settings : target
            navigate(to: resolved)
        }
    }

    private func navigate(to destination: Page) {
        guard destination != page else { return }
        if showingOvertime && model.approveOvertimeWindowClose?() != true { return }
        page = destination
    }

    private var sidebar: some View {
        let dark = colorScheme == .dark
        let sidebarFill = reduceTransparency
            ? palette.panelSolidBackground
            : (dark ? Color.white.opacity(0.032) : Color.white.opacity(0.32))

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                DesktopPageIcon(symbol: "clock.fill", size: 26, cornerRadius: 7.5, iconSize: 12)
                Text("叮刻")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 8)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if let account = model.account, !account.label.isEmpty {
                let identityShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                Button {
                    navigate(to: .settings)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        if !account.organization.isEmpty {
                            Text(account.organization)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            if !account.name.isEmpty && account.name != account.organization {
                                Text(account.name)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        } else {
                            Text(account.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        identityShape.fill(accountCardHovered ? palette.buttonSecondaryFill(hovered: true) : palette.pillFill)
                    }
                    .overlay {
                        identityShape.strokeBorder(palette.pillBorder, lineWidth: 0.5)
                    }
                    .contentShape(identityShape)
                }
                .buttonStyle(.plain)
                .onHover { accountCardHovered = $0 }
                .help("\(account.label)（点击前往账号与组织设置）")
                .accessibilityLabel("当前账号，\(account.label)，点击前往设置")
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)
                .padding(.vertical, 6)

            SidebarNavButton(title: "考勤统计", symbol: "calendar", selected: showingStatistics) {
                navigate(to: .statistics)
            }
            SidebarNavButton(title: "加班申请", symbol: "clock", selected: showingOvertime) {
                navigate(to: .overtime)
            }
            .disabled(model.account == nil)
            SidebarNavButton(title: "我的审批", symbol: "doc.plaintext", selected: showingApprovals) {
                navigate(to: .approvals)
            }
            .disabled(model.account == nil)
            Spacer()
            SidebarNavButton(title: "设置", symbol: "gearshape", selected: showingSettings) {
                navigate(to: .settings)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 12)
        .frame(width: 176)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background {
            sidebarFill.ignoresSafeArea(.container, edges: .top)
        }
        .disabled(model.overtimeSubmitting || model.installingUpdate)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("工作台导航")
    }
}

private struct SettingsPanel: View {
    let model: AppModel
    let preview: (Punch) -> Void
    let active: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var weekStartThumbNamespace
    @State private var cacheSummary: RecordsDatabase.CacheSummary?
    @State private var cacheFeedback: (message: String, isError: Bool)?
    @State private var confirmClearStatistics = false
    @State private var confirmClearOvertime = false
    @State private var didAutoLoadAccounts = false

    private var palette: SkinPalette {
        SkinPalette(skin: .standard, colorScheme: colorScheme)
    }

    private var brandTextColor: Color {
        colorScheme == .dark ? Color(hex: 0x60A5FA) : palette.brandPrimary
    }

    private var dark: Bool { colorScheme == .dark }

    private var busy: Bool {
        model.overtimeSubmitting || model.installingUpdate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                DesktopPageIcon(symbol: "gearshape.fill", size: 28, cornerRadius: 8, iconSize: 13.5)
                Text("设置")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    autostartHeroCard
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 14) {
                            accountSection
                            attendanceSection
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        VStack(alignment: .leading, spacing: 14) {
                            appearanceSection
                            cacheSection
                            SoftwareUpdateCard(model: model)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            quitSection
        }
        .padding(.top, 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if active { onBecameActive() }
        }
        .onChange(of: active) { _, isActive in
            if isActive { onBecameActive() }
        }
        .onChange(of: model.account?.id) {
            reloadCacheSummary()
            cacheFeedback = nil
        }
        .onChange(of: model.cacheRevision) { reloadCacheSummary() }
        .onChange(of: model.overtimeCacheRevision) { reloadCacheSummary() }
        .confirmationDialog(
            "清除考勤统计缓存？",
            isPresented: $confirmClearStatistics,
            titleVisibility: .visible
        ) {
            Button("清除统计缓存", role: .destructive) { performClearStatisticsCache() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除当前账号今日之前的考勤统计缓存，下次查看将重新从钉钉同步。今日排班、手动下班卡点及未来离线提醒排班将保留；部分较早日期的午休时段明细清除后可能无法恢复。")
        }
        .confirmationDialog(
            "清除加班数据缓存？",
            isPresented: $confirmClearOvertime,
            titleVisibility: .visible
        ) {
            Button("清除加班缓存", role: .destructive) { performClearOvertimeCache() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除当前账号已同步的加班审批记录与规则预览缓存，不影响本地防重复提交记录。下次打开加班申请将重新同步。")
        }
    }

    private func onBecameActive() {
        model.refreshSystemSettings()
        reloadCacheSummary()
        if !didAutoLoadAccounts && model.accounts == nil && !model.connecting {
            didAutoLoadAccounts = true
            model.discoverAccounts(signIn: false)
        }
    }

    private func reloadCacheSummary() {
        cacheSummary = model.cacheSummary()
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

    // MARK: - 0. Autostart Hero Card

    private var autostartHeroCard: some View {
        let enabled = model.loginStatus == .enabled
        let pendingApproval = model.loginStatus == .requiresApproval
        let needsAction = !enabled
        let tint: Color? = needsAction ? palette.warning : nil
        let badgeColor = enabled ? palette.success : palette.warning

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(badgeColor.opacity(dark ? 0.2 : 0.12))
                    Image(systemName: enabled ? "checkmark.shield.fill" : (pendingApproval ? "exclamationmark.shield.fill" : "bolt.badge.clock.fill"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(badgeColor)
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("登录时自动启动")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(enabled ? "已开启" : (pendingApproval ? "待系统批准" : "推荐开启"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background { Capsule().fill(badgeColor.opacity(dark ? 0.18 : 0.12)) }
                            .overlay { Capsule().strokeBorder(badgeColor.opacity(0.32), lineWidth: 0.6) }
                    }
                    Text(
                        enabled
                            ? "开机自动后台运行，持续守护每日上班打卡预警与下班倒计时。"
                            : (pendingApproval
                                ? "已注册登录项但尚需系统批准，请在系统设置中允许叮刻登录时打开。"
                                : "未开启时，重启电脑后需手动打开叮刻，可能错过上班打卡全屏预警。")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if pendingApproval {
                    HStack(spacing: 8) {
                        Button("在系统设置中批准") { model.openLoginSettings() }
                            .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.warning), compact: true))
                        Toggle("登录时启动", isOn: Binding(get: { model.startsAtLogin }, set: { model.setLogin($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                } else if !enabled {
                    Button("立即开启") { model.setLogin(true) }
                        .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.warning)))
                        .fixedSize()
                } else {
                    Toggle("登录时启动", isOn: Binding(get: { model.startsAtLogin }, set: { model.setLogin($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            if let message = model.loginMessage {
                warningBanner(message)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .bentoCard(cornerRadius: 15, tint: tint)
    }

    // MARK: - 1. Account & Organization

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                sectionHeader("账号与组织", symbol: "person.2.fill")
                Spacer()
                if let account = model.account {
                    let expired = model.needsReconnect
                    let color = expired ? palette.warning : palette.success
                    Text(expired ? "登录已失效" : "已连接")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background { Capsule().fill(color.opacity(dark ? 0.18 : 0.12)) }
                        .overlay { Capsule().strokeBorder(color.opacity(0.3), lineWidth: 0.6) }
                        .help(account.label)
                }
            }

            if let account = model.account {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(palette.brandPrimary.opacity(dark ? 0.2 : 0.12))
                        Image(systemName: "building.2.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(brandTextColor)
                    }
                    .frame(width: 32, height: 32)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.organization.isEmpty ? account.label : account.organization)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        if !account.name.isEmpty && account.name != account.organization {
                            Text(account.name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
            } else {
                Text("尚未绑定钉钉账号，请扫码登录或在下方选择已授权账号。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("已授权账号与组织")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.discoverAccounts(signIn: false)
                    } label: {
                        HStack(spacing: 4) {
                            if model.connecting {
                                ProgressView().controlSize(.mini).frame(width: 11, height: 11)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text(model.connecting ? "读取中…" : "刷新列表")
                        }
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                    .disabled(model.connecting || busy)
                }

                if model.connecting && (model.accounts?.isEmpty ?? true) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取钉钉已授权账号，若正在扫码请在浏览器完成确认…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else if let accounts = model.accounts, !accounts.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(accounts) { item in
                            let current = item.id == model.account?.id
                            let canRevalidate = current && model.needsReconnect
                            Button {
                                guard !current || canRevalidate else { return }
                                model.bind(item, clearDiscovered: false)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: current ? (canRevalidate ? "exclamationmark.arrow.circlepath" : "checkmark.circle.fill") : "person.crop.circle")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(current ? (canRevalidate ? palette.warning : brandTextColor) : .secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.organization.isEmpty ? item.label : item.organization)
                                            .font(.callout.weight(current ? .semibold : .medium))
                                            .foregroundStyle(.primary)
                                        if !item.name.isEmpty && item.name != item.organization {
                                            Text(item.name)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if canRevalidate {
                                        Text("重新验证")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(palette.warning)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background {
                                                Capsule().fill(palette.warning.opacity(dark ? 0.18 : 0.12))
                                            }
                                    } else if current {
                                        Text("当前使用")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(brandTextColor)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background {
                                                Capsule().fill(palette.brandPrimary.opacity(dark ? 0.18 : 0.11))
                                            }
                                    } else {
                                        Text("切换")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(
                                            current
                                                ? (canRevalidate ? palette.warning : palette.brandPrimary).opacity(dark ? 0.12 : 0.07)
                                                : Color.primary.opacity(dark ? 0.045 : 0.03)
                                        )
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            current ? (canRevalidate ? palette.warning : palette.brandPrimary).opacity(0.32) : palette.divider,
                                            lineWidth: current ? 0.75 : 0.5
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled((current && !canRevalidate) || model.connecting || busy)
                        }
                    }
                } else {
                    Text("暂未读取到已授权账号，点击下方按钮扫码登录或授权其他组织。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let message = model.connectionMessage {
                warningBanner(message)
            } else if model.issue == .missingCLI, model.account == nil {
                warningBanner(DingTalkError.missingCLI.message)
            }

            HStack(spacing: 8) {
                Button {
                    model.discoverAccounts(signIn: true)
                } label: {
                    Label(model.account == nil ? "扫码连接钉钉" : "扫码添加账号 / 组织", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.brandPrimary)))
                .disabled(model.connecting || model.syncing || busy)

                if model.issue == .missingCLI || model.connectionMessage == DingTalkError.missingCLI.message,
                   let url = URL(string: "https://github.com/DingTalk-Real-AI/dingtalk-workspace-cli#installation") {
                    Link(destination: url) {
                        Label("安装官方钉钉 CLI", systemImage: "arrow.up.right.square")
                            .font(.caption.weight(.medium))
                    }
                }
            }
        }
        .padding(16)
        .bentoCard(cornerRadius: 15)
    }

    // MARK: - 2. Attendance & Reminders

    private var attendanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("考勤与提醒", symbol: "bell.badge.fill")

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("周首日", systemImage: "calendar")
                        .font(.callout.weight(.medium))
                    Spacer()
                    weekStartSegmentedControl
                }
                Text("同时影响考勤统计日历排布与周工时统计区间（\(model.weekStartDay.rangeLabel)）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: 8) {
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
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: 6) {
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
                            .background { Capsule().fill(palette.success.opacity(0.14)) }
                    } else {
                        Button(model.notifications == .denied ? "打开系统设置" : "允许通知") {
                            model.requestNotifications()
                        }
                        .buttonStyle(TactileActionButtonStyle(variant: .tinted(palette.brandPrimary), compact: true))
                    }
                }
                if !model.notificationsAllowed {
                    Text("下班卡点核对通知未开启，开启后可在到点时收到系统通知。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let message = model.notificationMessage {
                    warningBanner(message)
                }
            }
        }
        .padding(16)
        .bentoCard(cornerRadius: 15)
    }

    // MARK: - 3. Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("主题外观", symbol: "paintpalette.fill")

            SkinPickerCard(selectedSkin: model.skin, onSelect: selectSkin, embedded: true)
        }
        .padding(16)
        .bentoCard(cornerRadius: 15)
    }

    // MARK: - 4. Data & Cache

    private var cacheSection: some View {
        let statsCount = cacheSummary?.statisticsDays ?? 0
        let overtimeCount = cacheSummary?.overtimeRecords ?? 0
        let hasPreview = cacheSummary?.hasOvertimePreview ?? false
        let overtimeCaption: String = {
            if overtimeCount > 0 && hasPreview {
                return "已缓存 \(overtimeCount) 条审批记录与规则预览"
            } else if overtimeCount > 0 {
                return "已缓存 \(overtimeCount) 条审批记录"
            } else if hasPreview {
                return "已缓存加班规则预览"
            }
            return "暂无本地加班缓存"
        }()

        return VStack(alignment: .leading, spacing: 12) {
            sectionHeader("数据与缓存", symbol: "internaldrive.fill")

            if model.account == nil {
                Text("连接钉钉账号后可管理当前账号的本地缓存。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("考勤统计缓存")
                                .font(.callout.weight(.medium))
                            Text(statsCount > 0 ? "已缓存 \(statsCount) 天历史记录" : "暂无历史缓存")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Text("默认保护今日排班、手动下班卡点及未来离线提醒排班；部分较早日期的午休时段明细清除后可能无法恢复。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("清除统计缓存") {
                        cacheFeedback = nil
                        confirmClearStatistics = true
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                    .fixedSize()
                    .disabled(busy || model.syncing || statsCount == 0)
                }

                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("加班数据缓存")
                                .font(.callout.weight(.medium))
                            Text(overtimeCaption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Text("仅清除已同步的加班审批与规则预览缓存，严格保留本地防重复提交记录。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("清除加班缓存") {
                        cacheFeedback = nil
                        confirmClearOvertime = true
                    }
                    .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: true))
                    .fixedSize()
                    .disabled(busy || model.syncing || (overtimeCount == 0 && !hasPreview))
                }

                if let feedback = cacheFeedback {
                    if feedback.isError {
                        warningBanner(feedback.message)
                    } else {
                        Label {
                            Text(feedback.message)
                                .font(.caption)
                                .foregroundStyle(palette.success)
                        } icon: {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(palette.success)
                        }
                    }
                }
            }
        }
        .padding(16)
        .bentoCard(cornerRadius: 15)
    }

    private func performClearStatisticsCache() {
        do {
            let removed = try model.clearStatisticsCache()
            reloadCacheSummary()
            cacheFeedback = (
                removed > 0 ? "已清除 \(removed) 天历史统计缓存，下次查看将重新同步。" : "已清理历史统计缓存。",
                false
            )
        } catch {
            cacheFeedback = ("清除考勤统计缓存失败，请稍后重试。", true)
        }
    }

    private func performClearOvertimeCache() {
        do {
            _ = try model.clearOvertimeCache()
            reloadCacheSummary()
            cacheFeedback = ("已清除加班数据缓存，下次打开加班申请将重新同步。", false)
        } catch {
            cacheFeedback = ("清除加班数据缓存失败，请稍后重试。", true)
        }
    }

    // MARK: - 6. Quit

    private var quitSection: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)
            HStack {
                Text("退出后将停止考勤倒计时与打卡提醒。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Label("退出叮刻", systemImage: "power")
                }
                .buttonStyle(TactileActionButtonStyle(variant: .destructive, compact: true))
                .disabled(busy)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(palette.footerBackground)
        }
    }

    private var weekStartSegmentedControl: some View {
        let trackShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return HStack(spacing: 0) {
            ForEach(WeekStartDay.allCases) { day in
                let selected = model.weekStartDay == day
                Button {
                    guard !selected else { return }
                    if reduceMotion {
                        model.setWeekStartDay(day)
                    } else {
                        withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)) {
                            model.setWeekStartDay(day)
                        }
                    }
                } label: {
                    Text(day.displayName)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? brandTextColor : .secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                                    .matchedGeometryEffect(id: "weekStartThumb", in: weekStartThumbNamespace)
                            }
                        }
                        .contentShape(thumbShape)
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2.5)
        .frame(width: 140, height: 28)
        .background {
            trackShape.fill(Color.primary.opacity(dark ? 0.05 : 0.04))
        }
        .overlay {
            trackShape.strokeBorder(palette.divider, lineWidth: 0.75)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("周首日")
    }

    private func sectionHeader(_ title: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(brandTextColor)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
        }
    }

    private func warningBanner(_ text: String) -> some View {
        Label {
            Text(text)
                .font(.caption)
                .foregroundStyle(palette.warning)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.warning)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func startReminderLeadLabel(_ minutes: Int) -> String {
        if minutes <= 0 { return "上班准点" }
        if minutes >= 60 && minutes % 60 == 0 { return "提前 \(minutes / 60) 小时" }
        return "提前 \(minutes) 分钟"
    }
}

private struct SoftwareUpdateCard: View {
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var installError: String?
    @State private var installProgress: UpdateChecker.InstallProgress?
    @State private var checking = false
    @State private var lastCheckedAt: String?

    private enum CheckResult {
        case idle, upToDate, failed
        case available(UpdateChecker.Release)
    }

    @State private var result = CheckResult.idle

    private var palette: SkinPalette {
        SkinPalette(skin: .standard, colorScheme: colorScheme)
    }

    private var brandTextColor: Color {
        colorScheme == .dark ? Color(hex: 0x60A5FA) : palette.brandPrimary
    }

    private var progressRank: Int {
        switch installProgress {
        case .downloading: 1
        case .verifying: 2
        case .replacing: 3
        case nil: 0
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(brandTextColor)
                    .accessibilityHidden(true)
                Text("版本与更新")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(UpdateChecker.currentVersion.map { "当前版本 \($0)" } ?? "当前版本未知")
                        .font(.system(size: 14.5, weight: .semibold))
                        .monospacedDigit()
                    Text(environmentCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: check) {
                    HStack(spacing: 5) {
                        if checking {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 12, height: 12)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .semibold))
                                .accessibilityHidden(true)
                        }
                        Text(checking ? "正在检查…" : "检查更新")
                    }
                }
                .buttonStyle(TactileActionButtonStyle(variant: .secondary))
                .disabled(checking || model.installingUpdate || UpdateChecker.currentVersion == nil)
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            if checking, case .idle = result {
                EmptyView()
            } else if checking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("正在检查最新版本…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            switch result {
            case .idle:
                HStack(spacing: 12) {
                    Text(checking ? "正在联系 GitHub Releases 检查更新…" : "将自动匹配当前系统架构与 DWS 版本。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    releasesLinkButton(title: "发布页", url: UpdateChecker.releasesURL)
                }
            case .upToDate:
                HStack(spacing: 12) {
                    Label {
                        Text("已是最新版本")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(palette.success)
                    }
                    Spacer()
                    releasesLinkButton(title: "发布页", url: UpdateChecker.releasesURL)
                }
            case .failed:
                HStack(spacing: 12) {
                    Label {
                        Text("检查更新失败，请检查网络或代理设置后重试。")
                            .font(.caption)
                            .foregroundStyle(palette.warning)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.warning)
                    }
                    Spacer(minLength: 8)
                    releasesLinkButton(title: "前往发布页", url: UpdateChecker.releasesURL, compact: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(palette.warning.opacity(colorScheme == .dark ? 0.12 : 0.08))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.warning.opacity(0.28), lineWidth: 0.75)
                }
            case .available(let release):
                availableSection(release)
            }

            if let installError {
                warningBanner(installError)
            }
        }
        .padding(16)
        .bentoCard(cornerRadius: 15)
    }

    private var environmentCaption: String {
        if let lastCheckedAt {
            return "\(UpdateChecker.currentEnvironmentLabel) · 上次检查 \(lastCheckedAt)"
        }
        return UpdateChecker.currentEnvironmentLabel
    }

    @ViewBuilder
    private func availableSection(_ release: UpdateChecker.Release) -> some View {
        let metaParts: [String] = [
            UpdateChecker.formatReleaseDate(release.publishedAt),
            release.installer.map { UpdateChecker.formatBytes(Int64($0.size)) },
        ].compactMap { $0 }
        let noteLines = UpdateChecker.parseReleaseNotes(release.notes)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("发现新版本")
                            .font(.system(size: 14, weight: .semibold))
                        Text("v\(release.version)")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(brandTextColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background {
                                Capsule().fill(palette.brandPrimary.opacity(colorScheme == .dark ? 0.18 : 0.12))
                            }
                            .overlay {
                                Capsule().strokeBorder(palette.brandPrimary.opacity(0.32), lineWidth: 0.75)
                            }
                    }
                    if !metaParts.isEmpty {
                        Text(metaParts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 8)
                if !model.installingUpdate {
                    if let installer = release.installer {
                        HStack(spacing: 8) {
                            releasesLinkButton(title: "手动下载", url: release.url)
                                .disabled(checking)
                            Button("更新并重启") {
                                install(installer, version: release.version)
                            }
                            .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.brandPrimary)))
                            .disabled(checking)
                        }
                    } else {
                        Button {
                            NSWorkspace.shared.open(release.url)
                        } label: {
                            HStack(spacing: 4) {
                                Text("前往发布页手动下载")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .accessibilityHidden(true)
                            }
                        }
                        .buttonStyle(TactileActionButtonStyle(variant: .prominent(accent: palette.brandPrimary)))
                    }
                }
            }

            if !model.installingUpdate, release.installer == nil {
                Text("未在本次发布中匹配到适合当前架构与 DWS 版本的在线更新包，请前往发布页手动下载。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.divider, lineWidth: 0.5)
                    }
            }

            if model.installingUpdate {
                progressSection
            }

            if !noteLines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("更新说明")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(noteLines) { line in
                                switch line.kind {
                                case .heading:
                                    Text(line.text)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .padding(.top, line.id == 0 ? 0 : 4)
                                case .bullet:
                                    HStack(alignment: .top, spacing: 6) {
                                        Text("•")
                                            .foregroundStyle(brandTextColor)
                                            .accessibilityHidden(true)
                                        Text(line.text)
                                            .textSelection(.enabled)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.primary.opacity(0.88))
                                case .text:
                                    Text(line.text)
                                        .font(.caption)
                                        .foregroundStyle(.primary.opacity(0.88))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                    .frame(maxHeight: 224)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(colorScheme == .dark ? 0.22 : 0.04))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.divider, lineWidth: 0.5)
                    }
                }
            }
        }
    }

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(progressLabel)
                    .font(.caption.weight(.medium))
                Spacer()
                if let detail = progressDetail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if case let .downloading(received, expected?) = installProgress, expected > 0 {
                ProgressView(value: min(1.0, Double(received) / Double(expected)))
                    .progressViewStyle(.linear)
                    .tint(palette.brandPrimary)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(palette.brandPrimary)
            }

            Text("更新期间请勿关闭窗口，完成后将自动重启。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.divider, lineWidth: 0.5)
        }
    }

    private var progressLabel: String {
        switch installProgress {
        case .downloading, nil: "正在下载安装包…"
        case .verifying: "正在校验安装包签名与完整性…"
        case .replacing: "校验通过，正在替换并重启…"
        }
    }

    private var progressDetail: String? {
        guard case let .downloading(received, expected) = installProgress else { return nil }
        if let expected, expected > 0 {
            let ratio = min(1.0, Double(received) / Double(expected))
            let percent = Int((ratio * 100).rounded())
            return "\(percent)% · \(UpdateChecker.formatBytes(received)) / \(UpdateChecker.formatBytes(expected))"
        }
        return received > 0 ? UpdateChecker.formatBytes(received) : nil
    }

    private func releasesLinkButton(title: String, url: URL, compact: Bool = false) -> some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(TactileActionButtonStyle(variant: .secondary, compact: compact))
        .disabled(model.installingUpdate)
    }

    private func warningBanner(_ text: String) -> some View {
        Label {
            Text(text)
                .font(.caption)
                .foregroundStyle(palette.warning)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.warning)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.warning.opacity(colorScheme == .dark ? 0.12 : 0.08))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.warning.opacity(0.28), lineWidth: 0.75)
        }
    }

    private func recordCheckedTime() {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        lastCheckedAt = formatter.string(from: Date())
    }

    private func install(_ installer: UpdateChecker.Installer, version: String) {
        guard !model.installingUpdate, !model.overtimeSubmitting else { return }
        model.installingUpdate = true
        installError = nil
        installProgress = .downloading(receivedBytes: 0, expectedBytes: Int64(installer.size))
        Task {
            defer {
                model.installingUpdate = false
                installProgress = nil
            }
            do {
                try await UpdateChecker.install(
                    installer,
                    version: version,
                    onProgress: { next in
                        guard model.installingUpdate else { return }
                        let nextRank: Int = switch next {
                        case .downloading: 1
                        case .verifying: 2
                        case .replacing: 3
                        }
                        if nextRank >= progressRank {
                            installProgress = next
                        }
                    },
                    onBeforeTerminate: {
                        model.updaterReadyToRelaunch = true
                    }
                )
            } catch {
                installError = error.localizedDescription
            }
        }
    }

    private func check() {
        guard !checking, !model.installingUpdate, let version = UpdateChecker.currentVersion else { return }
        installError = nil
        checking = true
        Task {
            defer { checking = false }
            do {
                let release = try await UpdateChecker.check(currentVersion: version)
                result = release.map(CheckResult.available) ?? .upToDate
                recordCheckedTime()
            } catch {
                result = .failed
            }
        }
    }
}

private struct SidebarNavButton: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        let dark = colorScheme == .dark
        let palette = SkinPalette(skin: .standard, colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let selectedInk = dark ? Color(hex: 0x60A5FA) : palette.brandPrimary
        let foreground: Color = selected
            ? selectedInk
            : (hovered ? .primary : .primary.opacity(0.84))
        let fill: Color = selected
            ? palette.brandPrimary.opacity(dark ? 0.18 : 0.11)
            : (hovered ? palette.buttonSecondaryFill(hovered: true) : .clear)
        let border: Color = selected
            ? palette.brandPrimary.opacity(dark ? 0.34 : 0.24)
            : (hovered ? palette.pillBorder : .clear)

        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .frame(width: 17)
                    .accessibilityHidden(true)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13, weight: selected ? .semibold : .medium))
            .foregroundStyle(foreground.opacity(isEnabled ? 1 : 0.45))
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background { shape.fill(fill) }
            .overlay { shape.strokeBorder(border, lineWidth: selected ? 0.75 : 0.5) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = isEnabled && $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MenuBarExtra can be visible without owning keyboard focus.
struct MenuWindowAnchor: NSViewRepresentable {
    let controller: StatisticsWindowController

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        controller.menuAnchor = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
