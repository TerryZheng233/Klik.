import CoreGraphics
import XCTest
@testable import Klik

final class CaptureSnapshotsTests: XCTestCase {
    @MainActor
    func testForegroundImageIsFrozenBeforeFocusChangesAndOtherWindowsRemainCapturable() async throws {
        let active = try image(width: 20)
        let inactive = try image(width: 10)
        var earlyCalls = 0
        let frozen = try await CaptureSnapshots.prepare(displayIDs: [], windowIDs: [1, 1]) { _ in
            earlyCalls += 1
            return active
        }
        let captured = try await frozen.windowImage(for: 1) { inactive }
        XCTAssertEqual(captured.width, 20)
        XCTAssertEqual(earlyCalls, 1)
        let other = try await frozen.windowImage(for: 2) { inactive }
        XCTAssertEqual(other.width, 10)
    }

    @MainActor
    func testFailedEarlyCaptureDoesNotSilentlyReturnAnInactiveImage() async throws {
        enum Failure: Error { case unavailable }
        let frozen = try await CaptureSnapshots.prepare(displayIDs: [], windowIDs: [1]) { _ in throw Failure.unavailable }
        var fallbackCalled = false
        do {
            _ = try await frozen.windowImage(for: 1) {
                fallbackCalled = true
                return try self.image(width: 10)
            }
            XCTFail("Expected the original capture failure")
        } catch Failure.unavailable {
            XCTAssertFalse(fallbackCalled)
        }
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
