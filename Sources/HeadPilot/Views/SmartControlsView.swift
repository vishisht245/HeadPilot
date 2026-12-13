import SwiftUI
import HeadPilotCore

private final class ApplicationList: ObservableObject {
    @Published var names: [String: String] = [:]
}

struct SmartControlsView: View {
    @EnvironmentObject private var controller: AppController
    @StateObject private var list = ApplicationList()
    private var apps: [String: String] { list.names }

    private var controls: Binding<InteractionSettings> { $controller.settings.interaction }
    private var options: InteractionSettings { controller.settings.interaction }

    var body: some View {
        Form {
            Section {
                HStack {
                    Label("Smart Controls", systemImage: "slider.horizontal.3").font(.title2.bold())
                    Spacer()
                    Button("Gesture guide", systemImage: "book") { controller.openGuide() }
                }
                Text("A quick nod clicks. Keep your chin down to block clicks until you return and settle. Start and drop a drag with ⌃⌥D.")
                    .foregroundStyle(.secondary)
            }
            quality
            calibration
            profiles
            modes
            Section("Run a macOS Shortcut") {
                TextField("Shortcut name", text: controls.shortcutName, prompt: Text("Exact name in Shortcuts"))
                Text("Assign Run macOS Shortcut to one gesture in Clicks & Gestures. The shortcut runs with your permissions each time that gesture fires.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { loadApps() }
        .onDisappear { if controller.calibration != nil { controller.finishCalibration(apply: false) } }
    }

    private var quality: some View {
        let live = controller.live
        return Section("Tracking quality") {
            if controller.motionStreaming {
                HStack {
                    metric("Sample rate", String(format: "%.1f Hz", live.hz))
                    metric("Timing jitter", String(format: "%.1f ms", live.jitterMS))
                    metric("Gaps", String(live.gaps))
                    metric("Smoothing", String(format: "%.0f%%", live.smoothing * 100))
                }
                LabeledContent("Input", value: live.activity)
                Button("Test gestures safely", systemImage: "hand.tap") { controller.startGestureCheck() }
                    .disabled(!controller.trackingEnabled || controller.isDragging || controller.mode == .scroll || controller.calibration != nil)
                Text("Follow the prompts to check gestures. Head movements and clicks stay inside the test.").font(.caption).foregroundStyle(.secondary)
                LabeledContent("Learned vibration", value: String(format: "%.2f°/s", live.noise))
                Text("Timing covers the latest 100 intervals. A gap is over 120 ms. The vibration estimate stays in memory.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label("Waiting for headphone motion", systemImage: "headphones")
            }
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).minimumScaleFactor(0.7).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var calibration: some View {
        Section("Personal calibration") {
            if let session = controller.calibration {
                Label(session.phase.rawValue, systemImage: "waveform.path.ecg").font(.headline)
                ProgressView(value: min(session.elapsed, 30), total: 30)
                if session.phase == .done {
                    if let suggestion = session.suggestion {
                        LabeledContent("Speed", value: String(format: "%.2f×", suggestion.sensitivity))
                        LabeledContent("Dead zone", value: String(format: "%.1f°/s", suggestion.deadzone))
                        LabeledContent("Smoothing", value: String(format: "%.0f%%", suggestion.smoothing * 100))
                        LabeledContent("Nod size", value: String(format: "%.1f°", suggestion.nodAmplitude))
                        Button("Apply these settings") { controller.finishCalibration(apply: true) }.buttonStyle(.borderedProminent)
                    } else {
                        Text("Couldn’t measure a steady rest, a full turn and three nods. Your settings are unchanged.")
                        Button("Try again") { controller.startCalibration() }
                    }
                } else {
                    Text("Remaining \(Int(ceil(30 - session.elapsed))) s  ·  Nods \(session.count) / 3  ·  Head controls paused")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Button("Cancel") { controller.finishCalibration(apply: false) }
            } else {
                Text("In pointer mode, rest, turn and nod for 30 seconds. Review your settings before saving. Use your keyboard or mouse to finish while head controls are paused.")
                Button("Start calibration") { controller.startCalibration() }
                    .disabled(!controller.motionStreaming || !controller.trackingEnabled || controller.isDragging || controller.mode == .scroll)
            }
        }
    }

    private func loadApps() {
        var apps: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier {
                apps[id] = app.localizedName ?? id
            }
        }
        list.names = apps
    }

    private var profiles: some View {
        let saved = options.profiles.keys.sorted()
        return Section("App profiles") {
            ForEach(saved, id: \.self) { id in
                Picker(apps[id] ?? id, selection: Binding(
                    get: { options.profiles[id] ?? .standard },
                    set: { controller.settings.interaction.profiles[id] = $0 == .standard ? nil : $0 }
                )) {
                    ForEach(AppProfile.allCases) { Text($0.rawValue).tag($0) }
                }
                Text((options.profiles[id] ?? .standard).detail).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Menu("Add open app") {
                    ForEach(apps.keys.sorted(by: { (apps[$0] ?? $0) < (apps[$1] ?? $1) }), id: \.self) { id in
                        if options.profiles[id] == nil {
                            Menu(apps[id] ?? id) {
                                ForEach(AppProfile.allCases.dropFirst()) { profile in
                                    Button(profile.rawValue) { controller.settings.interaction.profiles[id] = profile }
                                }
                            }
                        }
                    }
                }
                Button("Refresh", systemImage: "arrow.clockwise") { loadApps() }
            }
            Text("Profiles follow the front app. Choose Standard to remove an override. Browse uses tilts for Back and Forward. Media uses tilts for tracks.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var modes: some View {
        Section("Pointing & rest") {
            Toggle("Hold ⇧ for precision or ⌃⇧ to freeze the pointer", isOn: controls.modifierTools)
            Toggle("Allow 40% more hover time when drifting", isOn: controls.adaptiveHover)
            Toggle("Rest after 45 seconds of stillness", isOn: controls.idlePause)
            if options.idlePause { Text("Move your head 3° to wake. Let it settle before the next gesture.").font(.caption) }
            Toggle("Reading mode", isOn: controls.readingMode)
            Toggle("Scroll at the top and bottom edges in Reading mode", isOn: controls.edgeScroll)
            Text("Reading mode turns off hover and the 2× badge. Edge scrolling starts after 0.65 s inside a 14-point strip.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Alternative gestures") {
            Toggle("Double nod to double-click", isOn: controls.doubleNod)
                .disabled(controller.settings.actions[.nod] != .leftClick)
            Text("Replaces the 2× badge. A single nod waits 0.58 s for a second nod at the same spot. Requires Nod set to Left click.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Rest for 3 seconds to open the radial menu", isOn: controls.restMenu)
            Text("Replaces hover and the 2× badge. You can always open the menu in pointer mode with ⌃⌥M. Look left, up or right and hold for 0.45 s. Look down to cancel.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
