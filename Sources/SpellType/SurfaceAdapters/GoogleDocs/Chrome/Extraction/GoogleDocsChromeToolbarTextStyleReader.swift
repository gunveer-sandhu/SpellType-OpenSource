import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

struct GoogleDocsChromeToolbarTextStyle: Equatable {
    let fontName: String
    let documentPointSize: CGFloat
    let docsZoomScale: CGFloat
    let isBold: Bool
    let isItalic: Bool
    let isUnderlined: Bool

    var isPlainInlineStyle: Bool {
        !isBold && !isItalic && !isUnderlined
    }

    var nominalVisualFontSize: CGFloat? {
        let size = documentPointSize *
            GoogleDocsExtractionDefaults.cssPixelsPerPoint *
            docsZoomScale
        return size.isFinite && size > 0 ? size : nil
    }

    /// Google Docs exposes typographic points in the toolbar while Chrome AX
    /// geometry is in CSS/screen points. Saved Docs captures prove the 4/3 CSS
    /// point conversion at 100% Docs zoom: a 10 pt toolbar selection has the
    /// same rendered width as Arial 13.333 in AppKit.
    func visualFontSize(matchingCaretLineHeight lineHeight: CGFloat) -> CGFloat? {
        guard let size = nominalVisualFontSize,
              lineHeight.isFinite,
              lineHeight > 0,
              let font = NSFont(name: fontName, size: size) else {
            return nil
        }
        let defaultLineHeight = NSLayoutManager().defaultLineHeight(for: font)
        // The saved 100% Chrome/Docs capture proves a 16 pt host caret for
        // Arial 10 pt (13.333 visual pt), while AppKit reports a 15 pt default
        // line height. Keep this as a narrow companion fence; the placement
        // extractor separately proves the saved 625 pt host column scale.
        let expectedHostLineHeight = defaultLineHeight + 1
        let lineHeightError = abs(lineHeight - expectedHostLineHeight)
        guard defaultLineHeight.isFinite,
              defaultLineHeight > 0,
              expectedHostLineHeight.isFinite,
              lineHeightError <= 0.25 else {
            // Chrome page zoom is not exposed by the Docs AX surface. Suppress
            // outside the calibrated 100% neighborhood instead of drawing
            // unscaled glyphs.
            return nil
        }
        return size
    }
}

struct GoogleDocsChromeToolbarTextStyleRead {
    let style: GoogleDocsChromeToolbarTextStyle?
    let rejectionReason: GoogleDocsChromeToolbarTextStyleRejectionReason?
    let fontName: String?
    let documentPointSize: CGFloat?
    let docsZoomPercent: CGFloat?
    let isBold: Bool?
    let isItalic: Bool?
    let isUnderlined: Bool?
}

enum GoogleDocsChromeToolbarTextStyleRejectionReason: String, Equatable {
    case missingFontFamilyControl
    case missingFontSizeControl
    case missingDocsZoomControl
    case missingBoldControl
    case missingItalicControl
    case missingUnderlineControl
    case missingSelectedFontFamily
    case unreadableFontSize
    case unreadableDocsZoom
    case fontUnavailableToAppKit
    case invalidToolbarNumericValue
    case unreadableInlineStyle
}

enum GoogleDocsChromeToolbarTextStyleReader {
    static func read<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> GoogleDocsChromeToolbarTextStyleRead {
        guard let fontFamilyElement = candidate.fontFamilyElement else {
            return rejected(.missingFontFamilyControl)
        }
        guard let fontSizeElement = candidate.fontSizeElement else {
            return rejected(.missingFontSizeControl)
        }
        guard let zoomElement = candidate.zoomElement else {
            return rejected(.missingDocsZoomControl)
        }
        guard let boldElement = candidate.boldElement else {
            return rejected(.missingBoldControl)
        }
        guard let italicElement = candidate.italicElement else {
            return rejected(.missingItalicControl)
        }
        guard let underlineElement = candidate.underlineElement else {
            return rejected(.missingUnderlineControl)
        }
        guard let fontName = selectedFontName(
                in: fontFamilyElement,
                reader: reader,
                depth: 0
              ) else {
            return rejected(.missingSelectedFontFamily)
        }
        guard let fontSize = numericValue(
                in: fontSizeElement,
                requiresPercent: false,
                reader: reader,
                depth: 0
              ) else {
            return rejected(
                .unreadableFontSize,
                fontName: fontName
            )
        }
        guard let zoomPercent = numericValue(
                in: zoomElement,
                requiresPercent: true,
                reader: reader,
                depth: 0
              ) else {
            return rejected(
                .unreadableDocsZoom,
                fontName: fontName,
                documentPointSize: fontSize
            )
        }
        let zoomScale = zoomPercent / 100
        guard fontSize.isFinite,
              fontSize > 0,
              zoomScale.isFinite,
              zoomScale > 0 else {
            return rejected(
                .invalidToolbarNumericValue,
                fontName: fontName,
                documentPointSize: fontSize,
                docsZoomPercent: zoomPercent
            )
        }
        guard let isBold = reader.boolAttribute(
                kAXValueAttribute,
                from: boldElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ),
              let isItalic = reader.boolAttribute(
                kAXValueAttribute,
                from: italicElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ),
              let isUnderlined = reader.boolAttribute(
                kAXValueAttribute,
                from: underlineElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) else {
            return rejected(
                .unreadableInlineStyle,
                fontName: fontName,
                documentPointSize: fontSize,
                docsZoomPercent: zoomPercent
            )
        }
        return GoogleDocsChromeToolbarTextStyleRead(
            style: GoogleDocsChromeToolbarTextStyle(
                fontName: fontName,
                documentPointSize: fontSize,
                docsZoomScale: zoomScale,
                isBold: isBold,
                isItalic: isItalic,
                isUnderlined: isUnderlined
            ),
            rejectionReason: NSFont(name: fontName, size: fontSize) == nil
                ? .fontUnavailableToAppKit
                : nil,
            fontName: fontName,
            documentPointSize: fontSize,
            docsZoomPercent: zoomPercent,
            isBold: isBold,
            isItalic: isItalic,
            isUnderlined: isUnderlined
        )
    }

    private static func rejected(
        _ reason: GoogleDocsChromeToolbarTextStyleRejectionReason,
        fontName: String? = nil,
        documentPointSize: CGFloat? = nil,
        docsZoomPercent: CGFloat? = nil,
        isBold: Bool? = nil,
        isItalic: Bool? = nil,
        isUnderlined: Bool? = nil
    ) -> GoogleDocsChromeToolbarTextStyleRead {
        GoogleDocsChromeToolbarTextStyleRead(
            style: nil,
            rejectionReason: reason,
            fontName: fontName,
            documentPointSize: documentPointSize,
            docsZoomPercent: docsZoomPercent,
            isBold: isBold,
            isItalic: isItalic,
            isUnderlined: isUnderlined
        )
    }

    private static func selectedFontName<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int
    ) -> String? {
        guard depth <= GoogleDocsExtractionDefaults.toolbarControlSearchMaxDepth else {
            return nil
        }
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        )
        if role == kAXMenuItemRole as String,
           reader.boolAttribute(
            kAXSelectedAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
           ) == true {
            for attribute in [kAXValueAttribute, kAXTitleAttribute] {
                if let value = reader.stringAttribute(
                    attribute,
                    from: element,
                    timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
                )?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty {
                    return value
                }
            }
        }
        guard let children = reader.children(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(12) {
            if let value = selectedFontName(
                in: child,
                reader: reader,
                depth: depth + 1
            ) {
                return value
            }
        }
        return nil
    }

    private static func numericValue<Reader: AXReading>(
        in element: Reader.Element,
        requiresPercent: Bool,
        reader: Reader,
        depth: Int
    ) -> CGFloat? {
        guard depth <= GoogleDocsExtractionDefaults.toolbarControlSearchMaxDepth else {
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
               let value = parsedNumericValue(
                text,
                requiresPercent: requiresPercent
               ) {
                return value
            }
        }
        guard let children = reader.children(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(12) {
            if let value = numericValue(
                in: child,
                requiresPercent: requiresPercent,
                reader: reader,
                depth: depth + 1
            ) {
                return value
            }
        }
        return nil
    }

    private static func parsedNumericValue(
        _ text: String,
        requiresPercent: Bool
    ) -> CGFloat? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if requiresPercent, !trimmed.contains("%") { return nil }
        for token in trimmed.split(whereSeparator: { character in
            !(character.isNumber || character == ".")
        }) {
            guard let value = Double(token),
                  value.isFinite,
                  value > 0 else {
                continue
            }
            return CGFloat(value)
        }
        return nil
    }
}
