import Foundation

/// Holds only a short lookback and one utterance. The caller owns this value
/// on the capture queue and encodes finished PCM away from the audio callback.
struct VoiceTurnSegmenter {
    enum Event: Equatable, Sendable {
        case started
        case finished(VoiceUtterance)
    }

    private enum Limits {
        static let windowSeconds = 0.020
        static let lookbackWindows = 8
        static let onsetWindows = 4
        static let silenceWindows = 24
        static let maximumUtteranceSeconds = 24
        static let envelopeDBFS = -47.0
        static let gatePower = pow(10.0, envelopeDBFS / 10.0)
    }

    private let sampleRate: Int
    private let windowSize: Int
    private let maximumWindows: Int
    private var frame: [Int16] = []
    private var energy = 0.0
    private var lookback: [[Int16]] = []
    private var utterance: [Int16] = []
    private var loudWindows = 0
    private var silentWindows = 0
    private var speakingWindows = 0
    private var waitsForSilence = false

    init?(sampleRate: Double) {
        guard sampleRate.isFinite, (8_000...96_000).contains(sampleRate) else { return nil }
        self.sampleRate = Int(sampleRate.rounded())
        windowSize = Int((sampleRate * Limits.windowSeconds).rounded())
        maximumWindows = Int(Double(Limits.maximumUtteranceSeconds) / Limits.windowSeconds)
        frame.reserveCapacity(windowSize)
    }

    mutating func ingest(_ samples: UnsafeBufferPointer<Float>, emit: (Event) -> Void) {
        for sample in samples {
            let clamped = sample.isFinite ? min(1, max(-1, sample)) : 0
            let value = Double(clamped)
            energy += value * value
            frame.append(Int16((value * Double(Int16.max)).rounded()))
            if frame.count == windowSize {
                if let event = finishWindow() { emit(event) }
                frame.removeAll(keepingCapacity: true)
                energy = 0
            }
        }
    }

    private mutating func finishWindow() -> Event? {
        let currentPower = energy / Double(windowSize)
        let loud = currentPower >= Limits.gatePower
        if waitsForSilence {
            silentWindows = loud ? 0 : silentWindows + 1
            if silentWindows >= Limits.silenceWindows {
                waitsForSilence = false
                silentWindows = 0
            }
            return nil
        }
        if speakingWindows > 0 {
            utterance.append(contentsOf: frame)
            speakingWindows += 1
            silentWindows = loud ? 0 : silentWindows + 1
            let hasPause = silentWindows >= Limits.silenceWindows
            guard hasPause || speakingWindows >= maximumWindows else { return nil }
            if hasPause {
                let trailingSilenceToKeep = 4
                utterance.removeLast(max(0, silentWindows - trailingSilenceToKeep) * windowSize)
            }
            let completed = VoiceUtterance(samples: utterance, sampleRate: sampleRate)
            utterance = []
            speakingWindows = 0
            silentWindows = 0
            waitsForSilence = !hasPause
            return .finished(completed)
        }
        lookback.append(frame)
        if lookback.count > Limits.lookbackWindows { lookback.removeFirst() }
        loudWindows = loud ? loudWindows + 1 : 0
        guard loudWindows >= Limits.onsetWindows else { return nil }
        utterance.reserveCapacity(maximumWindows * windowSize)
        lookback.forEach { utterance.append(contentsOf: $0) }
        speakingWindows = lookback.count
        lookback.removeAll(keepingCapacity: true)
        loudWindows = 0
        return .started
    }
}

struct VoiceUtterance: Equatable, Sendable {
    let samples: [Int16]
    let sampleRate: Int

    /// Produces mono PCM16 WAV accepted by the existing speech transcription adapter.
    func recording() throws -> RecordedVoice {
        guard !samples.isEmpty, (8_000...96_000).contains(sampleRate), samples.count <= sampleRate * 25 else {
            throw EverlyError.invalidAudioData
        }
        let payloadBytes = UInt32(samples.count * MemoryLayout<Int16>.size)
        var wav = Data()
        wav.reserveCapacity(44 + Int(payloadBytes))

        func appendLE(_ value: some FixedWidthInteger) {
            var storage = value.littleEndian
            withUnsafeBytes(of: &storage) { wav.append(contentsOf: $0) }
        }

        wav.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36) + payloadBytes)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(UInt32(16)) // PCM format chunk length.
        appendLE(UInt16(1)) // PCM.
        appendLE(UInt16(1)) // Mono.
        appendLE(UInt32(sampleRate))
        appendLE(UInt32(sampleRate * 2))
        appendLE(UInt16(2)) // Frame size.
        appendLE(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        appendLE(payloadBytes)
        if Int16(littleEndian: 1) == 1 {
            samples.withUnsafeBytes { wav.append(contentsOf: $0) }
        } else {
            for sample in samples { appendLE(sample) }
        }
        return RecordedVoice(
            data: wav, mimeType: "audio/wav", fileExtension: "wav",
            duration: Double(samples.count) / Double(sampleRate)
        )
    }
}
