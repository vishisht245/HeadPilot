import XCTest
@testable import HeadPilotCore

final class HoldKeyTests: XCTestCase {
    private func rate(yaw: Double = 0, pitch: Double = 0, roll: Double = 0) -> AngularRates {
        AngularRates(timestamp: 0, yaw: yaw, pitch: pitch, roll: roll)
    }

    func testCmdShiftTurnRightAndLeftSkipsTracks() {
        var detector = HoldKeyDetector()
        let s = HoldKeySettings()
        var t = 0.0
        var fired: [PointerAction] = []

        // Turn right (-yaw): 40 deg/s for 0.5s = -20 deg.
        for _ in 0..<25 {
            t += 0.02
            let out = detector.update(modifiers: [.command, .shift], rates: rate(yaw: -40), dt: 0.02, now: t, settings: s)
            if let a = out.action { fired.append(a) }
        }
        XCTAssertEqual(fired, [.nextTrack])

        // Cooldown passes + turn left (+yaw) -> previousTrack.
        t += 0.5
        fired.removeAll()
        for _ in 0..<25 {
            t += 0.02
            let out = detector.update(modifiers: [.command, .shift], rates: rate(yaw: 40), dt: 0.02, now: t, settings: s)
            if let a = out.action { fired.append(a) }
        }
        XCTAssertEqual(fired, [.previousTrack])
    }

    func testExactChordMatchingPreventsOverlap() {
        var detector = HoldKeyDetector()
        let s = HoldKeySettings()

        // Ctrl+Option is reserved for HeadPilot global hotkeys (⌃⌥T/S/C/D): must NOT trigger Option Volume or Ctrl Spaces.
        let hotKeyOut = detector.update(modifiers: [.control, .option], rates: rate(yaw: -100, pitch: 100), dt: 0.2, now: 1.0, settings: s)
        XCTAssertNil(hotKeyOut.activeChord)
        XCTAssertNil(hotKeyOut.action)
        XCTAssertFalse(hotKeyOut.suppressesPointer)

        // Cmd+Option triggers Zoom, NOT Option Volume.
        let zoomOut = detector.update(modifiers: [.command, .option], rates: rate(pitch: 60), dt: 0.2, now: 2.0, settings: s)
        XCTAssertEqual(zoomOut.activeChord, .zoom)
        XCTAssertEqual(zoomOut.action, .zoomIn)
    }

    func testSmallJitterDuringCmdShiftDoesNotFreezeOrTrigger() {
        var detector = HoldKeyDetector()
        let s = HoldKeySettings()
        // Beneath rateDeadzone (10 deg/s) or tiny quick 1.5° glance while pressing ⌘⇧4
        let out = detector.update(modifiers: [.command, .shift], rates: rate(yaw: -25), dt: 0.05, now: 1.0, settings: s)
        XCTAssertNil(out.action)
        XCTAssertFalse(out.suppressesPointer)
    }

    func testV3ToV4MigrationResetsDoubleInvertedTiltAndStemHijack() throws {
        let v3 = #"{"version":3,"gestures":{"swapTiltDirection":true},"stemControlsEnabled":true,"pointer":{"sensitivity":1.4}}"#
        let migrated = try JSONDecoder().decode(AppSettings.self, from: Data(v3.utf8)).migrated()
        XCTAssertEqual(migrated.version, AppSettings.currentVersion)
        XCTAssertFalse(migrated.gestures.swapTiltDirection)
        XCTAssertFalse(migrated.stemControlsEnabled)
        XCTAssertEqual(migrated.pointer.sensitivity, 1.4)
    }

    func testSettingsSanitizedClampsExtremeAndNonFiniteValues() {
        var raw = AppSettings()
        raw.pointer.sensitivity = -5
        raw.pointer.scrollSpeed = .nan
        raw.pointer.smoothing = 2.5
        raw.dwell.duration = 0
        raw.gestures.nodAmplitude = 999

        let safe = raw.sanitized()
        XCTAssertEqual(safe.pointer.sensitivity, 0.1)
        XCTAssertEqual(safe.pointer.scrollSpeed, PointerSettings().scrollSpeed)
        XCTAssertEqual(safe.pointer.smoothing, 0.97)
        XCTAssertEqual(safe.dwell.duration, 0.1)
        XCTAssertEqual(safe.gestures.nodAmplitude, 45.0)
    }
}
