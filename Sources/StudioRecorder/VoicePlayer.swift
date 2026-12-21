import AVFoundation
import StudioRecorderCore

/// Plays the voice-over of a line during its take, to the headphones only:
/// takes record no audio.
@MainActor
final class VoicePlayer {
    private var files: [String: URL] = [:]
    private var loading: Set<String> = []
    private var players: [AVAudioPlayer] = []

    /// Download the clips of LINES ahead of their takes.
    func prefetch(_ lines: [LinePlan]) {
        let bridge = Bridge.current()
        for media in lines.flatMap({ $0.sentences.compactMap(\.mediaID) })
        where files[media] == nil && !loading.contains(media) {
            loading.insert(media)
            Task {
                if let url = try? await bridge.download(media: media, into: Folders.voiceCache) {
                    files[media] = url
                }
                loading.remove(media)
            }
        }
    }

    func play(_ line: LinePlan) {
        stop()
        for sentence in line.sentences {
            guard let media = sentence.mediaID, let url = files[media],
                  let player = try? AVAudioPlayer(contentsOf: url)
            else { continue }
            player.prepareToPlay()
            players.append(player)
            player.play(atTime: player.deviceCurrentTime + max(sentence.startS, 0))
        }
    }

    func stop() {
        players.forEach { $0.stop() }
        players = []
    }
}
