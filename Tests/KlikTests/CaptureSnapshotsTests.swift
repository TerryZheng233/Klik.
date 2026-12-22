import CoreGraphics
import XCTest
@testable import Klik

final class CaptureSnapshotsTests: XCTestCase {
    @MainActor
    func testBothForegroundAndBackgroundWindowsUseOnlyTheirInitialFrame() async throws {
        let active = try image(width: 20)
        let background = try image(width: 10)
        let later = try image(width: 30)
        var live: [CGWindowID: CGImage] = [1: active, 2: background]
        let frozen = try await CaptureSnapshots.prepare(displayIDs: [], windowIDs: [1, 1, 2]) { source in
            guard case .window(let id) = source else { throw CocoaError(.fileReadUnknown) }
            return try XCTUnwrap(live[id])
        }
        live = [1: later, 2: later, 3: later]
        XCTAssertTrue(frozen.windows[1] === active)
        XCTAssertTrue(frozen.windows[2] === background)
        XCTAssertNil(frozen.windows[3])
    }

    @MainActor
    func testFailedWindowIsUnavailableWithoutLosingTheDisplayOrRetrying() async throws {
        enum Failure: Error { case unavailable }
        let display = try image(width: 20)
        var attempts = 0
        let frozen = try await CaptureSnapshots.prepare(displayIDs: [1], windowIDs: [1, 1]) { source in
            if case .display = source { return display }
            attempts += 1
            throw Failure.unavailable
        }
        XCTAssertTrue(frozen.displays[1] === display)
        XCTAssertNil(frozen.windows[1])
        XCTAssertEqual(attempts, 1)
    }

    @MainActor
    func testMissingDisplayAbortsTheCapture() async throws {
        enum Failure: Error { case unavailable }
        let image = try image(width: 20)
        do {
            _ = try await CaptureSnapshots.prepare(displayIDs: [1, 2], windowIDs: [2]) { source in
                if source == .display(2) { throw Failure.unavailable }
                return image
            }
            XCTFail("A partial set of displays cannot be presented")
        } catch Failure.unavailable {}
    }

    @MainActor
    func testDisplayAndWindowSnapshotsOverlapWithoutDuplicateRequests() async throws {
        let image = try image(width: 20)
        var running = 0
        var peak = 0
        var calls: [CaptureSnapshots.Source: Int] = [:]
        let snapshots = try await CaptureSnapshots.prepare(displayIDs: [1, 2], windowIDs: [1, 2, 1, 3, 4]) { source in
            calls[source, default: 0] += 1
            running += 1
            peak = max(peak, running)
            defer { running -= 1 }
            try await Task.sleep(for: .milliseconds(20))
            return image
        }
        XCTAssertEqual(Set(snapshots.displays.keys), [1, 2])
        XCTAssertEqual(calls.count, 6)
        XCTAssertTrue(calls.values.allSatisfy { $0 == 1 })
        XCTAssertEqual(peak, 3)
    }

    private func image(width: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 10,
                                             bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }
}
