import Foundation

enum EmailTextCleanup {
    static func normalizedWhitespace(_ text: String) -> String {
        normalizeNewlines(text)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func normalizeNewlines(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

}
