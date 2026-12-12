import CoreMotion
import Foundation
import HeadPilotCore

/// Active motion backend currently supplying head orientation samples.
enum MotionSourceKind: String, Equatable {
    case none
    case coreMotion
    case androidHID

    var displayName: String {
        switch self {
        case .none: "None"
        case .coreMotion: "Apple CoreMotion"
        case .androidHID: "Android Head Tracker HID"
        }
    }
}

/// Coordinates Android Head Tracker HID (Sony WF/WH-1000XM5/XM6, ULT WEAR, LinkBuds, Pixel Buds)
/// and macOS Spatial Motion behind a single unified stream.
@MainActor
final class HeadphoneMotionCoordinator {
    var onSample: ((MotionSample) -> Void)?
    var onConnectionChange: ((Bool) -> Void)?
    var onError: ((Error) -> Void)?

    private let coreMotion = HeadphoneMotionService()
    private let androidHID = SonyHeadphoneMotionService()

    private(set) var mode: MotionBackendMode = .auto
    private(set) var isActive = false
    private(set) var activeSource: MotionSourceKind = .none

    private var lastCoreMotionSample: TimeInterval = -.infinity
    private var lastAndroidHIDSample: TimeInterval = -.infinity
    private var wantsCoreMotion = false
    private var wantsAndroidHID = false

    static var coreMotionAuthorization: CMAuthorizationStatus {
        HeadphoneMotionService.authorizationStatus
    }

    var isCoreMotionAvailable: Bool { coreMotion.isAvailable }
    var isAndroidHIDAvailable: Bool { androidHID.isAvailable }
    var isAnyAvailable: Bool { coreMotion.isAvailable || androidHID.isAvailable }

    init() {
        coreMotion.onSample = { [weak self] sample in
            self?.handleSample(sample, from: .coreMotion)
        }
        coreMotion.onConnectionChange = { [weak self] connected in
            self?.handleConnection(connected, from: .coreMotion)
        }
        coreMotion.onError = { [weak self] error in
            self?.onError?(error)
        }

        androidHID.onSample = { [weak self] sample in
            self?.handleSample(sample, from: .androidHID)
        }
        androidHID.onConnectionChange = { [weak self] connected in
            self?.handleConnection(connected, from: .androidHID)
        }
        androidHID.onError = { [weak self] error in
            self?.onError?(error)
        }
    }

    func configure(mode: MotionBackendMode, pairedDevices: [HeadphoneDevice]) {
        self.mode = mode
        let hasApple = pairedDevices.contains { $0.motionProtocol == .coreMotion }
        let hasAndroidHID = pairedDevices.contains { $0.motionProtocol == .androidHeadTracker }

        switch mode {
        case .auto:
            // Only activate Spatial Motion automatically when matching headsets exist or permission was granted;
            // keep Android HID ready whenever Sony/Pixel/TWS devices exist or Android HID binary is bundled.
            wantsCoreMotion = hasApple || Self.coreMotionAuthorization == .authorized
            wantsAndroidHID = hasAndroidHID || (!hasApple && androidHID.isAvailable)
        case .coreMotion:
            wantsCoreMotion = true
            wantsAndroidHID = false
        case .androidHID:
            wantsCoreMotion = false
            wantsAndroidHID = true
        }

        if isActive {
            syncSubservices()
        }
    }

    func start(mode: MotionBackendMode, pairedDevices: [HeadphoneDevice]) {
        configure(mode: mode, pairedDevices: pairedDevices)
        guard !isActive else { return }
        isActive = true
        syncSubservices()
    }

    /// Explicitly starts Spatial Motion once to present macOS's Motion authorization prompt.
    func requestCoreMotionAccess() {
        wantsCoreMotion = true
        coreMotion.start()
    }

    func stop(waitForExit: Bool = false) {
        guard isActive else { return }
        isActive = false
        coreMotion.stop()
        androidHID.stop(waitForExit: waitForExit)
        activeSource = .none
    }

    func restart() {
        if wantsCoreMotion { coreMotion.restart() }
        // sony-head-tracker-macos already handles Bluetooth HID recovery internally; only restart if inactive/dead.
        if wantsAndroidHID && !androidHID.bridgeRunning { androidHID.restart() }
    }

    func recenter() {
        if androidHID.isActive { androidHID.recenter() }
    }

    // MARK: - Helpers

    private func syncSubservices() {
        if wantsCoreMotion { coreMotion.start() } else { coreMotion.stop() }
        if wantsAndroidHID { androidHID.start() } else { androidHID.stop() }
    }

    private func handleSample(_ sample: MotionSample, from source: MotionSourceKind) {
        let now = ProcessInfo.processInfo.systemUptime
        switch source {
        case .coreMotion: lastCoreMotionSample = now
        case .androidHID: lastAndroidHIDSample = now
        case .none: return
        }

        // If another backend is actively streaming right now, ignore secondary packets.
        if activeSource != .none && activeSource != source {
            let otherTime = activeSource == .coreMotion ? lastCoreMotionSample : lastAndroidHIDSample
            if now - otherTime < 1.5 { return }
        }

        if activeSource != source {
            activeSource = source
        }
        onSample?(sample)
    }

    private func handleConnection(_ connected: Bool, from source: MotionSourceKind) {
        if connected {
            activeSource = source
            onConnectionChange?(true)
        } else if activeSource == source || activeSource == .none {
            let otherLive: Bool = {
                let now = ProcessInfo.processInfo.systemUptime
                return source == .coreMotion
                    ? (now - lastAndroidHIDSample < 1.5)
                    : (now - lastCoreMotionSample < 1.5)
            }()
            if !otherLive {
                activeSource = .none
                onConnectionChange?(false)
            }
        }
    }
}
