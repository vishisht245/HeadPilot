import Foundation

/// Wait briefly after each recognized action so a second one counts as a conflict.
public struct GestureCheck: Sendable {
    public enum Scope: String, Sendable {
        case all = "1"
        case shake
        case pitch
    }

    public enum Step: String, Sendable {
        case ready = "Face the screen and relax"
        case nod = "Nod down once"
        case hold = "Lower your chin and hold"
        case up = "Flick your chin up once"
        case hover = "Keep your head still"
        case left = "Tilt toward your left shoulder"
        case right = "Tilt toward your right shoulder"
        case shake = "Shake your head side to side"
        case done = "Gesture check complete"

        public var duration: Double {
            switch self {
            case .ready: 7
            case .hold: 12
            case .done: 5
            default: 9
            }
        }
    }

    public private(set) var step = Step.ready
    public private(set) var passed = 0
    public private(set) var missed = 0
    public private(set) var conflicts = 0
    public private(set) var actions = 0
    public private(set) var held = false
    public private(set) var result: String?
    public private(set) var startedAt: Double
    public private(set) var finished = false
    public private(set) var waitingForCenter = false
    public var returning: Bool { matchedAt != nil || waitingForCenter }
    private var matchedAt: Double?
    private var unexpected = false
    private var remaining: [Step] = []
    private let settings: AppSettings

    public init(now: Double, settings: AppSettings, scope: Scope = .all) {
        startedAt = now
        self.settings = settings
        if scope == .shake {
            remaining = [.shake, .done]
            return
        }
        if scope == .all, settings.actions[.nod] != .none { remaining.append(.nod) }
        remaining.append(.hold)
        if settings.nodRightClickEnabled { remaining.append(.up) }
        if scope == .pitch {
            remaining.append(.done)
            return
        }
        if settings.hoverEnabled { remaining.append(.hover) }
        if settings.actions[.tiltLeft] != .none { remaining.append(.left) }
        if settings.actions[.tiltRight] != .none { remaining.append(.right) }
        if settings.actions[.shake] != .none { remaining.append(.shake) }
        remaining.append(.done)
    }

    public var instruction: String {
        if step == .done { return "\(passed) passed   ·   \(missed) missed   ·   \(conflicts) unexpected" }
        if unexpected { return "Unexpected action. Face forward and relax." }
        if waitingForCenter { return "Keep still for a moment before the next step." }
        if matchedAt != nil { return "Detected. Rest here until the next prompt." }
        switch step {
        case .ready: return "Follow each prompt. Desktop actions are paused."
        case .nod: return "Dip at least \(degrees(settings.gestures.nodAmplitude)) and come straight back."
        case .hold: return held ? "Hold detected. Lift your chin and settle." : "Wait for the signal before lifting your chin."
        case .up: return "Lift at least \(degrees(settings.gestures.upwardNodAmplitude)) and come straight back."
        case .hover: return "Look straight ahead. No need to aim or turn."
        case .left, .right: return "Keep facing forward and hold the lean briefly."
        case .shake: return "Turn left, right, left, right. Keep your ears level."
        case .done: return ""
        }
    }

    private func degrees(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2))) + "°"
    }

    public mutating func record(trigger: Trigger, action: PointerAction, upward: Bool, now: Double) {
        guard step != .ready, step != .done else { return }
        actions += 1
        let matches: Bool
        switch step {
        case .nod: matches = trigger == .nod && !upward && action == settings.actions[.nod]
        case .up: matches = trigger == .nod && upward && action == .rightClick
        case .hover: matches = trigger == .dwell && action == settings.actions[.dwell]
        case .left: matches = trigger == .tiltLeft
        case .right: matches = trigger == .tiltRight
        case .shake: matches = trigger == .shake
        default: matches = false
        }
        result = action.displayName
        if !matches || actions > 1 { unexpected = true }
        if matchedAt == nil { matchedAt = now }
    }

    public mutating func update(now: Double, chinHeld: Bool, settled: Bool = true) {
        guard !finished else { return }
        if step == .hold {
            if chinHeld { held = true }
            if held && !chinHeld && matchedAt == nil {
                matchedAt = now
                result = "Released without clicking"
            }
        }
        if let matchedAt {
            guard now - matchedAt >= 1.5 else { return }
        } else if now - startedAt < step.duration { return }
        if step == .done { finished = true; return }
        // Never ask for the next gesture while the previous hold, tilt or
        // follow-through is still active. Keep counting unexpected actions.
        waitingForCenter = chinHeld || !settled
        guard !waitingForCenter else { return }
        if step != .ready {
            if unexpected { conflicts += 1 }
            else if matchedAt == nil { missed += 1 }
            else { passed += 1 }
        }
        step = remaining.removeFirst()
        held = false
        matchedAt = nil
        result = nil
        actions = 0
        unexpected = false
        startedAt = now
    }
}
