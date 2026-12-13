import XCTest
@testable import HeadPilotCore

final class GestureTests: XCTestCase {
    private let all = Set(HeadGesture.allCases)
    private let hz = 25.0

    /// Feeds angle tracks (degrees) at 25 Hz; returns every gesture fired.
    private func feed(
        _ d: inout GestureDetector,
        pitch: [Double],
        yaw: [Double]? = nil,
        roll: [Double]? = nil,
        start: Double = 0,
        enabled: Set<HeadGesture>? = nil
    ) -> [GestureEvent] {
        var out: [GestureEvent] = []
        for i in pitch.indices {
            let s = MotionSample(
                timestamp: start + Double(i) / hz,
                yaw: AngleMath.radians(yaw?[i] ?? 0),
                pitch: AngleMath.radians(pitch[i]),
                roll: AngleMath.radians(roll?[i] ?? 0)
            )
            if let e = d.process(s, enabled: enabled ?? all) { out.append(e) }
        }
        return out
    }

    /// Flat, then a smooth dip of `depth` degrees lasting `duration` seconds, then flat.
    private func dip(_ depth: Double, over duration: Double, lead: Int = 5, tail: Int = 8) -> [Double] {
        let n = max(2, Int(duration * hz))
        let curve = (0...n).map { i in depth * sin(.pi * Double(i) / Double(n)) }
        return Array(repeating: 0, count: lead) + curve + Array(repeating: 0, count: tail)
    }

    func testNaturalNodDetected() {
        var d = GestureDetector()
        let events = feed(&d, pitch: dip(-12, over: 0.4))
        XCTAssertEqual(events.map(\.gesture), [.nod])
        XCTAssertEqual(events.first?.magnitude ?? 0, 12, accuracy: 1)
        // Starts at (or just before) the beginning of the dip, for cursor restore.
        XCTAssertLessThanOrEqual(events.first?.startTime ?? 99, 5 / hz + 0.01)
    }

    func testGentleNodDetected() {
        var d = GestureDetector()
        XCTAssertEqual(feed(&d, pitch: dip(-7, over: 0.5)).map(\.gesture), [.nod])
    }

    func testNodAfterSlowAimRestoresTheNewTarget() throws {
        for direction in [-1.0, 1.0] {
            var d = GestureDetector()
            d.settings.nodAmplitude = 15
            d.distinctNodDirections = true
            let pitch = [0.0, 0, 0, 0, 0, 0, 0, 0, 0, 0.1, -0.1, 0, 0]
                + [6.0, 14, 20, 13, 5, 0, 0].map { $0 * direction }
            let yaw = pitch.indices.map { Double(min(8, $0)) * 0.6 }
            var cursor = CursorHistory()
            for i in pitch.indices {
                cursor.append(Vec2(100 + Double(min(i, 8)) * 12, 200 + (i > 12 ? pitch[i] : 0)), at: Double(i) / hz)
            }
            let events = feed(&d, pitch: pitch, yaw: yaw)
            let event = try XCTUnwrap(events.first)
            XCTAssertEqual(events.count, 1)
            XCTAssertEqual(event.isUpward, direction > 0)
            XCTAssertEqual(event.startTime, 12 / hz, accuracy: 1e-6)
            let target = Vec2(196, 200)
            for stabilize in [false, true] {
                XCTAssertEqual(cursor.gesturePosition(for: event.gesture, startingAt: event.startTime, stabilize: stabilize), target)
            }
        }
    }

    func testNodKeepsTheFinalFineAdjustmentAtLowSampleRates() {
        var history = CursorHistory()
        history.append(Vec2(182, 200), at: 0.45)
        history.append(Vec2(190, 200), at: 0.50)
        history.append(Vec2(196, 200), at: 0.55)
        history.append(Vec2(196, 200), at: 0.60)
        history.append(Vec2(196, 220), at: 0.65)
        for stabilize in [false, true] {
            XCTAssertEqual(history.gesturePosition(for: .nod, startingAt: 0.60, stabilize: stabilize), Vec2(196, 200))
        }
    }

    func testUpwardNodDetected() {
        var d = GestureDetector()
        XCTAssertEqual(feed(&d, pitch: dip(10, over: 0.4)).map(\.gesture), [.nod])
    }

    func testTinyJitterIsNotANod() {
        var d = GestureDetector()
        XCTAssertTrue(feed(&d, pitch: dip(-3, over: 0.3)).isEmpty)
    }

    func testSlowLookDownAndBackIsNotANod() {
        var d = GestureDetector()
        XCTAssertTrue(feed(&d, pitch: dip(-15, over: 2.0)).isEmpty)
    }

    func testLookingDownAndStayingIsNotANod() {
        var d = GestureDetector()
        let pitch = Array(repeating: 0.0, count: 5) + (0...10).map { -1.5 * Double($0) } + Array(repeating: -15.0, count: 30)
        XCTAssertTrue(feed(&d, pitch: pitch).isEmpty)
    }

    func testDiagonalMoveIsNotANod() {
        var d = GestureDetector()
        let pitch = dip(-10, over: 0.4)
        let yaw = pitch.indices.map { Double($0) * 1.5 }   // sweeping sideways ~37°/s
        XCTAssertTrue(feed(&d, pitch: pitch, yaw: yaw, enabled: [.nod]).isEmpty)
    }

    func testNodWithReboundFiresOnce() {
        var d = GestureDetector()
        // Real nods often overshoot upward on the way back before settling.
        let nod = dip(-12, over: 0.4, tail: 0) + dip(6, over: 0.3, lead: 0)
        XCTAssertEqual(feed(&d, pitch: nod).count, 1)
    }

    func testNodBurstWithoutSettlingFiresOnce() {
        var d = GestureDetector()
        // Nodding repeatedly without ever holding still = one click, not three.
        let burst = dip(-10, over: 0.4, tail: 0) + dip(-10, over: 0.4, lead: 0, tail: 0) + dip(-10, over: 0.4, lead: 0)
        XCTAssertEqual(feed(&d, pitch: burst).count, 1)
    }

    func testSeparateNodsEachFire() {
        var d = GestureDetector()
        let two = dip(-10, over: 0.4, tail: 15) + dip(-10, over: 0.4, lead: 0)
        XCTAssertEqual(feed(&d, pitch: two).map(\.gesture), [.nod, .nod])
    }

    func testNodDuringCooldownDoesNotReplayWhenTimerExpires() {
        var d = GestureDetector()
        d.settings.nodAmplitude = 15
        let pitch = [0.0, 0, 0, -6, -14, -20, -13, -5, 0, 0, 0, 0, 0, 0,
                     -7, -16, -21, -13, -5, 0, 0, 0, 0, 0]
        let events = feed(&d, pitch: pitch)
        XCTAssertEqual(events.map(\.gesture), [.nod])
        let fresh = feed(&d, pitch: dip(-20, over: 0.32), start: Double(pitch.count) / hz)
        XCTAssertEqual(fresh.map(\.gesture), [.nod])
    }

    func testChinHoldJustAfterClickStillBlocksRestAndRelease() {
        var d = GestureDetector()
        d.settings.nodAmplitude = 15
        d.distinctNodDirections = true
        let pitch = [0.0, 0, 0, -6, -14, -20, -13, -5, 0, 0, -6, -14, -20]
            + Array(repeating: -20.0, count: 30)
        XCTAssertEqual(feed(&d, pitch: pitch).map(\.gesture), [.nod])
        XCTAssertTrue(d.chinHeld)
        XCTAssertTrue(d.suppressesRest)
        let lift = [-14.0, -6, 0, 2] + Array(repeating: 0.0, count: 10)
        XCTAssertTrue(feed(&d, pitch: lift, start: Double(pitch.count) / hz).isEmpty)
        XCTAssertFalse(d.chinHeld)
    }

    func testTiltStartedDuringNodCooldownRequiresAFreshLean() {
        var d = GestureDetector()
        d.settings.nodAmplitude = 15
        let nod = [0.0, 0, 0, -6, -14, -20, -13, -5, 0, 0, 0, 0, 0, 0, 0]
        XCTAssertEqual(feed(&d, pitch: nod).map(\.gesture), [.nod])
        let early = Array(repeating: 30.0, count: 18)
        XCTAssertTrue(tiltRun(&d, rolls: early, start: Double(nod.count) / hz).isEmpty)
        let fresh = Array(repeating: 0.0, count: 8) + early
        let events = tiltRun(&d, rolls: fresh, start: Double(nod.count + early.count) / hz)
        XCTAssertEqual(events.map(\.gesture), [.tiltRight])
    }

    func testStrongUpFlickReturnDoesNotLockOutHover() {
        var d = GestureDetector()
        d.settings.nodAmplitude = 15
        d.distinctNodDirections = true
        let pitch = [0.0, 0, 0, 9, 20, 30, 24, 16, 10, 7, 3, 0] + Array(repeating: 0, count: 25)
        XCTAssertEqual(feed(&d, pitch: pitch).map(\.isUpward), [true])
        XCTAssertFalse(d.suppressesRest)
        XCTAssertFalse(d.chinHeld)
    }

    func testLiftThroughCenterIntoChinHoldCannotRightClick() {
        var d = GestureDetector()
        d.settings.nodAmplitude = 15
        d.distinctNodDirections = true
        let dip = [0.0, 0, 0, 5, 17, 29, 35, 32, 24, 15, 8, 1, -8, -20, -35, -48, -55]
            + Array(repeating: -55.0, count: 20)
        XCTAssertTrue(feed(&d, pitch: dip).isEmpty)
        XCTAssertTrue(d.chinHeld)
        let lift = [-45.0, -32, -20, -8, 0] + Array(repeating: 0, count: 15)
        XCTAssertTrue(feed(&d, pitch: lift, start: Double(dip.count) / hz).isEmpty)
        XCTAssertFalse(d.chinHeld)
    }

    func testDeepUpFlickCanFinishSettlingAfterReturningInTime() {
        var d = GestureDetector()
        d.settings.nodAmplitude = 15
        d.distinctNodDirections = true
        let lift = [0.0, 0, 0, 3, 9, 16, 24, 31, 38, 44, 49, 52, 54, 52, 49, 44, 38, 31, 23, 15, 8, 0, -6, -9, -7, -4, -1]
        let events = feed(&d, pitch: lift + Array(repeating: 0.0, count: 24))
        XCTAssertEqual(events.map(\.isUpward), [true])
        XCTAssertFalse(d.chinHeld)
        XCTAssertFalse(d.suppressesRest)
    }

    func testUpFlickSettlingAllowanceCannotTurnAStationaryDipIntoAClick() {
        var d = GestureDetector()
        d.settings.nodAmplitude = 15
        d.distinctNodDirections = true
        let lift = [0.0, 0, 0, 10, 20, 35, 48, 54, 45, 30, 15, 0, -7, -9]
        XCTAssertTrue(feed(&d, pitch: lift + Array(repeating: -9.0, count: 30)).isEmpty)
        XCTAssertTrue(d.chinHeld)
    }

    func testTurningThroughTiltAngleCannotSkipATrack() {
        for enabled in [all, [.tiltLeft, .tiltRight]] {
            var d = GestureDetector()
            let yaw = (0...14).map { Double($0) * 4 }
            let roll = [0.0, 10, 24, 28, 34, 35, 36, 36, 35, 34, 33, 30, 26, 15, 0]
            let events = feed(&d, pitch: Array(repeating: 0, count: yaw.count), yaw: yaw, roll: roll, enabled: enabled)
            XCTAssertTrue(events.isEmpty)
        }
    }

    func testLongShakeFiresOnce() {
        var d = GestureDetector()
        // Two full seconds of shaking must toggle once, not off-on-off-on.
        let n = Int(2.0 * hz)
        let yaw = (0...n).map { 14 * sin(2 * .pi * Double($0) / (0.45 * hz)) } + Array(repeating: 0.0, count: 10)
        let events = feed(&d, pitch: Array(repeating: 0, count: yaw.count), yaw: yaw)
        XCTAssertEqual(events.map(\.gesture), [.shake])
    }

    func testDisabledGesturesDoNotFire() {
        var d = GestureDetector()
        XCTAssertTrue(feed(&d, pitch: dip(-12, over: 0.4), enabled: [.shake]).isEmpty)
    }

    func testReleasingHoldKeyDoesNotReplayACompletedVolumeGestureAsANod() {
        var d = GestureDetector()
        let movement = dip(-12, over: 0.4, tail: 0)
        XCTAssertTrue(feed(&d, pitch: movement, enabled: []).isEmpty)
        let release = Double(movement.count) / hz
        XCTAssertTrue(feed(&d, pitch: [0, 0, 0], start: release).isEmpty)
        let next = feed(&d, pitch: dip(-12, over: 0.4), start: release + 3 / hz)
        XCTAssertEqual(next.map(\.gesture), [.nod])
    }

    func testShakeDetected() {
        var d = GestureDetector()
        let n = Int(1.1 * hz)
        let yaw = Array(repeating: 0.0, count: 4) + (0...n).map { 15 * sin(2 * .pi * Double($0) / (0.5 * hz)) } + Array(repeating: 0.0, count: 4)
        let events = feed(&d, pitch: Array(repeating: 0, count: yaw.count), yaw: yaw)
        XCTAssertEqual(events.map(\.gesture), [.shake])
    }

    func testGlancingLeftThenRightThenBackIsNotAShake() {
        var d = GestureDetector()
        // Look at a window on the left, one on the right, then back to center: 3 swings.
        var yaw: [Double] = Array(repeating: 0, count: 4)
        for i in 0...6 { yaw.append(-18.0 * Double(i) / 6.0) }
        for i in 0...10 { yaw.append(-18.0 + 36.0 * Double(i) / 10.0) }
        for i in 0...6 { yaw.append(18.0 - 18.0 * Double(i) / 6.0) }
        yaw += Array(repeating: 0.0, count: 6)
        XCTAssertTrue(feed(&d, pitch: Array(repeating: 0, count: yaw.count), yaw: yaw).isEmpty)
    }

    func testSingleLookAsideAndBackIsNotAShake() {
        var d = GestureDetector()
        let yaw = dip(-25, over: 0.6)
        XCTAssertTrue(feed(&d, pitch: Array(repeating: 0, count: yaw.count), yaw: yaw).isEmpty)
    }

    func testYawWrapAroundIsContinuous() {
        var d = GestureDetector()
        // Hovering around ±180° must not look like a 360° swing.
        let yaw = (0..<30).map { i in i % 2 == 0 ? 179.0 : -179.0 }
        XCTAssertTrue(feed(&d, pitch: Array(repeating: 0, count: yaw.count), yaw: yaw).isEmpty)
    }

    // MARK: Tilt

    private func tiltRun(_ d: inout GestureDetector, rolls: [Double], start: Double = 0) -> [GestureEvent] {
        feed(&d, pitch: Array(repeating: 0, count: rolls.count), roll: rolls, start: start)
    }

    func testTiltFiresOnceAfterHold() {
        var s = GestureSettings()
        s.tiltAngle = 20
        s.tiltHold = 0.3
        var d = GestureDetector(settings: s)
        var events = tiltRun(&d, rolls: Array(repeating: 0, count: 5) + Array(repeating: 30, count: 30))
        XCTAssertEqual(events.map(\.gesture), [.tiltRight])
        events += tiltRun(&d, rolls: Array(repeating: 0, count: 5) + Array(repeating: -30, count: 15), start: 35 / hz)
        XCTAssertEqual(events.map(\.gesture), [.tiltRight, .tiltLeft])
    }

    func testSwapTiltDirection() {
        var s = GestureSettings()
        s.swapTiltDirection = true
        var d = GestureDetector(settings: s)
        XCTAssertEqual(tiltRun(&d, rolls: [0] + Array(repeating: 30, count: 20)).map(\.gesture), [.tiltLeft])
    }

    func testBriefTiltDoesNotFire() {
        var d = GestureDetector()
        XCTAssertTrue(tiltRun(&d, rolls: [0, 0, 30, 30, 0, 0]).isEmpty)
    }

    func testLongTiltCannotSkipBackOnReturn() {
        var d = GestureDetector()
        let track = Array(repeating: 0.0, count: 10) + Array(repeating: 28.0, count: 140)
            + Array(repeating: 0.0, count: 30)
        XCTAssertEqual(tiltRun(&d, rolls: track).map(\.gesture), [.tiltRight])
    }

    func testStaleNeutralRecovers() {
        var d = GestureDetector()
        // Neutral captured at a weird angle (e.g. while putting on the headphones)…
        _ = tiltRun(&d, rolls: [50])
        // …then the user sits upright for a while.
        _ = tiltRun(&d, rolls: Array(repeating: 0, count: 150), start: 1 / hz)
        XCTAssertEqual(d.relativeRoll(0), 0, accuracy: 1)
        // A real tilt from the new neutral still fires.
        let events = tiltRun(&d, rolls: Array(repeating: 30, count: 20), start: 151 / hz)
        XCTAssertEqual(events.map(\.gesture), [.tiltRight])
    }
}

final class DwellTests: XCTestCase {
    private func settings() -> DwellSettings {
        var s = DwellSettings()
        s.enabled = true
        s.duration = 1.0
        s.radius = 10
        return s
    }

    func testFiresOnceAfterMovingThenResting() {
        var d = DwellDetector(settings: settings())
        _ = d.update(position: Vec2(0, 0), time: 0)
        _ = d.update(position: Vec2(50, 0), time: 0.1)   // movement arms it
        var fires = 0
        var t = 0.1
        while t < 4 {
            t += 1.0 / 60
            if d.update(position: Vec2(52, 1), time: t).fired { fires += 1 }
        }
        XCTAssertEqual(fires, 1)
    }

    func testDoesNotFireWithoutMovement() {
        var d = DwellDetector(settings: settings())
        var t = 0.0
        while t < 3 {
            XCTAssertFalse(d.update(position: Vec2(5, 5), time: t).fired)
            t += 0.05
        }
    }

    func testContinuousMovementNeverFires() {
        var d = DwellDetector(settings: settings())
        var t = 0.0
        var x = 0.0
        while t < 3 {
            XCTAssertFalse(d.update(position: Vec2(x, 0), time: t).fired)
            t += 0.05
            x += 15
        }
    }

    func testAnchorIDChangesOnlyWhenPointerSettlesSomewhereNew() {
        var d = DwellDetector(settings: settings())
        _ = d.update(position: .zero, time: 0)
        _ = d.update(position: Vec2(50, 0), time: 0.1)
        let first = d.anchorID
        _ = d.update(position: Vec2(52, 2), time: 0.2)
        XCTAssertEqual(d.anchorID, first)
        _ = d.update(position: Vec2(120, 0), time: 0.3)
        XCTAssertNotEqual(d.anchorID, first)
        XCTAssertEqual(d.anchorPosition, Vec2(120, 0))
    }

    func testProgressRevealsAndResetDisarms() {
        var d = DwellDetector(settings: settings())
        _ = d.update(position: .zero, time: 0)
        _ = d.update(position: Vec2(40, 0), time: 0)
        XCTAssertNil(d.update(position: Vec2(40, 0), time: 0.1).progress)
        XCTAssertEqual(d.update(position: Vec2(40, 0), time: 0.5).progress ?? 0, 0.5, accuracy: 1e-9)
        d.reset()
        XCTAssertFalse(d.update(position: Vec2(40, 0), time: 2).fired)
    }
}

final class SettingsTests: XCTestCase {
    func testRoundTrip() throws {
        var s = AppSettings()
        s.pointer.sensitivity = 2.5
        s.actions[.nod] = .doubleClick
        s.dwell.enabled = true
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data), s)
    }

    func testMissingAndUnknownKeysFallBackToDefaults() throws {
        let json = #"{"pointer":{"sensitivity":3},"actions":{"nod":"rightClick","bogus":"leftClick","shake":"notAnAction"},"futureKey":1}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.pointer.sensitivity, 3)
        XCTAssertEqual(s.pointer.deadzone, PointerSettings().deadzone)
        XCTAssertEqual(s.actions[.nod], .rightClick)
        XCTAssertEqual(s.actions[.shake], ActionMap.defaults[.shake])
        XCTAssertEqual(s.gestures, GestureSettings())
    }

    func testV1SettingsMigrateToSmartHoverClick() throws {
        let v1 = #"{"dwell":{"enabled":false,"duration":1.0},"gestures":{"nodAmplitude":9},"pointer":{"sensitivity":2}}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(v1.utf8)).migrated()
        XCTAssertTrue(s.dwell.enabled)
        XCTAssertTrue(s.dwell.smart)
        XCTAssertEqual(s.gestures.nodAmplitude, GestureSettings().nodAmplitude)
        XCTAssertEqual(s.pointer.sensitivity, 2)          // unrelated choices survive
        XCTAssertEqual(s.version, AppSettings.currentVersion)
    }

    func testV2SettingsGetDeliberateShake() throws {
        let v2 = #"{"version":2,"gestures":{"shakeAmplitude":8,"shakeWindow":1.1},"dwell":{"enabled":false}}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(v2.utf8)).migrated()
        XCTAssertEqual(s.gestures.shakeAmplitude, GestureSettings().shakeAmplitude)
        XCTAssertFalse(s.dwell.enabled)   // a v2 user's own hover-click choice is kept
    }

    func testCurrentSettingsAreNotReMigrated() throws {
        var s = AppSettings()
        s.dwell.enabled = false
        let data = try JSONEncoder().encode(s)
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: data).migrated().dwell.enabled)
    }

    func testActionMapQueries() {
        var m = ActionMap()
        XCTAssertTrue(m.headGestureCanToggleTracking)  // shake by default
        XCTAssertFalse(m.stemCanToggleTracking)
        m[.shake] = .none
        m[.nod] = .none
        XCTAssertFalse(m.headGestureCanToggleTracking)
        XCTAssertFalse(m.enabledHeadGestures.contains(.nod))
        m[.stemTriple] = .toggleTracking
        XCTAssertTrue(m.stemCanToggleTracking)
    }
}
