import Foundation

/// Dampens single-axis nod excursions and freezes post-gesture rebound velocity so
/// head clicks (single or double) stay glued to the target instead of throwing the cursor.
///
/// Gesture detection (`GestureDetector`) still receives raw unfiltered `MotionSample`s,
/// so detection responsiveness stays untouched while cursor drift is suppressed.
public struct NodNegationFilter: Sendable {
    static let impulsePitchRate: Double = 18.0
    static let armedPitchRate: Double = 10.0
    static let settledRate: Double = 14.0
    static let impulseWindow: TimeInterval = 0.16
    static let rampWindow: TimeInterval = 0.08
    static let reversalWindow: TimeInterval = 0.45
    static let maxPostGestureLock: TimeInterval = 0.40
    static let reboundLockDuration: TimeInterval = 0.28

    private var impulseStart: TimeInterval?
    private var impulseSign: Double = 0
    private var reboundUntil: TimeInterval = -.infinity
    private var postGestureLockUntil: TimeInterval = -.infinity
    private var awaitingGestureSettle = false

    public init() {}

    public mutating func reset() {
        impulseStart = nil
        impulseSign = 0
        reboundUntil = -.infinity
        postGestureLockUntil = -.infinity
        awaitingGestureSettle = false
    }

    /// Freezes pointer velocity after a gesture fires until head motion settles or times out.
    public mutating func notifyGestureFired(now: TimeInterval) {
        postGestureLockUntil = now + Self.maxPostGestureLock
        awaitingGestureSettle = true
        impulseStart = nil
        impulseSign = 0
    }

    public mutating func filter(
        rates: AngularRates,
        now: TimeInterval,
        enabled: Bool,
        armedForClick: Bool = false
    ) -> AngularRates {
        guard enabled else {
            reset()
            return rates
        }

        if awaitingGestureSettle {
            let speed = max(abs(rates.yaw), abs(rates.pitch))
            if now >= postGestureLockUntil || speed <= Self.settledRate {
                awaitingGestureSettle = false
                postGestureLockUntil = -.infinity
            } else {
                return AngularRates(timestamp: rates.timestamp, yaw: 0, pitch: 0, roll: 0)
            }
        }

        if now < reboundUntil {
            if abs(rates.pitch) <= Self.settledRate {
                reboundUntil = -.infinity
            } else {
                return AngularRates(timestamp: rates.timestamp, yaw: rates.yaw * 0.35, pitch: 0, roll: rates.roll)
            }
        }

        let mostlyVertical = abs(rates.yaw) <= max(8.0, abs(rates.pitch) * 0.42)
        let threshold = armedForClick ? Self.armedPitchRate : Self.impulsePitchRate
        let onsetScale = armedForClick ? 0.05 : 0.10

        if let start = impulseStart {
            let elapsed = now - start
            if elapsed <= Self.reversalWindow && (rates.pitch * impulseSign) < -6.0 {
                impulseStart = nil
                impulseSign = 0
                reboundUntil = now + Self.reboundLockDuration
                return AngularRates(timestamp: rates.timestamp, yaw: rates.yaw * 0.35, pitch: 0, roll: rates.roll)
            }
            // A sustained look mustn't start a fresh nod impulse every 0.45s.
            if abs(rates.pitch) < 7.0 || rates.pitch * impulseSign < 0 {
                impulseStart = nil
                impulseSign = 0
            } else if elapsed < Self.impulseWindow {
                return AngularRates(timestamp: rates.timestamp, yaw: rates.yaw, pitch: rates.pitch * onsetScale, roll: rates.roll)
            } else if elapsed < Self.impulseWindow + Self.rampWindow {
                let t = (elapsed - Self.impulseWindow) / Self.rampWindow
                let scale = onsetScale + (1.0 - onsetScale) * t
                return AngularRates(timestamp: rates.timestamp, yaw: rates.yaw, pitch: rates.pitch * scale, roll: rates.roll)
            }
        } else if abs(rates.pitch) >= threshold, mostlyVertical {
            impulseStart = now
            impulseSign = rates.pitch > 0 ? 1 : -1
            return AngularRates(timestamp: rates.timestamp, yaw: rates.yaw, pitch: rates.pitch * onsetScale, roll: rates.roll)
        }

        return rates
    }
}

/// Arms double-click when the pointer stays steady inside a small radius for `holdDuration` (e.g. 2s).
/// Keeps a brief grace window when a nod begins so normal nod micro-drift never disarms 2x before firing.
public struct StabilityDoubleClickTracker: Sendable {
    public struct State: Equatable, Sendable {
        /// Normalized 0...1 charge progress shown briefly before arming; nil while hidden or already armed.
        public var progress: Double?
        public var isArmed: Bool
    }

    static let nodLaunchGrace: TimeInterval = 0.90
    static let maxGraceExcursion: Double = 140.0

    private var anchor: Vec2?
    private var stableSince: TimeInterval = 0
    public private(set) var isArmed = false
    private var graceAnchor: Vec2?
    private var graceUntil: TimeInterval = -.infinity

    public init() {}

    public mutating func reset() {
        anchor = nil
        stableSince = 0
        isArmed = false
        graceAnchor = nil
        graceUntil = -.infinity
    }

    public mutating func update(
        position: Vec2,
        now: TimeInterval,
        holdDuration: TimeInterval,
        radius: Double,
        enabled: Bool,
        targetConfirmed: Bool = true
    ) -> State {
        guard enabled, holdDuration.isFinite, holdDuration >= 0.5, radius.isFinite, radius > 0 else {
            reset()
            return State(progress: nil, isArmed: false)
        }

        if let ga = graceAnchor, now > graceUntil || position.distance(to: ga) > Self.maxGraceExcursion {
            graceAnchor = nil
            graceUntil = -.infinity
        }

        guard let a = anchor else {
            anchor = position
            stableSince = now
            isArmed = false
            return State(progress: nil, isArmed: false)
        }

        if position.distance(to: a) > radius {
            anchor = position
            stableSince = now
            isArmed = false
            return State(progress: nil, isArmed: false)
        }

        // Count time spent waiting for the probe, but never arm (even invisibly)
        // or create a nod grace window without a confirmed target.
        guard targetConfirmed else {
            isArmed = false
            return State(progress: nil, isArmed: false)
        }

        let elapsed = max(0, now - stableSince)
        if elapsed >= holdDuration {
            isArmed = true
            graceAnchor = a
            graceUntil = now + Self.nodLaunchGrace
            return State(progress: nil, isArmed: true)
        }

        let revealAt = min(max(holdDuration * 0.45, 0.85), holdDuration * 0.8)
        guard elapsed >= revealAt else {
            return State(progress: nil, isArmed: false)
        }
        let progress = (elapsed - revealAt) / max(0.01, holdDuration - revealAt)
        return State(progress: min(max(progress, 0), 1), isArmed: false)
    }

    /// Returns true if a nod landing at `settledPoint` should upgrade from single-click to double-click,
    /// covering both currently-armed state and the brief grace window after nod onset shifted the cursor.
    public mutating func consumeNodUpgradeIfArmed(
        at settledPoint: Vec2,
        now: TimeInterval,
        tolerance: Double = 40.0
    ) -> Bool {
        // The grace anchor is refreshed on every armed frame. Check the restored
        // position even if the pointer hasn't left the visible badge yet.
        if let ga = graceAnchor, now <= graceUntil, settledPoint.distance(to: ga) <= tolerance {
            consume(at: now)
            return true
        }
        return false
    }

    /// Consumes the armed state after a click fires and restarts stability from now.
    public mutating func consume(at now: TimeInterval) {
        isArmed = false
        graceAnchor = nil
        graceUntil = -.infinity
        stableSince = now
    }
}

/// HID packets carry arrival times. A delayed reading followed closely by the
/// next one can turn a steady small movement into a large velocity spike.
/// Average displacement over both intervals *before* dead zone and acceleration.
public struct PrecisionRateFilter: Sendable {
    private var previous: (rates: AngularRates, dt: TimeInterval)?

    public init() {}

    public mutating func reset() { previous = nil }

    public mutating func filter(_ rates: AngularRates, dt: TimeInterval) -> AngularRates {
        guard dt >= MotionDifferentiator.minInterval, dt <= PointerSmoother.staleAfter else {
            reset()
            return rates
        }
        defer { previous = (rates, dt) }
        guard let previous else { return rates }

        func steady(_ current: Double, _ last: Double) -> Double {
            // Don't drag an old movement into a stop, reversal or new turn.
            guard current * last > 0 else { return current }
            let mean = (last * previous.dt + current * dt) / (previous.dt + dt)
            // Fade back to raw input for deliberate, faster travel.
            let rawWeight = min(max((abs(mean) - SmartPointerAssist.fullSpeedThreshold) / 6, 0), 1)
            return mean + (current - mean) * rawWeight
        }

        return AngularRates(
            timestamp: rates.timestamp,
            yaw: steady(rates.yaw, previous.rates.yaw),
            pitch: steady(rates.pitch, previous.rates.pitch),
            roll: rates.roll
        )
    }
}

/// Applies smooth micro-aim damping below 14°/s and gentle target magnetism over clickable controls
/// without slowing down fast multi-display head turns.
public enum SmartPointerAssist {
    static let lowSpeedThreshold: Double = 3.0
    static let fullSpeedThreshold: Double = 14.0
    static let lowSpeedMinimumFactor: Double = 0.55
    static let targetMagnetFactor: Double = 0.78

    public static func precisionFactor(peakRate: Double, overClickable: Bool, enabled: Bool) -> Double {
        guard enabled, peakRate.isFinite else { return 1.0 }
        let absRate = abs(peakRate)
        let factor: Double
        if absRate <= lowSpeedThreshold {
            factor = lowSpeedMinimumFactor
        } else if absRate >= fullSpeedThreshold {
            factor = 1.0
        } else {
            let t = (absRate - lowSpeedThreshold) / (fullSpeedThreshold - lowSpeedThreshold)
            let smooth = t * t * (3 - 2 * t)
            factor = lowSpeedMinimumFactor + (1.0 - lowSpeedMinimumFactor) * smooth
        }
        if overClickable && absRate < 20.0 {
            return factor * targetMagnetFactor
        }
        return factor
    }

    public static func adjustedVelocity(
        _ velocity: Vec2,
        rates: AngularRates,
        overClickable: Bool,
        enabled: Bool
    ) -> Vec2 {
        let factor = precisionFactor(
            peakRate: max(abs(rates.yaw), abs(rates.pitch)),
            overClickable: overClickable,
            enabled: enabled
        )
        return velocity * factor
    }
}
