import Foundation

/// What the accessibility hit test found at a resting pointer.
public enum HoverTarget: Equatable, Sendable {
    case notClickable
    case singleActionControl
    case doubleClickTarget

    public var isClickable: Bool { self != .notClickable }
}

extension AppSettings {
    public var hoverEnabled: Bool { dwell.enabled && actions[.dwell] != .none }
    public var nodRightClickEnabled: Bool { smartAssist.nodUpToRightClick && actions[.nod] == .leftClick }
    public var nodDoubleClickEnabled: Bool { smartAssist.holdStillDoubleClick && actions[.nod] == .leftClick }

    /// Leave time to react to the hover selection before showing the 2× badge.
    public var effectiveDoubleClickHoldDuration: TimeInterval {
        let hold = smartAssist.doubleClickHoldDuration
        return hoverEnabled ? max(hold, dwell.duration + 0.9) : hold
    }
}

/// Coordinates one asynchronous target inspection per resting spot with both
/// click timers. The app owns the hit test, overlay and synthetic mouse events.
public struct HoverTracker: Sendable {
    public struct Update: Sendable {
        public var probeID: Int?
        public var dwellProgress: Double?
        public var doubleClickProgress: Double?
        public var fireHover = false
    }

    private var dwell = DwellDetector()
    private var stability = StabilityDoubleClickTracker()
    private var pendingProbe: (id: Int, position: Vec2)?
    private var target: HoverTarget?
    private var inspectedAt: Vec2?
    private var interrupted = false
    public private(set) var magnet: MagneticTarget?
    private var slowRest = false
    private var aimAnchor: Vec2?
    private var lastHover: Vec2?

    public var overClickable: Bool { target?.isClickable == true }
    /// Used only for precision damping. Never authorizes a hover or double-click.
    public var nearClickable: Bool { aimAnchor != nil }
    public var doubleClickArmed: Bool { stability.isArmed }

    public init() {}

    public mutating func reset() {
        dwell.reset()
        inspectedAt = nil
        interrupted = false
        stability.reset()
        pendingProbe = nil
        target = nil
        magnet = nil
        slowRest = false
        aimAnchor = nil
        lastHover = nil
    }

    /// Interrupt an unfinished hover while preserving a confirmed 2× nod.
    public mutating func cancelDwell() { dwell.cancelRest() }

    /// A motion spike needs a new full rest, not permanent disarming.
    /// Keep the confirmed badge available throughout an intentional nod.
    public mutating func interruptRest() {
        interrupted = true
        if !stability.isArmed { stability.reset() }
    }

    public mutating func resolve(_ result: HoverTarget, for probeID: Int, magnet: MagneticTarget? = nil) {
        guard let probe = pendingProbe, probe.id == probeID else { return }
        pendingProbe = nil
        inspectedAt = probe.position
        self.magnet = result.isClickable && magnet?.contains(probe.position) == true ? magnet : nil
        target = result
        aimAnchor = result.isClickable ? probe.position : nil
        if result != .doubleClickTarget { stability.reset() }
    }

    public mutating func update(position: Vec2, now: TimeInterval, settings: AppSettings) -> Update {
        var output = Update()
        let hover = settings.hoverEnabled
        let doubleClick = settings.nodDoubleClickEnabled
        let needsProbe = (hover && settings.dwell.smart) || doubleClick || settings.smartAssist.precisionAim || settings.smartAssist.magneticTargets
        guard hover || needsProbe else {
            reset()
            return output
        }

        if interrupted {
            dwell.restartRest(at: now)
            interrupted = false
        }
        dwell.settings = settings.dwell
        if let anchor = dwell.anchorPosition {
            let distance = position.distance(to: anchor)
            if distance > settings.dwell.radius { slowRest = false }
            else if settings.interaction.adaptiveHover && distance > settings.dwell.radius * 0.5 {
                slowRest = true
            }
        }
        if slowRest { dwell.settings.duration *= 1.4 }
        let previousAnchor = dwell.anchorID
        // A probe just outside a small button used to poison the entire
        // 16-point radius, even after the user steered onto the control.
        if target == .notClickable, let inspectedAt, position.distance(to: inspectedAt) > 5,
           let anchor = dwell.anchorPosition, position.distance(to: anchor) <= settings.dwell.radius {
            dwell.retarget(position, time: now)
            stability.reset()
            slowRest = false
        }
        let rest = dwell.update(position: position, time: now)
        if dwell.anchorID != previousAnchor {
            target = nil
            inspectedAt = nil
            magnet = nil
            pendingProbe = nil
        }
        if let magnet, !magnet.contains(position) {
            self.magnet = nil
            target = .notClickable
            inspectedAt = position
            stability.reset()
        }
        // A long or disabled hover timer mustn't delay an independent 2× hold.
        let probeDelay = min(0.16, settings.dwell.duration * DwellDetector.revealFraction)
        if needsProbe, target == nil, pendingProbe == nil, now - dwell.anchorTime >= probeDelay {
            pendingProbe = (dwell.anchorID, position)
            output.probeID = dwell.anchorID
        }

        // Keep fine motion steady across small anchor changes while the next
        // hit test is pending. The click target was invalidated immediately above.
        let nearbyRadius = max(settings.dwell.radius, 24)
        if let aimAnchor, position.distance(to: aimAnchor) > nearbyRadius {
            self.aimAnchor = nil
        }
        // Small post-click drift mustn't select the same item twice.
        if let lastHover, position.distance(to: lastHover) > nearbyRadius {
            self.lastHover = nil
        }
        if hover, lastHover == nil, !settings.dwell.smart || overClickable {
            output.dwellProgress = rest.progress
            output.fireHover = rest.fired
            if rest.fired { lastHover = position }
        }

        let charge = stability.update(
            position: dwell.anchorPosition ?? position, now: now, holdDuration: hover ? max(settings.effectiveDoubleClickHoldDuration, dwell.settings.duration + 0.9) : settings.effectiveDoubleClickHoldDuration,
            radius: settings.dwell.radius, enabled: doubleClick,
            targetConfirmed: target == .doubleClickTarget
        )
        if output.dwellProgress == nil { output.doubleClickProgress = charge.progress }
        return output
    }

    /// Allow a brief excursion during a nod only if it lands back on the armed item.
    public mutating func consumeDoubleClick(at point: Vec2, now: TimeInterval) -> Bool {
        stability.consumeNodUpgradeIfArmed(at: point, now: now, tolerance: dwell.settings.radius)
    }
}
