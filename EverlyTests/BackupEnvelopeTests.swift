import Foundation
import XCTest
@testable import Everly

final class BackupEnvelopeTests: XCTestCase {
    private let password = "模拟器备份🔒"
    private let headerBytes = 30
    private let frameOverhead = 32

    func testMultipleFramesRoundTripAndRepeatedExportUsesFreshSalt() throws {
        try withTestFile { url in
            let parts = [Data(repeating: 0x9F, count: BackupEnvelope.maximumFrameBytes), Data("Fixture".utf8)]
            let first = try seal(parts, at: url)
            XCTAssertEqual(try open(url, password: password), parts)
            let second = try seal(parts, at: url)
            XCTAssertNotEqual(first.prefix(headerBytes), second.prefix(headerBytes))
            XCTAssertEqual(try open(url, password: password), parts)
        }
    }

    func testRejectsWrongPasswordTamperingReorderingAndIncompleteArchive() throws {
        try withTestFile { url in
            let original = try seal([Data([1, 2]), Data([3, 4])], at: url)
            XCTAssertThrowsError(try open(url, password: "wrong")) {
                XCTAssertEqual($0 as? BackupEnvelope.Failure, .authenticationFailed)
            }

            var tampered = original
            tampered[headerBytes + 16] ^= 1
            try tampered.write(to: url)
            XCTAssertThrowsError(try open(url, password: password)) {
                XCTAssertEqual($0 as? BackupEnvelope.Failure, .authenticationFailed)
            }

            let frameBytes = frameOverhead + 2
            let firstEnd = headerBytes + frameBytes
            let secondEnd = firstEnd + frameBytes
            let reordered = original.prefix(headerBytes) + original[firstEnd..<secondEnd]
                + original[headerBytes..<firstEnd] + original.suffix(from: secondEnd)
            try reordered.write(to: url)
            XCTAssertThrowsError(try open(url, password: password)) {
                XCTAssertEqual($0 as? BackupEnvelope.Failure, .authenticationFailed)
            }

            try original.prefix(secondEnd).write(to: url)
            XCTAssertThrowsError(try open(url, password: password)) {
                XCTAssertEqual($0 as? BackupEnvelope.Failure, .malformedArchive)
            }

            try (original + Data([0])).write(to: url)
            XCTAssertThrowsError(try open(url, password: password)) {
                XCTAssertEqual($0 as? BackupEnvelope.Failure, .malformedArchive)
            }
        }
    }

    func testRejectsUnsupportedVersionWorkFactorAndFrameSize() throws {
        try withTestFile { url in
            let original = try seal([Data([1])], at: url)
            var invalidVersion = original
            invalidVersion[9] = 2
            try invalidVersion.write(to: url)
            XCTAssertThrowsError(try open(url, password: password)) {
                XCTAssertEqual($0 as? BackupEnvelope.Failure, .unsupportedVersion)
            }

            var invalidRounds = original
            invalidRounds[10] = 255
            try invalidRounds.write(to: url)
            XCTAssertThrowsError(try open(url, password: password)) {
                XCTAssertEqual($0 as? BackupEnvelope.Failure, .malformedArchive)
            }

            var invalidLength = original
            invalidLength[headerBytes] = 255
            try invalidLength.write(to: url)
            XCTAssertThrowsError(try open(url, password: password)) {
                XCTAssertEqual($0 as? BackupEnvelope.Failure, .capacityExceeded)
            }
        }
    }

    private func withTestFile(_ block: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) } // Temporary test artifact.
        try block(url)
    }

    private func seal(_ frames: [Data], at url: URL) throws -> Data {
        try Data().write(to: url)
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() } // Test handle cleanup.
            var writer = try BackupEnvelope.Writer(file: handle, password: password)
            for frame in frames { try writer.writeFrame(frame) }
            try writer.finish()
        }
        return try Data(contentsOf: url)
    }

    private func open(_ url: URL, password: String) throws -> [Data] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() } // Test handle cleanup.
        var reader = try BackupEnvelope.Reader(file: handle, password: password)
        var frames: [Data] = []
        while let frame = try reader.readFrame() { frames.append(frame) }
        return frames
    }
}
