import Foundation

/// Something the user does with their headphones or pointer.
public enum Trigger: String, Codable, CaseIterable, Identifiable, Sendable {
    case stemSingle, stemDouble, stemTriple
    case nod, shake, tiltLeft, tiltRight
    case dwell

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .stemSingle: "Single tap / button press"
        case .stemDouble: "Double tap / button press"
        case .stemTriple: "Triple tap / button press"
        case .nod: "Nod"
        case .shake: "Shake head"
        case .tiltLeft: "Tilt head left"
        case .tiltRight: "Tilt head right"
        case .dwell: "Hover (rest pointer)"
        }
    }

    public var isStem: Bool { self == .stemSingle || self == .stemDouble || self == .stemTriple }

    public var headGesture: HeadGesture? {
        switch self {
        case .nod: .nod
        case .shake: .shake
        case .tiltLeft: .tiltLeft
        case .tiltRight: .tiltRight
        default: nil
        }
    }

    public init(_ gesture: HeadGesture) {
        switch gesture {
        case .nod: self = .nod
        case .shake: self = .shake
        case .tiltLeft: self = .tiltLeft
        case .tiltRight: self = .tiltRight
        }
    }
}

/// What HeadPilot does in response to a trigger or hold-key gesture.
public enum PointerAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case leftClick, rightClick, doubleClick, middleClick
    case toggleDrag
    case toggleScrollMode
    case toggleTracking
    case recenter
    case missionControl, appWindows, previousSpace, nextSpace
    case back, forward
    case screenshot, screenshotSelection
    case playPause, nextTrack, previousTrack
    case volumeUp, volumeDown, mute
    case zoomIn, zoomOut, runShortcut

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "Do nothing"
        case .leftClick: "Left click"
        case .rightClick: "Right click"
        case .doubleClick: "Double click"
        case .middleClick: "Middle click"
        case .toggleDrag: "Start / drop drag"
        case .toggleScrollMode: "Toggle scroll mode"
        case .toggleTracking: "Pause / resume tracking"
        case .recenter: "Recenter cursor"
        case .missionControl: "Mission Control"
        case .appWindows: "App windows"
        case .previousSpace: "Previous Space"
        case .nextSpace: "Next Space"
        case .back: "Back (⌘[)"
        case .forward: "Forward (⌘])"
        case .screenshot: "Screenshot toolbar (⌘⇧5)"
        case .screenshotSelection: "Capture selection (⌘⇧4)"
        case .playPause: "Play / pause"
        case .nextTrack: "Next track"
        case .previousTrack: "Previous track"
        case .volumeUp: "Volume up"
        case .volumeDown: "Volume down"
        case .mute: "Mute / unmute"
        case .runShortcut: "Run macOS Shortcut"
        case .zoomIn: "Zoom in (⌘+)"
        case .zoomOut: "Zoom out (⌘-)"
        }
    }

    /// Actions that put a mouse button event on screen.
    public var isClick: Bool {
        switch self {
        case .leftClick, .rightClick, .doubleClick, .middleClick, .toggleDrag: true
        default: false
        }
    }

    /// Actions that synthesize media playback keys.
    public var isMediaKey: Bool {
        switch self {
        case .playPause, .nextTrack, .previousTrack, .volumeUp, .volumeDown, .mute: true
        default: false
        }
    }

    /// Grouping for menus and pickers.
    public static let groups: [(title: String, actions: [PointerAction])] = [
        ("", [.none]),
        ("Mouse", [.leftClick, .rightClick, .doubleClick, .middleClick, .toggleDrag]),
        ("HeadPilot", [.toggleScrollMode, .toggleTracking, .recenter, .runShortcut]),
        ("Media & Audio", [.playPause, .nextTrack, .previousTrack, .volumeUp, .volumeDown, .mute]),
        ("System & Navigation", [.missionControl, .appWindows, .previousSpace, .nextSpace, .back, .forward, .screenshot, .screenshotSelection, .zoomIn, .zoomOut]),
    ]
}

/// Trigger → action bindings. Unknown or missing entries fall back to defaults.
public struct ActionMap: Codable, Equatable, Sendable {
    public static let defaults: [Trigger: PointerAction] = [
        .stemSingle: .leftClick,
        .stemDouble: .rightClick,
        .stemTriple: .toggleScrollMode,
        .nod: .leftClick,
        .shake: .toggleTracking,
        .tiltLeft: .previousTrack,
        .tiltRight: .nextTrack,
        .dwell: .leftClick,
    ]

    private var bindings: [Trigger: PointerAction]

    public init() { bindings = Self.defaults }

    public subscript(trigger: Trigger) -> PointerAction {
        get { bindings[trigger] ?? Self.defaults[trigger] ?? .none }
        set { bindings[trigger] = newValue }
    }

    /// Head gestures that should be detected at all (bound to something).
    public var enabledHeadGestures: Set<HeadGesture> {
        Set(Trigger.allCases.compactMap { t in
            guard let g = t.headGesture, self[t] != .none else { return nil }
            return g
        })
    }

    public func triggers(for action: PointerAction) -> [Trigger] {
        Trigger.allCases.filter { self[$0] == action }
    }

    /// True if some head gesture can resume tracking while paused.
    public var headGestureCanToggleTracking: Bool {
        triggers(for: .toggleTracking).contains { $0.headGesture != nil }
    }

    /// True if some headphone button press can resume tracking while paused.
    public var stemCanToggleTracking: Bool {
        triggers(for: .toggleTracking).contains { $0.isStem }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode([String: String].self)
        var result = Self.defaults
        for (k, v) in raw {
            if let t = Trigger(rawValue: k), let a = PointerAction(rawValue: v) { result[t] = a }
        }
        bindings = result
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value.rawValue) }))
    }
}
