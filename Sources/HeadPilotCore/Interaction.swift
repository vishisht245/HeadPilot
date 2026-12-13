import Foundation

public enum AppProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard = "Standard"
    case browse = "Browse"
    case precision = "Precision"
    case reading = "Reading"
    case media = "Media"
    case focus = "Focus"
    public var id: String { rawValue }

    public var detail: String {
        switch self {
        case .standard: "Use your regular settings."
        case .browse: "Tilt for Back and Forward. The menu offers page navigation."
        case .precision: "Slower pointing with no magnetic pull. The menu offers zoom."
        case .reading: "No hover click or hold-to-double-click. Optional edge scrolling."
        case .media: "Tilt to skip tracks. The menu offers playback controls."
        case .focus: "No hover click or hold-to-double-click. Slower pointing for editing."
        }
    }

    public func applying(to base: AppSettings) -> AppSettings {
        var result = base
        switch self {
        case .standard: break
        case .precision:
            result.pointer.sensitivity *= 0.6
            result.smartAssist.magneticTargets = false
        case .reading: result.interaction.readingMode = true
        case .focus:
            result.pointer.sensitivity *= 0.8
            result.dwell.enabled = false
            result.smartAssist.holdStillDoubleClick = false
        case .browse, .media:
            result.actions[.tiltLeft] = self == .browse ? .back : .previousTrack
            result.actions[.tiltRight] = self == .browse ? .forward : .nextTrack
        }
        if result.interaction.readingMode || result.interaction.restMenu {
            result.dwell.enabled = false
            result.smartAssist.holdStillDoubleClick = false
        }
        if result.interaction.doubleNod { result.smartAssist.holdStillDoubleClick = false }
        return result
    }

    public var menuActions: [PointerAction] {
        switch self {
        case .browse: [.back, .toggleScrollMode, .forward]
        case .media: [.previousTrack, .playPause, .nextTrack]
        case .precision, .reading, .focus: [.zoomOut, .toggleScrollMode, .zoomIn]
        case .standard: [.missionControl, .toggleScrollMode, .recenter]
        }
    }
}

public struct InteractionSettings: Codable, Equatable, Sendable {
    public var doubleNod = false
    public var restMenu = false
    public var readingMode = false
    public var edgeScroll = false
    public var adaptiveHover = false
    public var idlePause = false
    public var modifierTools = false
    public var shortcutName = ""
    public var profiles: [String: AppProfile] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        doubleNod = c.value(.doubleNod, default: false)
        restMenu = c.value(.restMenu, default: false)
        readingMode = c.value(.readingMode, default: false)
        edgeScroll = c.value(.edgeScroll, default: false)
        adaptiveHover = c.value(.adaptiveHover, default: false)
        idlePause = c.value(.idlePause, default: false)
        modifierTools = c.value(.modifierTools, default: false)
        shortcutName = c.value(.shortcutName, default: "")
        let bindings = c.value(.profiles, default: [String: String]())
        profiles = bindings.compactMapValues(AppProfile.init(rawValue:))
    }
}

/// Mutually exclusive owners of the head and the resting pointer.
public enum MotionOwner: Equatable, Sendable {
    case calibration, menu, sleeping, clutch, modifiers, typing, drag, scroll, pointer

    public static func resolve(calibrating: Bool, menu: Bool, sleeping: Bool, typing: Bool,
                               dragging: Bool, scrolling: Bool, modifiers: HoldModifiers,
                               tools: Bool) -> Self {
        if calibrating { return .calibration }
        if menu { return .menu }
        if sleeping { return .sleeping }
        if tools && modifiers == [.control, .shift] { return .clutch }
        if dragging { return .drag }
        if !modifiers.isEmpty { return .modifiers }
        if typing { return .typing }
        if scrolling { return .scroll }
        return .pointer
    }

    public func allowedGestures(_ actions: ActionMap) -> Set<HeadGesture> {
        switch self {
        case .pointer: actions.enabledHeadGestures
        case .scroll: Set(actions.enabledHeadGestures.filter {
            $0 != .nod && [.toggleScrollMode, .toggleTracking].contains(actions[Trigger($0)])
        })
        default: []
        }
    }
}

/// Uses angles, not cursor motion, so menu selections never move the pointer.
public struct DirectionMenu: Sendable {
    public enum Choice: Int, Sendable { case left, up, right, cancel }
    public private(set) var choice: Choice?
    public private(set) var progress = 0.0
    private let start: MotionSample
    private var since = 0.0
    public init(start: MotionSample) { self.start = start }

    public mutating func update(_ sample: MotionSample) -> Choice? {
        if sample.timestamp - start.timestamp >= 8 { return .cancel }
        let x = -AngleMath.degrees(AngleMath.wrappedDelta(sample.yaw, start.yaw))
        let y = AngleMath.degrees(sample.pitch - start.pitch)
        let next: Choice?
        if y <= -5 { return .cancel }
        if abs(x) >= 6 && abs(x) > abs(y) * 1.4 { next = x < 0 ? .left : .right }
        else if y >= 6 && y > abs(x) * 1.4 { next = .up }
        else { next = nil }
        if next != choice { since = sample.timestamp }
        choice = next
        progress = next == nil ? 0 : min(1, (sample.timestamp - since) / 0.45)
        return progress >= 1 ? next : nil
    }
}

/// A stationary pointer can open the menu only after deliberate travel.
/// It must move again after selection or cancellation before it can reopen.
public struct RestMenuTrigger: Sendable {
    private var anchor: Vec2?
    private var since: Double?
    public init() {}
    public mutating func cancelCountdown() { since = nil }
    public mutating func update(position: Vec2, now: Double, radius: Double) -> Bool {
        defer { if anchor == nil { anchor = position } }
        guard let anchor else { return false }
        if position.distance(to: anchor) > radius {
            self.anchor = position
            since = now
        }
        guard let since, now - since >= 3 else { return false }
        self.since = nil
        return true
    }
}

public struct IdlePause: Sendable {
    private var anchor: MotionSample?
    public private(set) var paused = false
    public init() {}
    public mutating func update(_ sample: MotionSample) -> Bool {
        guard let anchor else { self.anchor = sample; return false }
        let delta = max(abs(AngleMath.wrappedDelta(sample.yaw, anchor.yaw)),
                        abs(sample.pitch - anchor.pitch), abs(sample.roll - anchor.roll))
        if AngleMath.degrees(delta) > (paused ? 3 : 1.5) {
            self.anchor = sample
            paused = false
        } else if sample.timestamp - anchor.timestamp >= 45 { paused = true }
        return paused
    }
}

public struct EdgeScroller: Sendable {
    private var entered = 0.0
    private var direction = 0
    public init() {}
    public mutating func velocity(y: Double, height: Double, now: Double) -> Double {
        let next = y < 14 ? 1 : (y >= height - 14 ? -1 : 0)
        if next != direction { direction = next; entered = now }
        return now - entered >= 0.65 ? Double(direction) * 105 : 0
    }
}

/// A shortcut, calibration or menu can finish while the head is moving.
/// Require a new settled pose before any automatic interaction.
public struct ReleaseGuard: Sendable {
    private var quietSince: Double?
    public private(set) var waiting = false
    public init() {}
    public mutating func engage() { waiting = true; quietSince = nil }
    public mutating func update(rates: AngularRates?, now: Double) {
        guard waiting, let rates else { return }
        guard max(abs(rates.pitch), abs(rates.yaw), abs(rates.roll)) < 12 else {
            quietSince = nil
            return
        }
        quietSince = quietSince ?? now
        if now - (quietSince ?? now) >= 0.20 { waiting = false }
    }
}
