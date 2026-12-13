import AppKit
import ApplicationServices
import HeadPilotCore

/// Classifies the UI element under the pointer so hover-click never clicks plain text
/// and 2x double-click only arms on items that benefit from opening/double-clicking.
enum ClickableProbe {
    typealias TargetKind = HoverTarget

    private static let queue = DispatchQueue(label: "HeadPilot.ClickableProbe", qos: .userInitiated)

    private static let singleActionRoles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXMenuButton",
        "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXDisclosureTriangle",
        "AXTextArea", "AXComboBox", "AXDockItem", "AXSegment", "AXTab", "AXTabButton",
    ]

    private static let doubleClickRoles: Set<String> = [
        "AXRow", "AXCell", "AXOutlineRow", "AXIcon",
    ]

    /// Container roles where the search stops (anything above is too broad to count).
    private static let boundaryRoles: Set<String> = [
        "AXWindow", "AXApplication", "AXWebArea", "AXScrollArea", "AXSheet", "AXDrawer",
    ]

    /// Asynchronously checks whether the point is clickable (completes on main).
    @MainActor static func check(_ point: CGPoint, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        inspect(point) { kind in
            completion(kind.isClickable)
        }
    }

    /// Asynchronously classifies the element under the point (completes on main).
    @MainActor static func inspect(_ point: CGPoint, completion: @escaping @MainActor @Sendable (TargetKind) -> Void) {
        inspectTarget(point) { kind, _ in completion(kind) }
    }

    @MainActor static func inspectTarget(_ point: CGPoint, completion: @escaping @MainActor @Sendable (TargetKind, MagneticTarget?) -> Void) {
        // Do not AX-hit-test our own SwiftUI windows from the worker queue. The
        // query itself can enter SwiftUI/AppKit off-main and hang the UI before
        // accessibilityVerdict's PID check ever runs.
        if let window = ownWindow(at: point) {
            let kind: TargetKind
            if isInteractive(window) || cursorLooksClickable() {
                kind = PointerTarget.isDoubleClickTarget(in: window, atCGPoint: point)
                    ? .doubleClickTarget
                    : .singleActionControl
            } else {
                kind = .notClickable
            }
            DispatchQueue.main.async {
                Task { @MainActor in completion(kind, nil) }
            }
            return
        }
        queue.async {
            var target: MagneticTarget?
            let verdict = accessibilityVerdict(at: point, magnet: &target)
            let magnet = target
            Task { @MainActor in
                if let verdict {
                    completion(verdict, magnet)
                } else {
                    completion(cursorLooksClickable() ? .singleActionControl : .notClickable, nil)
                }
            }
        }
    }

    /// Classifies target when Accessibility knows; nil when it can't tell (or it's our own app).
    private static func accessibilityVerdict(at point: CGPoint, magnet: inout MagneticTarget?) -> TargetKind? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.15)

        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        if pid == getpid() { return nil }
        let isFinder = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder"

        for depth in 0..<4 {
            let role = string(element, kAXRoleAttribute) ?? ""
            if boundaryRoles.contains(role) { break }
            if ["AXButton", "AXCheckBox", "AXLink", "AXRadioButton", "AXTab", "AXTabButton", "AXDockItem", "AXIcon"].contains(role) {
                magnet = magneticTarget(element)
            }
            if singleActionRoles.contains(role) { return .singleActionControl }
            if (role == "AXRow" || role == "AXOutlineRow"), isRowSized(element) { return .doubleClickTarget }
            if doubleClickRoles.contains(role), isCompact(element) { return .doubleClickTarget }
            if role == "AXTextField" {
                return isFinder ? .doubleClickTarget : .singleActionControl
            }
            if isFinder, depth <= 2,
               role == "AXImage" || role == "AXGroup" || role == "AXLayoutItem"
                   || role == "AXTextField" || role == "AXStaticText",
               isCompact(element) {
                return .doubleClickTarget
            }
            // Generic "pressable" elements only count when they're near the hit point
            // and button-sized: web/Electron apps often make whole panels pressable,
            // and resting on text in those must not click.
            if depth <= 2, supportsPress(element), isCompact(element) {
                return (isFinder || role == "AXGroup") ? .doubleClickTarget : .singleActionControl
            }
            guard let parent = parent(of: element) else { break }
            element = parent
        }
        return .notClickable
    }

    /// Roughly button/link/card sized, not a panel or a list.
    private static func isCompact(_ element: AXUIElement) -> Bool {
        guard let size = elementSize(element) else { return false }
        return size.width <= 600 && size.height <= 240 && size.width * size.height <= 90_000
    }

    /// Finder/browser list rows can span the window width while staying shallow vertically.
    private static func isRowSized(_ element: AXUIElement) -> Bool {
        guard let size = elementSize(element) else { return false }
        return size.width > 0 && size.width <= 2400 && size.height > 0 && size.height <= 120
    }

    private static func magneticTarget(_ element: AXUIElement) -> MagneticTarget? {
        var value: CFTypeRef?
        var origin = CGPoint.zero
        guard let size = elementSize(element),
              AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgPoint, &origin) else { return nil }
        return MagneticTarget(origin: Vec2(origin.x, origin.y), size: Vec2(size.width, size.height))
    }

    private static func elementSize(_ element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    /// Debug description of the element chain at a point, e.g. "AXButton[press] < AXGroup".
    @MainActor static func describe(_ point: CGPoint) -> String {
        if let window = ownWindow(at: point) {
            return "HeadPilot: own window (\(window.title)); AX query skipped"
        }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.15)
        var hit: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit)
        guard err == .success, var element = hit else { return "no element (\(err.rawValue))" }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
        var parts: [String] = []
        for _ in 0..<5 {
            let role = string(element, kAXRoleAttribute) ?? "?"
            parts.append(role + (supportsPress(element) ? (isCompact(element) ? "[press]" : "[press,large]") : ""))
            guard let parent = parent(of: element) else { break }
            element = parent
        }
        return app + ": " + parts.joined(separator: " < ")
    }

    private static func supportsPress(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success,
              let actions = names as? [String] else { return false }
        return actions.contains("AXPress")
    }

    private static func parent(of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// Resolve the actual mouse target, not just a rectangle: another app may
    /// cover our window. Mouse-transparent overlays are skipped by AppKit.
    @MainActor private static func ownWindow(at point: CGPoint) -> NSWindow? {
        let cocoa = ScreenGeometry.cocoaPoint(from: point)
        let number = NSWindow.windowNumber(at: cocoa, belowWindowWithWindowNumber: 0)
        return NSApp.window(withWindowNumber: number)
    }

    /// Preserve our interactive windows without querying our own AX tree.
    @MainActor private static func isInteractive(_ window: NSWindow) -> Bool {
        let titles: Set<String> = ["HeadPilot", "HeadPilot Settings", "Welcome to HeadPilot", UpdateView.windowTitle]
        return window.isVisible && titles.contains(window.title)
    }

    /// The system pointer turns into a pointing hand over links and many custom buttons
    /// (web pages, Electron apps) even when they're invisible to Accessibility.
    @MainActor private static func cursorLooksClickable() -> Bool {
        guard let current = NSCursor.currentSystem else { return false }
        let hand = NSCursor.pointingHand
        return current.hotSpot == hand.hotSpot && current.image.size == hand.image.size
    }
}
