import AppKit
import QuartzCore
import DingTickCore

final class AttendanceOverlayController {
    private var windows: [AttendanceOverlayWindow] = []

    private var live: AttendanceOverlay?
    private var previewTask: Task<Void, Never>?

    func preview(_ punch: Punch) {
        guard live == nil else { return }
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            do {
                if punch == .end {
                    for second in (1...3).reversed() {
                        try Task.checkCancellation()
                        self?.render(.countdown(seconds: second), preview: true)
                        try await Task.sleep(for: .seconds(1))
                    }
                }
                try Task.checkCancellation()
                self?.render(punch == .start ? .start(canDismiss: false) : .end, preview: true)
                try await Task.sleep(for: .seconds(4))
                try Task.checkCancellation()
                self?.previewTask = nil
                self?.render(nil)
            } catch { /* Replaced, suspended or superseded by a live reminder. */ }
        }
    }

    func reset() {
        previewTask?.cancel()
        previewTask = nil
        live = nil
        render(nil)
    }

    func show(_ overlay: AttendanceOverlay?) {
        live = overlay
        if previewTask != nil {
            guard overlay != nil else { return }
            previewTask?.cancel()
            previewTask = nil
        }
        render(overlay)
    }

    private func render(_ overlay: AttendanceOverlay?, preview: Bool = false) {
        guard let overlay else {
            for window in windows { window.orderOut(nil) }
            windows.removeAll()
            return
        }
        if windows.isEmpty {
            windows = NSScreen.screens.map(AttendanceOverlayWindow.init)
        }
        for window in windows {
            window.show(overlay, preview: preview)
        }
    }
}

private final class AttendanceOverlayWindow: NSWindow {
    private let glow: EdgeGlowView
    private let countdown = CountdownDial()

    private let capsule = NSView()
    private let badge = NSTextField(labelWithString: "")

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen) {
        let bounds = NSRect(origin: .zero, size: screen.frame.size)
        glow = EdgeGlowView(frame: bounds)
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true

        let canvas = NSView(frame: bounds)
        canvas.setAccessibilityElement(false)
        glow.wantsLayer = true
        canvas.addSubview(glow)

        capsule.translatesAutoresizingMaskIntoConstraints = false
        capsule.wantsLayer = true
        canvas.addSubview(capsule)
        capsule.layer?.backgroundColor = NSColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 0.96).cgColor
        capsule.layer?.cornerRadius = 19
        capsule.layer?.borderWidth = 1
        badge.alignment = .center
        badge.font = .systemFont(ofSize: 16, weight: .semibold)
        badge.setAccessibilityElement(false)
        badge.translatesAutoresizingMaskIntoConstraints = false
        capsule.addSubview(badge)

        let diameter = min(320, min(bounds.width, bounds.height) * 0.30)
        countdown.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(countdown)
        NSLayoutConstraint.activate([
            capsule.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            capsule.topAnchor.constraint(equalTo: canvas.topAnchor, constant: max(36, screen.safeAreaInsets.top + 6)),
            capsule.heightAnchor.constraint(equalToConstant: 38),
            capsule.widthAnchor.constraint(equalTo: badge.widthAnchor, constant: 40),
            badge.centerXAnchor.constraint(equalTo: capsule.centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
            countdown.widthAnchor.constraint(equalToConstant: diameter),
            countdown.heightAnchor.constraint(equalToConstant: diameter),
            countdown.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            countdown.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
        ])
        contentView = canvas
    }

    private func showBadge(_ text: String, tint: EdgeGlowView.Tint) {
        capsule.isHidden = false
        guard badge.stringValue != text else { return }
        badge.stringValue = text
        badge.textColor = tint == .red
            ? NSColor(srgbRed: 1, green: 0.64, blue: 0.65, alpha: 1)
            : NSColor(srgbRed: 0.48, green: 0.96, blue: 0.77, alpha: 1)
        capsule.layer?.borderColor = badge.textColor?.withAlphaComponent(0.65).cgColor
    }

    func show(_ overlay: AttendanceOverlay, preview: Bool) {
        switch overlay {
        case .start:
            glow.show(.red)
            countdown.isHidden = true
            showBadge(preview ? "预览 · 请打上班卡" : "请打上班卡", tint: .red)
        case let .countdown(seconds):
            showBadge(preview ? "预览 · 下班倒计时" : "下班倒计时", tint: .red)
            glow.show(nil)
            countdown.show(seconds: seconds, total: preview ? 3 : 10)
        case .end:
            glow.show(.green)
            countdown.isHidden = true
            showBadge(preview ? "预览 · 请打下班卡" : "请打下班卡", tint: .green)
        }
        if !isVisible { orderFrontRegardless() }
    }
}

private final class CountdownDial: NSView {
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private let number = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.07, green: 0.09, blue: 0.13, alpha: 0.94).cgColor
        for ring in [track, arc] {
            ring.fillColor = nil
            ring.lineCap = .round
            layer?.addSublayer(ring)
        }
        track.strokeColor = NSColor.white.withAlphaComponent(0.16).cgColor
        number.textColor = .white
        number.alignment = .center
        number.setAccessibilityElement(false)
        addSubview(number)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let d = bounds.width
        guard d > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = d / 2
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: d / 2, y: d / 2), radius: d * 0.45,
                    startAngle: .pi / 2, endAngle: -.pi * 1.5, clockwise: true)
        for ring in [track, arc] {
            ring.frame = bounds
            ring.lineWidth = d * 0.032
            ring.path = path
        }
        number.font = .monospacedDigitSystemFont(ofSize: d * 0.47, weight: .semibold)
        number.frame = NSRect(x: 0, y: (d - number.intrinsicContentSize.height) / 2,
                              width: d, height: number.intrinsicContentSize.height)
        CATransaction.commit()
    }

    func show(seconds: Int, total: Int) {
        let fraction = CGFloat(seconds) / CGFloat(total)
        let previous = arc.strokeEnd
        let animate = !isHidden && !number.stringValue.isEmpty && previous > fraction
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        isHidden = false
        number.stringValue = String(seconds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.strokeColor = (seconds <= 3
            ? NSColor(srgbRed: 1, green: 0.41, blue: 0.39, alpha: 1)
            : NSColor(srgbRed: 1, green: 0.76, blue: 0.34, alpha: 1)).cgColor
        arc.strokeEnd = fraction
        CATransaction.commit()
        if animate {
            let sweep = CABasicAnimation(keyPath: "strokeEnd")
            sweep.fromValue = previous
            sweep.toValue = fraction
            sweep.duration = 0.24
            sweep.timingFunction = CAMediaTimingFunction(name: .easeOut)
            arc.add(sweep, forKey: "remaining")
        } else if previous != fraction {
            arc.removeAnimation(forKey: "remaining")
        }
    }
}

private final class EdgeGlowView: NSView {
    enum Tint {
        case red
        case green
    }

    private var tint: Tint?
    private let pulseKey = "edgeGlowPulse"

    func show(_ newTint: Tint?) {
        guard tint != newTint else { return }
        tint = newTint
        isHidden = newTint == nil
        needsDisplay = true
        layer?.removeAnimation(forKey: pulseKey)
        guard tint != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.95
        pulse.toValue = 0.38
        pulse.duration = 1.35
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(pulse, forKey: pulseKey)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let tint else { return }
        let depth = min(88, min(bounds.width, bounds.height) * 0.12)
        let colors = [0.96, 0.52, 0.12, 0.0].map { alpha in
            switch tint {
            case .red: NSColor(srgbRed: 1, green: 0.22, blue: 0.28, alpha: alpha)
            case .green: NSColor(srgbRed: 0.06, green: 0.89, blue: 0.58, alpha: alpha)
            }
        }
        guard let gradient = NSGradient(colors: colors, atLocations: [0, 0.10, 0.48, 1], colorSpace: .sRGB)
        else { return }

        gradient.draw(in: NSRect(x: 0, y: 0, width: depth, height: bounds.height), angle: 0)
        gradient.draw(in: NSRect(x: bounds.maxX - depth, y: 0, width: depth, height: bounds.height), angle: 180)
        gradient.draw(in: NSRect(x: 0, y: 0, width: bounds.width, height: depth), angle: 90)
        gradient.draw(in: NSRect(x: 0, y: bounds.maxY - depth, width: bounds.width, height: depth), angle: 270)
    }
}
