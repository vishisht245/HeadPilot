import Foundation

extension KeyedDecodingContainer {
    /// Lenient decode: a missing or mistyped key falls back to the default, so settings
    /// saved by an older/newer build never wipe the user's whole configuration.
    func value<T: Decodable>(_ key: Key, default fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

public enum MotionBackendMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case coreMotion
    case androidHID

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: "Automatic (All Supported Headphones)"
        case .coreMotion: "macOS Spatial Motion"
        case .androidHID: "Sony / Pixel / Android Head Tracker HID"
        }
    }
}

public enum ScrollStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case continuous
    case direct

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .continuous: "Continuous slow"
        case .direct: "Move with head"
        }
    }
}

private func finiteClamped(_ value: Double, fallback: Double, in range: ClosedRange<Double>) -> Double {
    guard value.isFinite else { return fallback }
    return min(max(value, range.lowerBound), range.upperBound)
}

public struct PointerSettings: Codable, Equatable, Sendable {
    /// Overall speed multiplier.
    public var sensitivity: Double = 1.0
    /// How much faster the cursor goes for quick head turns (0 = linear).
    public var acceleration: Double = 0.6
    /// Head rotation speed (deg/s) below which the cursor holds still. Filters tremor.
    public var deadzone: Double = 3.0
    /// 0 = raw, 0.95 = very smooth/laggy.
    public var smoothing: Double = 0.55
    public var invertHorizontal: Bool = false
    public var invertVertical: Bool = false
    public var scrollStyle: ScrollStyle = .continuous
    public var scrollSpeed: Double = 1.0
    public var invertScroll: Bool = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PointerSettings()
        sensitivity = c.value(.sensitivity, default: d.sensitivity)
        acceleration = c.value(.acceleration, default: d.acceleration)
        deadzone = c.value(.deadzone, default: d.deadzone)
        smoothing = c.value(.smoothing, default: d.smoothing)
        invertHorizontal = c.value(.invertHorizontal, default: d.invertHorizontal)
        invertVertical = c.value(.invertVertical, default: d.invertVertical)
        scrollStyle = c.value(.scrollStyle, default: d.scrollStyle)
        scrollSpeed = c.value(.scrollSpeed, default: d.scrollSpeed)
        invertScroll = c.value(.invertScroll, default: d.invertScroll)
    }

    public func sanitized() -> PointerSettings {
        let d = PointerSettings()
        var s = self
        s.sensitivity = finiteClamped(sensitivity, fallback: d.sensitivity, in: 0.1...10.0)
        s.acceleration = finiteClamped(acceleration, fallback: d.acceleration, in: 0.0...5.0)
        s.deadzone = finiteClamped(deadzone, fallback: d.deadzone, in: 0.0...45.0)
        s.smoothing = finiteClamped(smoothing, fallback: d.smoothing, in: 0.0...0.97)
        s.scrollSpeed = finiteClamped(scrollSpeed, fallback: d.scrollSpeed, in: 0.1...10.0)
        return s
    }
}

public struct GestureSettings: Codable, Equatable, Sendable {
    /// How far (degrees) the head must dip for a nod. Tuned per user by the guided tour.
    public var nodAmplitude: Double = 5.5
    /// A separate right-click needs a clearer upward movement.
    public var upwardNodAmplitude: Double { max(nodAmplitude * 1.25, 7) }
    /// Max time for a whole nod (down and back).
    public var nodWindow: Double = 0.8
    /// How far (degrees) each swing of a head shake must go.
    public var shakeAmplitude: Double = 12
    /// Time window for the four swings of a shake.
    public var shakeWindow: Double = 1.4
    /// Roll (degrees) away from your neutral posture that counts as a tilt.
    public var tiltAngle: Double = 22
    /// How long a tilt must be held before it fires.
    public var tiltHold: Double = 0.3
    /// Flip which side counts as "left" if headphones report roll the other way.
    public var swapTiltDirection: Bool = false
    /// Quiet period after any gesture so one movement can't fire twice.
    public var cooldown: Double = 0.5

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GestureSettings()
        nodAmplitude = c.value(.nodAmplitude, default: d.nodAmplitude)
        nodWindow = c.value(.nodWindow, default: d.nodWindow)
        shakeAmplitude = c.value(.shakeAmplitude, default: d.shakeAmplitude)
        shakeWindow = c.value(.shakeWindow, default: d.shakeWindow)
        tiltAngle = c.value(.tiltAngle, default: d.tiltAngle)
        tiltHold = c.value(.tiltHold, default: d.tiltHold)
        swapTiltDirection = c.value(.swapTiltDirection, default: d.swapTiltDirection)
        cooldown = c.value(.cooldown, default: d.cooldown)
    }

    public func sanitized() -> GestureSettings {
        let d = GestureSettings()
        var s = self
        s.nodAmplitude = finiteClamped(nodAmplitude, fallback: d.nodAmplitude, in: 2.0...45.0)
        s.nodWindow = finiteClamped(nodWindow, fallback: d.nodWindow, in: 0.2...5.0)
        s.shakeAmplitude = finiteClamped(shakeAmplitude, fallback: d.shakeAmplitude, in: 2.0...60.0)
        s.shakeWindow = finiteClamped(shakeWindow, fallback: d.shakeWindow, in: 0.3...5.0)
        s.tiltAngle = finiteClamped(tiltAngle, fallback: d.tiltAngle, in: 5.0...60.0)
        s.tiltHold = finiteClamped(tiltHold, fallback: d.tiltHold, in: 0.05...5.0)
        s.cooldown = finiteClamped(cooldown, fallback: d.cooldown, in: 0.0...5.0)
        return s
    }
}

/// "Hover click": rest the pointer and it clicks.
public struct DwellSettings: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    /// Only click things that are clickable (buttons, links, tabs, menus, fields…),
    /// so resting on text you're reading never clicks.
    public var smart: Bool = true
    /// Seconds the cursor must rest before it clicks.
    public var duration: Double = 0.8
    /// Pixels of drift still considered "resting".
    public var radius: Double = 16

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DwellSettings()
        enabled = c.value(.enabled, default: d.enabled)
        smart = c.value(.smart, default: d.smart)
        duration = c.value(.duration, default: d.duration)
        radius = c.value(.radius, default: d.radius)
    }

    public func sanitized() -> DwellSettings {
        let d = DwellSettings()
        var s = self
        s.duration = finiteClamped(duration, fallback: d.duration, in: 0.1...10.0)
        s.radius = finiteClamped(radius, fallback: d.radius, in: 1.0...100.0)
        return s
    }
}

/// Intelligent stabilization and context helpers that reduce fatigue and pointer shake.
public struct SmartAssistSettings: Codable, Equatable, Sendable {
    /// Suppress sharp vertical nod impulses and post-nod rebound so clicks stay anchored on target.
    public var nodNegation: Bool = true
    /// Flick chin upward and back to right-click without remapping normal downward left-click nods.
    public var nodUpToRightClick: Bool = true
    /// Arm double-click after holding the cursor still; the next nod double-clicks cleanly.
    public var holdStillDoubleClick: Bool = true
    /// Seconds of cursor stability required before arming double-click on the next nod.
    public var doubleClickHoldDuration: Double = 2.0
    /// Gently damp tiny micro-movements (< 14°/s) and clickable target approaches for fine aiming.
    public var precisionAim: Bool = true
    public var adaptiveSmoothing = true
    public var tremorCompensation = true
    public var magneticTargets = true
    /// Pause pointer motion automatically while real typing occurs on the keyboard.
    public var pauseWhileTyping: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SmartAssistSettings()
        nodNegation = c.value(.nodNegation, default: d.nodNegation)
        nodUpToRightClick = c.value(.nodUpToRightClick, default: d.nodUpToRightClick)
        holdStillDoubleClick = c.value(.holdStillDoubleClick, default: d.holdStillDoubleClick)
        doubleClickHoldDuration = c.value(.doubleClickHoldDuration, default: d.doubleClickHoldDuration)
        adaptiveSmoothing = c.value(.adaptiveSmoothing, default: d.adaptiveSmoothing)
        tremorCompensation = c.value(.tremorCompensation, default: d.tremorCompensation)
        magneticTargets = c.value(.magneticTargets, default: d.magneticTargets)
        precisionAim = c.value(.precisionAim, default: d.precisionAim)
        pauseWhileTyping = c.value(.pauseWhileTyping, default: d.pauseWhileTyping)
    }

    public func sanitized() -> SmartAssistSettings {
        let d = SmartAssistSettings()
        var s = self
        s.doubleClickHoldDuration = finiteClamped(doubleClickHoldDuration, fallback: d.doubleClickHoldDuration, in: 0.5...5.0)
        return s
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    /// Bumped when defaults change in a way existing users should receive.
    public static let currentVersion = 4
    public var version: Int = AppSettings.currentVersion

    public var backendMode: MotionBackendMode = .auto
    public var pointer = PointerSettings()
    public var gestures = GestureSettings()
    public var dwell = DwellSettings()
    public var holdKeys = HoldKeySettings()
    public var smartAssist = SmartAssistSettings()
    public var interaction = InteractionSettings()
    public var actions = ActionMap()
    /// Listen for headphone playback / touch presses as click triggers (claims Now Playing).
    /// Off by default so media skip/play-pause controls pass through to music apps.
    public var stemControlsEnabled: Bool = false
    /// Play an inaudible stream so macOS keeps Bluetooth head-tracking active reliably.
    public var keepAudioRouteActive: Bool = true
    /// Make supported headphones the Mac's sound output when tracking starts.
    public var routeAudioToHeadphones: Bool = true
    public var showHUD: Bool = true
    public var showClickPulse: Bool = true
    public var hasCompletedOnboarding: Bool = false
    /// Look up the latest GitHub release once a day (one anonymous request).
    public var checkForUpdates: Bool = true
    /// A release the user chose to skip; it isn't announced again automatically.
    public var skippedUpdateVersion: String?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        version = c.value(.version, default: 1)
        backendMode = c.value(.backendMode, default: d.backendMode)
        pointer = c.value(.pointer, default: d.pointer)
        gestures = c.value(.gestures, default: d.gestures)
        dwell = c.value(.dwell, default: d.dwell)
        holdKeys = c.value(.holdKeys, default: d.holdKeys)
        smartAssist = c.value(.smartAssist, default: d.smartAssist)
        interaction = c.value(.interaction, default: d.interaction)
        actions = c.value(.actions, default: d.actions)
        stemControlsEnabled = c.value(.stemControlsEnabled, default: d.stemControlsEnabled)
        keepAudioRouteActive = c.value(.keepAudioRouteActive, default: d.keepAudioRouteActive)
        routeAudioToHeadphones = c.value(.routeAudioToHeadphones, default: d.routeAudioToHeadphones)
        showHUD = c.value(.showHUD, default: d.showHUD)
        showClickPulse = c.value(.showClickPulse, default: d.showClickPulse)
        hasCompletedOnboarding = c.value(.hasCompletedOnboarding, default: d.hasCompletedOnboarding)
        checkForUpdates = c.value(.checkForUpdates, default: d.checkForUpdates)
        skippedUpdateVersion = c.value(.skippedUpdateVersion, default: nil)
    }
}

extension AppSettings {
    /// Clamps numeric preferences to safe finite ranges.
    public func sanitized() -> AppSettings {
        var s = self
        s.pointer = pointer.sanitized()
        s.gestures = gestures.sanitized()
        s.dwell = dwell.sanitized()
        s.smartAssist = smartAssist.sanitized()
        return s
    }

    /// Upgrades settings saved by older builds.
    public func migrated() -> AppSettings {
        var s = self
        if s.version < 2 {
            // v2: smart hover click becomes the default hands-free tap, and nods are
            // measured in degrees (smaller default).
            s.dwell = DwellSettings()
            s.gestures.nodAmplitude = GestureSettings().nodAmplitude
        }
        if s.version < 3 {
            // v3: shake needs bigger, repeated swings so glancing around never pauses.
            s.gestures.shakeAmplitude = GestureSettings().shakeAmplitude
            s.gestures.shakeWindow = GestureSettings().shakeWindow
        }
        if s.version < 4 {
            // v4: Android HID roll axis is normalized to canonical orientation (+roll = tilt right),
            // and media button click hijack defaults off so head-tilt skip doesn't claim Now Playing.
            s.gestures.swapTiltDirection = false
            if s.actions[.tiltLeft] == .none && s.actions[.tiltRight] == .none {
                s.actions[.tiltLeft] = .previousTrack
                s.actions[.tiltRight] = .nextTrack
            }
            s.stemControlsEnabled = false
        }
        s.version = AppSettings.currentVersion
        return s.sanitized()
    }
}
