import AVFoundation
import Foundation

@MainActor
final class SystemVoiceRecorder: NSObject, VoiceRecording {
    private enum RecordingLimits {
        static let maximumBytes = 25 * 1_024 * 1_024
        static let minimumDuration: TimeInterval = 0.25
    }

    private let fileManager: FileManager
    private let temporaryDirectory: URL
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?

    init(fileManager: FileManager = .default, temporaryDirectory: URL? = nil) {
        self.fileManager = fileManager
        self.temporaryDirectory = temporaryDirectory ?? fileManager.temporaryDirectory
        super.init()
    }

    var isRecording: Bool { recorder?.isRecording == true }

    func start() throws {
        cancel()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker])
            try session.setActive(true)
            let url = temporaryDirectory.appendingPathComponent("EverlyRecording-\(UUID().uuidString).m4a")
            recordingURL = url
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.prepareToRecord()
            guard recorder.record() else {
                throw EverlyError.audioRecordingFailed
            }
            self.recorder = recorder
        } catch let error as EverlyError {
            cancel()
            throw error
        } catch {
            cancel()
            throw EverlyError.audioRecordingFailed
        }
    }

    func finish() async throws -> RecordedVoice {
        guard let recorder, let recordingURL, recorder.isRecording else {
            throw EverlyError.audioRecordingFailed
        }
        let duration = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        self.recordingURL = nil
        defer {
            try? fileManager.removeItem(at: recordingURL)
            deactivateSession()
        }

        guard duration >= RecordingLimits.minimumDuration else {
            throw EverlyError.audioRecordingTooShort
        }
        do {
            let data = try await Self.readRecordingData(at: recordingURL)
            try Task.checkCancellation()
            guard !data.isEmpty, data.count <= RecordingLimits.maximumBytes else {
                throw EverlyError.audioRecordingTooLarge
            }
            return RecordedVoice(
                data: data,
                mimeType: "audio/mp4",
                fileExtension: "m4a",
                duration: duration
            )
        } catch let error as EverlyError {
            throw error
        } catch {
            throw EverlyError.audioRecordingFailed
        }
    }

    func cancel() {
        recorder?.stop()
        recorder = nil
        if let recordingURL {
            try? fileManager.removeItem(at: recordingURL)
        }
        recordingURL = nil
        deactivateSession()
    }

    deinit {
        recorder?.stop()
        if let recordingURL {
            try? fileManager.removeItem(at: recordingURL)
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated private static func readRecordingData(at url: URL) async throws -> Data {
        try Data(contentsOf: url, options: .mappedIfSafe)
    }
}
