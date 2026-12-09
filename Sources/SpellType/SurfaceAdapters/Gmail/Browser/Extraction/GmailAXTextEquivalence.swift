import Foundation

enum GmailAXTextEquivalence {
    private static let regularSpace = Unicode.Scalar(" ")

    /// Host-comparison-only normalization for Gmail AX projections.
    ///
    /// This must never be published as editable-buffer truth. Product and
    /// suggestion contracts carry the exact host draft; this helper exists
    /// only to compare alternate AX representations of that same structure.
    static func normalizedForStructuralComparison(
        _ text: String
    ) -> String {
        let normalized = normalizedGmailVisualWhitespace(text)
        var result = String()
        result.reserveCapacity(normalized.count)
        for scalar in normalized.unicodeScalars {
            if CharacterSet.whitespaces.contains(scalar), !CharacterSet.newlines.contains(scalar) {
                result.unicodeScalars.append(regularSpace)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static func canonicalForTrailingAXWhitespaceComparison(_ text: String) -> String {
        let normalized = normalizedGmailVisualWhitespace(text)
        var end = normalized.endIndex
        while end > normalized.startIndex {
            let previous = normalized.index(before: end)
            guard normalized[previous].isWhitespace else { break }
            end = previous
        }
        return String(normalized[..<end])
    }

    static func trailingAXWhitespaceEquivalent(_ lhs: String, _ rhs: String) -> Bool {
        canonicalForTrailingAXWhitespaceComparison(lhs) == canonicalForTrailingAXWhitespaceComparison(rhs)
    }

    static func differsOnlyByTrailingAXWhitespace(_ lhs: String, _ rhs: String) -> Bool {
        lhs != rhs && trailingAXWhitespaceEquivalent(lhs, rhs)
    }

    static func isTrailingAXWhitespaceOnly(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return normalizedGmailVisualWhitespace(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private static func normalizedGmailVisualWhitespace(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .replacingOccurrences(of: "\u{202f}", with: " ")
            .replacingOccurrences(of: "\u{2007}", with: " ")
    }
}
