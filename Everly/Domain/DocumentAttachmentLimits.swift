import Foundation

/// Shared by local storage and document import, before parsing or model calls.
enum DocumentAttachmentLimits {
    static let originalsDirectory = "Files"
    static let maximumBytes = 25 * 1_024 * 1_024
    static let maximumPerMessage = 4

    /// Accept only generated original-file names, never a provider URL or an alternate media directory.
    static func isOriginalPath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2, components[0] == originalsDirectory else { return false }
        let filename = components[1].split(separator: ".", omittingEmptySubsequences: false)
        guard filename.count == 2, UUID(uuidString: String(filename[0])) != nil else { return false }
        let fileExtension = filename[1]
        return !fileExtension.isEmpty && fileExtension.utf8.count <= 16
            && fileExtension.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}
