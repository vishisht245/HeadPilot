import AppKit
import SwiftUI
import HeadPilotCore

// MARK: - Steps

/// Deliberately short: set up, try real gestures & 2× double-click, see the cheat sheet.
enum TourStep: Int, CaseIterable, Identifiable {
    case welcome, permissions, connect, tryIt, done

    var id: Int { rawValue }

    var eyebrow: String {
        switch self {
        case .welcome: "Welcome"
        case .permissions: "Step 1 of 3"
        case .connect: "Step 2 of 3"
        case .tryIt: "Step 3 of 3"
        case .done: "All set"
        }
    }
}

// MARK: - Tour

private final class TourViewState: ObservableObject {
    @Published var triedIt = false
}

/// First-run guided tour. Progress lives in AppController (persisted), so leaving for
/// System Settings and coming back resumes on the same step.
struct TourView: View {
    @EnvironmentObject private var controller: AppController
    @EnvironmentObject private var pairing: PairingService
    @Environment(\.dismissWindow) private var dismissWindow

    @StateObject private var ui = TourViewState()

    private var step: TourStep { TourStep(rawValue: controller.tourStep) ?? .welcome }

    var body: some View {
        HStack(spacing: 0) {
            TourStage(step: step)
                .frame(width: 340)

            VStack(alignment: .leading, spacing: 0) {
                ProgressDots(current: step)
                    .padding(.bottom, 20)

                Group {
                    content
                }
                .id(step)
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .opacity
                ))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                footer
            }
            .padding(.horizontal, 36)
            .padding(.top, 32)
            .padding(.bottom, 26)
        }
        .frame(width: 960, height: 640)
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .onAppear {
            NSApp.activate()
            controller.windowVisibilityChanged()
            Diagnostics.log.notice("Guided tour shown (step \(controller.tourStep, privacy: .public))")
        }
        .onDisappear { controller.windowVisibilityChanged() }
        .onReceive(NotificationCenter.default.publisher(for: .tourShowStep)) { note in
            if let raw = note.object as? Int { controller.tourStep = raw }
        }
        .onChange(of: permissionsGranted) { _, granted in
            guard granted, step == .permissions else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                if step == .permissions { go(1) }
            }
        }
    }

    private var permissionsGranted: Bool {
        let hidReady = SonyHeadphoneMotionService.bundledBinaryPath != nil && controller.settings.backendMode != .coreMotion
        let motionOK = hidReady || controller.motionAuthorization == .authorized
        return controller.accessibilityTrusted && motionOK
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: WelcomeStep()
        case .permissions: PermissionsStep()
        case .connect: ConnectStep()
        case .tryIt: TryItStep(done: {
            guard !ui.triedIt else { return }
            NSSound(named: "Glass")?.play()
            withAnimation(.spring(duration: 0.35)) { ui.triedIt = true }
        })
        case .done: DoneStep()
        }
    }

    private var footer: some View {
        HStack {
            if step != .welcome {
                Button("Back") { go(-1) }
                    .buttonStyle(.borderless)
            }
            if step != .done {
                Button("Skip tour") { finish() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
            }
            Spacer()
            // Never blocks: every step can be continued, ready or not.
            Button(primaryTitle) {
                step == .done ? finish() : go(1)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 16)
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: "Get started"
        case .done: "Start using HeadPilot"
        default: "Continue"
        }
    }

    private func go(_ delta: Int) {
        guard let next = TourStep(rawValue: step.rawValue + delta) else { return }
        withAnimation(.smooth(duration: 0.35)) { controller.tourStep = next.rawValue }
    }

    private func finish() {
        controller.completeOnboarding()
        controller.windowCloser?(WindowID.tour)
        dismissWindow(id: WindowID.tour)
    }
}

// MARK: - Stage (left column)

private final class TourStageState: ObservableObject {
    @Published var demoModel: HeadsetVisualModel = .wfXM5
}

private struct TourStage: View {
    @EnvironmentObject private var controller: AppController
    @EnvironmentObject private var pairing: PairingService
    @StateObject private var ui = TourStageState()
    let step: TourStep

    private var activeModel: HeadsetVisualModel {
        controller.connectedHeadphones?.visualModel ?? ui.demoModel
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [Color(red: 0.06, green: 0.08, blue: 0.16), Color(red: 0.11, green: 0.12, blue: 0.27)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.24), .clear],
                center: .center, startRadius: 10, endRadius: 260
            )
            .ignoresSafeArea()

            Headset3DView(
                state: stageState,
                live: controller.live,
                model: activeModel
            )
            .padding(.bottom, 74)

            VStack(spacing: 10) {
                statusPill

                if controller.connectedHeadphones == nil {
                    HStack(spacing: 4) {
                        ForEach([HeadsetVisualModel.wfXM5, .whXM5, .whClassic]) { option in
                            Button(option.shortTitle) {
                                ui.demoModel = option
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: ui.demoModel == option ? .semibold : .regular))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(
                                Capsule().fill(ui.demoModel == option ? .white.opacity(0.18) : .clear)
                            )
                            .foregroundStyle(ui.demoModel == option ? .white : .white.opacity(0.62))
                        }
                    }
                    .padding(3)
                    .background(.white.opacity(0.06), in: Capsule())
                }

                Text("HeadPilot")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(.bottom, 22)
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            if let paired = controller.pairedHeadphones.first(where: \.likelySupportsMotion) {
                ui.demoModel = paired.visualModel
            }
        }
    }

    private var stageState: HeadsetState {
        if controller.motionStreaming { return .live }
        if pairing.isSearching || step == .connect { return .searching }
        return .idle
    }

    private var statusPill: some View {
        let modelName = controller.connectedHeadphones?.visualModel.displayName ?? ui.demoModel.displayName
        let (text, color): (String, Color) = {
            if controller.motionStreaming {
                if !controller.trackingEnabled { return ("\(modelName) · Paused", .orange) }
                return (controller.mode == .scroll ? "\(modelName) · Scroll mode" : "\(modelName) · Live", .green)
            }
            if pairing.isSearching { return ("Searching…", .blue) }
            if controller.connectedHeadphones != nil { return ("\(modelName) · waiting", .yellow) }
            return ("Demo: \(modelName)", .gray)
        }()
        return HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
                .shadow(color: color, radius: 4)
            Text(text).font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.white.opacity(0.08), in: Capsule())
        .foregroundStyle(.white.opacity(0.92))
        .animation(.default, value: text)
    }
}

private struct ProgressDots: View {
    let current: TourStep

    var body: some View {
        HStack(spacing: 10) {
            Text(current.eyebrow.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 5) {
                ForEach(TourStep.allCases) { s in
                    Capsule()
                        .fill(s.rawValue <= current.rawValue ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(width: s == current ? 18 : 6, height: 6)
                }
            }
            .animation(.smooth, value: current)
        }
    }
}

// MARK: - Shared pieces

private struct StepHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 27, weight: .bold))
            Text(subtitle)
                .font(.system(size: 14.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 18)
    }
}

private struct PlayArea<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.secondary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.secondary.opacity(0.15)))
            .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

private struct SuccessBadge: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.green)
            .transition(.scale.combined(with: .opacity))
    }
}

private struct TrackingHint: View {
    @EnvironmentObject private var controller: AppController

    var body: some View {
        if !controller.trackingEnabled {
            HStack {
                Label(
                    controller.accessibilityTrusted
                        ? "Head tracking is off."
                        : "Allow Accessibility to turn on head tracking.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.callout)
                .foregroundStyle(.orange)
                Spacer()
                Button(controller.accessibilityTrusted ? "Turn on head tracking" : "Allow…") {
                    controller.accessibilityTrusted ? controller.setTracking(true) : controller.requestAccessibility()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.bottom, 10)
        } else if !controller.motionStreaming {
            Label("Waiting for head motion — put your headphones on and check Sound output if needed.", systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .padding(.bottom, 10)
        }
    }
}

extension AppController {
    func howTo(_ action: PointerAction) -> String? {
        let triggers = settings.actions.triggers(for: action).filter { t in
            (t != .dwell || settings.dwell.enabled) && (!t.isStem || settings.stemControlsEnabled)
        }
        guard !triggers.isEmpty else { return nil }
        return triggers.map(\.phrase).joined(separator: " or ")
    }
}

extension Trigger {
    var phrase: String {
        switch self {
        case .stemSingle: "single-tap your headphones"
        case .stemDouble: "double-tap your headphones"
        case .stemTriple: "triple-tap your headphones"
        case .nod: "nod"
        case .shake: "shake your head"
        case .tiltLeft: "tilt left"
        case .tiltRight: "tilt right"
        case .dwell: "rest the pointer"
        }
    }
}

// MARK: - Welcome

private struct WelcomeStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Your headphones.\nHands‑free Mac control.")
                .font(.system(size: 36, weight: .bold))
                .padding(.bottom, 12)
            Text("Turn your head to steer the pointer. Learn to click, open files and scroll through pages hands-free.")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 26)

            VStack(alignment: .leading, spacing: 18) {
                feature("cursorarrow.motionlines", "Steer across every display", "Velocity-based tracking works with Sony XM5/XM6, ULT WEAR, Pixel Buds, Android HID, and macOS Spatial headsets.")
                feature("cursorarrow.click.2", "Smart single, 2× double & right clicks", "Try the default gestures. Rest on a control to click, nod down when 2× appears to open a file, or flick your chin up to right-click.")
                feature("arrow.up.and.down.circle", "Scroll Mode & Hold-Key shortcuts", "Use Continuous Slow scroll (⌃⌥S), tilt left/right for music tracks, or hold ⌘⇧, ⌥, ⌃, ⌘⌥ while moving your head.")
                feature("lock", "Private & 100% local", "Motion sensors are processed in memory on this Mac — no camera, cloud, or analytics.")
            }

            Spacer()
            Text("Takes about a minute: approve Accessibility, connect headphones, and try every gesture live.")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14.5, weight: .semibold))
                Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Permissions

private struct PermissionsStep: View {
    @EnvironmentObject private var controller: AppController

    private var hidBundled: Bool { SonyHeadphoneMotionService.bundledBinaryPath != nil }
    private var motionReady: Bool {
        (hidBundled && controller.settings.backendMode != .coreMotion) || controller.motionAuthorization == .authorized
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                title: "Two quick permissions",
                subtitle: "Approve Accessibility so HeadPilot can move the cursor and click. This step advances automatically once granted."
            )
            VStack(spacing: 12) {
                row(
                    symbol: "cursorarrow.click.2",
                    title: "Accessibility",
                    detail: "Lets HeadPilot steer the pointer, synthesize single/double/right clicks, scroll, and send shortcuts. Already switched on after a rebuild? Remove HeadPilot with −, then click Allow again.",
                    granted: controller.accessibilityTrusted,
                    actionTitle: "Allow…",
                    action: controller.requestAccessibility
                )
                row(
                    symbol: "headphones",
                    title: "Bluetooth HID & Head Motion",
                    detail: hidBundled && controller.settings.backendMode != .coreMotion
                        ? "Android Head Tracker HID bridge is bundled. When headphones connect for the first time, allow Input Monitoring / Bluetooth if macOS prompts."
                        : "Reads head rotation sensors locally on your Mac for hands-free pointer control.",
                    granted: motionReady,
                    denied: controller.motionAuthorization == .denied && !hidBundled,
                    secondaryTitle: hidBundled ? "Input Monitoring…" : nil,
                    secondaryAction: AppController.openInputMonitoringSettings,
                    actionTitle: controller.settings.backendMode == .coreMotion ? "Allow…" : "Input Monitoring…",
                    action: {
                        if controller.settings.backendMode == .coreMotion {
                            controller.requestMotionAccess()
                        } else {
                            AppController.openInputMonitoringSettings()
                        }
                    }
                )
            }
            Spacer()
        }
    }

    private func row(
        symbol: String,
        title: String,
        detail: String,
        granted: Bool,
        denied: Bool = false,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .foregroundStyle(Color.accentColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(detail).font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if denied {
                    Text("Turned off — enable HeadPilot in System Settings › Privacy & Security › Motion & Fitness.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 14)
            VStack(alignment: .trailing, spacing: 6) {
                if granted {
                    SuccessBadge(text: "Ready")
                } else {
                    Button(denied ? "Open Settings" : actionTitle) {
                        if denied, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                            NSWorkspace.shared.open(url)
                        } else {
                            action()
                        }
                    }
                    .controlSize(.large)
                }
                if let secondaryTitle, let secondaryAction, granted {
                    Button(secondaryTitle, action: secondaryAction)
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.07)))
        .animation(.spring(duration: 0.3), value: granted)
    }
}

// MARK: - Connect

private final class ConnectStepState: ObservableObject {
    @Published var showPairing = false
}

private struct ConnectStep: View {
    @EnvironmentObject private var controller: AppController
    @EnvironmentObject private var pairing: PairingService
    @StateObject private var ui = ConnectStepState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                title: "Connect your headphones",
                subtitle: "Put your headset on so its head-tracking sensors wake up. When the 3D headset on the left mirrors your head, you’re streaming live."
            )

            if !controller.trackingEnabled, controller.accessibilityTrusted {
                TrackingHint()
            }
            if controller.motionStreaming {
                VStack(alignment: .leading, spacing: 8) {
                    SuccessBadge(text: "Head tracking is live (\(controller.activeSource.displayName))")
                    Text("Look left, right, up, and down gently — both the 3D headset and your cursor follow smoothly.")
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.green.opacity(0.08)))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if controller.needsAudioHandoff {
                        callout(
                            "Headphones are playing for another device",
                            "macOS only streams head-tracking sensors when your headphones hold active audio focus. Choose them in Control Center › Sound.",
                            button: "Open Sound Settings",
                            action: AppController.openSoundSettings
                        )
                    }
                    ForEach(controller.pairedHeadphones) { device in
                        HStack {
                            Image(systemName: device.symbol).frame(width: 26)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.name).font(.system(size: 14, weight: .medium))
                                Text("\(device.isConnected ? "Connected" : "Not connected") · \(device.protocolLabel)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if controller.busyDeviceID == device.id {
                                ProgressView().controlSize(.small)
                            } else if !device.isConnected {
                                Button("Connect") { controller.connect(device) }
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.07)))
                    }
                    if controller.pairedHeadphones.isEmpty {
                        Text("No paired headphones detected yet.").foregroundStyle(.secondary)
                    }
                    DisclosureGroup("Pair new headphones", isExpanded: $ui.showPairing) {
                        pairingPanel.padding(.top, 8)
                    }
                    .padding(.top, 4)
                }
            }
            Spacer()
            Text("Supports Sony WF/WH-1000XM5 & XM6, ULT WEAR, LinkBuds, Google Pixel Buds Pro, and other head-tracking TWS / Spatial headphones.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .task {
            while !Task.isCancelled {
                controller.refreshDevices(allowPrompt: true)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onDisappear { pairing.stopSearch() }
    }

    private var pairingPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Put your headphones or charging case into Bluetooth pairing mode, then click Search below.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(pairing.isSearching ? "Stop searching" : "Search") {
                    pairing.isSearching ? pairing.stopSearch() : pairing.startSearch()
                }
                if pairing.isSearching { ProgressView().controlSize(.small) }
                Spacer()
                Button("Bluetooth Settings…") { BluetoothService.openSystemBluetoothSettings() }
                    .buttonStyle(.borderless)
            }
            ForEach(pairing.discovered.filter { !$0.isPaired }) { device in
                HStack {
                    Image(systemName: device.symbol)
                    Text(device.name)
                    Spacer()
                    Button("Pair") { pairing.pair(device.id) }
                }
            }
            switch pairing.state {
            case .pairing(let name): Text("Pairing with \(name)…").font(.callout).foregroundStyle(.secondary)
            case .paired(let name): SuccessBadge(text: "Paired \(name)")
            case .failed(let message): Text(message).font(.callout).foregroundStyle(.orange)
            default: EmptyView()
            }
        }
    }

    private func callout(_ title: String, _ detail: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: controller.connectedHeadphones?.symbol ?? "headphones")
                .font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(button, action: action)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.1)))
    }
}

// MARK: - Try it

private final class TryItStepState: ObservableObject {
    @Published var hits = 0
    @Published var hovering = false
    @Published var hoveringCard = false
    @Published var cardSelected = false
    @Published var cardStatus: String?
    @Published var usedHover = false
    @Published var usedNodDown = false
    @Published var usedDoubleClick = false
    @Published var usedRightClick = false
}

/// Interactive practice playground: calibrate nod depth with "Click me",
/// plus try 2× double-click and chin-up right-click on the sample Finder-style card.
private struct TryItStep: View {
    @EnvironmentObject private var controller: AppController
    let done: () -> Void

    @StateObject private var ui = TryItStepState()

    private let spots: [CGPoint] = [CGPoint(x: 0.50, y: 0.30), CGPoint(x: 0.22, y: 0.28), CGPoint(x: 0.78, y: 0.32)]
    private let goal = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(title: "Try clicking & gestures — hands‑free", subtitle: subtitle)
            TrackingHint()
            PlayArea {
                GeometryReader { geo in
                    let finished = ui.hits >= goal
                    let spot = spots[min(ui.hits, spots.count - 1)]

                    Text(finished ? "Button complete!" : "Click me")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 154, height: 54)
                        .background(RoundedRectangle(cornerRadius: 16).fill(finished ? Color.green : Color.accentColor))
                        .scaleEffect(ui.hovering && !finished ? 1.07 : 1)
                        .shadow(color: Color.accentColor.opacity(ui.hovering ? 0.5 : 0), radius: 14)
                        .overlay(PointerTarget(
                            onHover: { h in withAnimation(.spring(duration: 0.2)) { ui.hovering = h } },
                            onClick: { button, count in
                                if button == .left, ui.hits < goal {
                                    withAnimation(.spring(duration: 0.35)) { ui.hits += 1 }
                                    if ui.hits >= goal { done() }
                                }
                                if button == .right {
                                    withAnimation { ui.usedRightClick = true }
                                }
                                if button == .left, count >= 2 {
                                    withAnimation { ui.usedDoubleClick = true }
                                }
                            }
                        ))
                        .position(x: geo.size.width * spot.x, y: geo.size.height * spot.y)

                    // Finder-style practice item for selection, opening and right-click.
                    HStack(spacing: 12) {
                        Image(systemName: ui.usedDoubleClick ? "folder.fill.badge.plus" : "folder.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(ui.usedDoubleClick ? Color.green : Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Practice Folder")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(ui.cardStatus ?? folderHint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(width: max(260, geo.size.width - 36))
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(ui.cardSelected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor).opacity(0.75))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(ui.hoveringCard || ui.cardSelected ? Color.accentColor.opacity(0.65) : Color.secondary.opacity(0.25), lineWidth: 1.5)
                    )
                    .overlay(PointerTarget(
                        supportsDoubleClick: true,
                        onHover: { h in withAnimation(.easeOut(duration: 0.15)) { ui.hoveringCard = h } },
                        onClick: { button, count in
                            switch (button, count) {
                            case (.right, _):
                                ui.cardStatus = "Right‑clicked! Context action detected."
                                withAnimation { ui.usedRightClick = true }
                            case (.left, let c) where c >= 2:
                                ui.cardStatus = "Double‑clicked (2×)! Folder opened."
                                withAnimation {
                                    ui.cardSelected = true
                                    ui.usedDoubleClick = true
                                }
                            case (.left, _):
                                ui.cardStatus = controller.settings.nodDoubleClickEnabled
                                    ? "Selected. Stay here until 2× appears, then nod down."
                                    : "Folder selected."
                                withAnimation { ui.cardSelected = true }
                            default:
                                break
                            }
                        }
                    ))
                    .position(x: geo.size.width * 0.5, y: geo.size.height - 46)
                }
            }

            HStack(spacing: 8) {
                if controller.settings.hoverEnabled {
                    chip("Hover", symbol: "timer", used: ui.usedHover)
                }
                if controller.settings.actions[.nod] == .leftClick {
                    chip("Nod down", symbol: "arrow.down.circle", used: ui.usedNodDown)
                }
                if controller.settings.nodDoubleClickEnabled {
                    chip("2× Hold+Nod", symbol: "cursorarrow.click.2", used: ui.usedDoubleClick)
                }
                if controller.settings.nodRightClickEnabled {
                    chip("Nod up (Right)", symbol: "arrow.up.circle", used: ui.usedRightClick)
                }
                Spacer()
                if ui.hits >= goal {
                    SuccessBadge(text: "Done (\(goal)/\(goal))")
                } else {
                    Text("\(ui.hits) of \(goal)").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .padding(.top, 12)

            HStack {
                Toggle("Hover action", isOn: $controller.settings.dwell.enabled)
                Spacer()
                Text("Speed").foregroundStyle(.secondary)
                Slider(value: $controller.settings.pointer.sensitivity, in: 0.2...4).frame(width: 150)
            }
            .font(.callout)
            .padding(.top, 10)
        }
        .onAppear { controller.beginNodCalibration() }
        .onDisappear { controller.endNodCalibration() }
        .onChange(of: controller.lastTriggerEvent) { _, event in
            guard let event else { return }
            switch event.action {
            case .doubleClick:
                withAnimation { ui.usedDoubleClick = true }
            case .rightClick:
                withAnimation { ui.usedRightClick = true }
            default:
                break
            }
            if event.trigger == .dwell { withAnimation { ui.usedHover = true } }
            if event.trigger == .nod && event.action == .leftClick { withAnimation { ui.usedNodDown = true } }
        }
    }

    private var folderHint: String {
        let settings = controller.settings
        guard settings.nodDoubleClickEnabled else { return "Click here to select the folder." }
        let time = String(format: "%.1fs", settings.effectiveDoubleClickHoldDuration)
        return "Hold for \(time) total. When 2× appears, nod down to open."
    }

    private var subtitle: String {
        let settings = controller.settings
        var instructions = "Click the moving button 3 times."
        if settings.actions[.nod] == .leftClick {
            instructions += " Nod down to click."
        }
        if settings.hoverEnabled && settings.actions[.dwell] == .leftClick {
            let time = String(format: "%.1fs", settings.dwell.duration)
            instructions += " Resting for \(time) also clicks."
        }
        if settings.nodRightClickEnabled {
            instructions += " Flick your chin up to right-click the folder."
        }
        return instructions
    }

    private func chip(_ title: String, symbol: String, used: Bool) -> some View {
        Label(title, systemImage: used ? "checkmark.circle.fill" : symbol)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule().fill(used ? Color.green.opacity(0.18) : Color.secondary.opacity(0.12)))
            .foregroundStyle(used ? Color.green : Color.secondary)
    }
}

// MARK: - Done

private struct DoneStep: View {
    @EnvironmentObject private var controller: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                title: "You’re ready.",
                subtitle: "HeadPilot lives cleanly in your menu bar. Customize speeds, Smart Assist, and shortcuts anytime in Settings, or replay this tour from the menu."
            )
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(highlights, id: \.title) { card in
                    HStack(spacing: 11) {
                        Image(systemName: card.symbol)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(card.title).font(.system(size: 13.5, weight: .semibold))
                            Text(card.detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(11)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.07)))
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Global Shortcuts & Hold‑Key Chords")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 195), spacing: 10)], alignment: .leading, spacing: 6) {
                    ForEach(HotKey.all, id: \.id) { key in
                        shortcutPill(key.display, key.description)
                    }
                    ForEach(HoldKeyChord.allCases) { chord in
                        shortcutPill(chord.modifierDisplay, chord.title)
                    }
                }
            }
            .padding(.top, 14)

            Spacer()
        }
    }

    private func shortcutPill(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Text(keys)
                .font(.system(size: 11, weight: .medium).monospaced())
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.15)))
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var highlights: [(title: String, detail: String, symbol: String)] {
        var out: [(String, String, String)] = []
        if controller.settings.hoverEnabled {
            out.append((controller.settings.actions[.dwell].displayName + " (Hover)", String(format: "Rest %.1fs on controls & icons", controller.settings.dwell.duration), "timer"))
        }
        if controller.settings.actions[.nod] == .leftClick {
            out.append(("Left click (Nod)", "Nod downward at any target", "cursorarrow.click"))
        }
        if controller.settings.nodDoubleClickEnabled {
            out.append(("2× Double‑click", String(format: "Hold %.1fs on items, then nod down", controller.settings.effectiveDoubleClickHoldDuration), "cursorarrow.click.2"))
        }
        if controller.settings.nodRightClickEnabled {
            out.append(("Right click", "Flick your chin up or press ⌃⌥R", "contextualmenu.and.cursorarrow"))
        }
        out.append(("Scroll Mode (\(HotKey.scrollMode.display))", "Continuous slow or direct head scroll", "arrow.up.and.down.circle"))
        if controller.settings.actions[.tiltRight] == .nextTrack {
            out.append(("Media tracks", "Tilt right = Next · Tilt left = Prev", "forward.fill"))
        }
        if controller.settings.actions[.shake] != .none {
            out.append((controller.settings.actions[.shake].displayName, "Shake head left-right quickly", "pause.circle"))
        }
        return out
    }
}
