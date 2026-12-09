public enum AutocompleteBoundaryWhitespace {
    public static func isInlineBoundaryWhitespace(_ character: Character) -> Bool {
        guard character.isWhitespace else { return false }
        return character.unicodeScalars.allSatisfy { scalar in
            scalar.properties.generalCategory == .spaceSeparator
        }
    }

    public static func precedingTextOwnsBoundaryWhitespace(
        _ precedingText: String
    ) -> Bool {
        precedingText.last?.isWhitespace == true
    }

    public static func isInlineBoundaryWhitespaceOnly<S: StringProtocol>(_ value: S) -> Bool {
        !value.isEmpty && value.allSatisfy(isInlineBoundaryWhitespace)
    }

    /// Canonical display projection for a continuation at one prompt
    /// boundary. A model/user run of Unicode inline spaces becomes exactly one
    /// ASCII space when the preceding text has no boundary space, or zero when
    /// the preceding text already owns it. All compatibility and
    /// reconciliation must compare this projection rather than independently
    /// dropping whitespace from either side.
    public static func canonicalContinuation(
        _ continuation: String,
        after precedingText: String
    ) -> String {
        guard continuation.first.map(
            isInlineBoundaryWhitespace
        ) == true else {
            return continuation
        }
        var contentStart = continuation.startIndex
        while contentStart < continuation.endIndex,
              isInlineBoundaryWhitespace(
                continuation[contentStart]
              ) {
            contentStart = continuation.index(
                after: contentStart
            )
        }
        let content = String(continuation[contentStart...])
        if precedingTextOwnsBoundaryWhitespace(precedingText) {
            return content
        }
        return " " + content
    }
}
