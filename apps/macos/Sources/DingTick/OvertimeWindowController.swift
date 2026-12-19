import AppKit
import SwiftUI
import DingTickCore

@MainActor
final class OvertimeWindowController: NSObject, NSWindowDelegate {
    private static let minContentSize = NSSize(width: 780, height: 600)
    private static let defaultContentSize = NSSize(width: 880, height: 680)

    private var navigation = 0
    private var window: NSWindow?
    private var hostingView: NSHostingView<OvertimeRoot>?
    weak var menuAnchor: NSView?

    func show(model: AppModel, initialDay: String? = nil, preloadedDays: [StatisticsDay] = []) {
        guard model.account != nil else { return }
        menuAnchor?.window?.orderOut(nil)
        navigation += 1
        let root = OvertimeRoot(
            model: model, navigation: navigation, sourceAccount: model.account?.id,
            initialDay: initialDay,
            preloadedDays: preloadedDays,
            onClose: { [weak self] in
                self?.window?.close()
            }
        )
        if let hostingView {
            hostingView.rootView = root
        } else {
            let desktop = NSWindow(
                contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            desktop.title = "叮刻 · 加班申请"
            desktop.isReleasedWhenClosed = false
            desktop.delegate = self

            let container = NSView(frame: NSRect(origin: .zero, size: Self.defaultContentSize))
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            host.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                host.topAnchor.constraint(equalTo: container.topAnchor),
                host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            desktop.contentView = container
            desktop.contentMinSize = Self.minContentSize
            desktop.minSize = desktop.frameRect(
                forContentRect: NSRect(origin: .zero, size: Self.minContentSize)
            ).size
            desktop.center()
            desktop.setFrameAutosaveName("DingTickOvertime")
            window = desktop
            hostingView = host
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
        hostingView?.rootView.model.overtimeSubmitting != true
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        window = nil
        hostingView = nil
        let hasOtherToolWindow = NSApp.windows.contains {
            $0 !== closing && $0.isVisible && $0.title.hasPrefix("叮刻 · ")
        }
        if !hasOtherToolWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

private struct OvertimeRoot: View {
    let model: AppModel
    let navigation: Int
    let sourceAccount: String?
    let initialDay: String?
    let preloadedDays: [StatisticsDay]
    let onClose: () -> Void

    var body: some View {
        if let account = model.account, let day = model.snapshot?.day,
           let today = WorkClock.date("00:00", on: day) {
            OvertimePanel(
                model: model, navigation: navigation,
                account: account,
                today: today,
                initialDay: initialDay,
                preloadedDays: account.id == sourceAccount ? preloadedDays : [],
                onClose: onClose
            )
            .id(account.id)
        } else {
            ContentUnavailableView("请先在菜单栏连接钉钉", systemImage: "person.crop.circle")
        }
    }
}
