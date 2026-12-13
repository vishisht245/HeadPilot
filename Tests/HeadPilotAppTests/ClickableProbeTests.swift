import AppKit
import SwiftUI
import XCTest
@testable import HeadPilot

final class ClickableProbeTests: XCTestCase {
    @MainActor
    func testClickPairsAreCompleteAndExclusiveWithoutPostingToDesktop() async throws {
        var received: [CGEvent] = []
        let synth = EventSynthesizer { received.append($0) }
        let point = CGPoint(x: 100, y: 100)
        synth.click(.left, at: point)
        synth.click(.right, at: point)
        synth.click(.left, at: point, count: 2)
        for _ in 0..<100 {
            if received.count >= 8 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(received.count, 8)
        for number in 1...4 {
            let pair = received.filter { $0.getIntegerValueField(.mouseEventNumber) == Int64(number) }
            let types: [CGEventType] = number == 2 ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
            XCTAssertEqual(pair.map(\.type), types)
            XCTAssertTrue(pair.allSatisfy { $0.location == point })
            XCTAssertTrue(pair.allSatisfy { $0.getIntegerValueField(.mouseEventClickState) == (number == 4 ? 2 : 1) })
        }
    }

    @MainActor private final class ProbeState {
        var returned = false
    }

    @MainActor
    func testOwnSwiftUIWindowSkipsAXAndCompletesAsynchronouslyThroughOverlay() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        guard let screen = NSScreen.screens.first else {
            throw XCTSkip("Requires a macOS WindowServer session")
        }
        let frame = NSRect(x: screen.frame.midX - 100, y: screen.frame.midY - 80,
                           width: 200, height: 160)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Welcome to HeadPilot"
        window.contentView = NSHostingView(rootView: Button("Click me") {}.frame(width: 200, height: 160))
        window.setFrame(frame, display: true)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = .floating
        window.orderFrontRegardless()
        defer { window.close() }

        // The dwell ring must not mask the underlying tour window.
        let overlay = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        overlay.isReleasedWhenClosed = false
        overlay.ignoresMouseEvents = true
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        overlay.level = .screenSaver
        overlay.orderFrontRegardless()
        defer { overlay.close() }

        // WindowServer can take longer than one fixed delay to publish both windows.
        // Don't accidentally run the probe against another app while waiting.
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
            if NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == window.windowNumber { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let point = CGPoint(x: window.frame.midX, y: screen.frame.maxY - window.frame.midY)
        let number = NSWindow.windowNumber(at: ScreenGeometry.cocoaPoint(from: point), belowWindowWithWindowNumber: 0)
        guard number == window.windowNumber else {
            XCTFail("Expected the test window \(window.windowNumber) below the overlay, got \(number)")
            return
        }
        XCTAssertTrue(ClickableProbe.describe(point).contains("AX query skipped"),
                      "Expected window \(window.windowNumber) at \(window.frame), hit \(NSWindow.windowNumber(at: ScreenGeometry.cocoaPoint(from: point), belowWindowWithWindowNumber: 0)) at \(point)")
        let completed = expectation(description: "Own-window probe remains responsive")
        let state = ProbeState()
        ClickableProbe.check(point) { clickable in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(state.returned, "Keep the existing asynchronous completion contract")
            XCTAssertTrue(clickable)
            completed.fulfill()
        }
        state.returned = true
        await fulfillment(of: [completed], timeout: 2)

        // Only the tour's practice folder accepts a hold-to-open nod.
        let buttonKind = await withCheckedContinuation { continuation in
            ClickableProbe.inspect(point) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(buttonKind, .singleActionControl)
        let content = try XCTUnwrap(window.contentView)
        let folder = PointerTarget.TargetView(frame: content.bounds)
        folder.supportsDoubleClick = true
        content.addSubview(folder)
        let folderKind = await withCheckedContinuation { continuation in
            ClickableProbe.inspect(point) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(folderKind, .doubleClickTarget)
    }
}
