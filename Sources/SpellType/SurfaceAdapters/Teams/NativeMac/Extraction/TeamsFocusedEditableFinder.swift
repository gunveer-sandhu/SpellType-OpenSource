import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

struct TeamsFocusedEditableFinder {
    struct FocusedEditableCandidate<Element> {
        let element: Element
        let role: String
        let description: String
        let title: String
        let placeholder: String
        let domIdentifier: String
        let chromeAXNodeID: String?
        let frame: CGRect
    }

    static func find<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard let root else { return nil }

        if let candidate = candidate(from: root, reader: reader, focusConfirmed: false) {
            return candidate
        }

        if let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ),
           let candidate = findViaFocusPath(
               in: focusedElement,
               reader: reader,
               depth: 0,
               focusConfirmed: true
           ) {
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
        depth: Int,
        focusConfirmed: Bool
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard depth < TeamsExtractionDefaults.focusPathMaxDepth else { return nil }

        if let candidate = candidate(from: element, reader: reader, focusConfirmed: focusConfirmed) {
            return candidate
        }

        if let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ),
           let candidate = findViaFocusPath(
               in: focusedElement,
               reader: reader,
               depth: depth + 1,
               focusConfirmed: true
           ) {
            return candidate
        }

        guard let children = reader.children(
            of: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(TeamsExtractionDefaults.focusChildrenLimit) {
            guard reader.boolAttribute(
                kAXFocusedAttribute,
                from: child,
                timeout: TeamsExtractionDefaults.axTraversalTimeout
            ) == true else {
                continue
            }
            if let candidate = findViaFocusPath(
                in: child,
                reader: reader,
                depth: depth + 1,
                focusConfirmed: true
            ) {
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
        guard visitedNodeCount < TeamsExtractionDefaults.fallbackNodeBudget else { return nil }
        visitedNodeCount += 1

        if let candidate = candidate(from: element, reader: reader, focusConfirmed: false) {
            return candidate
        }

        guard depth < TeamsExtractionDefaults.fallbackMaxDepth,
              let children = reader.children(
                  of: element,
                  timeout: TeamsExtractionDefaults.axTraversalTimeout
              ) else {
            return nil
        }

        for child in children.prefix(TeamsExtractionDefaults.fallbackChildrenLimit) {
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
        reader: Reader,
        focusConfirmed: Bool
    ) -> FocusedEditableCandidate<Reader.Element>? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard role == kAXTextAreaRole as String else {
            return nil
        }
        guard focusConfirmed ||
              reader.boolAttribute(
                  kAXFocusedAttribute,
                  from: element,
                  timeout: TeamsExtractionDefaults.axTraversalTimeout
              ) == true else {
            return nil
        }
        if reader.boolAttribute(
            kAXEnabledAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) == false {
            return nil
        }
        if reader.boolAttribute(
            "AXEditable",
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) == false {
            return nil
        }
        guard let frame = reader.frame(
            of: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ),
              frame.isFiniteNonEmpty else {
            return nil
        }

        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let title = reader.stringAttribute(
            kAXTitleAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let placeholder = reader.stringAttribute(
            "AXPlaceholderValue",
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let chromeAXNodeID = reader.stringAttribute(
            "ChromeAXNodeId",
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        )

        return FocusedEditableCandidate(
            element: element,
            role: role,
            description: description,
            title: title,
            placeholder: placeholder,
            domIdentifier: domIdentifier,
            chromeAXNodeID: chromeAXNodeID,
            frame: frame
        )
    }
}

private extension CGRect {
    var isFiniteNonEmpty: Bool {
        !isNull &&
            !isInfinite &&
            origin.x.isFinite &&
            origin.y.isFinite &&
            size.width.isFinite &&
            size.height.isFinite &&
            width > 0 &&
            height > 0
    }
}
