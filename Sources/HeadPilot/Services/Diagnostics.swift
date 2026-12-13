import CoreMotion
import HeadPilotCore
import os

enum Diagnostics {
    /// View with: log stream --level info --predicate 'subsystem == "io.github.vishisht245.HeadPilot"'
    static let log = Logger(subsystem: "io.github.vishisht245.HeadPilot", category: "app")
}

extension CMAuthorizationStatus {
    var label: String {
        switch self {
        case .notDetermined: "not asked yet"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorized: "allowed"
        @unknown default: "unknown"
        }
    }
}

/// Keep only the range of each axis during the guided check.
struct PracticeRange {
    private var first: MotionSample?
    private var minPitch = 0.0, maxPitch = 0.0
    private var minYaw = 0.0, maxYaw = 0.0
    private var minRoll = 0.0, maxRoll = 0.0

    mutating func add(_ sample: MotionSample) {
        guard let first else { self.first = sample; return }
        let pitch = AngleMath.degrees(sample.pitch - first.pitch)
        let roll = AngleMath.degrees(AngleMath.wrappedDelta(sample.roll, first.roll))
        let yaw = AngleMath.degrees(AngleMath.wrappedDelta(sample.yaw, first.yaw))
        minPitch = min(minPitch, pitch)
        maxPitch = max(maxPitch, pitch)
        minRoll = min(minRoll, roll)
        maxRoll = max(maxRoll, roll)
        minYaw = min(minYaw, yaw)
        maxYaw = max(maxYaw, yaw)
    }

    var summary: String {
        String(format: "Pitch %.0f…%.0f°, roll %.0f…%.0f°, yaw span %.0f°", minPitch, maxPitch, minRoll, maxRoll, maxYaw - minYaw)
    }
}
