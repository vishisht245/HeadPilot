import XCTest
@testable import HeadPilotCore

final class SmartAssistTests: XCTestCase {
    private func rate(yaw: Double = 0, pitch: Double = 0) -> AngularRates {
        AngularRates(timestamp: 0, yaw: yaw, pitch: pitch, roll: 0)
    }

    func testNodNegationDampsImpulseAndCancelsReversalReturnStroke() {
        var filter = NodNegationFilter()

        // Initial sharp downward nod spike: pitch attenuated heavily, yaw preserved.
        let onset = filter.filter(rates: rate(yaw: 4, pitch: -60), now: 1.0, enabled: true)
        XCTAssertEqual(onset.yaw, 4)
        XCTAssertLessThan(abs(onset.pitch), 12)

        // Immediate reversal (nod coming back up) within 0.45s: vertical pitch cancelled to 0.
        let returnStroke = filter.filter(rates: rate(yaw: 4, pitch: 55), now: 1.18, enabled: true)
        XCTAssertEqual(returnStroke.pitch, 0)

        // When armed for 2x click, even gentle 12 deg/s nod starts are suppressed heavily.
        var armedFilter = NodNegationFilter()
        let armedOnset = armedFilter.filter(rates: rate(yaw: 2, pitch: -12), now: 1.0, enabled: true, armedForClick: true)
        XCTAssertLessThan(abs(armedOnset.pitch), 1.0)
    }

    func testNodNegationAllowsSustainedDownwardLook() {
        var filter = NodNegationFilter()

        _ = filter.filter(rates: rate(pitch: -45), now: 1.0, enabled: true)
        // Sustained motion in the same direction past impulse+ramp window reaches 100%.
        let sustained = filter.filter(rates: rate(pitch: -45), now: 1.25, enabled: true)
        XCTAssertEqual(sustained.pitch, -45, accuracy: 1e-9)
    }

    func testSustainedPitchDoesNotKeepRestartingNodSuppression() {
        var filter = NodNegationFilter()
        for tick in 0...30 {
            let t = Double(tick) * 0.04
            let result = filter.filter(rates: rate(pitch: -24), now: t, enabled: true)
            if t >= 0.25 { XCTAssertEqual(result.pitch, -24, accuracy: 1e-9) }
        }
        _ = filter.filter(rates: rate(), now: 1.24, enabled: true)
        let nextNod = filter.filter(rates: rate(pitch: -40), now: 1.28, enabled: true)
        XCTAssertLessThan(abs(nextNod.pitch), 10)
    }

    func testFineAimMatchesSteadyTurnDespiteUnevenPacketDelivery() {
        // The headset produces a sample every 40 ms, but alternate reports arrive late.
        for delay in [0.0, 0.012, 0.025] {
            var differentiator = MotionDifferentiator()
            var filter = PrecisionRateFilter()
            var last = 0.0
            for tick in 0...50 {
                let sensorTime = Double(tick) * 0.04
                let arrival = sensorTime + (tick.isMultiple(of: 2) ? 0 : delay)
                let sample = MotionSample(timestamp: arrival, yaw: AngleMath.radians(6 * sensorTime),
                                          pitch: AngleMath.radians(-4 * sensorTime), roll: 0)
                defer { last = arrival }
                guard let rates = differentiator.push(sample) else { continue }
                let result = filter.filter(rates, dt: arrival - last)
                if tick >= 2 {
                    XCTAssertEqual(result.yaw, 6, accuracy: 1e-9)
                    XCTAssertEqual(result.pitch, -4, accuracy: 1e-9)
                }
            }
        }
    }

    func testFineAimDoesNotCarryMomentumAcrossStopsReversalsOrGaps() {
        var filter = PrecisionRateFilter()
        _ = filter.filter(rate(yaw: 6, pitch: -8), dt: 0.04)
        let reverse = rate(yaw: -4, pitch: 0)
        XCTAssertEqual(filter.filter(reverse, dt: 0.04), reverse)
        let fast = rate(yaw: -60, pitch: 32)
        XCTAssertEqual(filter.filter(fast, dt: 0.04), fast)
        let afterGap = rate(yaw: -10, pitch: 8)
        XCTAssertEqual(filter.filter(afterGap, dt: 0.16), afterGap)
        XCTAssertEqual(filter.filter(rate(yaw: -3), dt: 0.04).yaw, -3)
        filter.reset()
        XCTAssertEqual(filter.filter(rate(yaw: -7), dt: 0.04).yaw, -7)
    }

    func testNodNegationFreezesPostGestureReboundUntilSettled() {
        var filter = NodNegationFilter()
        filter.notifyGestureFired(now: 2.0)

        // Residual fast rebound velocity right after nod trigger is completely zeroed.
        let rebound = filter.filter(rates: rate(yaw: 8, pitch: 40), now: 2.08, enabled: true)
        XCTAssertEqual(rebound.yaw, 0)
        XCTAssertEqual(rebound.pitch, 0)

        // Once head settles calmly, tracking resumes cleanly.
        _ = filter.filter(rates: rate(yaw: 2, pitch: 3), now: 2.18, enabled: true)
        let normal = filter.filter(rates: rate(yaw: 25, pitch: 0), now: 2.22, enabled: true)
        XCTAssertEqual(normal.yaw, 25)
    }

    func testStabilityDoubleClickArmsAtTwoSecondsAndResetsOnMoveOrConsume() {
        var tracker = StabilityDoubleClickTracker()
        let anchor = Vec2(500, 300)

        let start = tracker.update(position: anchor, now: 0.0, holdDuration: 2.0, radius: 16, enabled: true)
        XCTAssertFalse(start.isArmed)
        XCTAssertNil(start.progress)

        let charging = tracker.update(position: Vec2(504, 302), now: 1.5, holdDuration: 2.0, radius: 16, enabled: true)
        XCTAssertFalse(charging.isArmed)
        XCTAssertNotNil(charging.progress)

        let armed = tracker.update(position: Vec2(504, 302), now: 2.05, holdDuration: 2.0, radius: 16, enabled: true)
        XCTAssertTrue(armed.isArmed)

        // Moving past radius hides visual badge immediately, yet nod restoring back to anchor within 0.9s still upgrades!
        let moved = tracker.update(position: Vec2(530, 300), now: 2.1, holdDuration: 2.0, radius: 16, enabled: true)
        XCTAssertFalse(moved.isArmed)
        XCTAssertTrue(tracker.consumeNodUpgradeIfArmed(at: Vec2(502, 301), now: 2.35))
        XCTAssertFalse(tracker.consumeNodUpgradeIfArmed(at: Vec2(502, 301), now: 2.40))

        // Consuming an armed double-click restarts timer cleanly.
        _ = tracker.update(position: Vec2(530, 300), now: 2.6, holdDuration: 2.0, radius: 16, enabled: true)
        _ = tracker.update(position: Vec2(530, 300), now: 4.7, holdDuration: 2.0, radius: 16, enabled: true)
        tracker.consume(at: 4.8)
        let afterConsume = tracker.update(position: Vec2(530, 300), now: 5.0, holdDuration: 2.0, radius: 16, enabled: true)
        XCTAssertFalse(afterConsume.isArmed)
    }

    func testSmartPrecisionAimSlowsFineMovementsWithoutSlowingWideTurns() {
        let lowFactor = SmartPointerAssist.precisionFactor(peakRate: 4, overClickable: false, enabled: true)
        let clickableFactor = SmartPointerAssist.precisionFactor(peakRate: 6, overClickable: true, enabled: true)
        let fastFactor = SmartPointerAssist.precisionFactor(peakRate: 45, overClickable: false, enabled: true)

        XCTAssertLessThan(lowFactor, 0.7)
        XCTAssertLessThan(clickableFactor, lowFactor + 0.15)
        XCTAssertEqual(fastFactor, 1.0, accuracy: 1e-9)
    }

    func testSettledPositionFindsRestingAnchorBeforeSuddenNudge() {
        var history = CursorHistory(capacity: 20)
        // Stationary at (100, 100), then suddenly whips downward right before nod triggers.
        history.append(Vec2(100, 100), at: 1.00)
        history.append(Vec2(100, 100), at: 1.05)
        history.append(Vec2(101, 100), at: 1.10)
        history.append(Vec2(101, 145), at: 1.15)
        history.append(Vec2(101, 210), at: 1.20)

        let settled = history.settledPosition(before: 1.19)
        XCTAssertEqual(settled?.x ?? 0, 100, accuracy: 2)
        XCTAssertEqual(settled?.y ?? 0, 100, accuracy: 2)
    }

    func testOldSettingsDecodeSmartAssistWithSafeDefaults() throws {
        let oldJSON = #"{"version":4,"smartAssist":{"doubleClickHoldDuration":-5}}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(oldJSON.utf8)).sanitized()
        XCTAssertTrue(decoded.smartAssist.nodNegation)
        XCTAssertTrue(decoded.smartAssist.nodUpToRightClick)
        XCTAssertTrue(decoded.smartAssist.holdStillDoubleClick)
        XCTAssertEqual(decoded.smartAssist.doubleClickHoldDuration, 0.5)
    }

    func testGestureDetectorMarksUpwardVsDownwardNodDirection() {
        func runNod(peakDegrees: Double) -> [GestureEvent] {
            var d = GestureDetector()
            var out: [GestureEvent] = []
            let samples = 10
            var pitch: [Double] = Array(repeating: 0, count: 4)
            for i in 0...samples { pitch.append(peakDegrees * sin(.pi * Double(i) / Double(samples))) }
            pitch += Array(repeating: 0, count: 6)
            for (idx, p) in pitch.enumerated() {
                if let e = d.process(MotionSample(timestamp: Double(idx) / 25.0, yaw: 0, pitch: AngleMath.radians(p), roll: 0), enabled: [.nod]) {
                    out.append(e)
                }
            }
            return out
        }

        let down = runNod(peakDegrees: -10)
        XCTAssertEqual(down.count, 1)
        XCTAssertFalse(down.first?.isUpward ?? true)

        let up = runNod(peakDegrees: 10)
        XCTAssertEqual(up.count, 1)
        XCTAssertTrue(up.first?.isUpward ?? false)

        // Small upward drift (< 7°) stays downward/left-click to prevent accidental right-clicks.
        let smallUp = runNod(peakDegrees: 6.0)
        XCTAssertEqual(smallUp.count, 1)
        XCTAssertFalse(smallUp.first?.isUpward ?? true)

        // Downward pre-dip (-4.5°) followed by a larger rebound (+7.5°) must not trigger upward right-click.
        var reboundDetector = GestureDetector()
        var reboundPitch: [Double] = [0, 0, 0, -2.5, -4.5, -1.0, 4.0, 7.5, 4.5, 0.5, 0, 0]
        reboundPitch += Array(repeating: 0, count: 4)
        var reboundEvents: [GestureEvent] = []
        for (idx, p) in reboundPitch.enumerated() {
            if let e = reboundDetector.process(
                MotionSample(timestamp: Double(idx) / 25.0, yaw: 0, pitch: AngleMath.radians(p), roll: 0),
                enabled: [.nod]
            ) {
                reboundEvents.append(e)
            }
        }
        XCTAssertEqual(reboundEvents.count, 1)
        XCTAssertFalse(reboundEvents.first?.isUpward ?? true)
    }
}
