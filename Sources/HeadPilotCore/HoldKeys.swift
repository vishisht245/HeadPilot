import Foundation

/// Modifier keys relevant to Hold-Key Shortcut Modes.
public struct HoldModifiers: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = HoldModifiers(rawValue: 1 << 0)
    public static let shift   = HoldModifiers(rawValue: 1 << 1)
    public static let option  = HoldModifiers(rawValue: 1 << 2)
    public static let control = HoldModifiers(rawValue: 1 << 3)
}

/// Modifier + head-movement shortcut chords.
public enum HoldKeyChord: String, Codable, CaseIterable, Identifiable, Sendable {
    case mediaScrub
    case volume
    case spaces
    case zoom

    public var id: String { rawValue }

    public var modifiers: HoldModifiers {
        switch self {
        case .mediaScrub: [.command, .shift]
        case .volume: [.option]
        case .spaces: [.control]
        case .zoom: [.command, .option]
        }
    }

    public var modifierDisplay: String {
        switch self {
        case .mediaScrub: "⌘⇧ + Turn head"
        case .volume: "⌥ + Look up / down"
        case .spaces: "⌃ + Turn head"
        case .zoom: "⌘⌥ + Look up / down"
        }
    }

    public var title: String {
        switch self {
        case .mediaScrub: "Skip tracks"
        case .volume: "Volume"
        case .spaces: "Switch Spaces"
        case .zoom: "Zoom"
        }
    }

    public var detail: String {
        switch self {
        case .mediaScrub: "Turn right for next track, left for previous track."
        case .volume: "Look up to raise volume, down to lower volume."
        case .spaces: "Turn right for next Space, left for previous Space."
        case .zoom: "Look up to zoom in, down to zoom out."
        }
    }
}

public struct HoldKeySettings: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    public var mediaScrub: Bool = true
    public var volume: Bool = true
    public var spaces: Bool = true
    public var zoom: Bool = true

    public init() {}

    public func isEnabled(_ chord: HoldKeyChord) -> Bool {
        guard enabled else { return false }
        switch chord {
        case .mediaScrub: return mediaScrub
        case .volume: return volume
        case .spaces: return spaces
        case .zoom: return zoom
        }
    }

    public mutating func setEnabled(_ chord: HoldKeyChord, _ on: Bool) {
        switch chord {
        case .mediaScrub: mediaScrub = on
        case .volume: volume = on
        case .spaces: spaces = on
        case .zoom: zoom = on
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HoldKeySettings()
        enabled = c.value(.enabled, default: d.enabled)
        mediaScrub = c.value(.mediaScrub, default: d.mediaScrub)
        volume = c.value(.volume, default: d.volume)
        spaces = c.value(.spaces, default: d.spaces)
        zoom = c.value(.zoom, default: d.zoom)
    }
}

/// Pure angular-degree detector for modifier + head movement shortcuts.
///
/// Operating in raw degrees (not scaled pointer pixels) keeps hold-key sensitivity
/// consistent regardless of cursor speed/smoothing/axis inversion, and avoids firing
/// on normal quick modifier keystrokes such as ⌘⇧4 or Option-click.
public struct HoldKeyDetector: Sendable {
    public struct Output: Equatable, Sendable {
        public var action: PointerAction?
        /// True once the user moves past a small engagement deadzone while holding an enabled chord,
        /// telling the caller to hold the pointer steady so steering doesn't drag the cursor away.
        public var suppressesPointer: Bool
        public var activeChord: HoldKeyChord?
    }

    /// Angular rate below which resting tremor is ignored.
    static let rateDeadzone: Double = 10.0
    /// Engagement deadzone (degrees) before freezing the pointer during a modifier hold.
    static let engageYawDegrees: Double = 4.0
    static let engagePitchDegrees: Double = 3.5

    private var currentChord: HoldKeyChord?
    private var yawAccumulator: Double = 0
    private var pitchAccumulator: Double = 0
    private var engaged = false
    private var cooldownUntil: TimeInterval = -.infinity

    public init() {}

    public mutating func reset() {
        currentChord = nil
        yawAccumulator = 0
        pitchAccumulator = 0
        engaged = false
        cooldownUntil = -.infinity
    }

    public mutating func update(
        modifiers: HoldModifiers,
        rates: AngularRates?,
        dt: TimeInterval,
        now: TimeInterval,
        settings: HoldKeySettings
    ) -> Output {
        guard settings.enabled,
              let chord = HoldKeyChord.allCases.first(where: { $0.modifiers == modifiers && settings.isEnabled($0) })
        else {
            reset()
            return Output(action: nil, suppressesPointer: false, activeChord: nil)
        }

        if chord != currentChord {
            currentChord = chord
            yawAccumulator = 0
            pitchAccumulator = 0
            engaged = false
            cooldownUntil = -.infinity
        }

        guard let rates, dt > 0, dt <= 0.25 else {
            return Output(action: nil, suppressesPointer: engaged, activeChord: chord)
        }

        if abs(rates.yaw) > Self.rateDeadzone {
            yawAccumulator += rates.yaw * dt
        }
        if abs(rates.pitch) > Self.rateDeadzone {
            pitchAccumulator += rates.pitch * dt
        }

        var fired: PointerAction? = nil
        switch chord {
        case .mediaScrub:
            if abs(yawAccumulator) >= Self.engageYawDegrees { engaged = true }
            if now >= cooldownUntil {
                let threshold = 14.0
                if yawAccumulator <= -threshold {
                    fired = .nextTrack
                    yawAccumulator = 0
                    cooldownUntil = now + 0.40
                } else if yawAccumulator >= threshold {
                    fired = .previousTrack
                    yawAccumulator = 0
                    cooldownUntil = now + 0.40
                }
            }
        case .spaces:
            if abs(yawAccumulator) >= Self.engageYawDegrees { engaged = true }
            if now >= cooldownUntil {
                let threshold = 16.0
                if yawAccumulator <= -threshold {
                    fired = .nextSpace
                    yawAccumulator = 0
                    cooldownUntil = now + 0.55
                } else if yawAccumulator >= threshold {
                    fired = .previousSpace
                    yawAccumulator = 0
                    cooldownUntil = now + 0.55
                }
            }
        case .volume:
            if abs(pitchAccumulator) >= Self.engagePitchDegrees { engaged = true }
            if now >= cooldownUntil {
                let threshold = 7.5
                if pitchAccumulator >= threshold {
                    fired = .volumeUp
                    pitchAccumulator = 0
                    cooldownUntil = now + 0.16
                } else if pitchAccumulator <= -threshold {
                    fired = .volumeDown
                    pitchAccumulator = 0
                    cooldownUntil = now + 0.16
                }
            }
        case .zoom:
            if abs(pitchAccumulator) >= Self.engagePitchDegrees { engaged = true }
            if now >= cooldownUntil {
                let threshold = 8.0
                if pitchAccumulator >= threshold {
                    fired = .zoomIn
                    pitchAccumulator = 0
                    cooldownUntil = now + 0.28
                } else if pitchAccumulator <= -threshold {
                    fired = .zoomOut
                    pitchAccumulator = 0
                    cooldownUntil = now + 0.28
                }
            }
        }

        if fired != nil { engaged = true }
        return Output(action: fired, suppressesPointer: engaged, activeChord: chord)
    }
}
