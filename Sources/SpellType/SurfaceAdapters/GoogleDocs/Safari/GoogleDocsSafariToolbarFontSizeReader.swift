import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

enum GoogleDocsSafariToolbarFontSizeReader {
    static func read<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> CGFloat? {
        guard let fontSizeElement = candidate.fontSizeElement ??
            GoogleDocsFocusedEditableFinder.findByDOMIdentifier(
                GoogleDocsExtractionDefaults.fontSizeSelectId,
                in: candidate.webArea,
                reader: reader
            ) else {
            return nil
        }
        return fontSize(in: fontSizeElement, reader: reader, depth: 0)
    }

    private static func fontSize<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int
    ) -> CGFloat? {
        guard depth <= GoogleDocsExtractionDefaults.domClassSearchMaxDepth else {
            return nil
        }

        for attribute in [
            kAXValueAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
        ] {
            if let text = reader.stringAttribute(
                attribute,
                from: element,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ),
                let fontSize = parseFontSize(text) {
                return fontSize
            }
        }

        guard let children = reader.children(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(GoogleDocsExtractionDefaults.fallbackChildrenLimit) {
            if let fontSize = fontSize(in: child, reader: reader, depth: depth + 1) {
                return fontSize
            }
        }
        return nil
    }

    private static func parseFontSize(_ text: String) -> CGFloat? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = positiveFontSize(from: trimmed) {
            return exact
        }

        let lowercased = trimmed.lowercased()
        guard lowercased.contains("font size") else {
            return nil
        }
        for token in trimmed.split(whereSeparator: { character in
            !(character.isNumber || character == ".")
        }) {
            if let fontSize = positiveFontSize(from: String(token)) {
                return fontSize
            }
        }
        return nil
    }

    private static func positiveFontSize(from text: String) -> CGFloat? {
        guard !text.isEmpty,
              text.allSatisfy({ $0.isNumber || $0 == "." }),
              let value = Double(text),
              value.isFinite,
              value > 0 else {
            return nil
        }
        return CGFloat(value)
    }
}
