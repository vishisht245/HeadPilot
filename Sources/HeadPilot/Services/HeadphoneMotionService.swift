import CoreMotion
import HeadPilotCore

/// Streams head attitude from spatial audio headphones via macOS CoreMotion.
@MainActor
final class HeadphoneMotionService: NSObject, CMHeadphoneMotionManagerDelegate {
    private let manager = CMHeadphoneMotionManager()

    var onSample: (@MainActor @Sendable (MotionSample) -> Void)?
    var onConnectionChange: (@MainActor @Sendable (Bool) -> Void)?
    var onError: (@MainActor @Sendable (Error) -> Void)?

    static var authorizationStatus: CMAuthorizationStatus { CMHeadphoneMotionManager.authorizationStatus() }

    var isAvailable: Bool { manager.isDeviceMotionAvailable }
    var isActive: Bool { manager.isDeviceMotionActive }

    override init() {
        super.init()
        manager.delegate = self
    }

    /// Starts updates. The first call triggers the system motion-permission prompt.
    func start() {
        guard !manager.isDeviceMotionActive else { return }
        startUpdates()
    }

    private func startUpdates() {
        Diagnostics.log.notice("Starting headphone motion (available: \(self.manager.isDeviceMotionAvailable, privacy: .public), auth: \(Self.authorizationStatus.label, privacy: .public))")
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let error {
                    Diagnostics.log.error("Headphone motion error: \(String(describing: error), privacy: .public)")
                    self.onError?(error)
                    return
                }
                guard let motion else { return }
                let a = motion.attitude
                self.onSample?(MotionSample(timestamp: motion.timestamp, yaw: a.yaw, pitch: a.pitch, roll: a.roll))
            }
        }
    }

    /// Stops and starts again — recovers a stream that stalled after a route change.
    func restart() {
        manager.stopDeviceMotionUpdates()
        // isDeviceMotionActive can lag the stop call, so start unconditionally after a beat.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.startUpdates()
        }
    }

    func stop() {
        guard manager.isDeviceMotionActive else { return }
        Diagnostics.log.notice("Stopping headphone motion")
        manager.stopDeviceMotionUpdates()
    }

    nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        Diagnostics.log.notice("Headphone motion: headphones connected")
        Task { @MainActor [weak self] in self?.onConnectionChange?(true) }
    }

    nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        Diagnostics.log.notice("Headphone motion: headphones disconnected")
        Task { @MainActor [weak self] in self?.onConnectionChange?(false) }
    }
}
