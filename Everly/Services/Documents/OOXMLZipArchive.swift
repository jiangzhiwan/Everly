import Compression
import Foundation

/// A bounded, read-only ZIP reader for OOXML containers (docx/xlsx/pptx).
/// Office documents are ZIP archives and system frameworks provide no archive
/// reader, so this parses the central directory directly and inflates members
/// with the Compression framework (COMPRESSION_ZLIB is raw DEFLATE, matching
/// ZIP method 8). Untrusted input is rejected on encrypted entries, path
/// traversal, zip64 fields, unexpected methods and unbounded expansion.
struct OOXMLZipArchive {
    private enum Layout {
        static let eocdSignature = [0x50, 0x4B, 0x05, 0x06]
        static let centralSignature: UInt32 = 0x0201_4B50
        static let localSignature: UInt32 = 0x0403_4B50
        static let eocdSize = 22
        static let centralHeaderSize = 46
        static let localHeaderSize = 30
    }

    private enum Limits {
        static let maximumEntries = DocumentExtractionLimits.maximumOfficeMembers
        static let maximumMemberBytes = DocumentExtractionLimits.maximumOfficeMemberBytes
        static let maximumNameBytes = 1_024
        static let maximumCommentBytes = 65_536
    }

    /// One central-directory file entry with its resolved data location.
    struct Member: Equatable, Sendable {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let dataOffset: Int
    }

    private let bytes: [UInt8]
    private let membersByName: [String: Member]
    private let membersInOrder: [Member]

    private init(bytes: [UInt8], members: [Member]) {
        self.bytes = bytes
        self.membersInOrder = members
        self.membersByName = Dictionary(members.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Content-signature helper for import validation: the data must parse as
    /// a bounded ZIP archive that actually contains the format marker member.
    static func hasMember(_ data: Data, named name: String) -> Bool {
        guard let archive = try? parse(data) else { return false }
        return archive.containsMember(named: name)
    }

    /// Parses the archive or throws `DocumentParsingError.invalidOOXML`.
    static func parse(_ data: Data) throws -> OOXMLZipArchive {
        guard !data.isEmpty, data.count <= DocumentAttachmentLimits.maximumBytes else {
            throw DocumentParsingError.invalidOOXML
        }
        let bytes = [UInt8](data)
        let eocdOffset = try endOfCentralDirectoryOffset(in: bytes)
        let entryCount = Int(try scalar16(bytes, at: eocdOffset + 10))
        let directorySize = Int(try scalar32(bytes, at: eocdOffset + 12))
        let directoryOffset = Int(try scalar32(bytes, at: eocdOffset + 16))
        let commentLength = Int(try scalar16(bytes, at: eocdOffset + 20))
        // zip64 fields are placeholders; the 25 MiB import cap keeps archives small.
        guard entryCount != 0xFFFF, directoryOffset != 0xFFFF_FFFF else {
            throw DocumentParsingError.invalidOOXML
        }
        guard entryCount <= Limits.maximumEntries else { throw DocumentParsingError.structureLimitExceeded }
        guard eocdOffset + Layout.eocdSize + commentLength <= bytes.count else {
            throw DocumentParsingError.invalidOOXML
        }

        var members: [Member] = []
        var cursor = directoryOffset
        for _ in 0..<entryCount {
            try Task.checkCancellation()
            guard try scalar32(bytes, at: cursor) == Layout.centralSignature else {
                throw DocumentParsingError.invalidOOXML
            }
            let flags = try scalar16(bytes, at: cursor + 8)
            let method = try scalar16(bytes, at: cursor + 10)
            let compressedSize = Int(try scalar32(bytes, at: cursor + 20))
            let uncompressedSize = Int(try scalar32(bytes, at: cursor + 24))
            let nameLength = Int(try scalar16(bytes, at: cursor + 28))
            let extraLength = Int(try scalar16(bytes, at: cursor + 30))
            let commentLength = Int(try scalar16(bytes, at: cursor + 32))
            let localOffset = Int(try scalar32(bytes, at: cursor + 42))

            guard flags & 0x0001 == 0 else { throw DocumentParsingError.invalidOOXML } // encrypted entry
            guard method == 0 || method == 8 else { throw DocumentParsingError.invalidOOXML }
            guard uncompressedSize != 0xFFFF_FFFF, compressedSize != 0xFFFF_FFFF,
                  localOffset != 0xFFFF_FFFF else { throw DocumentParsingError.invalidOOXML }
            guard uncompressedSize <= Limits.maximumMemberBytes else {
                throw DocumentParsingError.structureLimitExceeded
            }
            guard nameLength > 0, nameLength <= Limits.maximumNameBytes else {
                throw DocumentParsingError.invalidOOXML
            }

            let nameStart = cursor + Layout.centralHeaderSize
            let nameEnd = nameStart + nameLength
            guard nameEnd + extraLength + commentLength <= bytes.count else {
                throw DocumentParsingError.invalidOOXML
            }
            let name = try validatedName(Data(bytes[nameStart..<nameEnd]))
            let dataOffset = try localDataOffset(bytes: bytes, localOffset: localOffset)
            guard dataOffset + compressedSize <= bytes.count else { throw DocumentParsingError.invalidOOXML }

            members.append(Member(
                name: name, method: method,
                compressedSize: compressedSize, uncompressedSize: uncompressedSize,
                dataOffset: dataOffset
            ))
            cursor = nameEnd + extraLength + commentLength
        }
        _ = directorySize // informational only; entry count drives the walk
        return OOXMLZipArchive(bytes: bytes, members: members)
    }

    func containsMember(named name: String) -> Bool {
        membersByName[name] != nil
    }

    func member(named name: String) -> Member? {
        membersByName[name]
    }

    /// Inflates one member within its declared size; failures never leak content.
    func contents(of member: Member) throws -> Data {
        try Task.checkCancellation()
        guard member.uncompressedSize <= Limits.maximumMemberBytes,
              member.dataOffset >= 0, member.compressedSize >= 0,
              member.dataOffset + member.compressedSize <= bytes.count else {
            throw DocumentParsingError.invalidOOXML
        }
        let source = bytes[member.dataOffset..<(member.dataOffset + member.compressedSize)]
        switch member.method {
        case 0:
            guard source.count == member.uncompressedSize else { throw DocumentParsingError.invalidOOXML }
            return Data(source)
        case 8:
            guard member.uncompressedSize > 0 else { return Data() }
            var destination = [UInt8](repeating: 0, count: member.uncompressedSize)
            let written = source.withUnsafeBufferPointer { sourceBuffer in
                destination.withUnsafeMutableBufferPointer { destinationBuffer in
                    compression_decode_buffer(
                        destinationBuffer.baseAddress!, destinationBuffer.count,
                        sourceBuffer.baseAddress!, sourceBuffer.count,
                        nil, COMPRESSION_ZLIB
                    )
                }
            }
            guard written == member.uncompressedSize else { throw DocumentParsingError.invalidOOXML }
            return Data(destination)
        default:
            throw DocumentParsingError.invalidOOXML
        }
    }

    // MARK: - Byte layout

    /// Scans backwards over the comment area for the end-of-central-directory record.
    private static func endOfCentralDirectoryOffset(in bytes: [UInt8]) throws -> Int {
        guard bytes.count >= Layout.eocdSize else { throw DocumentParsingError.invalidOOXML }
        let searchStart = max(0, bytes.count - Layout.eocdSize - Limits.maximumCommentBytes)
        var index = bytes.count - Layout.eocdSize
        while index >= searchStart {
            if bytes[index] == Layout.eocdSignature[0],
               bytes[index + 1] == Layout.eocdSignature[1],
               bytes[index + 2] == Layout.eocdSignature[2],
               bytes[index + 3] == Layout.eocdSignature[3] {
                return index
            }
            index -= 1
        }
        throw DocumentParsingError.invalidOOXML
    }

    private static func localDataOffset(bytes: [UInt8], localOffset: Int) throws -> Int {
        guard localOffset >= 0, localOffset + Layout.localHeaderSize <= bytes.count,
              try scalar32(bytes, at: localOffset) == Layout.localSignature else {
            throw DocumentParsingError.invalidOOXML
        }
        let nameLength = Int(try scalar16(bytes, at: localOffset + 26))
        let extraLength = Int(try scalar16(bytes, at: localOffset + 28))
        return localOffset + Layout.localHeaderSize + nameLength + extraLength
    }

    /// OOXML members live in fixed logical paths; reject absolute paths,
    /// traversal components and separators that are not part of that shape.
    private static func validatedName(_ data: Data) throws -> String {
        guard let name = String(data: data, encoding: .utf8),
              name.utf8.count <= Limits.maximumNameBytes,
              !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0"),
              name.split(separator: "/").allSatisfy({ $0 != ".." && $0 != "." }),
              !name.hasSuffix("/") else {
            throw DocumentParsingError.invalidOOXML
        }
        return name
    }

    private static func scalar16(_ bytes: [UInt8], at offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { throw DocumentParsingError.invalidOOXML }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func scalar32(_ bytes: [UInt8], at offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { throw DocumentParsingError.invalidOOXML }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
