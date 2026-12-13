import AppKit
import CoreBluetooth
import CoreMotion
import ServiceManagement
import SwiftUI
import HeadPilotCore

enum WindowID {
    static let main = "main"
    static let tour = "tour"
    static let update = "update"
}

enum TrackingMode: String {
    case pointer, scroll

    var title: String { self == .pointer ? "Pointer" : "Scroll" }
}

/// Live sensor readout for the UI (published at ~10 Hz, not per frame).
struct LiveReadout: Equatable {
    var hasData = false
    var yaw = 0.0, pitch = 0.0, roll = 0.0          // degrees
    var yawRate = 0.0, pitchRate = 0.0              // deg/s
    var hz = 0.0, jitterMS = 0.0, noise = 0.0, smoothing = 0.0
    var gaps = 0
    var activity = ""
    var relativeRoll = 0.0                          // degrees from neutral
}

/// Owns the whole pipeline across all supported headphones:
/// Android Head Tracker HID (Sony XM5/XM6, ULT WEAR, Pixel Buds) & macOS Spatial Motion
/// → pointer/gestures/hold-keys → synthetic input.
@MainActor
final class AppController: ObservableObject {
    static let shared = AppController()

    // MARK: Published state

    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            if oldValue.pointer.scrollStyle != settings.pointer.scrollStyle {
                resetScroll()
            }
            if oldValue.dwell != settings.dwell || oldValue.smartAssist != settings.smartAssist
                || oldValue.actions[.nod] != settings.actions[.nod] || oldValue.actions[.dwell] != settings.actions[.dwell] {
                hover.reset()
                cursorOverlay.hide()
            }
            if oldValue.interaction != settings.interaction || oldValue.actions != settings.actions
                || oldValue.gestures != settings.gestures || oldValue.smartAssist != settings.smartAssist {
                cancelInteractions()
                aim = AdaptiveAim()
            }
            rebuildProfile()
            SettingsStore.save(settings)
            applySettings()
            onStateChange?()
        }
    }

    @Published private(set) var trackingEnabled = false
    @Published private(set) var mode: TrackingMode = .pointer
    @Published private(set) var isDragging = false
    @Published private(set) var motionStreaming = false
    @Published private(set) var activeSource: MotionSourceKind = .none
    @Published private(set) var accessibilityTrusted = EventSynthesizer.isTrusted
    @Published private(set) var motionAuthorization: CMAuthorizationStatus = HeadphoneMotionCoordinator.coreMotionAuthorization
    @Published private(set) var live = LiveReadout()
    @Published private(set) var lastTriggerDescription: String?
    /// Every handled trigger, for the guided tour to react to.
    @Published private(set) var lastTriggerEvent: TriggerEvent?
    /// Depth of the most recent nod, in degrees (shown next to the nod setting).
    @Published private(set) var lastNodDepth: Double?
    @Published private(set) var pairedHeadphones: [HeadphoneDevice] = []
    @Published private(set) var busyDeviceID: String?
    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published private(set) var lastError: String?
    @Published private(set) var diagnostics = DiagnosticsSnapshot()
    /// Headphones are Bluetooth-connected but not playing for this Mac (e.g. still on a phone),
    /// so they may not stream head motion until chosen as the Mac's audio output.
    @Published private(set) var needsAudioHandoff = false

    let pairing = PairingService()
    let updates = UpdateController()

    /// Set to `true` only when callers/tests intentionally suppress automatic first-run tour opening.
    var suppressAutoTour = false

    /// Callback for AppKit observers (status bar icon & menu updates).
    var onStateChange: (() -> Void)?

    /// Enabled once this release bundle matches our ID and has a configured release public key.
    var supportsSelfUpdate: Bool {
        Bundle.main.bundleIdentifier == "io.github.vishisht245.HeadPilot" && !UpdateInstaller.publicKey.isEmpty
    }

    // MARK: Services

    private let motion = HeadphoneMotionCoordinator()
    private let synth = EventSynthesizer()
    private let stem = StemControlService()
    private let keepAlive = AudioKeepAlive()
    private let bluetooth = BluetoothService()
    private let hud = HUDController()
    private let cursorOverlay = CursorOverlayController()
    private let hotKeys = HotKeyManager()
    private let screens = ScreenGeometry()

    // MARK: Pipeline state

    @Published private(set) var activeProfile: AppProfile = .standard
    @Published private(set) var calibration: PersonalCalibration?
    private(set) var effective = AppSettings()
    private var frontBundleID = ""
    private var aim = AdaptiveAim()
    private var quality = TrackingQuality()
    private var releaseGuard = ReleaseGuard()
    private var sequence = NodSequence()
    private var idle = IdlePause()
    private var restMenu = RestMenuTrigger()
    private var edge = EdgeScroller()
    private var menu: DirectionMenu?
    private let menuOverlay = DirectionMenuOverlay()
    private var check: GestureCheck?
    private var launchCheck = GestureCheck.Scope(rawValue: ProcessInfo.processInfo.environment["HEADPILOT_GESTURE_CHECK"] ?? "")
    private var checkAtLaunch: Bool { launchCheck != nil }
    private let checkOverlay = GestureCheckOverlay()
    private var practicePoint = Vec2.zero
    private var practiceRange = PracticeRange()
    private var practiceStillSince: TimeInterval?
    private var checkDisplayTime = 0.0
    private var reportUntil = 0.0
    private var lastReport = 0.0
    private var latestSample: MotionSample?
    private var differentiator = MotionDifferentiator()
    private var gestures: GestureDetector
    private var holdKeys = HoldKeyDetector()
    private var continuousScroll = ContinuousScrollTracker()
    private var continuousScrollVelocity = Vec2.zero
    private var smoother = PointerSmoother()
    private var precisionRates = PrecisionRateFilter()
    private var nodNegation = NodNegationFilter()
    private var hover = HoverTracker()
    private var history = CursorHistory(capacity: 360)
    private var frameTimer: Timer?
    private var housekeepingTimer: Timer?
    private var notificationObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var lastFrame: TimeInterval?
    private var lastSampleSensorTime: TimeInterval?
    private var holdKeyEngaged = false
    private var lastSyntheticKeyTime: TimeInterval = -.infinity
    private var multiClickFreezeUntil: TimeInterval = -.infinity
    private var cursor: CGPoint?
    private var lastPosted: [CGPoint] = []
    private var lastFrameDelta: Double = 0
    private var scrollRemainder = Vec2.zero
    private var lastSampleHostTime: TimeInterval = 0
    private var lastLivePublish: TimeInterval = 0
    private var motionRequested = false
    private var didAutoStart = false
    /// Non-nil while the tour is learning how big the user's nods are.
    private var nodCalibration: [Double]?
    private static let calibrationNodAmplitude = 4.0
    private var sampleCount = 0
    private var housekeepingTicks = 0
    private var motionStartedAt: TimeInterval?
    private var lastMotionRestart: TimeInterval = 0
    private var motionRetryDelay: TimeInterval = AppController.initialMotionRetryDelay
    private static let motionStallInterval: TimeInterval = 1.5
    private static let initialMotionRetryDelay: TimeInterval = 10
    private static let maxMotionRetryDelay: TimeInterval = 60
    private var motionRestartCount = 0
    private var motionLinkReported = false
    private var lastMotionError: String?
    private var started = false

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private init() {
        let stored = SettingsStore.load()
        let loaded = stored.migrated()
        if loaded != stored { SettingsStore.save(loaded) }
        settings = loaded
        gestures = GestureDetector(settings: loaded.gestures)
        effective = AppProfile.standard.applying(to: loaded)
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        Diagnostics.log.notice("HeadPilot starting (accessibility: \(self.accessibilityTrusted, privacy: .public), motion: \(self.motionAuthorization.label, privacy: .public), backend: \(self.settings.backendMode.rawValue, privacy: .public)) on \(SystemInfo.summary, privacy: .public)")

        motion.onSample = { [weak self] s in self?.handle(s) }
        motion.onConnectionChange = { [weak self] connected in self?.headphonesChanged(connected: connected) }
        motion.onError = { [weak self] error in self?.motionFailed(error) }
        stem.onPress = { [weak self] trigger in self?.handle(trigger: trigger, gestureStart: nil) }
        pairing.onPaired = { [weak self] _ in
            self?.refreshDevices()
            self?.toast("Headphones paired", symbol: "checkmark.circle.fill")
        }

        registerHotKeys()
        applicationChanged()
        let workspace = NSWorkspace.shared.notificationCenter
        notificationObservers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationChanged() }
        }))

        if supportsSelfUpdate {
            updates.settings = { [weak self] in self?.settings ?? AppSettings() }
            updates.updateSettings = { [weak self] change in
                guard let self else { return }
                change(&self.settings)
            }
            updates.announce = { [weak self] in
                guard let self, !self.needsSetup, let open = self.windowOpener else { return false }
                open(WindowID.update)
                NSApp.activate()
                return true
            }
            updates.start()
            if let version = UserDefaults.standard.string(forKey: UpdateInstaller.justUpdatedKey) {
                UserDefaults.standard.removeObject(forKey: UpdateInstaller.justUpdatedKey)
                Diagnostics.log.notice("Updated to \(version, privacy: .public)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    self?.toast("Updated to HeadPilot \(version)", symbol: "checkmark.circle.fill")
                }
            }
        }

        notificationObservers.append((
            NotificationCenter.default,
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.screens.refresh() }
            }
        ))
        notificationObservers.append((
            NSWorkspace.shared.notificationCenter,
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.motionStopped() }
            }
        ))

        housekeepingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.housekeeping() }
        }

        if DebugSnapshot.directory == nil {
            refreshDevices(allowPrompt: false)
            if motionAuthorization == .authorized { motionRequested = true }

            if accessibilityTrusted {
                didAutoStart = true
                setTracking(true, announce: false)
            } else {
                // Still spin up motion listeners when possible so status/readout work while user grants Accessibility.
                updateServices()
            }
        }

        if !suppressAutoTour, needsSetup {
            if settings.hasCompletedOnboarding, tourStep < 1 { tourStep = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, !self.suppressAutoTour, self.needsSetup else { return }
                let visible = NSApp.windows.contains { $0.isVisible && $0.title == "Welcome to HeadPilot" }
                if !visible { self.showTour() }
            }
        }
    }

    /// True until HeadPilot can work: tour finished, Accessibility granted, and a motion backend ready.
    var needsSetup: Bool {
        let motionReady = motionAuthorization == .authorized || motion.isAndroidHIDAvailable
        return !settings.hasCompletedOnboarding || !accessibilityTrusted || !motionReady
    }

    private func autoStartIfReady() {
        guard !didAutoStart, !trackingEnabled, accessibilityTrusted else { return }
        didAutoStart = true
        Diagnostics.log.notice("Accessibility granted; tracking on")
        setTracking(true, announce: false)
    }

    func shutdown() {
        frameTimer?.invalidate()
        frameTimer = nil
        housekeepingTimer?.invalidate()
        housekeepingTimer = nil
        updates.stop()
        for (center, token) in notificationObservers {
            center.removeObserver(token)
        }
        notificationObservers.removeAll()
        releaseButtons()
        stem.stop()
        keepAlive.stop()
        motion.stop(waitForExit: true)
        hotKeys.unregisterAll()
    }

    // MARK: User intents

    func toggleTracking() { setTracking(!trackingEnabled) }

    func setTracking(_ on: Bool, announce: Bool = true) {
        if on {
            accessibilityTrusted = EventSynthesizer.isTrusted
            guard accessibilityTrusted else {
                Diagnostics.log.notice("Tracking blocked: Accessibility not granted")
                EventSynthesizer.requestTrust()
                toast("Allow Accessibility to control the pointer", symbol: "lock.shield")
                onStateChange?()
                return
            }
            motionRequested = true
        }
        guard on != trackingEnabled else { updateServices(); return }

        trackingEnabled = on
        Diagnostics.log.notice("Tracking \(on ? "on" : "off", privacy: .public)")
        if on { routeAudioToHeadphonesIfNeeded() }
        if !on {
            if check != nil { endGestureCheck() }
            releaseButtons()
        }
        resetPointerState()
        updateServices()
        onStateChange?()
        if announce {
            toast(on ? "Head tracking on" : "Head tracking paused",
                  symbol: on ? "cursorarrow.motionlines" : "pause.circle.fill")
        }
    }

    func setMode(_ newMode: TrackingMode) {
        guard check == nil, newMode != mode else { return }
        if isDragging { endDrag(at: cursor ?? synth.currentLocation()) }
        cancelInteractions()
        gestures.resetPitchBaseline()
        mode = newMode
        resetScroll()
        smoother.reset()
        precisionRates.reset()
        nodNegation.reset()
        resetClickTracking()
        cursorOverlay.hide()
        let label = newMode == .scroll
            ? "Scroll mode · \(settings.pointer.scrollStyle.displayName)"
            : "Pointer mode"
        toast(label, symbol: newMode == .scroll ? "arrow.up.and.down.circle.fill" : "cursorarrow")
        onStateChange?()
    }

    /// Asks for Apple CoreMotion permission without starting cursor control.
    func requestMotionAccess() {
        motionRequested = true
        motion.requestCoreMotionAccess()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refreshPermissions() }
    }

    func requestAccessibility() {
        EventSynthesizer.requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Current guided-tour step, persisted so the tour resumes across restarts.
    @Published var tourStep: Int = UserDefaults.standard.integer(forKey: "HeadPilot.tourStep") {
        didSet { UserDefaults.standard.set(tourStep, forKey: "HeadPilot.tourStep") }
    }

    func completeOnboarding() {
        tourStep = 0
        settings.hasCompletedOnboarding = true
        if accessibilityTrusted { setTracking(true, announce: false) }
        toast("HeadPilot is ready in your menu bar", symbol: "cursorarrow.motionlines")
    }

    func resetSettings() {
        let onboarded = settings.hasCompletedOnboarding
        var fresh = AppSettings()
        fresh.hasCompletedOnboarding = onboarded
        settings = fresh
        gestures.reset()
        holdKeys.reset()
        toast("Settings reset", symbol: "arrow.counterclockwise")
    }

    func recenterNow() { perform(.recenter, at: cursor ?? synth.currentLocation()) }
    func toggleDragNow() { perform(.toggleDrag, at: cursor ?? synth.currentLocation()) }
    func rightClickNow() { perform(.rightClick, at: cursor ?? synth.currentLocation()) }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            lastError = nil
        } catch {
            lastError = "Launch at login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Devices

    func refreshDevices(allowPrompt: Bool = false) {
        let mayPrompt = allowPrompt && DebugSnapshot.directory == nil
        guard mayPrompt || CBManager.authorization == .allowedAlways else { return }
        let devices = bluetooth.pairedHeadphones()
        if devices != pairedHeadphones {
            pairedHeadphones = devices
            let summary = devices.map { "\($0.name)=\($0.isConnected ? "connected" : "not connected")" }.joined(separator: ", ")
            Diagnostics.log.notice("Headphones: \(summary.isEmpty ? "none" : summary, privacy: .public)")
            motion.configure(mode: settings.backendMode, pairedDevices: devices)
            updateServices()
            onStateChange?()
        }
    }

    var connectedHeadphones: HeadphoneDevice? { pairedHeadphones.first(where: \.isConnected) }

    func connect(_ device: HeadphoneDevice) {
        guard busyDeviceID != device.id else { return }
        busyDeviceID = device.id
        Task {
            let ok = await bluetooth.connect(address: device.id)
            busyDeviceID = nil
            refreshDevices()
            if ok {
                toast("Connected to \(device.name)", symbol: device.symbol)
                if trackingEnabled || motionRequested {
                    motion.start(mode: settings.backendMode, pairedDevices: pairedHeadphones)
                }
            } else {
                lastError = "Couldn't connect to \(device.name). Put them in pairing/wear state and try again."
            }
        }
    }

    func disconnect(_ device: HeadphoneDevice) {
        guard busyDeviceID != device.id else { return }
        busyDeviceID = device.id
        Task {
            _ = await bluetooth.disconnect(address: device.id)
            busyDeviceID = nil
            refreshDevices()
        }
    }

    func clearError() { lastError = nil }

    // MARK: Nod calibration

    func beginNodCalibration() {
        guard nodCalibration == nil else { return }
        nodCalibration = []
        gestures.settings.nodAmplitude = min(settings.gestures.nodAmplitude, Self.calibrationNodAmplitude)
        Diagnostics.log.notice("Nod calibration started")
    }

    func endNodCalibration() {
        guard let depths = nodCalibration else { return }
        nodCalibration = nil
        guard !depths.isEmpty else {
            gestures.settings = settings.gestures
            return
        }
        let median = depths.sorted()[depths.count / 2]
        let tuned = (min(max(median * 0.7, 5), 14) * 2).rounded() / 2
        Diagnostics.log.notice("Nod calibration: median \(String(format: "%.1f", median), privacy: .public)° → threshold \(String(format: "%.1f", tuned), privacy: .public)°")
        settings.gestures.nodAmplitude = tuned
        gestures.settings = settings.gestures
    }

    // MARK: Services orchestration

    private var motionNeeded: Bool {
        guard DebugSnapshot.directory == nil else { return false }
        if motion.isAndroidHIDAvailable && settings.backendMode != .coreMotion {
            return trackingEnabled || (motionRequested && settings.actions.headGestureCanToggleTracking)
        }
        guard motionAuthorization != .denied, motionAuthorization != .restricted else { return false }
        if trackingEnabled { return true }
        return motionRequested && settings.hasCompletedOnboarding && settings.actions.headGestureCanToggleTracking
    }

    private var stemNeeded: Bool {
        guard settings.stemControlsEnabled else { return false }
        return trackingEnabled || (settings.hasCompletedOnboarding && settings.actions.stemCanToggleTracking)
    }

    private func updateServices() {
        let wantMotion = DebugSnapshot.directory == nil
            && (motionNeeded || (motionRequested && !settings.hasCompletedOnboarding && !suppressAutoTour))
        if wantMotion {
            if !motion.isActive { motionStartedAt = Self.now }
            motion.start(mode: settings.backendMode, pairedDevices: pairedHeadphones)
        } else {
            motion.stop()
            if motionStreaming || isDragging || activeSource != .none { motionStopped() }
            motionStartedAt = nil
        }

        if stemNeeded {
            stem.start()
        } else {
            stem.stop()
        }

        // Only run audio keep-alive while supported headphones are actually connected (avoids keeping Mac speakers awake).
        let headphonesConnected = connectedHeadphones != nil
        if settings.keepAudioRouteActive, headphonesConnected, wantMotion || stemNeeded {
            keepAlive.start()
        } else {
            keepAlive.stop()
        }
        publishDiagnostics()
        updateFrameTimer()
    }

    /// Runs the 120 Hz cursor loop strictly while tracking is ON AND live IMU motion is streaming.
    /// Keeping the timer stopped while earbuds are disconnected/paused reduces idle CPU usage to ~0%.
    private func updateFrameTimer() {
        let needFrames = trackingEnabled && motionStreaming
        if needFrames {
            if frameTimer == nil {
                let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.frame() }
                }
                RunLoop.main.add(timer, forMode: .common)
                frameTimer = timer
            }
        } else {
            frameTimer?.invalidate()
            frameTimer = nil
            cursorOverlay.hide()
        }
    }

    private func applySettings() {
        gestures.settings = settings.gestures
        if nodCalibration != nil {
            gestures.settings.nodAmplitude = min(settings.gestures.nodAmplitude, Self.calibrationNodAmplitude)
        }
        if !settings.smartAssist.nodNegation { nodNegation.reset() }
        if !settings.smartAssist.precisionAim { precisionRates.reset() }
        if !settings.holdKeys.enabled {
            holdKeys.reset()
            holdKeyEngaged = false
        }
        motion.configure(mode: settings.backendMode, pairedDevices: pairedHeadphones)
        updateServices()
    }

    private func housekeeping() {
        refreshPermissions()
        let now = Self.now
        housekeepingTicks += 1
        if housekeepingTicks % 3 == 1 { refreshDevices() }
        if supportsSelfUpdate, housekeepingTicks % 5 == 0 { updates.announceIfPending() }

        if now < reportUntil, now - lastReport >= 5 {
            lastReport = now
            let summary = "Tracking check · \(Int(quality.hz.rounded())) Hz · \(quality.gaps) gaps · \(live.activity)"
            Diagnostics.log.notice("\(summary, privacy: .public)")
        }

        if motionStreaming, now - lastSampleHostTime > Self.motionStallInterval {
            motionStopped()
            Diagnostics.log.notice("Motion samples stopped arriving")
        }

        if motion.isActive, !motionStreaming, connectedHeadphones != nil, let started = motionStartedAt,
           now - started > motionRetryDelay, now - lastMotionRestart > motionRetryDelay {
            let canRestartCoreMotion = motionAuthorization != .denied && motionAuthorization != .restricted
            if canRestartCoreMotion || motion.isAndroidHIDAvailable {
                lastMotionRestart = now
                motionRestartCount += 1
                Diagnostics.log.notice("No motion data after \(Int(self.motionRetryDelay), privacy: .public)s; restarting headphone motion (restart \(self.motionRestartCount, privacy: .public))")
                motionRetryDelay = min(motionRetryDelay * 2, Self.maxMotionRetryDelay)
                routeAudioToHeadphonesIfNeeded()
                motion.restart()
            }
        }
        publishDiagnostics()
    }

    @discardableResult
    func routeAudioToHeadphonesIfNeeded(force: Bool = false) -> Bool {
        guard force || settings.routeAudioToHeadphones else { return false }
        let preferred = connectedHeadphones?.name ?? pairedHeadphones.first?.name
        guard let target = AudioRouter.headphoneOutput(preferredName: preferred) else {
            return false
        }
        if AudioRouter.defaultOutput()?.id == target.id { return true }
        let ok = AudioRouter.setDefaultOutput(target)
        Diagnostics.log.notice("Route Mac sound to \(target.name, privacy: .public): \(ok ? "ok" : "failed", privacy: .public)")
        if ok {
            toast("Audio routed to \(target.name)", symbol: "headphones")
            motionStartedAt = Self.now
        }
        publishDiagnostics()
        return ok
    }

    static func openSoundSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func publishDiagnostics() {
        let headphoneAudio = AudioRouter.headphoneOutput(preferredName: connectedHeadphones?.name)
        let handoff = connectedHeadphones != nil && headphoneAudio == nil && !motionStreaming
        if handoff != needsAudioHandoff {
            needsAudioHandoff = handoff
            if handoff { Diagnostics.log.notice("Headphones connected but not available as Mac audio output") }
            else if headphoneAudio != nil, trackingEnabled { routeAudioToHeadphonesIfNeeded() }
        }
        let snapshot = DiagnosticsSnapshot(
            accessibility: accessibilityTrusted,
            motionAuthorization: motionAuthorization.label,
            coreMotionAvailable: motion.isCoreMotionAvailable,
            androidHIDAvailable: motion.isAndroidHIDAvailable,
            motionActive: motion.isActive,
            activeSource: motion.activeSource.displayName,
            samplesReceived: sampleCount,
            secondsSinceLastSample: lastSampleHostTime > 0 ? Self.now - lastSampleHostTime : nil,
            audioKeepAlive: keepAlive.isRunning,
            stemControls: stem.isActive,
            trackingEnabled: trackingEnabled,
            connectedHeadphones: connectedHeadphones?.name,
            soundOutput: AudioRouter.defaultOutput().map { ($0.name, $0.isBluetooth) },
            headphonesAsAudio: headphoneAudio != nil,
            motionLinkReported: motionLinkReported,
            motionRestarts: motionRestartCount,
            system: SystemInfo.summary,
            lastMotionError: lastMotionError
        )
        if snapshot != diagnostics { diagnostics = snapshot }
    }

    private func refreshPermissions() {
        var granted = false
        let trusted = EventSynthesizer.isTrusted
        if trusted != accessibilityTrusted {
            accessibilityTrusted = trusted
            granted = granted || trusted
            if !trusted, trackingEnabled { setTracking(false) }
            onStateChange?()
        }
        let auth = HeadphoneMotionCoordinator.coreMotionAuthorization
        if auth != motionAuthorization {
            motionAuthorization = auth
            granted = granted || auth == .authorized
            updateServices()
            onStateChange?()
        }
        autoStartIfReady()
        if !suppressAutoTour, granted, !settings.hasCompletedOnboarding { showTour() }
    }

    // MARK: Windows

    var windowOpener: ((String) -> Void)?
    var windowCloser: ((String) -> Void)?

    func showTour() {
        windowOpener?(WindowID.tour)
        NSApp.activate()
        DispatchQueue.main.async {
            NSApp.windows.first { $0.title == "Welcome to HeadPilot" }?.makeKeyAndOrderFront(nil)
        }
    }

    func showUpdate() {
        windowOpener?(WindowID.update)
        NSApp.activate()
    }

    func windowVisibilityChanged() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let titles: Set<String> = ["HeadPilot", "HeadPilot Settings", "Welcome to HeadPilot", UpdateView.windowTitle]
            let anyOpen = NSApp.windows.contains { $0.isVisible && titles.contains($0.title) }
            let policy: NSApplication.ActivationPolicy = anyOpen ? .regular : .accessory
            if NSApp.activationPolicy() != policy {
                NSApp.setActivationPolicy(policy)
                if anyOpen { NSApp.activate() }
            }
        }
    }

    /// Never restore a pre-nod position from a previous pointing session.
    private func resetClickTracking() {
        sequence.cancel()
        restMenu = RestMenuTrigger()
        edge = EdgeScroller()
        hover.reset()
        history.removeAll()
    }

    private func resetPointerState() {
        // A brief gap can occur while AppKit creates a panel. Never let an
        // in-progress check silently fall through to desktop input.
        cancelInteractions()
        calibration = nil
        latestSample = nil
        aim = AdaptiveAim()
        quality = TrackingQuality()
        idle = IdlePause()
        differentiator.reset()
        lastSampleSensorTime = nil
        smoother.reset()
        precisionRates.reset()
        nodNegation.reset()
        holdKeys.reset()
        holdKeyEngaged = false
        resetScroll()
        resetClickTracking()
        cursorOverlay.hide()
        cursor = nil
        lastFrame = nil
        lastFrameDelta = 0
    }

    private func motionStopped() {
        if check != nil { endGestureCheck() }
        releaseButtons()
        resetPointerState()
        gestures.reset()
        motionStreaming = false
        activeSource = .none
        live.hasData = false
        updateFrameTimer()
        onStateChange?()
    }

    private func headphonesChanged(connected: Bool) {
        if connected { motionLinkReported = true }
        refreshDevices()
        if connected {
            if trackingEnabled { routeAudioToHeadphonesIfNeeded() }
            if activeSource != motion.activeSource { releaseButtons() }
            resetPointerState()
            gestures.reset()
            activeSource = motion.activeSource
            toast("Head tracking connected", symbol: connectedHeadphones?.symbol ?? "headphones")
            onStateChange?()
        } else {
            motionStopped()
            if trackingEnabled { toast("Headphones disconnected", symbol: "exclamationmark.triangle.fill") }
        }
    }

    private func motionFailed(_ error: Error) {
        let ns = error as NSError
        lastMotionError = "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
        refreshPermissions()
        if motionAuthorization == .denied && !motion.isAndroidHIDAvailable {
            lastError = "Motion access is off. Turn on HeadPilot in System Settings › Privacy & Security."
        } else {
            Diagnostics.log.notice("Motion notice: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Motion → pointer & gestures

    private func handle(_ sample: MotionSample) {
        let hostNow = Self.now
        // A new sample can arrive before the next frame after a stall.
        if motionStreaming {
            let gap = hostNow - lastSampleHostTime
            let switched = activeSource != motion.activeSource
            if switched || gap > Self.motionStallInterval { releaseButtons() }
            if switched || gap > MotionDifferentiator.maxInterval {
                resetPointerState()
                gestures.reset(preservingHold: !switched)
            } else if gap > PointerSmoother.staleAfter {
                cancelInteractions()
                precisionRates.reset()
            }
        }
        lastSampleHostTime = hostNow
        sampleCount += 1

        if !motionStreaming {
            motionStreaming = true
            motionLinkReported = true
            activeSource = motion.activeSource
            motionRetryDelay = Self.initialMotionRetryDelay
            Diagnostics.log.notice("Motion samples arriving from \(self.activeSource.displayName, privacy: .public)")
            if motionAuthorization != .authorized && activeSource == .coreMotion { refreshPermissions() }
            updateFrameTimer()
            onStateChange?()
        } else if activeSource != motion.activeSource {
            activeSource = motion.activeSource
        }

        let prevTime = lastSampleSensorTime
        lastSampleSensorTime = sample.timestamp
        let sampleDt = prevTime.map { sample.timestamp - $0 } ?? 0

        let rates = differentiator.push(sample)

        latestSample = sample
        quality.add(interval: sampleDt)
        if let scope = launchCheck, trackingEnabled, let started = motionStartedAt, hostNow - started > 1.5 {
            launchCheck = nil
            startGestureCheck(scope: scope)
        }
        if check != nil {
            practiceRange.add(sample)
            advanceGestureCheck(now: hostNow, rates: rates)
        }
        if var session = calibration {
            if let rates { session.observe(sample, rates: rates, dt: sampleDt) }
            calibration = session
            return
        }
        if var wheel = menu {
            let choice = wheel.update(sample)
            menu = wheel
            if let choice {
                cancelInteractions()
                if choice != .cancel { perform(activeProfile.menuActions[choice.rawValue], at: cursor ?? synth.currentLocation()) }
            } else {
                menuOverlay.show(wheel, actions: activeProfile.menuActions, near: cursor ?? synth.currentLocation())
            }
            return
        }

        if checkAtLaunch { return }
        let settings = effective
        let holdMods = check == nil ? Self.holdModifiers(from: NSEvent.modifierFlags) : HoldModifiers()
        let typingFrozen = check == nil && settings.smartAssist.pauseWhileTyping && isRealUserTyping(at: hostNow)
        let wasIdle = idle.paused
        if check == nil && settings.interaction.idlePause && trackingEnabled && mode == .pointer && !isDragging && holdMods.isEmpty {
            _ = idle.update(sample)
        } else { idle = IdlePause() }
        if wasIdle != idle.paused {
            cancelInteractions()
            toast(idle.paused ? "Resting · move to wake" : "Tracking awake", symbol: "moon")
        }
        let owner = MotionOwner.resolve(calibrating: false, menu: false, sleeping: idle.paused,
                                        typing: typingFrozen, dragging: isDragging, scrolling: mode == .scroll,
                                        modifiers: holdMods, tools: settings.interaction.modifierTools)
        let blocked = owner == .sleeping || owner == .clutch || owner == .typing
        if owner == .modifiers && trackingEnabled {
            let out = holdKeys.update(modifiers: holdMods, rates: rates, dt: sampleDt,
                                      now: hostNow, settings: settings.holdKeys)
            holdKeyEngaged = out.suppressesPointer
            if let action = out.action {
                lastTriggerDescription = "\(out.activeChord?.modifierDisplay ?? "Hold key") → \(action.displayName)"
                perform(action, at: cursor ?? synth.currentLocation())
            }
        } else {
            holdKeys.reset()
            holdKeyEngaged = false
        }
        if blocked || owner == .modifiers || owner == .drag {
            releaseGuard.engage()
            resetClickTracking()
        } else { releaseGuard.update(rates: rates, now: hostNow) }

        var enabled = releaseGuard.waiting ? Set<HeadGesture>() : owner.allowedGestures(settings.actions)
        if owner == .pointer && !releaseGuard.waiting && nodCalibration != nil { enabled.insert(.nod) }
        gestures.distinctNodDirections = settings.nodRightClickEnabled || nodCalibration != nil
        gestures.doubleNodMode = settings.interaction.doubleNod && settings.actions[.nod] == .leftClick && nodCalibration == nil
        let previouslyHeld = gestures.chinHeld
        let event = gestures.process(sample, enabled: enabled)
        if previouslyHeld != gestures.chinHeld, check != nil {
            Diagnostics.log.notice("Practice chin held: \(self.gestures.chinHeld, privacy: .public)")
        }
        if let event {
            Diagnostics.log.notice("Gesture \(event.gesture.rawValue, privacy: .public) (\(String(format: "%.1f", event.magnitude), privacy: .public)°)")
            if event.gesture == .nod {
                lastNodDepth = event.magnitude
                if !event.isUpward { nodCalibration?.append(event.magnitude) }
            }
            if mode == .pointer && settings.smartAssist.nodNegation {
                nodNegation.notifyGestureFired(now: hostNow)
            }
            let start = event.startTime + (hostNow - sample.timestamp)
            handle(trigger: Trigger(event.gesture), gestureStart: start, isUpwardNod: event.isUpward)
        }
        if gestures.chinHeld || gestures.tiltActive {
            resetClickTracking()
        } else if gestures.suppressesRest {
            hover.interruptRest()
        }

        if trackingEnabled && !holdKeyEngaged && !blocked && mode == .scroll && settings.pointer.scrollStyle == .continuous {
            continuousScrollVelocity = continuousScroll.velocity(for: sample, settings: settings.pointer)
        } else {
            continuousScrollVelocity = .zero
            if mode != .scroll { continuousScroll.reset() }
        }

        guard let rates else {
            precisionRates.reset()
            return
        }
        let rollDegrees = AngleMath.degrees(sample.roll)

        if trackingEnabled && !holdKeyEngaged && !blocked {
            // The HID bridge timestamps packet delivery. CoreMotion supplies sensor timestamps.
            let stabilized = mode == .pointer ? aim.filter(rates, dt: sampleDt, enabled: settings.smartAssist.tremorCompensation) : rates
            let aimRates = mode == .pointer && activeSource == .androidHID && settings.smartAssist.precisionAim
                ? precisionRates.filter(stabilized, dt: sampleDt)
                : stabilized
            let effectiveRates = (mode == .pointer)
                ? nodNegation.filter(
                    rates: aimRates,
                    now: hostNow,
                    enabled: settings.smartAssist.nodNegation && !isDragging,
                    armedForClick: hover.doubleClickArmed
                )
                : rates
            let baseVelocity = PointerMapper.cursorVelocity(rates: effectiveRates, settings: settings.pointer)
            let finalVelocity = (mode == .pointer)
                ? SmartPointerAssist.adjustedVelocity(
                    baseVelocity,
                    rates: effectiveRates,
                    overClickable: hover.nearClickable,
                    enabled: settings.smartAssist.precisionAim
                )
                : baseVelocity
            let precise = settings.interaction.modifierTools && holdMods == [.shift] && mode == .pointer
            smoother.setTarget(finalVelocity * (precise ? 0.35 : 1), at: hostNow)
        } else if holdKeyEngaged || blocked {
            precisionRates.reset()
            smoother.reset()
        }

        if hostNow - lastLivePublish > 0.1 {
            lastLivePublish = hostNow
            live = LiveReadout(
                hasData: true,
                yaw: AngleMath.degrees(sample.yaw),
                pitch: AngleMath.degrees(sample.pitch),
                roll: rollDegrees,
                yawRate: rates.yaw,
                pitchRate: rates.pitch,
                hz: quality.hz, jitterMS: quality.jitterMS, noise: aim.noise, smoothing: frameSmoothing,
                gaps: quality.gaps, activity: activityDescription(owner),
                relativeRoll: gestures.relativeRoll(rollDegrees)
            )
        }
    }

    private var frameSmoothing: Double {
        aim.smoothing(base: effective.pointer.smoothing, enabled: mode == .pointer && effective.smartAssist.adaptiveSmoothing)
    }

    private func frame() {
        let settings = effective
        let now = Self.now
        let dt = min(max(now - (lastFrame ?? now), 0), 0.05)
        lastFrame = now

        if checkAtLaunch { return }
        if let check {
            // All motion stays on a virtual practice surface, including the hover target.
            let delta = smoother.step(now: now, dt: dt, smoothing: frameSmoothing)
            guard now - lastSampleHostTime <= PointerSmoother.staleAfter, !releaseGuard.waiting else { return }
            if let anchor = sequence.anchor,
               sequence.advance(at: anchor, now: now, radius: settings.dwell.radius,
                                inMotion: gestures.suppressesRest) == .single {
                sendNod(.leftClick, point: .zero)
            }
            guard check.step == .hover, !gestures.suppressesRest else { return }
            practicePoint += delta
            let update = hover.update(position: practicePoint, now: now, settings: settings)
            if let id = update.probeID { hover.resolve(.singleActionControl, for: id) }
            if update.fireHover { handle(trigger: .dwell, gestureStart: nil) }
            return
        }

        // Release hold-key lock immediately if user released the modifier keys between motion packets.
        let currentMods = Self.holdModifiers(from: NSEvent.modifierFlags)
        if holdKeyEngaged, currentMods.isEmpty {
            holdKeys.reset()
            holdKeyEngaged = false
        }

        let typingActive = isRealUserTyping(at: now)
        let typingPaused = settings.smartAssist.pauseWhileTyping && !isDragging && currentMods.isEmpty && typingActive
        let fresh = now - lastSampleHostTime <= PointerSmoother.staleAfter
        if !fresh && menu != nil { cancelInteractions() }
        let clutch = settings.interaction.modifierTools && currentMods == [.control, .shift]
        if holdKeyEngaged || typingPaused || idle.paused || menu != nil || calibration != nil || clutch {
            resetClickTracking()
            cursorOverlay.update(dwellProgress: nil, at: cursor ?? synth.currentLocation())
            return
        }

        if now < multiClickFreezeUntil {
            return
        }

        // Let the smoother decelerate through short Bluetooth gaps. Hover and
        // continuous scrolling still require fresh input.
        var delta = smoother.step(now: now, dt: dt, smoothing: frameSmoothing)
        syncCursorWithSystem()
        guard var position = cursor else { return }

        switch mode {
        case .pointer:
            if fresh, !isDragging, currentMods.isEmpty, !typingActive, !gestures.suppressesRest,
               !releaseGuard.waiting, settings.smartAssist.magneticTargets, let magnet = hover.magnet {
                delta = magnet.adjusted(delta, from: Vec2(position.x, position.y), speed: aim.speed)
            }
            if delta.length > 0.01 {
                let next = screens.clamp(CGPoint(x: position.x + delta.x, y: position.y + delta.y), from: position)
                lastFrameDelta = hypot(next.x - position.x, next.y - position.y)
                position = next
                cursor = next
                post(next)
            } else {
                lastFrameDelta = 0
            }
        case .scroll:
            let stepDelta: Vec2
            if settings.pointer.scrollStyle == .continuous {
                stepDelta = fresh ? continuousScrollVelocity * dt : .zero
            } else {
                stepDelta = delta * (0.6 * settings.pointer.scrollSpeed)
            }
            if stepDelta == .zero {
                scrollRemainder = .zero
            } else {
                scrollRemainder += stepDelta
                let sx = scrollRemainder.x.rounded(.towardZero)
                let sy = scrollRemainder.y.rounded(.towardZero)
                if sx != 0 || sy != 0 {
                    scrollRemainder -= Vec2(sx, sy)
                    let sign: Double = settings.pointer.invertScroll ? 1 : -1
                    let clampedY = Self.clampScrollDelta(sy * sign)
                    let clampedX = Self.clampScrollDelta(sx * sign)
                    if clampedY != 0 || clampedX != 0 {
                        synth.scroll(vertical: clampedY, horizontal: clampedX)
                    }
                }
            }
        }

        guard fresh else {
            resetClickTracking()
            cursorOverlay.update(dwellProgress: nil, at: position)
            return
        }
        history.append(Vec2(position.x, position.y), at: now)

        guard mode == .pointer, !isDragging, !typingActive, currentMods.isEmpty, !releaseGuard.waiting else {
            resetClickTracking()
            cursorOverlay.update(dwellProgress: nil, at: position)
            return
        }

        let point = Vec2(position.x, position.y)
        if let anchor = sequence.anchor {
            if sequence.advance(at: point, now: now, radius: settings.dwell.radius,
                                inMotion: gestures.suppressesRest) == .single {
                sendNod(.leftClick, point: CGPoint(x: anchor.x, y: anchor.y))
            }
            cursorOverlay.update(dwellProgress: nil, at: position)
            return
        }
        if gestures.suppressesRest {
            edge = EdgeScroller()
            restMenu.cancelCountdown()
            cursorOverlay.update(dwellProgress: nil, at: position)
            return
        }
        if settings.interaction.readingMode && settings.interaction.edgeScroll {
            let screen = screens.display(containing: position)
            let y = position.y - screen.minY
            let velocity = edge.velocity(y: y, height: screen.height, now: now)
            if y < 14 || y >= screen.height - 14 {
                restMenu = RestMenuTrigger()
                if velocity != 0 {
                    scrollRemainder.y += velocity * dt * settings.pointer.scrollSpeed * (settings.pointer.invertScroll ? -1 : 1)
                    let whole = scrollRemainder.y.rounded(.towardZero)
                    scrollRemainder.y -= whole
                    if whole != 0 { synth.scroll(vertical: Self.clampScrollDelta(whole), horizontal: 0) }
                }
                return
            }
        }
        if settings.interaction.restMenu && restMenu.update(position: point, now: now, radius: settings.dwell.radius) {
            toggleMenu()
            return
        }

        let update = hover.update(position: point, now: now, settings: settings)
        if let id = update.probeID {
            ClickableProbe.inspectTarget(position) { [weak self] kind, magnet in
                self?.hover.resolve(kind, for: id, magnet: magnet)
            }
        }
        cursorOverlay.update(
            dwellProgress: update.dwellProgress,
            doubleClickProgress: update.doubleClickProgress,
            doubleClickArmed: hover.doubleClickArmed,
            at: position
        )
        if update.fireHover { handle(trigger: .dwell, gestureStart: nil) }
    }

    private static func clampScrollDelta(_ raw: Double) -> Int32 {
        guard raw.isFinite else { return 0 }
        let clamped = min(max(raw, -10_000), 10_000)
        return Int32(clamped)
    }

    private static func holdModifiers(from flags: NSEvent.ModifierFlags) -> HoldModifiers {
        var m: HoldModifiers = []
        if flags.contains(.command) { m.insert(.command) }
        if flags.contains(.shift) { m.insert(.shift) }
        if flags.contains(.option) { m.insert(.option) }
        if flags.contains(.control) { m.insert(.control) }
        return m
    }

    private func isRealUserTyping(at now: TimeInterval) -> Bool {
        let age = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        guard age < 1.25 else { return false }
        let syntheticAge = now - lastSyntheticKeyTime
        if syntheticAge >= 0 && syntheticAge < 1.35 && abs(age - syntheticAge) < 0.15 {
            return false
        }
        return true
    }

    private func syncCursorWithSystem() {
        let actual = synth.currentLocation()
        guard let ours = cursor else {
            cursor = actual
            lastPosted = [actual]
            return
        }
        let tolerance = max(6, lastFrameDelta * 2 + 6)
        let candidates = lastPosted.isEmpty ? [ours] : lastPosted
        let isOurs = candidates.contains { hypot($0.x - actual.x, $0.y - actual.y) <= tolerance }
        if !isOurs {
            cursor = actual
            lastPosted = [actual]
            smoother.reset()
            precisionRates.reset()
            resetClickTracking()
        }
    }

    private func post(_ point: CGPoint) {
        synth.move(to: point)
        lastPosted.append(point)
        if lastPosted.count > 3 { lastPosted.removeFirst(lastPosted.count - 3) }
    }

    // MARK: Triggers → actions

    private func handle(trigger: Trigger, gestureStart: TimeInterval?, isUpwardNod: Bool = false) {
        let settings = effective
        let action = settings.actions[trigger]
        guard menu == nil, calibration == nil, !idle.paused else { return }
        if action.isClick && (gestures.chinHeld || isDragging) { return }
        if trigger.isStem && (holdKeyEngaged || gestures.suppressesRest || releaseGuard.waiting) { return }
        if trigger != .nod || isUpwardNod { sequence.cancel() }
        guard action != .none else { return }
        guard trackingEnabled || action == .toggleTracking else { return }
        if !suppressAutoTour, action == .toggleTracking, trigger.headGesture != nil, !settings.hasCompletedOnboarding { return }
        guard accessibilityTrusted || !action.needsAccessibility else {
            toast("Allow Accessibility to click", symbol: "lock.shield")
            return
        }

        var point = cursor ?? synth.currentLocation()
        if let start = gestureStart, let gesture = trigger.headGesture, check == nil, trackingEnabled, mode == .pointer {
            if let before = history.gesturePosition(for: gesture, startingAt: start, stabilize: settings.smartAssist.nodNegation) {
                let moved = cursor.map { hypot($0.x - before.x, $0.y - before.y) > 1.0 } ?? true
                point = CGPoint(x: before.x, y: before.y)
                cursor = point
                if moved { post(point) }
                smoother.reset()
                precisionRates.reset()
                if settings.smartAssist.nodNegation {
                    nodNegation.notifyGestureFired(now: Self.now)
                }
            }
        }

        if trigger == .nod && !isUpwardNod && gestures.doubleNodMode {
            hover.reset()
            if sequence.nod(at: Vec2(point.x, point.y), now: Self.now, radius: settings.dwell.radius) == .double {
                sendNod(.doubleClick, point: point)
                releaseGuard.engage()
            }
            return
        }
        var effectiveAction = action
        if trigger == .nod, isUpwardNod, settings.nodRightClickEnabled {
            effectiveAction = .rightClick
            lastTriggerDescription = "Nod up → Right click"
        } else if trigger == .nod, !isUpwardNod, settings.nodDoubleClickEnabled,
                  hover.consumeDoubleClick(at: Vec2(point.x, point.y), now: Self.now) {
            effectiveAction = .doubleClick
            lastTriggerDescription = "Hold + nod → Double click"
        } else {
            lastTriggerDescription = "\(trigger.displayName) → \(effectiveAction.displayName)"
        }

        if check != nil {
            check?.record(trigger: trigger, action: effectiveAction, upward: isUpwardNod, now: Self.now)
            Diagnostics.log.notice("Practice \(trigger.rawValue, privacy: .public) → \(effectiveAction.rawValue, privacy: .public)")
            return
        }
        Diagnostics.log.notice("Trigger \(trigger.rawValue, privacy: .public) → \(effectiveAction.rawValue, privacy: .public)")
        perform(effectiveAction, at: point, fromHover: trigger == .dwell)
        lastTriggerEvent = TriggerEvent(trigger: trigger, action: effectiveAction)
    }

    func perform(_ action: PointerAction, at point: CGPoint, fromHover: Bool = false) {
        guard !checkAtLaunch, check == nil, calibration == nil, menu == nil else { return }
        if action.isClick && gestures.chinHeld && action != .toggleDrag { return }
        if isDragging && action.isClick && action != .toggleDrag { return }
        if action.isClick { sequence.cancel() }
        // A hover selection keeps the original rest time for the follow-up nod.
        if action.isClick && !(fromHover && action == .leftClick) { hover.reset() }
        switch action {
        case .none:
            return
        case .runShortcut:
            runShortcut()
        case .leftClick:
            multiClickFreezeUntil = Self.now + 0.03
            synth.click(.left, at: point)
            clickFeedback(at: point)
        case .rightClick:
            multiClickFreezeUntil = Self.now + 0.03
            synth.click(.right, at: point)
            clickFeedback(at: point)
            toast("Right click", symbol: "contextualmenu.and.cursorarrow")
        case .doubleClick:
            multiClickFreezeUntil = Self.now + 0.14
            synth.click(.left, at: point, count: 2)
            clickFeedback(at: point)
            toast("Double click", symbol: "cursorarrow.click.2")
        case .middleClick:
            synth.click(.center, at: point)
            clickFeedback(at: point)
        case .toggleDrag:
            guard trackingEnabled, accessibilityTrusted, mode == .pointer else { return }
            cancelInteractions()
            if isDragging { endDrag(at: point) } else { beginDrag(at: point) }
            onStateChange?()
        case .toggleScrollMode:
            setMode(mode == .pointer ? .scroll : .pointer)
        case .toggleTracking:
            toggleTracking()
        case .recenter:
            cancelInteractions()
            motion.recenter()
            let r = screens.display(containing: point)
            let center = CGPoint(x: r.midX, y: r.midY)
            cursor = center
            post(center)
            smoother.reset()
            precisionRates.reset()
            resetClickTracking()
            gestures.reset()
            resetScroll()
            toast("Recentered", symbol: "scope")
        case .missionControl, .appWindows, .previousSpace, .nextSpace,
             .back, .forward, .screenshot, .screenshotSelection, .zoomIn, .zoomOut:
            if let shortcut = action.keyShortcut {
                lastSyntheticKeyTime = Self.now
                synth.keyStroke(shortcut.key, flags: shortcut.flags)
                toast(action.displayName, symbol: action.symbol)
            }
        case .playPause, .nextTrack, .previousTrack, .volumeUp, .volumeDown, .mute:
            if let keyType = action.mediaKeyType {
                synth.postMediaKey(keyType)
                toast(action.displayName, symbol: action.symbol)
            }
        }
    }

    private func resetScroll() {
        continuousScroll.reset()
        continuousScrollVelocity = .zero
        scrollRemainder = .zero
    }

    private func beginDrag(at point: CGPoint) {
        synth.leftDown(at: point)
        isDragging = true
        Diagnostics.log.notice("Drag started")
        clickFeedback(at: point)
        toast("Dragging · ⌃⌥D to drop", symbol: "hand.draw.fill")
    }

    private func endDrag(at point: CGPoint) {
        synth.leftUp(at: point)
        isDragging = false
        Diagnostics.log.notice("Drag released")
        clickFeedback(at: point)
    }

    private func releaseButtons() {
        if synth.isLeftButtonDown { synth.leftUp(at: cursor ?? synth.currentLocation()) }
        isDragging = false
    }

    private func clickFeedback(at point: CGPoint) {
        if settings.showClickPulse { cursorOverlay.pulse(at: point) }
    }

    private func toast(_ text: String, symbol: String) {
        guard settings.showHUD else { return }
        hud.show(text, symbol: symbol, near: cursor ?? synth.currentLocation())
    }

    private func registerHotKeys() {
        let mods = HotKey.modifiers
        hotKeys.register(id: HotKey.menu.id, keyCode: HotKey.menu.keyCode, modifiers: mods) { [weak self] in
            self?.toggleMenu()
        }
        hotKeys.register(id: HotKey.toggleTracking.id, keyCode: HotKey.toggleTracking.keyCode, modifiers: mods) { [weak self] in
            self?.toggleTracking()
        }
        hotKeys.register(id: HotKey.scrollMode.id, keyCode: HotKey.scrollMode.keyCode, modifiers: mods) { [weak self] in
            guard let self, self.trackingEnabled else { return }
            self.setMode(self.mode == .pointer ? .scroll : .pointer)
        }
        hotKeys.register(id: HotKey.recenter.id, keyCode: HotKey.recenter.keyCode, modifiers: mods) { [weak self] in
            self?.recenterNow()
        }
        hotKeys.register(id: HotKey.drag.id, keyCode: HotKey.drag.keyCode, modifiers: mods) { [weak self] in
            guard let self, self.trackingEnabled, self.accessibilityTrusted else { return }
            self.perform(.toggleDrag, at: self.cursor ?? self.synth.currentLocation())
        }
        hotKeys.register(id: HotKey.rightClick.id, keyCode: HotKey.rightClick.keyCode, modifiers: mods) { [weak self] in
            guard let self, self.trackingEnabled, self.accessibilityTrusted else { return }
            self.perform(.rightClick, at: self.cursor ?? self.synth.currentLocation())
        }
    }

    // MARK: Menu bar state

    var menuBarSymbol: String {
        if !trackingEnabled { return "pause.circle" }
        if !motionStreaming {
            return connectedHeadphones?.symbol ?? "headphones"
        }
        if isDragging { return "hand.draw.fill" }
        if mode == .scroll { return "arrow.up.and.down.circle.fill" }
        return connectedHeadphones?.motionProtocol == .coreMotion ? "cursorarrow.motionlines" : "headphones.circle.fill"
    }

    var statusText: String {
        if !accessibilityTrusted { return "Needs Accessibility permission" }
        if !trackingEnabled { return "Paused" }
        if needsAudioHandoff && !motionStreaming { return "Choose headphones in Sound" }
        if !motionStreaming {
            if let d = connectedHeadphones { return "\(d.name) · waiting for motion" }
            return "Waiting for headphones…"
        }
        if isDragging { return "Dragging · ⌃⌥D to drop" }
        if idle.paused { return "Resting · move to wake" }
        if check != nil { return "Gesture practice" }
        if calibration != nil { return "Calibrating" }
        if gestures.chinHeld { return "Chin down · clicks blocked" }
        let dev = connectedHeadphones?.name ?? activeSource.displayName
        return mode == .scroll ? "\(dev) · Scroll mode" : "\(dev) · Tracking"
    }
}

extension AppController {
    private func activityDescription(_ owner: MotionOwner) -> String {
        if owner == .drag { return "Dragging · ⌃⌥D to drop" }
        if owner != .pointer { return String(describing: owner).capitalized }
        if releaseGuard.waiting { return "Waiting for steady input" }
        if gestures.chinHeld { return "Chin down · lift to resume" }
        if gestures.tiltActive { return "Tilt · return upright" }
        if gestures.suppressesRest { return "Moving" }
        if hover.doubleClickArmed { return "Ready for a 2× nod" }
        if hover.overClickable { return "Over a control" }
        return "Ready for gestures"
    }

    func startGestureCheck(scope: GestureCheck.Scope = .all) {
        guard check == nil, trackingEnabled, motionStreaming, mode == .pointer, !isDragging,
              menu == nil, calibration == nil, nodCalibration == nil else { return }
        cancelInteractions()
        gestures.reset()
        idle = IdlePause()
        practiceRange = PracticeRange()
        practiceStillSince = nil
        check = GestureCheck(now: Self.now, settings: effective, scope: scope)
        checkOverlay.onClose = { [weak self] in self?.endGestureCheck() }
        Diagnostics.log.notice("Practice started. Post access: \(CGPreflightPostEventAccess(), privacy: .public)")
    }

    private func advanceGestureCheck(now: Double, rates: AngularRates?) {
        guard var current = check else { return }
        let previous = current.step
        if let rates, !gestures.suppressesRest, max(abs(rates.yaw), abs(rates.pitch), abs(rates.roll)) < 25 {
            practiceStillSince = practiceStillSince ?? now
        } else {
            practiceStillSince = nil
        }
        current.update(now: now, chinHeld: gestures.chinHeld, settled: now - (practiceStillSince ?? now) >= 0.24)
        check = current
        if current.finished { endGestureCheck(); return }
        if current.step != previous {
            let summary = "Practice after \(previous.rawValue): \(current.passed) passed, \(current.missed) missed, \(current.conflicts) conflicts. \(Int(quality.hz.rounded())) Hz, \(quality.gaps) gaps. Held: \(gestures.chinHeld), tilt: \(gestures.tiltActive), waiting: \(releaseGuard.waiting)"
            let spans = practiceRange.summary
            Diagnostics.log.notice("\(summary, privacy: .public) \(spans, privacy: .public)")
            practiceRange = PracticeRange()
            if previous == .ready {
                gestures.reset()
                cancelInteractions()
            }
            if current.step == .hover {
                hover.reset()
                practicePoint = Vec2(effective.dwell.radius * 2, 0)
                _ = hover.update(position: .zero, now: now, settings: effective)
            }
        }
        if now - checkDisplayTime >= 0.08 {
            checkDisplayTime = now
            checkOverlay.show(current, now: now, hz: quality.hz)
        }
    }

    private func endGestureCheck() {
        check = nil
        checkOverlay.hide()
        gestures.reset(preservingHold: true)
        cancelInteractions()
        if ProcessInfo.processInfo.environment["HEADPILOT_GESTURE_CHECK"] != nil {
            reportUntil = Self.now + 90
        }
        Diagnostics.log.notice("Practice ended")
    }

    private func rebuildProfile() {
        let profile = settings.interaction.profiles[frontBundleID] ?? .standard
        if activeProfile != profile { activeProfile = profile }
        effective = profile.applying(to: settings)
    }

    private func applicationChanged() {
        let identifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        guard identifier != frontBundleID else { return }
        frontBundleID = identifier
        if calibration != nil && identifier != Bundle.main.bundleIdentifier { finishCalibration(apply: false) }
        cancelInteractions()
        rebuildProfile()
        onStateChange?()
    }

    private func cancelInteractions() {
        releaseGuard.engage()
        resetClickTracking()
        holdKeys.reset()
        holdKeyEngaged = false
        smoother.reset()
        precisionRates.reset()
        nodNegation.reset()
        resetScroll()
        cursorOverlay.hide()
        if menu != nil {
            menu = nil
            menuOverlay.hide()
        }
    }

    func startCalibration() {
        guard check == nil, trackingEnabled, motionStreaming, !isDragging, menu == nil, nodCalibration == nil, mode == .pointer else { return }
        cancelInteractions()
        calibration = PersonalCalibration()
    }

    func finishCalibration(apply: Bool) {
        let proposal = calibration?.suggestion
        calibration = nil
        gestures.reset()
        resetPointerState()
        if apply, let proposal { settings = proposal.applied(to: settings) }
    }

    func toggleMenu() {
        if menu != nil { cancelInteractions(); return }
        guard check == nil, trackingEnabled, !isDragging, mode == .pointer, calibration == nil, !idle.paused,
              !gestures.chinHeld, let latestSample, Self.now - lastSampleHostTime <= PointerSmoother.staleAfter else { return }
        cancelInteractions()
        let wheel = DirectionMenu(start: latestSample)
        menu = wheel
        menuOverlay.show(wheel, actions: activeProfile.menuActions, near: cursor ?? synth.currentLocation())
    }

    private func sendNod(_ action: PointerAction, point: CGPoint) {
        guard trackingEnabled, accessibilityTrusted, !isDragging, !gestures.chinHeld else { return }
        if check != nil {
            check?.record(trigger: .nod, action: action, upward: false, now: Self.now)
            return
        }
        lastTriggerDescription = action == .doubleClick ? "Double nod → Double click" : "Nod → Left click"
        perform(action, at: point)
        lastTriggerEvent = TriggerEvent(trigger: .nod, action: action)
    }

    private func runShortcut() {
        let name = settings.interaction.shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("-") else {
            toast("Set a Shortcut name in Smart Controls", symbol: "command.square")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", name]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.terminationHandler = { [weak self] task in
            if task.terminationStatus != 0 {
                Task { @MainActor in self?.toast("Shortcut failed", symbol: "exclamationmark.triangle") }
            }
        }
        do { try process.run() }
        catch { toast("Couldn’t launch Shortcuts", symbol: "exclamationmark.triangle") }
    }

    func openGuide() {
        let fallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("docs/gestures.html")
        let url = Bundle.main.url(forResource: "gestures", withExtension: "html") ?? fallback
        if !NSWorkspace.shared.open(url) { lastError = "The gesture guide is missing from this build." }
    }
}
