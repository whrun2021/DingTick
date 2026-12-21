import AppKit
import SwiftUI
import DingTickCore

@MainActor
final class StatisticsWindowController: NSObject, NSWindowDelegate {
    private static let minContentSize = NSSize(width: 1140, height: 708)
    private static let defaultContentSize = NSSize(width: 1300, height: 808)

    private var window: NSWindow?
    private weak var model: AppModel?
    weak var menuAnchor: NSView?

    func show(model: AppModel) {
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
            let hostingView = NSHostingView(rootView: WorkbenchView(model: model))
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
    private enum Page {
        case statistics, overtime, updates
    }

    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var page: Page

    init(model: AppModel) {
        self.model = model
        _page = State(initialValue: model.account == nil ? .updates : .statistics)
    }

    private var showingStatistics: Bool { if case .statistics = page { true } else { false } }
    private var showingOvertime: Bool { if case .overtime = page { true } else { false } }
    private var showingUpdates: Bool { if case .updates = page { true } else { false } }

    private var palette: SkinPalette {
        SkinPalette(skin: .standard, colorScheme: colorScheme)
    }

    var body: some View {
        let today = WorkClock.calendar.startOfDay(for: model.now)

        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(palette.divider)
                .frame(width: 0.5)
                .ignoresSafeArea(.container, edges: .top)
            ZStack {
                if let account = model.account {
                    StatisticsPanel(model: model, account: account, today: today)
                    .id(account.id)
                    .opacity(showingStatistics ? 1 : 0)
                    .allowsHitTesting(showingStatistics)
                    .disabled(!showingStatistics)
                    .accessibilityHidden(!showingStatistics)

                    if showingOvertime {
                        OvertimePanel(model: model, account: account, today: today, initialDay: nil, preloadedDays: []) {
                            page = .statistics
                        }
                        .id(account.id)
                    }
                } else if showingStatistics {
                    ContentUnavailableView("请先在菜单栏连接钉钉", systemImage: "person.crop.circle")
                }

                SoftwareUpdatePanel(model: model)
                    .opacity(showingUpdates ? 1 : 0)
                    .allowsHitTesting(showingUpdates)
                    .disabled(!showingUpdates)
                    .accessibilityHidden(!showingUpdates)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .background { DesktopGlassBackdrop().ignoresSafeArea() }
        .environment(\.appSkin, .standard)
        .onChange(of: model.account?.id) {
            if showingOvertime { page = model.account == nil ? .updates : .statistics }
        }
    }

    private func navigate(to destination: Page) {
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
                .background { identityShape.fill(palette.pillFill) }
                .overlay { identityShape.strokeBorder(palette.pillBorder, lineWidth: 0.5) }
                .help(account.label)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("当前账号，\(account.label)")
            }

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)
                .padding(.vertical, 6)

            SidebarNavButton(title: "考勤统计", symbol: "calendar", selected: showingStatistics) {
                navigate(to: .statistics)
            }
            SidebarNavButton(title: "加班申请", symbol: "clock", selected: showingOvertime) {
                page = .overtime
            }
            .disabled(model.account == nil)
            Spacer()
            SidebarNavButton(title: "软件更新", symbol: "arrow.down.circle", selected: showingUpdates) {
                navigate(to: .updates)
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

private struct SoftwareUpdatePanel: View {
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                DesktopPageIcon(symbol: "arrow.down.circle", size: 28, cornerRadius: 8, iconSize: 13.5)
                Text("软件更新")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(UpdateChecker.currentVersion.map { "当前版本 \($0)" } ?? "当前版本未知")
                            .font(.system(size: 15, weight: .semibold))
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
            .frame(maxWidth: 600)
        }
        .padding(.horizontal, 14)
        .padding(.top, 0)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
                try await UpdateChecker.install(installer, version: version) { next in
                    let nextRank: Int = switch next {
                    case .downloading: 1
                    case .verifying: 2
                    case .replacing: 3
                    }
                    if nextRank >= progressRank {
                        installProgress = next
                    }
                }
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
