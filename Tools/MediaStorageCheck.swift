import Foundation

@main
struct MediaStorageCheck {
    private enum CheckError: Error {
        case failed(String)
    }

    static func main() async throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            do { try fileManager.removeItem(at: directory) }
            catch { FileHandle.standardError.write(Data("Could not remove temporary media test data.\n".utf8)) }
        }
        let store = try LocalMediaStore(applicationSupportURL: directory)
        let text = Data("First line\nSecond line".utf8)
        let stored = try await store.save(text, kind: .file, fileExtension: ".TXT")
        let image = try await store.save(Data([1, 2, 3]), kind: .image, fileExtension: "jpg")
        try require(stored.relativePath.hasPrefix("Files/") && stored.relativePath.hasSuffix(".txt"), "Unexpected document path")
        try require(try await store.storageUsage(kind: .file) == Int64(text.count), "Document size")
        try require(try await store.storageUsage(kind: .image) == 3, "Image size")
        try require(try await store.storageUsage(kind: nil) == Int64(text.count) + 3, "Total size")

        let pending = try await store.stageDeletion(relativePaths: [stored.relativePath])
        let reopened = try LocalMediaStore(applicationSupportURL: directory)
        try require(try await reopened.pendingDeletionTransactions() == [pending], "Pending deletion did not survive reopen")
        try require(try await reopened.storageUsage(kind: nil) == Int64(text.count) + 3, "Staged copy counted twice")
        try await reopened.removeOrphanedFiles(keeping: [stored.relativePath, image.relativePath])
        try require(try await reopened.pendingDeletionTransactions() == [pending], "Cleanup mutated staged transaction")
        try await reopened.rollbackDeletion(pending)
        try require(try await reopened.data(for: stored.relativePath) == text, "Rollback removed referenced file")
        let nextPending = try await reopened.stageDeletion(relativePaths: [stored.relativePath])
        try await reopened.commitDeletion(nextPending)
        try require(try await reopened.storageUsage(kind: .file) == 0, "Committed file remains")
        try require(try await reopened.storageUsage(kind: .image) == 3, "Document deletion removed unrelated image")

        let external = directory.appendingPathComponent("external.txt")
        try text.write(to: external)
        let link = directory.appendingPathComponent("Media/Files/escape.txt")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: external)
        for path in ["Files/escape.txt", "Files/../external.txt", ".PendingDeletion/metadata"] {
            do {
                _ = try await reopened.data(for: path)
                throw CheckError.failed("Non-managed media was readable")
            } catch EverlyError.invalidInput { }
        }
        do {
            _ = try await reopened.stageDeletion(relativePaths: ["Files/escape.txt"])
            throw CheckError.failed("Symbolic link was accepted for deletion")
        } catch EverlyError.invalidInput { }
        try require(try Data(contentsOf: external) == text, "External file changed")
        do {
            _ = try await reopened.save(
                Data(count: DocumentAttachmentLimits.maximumBytes + 1), kind: .file, fileExtension: "txt"
            )
            throw CheckError.failed("Oversize document was accepted")
        } catch EverlyError.invalidInput { }
        print("Media storage: document accounting, transaction recovery, bounded saves, and path isolation passed.")
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        if !condition { throw CheckError.failed(description) }
    }
}
