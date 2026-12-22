import AppKit
import XCTest
@testable import Klik

final class CaptureHistoryTests: XCTestCase {
    func testCleanupIgnoresLookalikeFilesDirectoriesAndLinks() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let history = CaptureHistory(directory: folder)
        func lookalike() -> URL {
            folder.appendingPathComponent("capture-00001790000000000000-\(UUID().uuidString).png")
        }
        let notes = folder.appendingPathComponent("capture-notes.png")
        let directory = lookalike()
        let link = lookalike()
        try Data([1]).write(to: notes)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        let nested = directory.appendingPathComponent("keep.txt")
        try Data([2]).write(to: nested)
        try files.createSymbolicLink(at: link, withDestinationURL: notes)
        XCTAssertTrue(try history.entries().isEmpty)
        XCTAssertThrowsError(try history.remove(notes))

        history.limit = 1
        try history.record(Data([3]))
        try history.record(Data([4]))
        let entries = try history.entries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(entries.first)), Data([4]))
        try history.clear()
        XCTAssertEqual(try Data(contentsOf: notes), Data([1]))
        XCTAssertEqual(try Data(contentsOf: nested), Data([2]))
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: link.path), notes.path)
    }

    func testQueuedRecordStaysDiscardedAfterClearOrTurningHistoryOff() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = CaptureHistory(directory: directory)
        let previous = try XCTUnwrap(history.prepareRecord(Data([1])))
        try history.clear()
        try history.record(previous)
        let queued = try XCTUnwrap(history.prepareRecord(Data([2])))
        history.limit = 0
        XCTAssertNil(history.prepareRecord(Data([3])))
        history.limit = 5
        try history.record(queued)
        XCTAssertTrue(try history.entries().isEmpty)
        try history.record(Data([4]))
        XCTAssertEqual(try history.entries().count, 1)
    }

    func testHistoryPersistsRespectsLimitAndClearsOnlyItsOwnFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlikHistoryTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = CaptureHistory(directory: directory)
        for index in 0..<12 {
            try history.record(Data([UInt8(index)]))
        }
        let reloaded = CaptureHistory(directory: directory)
        var entries = try reloaded.entries()
        XCTAssertEqual(entries.count, 10)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(entries.first)), Data([11]))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(entries.last)), Data([2]))

        reloaded.limit = 5
        try reloaded.enforceLimit()
        entries = try reloaded.entries()
        XCTAssertEqual(entries.count, 5)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(entries.last)), Data([7]))

        let unrelated = directory.appendingPathComponent("other.txt")
        try Data("keep".utf8).write(to: unrelated)
        try reloaded.clear()
        XCTAssertTrue(try reloaded.entries().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testRemoveOneHistoryEntryPreservesOthersAndRejectsUnrelatedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = CaptureHistory(directory: directory)
        try history.record(Data([1]))
        try history.record(Data([2]))
        let entries = try history.entries()
        try history.remove(try XCTUnwrap(entries.first))
        XCTAssertEqual(try history.entries(), [try XCTUnwrap(entries.last)])
        let unrelated = directory.appendingPathComponent("other.txt")
        try Data([3]).write(to: unrelated)
        XCTAssertThrowsError(try history.remove(unrelated))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testDisabledHistoryDoesNotRecordOrEraseExistingImages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = CaptureHistory(directory: directory)
        try history.record(Data([1]))
        history.limit = 0
        try history.enforceLimit()
        try history.record(Data([2]))
        let files = try history.entries()
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.first)), Data([1]))
    }

    func testHistoryDatesUseTodayYesterdayAndOlderDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 9, hour: 12))!
        func url(daysAgo: Int) -> URL {
            let date = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            return URL(fileURLWithPath: "capture-\(Int64(date.timeIntervalSince1970 * 1_000_000))-id.png")
        }
        for (language, today, yesterday) in [(InterfaceLanguage.english, "Today", "Yesterday"),
                                             (.simplifiedChinese, "今天", "昨天")] {
            let strings = AppStrings(language: language)
            let dates = HistoryDateFormatter(strings: strings, now: now, calendar: calendar)
            XCTAssertTrue(dates.label(for: url(daysAgo: 0)).hasPrefix(today))
            XCTAssertTrue(dates.label(for: url(daysAgo: 1)).hasPrefix(yesterday))
            let older = dates.label(for: url(daysAgo: 2))
            XCTAssertFalse(older.hasPrefix(today))
            XCTAssertFalse(older.hasPrefix(yesterday))
        }
    }

    func testHistoryRejectsTruncatedAndMislabelledImagesBeforeCopying() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = CaptureHistory(directory: directory)
        let context = try XCTUnwrap(CaptureImage.bitmap(width: 48, height: 48))
        let image = try XCTUnwrap(context.makeImage())
        let png = try XCTUnwrap(CaptureImage.png(image))
        let jpeg = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Keep this", forType: .string)
        for data in [jpeg, png.dropLast(20)] {
            try history.record(data)
            let url = try XCTUnwrap(history.entries().first)
            XCTAssertThrowsError(try history.copy(url, to: board))
            XCTAssertEqual(board.string(forType: .string), "Keep this")
            XCTAssertNil(history.thumbnail(url))
            XCTAssertNil(history.preview(url))
        }
    }

    func testHistoryCopiesImageToIndependentPasteboard() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlikHistoryTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 12, height: 12, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let png = try XCTUnwrap(CaptureImage.png(image))
        let history = CaptureHistory(directory: directory)
        try history.record(png)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try history.copy(XCTUnwrap(history.entries().first), to: board)
        XCTAssertEqual(board.data(forType: .png), png)
        XCTAssertNotNil(board.data(forType: .tiff))
    }
}
