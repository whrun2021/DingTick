import AppKit
import SwiftUI
import DingTickCore

@MainActor
final class StatisticsWindowController: NSObject, NSWindowDelegate {
    private static let minContentSize = NSSize(width: 960, height: 680)
    private static let defaultContentSize = NSSize(width: 1120, height: 780)

    private var window: NSWindow?
    weak var menuAnchor: NSView?

    func show(model: AppModel, openOvertime: @escaping (String?, [StatisticsDay]) -> Void = { _, _ in }) {
        guard model.account != nil else { return }
        menuAnchor?.window?.orderOut(nil)
        if window == nil {
            let desktop = NSWindow(
                contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            desktop.title = "叮刻 · 考勤统计"
            desktop.isReleasedWhenClosed = false
            desktop.delegate = self

            // Wrap NSHostingView in a plain container NSView so sizingOptions = []
            // does not cause AppKit/SwiftUI to reset NSWindow.contentMinSize to zero.
            let container = NSView(frame: NSRect(origin: .zero, size: Self.defaultContentSize))
            let hostingView = NSHostingView(rootView: StatisticsRoot(model: model, openOvertime: openOvertime))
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
            let contentSize = desktop.contentLayoutRect.size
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

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        window = nil
        let hasOtherToolWindow = NSApp.windows.contains {
            $0 !== closing && $0.isVisible && $0.title.hasPrefix("叮刻 · ")
        }
        if !hasOtherToolWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

private struct StatisticsRoot: View {
    let model: AppModel
    let openOvertime: (String?, [StatisticsDay]) -> Void

    var body: some View {
        if let account = model.account, let day = model.snapshot?.day,
           let today = WorkClock.date("00:00", on: day) {
            StatisticsPanel(model: model, account: account, today: today, openOvertime: openOvertime)
                .id(account.id + day)
        } else {
            ContentUnavailableView("请先在菜单栏连接钉钉", systemImage: "person.crop.circle")
        }
    }
}

// MenuBarExtra can be visible without owning keyboard focus.
struct MenuWindowAnchor: NSViewRepresentable {
    let controller: StatisticsWindowController
    let overtimeController: OvertimeWindowController

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        controller.menuAnchor = view
        overtimeController.menuAnchor = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
