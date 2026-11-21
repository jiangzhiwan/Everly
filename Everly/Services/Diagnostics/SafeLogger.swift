import OSLog

protocol AppLogging: Sendable {
    func info(_ message: String)
    func error(_ message: String)
}

/// Accepts only developer-authored messages; user and provider payloads stay out of logs.
struct SafeLogger: AppLogging {
    private let logger: Logger

    init(category: String) {
        logger = Logger(subsystem: "com.everlyai.everly", category: category)
    }

    func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
    }
}

struct NullLogger: AppLogging {
    func info(_ message: String) { }
    func error(_ message: String) { }
}
