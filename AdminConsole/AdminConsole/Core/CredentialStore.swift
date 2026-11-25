import Foundation

/// Credentials for the ops console. Stored in a local JSON file with 0600
/// permissions — never in Keychain, never committed to git.
struct Credentials: Codable, Equatable {
    var projectRef: String = "ffkzzrzxfsquvjrvdkll"
    var projectURL: String = "https://ffkzzrzxfsquvjrvdkll.supabase.co"
    var serviceRoleKey: String = ""
    var managementToken: String = ""

    var normalizedProjectURL: URL? {
        URL(string: projectURL.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var isValid: Bool {
        !projectRef.trimmingCharacters(in: .whitespaces).isEmpty
            && normalizedProjectURL != nil
            && !serviceRoleKey.trimmingCharacters(in: .whitespaces).isEmpty
            && !managementToken.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// Loads and persists the credential file under
/// `~/Library/Application Support/EverlyOps/config.json`.
@MainActor
final class CredentialStore: ObservableObject {
    static let shared = CredentialStore()

    @Published var credentials: Credentials?
    @Published var lastError: String?

    private let folder: URL
    private let fileURL: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = support.appendingPathComponent("EverlyOps", isDirectory: true)
        fileURL = folder.appendingPathComponent("config.json")
        credentials = Self.read(from: fileURL)
    }

    /// Persist credentials with owner-only file permissions.
    func save(_ credentials: Credentials) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(credentials)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: [.atomic])
        // chmod 0600 so only the current user can read the secrets.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        self.credentials = credentials
        lastError = nil
    }

    /// Forget credentials on disk and in memory.
    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        credentials = nil
    }

    private static func read(from url: URL) -> Credentials? {
        guard let data = try? Data(contentsOf: url),
              let credentials = try? JSONDecoder().decode(Credentials.self, from: data),
              credentials.isValid || (!credentials.serviceRoleKey.isEmpty)
        else { return nil }
        return credentials
    }
}
