import Foundation

/// RFC 3339 timestamps from provider APIs, with or without fractional seconds.
enum InternetDate {
    private static let lock = NSLock()
    nonisolated(unsafe) private static let plain = formatter([.withInternetDateTime])
    nonisolated(unsafe) private static let fractional = formatter([.withInternetDateTime, .withFractionalSeconds])

    static func parse(_ text: String) -> Date? {
        lock.withLock { plain.date(from: text) ?? fractional.date(from: text) }
    }

    private static func formatter(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }
}
