import AVFoundation
import Foundation

@MainActor
final class SystemAudioPlayer: NSObject, AudioPlaying, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var eventHandler: (@MainActor (AudioPlaybackEvent) -> Void)?
    private(set) var playingAttachmentID: String?

    deinit {
        player?.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func play(
        data: Data,
        attachmentID: String,
        onEvent: @escaping @MainActor (AudioPlaybackEvent) -> Void
    ) throws {
        stop()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.prepareToPlay()
            guard player.play() else { throw EverlyError.audioPlaybackFailed }
            self.player = player
            playingAttachmentID = attachmentID
            eventHandler = onEvent
        } catch let error as EverlyError {
            deactivateSession()
            throw error
        } catch {
            deactivateSession()
            throw EverlyError.audioPlaybackFailed
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playingAttachmentID = nil
        eventHandler = nil
        deactivateSession()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.handleCompletion(flag ? .finished : .failed(EverlyError.audioPlaybackFailed.localizedDescription))
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            self?.handleCompletion(.failed(EverlyError.audioPlaybackFailed.localizedDescription))
        }
    }

    private func handleCompletion(_ event: AudioPlaybackEvent) {
        let handler = eventHandler
        self.player = nil
        playingAttachmentID = nil
        eventHandler = nil
        deactivateSession()
        handler?(event)
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
