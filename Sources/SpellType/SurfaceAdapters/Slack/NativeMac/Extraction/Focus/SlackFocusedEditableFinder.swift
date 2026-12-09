import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

struct SlackFocusedEditableFinder {
    struct FocusedEditableCandidate<Element> {
        let element: Element
        let role: String
        let description: String
        let frame: CGRect
        let chromeAXNodeID: String?
    }

    static func find<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard let root else { return nil }

        if let candidate = candidate(from: root, reader: reader) {
            return candidate
        }

        if let candidate = findViaFocusPath(in: root, reader: reader, depth: 0) {
            return candidate
        }

        var visitedNodeCount = 0
        return findByBoundedFallback(
            in: root,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount
        )
    }

    private static func findViaFocusPath<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard depth < SlackExtractionDefaults.focusPathMaxDepth else { return nil }

        if let candidate = candidate(from: element, reader: reader) {
            return candidate
        }

        if let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ),
           let candidate = findViaFocusPath(in: focusedElement, reader: reader, depth: depth + 1) {
            return candidate
        }

        guard let children = reader.children(
            of: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children where reader.boolAttribute(
            kAXFocusedAttribute,
            from: child,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) == true {
            if let candidate = findViaFocusPath(in: child, reader: reader, depth: depth + 1) {
                return candidate
            }
        }
        return nil
    }

    private static func findByBoundedFallback<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard visitedNodeCount < SlackExtractionDefaults.fallbackNodeBudget else { return nil }
        visitedNodeCount += 1

        if let candidate = candidate(from: element, reader: reader) {
            return candidate
        }

        guard depth < SlackExtractionDefaults.fallbackMaxDepth else { return nil }
        guard let children = reader.children(
            of: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }

        for child in children.prefix(SlackExtractionDefaults.fallbackChildrenLimit) {
            if let candidate = findByBoundedFallback(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
                return candidate
            }
        }
        return nil
    }

    static func candidate<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) == "AXTextArea" else {
            return nil
        }
        guard reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) == true else {
            return nil
        }
        guard let frame = reader.frame(
            of: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ), !frame.isNull, !frame.isEmpty else {
            return nil
        }

        return FocusedEditableCandidate(
            element: element,
            role: "AXTextArea",
            description: reader.stringAttribute(
                kAXDescriptionAttribute,
                from: element,
                timeout: SlackExtractionDefaults.axTraversalTimeout
            ) ?? "",
            frame: frame,
            chromeAXNodeID: reader.stringAttribute(
                "ChromeAXNodeId",
                from: element,
                timeout: SlackExtractionDefaults.axTraversalTimeout
            )
        )
    }
}
