import CoreMotion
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
