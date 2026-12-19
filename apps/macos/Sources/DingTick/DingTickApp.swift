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
                preview: delegate.preview,
                openStatistics: {
                    delegate.statistics.show(model: delegate.model) { day, preloaded in
                        delegate.overtime.show(model: delegate.model, initialDay: day, preloadedDays: preloaded)
                    }
                },
                openOvertime: { day in
                    delegate.overtime.show(model: delegate.model, initialDay: day)
                }
            )
            .background(MenuWindowAnchor(controller: delegate.statistics, overtimeController: delegate.overtime))
        } label: {
            let timer = delegate.model.timer
            HStack(spacing: 5) {
                MenuBarGlyph.menuBarIcon(for: timer)
                if timer != .disconnected {
                    Text(timer.timeText ?? timer.title).monospacedDigit()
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
    let statistics = StatisticsWindowController()
    let overtime = OvertimeWindowController()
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
        guard model.account != nil else { return true }
        statistics.show(model: model) { day, preloaded in
            self.overtime.show(model: self.model, initialDay: day, preloadedDays: preloaded)
        }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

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
