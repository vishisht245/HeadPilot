import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Posts synthetic mouse, scroll, keyboard and media events. Requires Accessibility permission.
@MainActor
final class EventSynthesizer {
    private let source = CGEventSource(stateID: .hidSystemState)
    private let deliverClick: (CGEvent) -> Void
    private var nextEventNumber: Int64 = 1

    init(deliverClick: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.deliverClick = deliverClick
    }

    private(set) var isLeftButtonDown = false

    nonisolated static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system "allow Accessibility" prompt (once per app identity).
    nonisolated static func requestTrust() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Current pointer position in global CG coordinates (top-left origin).
    func currentLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    func move(to point: CGPoint) {
        let type: CGEventType = isLeftButtonDown ? .leftMouseDragged : .mouseMoved
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    func click(_ button: CGMouseButton, at point: CGPoint, count: Int = 1) {
        let total = max(1, count)
        let (downType, upType) = Self.types(for: button)
        let firstNum = nextEventNumber
        nextEventNumber &+= Int64(total)

        postMouseEvent(downType, button: button, at: point, clickState: 1, eventNumber: firstNum)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(14))
            self?.postMouseEvent(upType, button: button, at: point, clickState: 1, eventNumber: firstNum)
            guard total > 1 else { return }
            for n in 2...total {
                let eventNum = firstNum + Int64(n - 1)
                try? await Task.sleep(for: .milliseconds(55))
                self?.postMouseEvent(downType, button: button, at: point, clickState: n, eventNumber: eventNum)
                try? await Task.sleep(for: .milliseconds(14))
                self?.postMouseEvent(upType, button: button, at: point, clickState: n, eventNumber: eventNum)
            }
        }
    }

    private func postMouseEvent(
        _ type: CGEventType,
        button: CGMouseButton,
        at point: CGPoint,
        clickState: Int,
        eventNumber: Int64
    ) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        e.setIntegerValueField(.mouseEventNumber, value: eventNumber)
        deliverClick(e)
    }

    func leftDown(at point: CGPoint) {
        guard !isLeftButtonDown else { return }
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        isLeftButtonDown = true
    }

    func leftUp(at point: CGPoint) {
        guard isLeftButtonDown else { return }
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        isLeftButtonDown = false
    }

    /// Pixel-precise scroll. Positive `vertical` scrolls up, positive `horizontal` scrolls left.
    func scroll(vertical: Int32, horizontal: Int32) {
        CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }

    func keyStroke(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            e.flags = flags
            e.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Media Keys (NX_KEYTYPE_*)

    nonisolated static let keyTypeSoundUp: Int32 = 0
    nonisolated static let keyTypeSoundDown: Int32 = 1
    nonisolated static let keyTypeMute: Int32 = 7
    nonisolated static let keyTypePlay: Int32 = 16
    nonisolated static let keyTypeNext: Int32 = 17
    nonisolated static let keyTypePrevious: Int32 = 18

    func postMediaKey(_ key: Int32) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((key << 16) | ((down ? 0xa : 0xb) << 8))
            let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    private static func types(for button: CGMouseButton) -> (CGEventType, CGEventType) {
        switch button {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        default: (.otherMouseDown, .otherMouseUp)
        }
    }
}
