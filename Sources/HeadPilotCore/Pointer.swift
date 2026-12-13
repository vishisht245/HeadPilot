import Foundation

/// Maps head angular velocity to cursor velocity.
///
/// Velocity ("relative") mapping is used rather than absolute angle mapping: it never
/// needs recalibration, survives sensor drift, and lets you "ratchet" across large or
/// multiple displays the way you'd lift and re-place a mouse.
public enum PointerMapper {
    /// Cursor pixels per degree of head rotation at sensitivity 1, no acceleration.
    public static let pixelsPerDegree: Double = 28

    /// Speed (px/s) for one axis given a rotation rate in deg/s. Sign is preserved.
    public static func axisSpeed(_ rate: Double, settings: PointerSettings) -> Double {
        guard rate.isFinite else { return 0 }
        let safe = settings.sanitized()
        let magnitude = abs(rate)
        guard magnitude > safe.deadzone else { return 0 }
        let effective = magnitude - safe.deadzone
        // Gentle, bounded acceleration: slow head = precise, fast head = travel.
        let boost = 1 + safe.acceleration * min(effective / 60, 3)
        let speed = effective * pixelsPerDegree * safe.sensitivity * boost
        return rate < 0 ? -speed : speed
    }

    /// Cursor velocity in screen points per second, in CoreGraphics global
    /// coordinates (origin top-left, +y is down).
    ///
    /// Turning the head left (+yaw) moves the cursor left; looking up (+pitch) moves it up.
    public static func cursorVelocity(rates: AngularRates, settings: PointerSettings) -> Vec2 {
        var dx = -axisSpeed(rates.yaw, settings: settings)
        var dy = -axisSpeed(rates.pitch, settings: settings)
        if settings.invertHorizontal { dx = -dx }
        if settings.invertVertical { dy = -dy }
        return Vec2(dx, dy)
    }
}

/// Headphone motion arrives at ~25 Hz; the screen refreshes at 60–120 Hz. The smoother
/// eases the cursor toward the latest target velocity every frame so motion is fluid,
/// and stops it promptly if samples go stale (headphones removed or disconnected).
public struct PointerSmoother: Sendable {
    public static let staleAfter: TimeInterval = 0.12

    public private(set) var velocity: Vec2 = .zero
    private var target: Vec2 = .zero
    private var targetTime: TimeInterval = -.infinity

    public init() {}

    public mutating func setTarget(_ v: Vec2, at time: TimeInterval) {
        target = v
        targetTime = time
    }

    public mutating func reset() {
        velocity = .zero
        target = .zero
        targetTime = -.infinity
    }

    /// Advances by `dt` seconds and returns the cursor displacement for this frame.
    public mutating func step(now: TimeInterval, dt: Double, smoothing: Double) -> Vec2 {
        guard dt.isFinite, dt > 0, target.x.isFinite, target.y.isFinite else { return .zero }
        let safeSmoothing = smoothing.isFinite ? smoothing : 0.55
        let goal = (now - targetTime) > Self.staleAfter ? .zero : target
        let s = min(max(safeSmoothing, 0), 0.97)
        // Frame-rate independent exponential smoothing (s is the per-1/60s retention).
        let alpha = 1 - pow(s, dt * 60)
        velocity += (goal - velocity) * alpha
        if goal == .zero, velocity.length < 2 { velocity = .zero }
        return velocity * dt
    }
}

/// Recent cursor positions, so a head gesture can click where you were pointing
/// *before* the gesture itself nudged the cursor.
public struct CursorHistory: Sendable {
    private var buffer: [(time: TimeInterval, position: Vec2)] = []
    private var head = 0
    public let capacity: Int

    public init(capacity: Int = 360) {
        self.capacity = max(1, capacity)
        buffer.reserveCapacity(self.capacity)
    }

    public mutating func append(_ position: Vec2, at time: TimeInterval) {
        if buffer.count < capacity {
            buffer.append((time, position))
        } else {
            buffer[head] = (time, position)
            head = (head + 1) % capacity
        }
    }

    public mutating func removeAll() {
        buffer.removeAll(keepingCapacity: true)
        head = 0
    }

    /// Most recent position recorded at or before `time`; the oldest one if `time`
    /// predates the buffer; nil if empty.
    public func position(at time: TimeInterval) -> Vec2? {
        guard !buffer.isEmpty else { return nil }
        let ordered = buffer.count < capacity ? buffer : Array(buffer[head...] + buffer[..<head])
        var best = ordered[0].position
        for entry in ordered {
            if entry.time <= time { best = entry.position } else { break }
        }
        return best
    }

    /// A nod's timestamp already identifies the pose before the stroke. Stepping
    /// back another packet can undo a small adjustment made just before nodding.
    /// Other gestures still use the existing lead time for their movement.
    public func gesturePosition(for gesture: HeadGesture, startingAt start: TimeInterval, stabilize: Bool) -> Vec2? {
        if gesture == .nod {
            return stabilize ? settledPosition(before: start) : position(at: start)
        }
        return stabilize ? settledPosition(before: start - 0.04) : position(at: start - 0.06)
    }

    /// Best pre-impulse anchor near `time` so sharp gesture onset never drags the click target.
    public func settledPosition(before time: TimeInterval, lookback: TimeInterval = 0.28) -> Vec2? {
        guard !buffer.isEmpty else { return nil }
        let ordered = buffer.count < capacity ? buffer : Array(buffer[head...] + buffer[..<head])
        let windowStart = time - lookback
        var best = position(at: time)
        var bestSpeed = Double.infinity
        for i in 1..<ordered.count {
            let prev = ordered[i - 1]
            let curr = ordered[i]
            guard curr.time >= windowStart, curr.time <= time else { continue }
            let dt = curr.time - prev.time
            guard dt > 0 else { continue }
            let speed = curr.position.distance(to: prev.position) / dt
            // Bias gently toward later samples when equally still to stay close to gesture start.
            if speed <= bestSpeed + 5.0 {
                bestSpeed = speed
                best = prev.position
            }
        }
        return best
    }
}

/// Maps sustained head look-angle offset from neutral into a gentle, effortless scroll velocity
/// so long reading sessions don't require repetitive nodding or head movement.
public struct ContinuousScrollTracker: Sendable {
    public static let verticalDeadzoneDegrees = 5.0
    public static let horizontalDeadzoneDegrees = 14.0
    public static let baseVerticalSpeed = 85.0
    public static let verticalRampPerDegree = 18.0
    public static let baseHorizontalSpeed = 80.0
    public static let horizontalRampPerDegree = 14.0

    private var neutralYaw: Double?
    private var neutralPitch: Double?

    public init() {}

    public mutating func reset() {
        neutralYaw = nil
        neutralPitch = nil
    }

    public mutating func velocity(for sample: MotionSample, settings: PointerSettings) -> Vec2 {
        let yaw = AngleMath.degrees(sample.yaw)
        let pitch = AngleMath.degrees(sample.pitch)
        guard yaw.isFinite, pitch.isFinite else { return .zero }
        let speedScale = settings.sanitized().scrollSpeed
        guard let baseYaw = neutralYaw, let basePitch = neutralPitch else {
            neutralYaw = yaw
            neutralPitch = pitch
            return .zero
        }

        let relYaw = AngleMath.wrappedDeltaDegrees(yaw, baseYaw)
        let relPitch = AngleMath.wrappedDeltaDegrees(pitch, basePitch)

        var vy = 0.0
        if abs(relPitch) > Self.verticalDeadzoneDegrees {
            let excess = min(abs(relPitch) - Self.verticalDeadzoneDegrees, 20.0)
            let speed = (Self.baseVerticalSpeed + excess * Self.verticalRampPerDegree) * speedScale
            // Looking up (+pitch) moves scroll negative (reveals above); looking down (-pitch) moves positive.
            vy = relPitch > 0 ? -speed : speed
        }

        var vx = 0.0
        if abs(relYaw) > Self.horizontalDeadzoneDegrees {
            let excess = min(abs(relYaw) - Self.horizontalDeadzoneDegrees, 20.0)
            let speed = (Self.baseHorizontalSpeed + excess * Self.horizontalRampPerDegree) * speedScale
            // Turning left (+yaw) moves horizontal scroll negative; turning right (-yaw) moves positive.
            vx = relYaw > 0 ? -speed : speed
        }

        return Vec2(vx, vy)
    }
}
