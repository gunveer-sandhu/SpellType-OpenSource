import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

struct ClaudeFocusedEditableFinder {
    struct FocusedEditableCandidate<Element> {
        let element: Element
        let transcriptRoot: Element?
        let role: String
        let subrole: String
        let description: String
        let title: String
        let placeholder: String
        let identifier: String
        let help: String
        let domClasses: [String]
        let frame: CGRect
    }

    static func find<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard let root else { return nil }

        let focusedWindow = reader.elementAttribute(
            kAXFocusedWindowAttribute,
            from: root,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        )
        if let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ),
           let candidate = findViaFocusPath(
               in: focusedElement,
               reader: reader,
               depth: 0,
               focusConfirmed: true,
               transcriptRoot: focusedWindow
           ) {
            return candidate
        }

        if let focusedWindow {
            if let windowFocusedElement = reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: focusedWindow,
                timeout: ClaudeExtractionDefaults.axTraversalTimeout
            ),
               let candidate = findViaFocusPath(
                   in: windowFocusedElement,
                   reader: reader,
                   depth: 0,
                   focusConfirmed: true,
                   transcriptRoot: focusedWindow
               ) {
                return candidate
            }

            var visitedNodeCount = 0
            if let candidate = findByBoundedFallback(
                in: focusedWindow,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                focusConfirmed: false,
                transcriptRoot: focusedWindow,
                maxDepth: ClaudeExtractionDefaults.focusedWindowFallbackMaxDepth,
                childrenLimit: ClaudeExtractionDefaults.focusedWindowFallbackChildrenLimit,
                nodeBudget: ClaudeExtractionDefaults.focusedWindowFallbackNodeBudget,
                searchChildrenFromEnd: true
            ) {
                return candidate
            }
        }

        var visitedNodeCount = 0
        return findByBoundedFallback(
            in: root,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            transcriptRoot: focusedWindow ?? root
        )
    }

    private static func findViaFocusPath<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        focusConfirmed: Bool,
        transcriptRoot: Reader.Element?
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard depth < ClaudeExtractionDefaults.focusPathMaxDepth else { return nil }

        if let candidate = candidate(
            from: element,
            reader: reader,
            focusConfirmed: focusConfirmed,
            transcriptRoot: transcriptRoot
        ) {
            return candidate
        }

        if let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ),
           let candidate = findViaFocusPath(
               in: focusedElement,
               reader: reader,
               depth: depth + 1,
               focusConfirmed: true,
               transcriptRoot: transcriptRoot
           ) {
            return candidate
        }

        guard let children = reader.children(
            of: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(ClaudeExtractionDefaults.focusChildrenLimit) {
            guard reader.boolAttribute(
                kAXFocusedAttribute,
                from: child,
                timeout: ClaudeExtractionDefaults.axTraversalTimeout
            ) == true else {
                continue
            }
            if let candidate = findViaFocusPath(
                in: child,
                reader: reader,
                depth: depth + 1,
                focusConfirmed: true,
                transcriptRoot: transcriptRoot
            ) {
                return candidate
            }
        }

        if focusConfirmed,
           isWebArea(element, reader: reader) {
            var visitedNodeCount = 0
            if let candidate = findByBoundedFallback(
                in: element,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                focusConfirmed: false,
                transcriptRoot: transcriptRoot,
                maxDepth: ClaudeExtractionDefaults.focusedWebAreaFallbackMaxDepth,
                childrenLimit: ClaudeExtractionDefaults.focusedWebAreaFallbackChildrenLimit,
                nodeBudget: ClaudeExtractionDefaults.focusedWebAreaFallbackNodeBudget,
                searchChildrenFromEnd: true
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
        visitedNodeCount: inout Int,
        focusConfirmed: Bool = false,
        transcriptRoot: Reader.Element?,
        maxDepth: Int = ClaudeExtractionDefaults.fallbackMaxDepth,
        childrenLimit: Int = ClaudeExtractionDefaults.fallbackChildrenLimit,
        nodeBudget: Int = ClaudeExtractionDefaults.fallbackNodeBudget,
        searchChildrenFromEnd: Bool = false
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard visitedNodeCount < nodeBudget else { return nil }
        visitedNodeCount += 1

        if let candidate = candidate(
            from: element,
            reader: reader,
            focusConfirmed: focusConfirmed,
            transcriptRoot: transcriptRoot
        ) {
            return candidate
        }

        guard depth < maxDepth,
              let children = reader.children(
                  of: element,
                  timeout: ClaudeExtractionDefaults.axTraversalTimeout
              ) else {
            return nil
        }

        if searchChildrenFromEnd {
            for child in children.suffix(childrenLimit).reversed() {
                if let candidate = findByBoundedFallback(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount,
                    focusConfirmed: focusConfirmed,
                    transcriptRoot: transcriptRoot,
                    maxDepth: maxDepth,
                    childrenLimit: childrenLimit,
                    nodeBudget: nodeBudget,
                    searchChildrenFromEnd: searchChildrenFromEnd
                ) {
                    return candidate
                }
            }
        } else {
            for child in children.prefix(childrenLimit) {
                if let candidate = findByBoundedFallback(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount,
                    focusConfirmed: focusConfirmed,
                    transcriptRoot: transcriptRoot,
                    maxDepth: maxDepth,
                    childrenLimit: childrenLimit,
                    nodeBudget: nodeBudget,
                    searchChildrenFromEnd: searchChildrenFromEnd
                ) {
                    return candidate
                }
            }
        }
        return nil
    }

    static func candidate<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader,
        focusConfirmed: Bool,
        transcriptRoot: Reader.Element?
    ) -> FocusedEditableCandidate<Reader.Element>? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard role == kAXTextAreaRole as String else {
            return nil
        }
        let hasAXFocus = reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) == true
        guard reader.boolAttribute(
            kAXEnabledAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) != false else {
            return nil
        }
        guard reader.boolAttribute(
            "AXEditable",
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) != false else {
            return nil
        }
        guard reader.isAttributeSettable(
            kAXValueAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) == true else {
            return nil
        }

        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard description == "Write your prompt to Claude" else {
            return nil
        }

        let domClasses = domClasses(from: element, reader: reader)
        guard domClasses.contains("ProseMirror"),
              domClasses.contains("tiptap"),
              (focusConfirmed || hasAXFocus || domClasses.contains("ProseMirror-focused")) else {
            return nil
        }

        guard let frame = reader.frame(
                  of: element,
                  timeout: ClaudeExtractionDefaults.axTraversalTimeout
              ),
              frame.isFiniteNonEmpty else {
            return nil
        }

        let subrole = reader.stringAttribute(
            kAXSubroleAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let title = reader.stringAttribute(
            kAXTitleAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let placeholder = reader.stringAttribute(
            "AXPlaceholderValue",
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) ?? reader.stringAttribute(
            "AXPlaceholder",
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let identifier = reader.stringAttribute(
            kAXIdentifierAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let help = reader.stringAttribute(
            kAXHelpAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) ?? ""

        return FocusedEditableCandidate(
            element: element,
            transcriptRoot: resolvedTranscriptRoot(
                explicitRoot: transcriptRoot,
                element: element,
                reader: reader
            ),
            role: role,
            subrole: subrole,
            description: description,
            title: title,
            placeholder: placeholder,
            identifier: identifier,
            help: help,
            domClasses: domClasses,
            frame: frame
        )
    }

    private static func resolvedTranscriptRoot<Reader: AXReading>(
        explicitRoot: Reader.Element?,
        element: Reader.Element,
        reader: Reader
    ) -> Reader.Element {
        if let explicitRoot {
            return explicitRoot
        }
        return reader.elementAttribute(
            kAXWindowAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axWindowTimeout
        ) ?? element
    }

    private static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String] {
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) {
            return classes
        }
        guard let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) else {
            return []
        }
        return classString.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func isWebArea<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) == "AXWebArea"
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
