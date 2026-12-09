import CoreGraphics
import Foundation

/// Shared bounds for Google Docs AX traversal and extraction.
enum GoogleDocsExtractionDefaults {
    static let axTraversalTimeout: Float = 0.025
    static let axSurfaceReadTimeout: Float = 0.03
    static let axGeometryTimeout: Float = 0.025
    static let axWindowTimeout: Float = 0.05

    static let fallbackMaxDepth = 14
    static let fallbackNodeBudget = 900
    static let fallbackChildrenLimit = 120
    static let focusPathMaxDepth = 18
    static let domClassSearchMaxDepth = 10

    static let docsHost = "docs.google.com"
    static let docsDocumentPathSubstring = "/document/"
    static let editorContainerId = "kix-appview"
    static let textEventTargetId = "docs-texteventtarget-descendant"
    static let hiddenDocumentContentDescription = "Document content"
    static let brailleOffsetCalculatorId = "docs-texteventtargetbrailleoffsetcalculator"
    static let ariaSpeakableId = "docs-aria-speakable"
    static let caretDomId = "kix-current-user-cursor-caret"
    static let pageContentClassName = "kix-rotatingtilemanager-content"
    static let fontFamilySelectId = "docs-font-family"
    static let fontSizeSelectId = "fontSizeSelect"
    static let zoomSelectId = "zoomSelect"
    static let boldButtonId = "boldButton"
    static let italicButtonId = "italicButton"
    static let underlineButtonId = "underlineButton"
    static let officeEditingFileExtensionId =
        "office-editing-file-extension"
    static let fallbackFontName = "Arial"
    static let cssPixelsPerPoint: CGFloat = 4 / 3
    static let toolbarControlSearchMaxDepth = 5
    static let fontCalibrationCandidateLimit = 80
    static let fontCalibrationExpansionLimit = 12
    static let fontCalibrationBinarySearchIterations = 16
    static let caretTextOffsetTolerance = 4
}

enum GoogleDocsBrowserURLPolicy {
    static func isGoogleDocsDocumentURL(_ value: String?) -> Bool {
        documentID(from: value) != nil
    }

    static func documentID(from value: String?) -> String? {
        guard let normalizedURL = normalizedURLString(value),
              let components = URLComponents(string: normalizedURL),
              let host = components.host?.lowercased() else {
            return nil
        }
        let target = GoogleDocsExtractionDefaults.docsHost
        let hostMatches = host == target || host.hasSuffix("." + target)
        guard hostMatches else { return nil }
        let pathComponents = components.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard let documentIndex = pathComponents.firstIndex(of: "document") else {
            return nil
        }
        let candidates = pathComponents[(documentIndex + 1)...]
        guard let dIndex = candidates.firstIndex(of: "d") else {
            return nil
        }
        let idIndex = pathComponents.index(after: dIndex)
        guard idIndex < pathComponents.endIndex else { return nil }
        let documentID = pathComponents[idIndex]
        return documentID.isEmpty ? nil : documentID
    }

    /// Google Docs' internal document tabs share one document ID but expose a
    /// distinct `tab` query item. The default tab is represented by `t.0`
    /// when the query item is absent.
    static func documentTabID(from value: String?) -> String? {
        guard documentID(from: value) != nil,
              let normalizedURL = normalizedURLString(value),
              let components = URLComponents(string: normalizedURL) else {
            return nil
        }
        let raw = components.queryItems?
            .first(where: { $0.name == "tab" })?
            .value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.flatMap { $0.isEmpty ? nil : $0 } ?? "t.0"
    }

    /// Google Docs can expose more than one document web area in a browser's
    /// application AX tree. Routing is proven only when both the document and
    /// its internal tab match; a generic Docs URL is not sufficient.
    static func identifiesSameDocumentRoute(
        _ candidateURL: String?,
        as expectedURL: String?
    ) -> Bool {
        guard let candidateDocumentID = documentID(from: candidateURL),
              let expectedDocumentID = documentID(from: expectedURL),
              let candidateDocumentTabID = documentTabID(from: candidateURL),
              let expectedDocumentTabID = documentTabID(from: expectedURL) else {
            return false
        }
        return candidateDocumentID == expectedDocumentID &&
            candidateDocumentTabID == expectedDocumentTabID
    }

    static func normalizedURLString(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              looksLikeURL(value) else {
            return nil
        }
        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            return value
        }
        return "https://" + value
    }

    private static func looksLikeURL(_ value: String) -> Bool {
        if value.hasPrefix("http://") || value.hasPrefix("https://") { return true }
        guard !value.contains(" "), value.contains(".") else { return false }
        return value.first?.isLetter == true || value.first?.isNumber == true
    }
}

public enum GoogleDocsWhitespace {
    private static let canonicalCollapsibleSpace = Unicode.Scalar(0x20)!

    public static func isCollapsibleSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x20 ||
            scalar.value == 0x00A0 ||
            scalar.value == 0x202F
    }

    public static func isCollapsibleSpaceOnly(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy(isCollapsibleSpace)
    }

    public static func collapsingCollapsibleSpaceRuns(in value: String) -> String {
        var collapsed = String.UnicodeScalarView()
        var previousWasCollapsibleSpace = false
        for scalar in value.unicodeScalars {
            if isCollapsibleSpace(scalar) {
                if !previousWasCollapsibleSpace {
                    collapsed.append(canonicalCollapsibleSpace)
                }
                previousWasCollapsibleSpace = true
            } else {
                collapsed.append(scalar)
                previousWasCollapsibleSpace = false
            }
        }
        return String(collapsed)
    }
}
