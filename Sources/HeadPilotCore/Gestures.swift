import Foundation

public enum HeadGesture: String, Sendable, CaseIterable {
    case nod, shake, tiltLeft, tiltRight
}

public struct GestureEvent: Equatable, Sendable {
    public let gesture: HeadGesture
    /// When the movement began (sample clock), used to undo the cursor drift it caused.
    public let startTime: TimeInterval
    public let time: TimeInterval
    /// Size of the movement in degrees (nod depth, shake swing, tilt angle).
    public let magnitude: Double
    /// True when a nod starts by pitching upward first rather than dipping down.
    public let isUpward: Bool

    public init(gesture: HeadGesture, startTime: TimeInterval, time: TimeInterval, magnitude: Double, isUpward: Bool = false) {
        self.gesture = gesture
        self.startTime = startTime
        self.time = time
        self.magnitude = magnitude
        self.isUpward = isUpward
    }
}

/// Detects deliberate head gestures from the head's *angle over time*.
///
/// Shape-based detection is far more reliable than speed thresholds: Bluetooth IMUs report
/// ~25–60 samples/s, so the peak speed of a natural nod is often missed, but its shape —
/// dip a few degrees, come back — always shows up.
///
/// - Nod: pitch leaves its starting angle by ≥ `nodAmplitude`, then returns most of
///   the way, within `nodWindow`, with little sideways motion. Either direction.
/// - Shake: yaw swings back and forth ≥ `shakeAmplitude` at least four times within
///   `shakeWindow`, with little vertical motion.
/// - Tilt: roll held beyond `tiltAngle` from the neutral posture for `tiltHold`.
///   Fires once, then re-arms when the head returns toward neutral.
public struct GestureDetector: Sendable {
    public var settings: GestureSettings

    private struct Pose {
        let t: TimeInterval
        let yaw: Double    // degrees, unwrapped (continuous)
        let pitch: Double  // degrees
    }

    private var pitchGuard = PitchGuard()
    public var chinHeld: Bool { pitchGuard.holding }
    public private(set) var suppressesRest = false
    public private(set) var tiltActive = false
    public var doubleNodMode = false
    /// When up and down have separate actions, an ambiguous lift must not
    /// fall through to the downward action.
    public var distinctNodDirections = false
    private var history: [Pose] = []
    // A transient roll during a yaw reversal discards a possible nod, but
    // only a committed tilt owns the movement and cancels a pending shake.
    private var shakeHistory: [Pose] = []
    private var lastRawYaw: Double?
    private var cooldownUntil: TimeInterval = -.infinity
    /// After a gesture fires, nothing re-arms until the head settles, so one nod or
    /// shake (including its follow-through) can never fire twice.
    private var awaitingStill = false
    private var stillSince: TimeInterval?
    private var rollBaseline: Double?
    private var tiltCandidate: (gesture: HeadGesture, since: TimeInterval, steady: MotionSample)?
    private var tiltLatched = false
    private var offNeutralSince: TimeInterval?

    /// A head held off-neutral this long is a new posture (or a stale baseline taken
    /// while the headphones were being put on), so it becomes the new neutral.
    static let reNeutralAfter: TimeInterval = 4
    /// A nod must come back at least this fraction of the way to where it started.
    static let nodReturnFraction = 0.65
    /// Movements slower than this (deg/s at their fastest) are deliberate pointing, not gestures.
    static let minNodSpeed = 30.0
    static let minShakeSpeed = 80.0
    /// Swings needed for a shake: left-right-left-right. Three can happen just by
    /// glancing left, then right, then back to the screen.
    static let shakeSwings = 4
    static let historySpan: TimeInterval = 1.5
    /// Head speed (deg/s) below which it counts as settled, and for how long.
    static let settledSpeed = 25.0
    static let settledFor: TimeInterval = 0.15

    public init(settings: GestureSettings = GestureSettings()) {
        self.settings = settings
    }

    /// Current roll relative to neutral, in degrees (for live display).
    public func relativeRoll(_ rollDegrees: Double) -> Double {
        guard let base = rollBaseline else { return 0 }
        return AngleMath.wrappedDeltaDegrees(rollDegrees, base)
    }

    public mutating func resetTiltBaseline(to rollDegrees: Double? = nil) {
        rollBaseline = rollDegrees
        offNeutralSince = nil
        tiltCandidate = nil
        tiltLatched = false
    }

    public mutating func resetPitchBaseline() {
        pitchGuard = PitchGuard()
    }

    public mutating func reset(preservingHold: Bool = false) {
        if !preservingHold || !pitchGuard.holding { pitchGuard = PitchGuard() }
        suppressesRest = false
        tiltActive = false
        history.removeAll()
        shakeHistory.removeAll()
        lastRawYaw = nil
        cooldownUntil = -.infinity
        awaitingStill = false
        stillSince = nil
        resetTiltBaseline()
    }

    /// Feed every motion sample (angles in radians, as CoreMotion reports them).
    public mutating func process(_ sample: MotionSample, enabled: Set<HeadGesture>) -> GestureEvent? {
        let t = sample.timestamp
        let rawYaw = AngleMath.degrees(sample.yaw)
        let pitch = AngleMath.degrees(sample.pitch)
        let roll = AngleMath.degrees(sample.roll)
        let tilt = updateTilt(sample, rollDegrees: roll, enabled: enabled)
        tiltActive = tiltCandidate != nil || tiltLatched || abs(relativeRoll(roll)) >= settings.tiltAngle * 0.8
        let turning = lastRawYaw.flatMap { last in history.last.map {
            abs(AngleMath.wrappedDeltaDegrees(rawYaw, last)) > 35 * max(0, t - $0.t)
        }} ?? false
        // Earbuds can report several degrees of pitch during a roll or yaw
        // movement. Do not let that secondary axis take ownership of the tilt.
        let sideways = history.last.map { last in
            let yaw = last.yaw + AngleMath.wrappedDeltaDegrees(rawYaw, lastRawYaw ?? rawYaw)
            return history.reversed().prefix { t - $0.t <= 0.4 }.contains {
                abs(yaw - $0.yaw) > max(6, abs(pitch - $0.pitch))
            }
        } ?? false
        let rolling = abs(relativeRoll(roll)) >= settings.tiltAngle * 0.55
        let wasHeld = chinHeld
        // Keep watching for a hold even while new gesture events are blocked.
        // A second dip can start before the previous nod has fully settled.
        if !chinHeld && (rolling || sideways) {
            resetPitchBaseline()
        } else {
            pitchGuard.update(pitch: pitch, time: t, amplitude: settings.nodAmplitude)
        }
        if wasHeld && !chinHeld {
            history.removeAll(keepingCapacity: true)
            lastRawYaw = nil
        }
        suppressesRest = pitchGuard.moving || chinHeld || tiltActive || rolling || turning || awaitingStill || t < cooldownUntil

        if enabled.contains(.shake), !awaitingStill, t >= cooldownUntil, !tiltLatched {
            if let last = shakeHistory.last, t <= last.t || t - last.t > MotionDifferentiator.maxInterval {
                shakeHistory.removeAll(keepingCapacity: true)
            }
            let yaw = shakeHistory.last.map { $0.yaw + AngleMath.wrappedDeltaDegrees(rawYaw, $0.yaw) } ?? rawYaw
            shakeHistory.append(Pose(t: t, yaw: yaw, pitch: pitch))
            shakeHistory.removeAll { t - $0.t > settings.shakeWindow }
            if let shake = detectShake(now: t) { return fire(shake) }
        } else {
            shakeHistory.removeAll(keepingCapacity: true)
        }

        // Reserve the tilt for one action. Pitch never supplies a second
        // click, even if the user dips while leaning to one side.
        if tiltActive {
            history.removeAll(keepingCapacity: true)
            lastRawYaw = nil
            if enabled.isEmpty {
                tiltCandidate = nil
                tiltLatched = true
            } else if let tilt, !awaitingStill {
                return fire(tilt)
            }
            return nil
        }

        // A hold-key shortcut owns this movement. Keep the roll readout live,
        // but don't let a completed volume or zoom gesture click on release.
        guard !enabled.isEmpty else {
            history.removeAll(keepingCapacity: true)
            lastRawYaw = nil
            tiltCandidate = nil
            stillSince = nil
            return nil
        }

        // Unwrap yaw so a turn across ±180° stays continuous; drop history after gaps.
        if let last = history.last, t - last.t > MotionDifferentiator.maxInterval || t <= last.t {
            history.removeAll()
            lastRawYaw = nil
        }
        let yaw: Double
        if let prev = lastRawYaw, let last = history.last {
            yaw = last.yaw + AngleMath.wrappedDeltaDegrees(rawYaw, prev)
        } else {
            yaw = rawYaw
        }
        lastRawYaw = rawYaw
        history.append(Pose(t: t, yaw: yaw, pitch: pitch))
        if let first = history.first, t - first.t > Self.historySpan {
            history.removeAll { t - $0.t > Self.historySpan }
        }

        if awaitingStill || t < cooldownUntil {
            let speed = history.count >= 2 ? peakSpeedBetween(history[history.count - 2], history[history.count - 1]) : 0
            if speed < Self.settledSpeed {
                stillSince = stillSince ?? t
                if t - (stillSince ?? t) >= (doubleNodMode ? 0.06 : Self.settledFor) {
                    awaitingStill = false
                }
            } else {
                awaitingStill = true
                stillSince = nil
            }
            // Keep one pose to measure the next sample's speed. A stroke made
            // during cooldown must never be replayed when the timer expires.
            history.removeFirst(history.count - 1)
            return nil
        }

        if !chinHeld, !rolling, !sideways, enabled.contains(.nod), let e = detectNod(now: t) { return fire(e) }

        return nil
    }

    private mutating func fire(_ event: GestureEvent) -> GestureEvent {
        suppressesRest = true
        shakeHistory.removeAll(keepingCapacity: true)
        if !chinHeld {
            resetPitchBaseline()
            // Compare follow-through with the original rest angle. Using the
            // peak of an upward flick would turn its return into a chin hold.
            if event.gesture == .nod, let origin = history.last(where: { $0.t == event.startTime }) {
                pitchGuard.update(pitch: origin.pitch, time: event.time, amplitude: settings.nodAmplitude)
            }
        }
        let pairing = doubleNodMode && event.gesture == .nod && !event.isUpward
        cooldownUntil = event.time + (pairing ? 0.12 : settings.cooldown)
        awaitingStill = true
        stillSince = nil
        tiltCandidate = nil
        return event
    }

    private func peakSpeedBetween(_ a: Pose, _ b: Pose) -> Double {
        guard b.t > a.t else { return 0 }
        return max(abs(b.pitch - a.pitch), abs(b.yaw - a.yaw)) / (b.t - a.t)
    }

    // MARK: Nod

    private func detectNod(now: TimeInterval) -> GestureEvent? {
        guard history.count >= 3, let current = history.last else { return nil }
        let lastIndex = history.count - 1

        // Prefer the last pose before the stroke. The oldest matching pose can
        // still be on the previous target when the user has just finished aiming.
        for j in (0..<(lastIndex - 1)).reversed() {
            let start = history[j]
            // A fast lift can come back into range on time but need another
            // few samples to slow down. Only the settling check gets extra time.
            let deadline = start.t + settings.nodWindow
            guard now <= deadline + (distinctNodDirections ? 0.20 : 0) else { break }
            // Do not pick a new origin halfway through the outward stroke.
            // It would report a shallow nod before the real return has completed.
            if j > 0 {
                let previous = history[j - 1]
                let incoming = start.pitch - previous.pitch
                let outgoing = history[j + 1].pitch - start.pitch
                if incoming * outgoing > 0 && abs(incoming) > (start.t - previous.t) * 18 { continue }
            }
            var extreme = 0.0
            var maxUp = 0.0
            var maxDown = 0.0
            var extremeIndex = j
            for k in (j + 1)..<lastIndex {
                let d = history[k].pitch - start.pitch
                if d > maxUp { maxUp = d }
                if d < maxDown { maxDown = d }
                if abs(d) > abs(extreme) { extreme = d; extremeIndex = k }
            }
            let depth = abs(extreme)
            guard depth >= settings.nodAmplitude, extremeIndex > j else { continue }

            let returnBand = depth * (1 - Self.nodReturnFraction)
            guard abs(current.pitch - start.pitch) <= returnBand else { continue }
            if now > deadline {
                guard distinctNodDirections, extreme > 0, history[extremeIndex...].contains(where: {
                    $0.t <= deadline && abs($0.pitch - start.pitch) <= returnBand
                }) else { continue }
            }

            let segment = history[j...lastIndex]
            let yawRange = (segment.map(\.yaw).max() ?? 0) - (segment.map(\.yaw).min() ?? 0)
            guard yawRange <= max(depth * 0.72, 3) else { continue }
            guard peakSpeed(segment, \.pitch) >= Self.minNodSpeed else { continue }

            let cleanUpward = extreme > 0
                && maxUp >= settings.upwardNodAmplitude
                && abs(maxDown) <= maxUp * 0.35
            if distinctNodDirections && extreme > 0 {
                guard cleanUpward else { continue }
                // A lift followed by lowering into a hold also crosses the
                // return threshold. Require the descent to slow or reverse
                // near the starting angle before committing a right-click.
                let previous = history[lastIndex - 1]
                guard previous.pitch - current.pitch <= Self.settledSpeed * (now - previous.t) else { continue }
                // A deep flick can overshoot slightly. Below the normal band
                // require a return toward center, never a stationary dip.
                if current.pitch < start.pitch - 4 {
                    guard current.pitch >= start.pitch - min(10, depth * 0.25),
                          current.pitch - start.pitch - maxDown >= 1.0 else { continue }
                }
            }
            return GestureEvent(gesture: .nod, startTime: start.t, time: now, magnitude: depth, isUpward: cleanUpward)
        }
        return nil
    }

    // MARK: Shake

    private func detectShake(now: TimeInterval) -> GestureEvent? {
        let window = shakeHistory
        guard window.count >= 4, let first = window.first else { return nil }

        var anchor = first.yaw
        var direction = 0
        var swings = 0
        var largest = 0.0
        for pose in window.dropFirst() {
            let d = pose.yaw - anchor
            switch direction {
            case 0:
                if abs(d) >= settings.shakeAmplitude {
                    direction = d > 0 ? 1 : -1
                    swings = 1
                    largest = abs(d)
                    anchor = pose.yaw
                }
            case 1:
                if pose.yaw > anchor { anchor = pose.yaw }
                else if anchor - pose.yaw >= settings.shakeAmplitude {
                    swings += 1; largest = max(largest, anchor - pose.yaw)
                    direction = -1; anchor = pose.yaw
                }
            default:
                if pose.yaw < anchor { anchor = pose.yaw }
                else if pose.yaw - anchor >= settings.shakeAmplitude {
                    swings += 1; largest = max(largest, pose.yaw - anchor)
                    direction = 1; anchor = pose.yaw
                }
            }
        }
        guard swings >= Self.shakeSwings else { return nil }

        let pitchRange = (window.map(\.pitch).max() ?? 0) - (window.map(\.pitch).min() ?? 0)
        // The first sample over a reversal threshold underestimates a wide
        // swing. Compare the two measured ranges over the same window.
        let yawRange = (window.map(\.yaw).max() ?? 0) - (window.map(\.yaw).min() ?? 0)
        guard pitchRange <= yawRange * 0.8 else { return nil }
        guard peakSpeed(window[...], \.yaw) >= Self.minShakeSpeed else { return nil }

        return GestureEvent(gesture: .shake, startTime: first.t, time: now, magnitude: largest)
    }

    private func peakSpeed(_ poses: ArraySlice<Pose>, _ axis: KeyPath<Pose, Double>) -> Double {
        var best = 0.0
        var previous: Pose?
        for p in poses {
            if let prev = previous, p.t > prev.t {
                best = max(best, abs(p[keyPath: axis] - prev[keyPath: axis]) / (p.t - prev.t))
            }
            previous = p
        }
        return best
    }

    // MARK: Tilt

    private mutating func updateTilt(_ sample: MotionSample, rollDegrees: Double, enabled: Set<HeadGesture>) -> GestureEvent? {
        let t = sample.timestamp
        guard let base = rollBaseline else {
            rollBaseline = rollDegrees
            return nil
        }
        let rel = AngleMath.wrappedDeltaDegrees(rollDegrees, base)

        if abs(rel) < settings.tiltAngle * 0.5 {
            // Near neutral: slowly follow posture changes and re-arm.
            rollBaseline = base + rel * 0.02
            tiltLatched = false
            tiltCandidate = nil
            offNeutralSince = nil
            return nil
        }

        // A long intentional tilt must not become a new baseline and fire
        // the opposite action when the user straightens. Recover a stale
        // startup pose only when the new angle is closer to upright.
        if let since = offNeutralSince {
            if t - since > Self.reNeutralAfter && (!tiltLatched || abs(rollDegrees) < abs(base)) {
                rollBaseline = rollDegrees
                offNeutralSince = nil
                tiltCandidate = nil
                tiltLatched = false
                return nil
            }
        } else {
            offNeutralSince = t
        }

        guard enabled.contains(.tiltLeft) || enabled.contains(.tiltRight), !tiltLatched else { return nil }

        guard abs(rel) >= settings.tiltAngle else {
            tiltCandidate = nil
            return nil
        }

        let gesture: HeadGesture = (rel > 0) != settings.swapTiltDirection ? .tiltRight : .tiltLeft
        guard let candidate = tiltCandidate, candidate.gesture == gesture else {
            tiltCandidate = (gesture, t, sample)
            return nil
        }
        // A turn can carry the ear past the tilt angle. Look for a brief
        // steady lean at the end, even when shake detection is turned off.
        let rest = candidate.steady
        let change = max(abs(AngleMath.wrappedDelta(sample.yaw, rest.yaw)),
                         abs(AngleMath.wrappedDelta(sample.pitch, rest.pitch)),
                         abs(AngleMath.wrappedDelta(sample.roll, rest.roll)))
        if change > AngleMath.radians(5) {
            tiltCandidate = (gesture, candidate.since, sample)
            return nil
        }
        guard t - candidate.since >= settings.tiltHold,
              t - rest.timestamp >= min(settings.tiltHold, 0.12) else { return nil }

        // A rapid full-width sweep can carry roll beyond the tilt threshold.
        // Wait for a steady lean before allowing it to skip a track.
        let recent = shakeHistory.filter { t - $0.t <= settings.tiltHold }
        if let low = recent.map(\.yaw).min(), let high = recent.map(\.yaw).max(),
           high - low > max(2 * settings.shakeAmplitude, 1.5 * abs(rel)) {
            tiltCandidate = (gesture, t, sample)
            return nil
        }

        tiltLatched = true
        tiltCandidate = nil
        // A lean started during cooldown stays consumed until the user
        // returns upright, even when the hold finishes after the deadline.
        guard enabled.contains(gesture), candidate.since >= cooldownUntil else { return nil }
        return GestureEvent(gesture: gesture, startTime: candidate.since, time: t, magnitude: abs(rel))
    }
}

/// Clicks when the cursor rests in one spot. Requires movement between clicks so a
/// stationary cursor never machine-guns.
public struct DwellDetector: Sendable {
    public var settings: DwellSettings

    private(set) var anchorTime: TimeInterval = 0
    private var armed = false

    /// Changes every time the pointer settles somewhere new, so the app can check
    /// (once per resting spot) whether what's under the pointer is clickable.
    public private(set) var anchorID = 0
    public private(set) var anchorPosition: Vec2?

    /// Fraction of the dwell before the progress ring appears (avoids flicker while moving).
    static let revealFraction = 0.2

    public init(settings: DwellSettings = DwellSettings()) {
        self.settings = settings
    }

    /// Disarm until the cursor moves again (call after any click).
    public mutating func reset() {
        armed = false
        anchorPosition = nil
    }

    /// Restart a pending rest after motion. Do not arm a previously fired
    /// or stationary target, and never count time spent in a gesture.
    mutating func restartRest(at time: TimeInterval) {
        anchorTime = time
    }

    mutating func retarget(_ position: Vec2, time: TimeInterval) {
        anchorTime = time
        anchorPosition = position
        anchorID &+= 1
        armed = true
    }

    public mutating func cancelRest() {
        armed = false
    }

    public struct Update: Equatable, Sendable {
        /// 0...1 while dwelling (nil = hide indicator).
        public var progress: Double?
        public var fired: Bool
    }

    public mutating func update(position: Vec2, time: TimeInterval) -> Update {
        guard let anchor = anchorPosition, position.distance(to: anchor) <= settings.radius else {
            // The initial rest can be inspected, but only movement arms hover-click.
            armed = anchorPosition != nil
            anchorPosition = position
            anchorTime = time
            anchorID &+= 1
            return Update(progress: nil, fired: false)
        }
        guard armed, settings.duration > 0 else { return Update(progress: nil, fired: false) }

        let fraction = (time - anchorTime) / settings.duration
        if fraction >= 1 {
            armed = false
            return Update(progress: 1, fired: true)
        }
        return Update(progress: fraction >= Self.revealFraction ? fraction : nil, fired: false)
    }
}
