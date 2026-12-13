import XCTest
@testable import HeadPilotCore

final class InteractionTests: XCTestCase {
    private func sample(_ t: Double, _ pitch: Double = 0, yaw: Double = 0, roll: Double = 0) -> MotionSample {
        MotionSample(timestamp: t, yaw: AngleMath.radians(yaw), pitch: AngleMath.radians(pitch), roll: AngleMath.radians(roll))
    }

    func testNoisyDipsAndHoldsWithUnevenSampleDelivery() {
        for i in 0..<1000 {
            let hz = [20.0, 25, 30, 50, 60][i%5]
            let halt = 0.23 + Double(i % 29) * 0.04
            let depth = 5.5 + Double(i % 13)
            let baseline = Double(i % 32) - 15
            let seed = Double(i) * 0.71
            var settings = GestureSettings()
            settings.nodAmplitude = 5
            for isHold in [false,true] {
                var detector = GestureDetector(settings: settings)
                detector.distinctNodDirections = true
                let length = isHold ? halt : 0
                var events = [GestureEvent]()
                for n in 0..<Int((1.5 + length) * hz) {
                    let time = (Double(n) + 0.12 * sin(Double(n) + seed)) / hz
                    let progress = min(1,max(0,min((time - 0.3)/0.18,(0.66 + length - time)/0.18)))
                    let rebound = isHold ? 7 * max(0, 1 - abs(time - length - 0.76) / 0.1) : 0
                    let angle = baseline - depth * sin(progress * Double.pi / 2) + rebound + 0.28 * sin(time * 46 + seed)
                    let sample = MotionSample(timestamp: time, yaw: 0.003 * cos(time * 14), pitch: AngleMath.radians(angle), roll: 0.02 * sin(time * 5))
                    if let event = detector.process(sample, enabled: Set(HeadGesture.allCases)) { events.append(event) }
                }
                let context = "trace \(i), held \(isHold)"
                XCTAssertEqual(events.map(\.gesture), isHold ? [] : [.nod], context)
                XCTAssertFalse(events.contains(where: \.isUpward), context)
            }
        }
    }

    func testHoldOwnsReturnAndReboundAcrossSensors() {
        for hz in [20.0, 25, 50, 60, 100] {
            for length in [0.24, 0.36, 0.50, 1.0, 4.0] {
                for depth in [5.6, 8, 18] {
                    var detector = GestureDetector()
                    var sawHold = false
                    for i in 0...Int((length + 1.2) * hz) {
                        let t = Double(i) / hz
                        let dip = min(1, max(0, min((t - 0.2) / 0.1, (0.4 + length - t) / 0.1)))
                        let rebound = max(0, 1 - abs(t - length - 0.5) / 0.1)
                        let pitch = 12 - depth * dip + 8 * rebound + sin(t * 70) * 0.15
                        let event = detector.process(sample(t, pitch), enabled: Set(HeadGesture.allCases))
                        XCTAssertNil(event, "rate \(hz), hold \(length), depth \(depth)")
                        if t > 0.3 && t < 0.3 + length { XCTAssertTrue(detector.suppressesRest) }
                        sawHold = sawHold || detector.chinHeld
                    }
                    XCTAssertTrue(sawHold)
                    XCTAssertFalse(detector.chinHeld)
                }
            }
        }
    }

    func testHoldBlocksPendingHoverAndArmedDoubleThenFreshNodWorks() throws {
        let point = Vec2(70, 70)
        for time in [0.76, 2.1] {
            var tracker = HoverTracker()
            var detector = GestureDetector()
            let settings = AppSettings()
            _ = tracker.update(position: .zero, now: -1, settings: settings)
            _ = tracker.update(position: point, now: 0, settings: settings)
            let id = try XCTUnwrap(tracker.update(position: point, now: 0.2, settings: settings).probeID)
            tracker.resolve(.doubleClickTarget, for: id)
            _ = tracker.update(position: point, now: time, settings: settings)
            XCTAssertEqual(tracker.doubleClickArmed, time > 2)
            let pitch = [0.0, -2, -5] + Array(repeating: -9.0, count: 10) + [-6, -3, 0] + Array(repeating: 0.0, count: 30)
            for (i, angle) in pitch.enumerated() {
                let t = time + Double(i) / 25
                XCTAssertNil(detector.process(sample(t, angle), enabled: [.nod]))
                if detector.chinHeld { tracker.reset() }
                if detector.suppressesRest { tracker.cancelDwell() }
                else { XCTAssertFalse(tracker.update(position: point, now: t, settings: settings).fireHover) }
            }
            XCTAssertFalse(tracker.consumeDoubleClick(at: point, now: time + 2))
            let events = [0.0, -3, -7, -9, -7, -4, -1, 0].enumerated().compactMap {
                detector.process(sample(time + 2 + Double($0.offset) / 25, $0.element), enabled: [.nod])
            }
            XCTAssertEqual(events.map(\.gesture), [.nod])
        }
    }

    func testWeakUpwardFlickCannotBecomeLeftClickWhenUpHasOwnAction() {
        for peak in [6.0, 10.0] {
            var detector = GestureDetector()
            detector.distinctNodDirections = true
            let angles = [0.0, 0, 0, peak / 2, peak, peak / 2, 0, 0, 0, 0]
            let events = angles.enumerated().compactMap {
                detector.process(sample(Double($0.offset) / 25, $0.element), enabled: [.nod])
            }
            XCTAssertEqual(events.map(\.isUpward), peak > 7 ? [true] : [])
        }
    }

    func testInterruptingHeldDipWithSensorGapKeepsReturnBlocked() {
        var detector = GestureDetector()
        for i in 0..<12 {
            _ = detector.process(sample(Double(i) / 25, i < 3 ? 0 : -9), enabled: [.nod])
        }
        XCTAssertTrue(detector.chinHeld)
        detector.reset(preservingHold: true)
        for (i, angle) in [-9.0, -9, -5, 0, 7, 8, 2, 0, 0, 0].enumerated() {
            XCTAssertNil(detector.process(sample(1 + Double(i) / 25, angle), enabled: [.nod]))
        }
    }

    func testTiltStartedDuringModifierCannotFireWhenModifierReleased() {
        var detector = GestureDetector()
        for i in 0..<32 {
            let sample = sample(Double(i) / 25, roll: i == 0 ? 0 : 27)
            XCTAssertNil(detector.process(sample, enabled: i < 8 ? [] : [.tiltRight]))
        }
    }

    func testTiltCannotFireNodDuringSamePose() {
        var detector = GestureDetector()
        var events = [HeadGesture]()
        for i in 0...38 {
            let pitch = i >= 4 && i < 10 ? -8.0 : 0
            let pose = sample(Double(i) / 25, pitch, roll: i == 0 ? 0 : 28)
            if let event = detector.process(pose, enabled: Set(HeadGesture.allCases)) { events.append(event.gesture) }
        }
        XCTAssertFalse(events.contains(.nod))
        XCTAssertLessThanOrEqual(events.count, 1)
    }

    func testExclusiveOwnersAndReleaseSettle() {
        let actions = ActionMap()
        for owner in [MotionOwner.drag, .clutch, .typing, .modifiers, .calibration, .menu, .sleeping] {
            XCTAssertTrue(owner.allowedGestures(actions).isEmpty)
        }
        XCTAssertEqual(MotionOwner.scroll.allowedGestures(actions), [.shake])
        XCTAssertEqual(MotionOwner.pointer.allowedGestures(actions), actions.enabledHeadGestures)
        XCTAssertEqual(MotionOwner.resolve(calibrating: false, menu: false, sleeping: false, typing: false,
                                           dragging: true, scrolling: false, modifiers: [.control, .shift], tools: true), .clutch)
        var gate = ReleaseGuard()
        gate.engage()
        for i in 0...15 {
            let t = Double(i) / 25
            gate.update(rates: AngularRates(timestamp: t, yaw: 0, pitch: i <= 7 ? 50 : 0, roll: 0), now: t)
            if i < 13 { XCTAssertTrue(gate.waiting) }
        }
        XCTAssertFalse(gate.waiting)
    }

    func testDoubleNodReplacesPendingSingleAndMotionCancelsIt() {
        var sequence = NodSequence()
        XCTAssertNil(sequence.nod(at: .zero, now: 0, radius: 16))
        XCTAssertNil(sequence.advance(at: .zero, now: 0.35, radius: 16, inMotion: false))
        XCTAssertEqual(sequence.nod(at: .zero, now: 0.5, radius: 16), .double)
        XCTAssertNil(sequence.advance(at: .zero, now: 1, radius: 16, inMotion: false))
        XCTAssertNil(sequence.nod(at: .zero, now: 2, radius: 16))
        XCTAssertEqual(sequence.advance(at: .zero, now: 2.6, radius: 16, inMotion: false), .single)
        XCTAssertNil(sequence.nod(at: .zero, now: 3, radius: 16))
        XCTAssertNil(sequence.advance(at: .zero, now: 3.6, radius: 16, inMotion: true))
        XCTAssertNil(sequence.anchor)
        XCTAssertNil(sequence.nod(at: .zero, now: 4, radius: 16))
        XCTAssertNil(sequence.advance(at: Vec2(22, 0), now: 4.2, radius: 16, inMotion: false))
        XCTAssertNil(sequence.anchor)
    }

    func testDoubleNodCanReachSequenceAt25Hz() {
        var detector = GestureDetector()
        detector.doubleNodMode = true
        var events: [GestureEvent] = []
        let stroke = [0.0, -3, -6, -9, -8, -5, -2, 0, 0, 0, 0]
        for (i, pitch) in (stroke + stroke).enumerated() {
            if let event = detector.process(sample(Double(i) / 25, pitch), enabled: [.nod]) { events.append(event) }
        }
        XCTAssertEqual(events.count, 2)
        if events.count == 2 { XCTAssertLessThan(events[1].time - events[0].time, NodSequence.window) }
    }

    func testProfilesReplaceBindingsAndReserveRest() throws {
        var base = AppSettings()
        base.interaction.profiles = ["test.app": .browse]
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(base))
        XCTAssertEqual(decoded, base)
        XCTAssertEqual(AppProfile.browse.applying(to: base).actions[.tiltLeft], .back)
        XCTAssertEqual(base.actions[.tiltLeft], .previousTrack)
        XCTAssertFalse(AppProfile.reading.applying(to: base).hoverEnabled)
        XCTAssertFalse(AppProfile.focus.applying(to: base).nodDoubleClickEnabled)
        XCTAssertFalse(AppProfile.precision.applying(to: base).smartAssist.magneticTargets)
        base.interaction.doubleNod = true
        XCTAssertFalse(AppProfile.standard.applying(to: base).nodDoubleClickEnabled)
        base.interaction.restMenu = true
        for profile in AppProfile.allCases {
            XCTAssertFalse(profile.applying(to: base).hoverEnabled)
            XCTAssertFalse(profile.applying(to: base).nodDoubleClickEnabled)
            XCTAssertEqual(profile.menuActions.count, 3)
        }
    }

    func testRestMenuCannotReopenOnStillness() {
        var rest = RestMenuTrigger()
        XCTAssertFalse(rest.update(position: .zero, now: 0, radius: 10))
        XCTAssertFalse(rest.update(position: .zero, now: 6, radius: 10))
        XCTAssertFalse(rest.update(position: Vec2(40, 0), now: 7, radius: 10))
        XCTAssertTrue(rest.update(position: Vec2(40, 0), now: 10.1, radius: 10))
        XCTAssertFalse(rest.update(position: Vec2(40, 0), now: 14, radius: 10))
    }

    func testMenuIgnoresDiagonalResetsOnChangeAndCancelsDown() {
        var menu = DirectionMenu(start: sample(0))
        XCTAssertNil(menu.update(sample(0.1, 8, yaw: 8)))
        XCTAssertNil(menu.choice)
        XCTAssertNil(menu.update(sample(0.2, yaw: 9)))
        XCTAssertNil(menu.update(sample(0.6, yaw: -9)))
        XCTAssertEqual(menu.update(sample(1.1, yaw: -9)), .right)
        XCTAssertEqual(menu.update(sample(1.2, -7, yaw: -15)), .cancel)
        XCTAssertEqual(menu.update(sample(9, 12)), .cancel)
    }

    func testIdleHysteresisAndEdgeDelay() {
        var idle = IdlePause()
        XCTAssertFalse(idle.update(sample(0)))
        XCTAssertTrue(idle.update(sample(46)))
        XCTAssertTrue(idle.update(sample(47, 2)))
        XCTAssertFalse(idle.update(sample(48, 4)))
        var edge = EdgeScroller()
        XCTAssertEqual(edge.velocity(y: 2, height: 900, now: 0), 0)
        XCTAssertGreaterThan(edge.velocity(y: 2, height: 900, now: 0.7), 0)
        XCTAssertEqual(edge.velocity(y: 899, height: 900, now: 1), 0)
        XCTAssertLessThan(edge.velocity(y: 899, height: 900, now: 1.7), 0)
        XCTAssertEqual(edge.velocity(y: 300, height: 900, now: 1.8), 0)
    }
}
