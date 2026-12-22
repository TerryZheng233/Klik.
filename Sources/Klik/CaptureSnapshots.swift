import CoreGraphics

struct CaptureSnapshots {
    enum Source: Hashable, Sendable {
        case display(CGDirectDisplayID)
        case window(CGWindowID)
    }

    private enum CompletedCapture: Sendable {
        case display(CGDirectDisplayID, CGImage)
        case window(CGWindowID, CGImage?)
    }

    let displays: [CGDirectDisplayID: CGImage]
    let windows: [CGWindowID: CGImage]

    static func prepare(displayIDs: [CGDirectDisplayID], windowIDs: [CGWindowID],
                        capture: @escaping @MainActor @Sendable (Source) async throws -> CGImage) async throws -> Self {
        var seen = Set<Source>()
        let requests = (displayIDs.map(Source.display) + windowIDs.map(Source.window)).filter { seen.insert($0).inserted }
        return try await withThrowingTaskGroup(of: CompletedCapture.self) { group in
            var pending = requests.makeIterator()
            var displays: [CGDirectDisplayID: CGImage] = [:]
            var windows: [CGWindowID: CGImage] = [:]

            func schedule(_ source: Source) {
                group.addTask {
                    switch source {
                    case .display(let id):
                        return .display(id, try await capture(source))
                    case .window(let id):
                        // An unavailable window must not abort the display capture
                        // or trigger a retry from a later frame when selected.
                        return .window(id, try? await capture(source))
                    }
                }
            }

            // Limit simultaneous system captures, especially when several large displays are attached.
            for _ in 0..<min(3, requests.count) {
                if let source = pending.next() { schedule(source) }
            }
            while let completed = try await group.next() {
                switch completed {
                case .display(let id, let image): displays[id] = image
                case .window(let id, let image): windows[id] = image
                }
                if let source = pending.next() { schedule(source) }
            }
            return Self(displays: displays, windows: windows)
        }
    }
}
