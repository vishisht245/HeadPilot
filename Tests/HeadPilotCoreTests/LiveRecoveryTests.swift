import XCTest
@testable import HeadPilotCore

final class LiveRecoveryTests: XCTestCase {
    private let enabled = Set(HeadGesture.allCases)
    private func feed(_ values: [Double], detector: inout GestureDetector, start: Double = 0) -> [GestureEvent] {
        values.enumerated().compactMap { i, angle in
            detector.process(MotionSample(timestamp: start + Double(i) / 25, yaw: 0,
                                          pitch: AngleMath.radians(angle), roll: 0), enabled: enabled)
        }
    }

    func testLargeRoundedNodDoesNotTurnIntoHoldOnTheWayUp() {
        var d = GestureDetector()
        let curve = (0...16).map { -24 * sin(.pi * Double($0) / 16) }
        let trace = Array(repeating: 0.0, count: 15) + curve + Array(repeating: 0.0, count: 30)
        XCTAssertEqual(feed(trace, detector: &d).map(\.gesture), [.nod])
        XCTAssertFalse(d.chinHeld)
    }

    func testSidewaysGesturesTolerateSecondaryPitchWithoutClicking() {
        for expected in [HeadGesture.tiltLeft, .tiltRight, .shake] {
            var d = GestureDetector()
            var events = [HeadGesture]()
            for i in 0..<85 {
                let t = Double(i) / 25
                let excursion = max(0, min(1, (t - 0.3) * 4, (1.8 - t) * 4))
                let roll = expected == .shake ? 0 : (expected == .tiltLeft ? -31.0 : 31) * excursion
                let yaw = expected == .shake ? sin((t - 0.3) * .pi * 4) * 19 * excursion : 0
                let pose = MotionSample(timestamp: t, yaw: AngleMath.radians(yaw),
                                        pitch: AngleMath.radians(-10 * excursion), roll: AngleMath.radians(roll))
                if let event = d.process(pose, enabled: enabled) { events.append(event.gesture) }
            }
            XCTAssertEqual(events, [expected])
            XCTAssertFalse(d.chinHeld)
        }
    }

    func testWideShakeRetainsSwingCountAcrossBriefRollPeaks() {
        // Axis spans like the live check, generated at the observed 25 Hz.
        for amplitude in [15.0, 22, 31] {
            var d = GestureDetector()
            var events = [HeadGesture]()
            for i in 0...85 {
                let t = Double(i) / 25
                let wave = (0.2...1.4).contains(t) ? sin((t - 0.2) * .pi * 2 / 0.6) : 0
                let pose = MotionSample(timestamp: t, yaw: AngleMath.radians(41 * wave),
                                        pitch: AngleMath.radians(22 * wave), roll: AngleMath.radians(amplitude * wave))
                if let event = d.process(pose, enabled: enabled) { events.append(event.gesture) }
            }
            XCTAssertEqual(events, [.shake])
        }
    }

    func testTiltConsumesUnfinishedShakeAndPreventsReplay() {
        var d = GestureDetector()
        var events = [HeadGesture]()
        let yaw = [0.0, 0, 0, 16, 0, -16, 0] + Array(repeating: 0, count: 12) + [-16, 0, 16]
        for (i, value) in yaw.enumerated() {
            let pose = MotionSample(timestamp: Double(i) / 25, yaw: AngleMath.radians(value),
                                    pitch: 0, roll: AngleMath.radians((7...18).contains(i) ? 30 : 0))
            if let event = d.process(pose, enabled: enabled) { events.append(event.gesture) }
        }
        XCTAssertEqual(events, [.tiltRight])
    }

    func testSlowAimToNewPostureDoesNotDisableNod() {
        var d = GestureDetector()
        let pan = (0...80).map { -Double($0) * 0.2 }
        let rest = Array(repeating: -16.0, count: 20)
        XCTAssertTrue(feed(pan + rest, detector: &d).isEmpty)
        XCTAssertFalse(d.chinHeld)
        XCTAssertFalse(d.suppressesRest)
        let next = feed([-16, -19, -22, -26, -23, -19, -16], detector: &d, start: 4.04)
        XCTAssertEqual(next.map(\.gesture), [.nod])
    }

    func testDeepHoldThenLiftToDifferentRestingAngle() {
        var d = GestureDetector()
        let dip = [0.0, 0, 0, -3, -6, -9, -12, -15] + Array(repeating: -15.0, count: 60)
        XCTAssertTrue(feed(dip, detector: &d).isEmpty)
        XCTAssertTrue(d.chinHeld)
        let lift = [-13.0, -10, -7, -6] + (0..<20).map { i in i.isMultiple(of: 2) ? -6.3 : -5.7 }
        XCTAssertTrue(feed(lift, detector: &d, start: Double(dip.count) / 25).isEmpty)
        XCTAssertFalse(d.chinHeld)
        let next = feed([-6, -8, -12, -15, -11, -7, -6], detector: &d, start: Double(dip.count + lift.count) / 25)
        XCTAssertEqual(next.map(\.gesture), [.nod])
    }

    func testUpFlickCannotLatchDownOnReturn() {
        var d = GestureDetector()
        d.distinctNodDirections = true
        let up = [0.0, 0, 0, 3, 6, 10, 8, 4, 0] + Array(repeating: 0.0, count: 40)
        XCTAssertEqual(feed(up, detector: &d).map(\.isUpward), [true])
        XCTAssertFalse(d.chinHeld)
        XCTAssertFalse(d.suppressesRest)
    }

    func testNoiseInterruptRestartsFullTimerWithoutRepeating() throws {
        var h = HoverTracker()
        let p = Vec2(100, 0)
        let settings = AppSettings()
        _ = h.update(position: .zero, now: 0, settings: settings)
        _ = h.update(position: p, now: 1, settings: settings)
        let id = try XCTUnwrap(h.update(position: p, now: 1.2, settings: settings).probeID)
        h.resolve(.singleActionControl, for: id)
        h.interruptRest()
        XCTAssertFalse(h.update(position: p, now: 1.82, settings: settings).fireHover)
        XCTAssertFalse(h.update(position: p, now: 2.50, settings: settings).fireHover)
        XCTAssertTrue(h.update(position: p, now: 2.70, settings: settings).fireHover)
        h.interruptRest()
        _ = h.update(position: p, now: 3, settings: settings)
        XCTAssertFalse(h.update(position: p, now: 4, settings: settings).fireHover)
    }

    func testApproachFromBlankAreaOntoSmallButtonChecksAgain() throws {
        var h = HoverTracker()
        let settings = AppSettings()
        let p = Vec2(100, 0)
        let button = Vec2(109, 0)
        _ = h.update(position: .zero, now: 0, settings: settings)
        _ = h.update(position: p, now: 1, settings: settings)
        let id = try XCTUnwrap(h.update(position: p, now: 1.2, settings: settings).probeID)
        h.resolve(.notClickable, for: id)
        XCTAssertFalse(h.update(position: button, now: 1.8, settings: settings).fireHover)
        let next = try XCTUnwrap(h.update(position: button, now: 2, settings: settings).probeID)
        XCTAssertNotEqual(id, next)
        h.resolve(.singleActionControl, for: next)
        XCTAssertFalse(h.update(position: button, now: 2.1, settings: settings).fireHover)
        XCTAssertTrue(h.update(position: button, now: 2.65, settings: settings).fireHover)
    }

    func testPracticeUsesCalibratedNodSizesInBothDirections() {
        var settings = AppSettings()
        XCTAssertEqual(settings.gestures.upwardNodAmplitude, 7)
        settings.gestures.nodAmplitude = 15
        XCTAssertEqual(settings.gestures.upwardNodAmplitude, 18.75)
        var check = GestureCheck(now: 0, settings: settings)
        check.update(now: 7, chinHeld: false)
        XCTAssertTrue(check.instruction.contains("15°"))
        check.record(trigger: .nod, action: .leftClick, upward: false, now: 8)
        check.update(now: 10, chinHeld: false)
        check.update(now: 11, chinHeld: true)
        check.update(now: 12, chinHeld: false)
        check.update(now: 14, chinHeld: false)
        XCTAssertTrue(check.instruction.contains(18.75.formatted() + "°"))
    }

    func testFocusedPracticeChecksBothSidesOfChinHoldConflict() {
        var check = GestureCheck(now: 0, settings: AppSettings(), scope: .pitch)
        check.update(now: 7, chinHeld: false)
        XCTAssertEqual(check.step, .hold)
        check.update(now: 8, chinHeld: true)
        check.update(now: 10, chinHeld: false)
        check.update(now: 12, chinHeld: false)
        XCTAssertEqual(check.step, .up)
        check.record(trigger: .nod, action: .rightClick, upward: true, now: 14)
        check.update(now: 16, chinHeld: false)
        XCTAssertEqual(check.step, .done)
        XCTAssertEqual(check.passed, 2)
        XCTAssertEqual(check.conflicts, 0)
    }

    func testPracticeDoesNotAdvanceDuringHoldEvenAfterConflict() {
        var check = GestureCheck(now: 0, settings: AppSettings())
        check.update(now: 7, chinHeld: false)
        check.record(trigger: .nod, action: .leftClick, upward: false, now: 8)
        check.update(now: 10, chinHeld: false)
        check.record(trigger: .nod, action: .rightClick, upward: true, now: 11)
        check.update(now: 13, chinHeld: true)
        XCTAssertTrue(check.waitingForCenter)
        XCTAssertEqual(check.step, .hold)
        check.update(now: 14, chinHeld: false, settled: false)
        XCTAssertEqual(check.step, .hold)
        check.update(now: 15, chinHeld: false)
        XCTAssertEqual(check.step, .up)
        XCTAssertEqual(check.conflicts, 1)
        XCTAssertFalse(check.returning)
    }

    func testPracticeOnlyPassesHoldAfterReleaseAndDetectsSecondAction() {
        var check = GestureCheck(now: 0, settings: AppSettings())
        check.update(now: 7, chinHeld: false)
        XCTAssertEqual(check.step, .nod)
        check.record(trigger: .nod, action: .leftClick, upward: false, now: 8)
        check.record(trigger: .dwell, action: .leftClick, upward: false, now: 9)
        check.update(now: 10, chinHeld: false)
        XCTAssertEqual(check.conflicts, 1)
        XCTAssertEqual(check.step, .hold)
        check.update(now: 11, chinHeld: true)
        check.update(now: 13, chinHeld: true)
        XCTAssertEqual(check.passed, 0)
        check.update(now: 14, chinHeld: false)
        check.update(now: 16, chinHeld: false)
        XCTAssertEqual(check.step, .up)
        XCTAssertEqual(check.passed, 1)
    }
}
