import CommonCrypto
import CryptoKit
import Foundation
import Security

/// V1 uses independently authenticated frames and a required terminal frame.
/// Frame order, length and archive header are bound to every AES-GCM tag.
enum BackupEnvelope {
    enum Failure: Error, Equatable {
        case invalidPassword
        case unsupportedVersion
        case malformedArchive
        case authenticationFailed
        case capacityExceeded
        case cryptographyUnavailable
    }

    static let maximumFrameBytes = 1_048_576
    static let maximumFrameCount: UInt64 = 65_536
    static let maximumPayloadBytes: Int64 = 2_147_483_648
    private static let magic = Data("EVERLYBK".utf8)
    private static let version: UInt16 = 1
    private static let rounds: UInt32 = 600_000
    private static let saltBytes = 16
    private static let keyBytes = 32
    private static let nonceBytes = 12
    private static let tagBytes = 16
    private static let maximumPasswordBytes = 1_024

    /// The caller owns and closes the handle and discards incomplete output.
    struct Writer {
        private let file: FileHandle
        private let header: Data
        private let key: SymmetricKey
        private var sequence: UInt64 = 0
        private var totalBytes: Int64 = 0
        private var isFinished = false

        init(file: FileHandle, password: String) throws {
            try Task.checkCancellation()
            let salt = try randomSalt()
            header = magic + bytes(version) + bytes(rounds) + salt
            key = try derive(password: password, salt: salt)
            try Task.checkCancellation()
            self.file = file
            try file.write(contentsOf: header)
        }

        mutating func writeFrame(_ data: Data) throws {
            guard !isFinished, !data.isEmpty else { throw Failure.malformedArchive }
            try sealFrame(data)
        }

        mutating func finish() throws {
            guard !isFinished else { throw Failure.malformedArchive }
            try sealFrame(Data())
            isFinished = true
        }

        private mutating func sealFrame(_ data: Data) throws {
            try Task.checkCancellation()
            guard sequence < maximumFrameCount, data.count <= maximumFrameBytes,
                  Int64(data.count) <= maximumPayloadBytes - totalBytes else {
                throw Failure.capacityExceeded
            }
            let length = bytes(UInt32(data.count))
            let box = try AES.GCM.seal(data, using: key, authenticating: header + bytes(sequence) + length)
            // Explicitly serialize the nonce so the framing does not depend on combined layout.
            try file.write(contentsOf: length + Data(box.nonce) + box.ciphertext + box.tag)
            sequence += 1
            totalBytes += Int64(data.count)
        }
    }

    /// Consumers may stage verified frames provisionally. Use them only once
    /// a terminal frame succeeds and the payload manifest has been validated.
    struct Reader {
        private let file: FileHandle
        private let header: Data
        private let key: SymmetricKey
        private var sequence: UInt64 = 0
        private var totalBytes: Int64 = 0
        private var isFinished = false

        init(file: FileHandle, password: String) throws {
            try Task.checkCancellation()
            guard try readExactly(magic.count, from: file) == magic else { throw Failure.malformedArchive }
            let versionBytes = try readExactly(MemoryLayout<UInt16>.size, from: file)
            guard versionBytes == bytes(version) else { throw Failure.unsupportedVersion }
            let roundBytes = try readExactly(MemoryLayout<UInt32>.size, from: file)
            // V1 has a fixed work factor. Reject arbitrary costs before running the KDF.
            guard roundBytes == bytes(rounds) else { throw Failure.malformedArchive }
            let salt = try readExactly(saltBytes, from: file)
            header = magic + versionBytes + roundBytes + salt
            key = try derive(password: password, salt: salt)
            try Task.checkCancellation()
            self.file = file
        }

        mutating func readFrame() throws -> Data? {
            if isFinished { return nil }
            try Task.checkCancellation()
            let lengthBytes = try readExactly(MemoryLayout<UInt32>.size, from: file)
            let length = Int(lengthBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            guard sequence < maximumFrameCount, length <= maximumFrameBytes,
                  Int64(length) <= maximumPayloadBytes - totalBytes else {
                throw Failure.capacityExceeded
            }
            let nonce = try AES.GCM.Nonce(data: readExactly(nonceBytes, from: file))
            let ciphertext = try readExactly(length, from: file)
            let tag = try readExactly(tagBytes, from: file)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let value: Data
            do {
                value = try AES.GCM.open(box, using: key, authenticating: header + bytes(sequence) + lengthBytes)
            } catch CryptoKitError.authenticationFailure {
                throw Failure.authenticationFailed
            }
            if length == 0 {
                if let trailing = try file.read(upToCount: 1), !trailing.isEmpty {
                    throw Failure.malformedArchive
                }
                isFinished = true
                return nil
            }
            sequence += 1
            totalBytes += Int64(length)
            return value
        }
    }

    private static func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
        var bigEndian = value.bigEndian
        return withUnsafeBytes(of: &bigEndian) { Data($0) }
    }

    private static func readExactly(_ count: Int, from file: FileHandle) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let bytes = try file.read(upToCount: count - result.count), !bytes.isEmpty else {
                throw Failure.malformedArchive
            }
            result.append(bytes)
        }
        return result
    }

    private static func randomSalt() throws -> Data {
        var salt = Data(count: saltBytes)
        let result = salt.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, saltBytes, address)
        }
        guard result == errSecSuccess else { throw Failure.cryptographyUnavailable }
        return salt
    }

    private static func derive(password: String, salt: Data) throws -> SymmetricKey {
        guard (1...maximumPasswordBytes).contains(password.utf8.count) else { throw Failure.invalidPassword }
        var keyMaterial = Data(count: keyBytes)
        defer { keyMaterial.resetBytes(in: 0..<keyBytes) }
        let result = password.withCString { passwordBytes in
            salt.withUnsafeBytes { saltBuffer in
                keyMaterial.withUnsafeMutableBytes { keyBuffer in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes, password.utf8.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress, saltBytes,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                        keyBuffer.bindMemory(to: UInt8.self).baseAddress, keyBytes
                    )
                }
            }
        }
        guard result == kCCSuccess else { throw Failure.cryptographyUnavailable }
        return SymmetricKey(data: keyMaterial)
    }
}
