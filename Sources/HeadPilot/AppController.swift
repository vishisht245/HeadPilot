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

    private var differentiator = MotionDifferentiator()
    private var gestures: GestureDetector
    private var holdKeys = HoldKeyDetector()
    private var continuousScroll = ContinuousScrollTracker()
    private var continuousScrollVelocity = Vec2.zero
    private var smoother = PointerSmoother()
    private var nodNegation = NodNegationFilter()
    private var stabilityDoubleClick = StabilityDoubleClickTracker()
    private var doubleClickArmed = false
    private var doubleClickChargeProgress: Double?
    private var dwell: DwellDetector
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
    private var probedAnchor = -1
    private var probedAnchorPosition: CGPoint?
    private var firedHoverPosition: CGPoint?
    private var anchorTarget: ClickableProbe.TargetKind?
    private static let calibrationNodAmplitude = 4.0
    private var sampleCount = 0
    private var housekeepingTicks = 0
    private var motionStartedAt: TimeInterval?
    private var lastMotionRestart: TimeInterval = 0
    private var motionRetryDelay: TimeInterval = AppController.initialMotionRetryDelay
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
        dwell = DwellDetector(settings: loaded.dwell)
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
                MainActor.assumeIsolated { self?.releaseButtons() }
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
        differentiator.reset()
        smoother.reset()
        nodNegation.reset()
        resetDoubleClickState()
        holdKeys.reset()
        holdKeyEngaged = false
        resetScroll()
        cursor = nil
        lastFrame = nil
        lastSampleSensorTime = nil
        if !on {
            releaseButtons()
            dwell.reset()
            resetAnchorProbe()
            cursorOverlay.hide()
        }
        updateServices()
        onStateChange?()
        if announce {
            toast(on ? "Head tracking on" : "Head tracking paused",
                  symbol: on ? "cursorarrow.motionlines" : "pause.circle.fill")
        }
    }

    func setMode(_ newMode: TrackingMode) {
        guard newMode != mode else { return }
        if isDragging { endDrag(at: cursor ?? synth.currentLocation()) }
        mode = newMode
        resetScroll()
        smoother.reset()
        nodNegation.reset()
        resetDoubleClickState()
        dwell.reset()
        resetAnchorProbe()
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
            motionStreaming = false
            activeSource = .none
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
        dwell.settings = settings.dwell
        if !settings.smartAssist.nodNegation { nodNegation.reset() }
        if !settings.smartAssist.holdStillDoubleClick {
            resetDoubleClickState()
        }
        if !settings.dwell.enabled && !settings.smartAssist.holdStillDoubleClick { cursorOverlay.hide() }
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

        if motionStreaming, now - lastSampleHostTime > 1.5 {
            motionStreaming = false
            activeSource = .none
            smoother.reset()
            nodNegation.reset()
            resetDoubleClickState()
            resetAnchorProbe()
            holdKeys.reset()
            holdKeyEngaged = false
            resetScroll()
            live.hasData = false
            if isDragging { endDrag(at: cursor ?? synth.currentLocation()) }
            updateFrameTimer()
            onStateChange?()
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

    private func headphonesChanged(connected: Bool) {
        if connected { motionLinkReported = true }
        refreshDevices()
        if connected {
            if trackingEnabled { routeAudioToHeadphonesIfNeeded() }
            differentiator.reset()
            gestures.resetTiltBaseline()
            holdKeys.reset()
            holdKeyEngaged = false
            activeSource = motion.activeSource
            toast("Head tracking connected", symbol: connectedHeadphones?.symbol ?? "headphones")
        } else {
            motionStreaming = false
            activeSource = .none
            smoother.reset()
            nodNegation.reset()
            resetDoubleClickState()
            resetAnchorProbe()
            holdKeys.reset()
            holdKeyEngaged = false
            resetScroll()
            live.hasData = false
            releaseButtons()
            updateFrameTimer()
            if trackingEnabled { toast("Headphones disconnected", symbol: "exclamationmark.triangle.fill") }
        }
        onStateChange?()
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

        // Check Hold-Key Modifier Modes using exact inter-sample angular displacement.
        let holdMods = Self.holdModifiers(from: NSEvent.modifierFlags)
        if trackingEnabled, !isDragging, !holdMods.isEmpty {
            let out = holdKeys.update(
                modifiers: holdMods,
                rates: rates,
                dt: sampleDt,
                now: hostNow,
                settings: settings.holdKeys
            )
            holdKeyEngaged = out.suppressesPointer
            if let action = out.action {
                lastTriggerDescription = "\(out.activeChord?.modifierDisplay ?? "Hold key") → \(action.displayName)"
                perform(action, at: cursor ?? synth.currentLocation())
            }
        } else {
            holdKeys.reset()
            holdKeyEngaged = false
        }

        // Only detect head gestures when not actively steering a hold-key shortcut.
        var enabled = holdKeyEngaged ? Set<HeadGesture>() : settings.actions.enabledHeadGestures
        if !holdKeyEngaged, nodCalibration != nil { enabled.insert(.nod) }
        if let event = gestures.process(sample, enabled: enabled) {
            Diagnostics.log.notice("Gesture \(event.gesture.rawValue, privacy: .public) (\(String(format: "%.1f", event.magnitude), privacy: .public)°)")
            if event.gesture == .nod {
                lastNodDepth = event.magnitude
                nodCalibration?.append(event.magnitude)
            }
            if mode == .pointer && settings.smartAssist.nodNegation {
                nodNegation.notifyGestureFired(now: hostNow)
            }
            let start = event.startTime + (hostNow - sample.timestamp)
            handle(trigger: Trigger(event.gesture), gestureStart: start, isUpwardNod: event.isUpward)
        }

        let typingFrozen = settings.smartAssist.pauseWhileTyping
            && !isDragging
            && holdMods.isEmpty
            && isRealUserTyping(at: hostNow)

        if trackingEnabled && !holdKeyEngaged && !typingFrozen && mode == .scroll && settings.pointer.scrollStyle == .continuous {
            continuousScrollVelocity = continuousScroll.velocity(for: sample, settings: settings.pointer)
        } else {
            continuousScrollVelocity = .zero
            if mode != .scroll { continuousScroll.reset() }
        }

        guard let rates else { return }
        let rollDegrees = AngleMath.degrees(sample.roll)

        if trackingEnabled && !holdKeyEngaged && !typingFrozen {
            let effectiveRates = (mode == .pointer)
                ? nodNegation.filter(
                    rates: rates,
                    now: hostNow,
                    enabled: settings.smartAssist.nodNegation,
                    armedForClick: doubleClickArmed
                )
                : rates
            let baseVelocity = PointerMapper.cursorVelocity(rates: effectiveRates, settings: settings.pointer)
            let finalVelocity = (mode == .pointer)
                ? SmartPointerAssist.adjustedVelocity(
                    baseVelocity,
                    rates: effectiveRates,
                    overClickable: anchorTarget?.isClickable == true,
                    enabled: settings.smartAssist.precisionAim
                )
                : baseVelocity
            smoother.setTarget(finalVelocity, at: hostNow)
        } else if holdKeyEngaged || typingFrozen {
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
                relativeRoll: gestures.relativeRoll(rollDegrees)
            )
        }
    }

    private func frame() {
        let now = Self.now
        let dt = min(max(now - (lastFrame ?? now), 0), 0.05)
        lastFrame = now

        // Release hold-key lock immediately if user released the modifier keys between motion packets.
        let currentMods = Self.holdModifiers(from: NSEvent.modifierFlags)
        if holdKeyEngaged, currentMods.isEmpty {
            holdKeys.reset()
            holdKeyEngaged = false
        }

        let typingPaused = settings.smartAssist.pauseWhileTyping
            && !isDragging
            && currentMods.isEmpty
            && isRealUserTyping(at: now)

        if holdKeyEngaged || typingPaused {
            if typingPaused {
                dwell.reset()
                resetAnchorProbe()
                resetDoubleClickState()
            }
            cursorOverlay.update(dwellProgress: nil, doubleClickProgress: nil, doubleClickArmed: false, at: cursor ?? synth.currentLocation())
            return
        }

        if now < multiClickFreezeUntil {
            return
        }

        let delta = smoother.step(now: now, dt: dt, smoothing: settings.pointer.smoothing)
        syncCursorWithSystem()
        guard var position = cursor else { return }

        switch mode {
        case .pointer:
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
                let isFresh = (now - lastSampleHostTime) <= PointerSmoother.staleAfter
                stepDelta = isFresh ? (continuousScrollVelocity * dt) : .zero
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

        history.append(Vec2(position.x, position.y), at: now)

        let typingActive = isRealUserTyping(at: now)
        if mode == .pointer, motionStreaming, !isDragging, !typingActive {
            let allowDwell = settings.dwell.enabled && settings.actions[.dwell] != .none
            let doubleClickPossible = settings.smartAssist.holdStillDoubleClick && settings.actions[.nod] == .leftClick
            let shouldTrackAnchor = allowDwell || doubleClickPossible || settings.smartAssist.precisionAim
            let doubleRadius = max(settings.dwell.radius, 24)
            var progress: Double?
            var fired = false

            if shouldTrackAnchor {
                let update = dwell.update(position: Vec2(position.x, position.y), time: now)
                let anchor = dwell.anchorID

                if let prev = probedAnchorPosition,
                   hypot(position.x - prev.x, position.y - prev.y) > doubleRadius {
                    anchorTarget = nil
                    probedAnchorPosition = nil
                }
                if let firedPos = firedHoverPosition,
                   hypot(position.x - firedPos.x, position.y - firedPos.y) > doubleRadius {
                    firedHoverPosition = nil
                }

                if settings.dwell.smart, probedAnchor != anchor, (update.progress != nil || update.fired) {
                    probedAnchor = anchor
                    probedAnchorPosition = position
                    ClickableProbe.inspect(position) { [weak self] kind in
                        guard let self, self.probedAnchor == anchor else { return }
                        self.anchorTarget = kind
                    }
                } else if !settings.dwell.smart {
                    probedAnchor = anchor
                }

                if allowDwell && !doubleClickArmed && firedHoverPosition == nil {
                    if !settings.dwell.smart || anchorTarget?.isClickable == true {
                        progress = update.progress
                        fired = update.fired
                        if fired {
                            firedHoverPosition = position
                        }
                    }
                }
            } else {
                resetAnchorProbe()
            }

            let canArmDoubleClick = !settings.dwell.smart || anchorTarget == nil || anchorTarget?.supportsDoubleClick == true
            if doubleClickPossible && canArmDoubleClick {
                let effectiveHold = allowDwell
                    ? max(settings.smartAssist.doubleClickHoldDuration, settings.dwell.duration + 0.9)
                    : settings.smartAssist.doubleClickHoldDuration
                let sc = stabilityDoubleClick.update(
                    position: Vec2(position.x, position.y),
                    now: now,
                    holdDuration: effectiveHold,
                    radius: doubleRadius,
                    enabled: true
                )
                let confirmedDoubleClickTarget = !settings.dwell.smart || anchorTarget?.supportsDoubleClick == true
                if confirmedDoubleClickTarget {
                    doubleClickArmed = sc.isArmed
                    // Let Hover Single-Click finish its ring before revealing the 2x charge ring.
                    doubleClickChargeProgress = (progress != nil && !sc.isArmed) ? nil : sc.progress
                    if doubleClickArmed {
                        progress = nil
                        fired = false
                    }
                } else {
                    doubleClickArmed = false
                    doubleClickChargeProgress = nil
                }
            } else {
                resetDoubleClickState()
            }

            cursorOverlay.update(
                dwellProgress: progress,
                doubleClickProgress: doubleClickChargeProgress,
                doubleClickArmed: doubleClickArmed,
                at: position
            )
            if fired {
                handle(trigger: .dwell, gestureStart: nil)
            }
        } else {
            resetDoubleClickState()
            resetAnchorProbe()
            cursorOverlay.update(dwellProgress: nil, doubleClickProgress: nil, doubleClickArmed: false, at: position)
        }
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

    private func resetDoubleClickState() {
        stabilityDoubleClick.reset()
        doubleClickArmed = false
        doubleClickChargeProgress = nil
    }

    private func resetAnchorProbe() {
        probedAnchor = -1
        probedAnchorPosition = nil
        firedHoverPosition = nil
        anchorTarget = nil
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
            dwell.reset()
            resetAnchorProbe()
        }
    }

    private func post(_ point: CGPoint) {
        synth.move(to: point)
        lastPosted.append(point)
        if lastPosted.count > 3 { lastPosted.removeFirst(lastPosted.count - 3) }
    }

    // MARK: Triggers → actions

    private func handle(trigger: Trigger, gestureStart: TimeInterval?, isUpwardNod: Bool = false) {
        let action = settings.actions[trigger]
        guard action != .none else { return }
        guard trackingEnabled || action == .toggleTracking else { return }
        if !suppressAutoTour, action == .toggleTracking, trigger.headGesture != nil, !settings.hasCompletedOnboarding { return }
        guard accessibilityTrusted || !action.needsAccessibility else {
            toast("Allow Accessibility to click", symbol: "lock.shield")
            return
        }

        var point = cursor ?? synth.currentLocation()
        if let start = gestureStart, trackingEnabled, mode == .pointer {
            let restored = settings.smartAssist.nodNegation
                ? (history.settledPosition(before: start - 0.04) ?? history.position(at: start - 0.06))
                : history.position(at: start - 0.06)
            if let before = restored {
                let moved = cursor.map { hypot($0.x - before.x, $0.y - before.y) > 1.0 } ?? true
                point = CGPoint(x: before.x, y: before.y)
                cursor = point
                if moved { post(point) }
                smoother.reset()
                if settings.smartAssist.nodNegation {
                    nodNegation.notifyGestureFired(now: Self.now)
                }
            }
        }

        var effectiveAction = action
        if trigger == .nod, isUpwardNod, nodCalibration == nil,
           action == .leftClick, settings.smartAssist.nodUpToRightClick {
            effectiveAction = .rightClick
            stabilityDoubleClick.consume(at: Self.now)
            doubleClickArmed = false
            doubleClickChargeProgress = nil
            lastTriggerDescription = "Nod up → Right click"
        } else if trigger == .nod, action == .leftClick,
                  stabilityDoubleClick.consumeNodUpgradeIfArmed(at: Vec2(point.x, point.y), now: Self.now) {
            effectiveAction = .doubleClick
            doubleClickArmed = false
            doubleClickChargeProgress = nil
            lastTriggerDescription = "Nod (2s hold) → Double click"
        } else {
            lastTriggerDescription = "\(trigger.displayName) → \(effectiveAction.displayName)"
            if trigger != .dwell, effectiveAction.isClick {
                stabilityDoubleClick.consume(at: Self.now)
                doubleClickArmed = false
                doubleClickChargeProgress = nil
            }
        }

        Diagnostics.log.notice("Trigger \(trigger.rawValue, privacy: .public) → \(effectiveAction.rawValue, privacy: .public)")
        perform(effectiveAction, at: point)
        lastTriggerEvent = TriggerEvent(trigger: trigger, action: effectiveAction)
    }

    func perform(_ action: PointerAction, at point: CGPoint) {
        switch action {
        case .none:
            return
        case .leftClick:
            if isDragging {
                endDrag(at: point)
            } else {
                multiClickFreezeUntil = Self.now + 0.03
                synth.click(.left, at: point)
                clickFeedback(at: point)
            }
        case .rightClick:
            if isDragging { endDrag(at: point) }
            multiClickFreezeUntil = Self.now + 0.03
            synth.click(.right, at: point)
            clickFeedback(at: point)
            toast("Right click", symbol: "contextualmenu.and.cursorarrow")
        case .doubleClick:
            if isDragging { endDrag(at: point) }
            multiClickFreezeUntil = Self.now + 0.14
            synth.click(.left, at: point, count: 2)
            clickFeedback(at: point)
            toast("Double click", symbol: "cursorarrow.click.2")
        case .middleClick:
            synth.click(.center, at: point)
            clickFeedback(at: point)
        case .toggleDrag:
            if isDragging { endDrag(at: point) } else { beginDrag(at: point) }
            onStateChange?()
        case .toggleScrollMode:
            setMode(mode == .pointer ? .scroll : .pointer)
        case .toggleTracking:
            toggleTracking()
        case .recenter:
            motion.recenter()
            let r = screens.display(containing: point)
            let center = CGPoint(x: r.midX, y: r.midY)
            cursor = center
            post(center)
            smoother.reset()
            gestures.resetTiltBaseline()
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
        if action.isClick {
            dwell.reset()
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
        clickFeedback(at: point)
        toast("Dragging — click again to drop", symbol: "hand.draw.fill")
    }

    private func endDrag(at point: CGPoint) {
        synth.leftUp(at: point)
        isDragging = false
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
        if isDragging { return "Dragging" }
        let dev = connectedHeadphones?.name ?? activeSource.displayName
        return mode == .scroll ? "\(dev) · Scroll mode" : "\(dev) · Tracking"
    }
}
