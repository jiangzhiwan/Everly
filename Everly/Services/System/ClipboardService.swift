import UIKit

@MainActor
protocol ClipboardWriting: AnyObject {
    func write(_ text: String)
}

/// Isolates the process-wide pasteboard from feature views and view models.
@MainActor
final class SystemClipboardWriter: ClipboardWriting {
    func write(_ text: String) {
        UIPasteboard.general.string = text
    }
}
