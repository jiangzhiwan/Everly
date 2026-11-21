import CommonCrypto
import CryptoKit
import Foundation
import Security

// P01 fixture. Run with xcrun --sdk macosx swift Tools/BackupFeasibilityCheck.swift.
private enum ProbeError: Error { case random, derivation(Int32), invariant(String) }

private struct SampleRecord: Codable, Equatable {
    let id: String
    let name: String
    let updatedAt: Int
}

private func fixtureSalt() throws -> Data {
    let length = 16
    var salt = [UInt8](repeating: 0, count: length)
    let status = try salt.withUnsafeMutableBytes { bytes in
        guard let address = bytes.baseAddress else { throw ProbeError.random }
        return SecRandomCopyBytes(kSecRandomDefault, length, address)
    }
    guard status == errSecSuccess else { throw ProbeError.random }
    return Data(salt)
}

private func fixtureKey(password: String, salt: Data) throws -> SymmetricKey {
    let keyBytes = 32
    // Exercise this work factor on the Mac host. Product parameters require device measurements.
    let rounds: UInt32 = 600_000
    var derived = [UInt8](repeating: 0, count: keyBytes)
    let status = password.withCString { characters in
        salt.withUnsafeBytes { bytes in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), characters, password.utf8.count,
                bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &derived, keyBytes
            )
        }
    }
    guard status == kCCSuccess else { throw ProbeError.derivation(status) }
    return SymmetricKey(data: derived)
}

private func open(
    _ box: AES.GCM.SealedBox, key: SymmetricKey, header: Data
) throws -> [SampleRecord] {
    let payload = try AES.GCM.open(box, using: key, authenticating: header)
    return try JSONDecoder().decode([SampleRecord].self, from: payload)
}

private func rejects(_ operation: () throws -> [SampleRecord]) throws {
    do {
        _ = try operation()
    } catch CryptoKitError.authenticationFailure {
        return
    }
    throw ProbeError.invariant("Expected authentication failure")
}

private func merge(
    _ incoming: [SampleRecord], into local: [String: SampleRecord]
) -> (records: [String: SampleRecord], conflicts: Set<String>) {
    var result = local
    var conflicts: Set<String> = []
    for record in incoming {
        if let existing = result[record.id] {
            if record.updatedAt < existing.updatedAt { continue }
            if record.updatedAt == existing.updatedAt {
                if record != existing { conflicts.insert(record.id) }
                continue
            }
        }
        result[record.id] = record
    }
    return (result, conflicts)
}

private func run() throws {
    let start = ContinuousClock.now
    let salt = try fixtureSalt()
    let key = try fixtureKey(password: "sample-passphrase", salt: salt)
    let derivation = start.duration(to: .now)
    let header = Data([1]) + salt
    let incoming = [
        SampleRecord(id: "updated", name: "Shared name", updatedAt: 200),
        SampleRecord(id: "new-id", name: "Shared name", updatedAt: 200),
        SampleRecord(id: "conflict", name: "Remote", updatedAt: 100),
        SampleRecord(id: "stale", name: "Remote", updatedAt: 50)
    ]
    let payload = try JSONEncoder().encode(incoming)
    let sealed = try AES.GCM.seal(payload, using: key, authenticating: header)
    let reconstructed = try AES.GCM.SealedBox(nonce: sealed.nonce, ciphertext: sealed.ciphertext, tag: sealed.tag)
    let authenticated = try open(reconstructed, key: key, header: header)
    guard authenticated == incoming else { throw ProbeError.invariant("Authenticated round trip changed records") }

    let wrongKey = try fixtureKey(password: "different-passphrase", salt: salt)
    try rejects { try open(reconstructed, key: wrongKey, header: header) }
    try rejects { try open(reconstructed, key: key, header: Data([2]) + salt) }
    var corrupted = reconstructed.ciphertext
    guard let firstByte = corrupted.first else { throw ProbeError.invariant("Empty ciphertext") }
    corrupted[corrupted.startIndex] = firstByte ^ 1
    let modified = try AES.GCM.SealedBox(nonce: reconstructed.nonce, ciphertext: corrupted, tag: reconstructed.tag)
    try rejects { try open(modified, key: key, header: header) }

    let local = Dictionary(uniqueKeysWithValues: ["updated", "conflict", "stale"].map {
        ($0, SampleRecord(id: $0, name: "Local", updatedAt: 100))
    })
    let merged = merge(authenticated, into: local)
    let repeated = merge(authenticated, into: merged.records)
    guard merged.records.count == 4,
          merged.records["updated"] == incoming[0], merged.records["new-id"] == incoming[1],
          merged.records["conflict"] == local["conflict"], merged.records["stale"] == local["stale"],
          merged.conflicts == ["conflict"],
          repeated.records == merged.records, repeated.conflicts == merged.conflicts else {
        throw ProbeError.invariant("Stable ID merge failed")
    }
    print("Backup feasibility passed. PBKDF2 sample derivation: \(derivation).")
}

try run()
