import Foundation

/// A local 30-second session. Recommendations are previewed before applying.
public struct PersonalCalibration: Sendable {
    public struct Suggestion: Equatable, Sendable {
        public let deadzone, smoothing, sensitivity, nodAmplitude: Double
        public func applied(to settings: AppSettings) -> AppSettings {
            var result = settings
            result.pointer.deadzone = deadzone
            result.pointer.smoothing = smoothing
            result.pointer.sensitivity = sensitivity
            result.gestures.nodAmplitude = nodAmplitude
            return result.sanitized()
        }
    }
    public enum Phase: String, Sendable {
        case rest = "Relax and face the screen"
        case turn = "Turn gently left and right, as far as feels comfortable"
        case nod = "Make three separate, quick downward nods"
        case done = "Review your results"
    }
    private var detector = GestureDetector()
    private var rest: [Double] = []
    private var turns: [Double] = []
    private var nods: [Double] = []
    private var yaw = 0.0
    public private(set) var elapsed = 0.0
    public var phase: Phase { elapsed < 8 ? .rest : elapsed < 18 ? .turn : elapsed < 30 ? .nod : .done }
    public var count: Int { nods.count }
    public init() {
        detector.settings.nodAmplitude = 3
        detector.distinctNodDirections = true
    }

    public mutating func observe(_ sample: MotionSample, rates: AngularRates, dt: Double) {
        guard phase != .done, dt > 0, dt <= PointerSmoother.staleAfter else { return }
        elapsed += dt
        switch phase {
        case .rest: rest.append(max(abs(rates.pitch), abs(rates.yaw)))
        case .turn:
            yaw += rates.yaw * dt
            turns.append(yaw)
        case .nod:
            if let event = detector.process(sample, enabled: [.nod]), !event.isUpward { nods.append(event.magnitude) }
        case .done: break
        }
    }

    public var suggestion: Suggestion? {
        guard phase == .done, rest.count > 25, turns.count > 25, nods.count >= 3 else { return nil }
        let noise = rest.sorted()[rest.count * 9 / 10]
        let range = (turns.max() ?? 0) - (turns.min() ?? 0)
        guard noise < 10, range >= 8, range < 140 else { return nil }
        return Suggestion(
            deadzone: max(1, min(6, noise * 1.15)),
            smoothing: min(0.84, 0.55 + noise * 0.055),
            sensitivity: max(0.55, min(2, 36 / range)),
            nodAmplitude: max(3, min(15, nods.sorted()[nods.count / 2] * 0.7))
        )
    }
}
