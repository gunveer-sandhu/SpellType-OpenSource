import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

struct OutlookFocusedEditableFinder {
    struct FocusedEditableCandidate<Element> {
        let element: Element
        let role: String
        let domIdentifier: String
        let frame: CGRect
        let windowTitle: String
        let windowFrame: CGRect?
        let finderStrategy: String
    }

    static func find<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard let root else { return nil }

        let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        )
        if let focusedElement,
           let candidate = findViaFocusChain(
               from: focusedElement,
               reader: reader,
               finderStrategy: "focusedElement.chain"
           ) {
            return candidate
        }
        if let focusedElement,
           !isBroadTraversalRoot(focusedElement, reader: reader) {
            var visitedNodeCount = 0
            var didVisitWebArea = false
            if let candidate = findByBoundedTraversal(
                in: focusedElement,
                reader: reader,
                depth: 0,
                insideComposeWebArea: false,
                finderStrategy: "focusedElement.bounded",
                visitedNodeCount: &visitedNodeCount,
                didVisitWebArea: &didVisitWebArea
            ) {
                return candidate
            }
        }

        var roots: [Reader.Element] = []
        if let focusedWindow = reader.elementAttribute(
            kAXFocusedWindowAttribute,
            from: root,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) {
            let windowFocusedElement = reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: focusedWindow,
                timeout: OutlookExtractionDefaults.axTraversalTimeout
            )
            if let windowFocusedElement,
               let candidate = findViaFocusChain(
                    from: windowFocusedElement,
                    reader: reader,
                    finderStrategy: "focusedWindow.focusedElement.chain"
               ) {
                return candidate
            }
            if let windowFocusedElement,
               !isBroadTraversalRoot(windowFocusedElement, reader: reader) {
                var visitedNodeCount = 0
                var didVisitWebArea = false
                if let candidate = findByBoundedTraversal(
                    in: windowFocusedElement,
                    reader: reader,
                    depth: 0,
                    insideComposeWebArea: false,
                    finderStrategy: "focusedWindow.focusedElement.bounded",
                    visitedNodeCount: &visitedNodeCount,
                    didVisitWebArea: &didVisitWebArea
                ) {
                    return candidate
                }
            }
            roots.append(focusedWindow)
        }

        if let focusedElement,
           isBroadTraversalRoot(focusedElement, reader: reader) == false {
            roots.append(focusedElement)
        }
        roots.append(root)

        var visitedNodeCount = 0
        for searchRoot in roots {
            var didVisitWebArea = false
            if let candidate = findByBoundedTraversal(
                in: searchRoot,
                reader: reader,
                depth: 0,
                insideComposeWebArea: false,
                finderStrategy: "fallback.bounded",
                visitedNodeCount: &visitedNodeCount,
                didVisitWebArea: &didVisitWebArea
            ) {
                return candidate
            }
        }
        return nil
    }

    private static func findViaFocusChain<Reader: AXReading>(
        from focusedElement: Reader.Element,
        reader: Reader,
        finderStrategy: String
    ) -> FocusedEditableCandidate<Reader.Element>? {
        let chain = focusChain(from: focusedElement, reader: reader)
        guard chain.contains(where: { isComposeWebArea($0, reader: reader) }) else {
            return nil
        }
        for element in chain {
            if let candidate = candidate(
                from: element,
                reader: reader,
                insideComposeWebArea: true,
                finderStrategy: finderStrategy
            ) {
                return candidate
            }
        }
        return nil
    }

    private static func focusChain<Reader: AXReading>(
        from focusedElement: Reader.Element,
        reader: Reader
    ) -> [Reader.Element] {
        var chain: [Reader.Element] = []
        var current: Reader.Element? = focusedElement
        var depth = 0
        while let element = current,
              depth < OutlookExtractionDefaults.focusPathMaxDepth {
            chain.append(element)
            current = reader.elementAttribute(
                kAXParentAttribute,
                from: element,
                timeout: OutlookExtractionDefaults.axTraversalTimeout
            )
            depth += 1
        }
        return chain
    }

    private static func findByBoundedTraversal<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        insideComposeWebArea: Bool,
        finderStrategy: String,
        visitedNodeCount: inout Int,
        didVisitWebArea: inout Bool
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard depth <= OutlookExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount < OutlookExtractionDefaults.fallbackNodeBudget else {
            return nil
        }
        visitedNodeCount += 1

        let webAreaMatch = webAreaMatch(element, reader: reader)
        if webAreaMatch.isWebArea {
            didVisitWebArea = true
        }
        let nextInsideComposeWebArea = insideComposeWebArea || webAreaMatch.isComposeWebArea
        if let candidate = candidate(
            from: element,
            reader: reader,
            insideComposeWebArea: nextInsideComposeWebArea,
            finderStrategy: finderStrategy
        ) {
            return candidate
        }

        guard let children = reader.children(
            of: element,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }

        for child in children.suffix(OutlookExtractionDefaults.fallbackChildrenLimit).reversed() {
            var childDidVisitWebArea = false
            if let candidate = findByBoundedTraversal(
                in: child,
                reader: reader,
                depth: depth + 1,
                insideComposeWebArea: nextInsideComposeWebArea,
                finderStrategy: finderStrategy,
                visitedNodeCount: &visitedNodeCount,
                didVisitWebArea: &childDidVisitWebArea
            ) {
                return candidate
            }
            if childDidVisitWebArea {
                didVisitWebArea = true
                return nil
            }
        }
        return nil
    }

    private static func isBroadTraversalRoot<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) ?? ""
        return role == kAXWindowRole as String ||
            role == kAXApplicationRole as String
    }

    private static func candidate<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader,
        insideComposeWebArea: Bool,
        finderStrategy: String
    ) -> FocusedEditableCandidate<Reader.Element>? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard role == kAXTextAreaRole as String else { return nil }

        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard domIdentifier == OutlookExtractionDefaults.composeBodyDOMIdentifier else {
            return nil
        }
        guard insideComposeWebArea else {
            return nil
        }
        guard reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) == true else {
            return nil
        }
        if reader.boolAttribute(
            kAXEnabledAttribute,
            from: element,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) == false {
            return nil
        }
        if reader.boolAttribute(
            "AXEditable",
            from: element,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) == false {
            return nil
        }
        guard let frame = reader.frame(
                  of: element,
                  timeout: OutlookExtractionDefaults.axTraversalTimeout
              ),
              frame.isFiniteNonEmpty else {
            return nil
        }

        let window = reader.elementAttribute(
            kAXWindowAttribute,
            from: element,
            timeout: OutlookExtractionDefaults.axWindowTimeout
        )
        let windowTitle = window.flatMap {
            reader.stringAttribute(
                kAXTitleAttribute,
                from: $0,
                timeout: OutlookExtractionDefaults.axWindowTimeout
            )
        } ?? ""
        let windowFrame = window.flatMap {
            reader.frame(of: $0, timeout: OutlookExtractionDefaults.axWindowTimeout)
        }

        return FocusedEditableCandidate(
            element: element,
            role: role,
            domIdentifier: domIdentifier,
            frame: frame,
            windowTitle: windowTitle,
            windowFrame: windowFrame,
            finderStrategy: finderStrategy
        )
    }

    private static func isComposeWebArea<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        webAreaMatch(element, reader: reader).isComposeWebArea
    }

    private static func webAreaMatch<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> (isWebArea: Bool, isComposeWebArea: Bool) {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard role == "AXWebArea" else {
            return (isWebArea: false, isComposeWebArea: false)
        }
        let isComposeWebArea = reader.stringAttribute(
            "AXURL",
            from: element,
            timeout: OutlookExtractionDefaults.axTraversalTimeout
        ) == OutlookExtractionDefaults.composeWebAreaURL
        return (isWebArea: true, isComposeWebArea: isComposeWebArea)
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
