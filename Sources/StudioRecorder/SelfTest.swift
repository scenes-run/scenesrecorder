import AppKit
import AVFoundation

/// `StudioRecorder --selftest [app name]`: records two short takes of one
/// window on one stream and checks the files. Run it from a terminal that
/// has Screen Recording access.
@MainActor
enum SelfTest {
    static func run(arguments: [String]) async -> Int32 {
        if arguments.first == "--resize" { return await resize(Array(arguments.dropFirst())) }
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
                let sound = Process()
                sound.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
                sound.arguments = ["-v", "0.3", "/System/Library/Sounds/Glass.aiff"]
                try? sound.run()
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
                let audio = try await asset.loadTracks(withMediaType: .audio).count
                print("  audio tracks: \(audio)")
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

    /// `--selftest --resize NAME WIDTHxHEIGHT`: resize a window and read its size back.
    private static func resize(_ arguments: [String]) async -> Int32 {
        guard arguments.count == 2 else { return 2 }
        let parts = arguments[1].split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2,
              let source = try? await CaptureSources.list().first(where: {
                  $0.window != nil && ($0.title + " " + $0.subtitle).localizedCaseInsensitiveContains(arguments[0])
              }),
              let window = source.window
        else {
            print("FAIL no window")
            return 1
        }
        print("before: \(window.frame)")
        do {
            try WindowSizer.resize(window, to: CGSize(width: parts[0], height: parts[1]))
        } catch {
            print("FAIL \(error.localizedDescription)")
            return 1
        }
        try? await Task.sleep(for: .milliseconds(400))
        print("after: \(WindowSizer.liveFrame(of: window.windowID) ?? .zero)")
        return 0
    }

    private static func fourCC(_ value: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
