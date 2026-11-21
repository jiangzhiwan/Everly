import AVFoundation
import Foundation

private enum FixtureError: Error {
    case audioFormat, render(AVAudioEngineManualRenderingStatus), invalidArguments, assertion(String)
}

private enum Fixture {
    static let sampleRate = 16_000.0
    static let frameLength = 320
}

private struct PauseDetector {
    enum Event: Equatable { case started, ended }

    private var activeFrames = 0
    private var quietFrames = 0
    private var speaking = false
    private let startFrames = 4
    private let endFrames = 24
    private let gateDB = -47.0

    mutating func ingest(levelDB: Double) -> Event? {
        let isActive = levelDB >= gateDB
        if speaking {
            quietFrames = isActive ? 0 : quietFrames + 1
            guard quietFrames == endFrames else { return nil }
            speaking = false
            activeFrames = 0
            return .ended
        }
        activeFrames = isActive ? activeFrames + 1 : 0
        guard activeFrames == startFrames else { return nil }
        speaking = true
        quietFrames = 0
        return .started
    }
}

private func loadSpeech(path: String) throws -> [Float] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
    guard file.processingFormat.sampleRate == Fixture.sampleRate, file.processingFormat.channelCount == 1,
          (1...Int64(Fixture.sampleRate * 10)).contains(file.length),
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw FixtureError.audioFormat
    }
    try file.read(into: buffer)
    guard let channel = buffer.floatChannelData?.pointee else { throw FixtureError.audioFormat }
    let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    let trimLevel: Float = 0.004
    guard let first = samples.firstIndex(where: { abs($0) >= trimLevel }),
          let last = samples.lastIndex(where: { abs($0) >= trimLevel }) else { throw FixtureError.audioFormat }
    return Array(samples[first...last])
}

private func render(first: [Float], second: [Float], addsNoise: Bool) throws {
    let frameLength = Fixture.frameLength
    let leadingQuietFrames = 20
    let pauseFrames = 40
    let firstStart = leadingQuietFrames * frameLength
    let firstEnd = firstStart + first.count
    let secondStart = firstEnd + pauseFrames * frameLength
    let secondEnd = secondStart + second.count
    let sampleCount = ((secondEnd + pauseFrames * frameLength) / frameLength + 1) * frameLength
    let samples = (0..<sampleCount).map { index -> Float in
        // Repeatable quiet background plus one loud frame before each utterance.
        let noise = addsNoise ? Float(sin(Double(index) * 0.31) * 0.003) : 0
        if (firstStart..<firstEnd).contains(index) { return first[index - firstStart] + noise }
        if (secondStart..<secondEnd).contains(index) { return second[index - secondStart] + noise }
        if addsNoise,
           (index / frameLength == 3 || index / frameLength == firstEnd / frameLength + 28) {
            return Float(sin(Double(index) * 0.45) * 0.2)
        }
        return noise
    }
    guard let format = AVAudioFormat(standardFormatWithSampleRate: Fixture.sampleRate, channels: 1),
          let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)),
          let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameLength)),
          let channel = input.floatChannelData?.pointee else { throw FixtureError.audioFormat }
    input.frameLength = AVAudioFrameCount(sampleCount)
    try samples.withUnsafeBufferPointer { buffer in
        guard let start = buffer.baseAddress else { throw FixtureError.audioFormat }
        channel.update(from: start, count: buffer.count)
    }

    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: AVAudioFrameCount(frameLength))
    try engine.start()
    player.scheduleBuffer(input)
    player.play()
    defer { player.stop(); engine.stop() }

    var detector = PauseDetector()
    var events: [(event: PauseDetector.Event, samples: Int)] = []
    for end in stride(from: frameLength, through: sampleCount, by: frameLength) {
        let status = try engine.renderOffline(AVAudioFrameCount(frameLength), to: output)
        guard status == .success else { throw FixtureError.render(status) }
        guard output.frameLength == frameLength,
              let rendered = output.floatChannelData?.pointee else { throw FixtureError.audioFormat }
        let energy = (0..<frameLength).reduce(0.0) { sum, index in
            let sample = Double(rendered[index])
            return sum + sample * sample
        }
        let db = 10 * log10(max(energy / Double(frameLength), 1e-12))
        if let event = detector.ingest(levelDB: db) { events.append((event, end)) }
    }
    guard events.map(\.event) == [.started, .ended, .started, .ended] else {
        throw FixtureError.assertion("Unexpected event sequence: \(events.map(\.event))")
    }
    let onset = [events[0].samples - firstStart, events[2].samples - secondStart].map(milliseconds)
    let endpoint = [events[1].samples - firstEnd, events[3].samples - secondEnd].map(milliseconds)
    guard onset.allSatisfy({ (60...300).contains($0) }),
          endpoint.allSatisfy({ (350...550).contains($0) }) else {
        throw FixtureError.assertion("Unexpected detection window: \(onset), \(endpoint)")
    }
    print("\(addsNoise ? "Noise and transients" : "Quiet"): onset \(onset) ms, end \(endpoint) ms")
}

private func milliseconds(_ samples: Int) -> Int {
    Int(Double(samples) / Fixture.sampleRate * 1_000)
}

guard CommandLine.arguments.count == 3 else { throw FixtureError.invalidArguments }
let first = try loadSpeech(path: CommandLine.arguments[1])
let second = try loadSpeech(path: CommandLine.arguments[2])
try render(first: first, second: second, addsNoise: false)
try render(first: first, second: second, addsNoise: true)
