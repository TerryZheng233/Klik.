import AppKit
import ImageIO
import UniformTypeIdentifiers

final class CaptureHistory {
    struct PendingRecord {
        fileprivate let png: Data
        fileprivate let generation: Int
        fileprivate let filename: String
    }

    private let directory: URL
    private let files: FileManager
    private let writeData: (Data, URL) throws -> Void
    private let lock = NSRecursiveLock()
    private final class ThumbnailEntry {
        let image: NSImage
        let fileNumber: NSNumber?
        let modified: Date?
        let size: Int?
        init(image: NSImage, fileNumber: NSNumber?, modified: Date?, size: Int?) {
            self.image = image
            self.fileNumber = fileNumber
            self.modified = modified
            self.size = size
        }
    }
    private let thumbnails = NSCache<NSURL, ThumbnailEntry>()
    private var storedLimit = 10
    private var clearGeneration = 0
    var limit: Int {
        get { lock.lock(); defer { lock.unlock() }; return storedLimit }
        set {
            lock.lock()
            defer { lock.unlock() }
            if newValue == 0, storedLimit > 0 { clearGeneration &+= 1 }
            storedLimit = newValue
        }
    }

    init(directory: URL? = nil, files: FileManager = .default,
         writeData: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.files = files
        self.writeData = writeData
        self.directory = directory ?? files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Klik", isDirectory: true)
            .appendingPathComponent("Recent Captures", isDirectory: true)
    }

    func entries() throws -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        guard files.fileExists(atPath: directory.path) else { return [] }
        // Clear and automatic trimming both delete these entries. Only include
        // regular files with the exact timestamp and UUID written by prepareRecord.
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let urls = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        return urls.filter { url in
            guard url.pathExtension == "png" else { return false }
            let parts = url.deletingPathExtension().lastPathComponent
                .split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == "capture", parts[1].utf8.count == 20,
                  parts[1].utf8.allSatisfy({ (48...57).contains($0) }),
                  UUID(uuidString: String(parts[2])) != nil,
                  let values = try? url.resourceValues(forKeys: keys) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink == false
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func record(_ png: Data) throws {
        guard let pending = prepareRecord(png) else { return }
        try record(pending)
    }

    func prepareRecord(_ png: Data) -> PendingRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard storedLimit > 0 else { return nil }
        let timestamp = Int64(Date().timeIntervalSince1970 * 1_000_000)
        let filename = String(format: "capture-%020lld-%@.png", timestamp, UUID().uuidString)
        return PendingRecord(png: png, generation: clearGeneration, filename: filename)
    }

    func record(_ pending: PendingRecord) throws {
        guard lock.withLock({ pending.generation == clearGeneration && storedLimit > 0 }) else { return }
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(pending.filename)
        let temporary = directory.appendingPathComponent(".capture-\(UUID().uuidString).tmp")
        defer { try? files.removeItem(at: temporary) }
        try writeData(pending.png, temporary)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        lock.lock()
        defer { lock.unlock() }
        // Do not resurrect an item after history was cleared or disabled.
        guard pending.generation == clearGeneration, storedLimit > 0 else { return }
        try files.moveItem(at: temporary, to: url)
        try enforceLimit()
    }

    func enforceLimit() throws {
        lock.lock()
        defer { lock.unlock() }
        guard limit > 0 else { return }
        for old in try entries().dropFirst(limit) {
            try files.removeItem(at: old)
            thumbnails.removeObject(forKey: old as NSURL)
        }
    }

    func remove(_ url: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        guard try entries().contains(url) else { throw CocoaError(.fileNoSuchFile) }
        try files.removeItem(at: url)
        thumbnails.removeObject(forKey: url as NSURL)
    }

    func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        clearGeneration &+= 1
        for url in try entries() {
            try files.removeItem(at: url)
            thumbnails.removeObject(forKey: url as NSURL)
        }
    }

    private func loadPNG(_ url: URL, options: Data.ReadingOptions = []) throws -> (data: Data, source: CGImageSource) {
        let png = try Data(contentsOf: url, options: options)
        // ImageIO reports a complete source for a truncated PNG if its header
        // survives. Klik's encoder always finishes with this 12-byte IEND chunk.
        let end: [UInt8] = [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]
        guard png.suffix(end.count).elementsEqual(end),
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetCount(source) > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return (png, source)
    }

    func readPNG(_ url: URL) throws -> Data {
        try loadPNG(url).data
    }

    func copy(_ url: URL, to pasteboard: NSPasteboard = .general) throws {
        guard ClipboardImage.writeWithDeferredTIFF(png: try readPNG(url), to: pasteboard) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    func preview(_ url: URL, maxPixelSize: Int = 1024) -> CGImage? {
        guard let source = try? loadPNG(url, options: .mappedIfSafe).source else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary)
    }

    func thumbnail(_ url: URL) -> NSImage? {
        let attributes = try? files.attributesOfItem(atPath: url.path)
        let fileNumber = attributes?[.systemFileNumber] as? NSNumber
        let modified = attributes?[.modificationDate] as? Date
        let fileSize = (attributes?[.size] as? NSNumber)?.intValue
        if let cached = thumbnails.object(forKey: url as NSURL), let fileNumber, cached.fileNumber == fileNumber,
           cached.modified == modified, cached.size == fileSize {
            return cached.image
        }
        guard let image = preview(url, maxPixelSize: 96) else { return nil }
        let scale = min(48.0 / CGFloat(image.width), 36.0 / CGFloat(image.height))
        let thumbnail = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) * scale,
                                                          height: CGFloat(image.height) * scale))
        if attributes != nil {
            thumbnails.setObject(ThumbnailEntry(image: thumbnail, fileNumber: fileNumber, modified: modified,
                                                size: fileSize), forKey: url as NSURL)
        }
        return thumbnail
    }
}

struct HistoryDateFormatter {
    private let strings: AppStrings
    private let now: Date
    private let yesterday: Date?
    private let calendar: Calendar
    private let timeFormatter = DateFormatter()
    private let dayFormatter = DateFormatter()

    init(strings: AppStrings, now: Date = Date(), calendar: Calendar = .current) {
        self.strings = strings
        self.now = now
        self.calendar = calendar
        yesterday = calendar.date(byAdding: .day, value: -1, to: now)
        for formatter in [timeFormatter, dayFormatter] {
            formatter.locale = Locale(identifier: strings.language.rawValue)
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
        }
        timeFormatter.timeStyle = .short
        dayFormatter.dateStyle = .medium
    }

    func label(for url: URL) -> String {
        let parts = url.lastPathComponent.split(separator: "-")
        guard parts.count > 1, let micros = Double(parts[1]) else { return url.lastPathComponent }
        let date = Date(timeIntervalSince1970: micros / 1_000_000)
        let time = timeFormatter.string(from: date)
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = strings(.historyToday)
        } else if let yesterday, calendar.isDate(date, inSameDayAs: yesterday) {
            day = strings(.historyYesterday)
        } else {
            day = dayFormatter.string(from: date)
        }
        return "\(day)  \(time)"
    }
}

enum ClipboardImage {
    static func write(png: Data, image: CGImage, to pasteboard: NSPasteboard) -> Bool {
        write(png: png, tiff: tiff(image), to: pasteboard)
    }

    static func tiff(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).tiffRepresentation
    }

    fileprivate static func tiff(fromPNG png: Data) throws -> Data? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return tiff(image)
    }

    static func write(png: Data, tiff: Data?, to pasteboard: NSPasteboard) -> Bool {
        write(png: png, to: pasteboard) { item in
            if let tiff { item.setData(tiff, forType: .tiff) }
            return true
        }
    }

    static func writeWithDeferredTIFF(png: Data, to pasteboard: NSPasteboard) -> Bool {
        write(png: png, to: pasteboard) { item in
            item.setDataProvider(TIFFProvider(png: png), forTypes: [.tiff])
        }
    }

    private static func write(png: Data, to pasteboard: NSPasteboard,
                              configure: (NSPasteboardItem) -> Bool) -> Bool {
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png), configure(item) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
        // Keep the encoded PNG while the item is on the clipboard, avoiding a full-size bitmap in memory.
        private let png: Data

        init(png: Data) { self.png = png }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                        provideDataForType type: NSPasteboard.PasteboardType) {
            guard type == .tiff, let data = try? ClipboardImage.tiff(fromPNG: png) else { return }
            item.setData(data, forType: type)
        }
    }
}
