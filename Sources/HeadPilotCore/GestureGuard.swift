import Foundation

/// Measure a dip from the recent approach, never from the angle at connection.
/// A lowered pose stays protected until there is an actual lift and a settle.
struct PitchGuard: Sendable {
    private struct Pose: Sendable {
        let pitch: Double
        let time: Double
    }
    private var recent: [Pose] = []
    private var previous: Pose?
    private var start: Pose?
    private var bottom: Pose?
    private var lowestPitch = 0.0
    private var returned: Pose?
    private(set) var holding = false
    private(set) var moving = false

    mutating func update(pitch: Double, time: Double, amplitude: Double) {
        let pose = Pose(pitch: pitch, time: time)
        defer { previous = pose }
        let dt = time - (previous?.time ?? time)
        let continuous = dt > 0 && dt <= MotionDifferentiator.maxInterval
        if !continuous {
            recent.removeAll(keepingCapacity: true)
            returned = nil
            if !holding { start = nil; bottom = nil }
        }
        let speed = continuous ? abs(pitch - (previous?.pitch ?? pitch)) / dt : 0
        moving = speed >= 18

        if holding, let start, let bottom {
            let low = min(bottom.pitch, pitch)
            if low < bottom.pitch { self.bottom = pose }
            // Someone leaning toward the screen can finish at a different
            // angle. A brief noisy packet shouldn't restart the whole settle.
            let lift = min(4.5, max(2.4, (start.pitch - low) * 0.5))
            guard pitch - low >= lift else { returned = nil; return }
            if let rest = returned, abs(pitch - rest.pitch) <= 1.5 {
                if time - rest.time >= 0.20 {
                    self = PitchGuard()
                    recent.append(pose)
                }
            } else { returned = pose }
            return
        }

        let threshold = min(5, amplitude * 0.85)
        recent.removeAll { time - $0.time > 0.55 }
        recent.append(pose)
        // A return from an upward flick is not a new downward gesture.
        // Demand a net descent, not just a drop from a transient peak.
        if start == nil, let high = recent.first, let previous,
           high.pitch - pitch >= threshold, pitch < previous.pitch,
           (recent.last(where: { time - $0.time >= 0.10 }) ?? high).pitch - pitch >= 0.75 {
            start = Pose(pitch: high.pitch, time: time)
            bottom = pose
            lowestPitch = pitch
        }
        guard let start else { return }
        lowestPitch = min(lowestPitch, pitch)
        let depth = start.pitch - lowestPitch
        // A deep nod can be below the threshold for most of its duration.
        // Once it is coming back up, it cannot turn into a chin hold.
        if start.pitch - pitch < threshold * 0.8 || pitch - lowestPitch >= depth * 0.45 {
            self.start = nil
            bottom = nil
            recent = [pose]
            return
        }
        moving = true
        // Test the whole rolling plateau. A single slightly deeper sample
        // must not restart the timer in the middle of an otherwise flat hold.
        let plateau = recent.lastIndex { time - $0.time >= 0.16 - 1e-6 }.map { index in
            let values = recent[index...].map(\.pitch)
            return (values.max() ?? pitch) - (values.min() ?? pitch) <= 0.8
        } ?? false
        let nearBottom = pitch - lowestPitch <= max(1.5, depth * 0.15)
        holding = nearBottom && (plateau || time - start.time >= 0.74)
        if holding {
            bottom = Pose(pitch: lowestPitch, time: time)
            recent.removeAll(keepingCapacity: true)
        }
    }
}

/// Defers the first tap only in double-nod mode. A second tap replaces it.
/// Attention changes, movement off the target and holds cancel the pending tap.
public struct NodSequence: Sendable {
    public static let window = 0.58
    public enum Outcome: Equatable, Sendable { case single, double }
    public private(set) var anchor: Vec2?
    private var deadline = 0.0

    public init() {}
    public mutating func cancel() { anchor = nil }

    public mutating func nod(at point: Vec2, now: Double, radius: Double) -> Outcome? {
        if let anchor, now <= deadline, anchor.distance(to: point) <= radius {
            cancel()
            return .double
        }
        anchor = point
        deadline = now + Self.window
        return nil
    }

    public mutating func advance(at point: Vec2, now: Double, radius: Double, inMotion: Bool) -> Outcome? {
        guard let anchor else { return nil }
        if inMotion {
            if now >= deadline { cancel() }
            return nil
        }
        guard anchor.distance(to: point) <= radius else { cancel(); return nil }
        guard now >= deadline else { return nil }
        cancel()
        return .single
    }
}
