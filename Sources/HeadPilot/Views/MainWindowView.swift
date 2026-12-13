import SwiftUI
import HeadPilotCore

enum Pane: String, CaseIterable, Identifiable {
    case setup, devices, pointer, gestures, smart, shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .setup: "Setup"
        case .devices: "Headphones"
        case .pointer: "Pointer"
        case .gestures: "Clicks & Gestures"
        case .smart: "Smart Controls"
        case .shortcuts: "Shortcuts & General"
        }
    }

    var symbol: String {
        switch self {
        case .setup: "checklist"
        case .devices: "headphones"
        case .pointer: "cursorarrow.motionlines"
        case .gestures: "hand.tap"
        case .smart: "slider.horizontal.3"
        case .shortcuts: "keyboard"
        }
    }
}

private final class MainWindowNavigation: ObservableObject {
    @Published var pane: Pane?
}

struct MainWindowView: View {
    @EnvironmentObject private var controller: AppController
    @StateObject private var navigation = MainWindowNavigation()

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $navigation.pane) { p in
                Label(p.title, systemImage: p.symbol).tag(p)
            }
            .navigationSplitViewColumnWidth(min: 185, ideal: 205)
        } detail: {
            Group {
                switch navigation.pane ?? .pointer {
                case .setup: SetupView(pane: $navigation.pane)
                case .devices: DevicesView()
                case .pointer: PointerSettingsView()
                case .gestures: GestureSettingsView()
                case .smart: SmartControlsView()
                case .shortcuts: GeneralView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            if navigation.pane == nil {
                navigation.pane = controller.settings.hasCompletedOnboarding ? .pointer : .setup
            }
            controller.windowVisibilityChanged()
        }
        .onDisappear { controller.windowVisibilityChanged() }
        .alert("HeadPilot", isPresented: Binding(get: { controller.lastError != nil }, set: { if !$0 { controller.clearError() } })) {
            Button("OK") { controller.clearError() }
        } message: {
            Text(controller.lastError ?? "")
        }
    }
}

// MARK: - Setup

struct SetupView: View {
    @EnvironmentObject private var controller: AppController
    @Binding var pane: Pane?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Use your headphones as a mouse").font(.title2.bold())
                    Text("Turn your head to move the pointer, rest on buttons to click, or use head gestures and hold-key shortcuts across apps.")
                        .foregroundStyle(.secondary)
                    if !controller.suppressAutoTour {
                        Button("Take the guided tour") {
                            controller.showTour()
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("1 · Connect headphones") {
                HStack {
                    if let d = controller.connectedHeadphones {
                        Label(d.name, systemImage: d.symbol)
                        Text("(\(d.protocolLabel))").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Sony WF/WH-1000XM5, ULT WEAR, LinkBuds, Pixel Buds Pro, or compatible head-tracking headphones.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusBadge(ok: controller.connectedHeadphones != nil, okText: "Connected", badText: "Not connected")
                    Button("Manage…") { pane = .devices }
                }
            }

            if controller.needsAudioHandoff {
                Section {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Headphones aren’t routed to this Mac").font(.headline)
                            Text("They’re connected, but another device may hold audio focus. Select your headphones in Control Center › Sound so head tracking streams here.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Open Sound Settings") { AppController.openSoundSettings() }
                    }
                }
            }

            Section("2 · Allow pointer control") {
                HStack {
                    Text("Enable HeadPilot under Privacy & Security › Accessibility so it can move the pointer, click, scroll, and send shortcuts.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    StatusBadge(ok: controller.accessibilityTrusted, okText: "Allowed", badText: "Needed")
                    if !controller.accessibilityTrusted {
                        Button("Open Settings") { controller.requestAccessibility() }
                    }
                }
            }

            Section("3 · Head motion source") {
                HStack {
                    Text("Sony / Pixel Buds / Android TWS stream via Android Head Tracker HID; Spatial Audio headphones stream via macOS Spatial Motion. Everything stays on this Mac.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    let ok = controller.motionStreaming
                        || controller.motionAuthorization == .authorized
                        || (controller.settings.backendMode != .coreMotion && SonyHeadphoneMotionService.bundledBinaryPath != nil)
                    StatusBadge(ok: ok, okText: controller.motionStreaming ? "Streaming" : "Ready", badText: "Needs setup")
                    if controller.motionAuthorization != .authorized && controller.settings.backendMode == .coreMotion {
                        Button("Allow CoreMotion") { controller.requestMotionAccess() }
                    }
                }
                if controller.motionStreaming || controller.live.hasData {
                    HeadVisualizer(
                        live: controller.live,
                        tiltThreshold: controller.settings.gestures.tiltAngle,
                        headsetModel: controller.connectedHeadphones?.visualModel
                            ?? controller.pairedHeadphones.first(where: \.likelySupportsMotion)?.visualModel
                            ?? .wfXM5
                    )
                    .padding(.vertical, 6)
                }
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Quick controls").font(.headline)
                        Text("Turn head → point · Hover → click · Nod → click · Tilt left/right → skip track · \(HotKey.scrollMode.display) → scroll mode · \(HotKey.toggleTracking.display) → pause/resume")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button(controller.trackingEnabled ? "Tracking is on" : "Start tracking") {
                        controller.completeOnboarding()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!controller.accessibilityTrusted || controller.trackingEnabled)
                }
            }

            DiagnosticsSection()
        }
        .formStyle(.grouped)
        .task {
            while !Task.isCancelled {
                controller.refreshDevices(allowPrompt: true)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

// MARK: - Devices

struct DevicesView: View {
    @EnvironmentObject private var controller: AppController
    @EnvironmentObject private var pairing: PairingService

    var body: some View {
        Form {
            Section("Motion backend") {
                Picker("Protocol", selection: $controller.settings.backendMode) {
                    ForEach(MotionBackendMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Text("Automatic picks Android Head Tracker HID for Sony / Pixel / Android TWS headsets and macOS Spatial Motion for compatible Apple/Beats headsets.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Your headphones") {
                if controller.pairedHeadphones.isEmpty {
                    Text("No headphones paired with this Mac yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(controller.pairedHeadphones) { device in
                    HStack {
                        Image(systemName: device.symbol).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                            Text(subtitle(for: device)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if controller.busyDeviceID == device.id {
                            ProgressView().controlSize(.small)
                        } else if device.isConnected {
                            Button("Disconnect") { controller.disconnect(device) }
                        } else {
                            Button("Connect") { controller.connect(device) }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Pair new headphones").font(.headline)
                    Text("Put your headphones into pairing mode, then search below or open macOS Bluetooth Settings.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Button(pairing.isSearching ? "Stop" : "Search for headphones") {
                        pairing.isSearching ? pairing.stopSearch() : pairing.startSearch()
                    }
                    if pairing.isSearching { ProgressView().controlSize(.small) }
                    pairingStatus
                    Spacer()
                    Button("Bluetooth Settings…") { BluetoothService.openSystemBluetoothSettings() }
                }

                ForEach(pairing.discovered.filter { !$0.isPaired }) { device in
                    HStack {
                        Image(systemName: device.symbol).frame(width: 24)
                        Text(device.name)
                        Spacer()
                        Button("Pair") { pairing.pair(device.id) }
                            .disabled(isPairing)
                    }
                }
            }

            Section("Supported for head tracking") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("• Sony: WF-1000XM5, WH-1000XM5, WF/WH-1000XM6, ULT WEAR, LinkBuds (Android Head Tracker HID)")
                    Text("• Google: Pixel Buds Pro, Pixel Buds Pro 2 (Android Head Tracker HID)")
                    Text("• Other TWS & Spatial: Android Head Tracker HID (`0x0020:0x00E1`) & macOS Spatial Motion headsets")
                }
                .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            while !Task.isCancelled {
                controller.refreshDevices(allowPrompt: true)
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onDisappear { pairing.stopSearch() }
    }

    private var isPairing: Bool {
        if case .pairing = pairing.state { return true }
        return false
    }

    @ViewBuilder private var pairingStatus: some View {
        switch pairing.state {
        case .idle, .searching: EmptyView()
        case .pairing(let name): Text("Pairing with \(name)…").foregroundStyle(.secondary)
        case .paired(let name): Label("Paired \(name)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message): Text(message).foregroundStyle(.orange).lineLimit(2)
        }
    }

    private func subtitle(for device: HeadphoneDevice) -> String {
        var parts = [device.isConnected ? "Connected" : "Not connected", device.protocolLabel]
        if device.isConnected, controller.motionStreaming { parts.append("motion live") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Pointer

struct PointerSettingsView: View {
    @EnvironmentObject private var controller: AppController

    var body: some View {
        Form {
            Section("Live head tracking") {
                HeadVisualizer(
                    live: controller.live,
                    tiltThreshold: controller.settings.gestures.tiltAngle,
                    headsetModel: controller.connectedHeadphones?.visualModel
                        ?? controller.pairedHeadphones.first(where: \.likelySupportsMotion)?.visualModel
                        ?? .wfXM5
                )
                .padding(.vertical, 6)
                if !controller.motionStreaming {
                    Text(controller.trackingEnabled ? "Waiting for motion data… wear your connected headphones to begin." : "Turn on head tracking to see live data.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Fine aiming") {
                Toggle("Adapt smoothing to speed", isOn: $controller.settings.smartAssist.adaptiveSmoothing)
                Toggle("Learn resting tremor and drift", isOn: $controller.settings.smartAssist.tremorCompensation)
                Toggle("Magnetic targets", isOn: $controller.settings.smartAssist.magneticTargets)
                Text("Small buttons and links gently guide the pointer toward their center while you move over them. Move away to release.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Movement") {
                LabeledSlider(title: "Speed", value: $controller.settings.pointer.sensitivity, range: 0.2...4,
                              format: { String(format: "%.1f×", $0) })
                LabeledSlider(title: "Acceleration", value: $controller.settings.pointer.acceleration, range: 0...2,
                              format: { String(format: "%.1f", $0) },
                              help: "Higher = quick head turns travel farther; slow turns stay precise.")
                LabeledSlider(title: "Steadiness (dead zone)", value: $controller.settings.pointer.deadzone, range: 0...20,
                              format: { String(format: "%.0f°/s", $0) },
                              help: "Ignores tiny movements so the pointer holds still while you read.")
                LabeledSlider(title: "Smoothing", value: $controller.settings.pointer.smoothing, range: 0...0.9,
                              format: { String(format: "%.0f%%", $0 * 100) },
                              help: "Higher smoothing reduces jitter but adds slight inertia.")
                Toggle("Invert left / right", isOn: $controller.settings.pointer.invertHorizontal)
                Toggle("Invert up / down", isOn: $controller.settings.pointer.invertVertical)
            }

            Section("Scroll mode") {
                Picker("Scroll type", selection: $controller.settings.pointer.scrollStyle) {
                    ForEach(ScrollStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                LabeledSlider(title: "Scroll speed", value: $controller.settings.pointer.scrollSpeed, range: 0.2...4,
                              format: { String(format: "%.1f×", $0) })
                Toggle("Invert scroll direction", isOn: $controller.settings.pointer.invertScroll)
                Text(controller.settings.pointer.scrollStyle == .continuous
                     ? "Continuous slow: lightly look down or up past 5° and hold to glide steadily without repeated nodding. Press \(HotKey.recenter.display) anytime to re-zero your resting posture."
                     : "Move with head: scrolls directly as your head moves and stops the moment your head is still. Toggle Scroll Mode with \(HotKey.scrollMode.display).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Gestures

struct GestureSettingsView: View {
    @EnvironmentObject private var controller: AppController

    var body: some View {
        Form {
            if let last = controller.lastTriggerDescription {
                Section {
                    Label("Last detected: \(last)", systemImage: "waveform.path.ecg")
                }
            }

            Section("Head gestures") {
                ForEach([Trigger.nod, .shake, .tiltLeft, .tiltRight]) { trigger in
                    ActionPicker(trigger: trigger, action: binding(trigger))
                }
                LabeledSlider(title: "Nod size needed", value: $controller.settings.gestures.nodAmplitude, range: 3...20, step: 0.5,
                              format: { String(format: "%.1f°", $0) },
                              help: controller.lastNodDepth.map { String(format: "Your last nod was %.1f°. Lower = easier nods, higher = fewer accidental clicks.", $0) }
                                ?? "Lower = easier nods, higher = fewer accidental clicks.")
                LabeledSlider(title: "Shake size needed", value: $controller.settings.gestures.shakeAmplitude, range: 4...25, step: 0.5,
                              format: { String(format: "%.1f°", $0) })
                LabeledSlider(title: "Tilt angle", value: $controller.settings.gestures.tiltAngle, range: 10...40,
                              format: { String(format: "%.0f°", $0) })
                LabeledSlider(title: "Tilt hold", value: $controller.settings.gestures.tiltHold, range: 0.1...1.0,
                              format: { String(format: "%.1fs", $0) })
                Toggle("Swap tilt left / right", isOn: $controller.settings.gestures.swapTiltDirection)
                Text("A sustained chin dip blocks clicks through the return to neutral. Use ⌃⌥D to start and drop a drag.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Nod and shake clicks land where the pointer was right before the movement began, so the gesture never shifts your target.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Hover click") {
                if controller.settings.interaction.restMenu || controller.settings.interaction.readingMode {
                    Text("Hover and hold-to-double-click are paused by Smart Controls.").foregroundStyle(.secondary)
                }
                Toggle("Click when the pointer rests", isOn: $controller.settings.dwell.enabled)
                Toggle("Only on buttons, links and clickable controls", isOn: $controller.settings.dwell.smart)
                    .disabled(!controller.settings.dwell.enabled)
                ActionPicker(trigger: .dwell, action: binding(.dwell))
                    .disabled(!controller.settings.dwell.enabled)
                LabeledSlider(title: "Rest time", value: $controller.settings.dwell.duration, range: 0.3...3,
                              format: { String(format: "%.1fs", $0) })
                    .disabled(!controller.settings.dwell.enabled)
                LabeledSlider(title: "Rest radius", value: $controller.settings.dwell.radius, range: 4...40,
                              format: { String(format: "%.0f pt", $0) })
                    .disabled(!controller.settings.dwell.enabled)
                Text("A progress ring fills around the pointer and clicks when full. Paused automatically while you type.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Nod negation (stabilize cursor)", isOn: $controller.settings.smartAssist.nodNegation)
                Toggle("Nod up to right-click", isOn: $controller.settings.smartAssist.nodUpToRightClick)
                    .disabled(controller.settings.actions[.nod] != .leftClick)
                Toggle("Hold steady to arm 2× double-click", isOn: $controller.settings.smartAssist.holdStillDoubleClick)
                    .disabled(controller.settings.actions[.nod] != .leftClick)
                if controller.settings.interaction.doubleNod {
                    Text("Double nod replaces the 2× badge. Change it in Smart Controls.").font(.caption)
                }
                if controller.effective.nodDoubleClickEnabled {
                    LabeledSlider(title: "Minimum hold time", value: $controller.settings.smartAssist.doubleClickHoldDuration, range: 1.0...3.5, step: 0.5,
                                  format: { String(format: "%.1fs", $0) },
                                  help: holdHint)
                }
                Toggle("Precision aim on small targets", isOn: $controller.settings.smartAssist.precisionAim)
                Toggle("Pause cursor while typing", isOn: $controller.settings.smartAssist.pauseWhileTyping)
            } header: {
                Text("Smart Assist")
            } footer: {
                if controller.settings.actions[.nod] != .leftClick {
                    Text("Set Nod to Left click to use chin-up right-click and hold-to-double-click.")
                } else if controller.settings.nodRightClickEnabled {
                    let lift = controller.settings.gestures.upwardNodAmplitude
                    Text("Lift your chin at least \(lift.formatted(.number.precision(.fractionLength(0...2))))° and come straight back to right-click.")
                }
            }

            Section {
                Toggle("Intercept headphone tap / stem buttons as clicks", isOn: $controller.settings.stemControlsEnabled)
                ForEach([Trigger.stemSingle, .stemDouble, .stemTriple]) { trigger in
                    ActionPicker(trigger: trigger, action: binding(trigger))
                        .disabled(!controller.settings.stemControlsEnabled)
                }
                Toggle("Keep silent audio route active", isOn: $controller.settings.keepAudioRouteActive)
            } header: {
                Text("Headphone buttons & audio keep-alive")
            } footer: {
                Text("Leave button interception off if you control Spotify or Apple Music with head tilts, hold-key shortcuts, or earbud taps. Turning it on claims macOS Now Playing for click triggers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var holdHint: String {
        let settings = controller.settings
        let time = String(format: "%.1fs", settings.effectiveDoubleClickHoldDuration)
        let hint = "Hold over a file or row for \(time) total. Nod down when 2× appears."
        return settings.effectiveDoubleClickHoldDuration > settings.smartAssist.doubleClickHoldDuration
            ? hint + " This includes a 0.9s pause after the hover action."
            : hint
    }

    private func binding(_ trigger: Trigger) -> Binding<PointerAction> {
        Binding(
            get: { controller.settings.actions[trigger] },
            set: { controller.settings.actions[trigger] = $0 }
        )
    }
}

// MARK: - General

struct GeneralView: View {
    @EnvironmentObject private var controller: AppController
    @EnvironmentObject private var updates: UpdateController

    var body: some View {
        Form {
            Section("Global keyboard shortcuts") {
                ForEach(HotKey.all, id: \.id) { key in
                    HStack {
                        Text(key.description)
                        Spacer()
                        Text(key.display)
                            .font(.body.monospaced())
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 5).fill(.quaternary))
                    }
                }
            }

            Section {
                Toggle("Enable hold-key shortcut modes", isOn: $controller.settings.holdKeys.enabled)
                ForEach(HoldKeyChord.allCases) { chord in
                    Toggle(isOn: Binding(
                        get: { controller.settings.holdKeys.isEnabled(chord) },
                        set: { controller.settings.holdKeys.setEnabled(chord, $0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(chord.title)
                                Text(chord.modifierDisplay)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text(chord.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!controller.settings.holdKeys.enabled)
                }
            } header: {
                Text("Hold-key shortcut modes")
            } footer: {
                Text("Hold the modifier keys and turn or look past a deliberate angular threshold. Quick keystrokes like ⌘⇧4 or Option-click will not trigger.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { controller.launchAtLogin }, set: { controller.setLaunchAtLogin($0) }))
                Toggle("Route Mac sound output to headphones when tracking starts", isOn: $controller.settings.routeAudioToHeadphones)
                Toggle("Show on-screen HUD banners", isOn: $controller.settings.showHUD)
                Toggle("Show click ripple", isOn: $controller.settings.showClickPulse)
            }

            if controller.supportsSelfUpdate {
                Section("Updates") {
                    Toggle("Check for updates automatically", isOn: $controller.settings.checkForUpdates)
                    HStack {
                        if let update = updates.available {
                            Label("HeadPilot \(update.version.description) is available", systemImage: "arrow.down.circle.fill")
                            Spacer()
                            Button("View Update…") {
                                controller.showUpdate()
                            }
                        } else {
                            Text(updateStatus).foregroundStyle(.secondary)
                            Spacer()
                            Button("Check Now") { updates.check(manual: true) }
                                .disabled(updates.status == .checking)
                        }
                    }
                }
            }

            DiagnosticsSection()

            Section {
                HStack {
                    Button("Reset all settings", role: .destructive) { controller.resetSettings() }
                    Spacer()
                    Text("HeadPilot \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                        .foregroundStyle(.secondary)
                }
            }

            Section("About") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("HeadPilot — Hands-free head-tracking pointer for macOS")
                        .font(.callout.weight(.medium))
                    Text("Maintained by Vishisht Goutam. Built upon Muhammad Afham’s AirCursor and Nicholas Slattery’s sony-head-tracker HID bridge.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        if let repoURL = URL(string: "https://github.com/vishisht245/HeadPilot") {
                            Link("HeadPilot", destination: repoURL)
                        }
                        if let upstreamURL = URL(string: "https://github.com/m-afham/AirCursor") {
                            Link("AirCursor (m-afham)", destination: upstreamURL)
                        }
                        if let trackerURL = URL(string: "https://github.com/NicholasSlattery/sony-head-tracker") {
                            Link("sony-head-tracker", destination: trackerURL)
                        }
                    }
                    .font(.callout)
                    .padding(.top, 2)
                }
                .padding(.vertical, 2)
            }
        }
        .formStyle(.grouped)
    }

    private var updateStatus: String {
        let version = "HeadPilot \(updates.currentVersion)"
        switch updates.status {
        case .idle: return version
        case .checking: return "Checking…"
        case .upToDate(let date):
            return "\(version) is up to date · checked \(date.formatted(date: .omitted, time: .shortened))"
        case .failed: return "Couldn’t reach GitHub. Try again later."
        }
    }
}
