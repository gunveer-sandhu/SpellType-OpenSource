import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

struct GmailFocusedEditableFinder {
    struct FocusedEditableCandidate<Element> {
        let element: Element
        let webArea: Element
        let role: String
        let bodyDescription: String
        let domIdentifier: String
        let composerDOMClasses: [String]
        let composerAXIdentity: String
        let webAreaAXIdentity: String
        let windowAXIdentity: String
        let pageURL: String
        let webAreaTitle: String
        let frame: CGRect
        let windowTitle: String
        let windowFrame: CGRect?
        let finderStrategy: String
    }

    private struct WebAreaResolution<Element> {
        let element: Element
        let title: String
        let strategy: String
    }

    static func find<Reader: AXReading>(
        in root: Reader.Element?,
        browserKind: GmailBrowserKind,
        pageURL: String?,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard let root else {
            GmailSurfaceDiagnostics.recordFinderResolution(
                browser: browserKind.rawValue,
                outcome: "rootMissing"
            )
            return nil
        }
        guard let pageURL =
                BrowserHostURLExtractor
                    .normalizedURLString(
                        pageURL
                    ) else {
            GmailSurfaceDiagnostics.recordFinderResolution(
                browser: browserKind.rawValue,
                outcome: "urlMissing"
            )
            return nil
        }
        guard GmailBrowserURLExtractor.isGmailURL(pageURL) else {
            GmailSurfaceDiagnostics.recordFinderResolution(
                browser: browserKind.rawValue,
                outcome: "nonGmailURL"
            )
            return nil
        }

        let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        )
        let focusedWindow = reader.elementAttribute(
            kAXFocusedWindowAttribute,
            from: root,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        )
        if let focusedElement,
           let candidate = findViaFocusChain(
                from: focusedElement,
                root: root,
                focusedWindow: focusedWindow,
                pageURL: pageURL,
                reader: reader,
                finderStrategy: "focusedElement.chain"
           ) {
            return candidate
        }

        var roots: [Reader.Element] = []
        if let focusedWindow {
            if let windowFocusedElement = reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: focusedWindow,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            ),
               let candidate = findViaFocusChain(
                    from: windowFocusedElement,
                    root: root,
                    focusedWindow: focusedWindow,
                    pageURL: pageURL,
                    reader: reader,
                    finderStrategy: "focusedWindow.focusedElement.chain"
               ) {
                return candidate
            }
            roots.append(focusedWindow)
        }

        if let focusedElement,
           !isBroadTraversalRoot(focusedElement, reader: reader) {
            roots.append(focusedElement)
        }
        roots.append(root)

        var visitedNodeCount = 0
        for searchRoot in roots {
            if let candidate = findByBoundedTraversal(
                in: searchRoot,
                pageURL: pageURL,
                reader: reader,
                depth: 0,
                currentWebArea: nil,
                currentWebAreaTitle: "",
                finderStrategy: "fallback.bounded",
                visitedNodeCount: &visitedNodeCount
            ) {
                return candidate
            }
        }
        GmailSurfaceDiagnostics.recordFinderResolution(
            browser: browserKind.rawValue,
            outcome: "candidateMissing",
            fields: [
                "hasFocusedElement": focusedElement == nil ? "false" : "true",
                "hasFocusedWindow": focusedWindow == nil ? "false" : "true",
                "visitedNodeCount": String(visitedNodeCount),
            ]
        )
        return nil
    }

    static func candidateFromRetainedElement<Reader: AXReading>(
        _ element: Reader.Element,
        root: Reader.Element?,
        pageURL: String,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard let root,
              let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute,
                  from: root,
                  timeout: GmailExtractionDefaults.axTraversalTimeout
              ),
              let elementWindow = reader.elementAttribute(
                  kAXWindowAttribute,
                  from: element,
                  timeout: GmailExtractionDefaults.axWindowTimeout
              ),
              reader.elementsEqual(focusedWindow, elementWindow) else {
            return nil
        }

        let chain = focusChain(from: element, reader: reader)
        var retainedWebArea: Reader.Element?
        let expectedPageURL =
            BrowserHostURLExtractor
                .normalizedURLString(pageURL)
        for ancestor in chain {
            guard reader.stringAttribute(
                kAXRoleAttribute,
                from: ancestor,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            ) == "AXWebArea",
                  let livePageURL =
                    BrowserHostURLExtractor
                        .normalizedURLString(
                            reader.stringAttribute(
                                "AXURL",
                                from: ancestor,
                                timeout:
                                    GmailExtractionDefaults
                                        .axTraversalTimeout
                            )
                        ),
                  livePageURL ==
                    expectedPageURL else {
                continue
            }
            retainedWebArea = ancestor
            break
        }
        guard let webArea = retainedWebArea,
              let expectedPageURL else {
            return nil
        }

        return candidate(
            from: element,
            webArea: webArea,
            pageURL: expectedPageURL,
            webAreaTitle: webAreaTitle(from: webArea, reader: reader),
            reader: reader,
            finderStrategy: "retainedElement.focusChain"
        )
    }

    private static func findViaFocusChain<Reader: AXReading>(
        from focusedElement: Reader.Element,
        root: Reader.Element,
        focusedWindow: Reader.Element?,
        pageURL: String,
        reader: Reader,
        finderStrategy: String
    ) -> FocusedEditableCandidate<Reader.Element>? {
        let chain = focusChain(from: focusedElement, reader: reader)
        guard let webArea = resolveWebArea(
            for: focusedElement,
            focusChain: chain,
            root: root,
            focusedWindow: focusedWindow,
            pageURL: pageURL,
            reader: reader
        ) else {
            return nil
        }
        for element in chain {
            if let candidate = candidate(
                from: element,
                webArea: webArea.element,
                pageURL: pageURL,
                webAreaTitle: webArea.title,
                reader: reader,
                finderStrategy: "\(finderStrategy).\(webArea.strategy)"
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
              depth < GmailExtractionDefaults.focusPathMaxDepth {
            chain.append(element)
            current = reader.elementAttribute(
                kAXParentAttribute,
                from: element,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            )
            depth += 1
        }
        return chain
    }

    private static func resolveWebArea<Reader: AXReading>(
        for focusedElement: Reader.Element,
        focusChain: [Reader.Element],
        root: Reader.Element,
        focusedWindow: Reader.Element?,
        pageURL: String,
        reader: Reader
    ) -> WebAreaResolution<Reader.Element>? {
        if let webArea = focusChain.first(where: { isGmailWebArea($0, pageURL: pageURL, reader: reader) }) {
            return WebAreaResolution(
                element: webArea,
                title: webAreaTitle(from: webArea, reader: reader),
                strategy: "webArea.focusChain"
            )
        }

        var searchRoots: [(Reader.Element, String)] = []
        if let focusedWindow {
            searchRoots.append((focusedWindow, "webArea.focusedWindow"))
        }
        if let elementWindow = reader.elementAttribute(
            kAXWindowAttribute,
            from: focusedElement,
            timeout: GmailExtractionDefaults.axWindowTimeout
        ) {
            searchRoots.append((elementWindow, "webArea.editorWindow"))
        }
        if searchRoots.isEmpty {
            searchRoots.append((root, "webArea.root"))
        }

        for (searchRoot, strategy) in searchRoots {
            var visitedNodeCount = 0
            if let webArea = findWebAreaByBoundedTraversal(
                in: searchRoot,
                pageURL: pageURL,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount
            ) {
                return WebAreaResolution(
                    element: webArea,
                    title: webAreaTitle(from: webArea, reader: reader),
                    strategy: strategy
                )
            }
        }
        return nil
    }

    private static func findWebAreaByBoundedTraversal<Reader: AXReading>(
        in element: Reader.Element,
        pageURL: String,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> Reader.Element? {
        guard depth <= GmailExtractionDefaults.webAreaSearchMaxDepth,
              visitedNodeCount < GmailExtractionDefaults.webAreaSearchNodeBudget else {
            return nil
        }
        visitedNodeCount += 1

        if isGmailWebArea(element, pageURL: pageURL, reader: reader) {
            return element
        }

        guard let children = reader.children(
            of: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }

        for child in children.prefix(GmailExtractionDefaults.fallbackChildrenLimit) {
            if let webArea = findWebAreaByBoundedTraversal(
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

    private static func webAreaTitle<Reader: AXReading>(
        from webArea: Reader.Element,
        reader: Reader
    ) -> String {
        reader.stringAttribute(
            kAXTitleAttribute,
            from: webArea,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
    }

    private static func findByBoundedTraversal<Reader: AXReading>(
        in element: Reader.Element,
        pageURL: String,
        reader: Reader,
        depth: Int,
        currentWebArea: Reader.Element?,
        currentWebAreaTitle: String,
        finderStrategy: String,
        visitedNodeCount: inout Int
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard depth <= GmailExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount < GmailExtractionDefaults.fallbackNodeBudget else {
            return nil
        }
        visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let isWebArea = role == "AXWebArea"
        let nextWebArea = isWebArea && isGmailWebArea(element, pageURL: pageURL, reader: reader)
            ? element
            : currentWebArea
        let nextWebAreaTitle = isWebArea
            ? reader.stringAttribute(
                kAXTitleAttribute,
                from: element,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            ) ?? currentWebAreaTitle
            : currentWebAreaTitle
        if let webArea = nextWebArea,
           let candidate = candidate(
                from: element,
                webArea: webArea,
                pageURL: pageURL,
                webAreaTitle: nextWebAreaTitle,
                reader: reader,
                finderStrategy: finderStrategy
           ) {
            return candidate
        }

        guard let children = reader.children(
            of: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }

        for child in children.suffix(GmailExtractionDefaults.fallbackChildrenLimit).reversed() {
            if let candidate = findByBoundedTraversal(
                in: child,
                pageURL: pageURL,
                reader: reader,
                depth: depth + 1,
                currentWebArea: nextWebArea,
                currentWebAreaTitle: nextWebAreaTitle,
                finderStrategy: finderStrategy,
                visitedNodeCount: &visitedNodeCount
            ) {
                return candidate
            }
        }
        return nil
    }

    private static func candidate<Reader: AXReading>(
        from element: Reader.Element,
        webArea: Reader.Element,
        pageURL: String,
        webAreaTitle: String,
        reader: Reader,
        finderStrategy: String
    ) -> FocusedEditableCandidate<Reader.Element>? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard role == kAXTextAreaRole as String else { return nil }

        let title = reader.stringAttribute(
            kAXTitleAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let composerDOMClasses = domClasses(
            from: element,
            reader: reader
        )
        guard GmailComposerPresentationResolver.presentation(
            composerDOMClasses: composerDOMClasses
        ) != .unknown else {
            return nil
        }
        guard reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) == true else {
            return nil
        }
        if reader.boolAttribute(
            kAXEnabledAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) == false {
            return nil
        }
        if reader.boolAttribute(
            "AXEditable",
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) == false {
            return nil
        }
        guard let frame = reader.frame(
            of: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ),
              frame.isFiniteNonEmpty else {
            return nil
        }
        if let webAreaFrame = reader.frame(
            of: webArea,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ),
           webAreaFrame.isFiniteNonEmpty,
           !webAreaFrame.insetBy(dx: -24, dy: -24).intersects(frame) {
            return nil
        }

        let window = reader.elementAttribute(
            kAXWindowAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axWindowTimeout
        )
        let windowTitle = window.flatMap {
            reader.stringAttribute(
                kAXTitleAttribute,
                from: $0,
                timeout: GmailExtractionDefaults.axWindowTimeout
            )
        } ?? ""
        let windowFrame = window.flatMap {
            reader.frame(of: $0, timeout: GmailExtractionDefaults.axWindowTimeout)
        }
        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let composerAXIdentity = reader.stableIdentity(of: element) ?? ""
        let webAreaAXIdentity = reader.stableIdentity(of: webArea) ?? ""
        let windowAXIdentity = window.flatMap {
            reader.stableIdentity(of: $0)
        } ?? ""

        return FocusedEditableCandidate(
            element: element,
            webArea: webArea,
            role: role,
            bodyDescription: description.isEmpty ? title : description,
            domIdentifier: domIdentifier,
            composerDOMClasses: composerDOMClasses,
            composerAXIdentity: composerAXIdentity,
            webAreaAXIdentity: webAreaAXIdentity,
            windowAXIdentity: windowAXIdentity,
            pageURL: pageURL,
            webAreaTitle: webAreaTitle,
            frame: frame,
            windowTitle: windowTitle,
            windowFrame: windowFrame,
            finderStrategy: finderStrategy
        )
    }

    private static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String] {
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
            return classes
        }
        guard let value = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) else {
            return []
        }
        return value
            .split(separator: ",")
            .map {
                $0.trimmingCharacters(
                    in: CharacterSet(charactersIn: " []\n\t")
                )
            }
            .filter { !$0.isEmpty }
    }

    private static func isGmailWebArea<Reader: AXReading>(
        _ element: Reader.Element,
        pageURL: String,
        reader: Reader
    ) -> Bool {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard role == "AXWebArea" else { return false }
        let webAreaURL = reader.stringAttribute(
            "AXURL",
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        )
        return GmailBrowserURLExtractor.isGmailURL(webAreaURL ?? pageURL)
    }

    private static func isBroadTraversalRoot<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        return role == kAXWindowRole as String ||
            role == kAXApplicationRole as String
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
