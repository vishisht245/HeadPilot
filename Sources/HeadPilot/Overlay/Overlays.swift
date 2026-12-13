import AppKit
import QuartzCore

@MainActor
private func makeOverlayPanel(size: NSSize) -> NSPanel {
    let panel = NSPanel(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
    )
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.level = .screenSaver
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    // Purely visual: keep it out of Accessibility so it never masks what's underneath.
    panel.setAccessibilityElement(false)
    panel.setAccessibilityHidden(true)
    return panel
}

/// Small toast at the bottom of the screen ("Scroll mode", "Tracking paused", …).
@MainActor
final class HUDController {
    private let panel = makeOverlayPanel(size: NSSize(width: 260, height: 44))
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var hideWork: DispatchWorkItem?

    init() {
        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.state = .active
        blur.blendingMode = .behindWindow
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 12
        blur.layer?.masksToBounds = true

        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        icon.contentTintColor = .controlAccentColor

        let stack = NSStackView(views: [icon, label])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: blur.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: blur.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: blur.leadingAnchor),
        ])
        panel.contentView = blur
    }

    func show(_ text: String, symbol: String, near cgPoint: CGPoint?) {
        label.stringValue = text
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)

        let width = min(420, max(180, label.intrinsicContentSize.width + 70))
        let screen = screenFor(cgPoint) ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        panel.setFrame(NSRect(x: frame.midX - width / 2, y: frame.minY + 80, width: width, height: 44), display: true)

        hideWork?.cancel()
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self.panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.panel.alphaValue == 0 else { return }
                    self.panel.orderOut(nil)
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }

    private func screenFor(_ cgPoint: CGPoint?) -> NSScreen? {
        guard let cgPoint else { return nil }
        let p = ScreenGeometry.cocoaPoint(from: cgPoint)
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) }
    }
}

/// Follows the cursor to draw the dwell-progress ring and click ripples.
@MainActor
final class CursorOverlayController {
    private static let size: CGFloat = 72
    private let panel = makeOverlayPanel(size: NSSize(width: size, height: size))
    private let track = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let pulseLayer = CAShapeLayer()
    private let badgeLayer = CALayer()
    private let badgeText = CATextLayer()
    private var ringVisible = false
    private var badgeVisible = false
    private var pulseUntil: CFTimeInterval = 0

    init() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        view.wantsLayer = true
        let bounds = view.bounds
        let ringPath = CGPath(ellipseIn: bounds.insetBy(dx: 18, dy: 18), transform: nil)

        for layer in [track, ring] {
            layer.frame = bounds
            layer.path = ringPath
            layer.fillColor = nil
            layer.lineWidth = 4
            layer.lineCap = .round
        }
        track.strokeColor = NSColor.black.withAlphaComponent(0.25).cgColor
        ring.strokeColor = NSColor.controlAccentColor.cgColor
        ring.strokeEnd = 0
        // Start the ring at 12 o'clock and fill clockwise.
        ring.transform = CATransform3DConcat(CATransform3DMakeRotation(.pi / 2, 0, 0, 1), CATransform3DMakeScale(-1, 1, 1))

        pulseLayer.frame = bounds
        pulseLayer.path = CGPath(ellipseIn: bounds.insetBy(dx: 22, dy: 22), transform: nil)
        pulseLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
        pulseLayer.strokeColor = NSColor.controlAccentColor.cgColor
        pulseLayer.lineWidth = 2
        pulseLayer.opacity = 0

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        badgeLayer.frame = CGRect(x: 42, y: 45, width: 24, height: 15)
        badgeLayer.cornerRadius = 7.5
        badgeLayer.backgroundColor = NSColor.systemIndigo.cgColor
        badgeLayer.contentsScale = scale

        badgeText.frame = CGRect(x: 0, y: 1, width: 24, height: 13)
        badgeText.string = "2×"
        badgeText.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        badgeText.fontSize = 10
        badgeText.foregroundColor = NSColor.white.cgColor
        badgeText.alignmentMode = .center
        badgeText.contentsScale = scale
        badgeLayer.addSublayer(badgeText)
        badgeLayer.isHidden = true

        view.layer?.addSublayer(track)
        view.layer?.addSublayer(ring)
        view.layer?.addSublayer(pulseLayer)
        view.layer?.addSublayer(badgeLayer)
        track.isHidden = true
        ring.isHidden = true
        panel.contentView = view
    }

    /// Call every frame while tracking. Shows either hover-click fill, stability 2x charge, or armed 2x pill.
    func update(
        dwellProgress progress: Double?,
        doubleClickProgress: Double? = nil,
        doubleClickArmed: Bool = false,
        at cgPoint: CGPoint
    ) {
        let displayedProgress: Double? = progress ?? doubleClickProgress ?? (doubleClickArmed ? 1.0 : nil)
        let showRing = displayedProgress != nil
        let showBadge = doubleClickArmed
        let pulsing = CACurrentMediaTime() < pulseUntil

        let ringColor: CGColor = if progress != nil {
            NSColor.controlAccentColor.cgColor
        } else if doubleClickArmed {
            NSColor.systemIndigo.withAlphaComponent(0.75).cgColor
        } else {
            NSColor.systemIndigo.cgColor
        }

        if showRing != ringVisible || showBadge != badgeVisible {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.isHidden = !showRing
            ring.isHidden = !showRing
            badgeLayer.isHidden = !showBadge
            CATransaction.commit()
            ringVisible = showRing
            badgeVisible = showBadge
        }

        guard showRing || showBadge || pulsing else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.strokeColor = ringColor
        ring.strokeEnd = CGFloat(displayedProgress ?? 0)
        CATransaction.commit()

        position(at: cgPoint)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func pulse(at cgPoint: CGPoint) {
        position(at: cgPoint)
        panel.orderFrontRegardless()
        pulseUntil = CACurrentMediaTime() + 0.45

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.4
        scale.toValue = 1.6
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.4
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pulseLayer.add(group, forKey: "pulse")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.46) { [weak self] in
            guard let self, !self.ringVisible, !self.badgeVisible, CACurrentMediaTime() >= self.pulseUntil else { return }
            self.panel.orderOut(nil)
        }
    }

    func hide() {
        ringVisible = false
        badgeVisible = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.isHidden = true
        ring.isHidden = true
        badgeLayer.isHidden = true
        CATransaction.commit()
        panel.orderOut(nil)
    }

    private func position(at cgPoint: CGPoint) {
        let p = ScreenGeometry.cocoaPoint(from: cgPoint)
        panel.setFrameOrigin(NSPoint(x: p.x - Self.size / 2, y: p.y - Self.size / 2))
    }
}

import SwiftUI
import HeadPilotCore

@MainActor
final class DirectionMenuOverlay {
    private let panel = makeOverlayPanel(size: NSSize(width: 340, height: 340))
    private let host = NSHostingView(rootView: DirectionMenuView())

    func show(_ menu: DirectionMenu, actions: [PointerAction], near point: CGPoint) {
        host.rootView = DirectionMenuView(actions: actions, choice: menu.choice, progress: menu.progress)
        guard !panel.isVisible else { return }
        panel.contentView = host
        let location = ScreenGeometry.cocoaPoint(from: point)
        let screen = NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - 170, y: frame.midY - 170))
        }
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}

private struct DirectionMenuView: View {
    var actions = AppProfile.standard.menuActions
    var choice: DirectionMenu.Choice?
    var progress = 0.0

    var body: some View {
        ZStack {
            Circle().fill(.ultraThickMaterial)
            Circle().stroke(.primary.opacity(0.12), lineWidth: 1).padding(7)
            Circle().stroke(.secondary.opacity(0.18), lineWidth: 6).frame(width: 80, height: 80)
            Circle().trim(from: 0, to: progress).stroke(.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90)).frame(width: 80, height: 80)
            Image(systemName: "headphones").font(.title)
            entry(.left).offset(x: -103)
            entry(.right).offset(x: 103)
            entry(.up).offset(y: -103)
            entry(.cancel).offset(y: 103)
        }.frame(width: 340, height: 340)
    }

    private func entry(_ direction: DirectionMenu.Choice) -> some View {
        let action = direction == .cancel ? nil : actions[direction.rawValue]
        return VStack(spacing: 6) {
            Image(systemName: action?.symbol ?? "xmark").font(.title2)
            Text(action?.displayName ?? "Cancel").font(.caption.bold()).multilineTextAlignment(.center)
        }
        .frame(width: 104, height: 82)
        .background(choice == direction ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 22))
    }
}

@MainActor
final class GestureCheckOverlay {
    private let panel = makeOverlayPanel(size: NSSize(width: 476, height: 220))
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let result = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    var onClose: (() -> Void)?

    init() {
        panel.ignoresMouseEvents = false
        panel.setAccessibilityHidden(false)
        let view = NSVisualEffectView(frame: panel.contentView!.bounds)
        view.material = .hudWindow
        view.state = .active
        view.blendingMode = .behindWindow
        view.wantsLayer = true
        view.layer?.cornerRadius = 22
        view.layer?.masksToBounds = true
        let close = NSButton(title: "Finish", target: self, action: #selector(finish))
        close.frame = NSRect(x: 378, y: 168, width: 80, height: 30)
        view.addSubview(close)
        for (label, y, size) in [(status, 170, 12), (title, 122, 24), (detail, 89, 15), (result, 40, 15)] {
            label.frame = NSRect(x: 24, y: y, width: label == status ? 346 : 430, height: 32)
            label.font = .systemFont(ofSize: CGFloat(size), weight: label == detail ? .regular : .semibold)
            label.lineBreakMode = .byTruncatingTail
            view.addSubview(label)
        }
        status.textColor = .secondaryLabelColor
        result.textColor = .controlAccentColor
        progress.frame = NSRect(x: 24, y: 20, width: 428, height: 10)
        progress.isIndeterminate = false
        progress.maxValue = 1
        view.addSubview(progress)
        panel.contentView = view
    }

    @objc private func finish() { onClose?() }
    func hide() { panel.orderOut(nil) }

    func show(_ check: GestureCheck, now: Double, hz: Double) {
        let remaining = max(0, check.step.duration - (now - check.startedAt))
        status.stringValue = "HEADPILOT    /    PRACTICE     ·     \(Int(hz.rounded())) Hz     ·     \(Int(ceil(remaining))) s"
        if check.returning { title.stringValue = "Return to center and relax" }
        else if check.step == .hold && check.held { title.stringValue = "Lift your chin and relax" }
        else { title.stringValue = check.step.rawValue }
        detail.stringValue = check.instruction
        result.stringValue = check.result ?? (check.step == .done ? "Desktop control resumes shortly" : "No actions sent to other apps")
        progress.doubleValue = remaining / check.step.duration
        if !panel.isVisible, let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - 238, y: frame.midY - 110))
            panel.orderFrontRegardless()
        }
    }
}
