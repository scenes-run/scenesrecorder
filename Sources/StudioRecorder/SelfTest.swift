import AppKit
import AVFoundation

/// `StudioRecorder --selftest [app name]`: records two short takes of one
/// window on one stream and checks the files. Run it from a terminal that
/// has Screen Recording access.
@MainActor
enum SelfTest {
    static func run(arguments: [String]) async -> Int32 {
        let wanted = arguments.first { !$0.hasPrefix("-") }
        do {
            let sources = try await CaptureSources.list()
            guard let source = sources.first(where: {
                wanted == nil ? $0.window != nil : $0.title.localizedCaseInsensitiveContains(wanted!)
                    || $0.subtitle.localizedCaseInsensitiveContains(wanted!)
            }) else {
                print("FAIL no source (\(sources.count) listed)")
                return 1
            }
            print("source: \(source.title) \(source.subtitle) \(source.pointSize)")
            let engine = CaptureEngine()
            try await engine.prepare(source: source)
            print("output: \(engine.outputSize)")
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("studiorecorder-selftest")
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var failed = false
            for take in 1...2 {
                let url = folder.appendingPathComponent("take\(take).mp4")
                let start = Date()
                try await engine.startTake(to: url)
                let latency = Date().timeIntervalSince(start)
                try await Task.sleep(for: .seconds(2))
                try await engine.stopTake()
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration).seconds
                let track = try await asset.loadTracks(withMediaType: .video).first
                let size = try await track?.load(.naturalSize) ?? .zero
                let codec = try await track?.load(.formatDescriptions).first.map {
                    CMFormatDescriptionGetMediaSubType($0)
                }
                let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                let ok = duration > 1.5 && size == engine.outputSize
                failed = failed || !ok
                print(String(format: "take %d: %@ start %.0f ms, %.2f s, %@, codec %@, %d KB",
                             take, ok ? "OK" : "FAIL", latency * 1000, duration, "\(size)",
                             codec.map(fourCC) ?? "-", bytes / 1024))
                try await Task.sleep(for: .milliseconds(500))
            }
            await engine.teardown()
            print("files: \(folder.path)")
            return failed ? 1 : 0
        } catch {
            print("FAIL \(error.localizedDescription)")
            return 1
        }
    }

    private static func fourCC(_ value: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
