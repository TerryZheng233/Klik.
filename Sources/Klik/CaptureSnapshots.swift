import CoreGraphics

struct CaptureSnapshots {
    enum Source: Hashable, Sendable {
        case display(CGDirectDisplayID)
        case window(CGWindowID)
    }

    private struct CompletedCapture: Sendable {
        let source: Source
        let image: Result<CGImage, Error>
    }

    let displays: [CGDirectDisplayID: CGImage]
    private let windows: [CGWindowID: Result<CGImage, Error>]

    static func prepare(displayIDs: [CGDirectDisplayID], windowIDs: [CGWindowID],
                        capture: @escaping @MainActor @Sendable (Source) async throws -> CGImage) async throws -> Self {
        var seen = Set<Source>()
        let requests = (displayIDs.map(Source.display) + windowIDs.map(Source.window)).filter { seen.insert($0).inserted }
        return try await withThrowingTaskGroup(of: CompletedCapture.self) { group in
            var pending = requests.makeIterator()
            var displays: [CGDirectDisplayID: CGImage] = [:]
            var windows: [CGWindowID: Result<CGImage, Error>] = [:]

            func schedule(_ source: Source) {
                group.addTask {
                    do {
                        let image = try await capture(source)
                        return CompletedCapture(source: source, image: .success(image))
                    } catch {
                        if case .display = source { throw error }
                        return CompletedCapture(source: source, image: .failure(error))
                    }
                }
            }

            // Limit simultaneous system captures, especially when several large displays are attached.
            for _ in 0..<min(3, requests.count) {
                if let source = pending.next() { schedule(source) }
            }
            while let completed = try await group.next() {
                switch completed.source {
                case .display(let id): displays[id] = try completed.image.get()
                case .window(let id): windows[id] = completed.image
                }
                if let source = pending.next() { schedule(source) }
            }
            return Self(displays: displays, windows: windows)
        }
    }

    func windowImage(for id: CGWindowID, otherwise capture: () async throws -> CGImage) async throws -> CGImage {
        // Recapturing a failed early snapshot after activation would change the window's focus state.
        if let saved = windows[id] { return try saved.get() }
        return try await capture()
    }
}
