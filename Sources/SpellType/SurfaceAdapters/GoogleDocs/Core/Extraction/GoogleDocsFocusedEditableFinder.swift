import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

enum GoogleDocsFocusedEditableDiscoveryPolicy: Sendable {
    case boundedFocusedAncestryWithTerminalOwnership
    case focusedWindow

    func pageURL<Reader: AXReading>(
        from root: Reader.Element,
        reader: Reader
    ) -> String? {
        switch self {
        case .boundedFocusedAncestryWithTerminalOwnership:
            return GoogleDocsBrowserURLExtractor.extractFromFocusedAncestry(
                from: root,
                reader: reader
            )
        case .focusedWindow:
            return GoogleDocsBrowserURLExtractor.extract(
                from: root,
                reader: reader
            )
        }
    }

    func terminalOwnershipText<Reader: AXReading>(
        from focusedElement: Reader.Element,
        officeEditingElementIsMissing: Bool,
        reader: Reader
    ) -> String? {
        guard officeEditingElementIsMissing else {
            return nil
        }
        return reader.stringAttribute(
            kAXValueAttribute,
            from: focusedElement,
            timeout: GoogleDocsExtractionDefaults.axSurfaceReadTimeout
        )
    }

    func supportsRequiredEditorAccessibility(
        hasBrailleOffsetCalculator: Bool,
        hasAriaSpeakable: Bool
    ) -> Bool {
        switch self {
        case .boundedFocusedAncestryWithTerminalOwnership:
            return hasBrailleOffsetCalculator
        case .focusedWindow:
            return hasAriaSpeakable
        }
    }
}

/// Locates the supported editor body in browser-hosted AX trees.
struct GoogleDocsFocusedEditableFinder {
    struct FocusedEditableCandidate<Element> {
        let element: Element
        let webArea: Element
        let editorElement: Element
        let caretElement: Element?
        let pageContentElement: Element?
        let fontFamilyElement: Element?
        let fontSizeElement: Element?
        let zoomElement: Element?
        let boldElement: Element?
        let italicElement: Element?
        let underlineElement: Element?
        /// Invariant: a captured Office element is conclusive. A nil element
        /// plus `false` means discovery was not attempted or did not finish;
        /// a nil element plus `true` is a complete native-Docs negative.
        let officeEditingFileExtensionElement: Element?
        let officeEditingOwnershipDiscoveryWasConclusive: Bool
        let pageURL: String
        let role: String
        let domIdentifier: String
        let description: String
        let windowTitle: String
        let webAreaTitle: String
        let composeFrame: CGRect
        let accessibilityProof: GoogleDocsAccessibilityProof
    }

    private struct StructuralNodes<Element> {
        var editorElement: Element?
        var caretElement: Element?
        var pageContentElement: Element?
        var fontFamilyElement: Element?
        var fontSizeElement: Element?
        var zoomElement: Element?
        var boldElement: Element?
        var italicElement: Element?
        var underlineElement: Element?
        var officeEditingFileExtensionElement: Element?
        var hasBrailleOffsetCalculator = false
        var hasAriaSpeakable = false

        var isComplete: Bool {
            editorElement != nil &&
                caretElement != nil &&
                pageContentElement != nil &&
                fontFamilyElement != nil &&
                fontSizeElement != nil &&
                zoomElement != nil &&
                boldElement != nil &&
                italicElement != nil &&
                underlineElement != nil &&
                hasBrailleOffsetCalculator &&
                hasAriaSpeakable
        }
    }

    struct OfficeEditingFileExtensionResolution<Element> {
        let element: Element?
        let discoveryWasConclusive: Bool

        init(element: Element?, discoveryWasConclusive: Bool) {
            precondition(
                element == nil || discoveryWasConclusive,
                "A found Office-editing element is conclusive"
            )
            self.element = element
            self.discoveryWasConclusive = discoveryWasConclusive
        }
    }

    static func find<Reader: AXReading>(
        in root: Reader.Element?,
        pageURL suppliedPageURL: String? = nil,
        reader: Reader,
        requiresBrailleSupport: Bool = true,
        browserKind: GoogleDocsBrowserKind,
        discoveryPolicy: GoogleDocsFocusedEditableDiscoveryPolicy
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard !Task.isCancelled,
              let root,
              let pageURL =
                suppliedPageURL.flatMap(
                    GoogleDocsBrowserURLPolicy
                        .normalizedURLString
                ) ??
                discoveryPolicy.pageURL(
                    from: root,
                    reader: reader
                ),
              GoogleDocsBrowserURLPolicy.isGoogleDocsDocumentURL(pageURL) else {
            return nil
        }

        let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        )
        let focusedWindow = reader.elementAttribute(
            kAXFocusedWindowAttribute,
            from: root,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        )

        if let focusedElement,
           let candidate = findViaFocusChain(
                focusedElement,
                focusedWindow: focusedWindow,
                pageURL: pageURL,
                requiresBrailleSupport: requiresBrailleSupport,
                browserKind: browserKind,
                discoveryPolicy: discoveryPolicy,
                reader: reader
           ) {
            return candidate
        }

        // A whole-application fallback can cross into another Docs window.
        // Without focused-window ownership, wait for a later AX read instead
        // of constructing a surface from unrelated browser descendants.
        guard let focusedWindow else { return nil }
        var visitedNodeCount = 0
        return findByBoundedTraversal(
            in: focusedWindow,
            pageURL: pageURL,
            requiresBrailleSupport: requiresBrailleSupport,
            browserKind: browserKind,
            discoveryPolicy: discoveryPolicy,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount
        )
    }

    private static func findViaFocusChain<Reader: AXReading>(
        _ focusedElement: Reader.Element,
        focusedWindow: Reader.Element?,
        pageURL: String,
        requiresBrailleSupport: Bool,
        browserKind: GoogleDocsBrowserKind,
        discoveryPolicy: GoogleDocsFocusedEditableDiscoveryPolicy,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        let chain = focusChain(from: focusedElement, reader: reader)
        if let webArea = docsWebArea(
            in: chain,
            fallbackPageURL: pageURL,
            reader: reader
        ) {
            for element in chain {
                if let candidate = candidate(
                    focusedElement: element,
                    webArea: webArea,
                    pageURL: pageURL,
                    requiresBrailleSupport: requiresBrailleSupport,
                    browserKind: browserKind,
                    discoveryPolicy: discoveryPolicy,
                    reader: reader
                ) {
                    return candidate
                }
            }
        }

        // AX may temporarily omit the Docs web area from a parent read while
        // still exposing it below the focused window. That retry is safe only
        // when the original focus chain proves ownership of the same window.
        // Never retain one document's focused target while searching the
        // application root, which may contain other Docs tabs or windows.
        guard let focusedWindow,
              chain.contains(where: {
                  reader.elementsEqual($0, focusedWindow)
              }),
              let webArea = findDocsWebArea(
                  in: focusedWindow,
                  pageURL: pageURL,
                  reader: reader
              ) else {
            return nil
        }
        for element in chain {
            if let candidate = candidate(
                focusedElement: element,
                webArea: webArea,
                pageURL: pageURL,
                requiresBrailleSupport: requiresBrailleSupport,
                browserKind: browserKind,
                discoveryPolicy: discoveryPolicy,
                reader: reader
            ) {
                return candidate
            }
        }
        return nil
    }

    /// Saved Docs captures place the focused hidden text area
    /// below an inner `about:blank` web area and the actual Docs web area a few
    /// ancestors above it. Prefer that bounded parent chain over a 900-node
    /// window traversal.
    private static func docsWebArea<Reader: AXReading>(
        in focusChain: [Reader.Element],
        fallbackPageURL: String,
        reader: Reader
    ) -> Reader.Element? {
        for element in focusChain {
            guard reader.stringAttribute(
                kAXRoleAttribute,
                from: element,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) == "AXWebArea" else {
                continue
            }
            guard let url = reader.stringAttribute(
                "AXURL",
                from: element,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                continue
            }
            if GoogleDocsBrowserURLPolicy.identifiesSameDocumentRoute(
                url,
                as: fallbackPageURL
            ) {
                return element
            }
        }
        return nil
    }

    private static func findByBoundedTraversal<Reader: AXReading>(
        in element: Reader.Element,
        pageURL: String,
        requiresBrailleSupport: Bool,
        browserKind: GoogleDocsBrowserKind,
        discoveryPolicy: GoogleDocsFocusedEditableDiscoveryPolicy,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard !Task.isCancelled,
              depth <= GoogleDocsExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount < GoogleDocsExtractionDefaults.fallbackNodeBudget else {
            return nil
        }
        visitedNodeCount += 1

        if let webArea = findDocsWebArea(in: element, pageURL: pageURL, reader: reader),
           let focusedElement = focusedElement(in: webArea, reader: reader),
           let candidate = candidate(
                focusedElement: focusedElement,
                webArea: webArea,
                pageURL: pageURL,
                requiresBrailleSupport: requiresBrailleSupport,
                browserKind: browserKind,
                discoveryPolicy: discoveryPolicy,
                reader: reader
           ) {
            return candidate
        }

        guard let children = reader.children(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }

        for child in children.prefix(GoogleDocsExtractionDefaults.fallbackChildrenLimit) {
            if let candidate = findByBoundedTraversal(
                in: child,
                pageURL: pageURL,
                requiresBrailleSupport: requiresBrailleSupport,
                browserKind: browserKind,
                discoveryPolicy: discoveryPolicy,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
                return candidate
            }
        }
        return nil
    }

    private static func candidate<Reader: AXReading>(
        focusedElement: Reader.Element,
        webArea: Reader.Element,
        pageURL: String,
        requiresBrailleSupport: Bool,
        browserKind: GoogleDocsBrowserKind,
        discoveryPolicy: GoogleDocsFocusedEditableDiscoveryPolicy,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard !Task.isCancelled else { return nil }
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: focusedElement,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: focusedElement,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: focusedElement,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) ?? ""

        let isTextEventTarget = domIdentifier == GoogleDocsExtractionDefaults.textEventTargetId
        let isHiddenDocumentTextArea =
            role == kAXTextAreaRole as String &&
            description == GoogleDocsExtractionDefaults.hiddenDocumentContentDescription
        guard isTextEventTarget || isHiddenDocumentTextArea else {
            return nil
        }

        let structuralNodes = structuralNodes(
            in: webArea,
            reader: reader
        )
        let proof = GoogleDocsAccessibilityProof(
            browserKind: browserKind,
            hasBrailleOffsetCalculator:
                structuralNodes.hasBrailleOffsetCalculator,
            hasAriaSpeakable: structuralNodes.hasAriaSpeakable,
            hasRequiredEditorAccessibility:
                discoveryPolicy.supportsRequiredEditorAccessibility(
                    hasBrailleOffsetCalculator:
                        structuralNodes.hasBrailleOffsetCalculator,
                    hasAriaSpeakable: structuralNodes.hasAriaSpeakable
                )
        )
        guard !requiresBrailleSupport ||
            proof.hasRequiredEditorAccessibility else {
            return nil
        }

        let editorElement = structuralNodes.editorElement ?? webArea
        guard let composeFrame = reader.frame(
            of: editorElement,
            timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
        ),
              composeFrame.isFiniteNonEmpty else {
            return nil
        }
        // The normal structural scan stops as soon as the editor, caret,
        // toolbar, page, and braille requirements are complete. The optional
        // Office-format control may be a later toolbar sibling. Search for that
        // later control only when the focused raw text has the terminal
        // UUID shape whose ownership needs Office proof; ordinary native Docs
        // must not pay a second large DFS during first-surface discovery.
        let focusedRawText = discoveryPolicy.terminalOwnershipText(
            from: focusedElement,
            officeEditingElementIsMissing:
                structuralNodes.officeEditingFileExtensionElement == nil,
            reader: reader
        )
        let officeEditingResolution = resolvedOfficeEditingOwnership(
            capturedDuringStructuralScan:
                structuralNodes.officeEditingFileExtensionElement,
            focusedRawText: focusedRawText,
            in: webArea,
            reader: reader
        )

        return FocusedEditableCandidate(
            element: focusedElement,
            webArea: webArea,
            editorElement: editorElement,
            caretElement: structuralNodes.caretElement,
            pageContentElement: structuralNodes.pageContentElement,
            fontFamilyElement: structuralNodes.fontFamilyElement,
            fontSizeElement: structuralNodes.fontSizeElement,
            zoomElement: structuralNodes.zoomElement,
            boldElement: structuralNodes.boldElement,
            italicElement: structuralNodes.italicElement,
            underlineElement: structuralNodes.underlineElement,
            officeEditingFileExtensionElement:
                officeEditingResolution.element,
            officeEditingOwnershipDiscoveryWasConclusive:
                officeEditingResolution.discoveryWasConclusive,
            pageURL: pageURL,
            role: role,
            domIdentifier: domIdentifier,
            description: description,
            windowTitle: windowTitle(for: focusedElement, reader: reader) ?? "",
            webAreaTitle: reader.stringAttribute(
                kAXTitleAttribute,
                from: webArea,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) ?? "",
            composeFrame: composeFrame,
            accessibilityProof: proof
        )
    }

    private static func structuralNodes<Reader: AXReading>(
        in webArea: Reader.Element,
        reader: Reader
    ) -> StructuralNodes<Reader.Element> {
        var result = StructuralNodes<Reader.Element>()
        var visitedNodeCount = 0
        collectStructuralNodes(
            in: webArea,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            result: &result
        )
        return result
    }

    private static func collectStructuralNodes<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        result: inout StructuralNodes<Reader.Element>
    ) {
        guard !Task.isCancelled,
              depth <= GoogleDocsExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount < GoogleDocsExtractionDefaults.fallbackNodeBudget,
              !result.isComplete else {
            return
        }
        visitedNodeCount += 1

        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        switch domIdentifier {
        case GoogleDocsExtractionDefaults.editorContainerId:
            result.editorElement = result.editorElement ?? element
        case GoogleDocsExtractionDefaults.caretDomId:
            result.caretElement = result.caretElement ?? element
        case GoogleDocsExtractionDefaults.fontFamilySelectId:
            result.fontFamilyElement = result.fontFamilyElement ?? element
        case GoogleDocsExtractionDefaults.fontSizeSelectId:
            result.fontSizeElement = result.fontSizeElement ?? element
        case GoogleDocsExtractionDefaults.zoomSelectId:
            result.zoomElement = result.zoomElement ?? element
        case GoogleDocsExtractionDefaults.boldButtonId:
            result.boldElement = result.boldElement ?? element
        case GoogleDocsExtractionDefaults.italicButtonId:
            result.italicElement = result.italicElement ?? element
        case GoogleDocsExtractionDefaults.underlineButtonId:
            result.underlineElement = result.underlineElement ?? element
        case GoogleDocsExtractionDefaults.officeEditingFileExtensionId:
            result.officeEditingFileExtensionElement =
                result.officeEditingFileExtensionElement ?? element
        case GoogleDocsExtractionDefaults.brailleOffsetCalculatorId:
            result.hasBrailleOffsetCalculator = true
        case GoogleDocsExtractionDefaults.ariaSpeakableId:
            result.hasAriaSpeakable = true
        default:
            break
        }
        if result.pageContentElement == nil,
           let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
           ),
           classes.contains(where: {
               $0.contains(GoogleDocsExtractionDefaults.pageContentClassName)
           }) {
            result.pageContentElement = element
        }

        guard let children = reader.children(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return
        }
        for child in children.prefix(
            GoogleDocsExtractionDefaults.fallbackChildrenLimit
        ) {
            guard !result.isComplete else { break }
            collectStructuralNodes(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                result: &result
            )
        }
    }

    private static func focusedElement<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        guard !Task.isCancelled else { return nil }
        if reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) == true {
            return element
        }
        guard let children = reader.children(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(GoogleDocsExtractionDefaults.fallbackChildrenLimit) {
            if let focused = focusedElement(in: child, reader: reader) {
                return focused
            }
        }
        return nil
    }

    private static func findDocsWebArea<Reader: AXReading>(
        in element: Reader.Element,
        pageURL: String,
        reader: Reader
    ) -> Reader.Element? {
        var visitedNodeCount = 0
        return findDocsWebArea(
            in: element,
            pageURL: pageURL,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount
        )
    }

    private static func findDocsWebArea<Reader: AXReading>(
        in element: Reader.Element,
        pageURL: String,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> Reader.Element? {
        guard !Task.isCancelled,
              depth <= GoogleDocsExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount < GoogleDocsExtractionDefaults.fallbackNodeBudget else {
            return nil
        }
        visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        if role == "AXWebArea" {
            let url = reader.stringAttribute(
                "AXURL",
                from: element,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            )
            if GoogleDocsBrowserURLPolicy.identifiesSameDocumentRoute(
                url,
                as: pageURL
            ) {
                return element
            }
        }

        guard let children = reader.children(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(GoogleDocsExtractionDefaults.fallbackChildrenLimit) {
            if let webArea = findDocsWebArea(
                in: child,
                pageURL: pageURL,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
                return webArea
            }
        }
        return nil
    }

    static func findByDOMIdentifier<Reader: AXReading>(
        _ identifier: String,
        in element: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var visitedNodeCount = 0
        var searchWasComplete = true
        return findByDOMIdentifier(
            identifier,
            in: element,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            searchWasComplete: &searchWasComplete
        )
    }

    static func resolvedOfficeEditingFileExtensionElement<Reader: AXReading>(
        capturedDuringStructuralScan: Reader.Element?,
        in webArea: Reader.Element,
        reader: Reader
    ) -> OfficeEditingFileExtensionResolution<Reader.Element> {
        if let capturedDuringStructuralScan {
            return OfficeEditingFileExtensionResolution(
                element: capturedDuringStructuralScan,
                discoveryWasConclusive: true
            )
        }
        var visitedNodeCount = 0
        var searchWasComplete = true
        let element = findByDOMIdentifier(
            GoogleDocsExtractionDefaults.officeEditingFileExtensionId,
            in: webArea,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            searchWasComplete: &searchWasComplete
        )
        return OfficeEditingFileExtensionResolution(
            element: element,
            discoveryWasConclusive: element != nil || searchWasComplete
        )
    }

    static func resolvedOfficeEditingOwnership<Reader: AXReading>(
        capturedDuringStructuralScan: Reader.Element?,
        focusedRawText: String?,
        in webArea: Reader.Element,
        reader: Reader
    ) -> OfficeEditingFileExtensionResolution<Reader.Element> {
        if let capturedDuringStructuralScan {
            return OfficeEditingFileExtensionResolution(
                element: capturedDuringStructuralScan,
                discoveryWasConclusive: true
            )
        }
        guard needsOfficeOwnershipDiscovery(
            hasCapturedOfficeEditingElement: false,
            focusedRawText: focusedRawText
        ) else {
            return OfficeEditingFileExtensionResolution(
                element: nil,
                discoveryWasConclusive: false
            )
        }
        return resolvedOfficeEditingFileExtensionElement(
            capturedDuringStructuralScan: nil,
            in: webArea,
            reader: reader
        )
    }

    static func needsOfficeOwnershipDiscovery(
        hasCapturedOfficeEditingElement: Bool,
        focusedRawText: String?
    ) -> Bool {
        hasCapturedOfficeEditingElement ||
            focusedRawText.flatMap {
                GoogleDocsAXTextAnchor
                    .trailingUUIDCandidateBoundary(in: $0)
            } != nil
    }

    private static func findByDOMIdentifier<Reader: AXReading>(
        _ identifier: String,
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        searchWasComplete: inout Bool
    ) -> Reader.Element? {
        guard !Task.isCancelled,
              depth <= GoogleDocsExtractionDefaults.domClassSearchMaxDepth,
              visitedNodeCount <
                GoogleDocsExtractionDefaults.fallbackNodeBudget else {
            searchWasComplete = false
            return nil
        }
        visitedNodeCount += 1
        switch reader.stringAttributeResult(
            "AXDOMIdentifier",
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let domIdentifier):
            if domIdentifier == identifier {
                return element
            }
        case .noValue:
            break
        case .failure:
            searchWasComplete = false
        }
        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return nil
        case .failure:
            searchWasComplete = false
            return nil
        }
        if children.count >
            GoogleDocsExtractionDefaults.fallbackChildrenLimit {
            searchWasComplete = false
        }
        for child in children.prefix(GoogleDocsExtractionDefaults.fallbackChildrenLimit) {
            if let found = findByDOMIdentifier(
                identifier,
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                searchWasComplete: &searchWasComplete
            ) {
                return found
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
              !Task.isCancelled,
              depth < GoogleDocsExtractionDefaults.focusPathMaxDepth {
            chain.append(element)
            current = reader.elementAttribute(
                kAXParentAttribute,
                from: element,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            )
            depth += 1
        }
        return chain
    }

    private static func windowTitle<Reader: AXReading>(
        for element: Reader.Element,
        reader: Reader
    ) -> String? {
        guard let window = reader.elementAttribute(
            kAXWindowAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axWindowTimeout
        ) else {
            return nil
        }
        return reader.stringAttribute(
            kAXTitleAttribute,
            from: window,
            timeout: GoogleDocsExtractionDefaults.axWindowTimeout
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
