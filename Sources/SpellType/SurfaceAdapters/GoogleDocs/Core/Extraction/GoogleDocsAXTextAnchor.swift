import Foundation

/// Slices a host's raw hidden-textarea value at already-authorized offsets.
///
/// A trailing `\n<UUID>` is only a candidate host marker. This helper never
/// infers ownership from that text shape: a literal caret at the raw end must
/// preserve a UUID typed by the user. The caller moves a reported selection to
/// a semantic marker boundary only after structural proof. Projected reads then
/// revalidate the exact marker identity before reusing that semantic offset.
/// Shared AX text anchoring for Google Docs browser surfaces.
enum GoogleDocsAXTextAnchor {
    static func trailingUUIDCandidateBoundary(
        in rawAXDocumentText: String
    ) -> Int? {
        GoogleDocsTerminalMarkerParser.parse(rawAXDocumentText)?
            .semanticEndUTF16Location
    }

    static func rawCaretPrefix(
        in rawAXDocumentText: String,
        selectedRange: GoogleDocsTextRange
    ) -> String? {
        guard selectedRange.length == 0,
              selectedRange.location >= 0 else {
            return nil
        }
        let rawLength = rawAXDocumentText.utf16.count
        guard selectedRange.location <= rawLength else {
            return nil
        }
        let end = String.Index(
            utf16Offset: selectedRange.location,
            in: rawAXDocumentText
        )
        return String(rawAXDocumentText[..<end])
    }

    /// Revalidates a projected document-end read against the exact terminal
    /// marker identity authorized by its structural baseline. A missing marker
    /// identity is valid only at the literal raw AX text end.
    static func projectedTerminalCaretPrefix(
        in rawAXDocumentText: String,
        semanticSelectedRange: GoogleDocsTextRange,
        terminalMarkerIdentifier: String?
    ) -> String? {
        guard semanticSelectedRange.length == 0,
              semanticSelectedRange.location >= 0 else {
            return nil
        }

        if let terminalMarkerIdentifier {
            guard let candidate = GoogleDocsTerminalMarkerParser.parse(
                    rawAXDocumentText
                  ),
                  candidate.identifier == terminalMarkerIdentifier,
                  candidate.semanticEndUTF16Location ==
                    semanticSelectedRange.location else {
                return nil
            }
        } else {
            guard semanticSelectedRange.location ==
                    rawAXDocumentText.utf16.count else {
                return nil
            }
        }

        let end = String.Index(
            utf16Offset: semanticSelectedRange.location,
            in: rawAXDocumentText
        )
        return String(rawAXDocumentText[..<end])
    }

    static func hasAuthorizedTerminalMarker(
        _ markerIdentifier: String,
        atSemanticEndUTF16Location semanticEndUTF16Location: Int,
        in rawAXDocumentText: String
    ) -> Bool {
        projectedTerminalCaretPrefix(
            in: rawAXDocumentText,
            semanticSelectedRange: GoogleDocsTextRange(
                location: semanticEndUTF16Location,
                length: 0
            ),
            terminalMarkerIdentifier: markerIdentifier
        ) != nil
    }

    /// Saved Docs captures can expose a physical end selection before a
    /// host-owned whitespace-only tail. This accepts only that exact shape;
    /// newline followed by ordinary document content remains unsupported.
    static func hasWhitespaceOnlyTail(
        in rawAXDocumentText: String,
        selectedRange: GoogleDocsTextRange
    ) -> Bool {
        guard selectedRange.length == 0,
              selectedRange.location >= 0,
              selectedRange.location < rawAXDocumentText.utf16.count else {
            return false
        }
        let start = String.Index(
            utf16Offset: selectedRange.location,
            in: rawAXDocumentText
        )
        return rawAXDocumentText[start...].unicodeScalars.allSatisfy {
            $0.properties.isWhitespace ||
                $0.value == 0x00A0 ||
                $0.value == 0x200B ||
                $0.value == 0xFEFF
        }
    }

}
