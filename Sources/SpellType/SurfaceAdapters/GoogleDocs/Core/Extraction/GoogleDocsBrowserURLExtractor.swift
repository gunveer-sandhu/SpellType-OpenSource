import ApplicationServices
import Foundation
import SpellTypeAccessibility

/// Resolves Google Docs route truth from supported browser AX trees.
enum GoogleDocsBrowserURLExtractor {
    /// Resolves only the URL-bearing web area in the focused element's bounded
    /// ancestor chain. Physical input and Tab routing use this path so a cache
    /// miss can never turn into a window-wide AX traversal.
    static func extractFromFocusedAncestry<Reader: AXReading>(
        from root: Reader.Element?,
        reader: Reader
    ) -> String? {
        guard let root,
              var current = reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: root,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) else {
            return nil
        }

        var depth = 0
        while depth < GoogleDocsExtractionDefaults.focusPathMaxDepth {
            let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: current,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) ?? ""
            if role == "AXWebArea",
               let url = GoogleDocsBrowserURLPolicy.normalizedURLString(
                reader.stringAttribute(
                    "AXURL",
                    from: current,
                    timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
                )
               ) {
                return url
            }
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return nil
            }
            current = parent
            depth += 1
        }
        return nil
    }

    static func extract<Reader: AXReading>(
        from root: Reader.Element?,
        reader: Reader
    ) -> String? {
        guard let root else { return nil }

        if let focusedWindow = reader.elementAttribute(
            kAXFocusedWindowAttribute,
            from: root,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
            return findURL(in: focusedWindow, reader: reader)
        }

        guard let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }

        if let elementWindow = reader.elementAttribute(
            kAXWindowAttribute,
            from: focusedElement,
            timeout: GoogleDocsExtractionDefaults.axWindowTimeout
        ) {
            return findURL(in: elementWindow, reader: reader)
        }

        return findURL(in: focusedElement, reader: reader)
    }

    private static func findURL<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader
    ) -> String? {
        var visitedNodeCount = 0
        return findURL(
            in: element,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount
        )
    }

    private static func findURL<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> String? {
        guard depth <= GoogleDocsExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount < GoogleDocsExtractionDefaults.fallbackNodeBudget else {
            return nil
        }
        visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        if role == "AXWebArea",
           let url = GoogleDocsBrowserURLPolicy.normalizedURLString(
                reader.stringAttribute(
                    "AXURL",
                    from: element,
                    timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
                )
           ) {
            return url
        }

        if role == kAXTextFieldRole as String {
            let identifier = reader.stringAttribute(
                kAXIdentifierAttribute,
                from: element,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) ?? ""
            let description = reader.stringAttribute(
                kAXDescriptionAttribute,
                from: element,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) ?? ""
            let looksLikeAddressBar =
                identifier.contains("ADDRESS_AND_SEARCH") ||
                description.localizedCaseInsensitiveContains("address and search") ||
                description.localizedCaseInsensitiveContains("smart search")
            if looksLikeAddressBar,
               let url = GoogleDocsBrowserURLPolicy.normalizedURLString(
                    reader.stringAttribute(
                        kAXValueAttribute,
                        from: element,
                        timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
                    )
               ) {
                return url
            }
        }

        guard let children = reader.children(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }

        for child in children.prefix(GoogleDocsExtractionDefaults.fallbackChildrenLimit) {
            if let url = findURL(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
                return url
            }
        }
        return nil
    }
}
