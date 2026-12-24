import AppKit
import Observation
import DingTickCore
import SwiftUI
import UserNotifications

@main
struct DingTickApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            AttendancePanel(
                model: delegate.model,
                openWorkbench: { delegate.workbench.show(model: delegate.model, preview: delegate.preview) }
            )
            .background(MenuWindowAnchor(controller: delegate.workbench))
        } label: {
            let timer = delegate.model.timer
            Group {
                if let timeText = timer.timeText {
                    Image(nsImage: MenuBarGlyph.menuBarLabel(for: timer, timeText: timeText))
                } else {
                    HStack(spacing: 5) {
                        MenuBarGlyph.menuBarIcon(for: timer)
                        if timer != .disconnected {
                            Text(timer.title)
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("叮刻，\(timer.accessibilityText)")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()
    let workbench = StatisticsWindowController()
    private let overlay = AttendanceOverlayController()
    private var timer: Timer?
    private var sleeping = false
    private var screenLocked = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceNotifications.addObserver(
            self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil
        )
        workspaceNotifications.addObserver(
            self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil
        )
        let distributedNotifications = DistributedNotificationCenter.default()
        distributedNotifications.addObserver(
            self, selector: #selector(locked), name: .init("com.apple.screenIsLocked"),
            object: nil, suspensionBehavior: .deliverImmediately
        )
        distributedNotifications.addObserver(
            self, selector: #selector(unlocked), name: .init("com.apple.screenIsUnlocked"),
            object: nil, suspensionBehavior: .deliverImmediately
        )
        let timer = Timer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        let nextSecond = floor(Date().timeIntervalSinceReferenceDate) + 1
        timer.fireDate = Date(timeIntervalSinceReferenceDate: nextSecond)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        model.start()
        observeOverlay()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        workbench.show(model: model, preview: preview)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.updaterReadyToRelaunch { return .terminateNow }
        if model.overtimeSubmitting || model.installingUpdate {
            NSSound.beep()
            return .terminateCancel
        }
        if let approve = model.approveOvertimeWindowClose, !approve() {
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        overlay.reset()
    }

    @objc private func tick() { model.tick() }

    @objc private func woke(_ notification: Notification) {
        sleeping = false
        if !screenLocked { model.wake() }
        updateOverlay()
    }

    @objc private func willSleep(_ notification: Notification) {
        sleeping = true
        model.clearStartAlert()
        updateOverlay()
    }

    @objc private func locked(_ notification: Notification) {
        screenLocked = true
        model.clearStartAlert()
        updateOverlay()
    }

    @objc private func unlocked(_ notification: Notification) {
        screenLocked = false
        if !sleeping { model.wake() }
        updateOverlay()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        overlay.reset()
        updateOverlay()
    }

    private func observeOverlay() {
        withObservationTracking {
            updateOverlay()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeOverlay() }
        }
    }

    func preview(_ punch: Punch) {
        guard !sleeping, !screenLocked, model.overlay == nil else { return }
        overlay.preview(punch)
    }

    private func updateOverlay() {
        let state = model.overlay
        if screenLocked || sleeping { overlay.reset() } else { overlay.show(state) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
