import AppKit
import DingTickCore

// Standalone AppKit process. Never initialize AppModel, account storage or notifications.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let controller = AttendanceOverlayController()
let args = CommandLine.arguments.dropFirst()
let duration = args.contains("--quick") ? 0.18 : 3.0
precondition(!NSScreen.screens.isEmpty, "Requires a graphical session")

func step(_ state: AttendanceOverlay?, label: String?, seconds: Double) {
    controller.show(state)
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    let windows = app.windows.filter { $0.isVisible && $0.level == .screenSaver }
    precondition(windows.count == (state == nil ? 0 : NSScreen.screens.count))
    for window in windows {
        precondition(window.ignoresMouseEvents && !window.canBecomeKey && !window.isKeyWindow)
        let views = window.contentView!.subviews
        let labels = (views + views.flatMap(\.subviews)).compactMap { $0 as? NSTextField }
            .filter { !$0.isHiddenOrHasHiddenAncestor }
        if case .countdown = state {
            precondition(labels.map(\.stringValue).sorted() == ["下班倒计时", label!].sorted())
        } else {
            precondition(labels.count == 1 && labels.first?.stringValue == label)
        }
    }
    print("PASS", label ?? "已隐藏", windows.count)
}

step(nil, label: nil, seconds: 0.1)
step(.start(canDismiss: true), label: "请打上班卡", seconds: duration)
step(nil, label: nil, seconds: 0.2)
for i in (1...10).reversed() {
    step(.countdown(seconds: i), label: String(i), seconds: min(1, duration))
}
step(.end, label: "请打下班卡", seconds: duration)
step(nil, label: nil, seconds: 0.2)

if args.contains("--preview") {
    func checkPreview(_ expected: [String], after delay: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(delay))
        let windows = app.windows.filter { $0.isVisible && $0.level == .screenSaver }
        precondition(windows.count == (expected.isEmpty ? 0 : NSScreen.screens.count))
        for window in windows {
            let views = window.contentView!.subviews
            let labels = (views + views.flatMap(\.subviews)).compactMap { $0 as? NSTextField }
                .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
            precondition(labels.sorted() == expected.sorted(), "Unexpected preview: \(labels)")
        }
        print("PASS preview", expected)
    }
    controller.preview(.start)
    controller.show(nil)
    checkPreview(["预览 · 请打上班卡"], after: 0.3)
    checkPreview([], after: 4)
    controller.preview(.end)
    for i in (1...3).reversed() {
        checkPreview(["预览 · 下班倒计时", String(i)], after: i == 3 ? 0.3 : 1)
    }
    checkPreview(["预览 · 请打下班卡"], after: 1)
    checkPreview([], after: 4)
    controller.preview(.end)
    controller.preview(.start)
    checkPreview(["预览 · 请打上班卡"], after: 0.2)
    controller.show(.end)
    controller.preview(.start)
    checkPreview(["请打下班卡"], after: 0.3)
    controller.show(nil)
    controller.preview(.end)
    controller.reset()
    checkPreview([], after: 0.2)
}
