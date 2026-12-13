import AppKit
import Carbon.HIToolbox
import CoreMotion
import HeadPilotCore

// MARK: - Unified action metadata & shortcuts

extension PointerAction {
    var needsAccessibility: Bool { self != .toggleTracking && self != .toggleScrollMode && self != .none }

    var keyShortcut: (key: CGKeyCode, flags: CGEventFlags)? {
        let arrow: CGEventFlags = [.maskSecondaryFn, .maskNumericPad]
        switch self {
        case .missionControl: return (CGKeyCode(kVK_UpArrow), arrow.union(.maskControl))
        case .appWindows: return (CGKeyCode(kVK_DownArrow), arrow.union(.maskControl))
        case .previousSpace: return (CGKeyCode(kVK_LeftArrow), arrow.union(.maskControl))
        case .nextSpace: return (CGKeyCode(kVK_RightArrow), arrow.union(.maskControl))
        case .back: return (CGKeyCode(kVK_ANSI_LeftBracket), .maskCommand)
        case .forward: return (CGKeyCode(kVK_ANSI_RightBracket), .maskCommand)
        case .screenshot: return (CGKeyCode(kVK_ANSI_5), [.maskCommand, .maskShift])
        case .screenshotSelection: return (CGKeyCode(kVK_ANSI_4), [.maskCommand, .maskShift])
        case .zoomIn: return (CGKeyCode(kVK_ANSI_Equal), .maskCommand)
        case .zoomOut: return (CGKeyCode(kVK_ANSI_Minus), .maskCommand)
        default: return nil
        }
    }

    var mediaKeyType: Int32? {
        switch self {
        case .playPause: EventSynthesizer.keyTypePlay
        case .nextTrack: EventSynthesizer.keyTypeNext
        case .previousTrack: EventSynthesizer.keyTypePrevious
        case .volumeUp: EventSynthesizer.keyTypeSoundUp
        case .volumeDown: EventSynthesizer.keyTypeSoundDown
        case .mute: EventSynthesizer.keyTypeMute
        default: nil
        }
    }

    var symbol: String {
        switch self {
        case .none: "circle.slash"
        case .leftClick: "cursorarrow.click"
        case .rightClick: "contextualmenu.and.cursorarrow"
        case .doubleClick: "cursorarrow.click.2"
        case .middleClick: "computermouse"
        case .toggleDrag: "hand.draw"
        case .toggleScrollMode: "arrow.up.and.down"
        case .toggleTracking: "pause.circle"
        case .recenter: "scope"
        case .missionControl: "rectangle.3.group"
        case .appWindows: "macwindow.on.rectangle"
        case .previousSpace: "arrow.left.square"
        case .nextSpace: "arrow.right.square"
        case .back: "chevron.backward"
        case .forward: "chevron.forward"
        case .screenshot: "camera.viewfinder"
        case .screenshotSelection: "viewfinder"
        case .playPause: "playpause.fill"
        case .nextTrack: "forward.fill"
        case .previousTrack: "backward.fill"
        case .volumeUp: "speaker.wave.3.fill"
        case .volumeDown: "speaker.wave.1.fill"
        case .mute: "speaker.slash.fill"
        case .runShortcut: "command.square"
        case .zoomIn: "plus.magnifyingglass"
        case .zoomOut: "minus.magnifyingglass"
        }
    }
}

// MARK: - Persistence & Diagnostics

enum SettingsStore {
    private static let key = "HeadPilot.settings.v1"

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return settings
    }

    static func save(_ settings: AppSettings) {
        do {
            let data = try JSONEncoder().encode(settings)
            UserDefaults.standard.set(data, forKey: key)
        } catch {
            Diagnostics.log.error("Failed to save settings: \(error.localizedDescription, privacy: .public)")
        }
    }
}

struct DiagnosticsSnapshot: Equatable {
    var accessibility = false
    var motionAuthorization = "—"
    var coreMotionAvailable = false
    var androidHIDAvailable = false
    var motionActive = false
    var activeSource = "None"
    var samplesReceived = 0
    var secondsSinceLastSample: Double?
    var audioKeepAlive = false
    var stemControls = false
    var trackingEnabled = false
    var connectedHeadphones: String?
    var soundOutput: (name: String, isBluetooth: Bool)?
    var headphonesAsAudio = false
    var motionLinkReported = false
    var motionRestarts = 0
    var system = ""
    var lastMotionError: String?

    static func == (a: Self, b: Self) -> Bool { a.text == b.text }

    var rows: [(label: String, value: String, ok: Bool)] {
        let fresh = samplesReceived > 0 && (secondsSinceLastSample ?? 99) < 2
        let last = secondsSinceLastSample.map { String(format: " (last %.1fs ago)", $0) } ?? ""
        var out: [(label: String, value: String, ok: Bool)] = [
            ("Accessibility (pointer control)", accessibility ? "allowed" : "NOT allowed", accessibility),
            ("Active motion source", activeSource, fresh || activeSource != "None"),
            ("Spatial Motion (CoreMotion)", "\(motionAuthorization) · \(coreMotionAvailable ? "available" : "idle")", motionAuthorization == "allowed" || androidHIDAvailable),
            ("Android HID bridge", androidHIDAvailable ? "bundled" : "not bundled", androidHIDAvailable || coreMotionAvailable),
            ("Headphones connected", connectedHeadphones ?? "none", connectedHeadphones != nil),
            ("Headphones as Mac sound output", headphonesAsAudio ? "yes" : "no", headphonesAsAudio),
            ("Mac sound output", soundOutput?.name ?? "unknown", soundOutput?.isBluetooth ?? false),
            ("Motion updates active", motionActive ? "yes" : "no", motionActive),
            ("Motion stream restarts", "\(motionRestarts)", motionRestarts == 0 || samplesReceived > 0),
            ("Motion samples received", "\(samplesReceived)\(last)", fresh),
            ("Audio keep-alive", audioKeepAlive ? "running" : "off", audioKeepAlive),
            ("Headphone button click mode", stemControls ? "on" : "off", true),
            ("Head tracking", trackingEnabled ? "on" : "off", trackingEnabled),
            ("Mac", system, true),
        ]
        if let lastMotionError { out.append(("Last motion notice", lastMotionError, false)) }
        return out
    }

    var text: String { rows.map { "\($0.label): \($0.value)" }.joined(separator: "\n") }
}

struct TriggerEvent: Equatable {
    let id = UUID()
    let trigger: Trigger
    let action: PointerAction
    let time = Date()
}

enum SystemInfo {
    static let summary: String = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(1, size))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let macOS = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return "\(String(cString: model)) (\(arch)), macOS \(macOS)"
    }()
}
