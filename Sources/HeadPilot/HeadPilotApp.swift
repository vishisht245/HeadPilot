import AppKit
import Foundation
import SwiftUI
import HeadPilotCore

@MainActor
final class MenuBarManager: NSObject, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let controller = AppController.shared
    private var menuLiveTimer: Timer?

    private var lastRenderedSymbol = ""
    private var lastRenderedTooltip = ""

    private var statusMenuItem: NSMenuItem?
    private var liveAnglesItem: NSMenuItem?

    private var settingsWindow: NSWindow?
    private var tourWindow: NSWindow?
    private var updateWindow: NSWindow?

    func setup() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.title = " HeadPilot"
        }

        statusItem.menu = menu
        menu.delegate = self

        controller.windowOpener = { [weak self] id in
            self?.openWindow(id: id)
        }
        controller.windowCloser = { [weak self] id in
            self?.closeWindow(id: id)
        }
        controller.onStateChange = { [weak self] in
            self?.updateStatusButton()
        }

        rebuildMenu()
        updateStatusButton()
    }

    // MARK: - Status Bar Button

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let symbol = controller.menuBarSymbol
        let title = controller.isDragging ? " Drop ⌃⌥D" : ""
        if button.title != title {
            button.imagePosition = controller.isDragging ? .imageLeading : .imageOnly
            button.title = title
        }
        let tooltip = "HeadPilot — \(controller.statusText)"

        if symbol != lastRenderedSymbol {
            lastRenderedSymbol = symbol
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "HeadPilot")
            img?.isTemplate = true
            button.image = img
        }
        if tooltip != lastRenderedTooltip {
            lastRenderedTooltip = tooltip
            button.toolTip = tooltip
        }
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        controller.refreshDevices(allowPrompt: false)
        rebuildMenu()
        updateDynamicReadout()

        menuLiveTimer?.invalidate()
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDynamicReadout()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        menuLiveTimer = timer
    }

    func menuDidClose(_ menu: NSMenu) {
        menuLiveTimer?.invalidate()
        menuLiveTimer = nil
    }

    // MARK: - Menu Construction

    private func rebuildMenu() {
        menu.removeAllItems()

        // 1. Header & Status
        let titleItem = NSMenuItem(title: "HeadPilot", action: nil, keyEquivalent: "")
        titleItem.attributedTitle = NSAttributedString(
            string: "HeadPilot",
            attributes: [.font: NSFont.boldSystemFont(ofSize: 13)]
        )
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let status = NSMenuItem(title: controller.statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        self.statusMenuItem = status

        if !controller.accessibilityTrusted {
            let grantItem = NSMenuItem(
                title: "Grant Accessibility Permission…",
                action: #selector(grantAccessibility),
                keyEquivalent: ""
            )
            grantItem.target = self
            grantItem.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
            menu.addItem(grantItem)
        }

        if controller.needsAudioHandoff && !controller.motionStreaming {
            let soundItem = NSMenuItem(
                title: "Select Headphones in Sound Settings…",
                action: #selector(openSoundSettings),
                keyEquivalent: ""
            )
            soundItem.target = self
            soundItem.image = NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: nil)
            menu.addItem(soundItem)
        }

        let liveItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        liveItem.attributedTitle = formattedLiveTitle()
        liveItem.isEnabled = false
        menu.addItem(liveItem)
        self.liveAnglesItem = liveItem

        menu.addItem(.separator())

        // 2. Primary Controls (matching global HotKey shortcuts)
        let trackingItem = NSMenuItem(
            title: controller.trackingEnabled ? "Pause Tracking" : "Resume Tracking",
            action: #selector(toggleTracking),
            keyEquivalent: "t"
        )
        trackingItem.keyEquivalentModifierMask = [.control, .option]
        trackingItem.target = self
        menu.addItem(trackingItem)

        let scrollItem = NSMenuItem(
            title: "Scroll Mode",
            action: #selector(toggleScrollMode),
            keyEquivalent: "s"
        )
        scrollItem.keyEquivalentModifierMask = [.control, .option]
        scrollItem.target = self
        scrollItem.state = controller.mode == .scroll ? .on : .off
        scrollItem.isEnabled = controller.trackingEnabled
        scrollItem.toolTip = "Look up/down or left/right to scroll instead of moving the cursor (⌃⌥S)."
        menu.addItem(scrollItem)

        let recenterItem = NSMenuItem(
            title: "Recenter Cursor",
            action: #selector(recenter),
            keyEquivalent: "c"
        )
        recenterItem.keyEquivalentModifierMask = [.control, .option]
        recenterItem.target = self
        menu.addItem(recenterItem)

        let dragItem = NSMenuItem(
            title: controller.isDragging ? "Drop Drag" : "Start Drag",
            action: #selector(toggleDrag),
            keyEquivalent: "d"
        )
        dragItem.keyEquivalentModifierMask = [.control, .option]
        dragItem.target = self
        dragItem.state = controller.isDragging ? .on : .off
        dragItem.isEnabled = controller.trackingEnabled && controller.accessibilityTrusted && controller.mode == .pointer
        menu.addItem(dragItem)

        let rightClickItem = NSMenuItem(
            title: "Right Click",
            action: #selector(triggerRightClick),
            keyEquivalent: "r"
        )
        rightClickItem.keyEquivalentModifierMask = [.control, .option]
        rightClickItem.target = self
        rightClickItem.isEnabled = controller.trackingEnabled && controller.accessibilityTrusted && !controller.isDragging
        menu.addItem(rightClickItem)

        menu.addItem(.separator())

        // 3. Pointer & Scroll Tuning Submenus
        menu.addItem(makeSensitivitySubmenu())
        menu.addItem(makeSmoothingSubmenu())
        menu.addItem(makeScrollOptionsSubmenu())

        menu.addItem(.separator())

        // 4. Quick Gesture & Hold-Key Toggles
        let settings = controller.effective
        let profile = NSMenuItem(title: "Profile · " + controller.activeProfile.rawValue, action: nil, keyEquivalent: "")
        menu.addItem(profile)
        let guide = NSMenuItem(title: "Gesture Guide…", action: #selector(openGuide), keyEquivalent: "")
        guide.target = self
        menu.addItem(guide)
        let hoverAction = settings.actions[.dwell]
        let hoverItem = NSMenuItem(
            title: String(format: "Hover → %@ (%.1fs)", hoverAction.displayName, settings.dwell.duration),
            action: #selector(toggleHoverClick),
            keyEquivalent: ""
        )
        if settings.interaction.readingMode || settings.interaction.restMenu || controller.activeProfile == .focus {
            hoverItem.title = "Hover paused by Smart Controls"
            hoverItem.action = nil
        }
        hoverItem.target = self
        hoverItem.state = settings.dwell.enabled ? .on : .off
        hoverItem.toolTip = settings.dwell.smart
            ? "Rest on a button, link or icon to trigger the hover action."
            : "Rest anywhere to trigger the hover action."
        menu.addItem(hoverItem)

        let nodItem = NSMenuItem(title: "Nod Down to Left Click", action: #selector(toggleNodClick), keyEquivalent: "")
        nodItem.target = self
        nodItem.state = settings.actions[.nod] == .leftClick ? .on : .off
        nodItem.toolTip = "Nod downward to left-click where the pointer was before the nod."
        menu.addItem(nodItem)

        let nodUpRightItem = NSMenuItem(title: "Nod Up to Right Click", action: #selector(toggleNodUpRightClick), keyEquivalent: "")
        nodUpRightItem.target = self
        nodUpRightItem.state = settings.smartAssist.nodUpToRightClick ? .on : .off
        nodUpRightItem.toolTip = "With Nod set to Left click, flick your chin up and back to right-click."
        menu.addItem(nodUpRightItem)

        let holdDoubleItem = NSMenuItem(
            title: String(format: "Hold %.1fs → 2× Double-Click Nod", settings.effectiveDoubleClickHoldDuration),
            action: #selector(toggleHoldStillDoubleClick),
            keyEquivalent: ""
        )
        if settings.interaction.readingMode || settings.interaction.restMenu || controller.activeProfile == .focus || settings.interaction.doubleNod {
            holdDoubleItem.title = "2× badge paused by Smart Controls"
            holdDoubleItem.action = nil
        }
        holdDoubleItem.target = self
        holdDoubleItem.state = settings.smartAssist.holdStillDoubleClick ? .on : .off
        holdDoubleItem.toolTip = "With Nod set to Left click, hold over a file or row until 2× appears, then nod down."
        menu.addItem(holdDoubleItem)

        let tiltItem = NSMenuItem(title: "Tilt to Skip Tracks", action: #selector(toggleTiltMedia), keyEquivalent: "")
        if controller.activeProfile == .browse || controller.activeProfile == .media {
            tiltItem.title = controller.activeProfile == .browse ? "Tilt · Back / Forward" : "Tilt · Previous / Next Track"
            tiltItem.action = nil
        }
        tiltItem.target = self
        tiltItem.state = (settings.actions[.tiltLeft] == .previousTrack && settings.actions[.tiltRight] == .nextTrack) ? .on : .off
        tiltItem.toolTip = "Tilt head toward right shoulder for Next Track, left for Previous Track."
        menu.addItem(tiltItem)

        menu.addItem(makeShakeSubmenu())
        menu.addItem(makeHoldKeysSubmenu())
        menu.addItem(makeSmartAssistSubmenu())

        menu.addItem(.separator())

        // 5. Headphones, Preferences & System
        menu.addItem(makeHeadphonesSubmenu())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let tourItem = NSMenuItem(title: "Guided Tour…", action: #selector(openTourWindow), keyEquivalent: "")
        tourItem.target = self
        menu.addItem(tourItem)

        menu.addItem(makePermissionsSubmenu())

        menu.addItem(.separator())

        // 6. Quit
        let quitItem = NSMenuItem(title: "Quit HeadPilot", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func makeSensitivitySubmenu() -> NSMenuItem {
        let submenu = NSMenu()
        let levels: [(String, Double)] = [
            ("Slow (0.7×)", 0.7),
            ("Normal (1.0×)", 1.0),
            ("Fast (1.4×)", 1.4),
            ("Very Fast (1.8×)", 1.8),
        ]
        var matchedPreset = false
        for (name, val) in levels {
            let item = NSMenuItem(title: name, action: #selector(setSensitivity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = val
            let isMatch = abs(controller.settings.pointer.sensitivity - val) < 0.08
            if isMatch { matchedPreset = true }
            item.state = isMatch ? .on : .off
            submenu.addItem(item)
        }
        if !matchedPreset {
            submenu.addItem(.separator())
            let custom = NSMenuItem(
                title: String(format: "Custom (%.1f×)", controller.settings.pointer.sensitivity),
                action: nil,
                keyEquivalent: ""
            )
            custom.state = .on
            custom.isEnabled = false
            submenu.addItem(custom)
        }
        let parent = NSMenuItem(title: "Cursor Speed", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private func makeSmoothingSubmenu() -> NSMenuItem {
        let submenu = NSMenu()
        let levels: [(String, Double)] = [
            ("Crisp (35%)", 0.35),
            ("Balanced (55%)", 0.55),
            ("Very Smooth (75%)", 0.75),
        ]
        var matchedPreset = false
        for (name, val) in levels {
            let item = NSMenuItem(title: name, action: #selector(setSmoothing(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = val
            let isMatch = abs(controller.settings.pointer.smoothing - val) < 0.05
            if isMatch { matchedPreset = true }
            item.state = isMatch ? .on : .off
            submenu.addItem(item)
        }
        if !matchedPreset {
            submenu.addItem(.separator())
            let custom = NSMenuItem(
                title: String(format: "Custom (%.0f%%)", controller.settings.pointer.smoothing * 100),
                action: nil,
                keyEquivalent: ""
            )
            custom.state = .on
            custom.isEnabled = false
            submenu.addItem(custom)
        }
        let parent = NSMenuItem(title: "Pointer Smoothing", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private func makeScrollOptionsSubmenu() -> NSMenuItem {
        let submenu = NSMenu()

        let typeHeader = NSMenuItem(title: "Scroll Type", action: nil, keyEquivalent: "")
        typeHeader.isEnabled = false
        submenu.addItem(typeHeader)

        let continuousItem = NSMenuItem(
            title: "Continuous Slow",
            action: #selector(setScrollStyle(_:)),
            keyEquivalent: ""
        )
        continuousItem.target = self
        continuousItem.representedObject = ScrollStyle.continuous.rawValue
        continuousItem.state = controller.settings.pointer.scrollStyle == .continuous ? .on : .off
        continuousItem.toolTip = "Hold a slight look-down or look-up angle to cruise smoothly; return upright to stop."
        submenu.addItem(continuousItem)

        let directItem = NSMenuItem(
            title: "Move with Head",
            action: #selector(setScrollStyle(_:)),
            keyEquivalent: ""
        )
        directItem.target = self
        directItem.representedObject = ScrollStyle.direct.rawValue
        directItem.state = controller.settings.pointer.scrollStyle == .direct ? .on : .off
        directItem.toolTip = "Scrolls only while your head moves, stopping immediately when still."
        submenu.addItem(directItem)

        submenu.addItem(.separator())

        let speedHeader = NSMenuItem(title: "Scroll Speed", action: nil, keyEquivalent: "")
        speedHeader.isEnabled = false
        submenu.addItem(speedHeader)

        let speeds: [(String, Double)] = [
            ("Gentle (0.6×)", 0.6),
            ("Normal (1.0×)", 1.0),
            ("Brisk (1.5×)", 1.5),
            ("Fast (2.2×)", 2.2),
        ]
        var matched = false
        for (name, val) in speeds {
            let item = NSMenuItem(title: name, action: #selector(setScrollSpeed(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = val
            let isMatch = abs(controller.settings.pointer.scrollSpeed - val) < 0.1
            if isMatch { matched = true }
            item.state = isMatch ? .on : .off
            submenu.addItem(item)
        }
        if !matched {
            let custom = NSMenuItem(
                title: String(format: "Custom (%.1f×)", controller.settings.pointer.scrollSpeed),
                action: nil,
                keyEquivalent: ""
            )
            custom.state = .on
            custom.isEnabled = false
            submenu.addItem(custom)
        }

        let parent = NSMenuItem(title: "Scroll Behavior", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private func makeShakeSubmenu() -> NSMenuItem {
        let submenu = NSMenu()
        let options: [(String, PointerAction)] = [
            ("Pause / Resume Tracking", .toggleTracking),
            ("Recenter Cursor", .recenter),
            ("Off", .none),
        ]
        for (title, action) in options {
            let item = NSMenuItem(title: title, action: #selector(setShakeAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            item.state = controller.settings.actions[.shake] == action ? .on : .off
            submenu.addItem(item)
        }
        let parent = NSMenuItem(title: "Shake Head", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private func makeHoldKeysSubmenu() -> NSMenuItem {
        let submenu = NSMenu()

        let master = NSMenuItem(title: "Enable Hold-Key Shortcuts", action: #selector(toggleHoldKeysMaster), keyEquivalent: "")
        master.target = self
        master.state = controller.settings.holdKeys.enabled ? .on : .off
        submenu.addItem(master)

        submenu.addItem(.separator())

        for chord in HoldKeyChord.allCases {
            let item = NSMenuItem(
                title: "\(chord.modifierDisplay) · \(chord.title)",
                action: #selector(toggleHoldKeyChord(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = chord.rawValue
            item.state = controller.settings.holdKeys.isEnabled(chord) ? .on : .off
            item.isEnabled = controller.settings.holdKeys.enabled
            item.toolTip = chord.detail
            submenu.addItem(item)
        }

        let parent = NSMenuItem(title: "Hold-Key Shortcuts", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        parent.toolTip = "Hold modifier keys while turning or tilting your head."
        return parent
    }

    private func makeSmartAssistSubmenu() -> NSMenuItem {
        let submenu = NSMenu()

        let nodNegationItem = NSMenuItem(title: "Nod Negation (Stabilize Cursor)", action: #selector(toggleNodNegation), keyEquivalent: "")
        nodNegationItem.target = self
        nodNegationItem.state = controller.settings.smartAssist.nodNegation ? .on : .off
        nodNegationItem.toolTip = "Damps vertical nod jumps and locks post-click rebound so clicks stay on target."
        submenu.addItem(nodNegationItem)

        let precisionItem = NSMenuItem(title: "Precision Aim on Small Targets", action: #selector(togglePrecisionAim), keyEquivalent: "")
        precisionItem.target = self
        precisionItem.state = controller.settings.smartAssist.precisionAim ? .on : .off
        precisionItem.toolTip = "Gently slows small micro-movements and targets under the pointer without slowing big head turns."
        submenu.addItem(precisionItem)

        let typingItem = NSMenuItem(title: "Pause Cursor While Typing", action: #selector(togglePauseWhileTyping), keyEquivalent: "")
        typingItem.target = self
        typingItem.state = controller.settings.smartAssist.pauseWhileTyping ? .on : .off
        typingItem.toolTip = "Temporarily holds pointer drift while your hands are typing on the keyboard."
        submenu.addItem(typingItem)

        let parent = NSMenuItem(title: "Smart Assist", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        parent.toolTip = "Cursor stabilization, precision aim, and typing protection."
        return parent
    }

    private func makeHeadphonesSubmenu() -> NSMenuItem {
        let submenu = NSMenu()

        if controller.pairedHeadphones.isEmpty {
            let noneItem = NSMenuItem(title: "No Paired Headphones Found", action: nil, keyEquivalent: "")
            noneItem.isEnabled = false
            submenu.addItem(noneItem)
        } else {
            for device in controller.pairedHeadphones {
                let stateLabel = device.isConnected ? "Connected" : "Connect"
                let item = NSMenuItem(
                    title: "\(device.name) (\(stateLabel))",
                    action: #selector(toggleDeviceConnection(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = device.id
                item.state = device.isConnected ? .on : .off
                item.image = NSImage(systemSymbolName: device.symbol, accessibilityDescription: nil)
                item.toolTip = device.protocolLabel
                submenu.addItem(item)
            }
        }

        submenu.addItem(.separator())

        let backendHeader = NSMenuItem(title: "Motion Backend", action: nil, keyEquivalent: "")
        backendHeader.isEnabled = false
        submenu.addItem(backendHeader)

        for mode in MotionBackendMode.allCases {
            let item = NSMenuItem(
                title: mode.displayName,
                action: #selector(setBackendMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = controller.settings.backendMode == mode ? .on : .off
            submenu.addItem(item)
        }

        submenu.addItem(.separator())

        let btItem = NSMenuItem(title: "Bluetooth Settings…", action: #selector(openBluetoothSettings), keyEquivalent: "")
        btItem.target = self
        submenu.addItem(btItem)

        let parent = NSMenuItem(title: "Headphones", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private func makePermissionsSubmenu() -> NSMenuItem {
        let submenu = NSMenu()

        let axItem = NSMenuItem(
            title: controller.accessibilityTrusted ? "Accessibility (Allowed)" : "Accessibility (Needed)…",
            action: #selector(grantAccessibility),
            keyEquivalent: ""
        )
        axItem.target = self
        submenu.addItem(axItem)

        let inputItem = NSMenuItem(
            title: "Input Monitoring Settings…",
            action: #selector(openInputMonitoring),
            keyEquivalent: ""
        )
        inputItem.target = self
        submenu.addItem(inputItem)

        let soundItem = NSMenuItem(
            title: "Sound Settings…",
            action: #selector(openSoundSettings),
            keyEquivalent: ""
        )
        soundItem.target = self
        submenu.addItem(soundItem)

        let parent = NSMenuItem(title: "Permissions & Audio", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    // MARK: - Live Menu Updates

    private func formattedLiveTitle() -> NSAttributedString {
        let l = controller.live
        let text: String
        if !controller.motionStreaming || !l.hasData {
            text = "Orientation: Waiting for motion"
        } else {
            text = String(format: "Yaw %+.0f°   Pitch %+.0f°   Roll %+.0f°", l.yaw, l.pitch, l.relativeRoll)
        }
        return NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
    }

    private func updateDynamicReadout() {
        statusMenuItem?.title = controller.statusText
        liveAnglesItem?.attributedTitle = formattedLiveTitle()
    }

    // MARK: - Actions

    @objc private func toggleTracking() { controller.toggleTracking() }
    @objc private func toggleScrollMode() {
        controller.setMode(controller.mode == .pointer ? .scroll : .pointer)
    }
    @objc private func recenter() { controller.recenterNow() }
    @objc private func openGuide() { controller.openGuide() }
    @objc private func toggleDrag() { controller.toggleDragNow() }

    @objc private func triggerRightClick() {
        guard controller.trackingEnabled, controller.accessibilityTrusted else { return }
        controller.rightClickNow()
    }

    @objc private func setSensitivity(_ item: NSMenuItem) {
        if let val = item.representedObject as? Double {
            controller.settings.pointer.sensitivity = val
        }
    }

    @objc private func setSmoothing(_ item: NSMenuItem) {
        if let val = item.representedObject as? Double {
            controller.settings.pointer.smoothing = val
        }
    }

    @objc private func setScrollStyle(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String,
              let style = ScrollStyle(rawValue: raw) else { return }
        controller.settings.pointer.scrollStyle = style
    }

    @objc private func setScrollSpeed(_ item: NSMenuItem) {
        if let val = item.representedObject as? Double {
            controller.settings.pointer.scrollSpeed = val
        }
    }

    @objc private func toggleHoverClick() {
        controller.settings.dwell.enabled.toggle()
    }

    @objc private func toggleNodClick() {
        controller.settings.actions[.nod] = controller.settings.actions[.nod] == .leftClick ? .none : .leftClick
    }

    @objc private func toggleTiltMedia() {
        if controller.settings.actions[.tiltLeft] == .previousTrack
            && controller.settings.actions[.tiltRight] == .nextTrack
        {
            controller.settings.actions[.tiltLeft] = .none
            controller.settings.actions[.tiltRight] = .none
        } else {
            controller.settings.actions[.tiltLeft] = .previousTrack
            controller.settings.actions[.tiltRight] = .nextTrack
        }
    }

    @objc private func setShakeAction(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String,
              let action = PointerAction(rawValue: raw) else { return }
        controller.settings.actions[.shake] = action
    }

    @objc private func toggleHoldKeysMaster() {
        controller.settings.holdKeys.enabled.toggle()
    }

    @objc private func toggleHoldKeyChord(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String,
              let chord = HoldKeyChord(rawValue: raw) else { return }
        let next = !controller.settings.holdKeys.isEnabled(chord)
        controller.settings.holdKeys.setEnabled(chord, next)
    }

    @objc private func toggleNodNegation() { controller.settings.smartAssist.nodNegation.toggle() }
    @objc private func toggleNodUpRightClick() { controller.settings.smartAssist.nodUpToRightClick.toggle() }
    @objc private func toggleHoldStillDoubleClick() { controller.settings.smartAssist.holdStillDoubleClick.toggle() }
    @objc private func togglePrecisionAim() { controller.settings.smartAssist.precisionAim.toggle() }
    @objc private func togglePauseWhileTyping() { controller.settings.smartAssist.pauseWhileTyping.toggle() }

    @objc private func toggleDeviceConnection(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String,
              let device = controller.pairedHeadphones.first(where: { $0.id == id }) else { return }
        if device.isConnected {
            controller.disconnect(device)
        } else {
            controller.connect(device)
        }
    }

    @objc private func setBackendMode(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String,
              let mode = MotionBackendMode(rawValue: raw) else { return }
        controller.settings.backendMode = mode
    }

    @objc private func grantAccessibility() { controller.requestAccessibility() }
    @objc private func openInputMonitoring() { AppController.openInputMonitoringSettings() }
    @objc private func openSoundSettings() { AppController.openSoundSettings() }
    @objc private func openBluetoothSettings() { BluetoothService.openSystemBluetoothSettings() }
    @objc private func openSettingsWindow() { openWindow(id: WindowID.main) }
    @objc private func openTourWindow() { openWindow(id: WindowID.tour) }

    @objc private func quit() {
        controller.shutdown()
        NSApp.terminate(nil)
    }

    // MARK: - Window Hosting

    private func openWindow(id: String) {
        switch id {
        case WindowID.main:
            if let w = settingsWindow {
                presentWindow(w)
                return
            }
            let view = MainWindowView()
                .environmentObject(controller)
                .environmentObject(controller.pairing)
                .environmentObject(controller.updates)
                .frame(minWidth: 760, minHeight: 540)
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "HeadPilot Settings"
            w.setContentSize(NSSize(width: 860, height: 620))
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.center()
            w.delegate = self
            settingsWindow = w
            presentWindow(w)

        case WindowID.tour:
            if let w = tourWindow {
                presentWindow(w)
                return
            }
            let view = TourView()
                .environmentObject(controller)
                .environmentObject(controller.pairing)
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Welcome to HeadPilot"
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.center()
            w.delegate = self
            tourWindow = w
            presentWindow(w)

        case WindowID.update:
            if let w = updateWindow {
                presentWindow(w)
                return
            }
            let view = UpdateView()
                .environmentObject(controller)
                .environmentObject(controller.updates)
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = UpdateView.windowTitle
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            w.delegate = self
            updateWindow = w
            presentWindow(w)

        default:
            break
        }
    }

    private func presentWindow(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closeWindow(id: String) {
        switch id {
        case WindowID.tour: tourWindow?.close()
        case WindowID.main: settingsWindow?.close()
        case WindowID.update: updateWindow?.close()
        default: break
        }
    }

    func windowWillClose(_ notification: Notification) {
        controller.windowVisibilityChanged()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let menuManager = MenuBarManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination("HeadPilot head tracking")
        NSApp.setActivationPolicy(.accessory)
        menuManager.setup()
        AppController.shared.start()
        if DebugSnapshot.directory != nil {
            AppController.shared.showTour()
        }
        DebugSnapshot.runIfRequested()
        DebugProbe.runIfRequested()
        Diagnostics.log.notice("HeadPilot menu bar app launched.")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppController.shared.shutdown()
    }
}

@main
struct HeadPilotMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
