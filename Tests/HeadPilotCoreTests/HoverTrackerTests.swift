import XCTest
@testable import HeadPilotCore

final class HoverTrackerTests: XCTestCase {
    private let item = Vec2(100, 100)

    /// Start a fresh rest at t = 1 and wait for the one asynchronous hit test.
    private func settle(_ tracker: inout HoverTracker, settings: AppSettings) throws -> Int {
        _ = tracker.update(position: .zero, now: 0, settings: settings)
        XCTAssertNil(tracker.update(position: item, now: 1, settings: settings).probeID)
        return try XCTUnwrap(tracker.update(position: item, now: 1.2, settings: settings).probeID)
    }

    func testHoverSelectThenHoldAndNodOpensOnce() throws {
        var tracker = HoverTracker()
        let settings = AppSettings()
        let id = try settle(&tracker, settings: settings)
        tracker.resolve(.doubleClickTarget, for: id)

        let ring = tracker.update(position: item, now: 1.4, settings: settings)
        XCTAssertNil(ring.probeID)
        XCTAssertEqual(ring.dwellProgress ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertNil(ring.doubleClickProgress)
        XCTAssertTrue(tracker.update(position: item, now: 1.81, settings: settings).fireHover)
        let charge = tracker.update(position: item, now: 2.5, settings: settings)
        XCTAssertFalse(charge.fireHover)
        XCTAssertNil(charge.dwellProgress)
        XCTAssertNotNil(charge.doubleClickProgress)
        XCTAssertFalse(tracker.doubleClickArmed)

        let armed = tracker.update(position: item, now: 3, settings: settings)
        XCTAssertFalse(armed.fireHover)
        XCTAssertTrue(tracker.doubleClickArmed)
        XCTAssertTrue(tracker.consumeDoubleClick(at: item, now: 3.1))
        XCTAssertFalse(tracker.doubleClickArmed)
        XCTAssertFalse(tracker.consumeDoubleClick(at: item, now: 3.2))
    }

    func testUnansweredProbeNeverCreatesAnInvisibleDoubleClick() throws {
        var tracker = HoverTracker()
        let settings = AppSettings()
        _ = try settle(&tracker, settings: settings)
        let late = tracker.update(position: item, now: 4, settings: settings)
        XCTAssertNil(late.probeID)
        XCTAssertFalse(late.fireHover)
        XCTAssertNil(late.doubleClickProgress)
        XCTAssertFalse(tracker.doubleClickArmed)
        XCTAssertFalse(tracker.consumeDoubleClick(at: item, now: 4.1))
    }

    func testControlsOnlySingleClickAndReadingTextDoesNothing() throws {
        for target in [HoverTarget.singleActionControl, .notClickable] {
            var tracker = HoverTracker()
            let settings = AppSettings()
            let id = try settle(&tracker, settings: settings)
            tracker.resolve(target, for: id)
            XCTAssertEqual(tracker.overClickable, target.isClickable)
            XCTAssertEqual(tracker.update(position: item, now: 1.9, settings: settings).fireHover, target.isClickable)
            _ = tracker.update(position: item, now: 3.1, settings: settings)
            XCTAssertFalse(tracker.doubleClickArmed)
            XCTAssertFalse(tracker.consumeDoubleClick(at: item, now: 3.2))
        }
    }

    func testMovingToNeighborImmediatelyInvalidatesPendingAndConfirmedResults() throws {
        var tracker = HoverTracker()
        let settings = AppSettings()
        let id = try settle(&tracker, settings: settings)
        let neighbor = item + Vec2(18, 0) // Beyond the rest radius, inside the old 24 pt cache.
        _ = tracker.update(position: neighbor, now: 1.3, settings: settings)
        tracker.resolve(.doubleClickTarget, for: id)
        XCTAssertFalse(tracker.overClickable)
        let next = try XCTUnwrap(tracker.update(position: neighbor, now: 1.5, settings: settings).probeID)
        XCTAssertNotEqual(id, next)
        tracker.resolve(.doubleClickTarget, for: next)
        XCTAssertTrue(tracker.overClickable)
        _ = tracker.update(position: item, now: 1.6, settings: settings)
        XCTAssertFalse(tracker.overClickable)
        XCTAssertFalse(tracker.update(position: item, now: 2.5, settings: settings).fireHover)
        _ = tracker.update(position: item, now: 4, settings: settings)
        XCTAssertFalse(tracker.consumeDoubleClick(at: item, now: 4.1))
    }

    func testResetCancelsPendingResultAndRequiresNewMovementToHover() throws {
        var tracker = HoverTracker()
        let settings = AppSettings()
        let oldID = try settle(&tracker, settings: settings)
        tracker.reset()
        _ = tracker.update(position: item, now: 5, settings: settings)
        let newID = try XCTUnwrap(tracker.update(position: item, now: 5.2, settings: settings).probeID)
        tracker.resolve(.doubleClickTarget, for: oldID)
        XCTAssertFalse(tracker.overClickable)
        tracker.resolve(.doubleClickTarget, for: newID)
        XCTAssertFalse(tracker.update(position: item, now: 6, settings: settings).fireHover)
        XCTAssertFalse(tracker.doubleClickArmed)
        _ = tracker.update(position: item, now: 7, settings: settings)
        XCTAssertTrue(tracker.doubleClickArmed)
        tracker.reset()
        XCTAssertFalse(tracker.consumeDoubleClick(at: item, now: 7.1))
    }

    func testFineAimPersistsAcrossSmallMovesWithoutReusingClickPermission() throws {
        var tracker = HoverTracker()
        let settings = AppSettings()
        let first = try settle(&tracker, settings: settings)
        tracker.resolve(.doubleClickTarget, for: first)
        let neighbor = item + Vec2(18, 0)
        _ = tracker.update(position: neighbor, now: 1.3, settings: settings)
        XCTAssertTrue(tracker.nearClickable)
        XCTAssertFalse(tracker.overClickable)
        let next = try XCTUnwrap(tracker.update(position: neighbor, now: 1.5, settings: settings).probeID)
        var movedAway = tracker
        _ = movedAway.update(position: item + Vec2(25, 0), now: 1.6, settings: settings)
        XCTAssertFalse(movedAway.nearClickable)
        tracker.resolve(.notClickable, for: next)
        XCTAssertFalse(tracker.nearClickable)
        XCTAssertFalse(tracker.update(position: neighbor, now: 2.2, settings: settings).fireHover)
        XCTAssertFalse(tracker.doubleClickArmed)
    }

    func testUnfilteredHoverDoesNotDisableDoubleClickProtection() throws {
        var tracker = HoverTracker()
        var settings = AppSettings()
        settings.dwell.smart = false
        settings.smartAssist.precisionAim = false
        let id = try settle(&tracker, settings: settings)
        tracker.resolve(.notClickable, for: id)
        XCTAssertTrue(tracker.update(position: item, now: 1.9, settings: settings).fireHover)
        _ = tracker.update(position: item, now: 3.1, settings: settings)
        XCTAssertFalse(tracker.consumeDoubleClick(at: item, now: 3.2))
    }

    func testHoldTimeReflectsHoverDurationAndWorksWithoutHover() throws {
        var tracker = HoverTracker()
        var settings = AppSettings()
        settings.dwell.duration = 3
        settings.smartAssist.doubleClickHoldDuration = 1
        XCTAssertEqual(settings.effectiveDoubleClickHoldDuration, 3.9, accuracy: 1e-9)
        settings.dwell.enabled = false
        XCTAssertEqual(settings.effectiveDoubleClickHoldDuration, 1)
        let id = try settle(&tracker, settings: settings)
        tracker.resolve(.doubleClickTarget, for: id)
        let update = tracker.update(position: item, now: 2, settings: settings)
        XCTAssertFalse(update.fireHover)
        XCTAssertTrue(tracker.doubleClickArmed)
        settings.actions[.nod] = .rightClick
        _ = tracker.update(position: item, now: 2.1, settings: settings)
        XCTAssertFalse(tracker.consumeDoubleClick(at: item, now: 2.2))
    }

    func testGraceOnlyAppliesNearTheConfirmedItemAndExpires() throws {
        var tracker = HoverTracker()
        let settings = AppSettings()
        let id = try settle(&tracker, settings: settings)
        tracker.resolve(.doubleClickTarget, for: id)
        _ = tracker.update(position: item, now: 3, settings: settings)
        let nearby = item + Vec2(20, 0)
        XCTAssertFalse(tracker.consumeDoubleClick(at: nearby, now: 3.01))
        _ = tracker.update(position: nearby, now: 3.05, settings: settings)
        XCTAssertFalse(tracker.doubleClickArmed)
        XCTAssertFalse(tracker.consumeDoubleClick(at: nearby, now: 3.1))
        var expired = tracker
        XCTAssertFalse(expired.consumeDoubleClick(at: item, now: 4.1))
        XCTAssertTrue(tracker.consumeDoubleClick(at: item, now: 3.2))
    }
}
