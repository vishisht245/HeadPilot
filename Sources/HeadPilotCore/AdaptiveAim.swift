import Foundation

/// No stored motion trace. Estimate only small alternating noise and sub-degree
/// resting drift. Consistent intentional motion never trains the noise floor.
public struct AdaptiveAim: Sendable {
    private struct Axis: Sendable {
        var last = 0.0, noise = 0.0, drift = 0.0
        mutating func filter(_ rate: Double, dt: Double, learn: Bool) -> Double {
            defer { last = rate }
            guard abs(rate) < 12 else { return rate }
            let alternating = last * rate < 0 && abs(last) < 7
            if learn {
                let jitter = alternating ? min(abs(rate), abs(last)) : 0
                noise += (jitter - noise) * (1 - exp(-dt / 1.2))
                if abs(rate) < 1 {
                    drift += (rate - drift) * (1 - exp(-dt / 3))
                }
            }
            let taper = max(0, min(1, (10 - abs(rate)) / 4))
            let opposition = alternating ? min(noise * 0.65, 2.5) : 0
            let bias = rate * drift > 0 ? min(abs(drift), 0.6) : 0
            let amount = min(abs(rate), (opposition + bias) * taper)
            return rate - (rate < 0 ? -amount : amount)
        }
    }
    private var yaw = Axis(), pitch = Axis()
    public private(set) var speed = 0.0
    public var noise: Double { max(yaw.noise, pitch.noise) }
    public init() {}

    public mutating func filter(_ rates: AngularRates, dt: Double, enabled: Bool) -> AngularRates {
        speed = max(abs(rates.yaw), abs(rates.pitch))
        guard enabled, dt > 0, dt <= PointerSmoother.staleAfter else { return rates }
        var output = rates
        output.yaw = yaw.filter(rates.yaw, dt: dt, learn: speed < 7)
        output.pitch = pitch.filter(rates.pitch, dt: dt, learn: speed < 7)
        return output
    }

    public func smoothing(base: Double, enabled: Bool) -> Double {
        guard enabled, base > 0, speed > 0 else { return base }
        let travel = min(1, max(0, (speed - 8) / 32))
        let fine = min(0.97, base + 0.4 * base * (1 - base))
        return fine + (base * 0.72 - fine) * travel
    }
}

/// Attraction is confined to a confirmed small control. Never move at rest,
/// on exit, or when the user is already steering away from its center.
public struct MagneticTarget: Sendable, Equatable {
    public let center: Vec2
    let halfSize: Vec2
    public init?(origin: Vec2, size: Vec2) {
        guard origin.x.isFinite, origin.y.isFinite, (6...140).contains(size.x),
              (6...68).contains(size.y) else { return nil }
        halfSize = size * 0.5
        center = origin + halfSize
    }

    public func contains(_ point: Vec2) -> Bool {
        let d = point - center
        return abs(d.x) <= halfSize.x && abs(d.y) <= halfSize.y
    }

    public func adjusted(_ delta: Vec2, from point: Vec2, speed: Double) -> Vec2 {
        let offset = center - point
        let d = offset.length
        guard speed > 0, speed < 16, d > 1.5, d <= 32, delta.length > 0,
              contains(point), contains(point + delta),
              offset.x * delta.x + offset.y * delta.y > 0 else { return delta }
        let pull = min(delta.length * 0.22 * (1 - speed / 16), d * 0.1)
        return delta + offset * (pull / d)
    }
}

public struct TrackingQuality: Sendable {
    private var intervals: [Double] = []
    public init() {}
    public mutating func add(interval: Double) {
        guard interval.isFinite, interval > 0 else { return }
        intervals.append(interval)
        if intervals.count > 100 { intervals.removeFirst() }
    }
    public var hz: Double { intervals.isEmpty ? 0 : Double(intervals.count) / intervals.reduce(0, +) }
    public var gaps: Int { intervals.filter { $0 > PointerSmoother.staleAfter }.count }
    public var jitterMS: Double {
        guard hz > 0 else { return 0 }
        let mean = 1 / hz
        return 1000 * (intervals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(intervals.count)).squareRoot()
    }
}
