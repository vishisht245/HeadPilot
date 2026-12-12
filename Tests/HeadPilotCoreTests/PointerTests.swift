import XCTest
@testable import HeadPilotCore

final class PointerTests: XCTestCase {
    func testDeadzoneHoldsStill() {
        var s = PointerSettings()
        s.deadzone = 5
        XCTAssertEqual(PointerMapper.axisSpeed(4.9, settings: s), 0)
        XCTAssertEqual(PointerMapper.axisSpeed(-4.9, settings: s), 0)
        XCTAssertGreaterThan(PointerMapper.axisSpeed(6, settings: s), 0)
    }

    func testSpeedIsSymmetricAndMonotonic() {
        let s = PointerSettings()
        var previous = 0.0
        for rate in stride(from: 5.0, through: 300, by: 5) {
            let v = PointerMapper.axisSpeed(rate, settings: s)
            XCTAssertEqual(v, -PointerMapper.axisSpeed(-rate, settings: s), accuracy: 1e-9)
            XCTAssertGreaterThanOrEqual(v, previous)
            previous = v
        }
    }

    func testSensitivityScalesLinearly() {
        var s = PointerSettings()
        let base = PointerMapper.axisSpeed(40, settings: s)
        s.sensitivity = 2
        XCTAssertEqual(PointerMapper.axisSpeed(40, settings: s), base * 2, accuracy: 1e-9)
    }

    func testDirectionsAndInversion() {
        var s = PointerSettings()
        s.deadzone = 0
        // Turn left (+yaw) → cursor left (−x). Look up (+pitch) → cursor up (−y).
        let rates = AngularRates(timestamp: 0, yaw: 30, pitch: 30, roll: 0)
        let v = PointerMapper.cursorVelocity(rates: rates, settings: s)
        XCTAssertLessThan(v.x, 0)
        XCTAssertLessThan(v.y, 0)

        s.invertHorizontal = true
        s.invertVertical = true
        let inv = PointerMapper.cursorVelocity(rates: rates, settings: s)
        XCTAssertEqual(inv.x, -v.x, accuracy: 1e-9)
        XCTAssertEqual(inv.y, -v.y, accuracy: 1e-9)
    }

    func testDifferentiatorHandlesWrapAround() {
        var d = MotionDifferentiator()
        XCTAssertNil(d.push(MotionSample(timestamp: 0, yaw: .pi - 0.01, pitch: 0, roll: 0)))
        let r = d.push(MotionSample(timestamp: 0.04, yaw: -.pi + 0.01, pitch: 0, roll: 0))
        // 0.02 rad over 0.04 s ≈ 28.6 deg/s, not a huge negative spin.
        XCTAssertEqual(r?.yaw ?? 0, AngleMath.degrees(0.02) / 0.04, accuracy: 1e-6)
    }

    func testDifferentiatorRejectsGaps() {
        var d = MotionDifferentiator()
        _ = d.push(MotionSample(timestamp: 0, yaw: 0, pitch: 0, roll: 0))
        XCTAssertNil(d.push(MotionSample(timestamp: 1.0, yaw: 1, pitch: 0, roll: 0)))
        XCTAssertNotNil(d.push(MotionSample(timestamp: 1.04, yaw: 1.01, pitch: 0, roll: 0)))
    }

    func testSmootherConvergesAndStopsWhenStale() {
        var s = PointerSmoother()
        s.setTarget(Vec2(1000, 0), at: 0)
        var t = 0.0
        for _ in 0..<12 { t += 1.0 / 120; _ = s.step(now: t, dt: 1.0 / 120, smoothing: 0.5) }
        XCTAssertEqual(s.velocity.x, 1000, accuracy: 30)

        // No new samples → decays to a full stop.
        for _ in 0..<120 { t += 1.0 / 120; _ = s.step(now: t, dt: 1.0 / 120, smoothing: 0.5) }
        XCTAssertEqual(s.velocity, .zero)
    }

    func testSmootherZeroSmoothingIsImmediate() {
        var s = PointerSmoother()
        s.setTarget(Vec2(120, -60), at: 0)
        let delta = s.step(now: 0.01, dt: 0.01, smoothing: 0)
        XCTAssertEqual(delta.x, 1.2, accuracy: 1e-9)
        XCTAssertEqual(delta.y, -0.6, accuracy: 1e-9)
    }

    func testCursorHistoryLookup() {
        var h = CursorHistory(capacity: 4)
        XCTAssertNil(h.position(at: 1))
        for i in 0..<6 { h.append(Vec2(Double(i), 0), at: Double(i)) }
        // Capacity 4 keeps t = 2...5.
        XCTAssertEqual(h.position(at: 3.5)?.x, 3)
        XCTAssertEqual(h.position(at: 100)?.x, 5)
        XCTAssertEqual(h.position(at: -1)?.x, 2)
    }

    func testContinuousScrollDeadzoneAndGentleCruise() {
        var tracker = ContinuousScrollTracker()
        var s = PointerSettings()
        s.scrollSpeed = 1.0

        // First sample establishes comfortable reading neutral posture.
        let v0 = tracker.velocity(for: MotionSample(timestamp: 0, yaw: 0, pitch: 0, roll: 0), settings: s)
        XCTAssertEqual(v0, .zero)

        // Small 3 deg glance stays inside 5 deg deadzone.
        let vSmall = tracker.velocity(for: MotionSample(timestamp: 0.1, yaw: 0, pitch: AngleMath.radians(-3), roll: 0), settings: s)
        XCTAssertEqual(vSmall, .zero)

        // Gentle 8 deg downward gaze scrolls down steadily at slow reading pace; horizontal stays 0 inside 14 deg yaw zone.
        let vDown = tracker.velocity(
            for: MotionSample(timestamp: 0.2, yaw: AngleMath.radians(8), pitch: AngleMath.radians(-8), roll: 0),
            settings: s
        )
        XCTAssertEqual(vDown.x, 0)
        XCTAssertGreaterThan(vDown.y, 100)
        XCTAssertLessThan(vDown.y, 200)

        // Deeper 20 deg gaze increases speed smoothly; looking back up reverses.
        let vFastDown = tracker.velocity(
            for: MotionSample(timestamp: 0.3, yaw: 0, pitch: AngleMath.radians(-20), roll: 0),
            settings: s
        )
        XCTAssertGreaterThan(vFastDown.y, vDown.y)

        let vUp = tracker.velocity(
            for: MotionSample(timestamp: 0.4, yaw: 0, pitch: AngleMath.radians(8), roll: 0),
            settings: s
        )
        XCTAssertEqual(vUp.y, -vDown.y, accuracy: 1e-9)

        // Recentering resets baseline to current pose.
        tracker.reset()
        let vRecentered = tracker.velocity(
            for: MotionSample(timestamp: 0.5, yaw: 0, pitch: AngleMath.radians(-10), roll: 0),
            settings: s
        )
        XCTAssertEqual(vRecentered, .zero)
    }

    func testOpenTrackPacketDecodeAndBounds() {
        func makePacket(yaw: Double, pitch: Double, roll: Double, paddingPrefix: Int = 0) -> Data {
            var data = Data(repeating: 0, count: paddingPrefix + 48)
            func writeDouble(_ value: Double, at offset: Int) {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { raw in
                    data.replaceSubrange((paddingPrefix + offset)..<(paddingPrefix + offset + 8), with: raw)
                }
            }
            writeDouble(yaw, at: 24)
            writeDouble(pitch, at: 32)
            writeDouble(roll, at: 40)
            return data
        }

        // Valid packet maps Sony axes into canonical CoreMotion (+yaw left, +pitch up, +roll right).
        let valid = OpenTrackPacket.decode(makePacket(yaw: 15, pitch: -10, roll: 20), timestamp: 1.5)
        XCTAssertNotNil(valid)
        XCTAssertEqual(valid?.yaw ?? 0, -AngleMath.radians(15), accuracy: 1e-9)
        XCTAssertEqual(valid?.pitch ?? 0, AngleMath.radians(-10), accuracy: 1e-9)
        XCTAssertEqual(valid?.roll ?? 0, -AngleMath.radians(20), accuracy: 1e-9)

        // Unaligned slice decodes safely without trapping.
        let shifted = makePacket(yaw: -30, pitch: 5, roll: 0, paddingPrefix: 3)
        let unaligned = shifted.dropFirst(3).withUnsafeBytes { OpenTrackPacket.decode($0, timestamp: 2.0) }
        XCTAssertEqual(unaligned?.yaw ?? 0, AngleMath.radians(30), accuracy: 1e-9)

        // Short, non-finite, or out-of-range packets are rejected.
        XCTAssertNil(OpenTrackPacket.decode(Data(repeating: 0, count: 47), timestamp: 1.0))
        XCTAssertNil(OpenTrackPacket.decode(makePacket(yaw: .nan, pitch: 0, roll: 0), timestamp: 1.0))
        XCTAssertNil(OpenTrackPacket.decode(makePacket(yaw: .infinity, pitch: 0, roll: 0), timestamp: 1.0))
        XCTAssertNil(OpenTrackPacket.decode(makePacket(yaw: 361, pitch: 0, roll: 0), timestamp: 1.0))
    }

    func testPointerMapperRejectsNonFiniteInput() {
        var s = PointerSettings()
        s.sensitivity = -5
        XCTAssertEqual(PointerMapper.axisSpeed(.nan, settings: s), 0)
        XCTAssertEqual(PointerMapper.axisSpeed(.infinity, settings: s), 0)
        XCTAssertGreaterThan(PointerMapper.axisSpeed(20, settings: s), 0)
    }
}
