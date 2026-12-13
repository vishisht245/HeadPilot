import XCTest
@testable import HeadPilotCore

final class AdaptiveAimTests: XCTestCase {
    private func rate(_ speed: Double) -> AngularRates {
        AngularRates(timestamp: 0, yaw: speed, pitch: 0, roll: 0)
    }

    func testLearnAlternatingNoiseWithoutSwallowingPan() {
        var aim = AdaptiveAim()
        var last = 0.0
        for i in 0..<120 {
            last = aim.filter(rate(i.isMultiple(of: 2) ? -5 : 5), dt: 0.04, enabled: true).yaw
        }
        XCTAssertLessThan(last, 3)
        XCTAssertGreaterThan(aim.noise, 4)
        XCTAssertEqual(aim.filter(rate(5), dt: 0.04, enabled: true).yaw, 5)
        XCTAssertEqual(aim.filter(rate(-5), dt: 0.04, enabled: false).yaw, -5)
        XCTAssertEqual(aim.filter(rate(35), dt: 0.04, enabled: true).yaw, 35)
    }

    func testAdaptiveSmoothingHonorsRawAndStop() {
        var aim = AdaptiveAim()
        _ = aim.filter(rate(6), dt: 0.04, enabled: true)
        XCTAssertGreaterThan(aim.smoothing(base: 0.75, enabled: true), 0.75)
        XCTAssertEqual(aim.smoothing(base: 0, enabled: true), 0)
        XCTAssertEqual(aim.smoothing(base: 0.75, enabled: false), 0.75)
        _ = aim.filter(rate(40), dt: 0.04, enabled: true)
        XCTAssertLessThan(aim.smoothing(base: 0.75, enabled: true), 0.75)
        _ = aim.filter(rate(0), dt: 0.04, enabled: true)
        XCTAssertEqual(aim.smoothing(base: 0.75, enabled: true), 0.75)
    }

    func testMagnetDoesNotMoveAtRestOrOpposeExit() throws {
        XCTAssertNil(MagneticTarget(origin: .zero, size: Vec2(500, 20)))
        let magnet = try XCTUnwrap(MagneticTarget(origin: .zero, size: Vec2(24, 24)))
        let p = Vec2(3, 6)
        XCTAssertEqual(magnet.adjusted(.zero, from: p, speed: 5), .zero)
        for delta in [Vec2(-1, 0), Vec2(0, -2), Vec2(22, 0)] {
            XCTAssertEqual(magnet.adjusted(delta, from: p, speed: 5), delta)
        }
        let delta = Vec2(1, 0)
        let guided = magnet.adjusted(delta, from: p, speed: 6)
        XCTAssertGreaterThan(guided.y, 0)
        XCTAssertLessThan(guided.length, 1.22)
        XCTAssertEqual(magnet.adjusted(delta, from: p, speed: 22), delta)
        XCTAssertEqual(magnet.adjusted(delta, from: p, speed: 0), delta)
    }

    func testMagnetInvalidationAndAdaptiveHover() throws {
        var s = AppSettings()
        s.interaction.adaptiveHover = true
        var tracker = HoverTracker()
        _ = tracker.update(position: .zero, now: 0, settings: s)
        let p = Vec2(50, 0)
        _ = tracker.update(position: p, now: 1, settings: s)
        let id = try XCTUnwrap(tracker.update(position: p, now: 1.2, settings: s).probeID)
        let target = try XCTUnwrap(MagneticTarget(origin: Vec2(40, -10), size: Vec2(22, 20)))
        tracker.resolve(.singleActionControl, for: id, magnet: target)
        XCTAssertEqual(tracker.magnet, target)
        XCTAssertFalse(tracker.update(position: Vec2(60, 0), now: 1.9, settings: s).fireHover)
        XCTAssertTrue(tracker.update(position: Vec2(60, 0), now: 2.2, settings: s).fireHover)
        _ = tracker.update(position: Vec2(64, 0), now: 2.4, settings: s)
        XCTAssertNil(tracker.magnet)
        XCTAssertFalse(tracker.overClickable)
    }

    func testCalibrationRequiresEvidenceAndPreviewIsLocal() throws {
        var session = PersonalCalibration()
        var empty = PersonalCalibration()
        let base = AppSettings()
        var differentiator = MotionDifferentiator()
        for i in 0...760 {
            let t = Double(i) / 25
            var pitch = 0.0
            for peak in [20.0, 23.0, 26.0] {
                pitch += max(0.0, 1.0 - abs(t - peak) / 0.16) * -10.0
            }
            let yaw = t >= 8 && t < 18 ? sin(t * .pi) * 16 : 0
            let sample = MotionSample(timestamp: t, yaw: AngleMath.radians(yaw), pitch: AngleMath.radians(pitch), roll: 0)
            if let rates = differentiator.push(sample) {
                session.observe(sample, rates: rates, dt: 0.04)
                empty.observe(sample, rates: rate(0), dt: 0.04)
            }
        }
        let proposal = try XCTUnwrap(session.suggestion)
        XCTAssertEqual(session.phase, .done)
        XCTAssertEqual(session.count, 3)
        XCTAssertNil(empty.suggestion)
        XCTAssertEqual(proposal.applied(to: base).gestures.nodAmplitude, 7, accuracy: 0.1)
        XCTAssertEqual(base, AppSettings())
    }

    func testQualityWindowExpiresOldGaps() {
        var quality = TrackingQuality()
        quality.add(interval: 0.2)
        quality.add(interval: 0.04)
        XCTAssertEqual(quality.gaps, 1)
        XCTAssertGreaterThan(quality.jitterMS, 0)
        for _ in 0..<100 { quality.add(interval: 0.04) }
        XCTAssertEqual(quality.gaps, 0)
        XCTAssertEqual(quality.hz, 25, accuracy: 0.01)
    }
}
