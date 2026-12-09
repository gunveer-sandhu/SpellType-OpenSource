import Foundation

/// Pure suffix parsing only. A matching UUID shape never authorizes a
/// semantic document end; a concrete browser resolver must prove ownership.
struct GoogleDocsTrailingMarkerCandidate: Equatable, Sendable {
    let identifier: String
    let semanticEndUTF16Location: Int
    let separatorUTF16Length: Int
    let rawDocumentUTF16Length: Int
}

enum GoogleDocsTerminalMarkerParser {
    static func parse(
        _ text: String
    ) -> GoogleDocsTrailingMarkerCandidate? {
        guard let markerStart = text.index(
            text.endIndex,
            offsetBy: -36,
            limitedBy: text.startIndex
        ) else {
            return nil
        }
        let identifier = String(text[markerStart...])
        guard identifier.count == 36,
              identifier.utf16.count == 36,
              UUID(uuidString: identifier) != nil else {
            return nil
        }

        var semanticEnd = markerStart
        while semanticEnd > text.startIndex {
            let previous = text.index(before: semanticEnd)
            let character = text[previous]
            guard character == "\n" || character == "\r" else {
                break
            }
            semanticEnd = previous
        }
        guard semanticEnd < markerStart else { return nil }

        let semanticEndUTF16Location = semanticEnd.utf16Offset(in: text)
        return GoogleDocsTrailingMarkerCandidate(
            identifier: identifier,
            semanticEndUTF16Location: semanticEndUTF16Location,
            separatorUTF16Length:
                markerStart.utf16Offset(in: text) -
                semanticEndUTF16Location,
            rawDocumentUTF16Length: text.utf16.count
        )
    }
}
