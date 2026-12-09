import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

struct ChatGPTFocusedEditableFinder {
    private enum UnfocusedComposerFallbackPermission: Equatable {
        case absent
        case allow
        case deny
    }

    struct FocusedEditableCandidate<Element> {
        let element: Element
        let transcriptRoot: Element?
        let role: String
        let subrole: String
        let description: String
        let title: String
        let placeholder: String
        let identifier: String
        let domIdentifier: String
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
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        )
        let rootFocusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        )
        let windowFocusedElement = focusedWindow.flatMap {
            reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: $0,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            )
        }
        let rootFocusPermission = rootFocusedElement.map {
            unfocusedComposerFallbackPermission($0, reader: reader)
        } ?? .absent
        let windowFocusPermission = windowFocusedElement.map {
            unfocusedComposerFallbackPermission($0, reader: reader)
        } ?? .absent
        let focusPathAllowsComposerFallback = combinedUnfocusedComposerFallbackAllows(
            rootFocusPermission,
            windowFocusPermission
        )
        if let rootFocusedElement,
           let candidate = findViaFocusPath(
               in: rootFocusedElement,
               reader: reader,
               depth: 0,
               focusConfirmed: true,
               allowUnfocusedComposerFallback: focusPathAllowsComposerFallback,
               transcriptRoot: focusedWindow
           ) {
            return candidate
        }

        if let focusedWindow {
            if let windowFocusedElement,
               let candidate = findViaFocusPath(
                   in: windowFocusedElement,
                   reader: reader,
                   depth: 0,
                   focusConfirmed: true,
                   allowUnfocusedComposerFallback: focusPathAllowsComposerFallback,
                   transcriptRoot: focusedWindow
               ) {
                return candidate
            }

            var visitedNodeCount = 0
            let allowFocusedWindowComposerFallback = combinedUnfocusedComposerFallbackAllows(
                rootFocusPermission,
                windowFocusPermission,
                defaultAllows: rootFocusedElement == nil &&
                    windowFocusedElement == nil &&
                    containsWebArea(focusedWindow, reader: reader) &&
                    !focusedDescendantVetoesUnfocusedComposerFallback(
                        in: focusedWindow,
                        reader: reader,
                        depth: 0
                    )
            )
            if let candidate = findByBoundedFallback(
                in: focusedWindow,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                focusConfirmed: false,
                allowUnfocusedComposerFallback: allowFocusedWindowComposerFallback,
                transcriptRoot: focusedWindow,
                maxDepth: ChatGPTExtractionDefaults.focusedWindowFallbackMaxDepth,
                childrenLimit: ChatGPTExtractionDefaults.focusedWindowFallbackChildrenLimit,
                nodeBudget: ChatGPTExtractionDefaults.focusedWindowFallbackNodeBudget,
                searchChildrenFromEnd: true
            ) {
                return candidate
            }
        }

        var visitedNodeCount = 0
        let allowRootComposerFallback = combinedUnfocusedComposerFallbackAllows(
            rootFocusPermission,
            windowFocusPermission,
            defaultAllows: rootFocusedElement == nil &&
                windowFocusedElement == nil &&
                containsWebArea(root, reader: reader) &&
                !focusedDescendantVetoesUnfocusedComposerFallback(
                    in: root,
                    reader: reader,
                    depth: 0
                )
        )
        return findByBoundedFallback(
            in: root,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            allowUnfocusedComposerFallback: allowRootComposerFallback,
            transcriptRoot: focusedWindow ?? root
        )
    }

    static func focusedCandidate<Reader: AXReading>(
        from element: Reader.Element,
        transcriptRoot: Reader.Element?,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        candidate(
            from: element,
            reader: reader,
            focusConfirmed: true,
            allowUnfocusedComposerFallback: false,
            transcriptRoot: transcriptRoot
        )
    }

    static func retainedCandidate(
        in root: AXUIElement,
        element target: AXUIElement,
        transcriptRoot: AXUIElement?,
        reader: LiveAXReader
    ) -> FocusedEditableCandidate<AXUIElement>? {
        if let candidate = candidate(
            from: target,
            reader: reader,
            focusConfirmed: false,
            allowUnfocusedComposerFallback: false,
            transcriptRoot: transcriptRoot
        ) {
            return candidate
        }

        let focusedWindow = reader.elementAttribute(
            kAXFocusedWindowAttribute,
            from: root,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        )
        let rootFocusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        )
        let windowFocusedElement = focusedWindow.flatMap {
            reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: $0,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            )
        }

        if let rootFocusedElement,
           let candidate = retainedCandidateViaFocusPath(
               in: rootFocusedElement,
               target: target,
               reader: reader,
               depth: 0,
               focusConfirmed: true,
               allowUnfocusedComposerFallback: false,
               transcriptRoot: transcriptRoot ?? focusedWindow
           ) {
            return candidate
        }

        if let focusedWindow {
            if let windowFocusedElement,
               let candidate = retainedCandidateViaFocusPath(
                   in: windowFocusedElement,
                   target: target,
                   reader: reader,
                   depth: 0,
                   focusConfirmed: true,
                   allowUnfocusedComposerFallback: false,
                   transcriptRoot: transcriptRoot ?? focusedWindow
               ) {
                return candidate
            }
        }
        return nil
    }

    private static func findViaFocusPath<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        focusConfirmed: Bool,
        allowUnfocusedComposerFallback: Bool,
        transcriptRoot: Reader.Element?
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard depth < ChatGPTExtractionDefaults.focusPathMaxDepth else { return nil }

        if let candidate = candidate(
            from: element,
            reader: reader,
            focusConfirmed: focusConfirmed,
            allowUnfocusedComposerFallback: allowUnfocusedComposerFallback,
            transcriptRoot: transcriptRoot
        ) {
            return candidate
        }

        if let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) {
            let focusedElementPermission = unfocusedComposerFallbackPermission(
                focusedElement,
                reader: reader,
                checkingFocusedDescendants: false
            )
            if let candidate = findViaFocusPath(
                in: focusedElement,
                reader: reader,
                depth: depth + 1,
                focusConfirmed: true,
                allowUnfocusedComposerFallback: allowUnfocusedComposerFallback &&
                    focusedElementPermission != .deny,
                transcriptRoot: transcriptRoot
            ) {
                return candidate
            }
        }

        guard let children = reader.children(
            of: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(ChatGPTExtractionDefaults.focusChildrenLimit) {
            guard reader.boolAttribute(
                kAXFocusedAttribute,
                from: child,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) == true else {
                continue
            }
            let childPermission = unfocusedComposerFallbackPermission(
                child,
                reader: reader,
                checkingFocusedDescendants: false
            )
            if let candidate = findViaFocusPath(
                in: child,
                reader: reader,
                depth: depth + 1,
                focusConfirmed: true,
                allowUnfocusedComposerFallback: allowUnfocusedComposerFallback &&
                    childPermission != .deny,
                transcriptRoot: transcriptRoot
            ) {
                return candidate
            }
        }

        if focusConfirmed,
           isWebArea(element, reader: reader),
           !focusedDescendantVetoesUnfocusedComposerFallback(
               in: element,
               reader: reader,
               depth: depth
           ) {
            var visitedNodeCount = 0
            if let candidate = findByBoundedFallback(
                in: element,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                focusConfirmed: false,
                allowUnfocusedComposerFallback: allowUnfocusedComposerFallback,
                transcriptRoot: transcriptRoot,
                maxDepth: ChatGPTExtractionDefaults.focusedWebAreaFallbackMaxDepth,
                childrenLimit: ChatGPTExtractionDefaults.focusedWebAreaFallbackChildrenLimit,
                nodeBudget: ChatGPTExtractionDefaults.focusedWebAreaFallbackNodeBudget,
                searchChildrenFromEnd: true
            ) {
                return candidate
            }
        }
        return nil
    }

    private static func retainedCandidateViaFocusPath(
        in element: AXUIElement,
        target: AXUIElement,
        reader: LiveAXReader,
        depth: Int,
        focusConfirmed: Bool,
        allowUnfocusedComposerFallback: Bool,
        transcriptRoot: AXUIElement?
    ) -> FocusedEditableCandidate<AXUIElement>? {
        guard depth < ChatGPTExtractionDefaults.focusPathMaxDepth else { return nil }

        if targetOwnsFocusRoute(target, routeElement: element, reader: reader),
           let candidate = candidate(
               from: target,
               reader: reader,
               focusConfirmed: focusConfirmed,
               allowUnfocusedComposerFallback: allowUnfocusedComposerFallback,
               transcriptRoot: transcriptRoot
           ) {
            return candidate
        }

        if let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) {
            if let candidate = retainedCandidateViaFocusPath(
                in: focusedElement,
                target: target,
                reader: reader,
                depth: depth + 1,
                focusConfirmed: true,
                allowUnfocusedComposerFallback: false,
                transcriptRoot: transcriptRoot
            ) {
                return candidate
            }
        }

        guard let children = reader.children(
            of: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(ChatGPTExtractionDefaults.focusChildrenLimit) {
            guard reader.boolAttribute(
                kAXFocusedAttribute,
                from: child,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) == true else {
                continue
            }
            if let candidate = retainedCandidateViaFocusPath(
                in: child,
                target: target,
                reader: reader,
                depth: depth + 1,
                focusConfirmed: true,
                allowUnfocusedComposerFallback: false,
                transcriptRoot: transcriptRoot
            ) {
                return candidate
            }
        }

        return nil
    }

    private static func focusedDescendantVetoesUnfocusedComposerFallback<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int
    ) -> Bool {
        var visitedNodeCount = 0
        return focusedDescendantVetoesUnfocusedComposerFallback(
            in: element,
            reader: reader,
            depth: depth,
            visitedNodeCount: &visitedNodeCount,
            followFocusedElement: true
        )
    }

    private static func focusedDescendantVetoesUnfocusedComposerFallback<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        followFocusedElement: Bool
    ) -> Bool {
        guard depth <= ChatGPTExtractionDefaults.focusedWindowFallbackMaxDepth else {
            return false
        }
        guard visitedNodeCount < ChatGPTExtractionDefaults.focusedWindowFallbackNodeBudget else {
            return true
        }
        visitedNodeCount += 1

        if followFocusedElement,
           let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) {
            let focusedElementPermission = unfocusedComposerFallbackPermission(
                focusedElement,
                reader: reader,
                checkingFocusedDescendants: false
            )
            if focusedElementPermission == .deny {
                return true
            }
            return focusedDescendantVetoesUnfocusedComposerFallback(
                in: focusedElement,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                followFocusedElement: false
            )
        }

        guard let children = reader.children(
            of: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) else {
            return false
        }
        let childrenLimit = ChatGPTExtractionDefaults.focusedWindowFallbackChildrenLimit
        func scanChild(_ child: Reader.Element) -> Bool {
            guard visitedNodeCount < ChatGPTExtractionDefaults.focusedWindowFallbackNodeBudget else {
                return true
            }
            if reader.boolAttribute(
                kAXFocusedAttribute,
                from: child,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) == true {
                let childPermission = unfocusedComposerFallbackPermission(
                    child,
                    reader: reader,
                    checkingFocusedDescendants: false
                )
                if childPermission == .deny {
                    return true
                }
            }
            if focusedDescendantVetoesUnfocusedComposerFallback(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                followFocusedElement: true
            ) {
                return true
            }
            return false
        }

        if children.count > childrenLimit {
            for child in children.suffix(childrenLimit).reversed() {
                if scanChild(child) { return true }
            }
            for child in children.dropLast(childrenLimit) {
                if scanChild(child) { return true }
            }
        } else {
            for child in children.reversed() {
                if scanChild(child) { return true }
            }
        }
        return false
    }

    private static func findByBoundedFallback<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        focusConfirmed: Bool = false,
        allowUnfocusedComposerFallback: Bool = false,
        transcriptRoot: Reader.Element?,
        maxDepth: Int = ChatGPTExtractionDefaults.fallbackMaxDepth,
        childrenLimit: Int = ChatGPTExtractionDefaults.fallbackChildrenLimit,
        nodeBudget: Int = ChatGPTExtractionDefaults.fallbackNodeBudget,
        searchChildrenFromEnd: Bool = false
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard visitedNodeCount < nodeBudget else { return nil }
        visitedNodeCount += 1

        if let candidate = candidate(
            from: element,
            reader: reader,
            focusConfirmed: focusConfirmed,
            allowUnfocusedComposerFallback: allowUnfocusedComposerFallback,
            transcriptRoot: transcriptRoot
        ) {
            return candidate
        }

        guard depth < maxDepth,
              let children = reader.children(
                  of: element,
                  timeout: ChatGPTExtractionDefaults.axTraversalTimeout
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
                    allowUnfocusedComposerFallback: allowUnfocusedComposerFallback,
                    transcriptRoot: transcriptRoot,
                    maxDepth: maxDepth,
                    childrenLimit: childrenLimit,
                    nodeBudget: nodeBudget,
                    searchChildrenFromEnd: searchChildrenFromEnd
                ) {
                    return candidate
                }
            }
            for child in children.dropLast(min(childrenLimit, children.count)) {
                if let candidate = findByBoundedFallback(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount,
                    focusConfirmed: focusConfirmed,
                    allowUnfocusedComposerFallback: allowUnfocusedComposerFallback,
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
                    allowUnfocusedComposerFallback: allowUnfocusedComposerFallback,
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

    private static func candidate<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader,
        focusConfirmed: Bool,
        allowUnfocusedComposerFallback: Bool,
        transcriptRoot: Reader.Element?
    ) -> FocusedEditableCandidate<Reader.Element>? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard role == kAXTextAreaRole as String else {
            return nil
        }
        let hasAXFocus = reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) == true
        guard reader.boolAttribute(
            kAXEnabledAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) != false else {
            return nil
        }
        guard reader.boolAttribute(
            "AXEditable",
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) != false else {
            return nil
        }
        guard reader.isAttributeSettable(
            kAXValueAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) == true else {
            return nil
        }

        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let domClasses = domClasses(from: element, reader: reader)
        guard isFocusedComposerFallbackCandidate(
            element: element,
            domIdentifier: domIdentifier,
            domClasses: domClasses,
            reader: reader
        ) else {
            return nil
        }
        guard focusConfirmed ||
            hasAXFocus ||
            allowUnfocusedComposerFallback
        else {
            return nil
        }

        guard let frame = reader.frame(
                  of: element,
                  timeout: ChatGPTExtractionDefaults.axTraversalTimeout
              ),
              frame.isFiniteNonEmpty else {
            return nil
        }

        let subrole = reader.stringAttribute(
            kAXSubroleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let title = reader.stringAttribute(
            kAXTitleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let placeholder = reader.stringAttribute(
            "AXPlaceholderValue",
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? reader.stringAttribute(
            "AXPlaceholder",
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let identifier = reader.stringAttribute(
            kAXIdentifierAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let help = reader.stringAttribute(
            kAXHelpAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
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
            domIdentifier: domIdentifier,
            help: help,
            domClasses: domClasses,
            frame: frame
        )
    }

    private static func combinedUnfocusedComposerFallbackAllows(
        _ first: UnfocusedComposerFallbackPermission,
        _ second: UnfocusedComposerFallbackPermission,
        defaultAllows: Bool = false
    ) -> Bool {
        let permissions = [first, second]
        if permissions.contains(.deny) {
            return false
        }
        if permissions.contains(.allow) {
            return true
        }
        return defaultAllows
    }

    private static func unfocusedComposerFallbackPermission<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader,
        checkingFocusedDescendants: Bool = true
    ) -> UnfocusedComposerFallbackPermission {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        if isWebArea(element, reader: reader) {
            if checkingFocusedDescendants,
               focusedDescendantVetoesUnfocusedComposerFallback(
                   in: element,
                   reader: reader,
                   depth: 0
               ) {
                return .deny
            }
            return .allow
        }
        if isChatGPTComposerFocusSource(element, role: role, reader: reader) {
            return .allow
        }
        if isConcreteFocusControl(role: role) {
            return .deny
        }
        if hasWebAreaAncestor(element: element, reader: reader) {
            return .allow
        }
        guard isBroadWebContentFocusContainer(element, reader: reader) else {
            return .deny
        }
        if checkingFocusedDescendants,
           focusedDescendantVetoesUnfocusedComposerFallback(
               in: element,
               reader: reader,
               depth: 0
           ) {
            return .deny
        }
        return containsWebArea(element, reader: reader) ? .allow : .deny
    }

    private static func isChatGPTComposerFocusSource<Reader: AXReading>(
        _ element: Reader.Element,
        role: String,
        reader: Reader
    ) -> Bool {
        guard role == kAXTextAreaRole as String else {
            return false
        }
        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let domClasses = domClasses(from: element, reader: reader)
        return isFocusedComposerFallbackCandidate(
            element: element,
            domIdentifier: domIdentifier,
            domClasses: domClasses,
            reader: reader
        )
    }

    private static func isConcreteFocusControl(role: String) -> Bool {
        let concreteRoles: Set<String> = [
            kAXTextAreaRole as String,
            kAXTextFieldRole as String,
            kAXButtonRole as String,
            "AXCheckBox",
            "AXComboBox",
            "AXLink",
            "AXMenuButton",
            "AXPopUpButton",
            "AXRadioButton",
            "AXSlider",
        ]
        return concreteRoles.contains(role)
    }

    private static func isBroadWebContentFocusContainer<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) ?? ""
        return role == kAXApplicationRole as String ||
            role == kAXWindowRole as String ||
            role == kAXGroupRole as String ||
            role == kAXScrollAreaRole as String
    }

    private static func hasWebAreaAncestor<Reader: AXReading>(
        element: Reader.Element,
        reader: Reader
    ) -> Bool {
        var current = element
        for _ in 0..<ChatGPTExtractionDefaults.focusPathMaxDepth {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) else {
                return false
            }
            if isWebArea(parent, reader: reader) {
                return true
            }
            current = parent
        }
        return false
    }

    private static func containsWebArea<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        var visitedNodeCount = 0
        return containsWebArea(
            element,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount
        )
    }

    private static func containsWebArea<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> Bool {
        guard depth <= ChatGPTExtractionDefaults.focusedWindowFallbackMaxDepth,
              visitedNodeCount < ChatGPTExtractionDefaults.focusedWindowFallbackNodeBudget else {
            return false
        }
        visitedNodeCount += 1
        if isWebArea(element, reader: reader) {
            return true
        }
        guard let children = reader.children(
            of: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) else {
            return false
        }
        for child in children.prefix(ChatGPTExtractionDefaults.focusedWindowFallbackChildrenLimit) {
            if containsWebArea(
                child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
                return true
            }
        }
        return false
    }

    private static func isFocusedComposerFallbackCandidate<Reader: AXReading>(
        element: Reader.Element,
        domIdentifier: String,
        domClasses: [String],
        reader: Reader
    ) -> Bool {
        guard hasChatGPTComposerIdentity(
            domIdentifier: domIdentifier,
            domClasses: domClasses
        ) else {
            return false
        }
        return hasComposerFormAncestor(element: element, reader: reader)
    }

    private static func hasChatGPTComposerIdentity(
        domIdentifier: String,
        domClasses: [String]
    ) -> Bool {
        if domIdentifier == "prompt-textarea" {
            return true
        }
        return domClasses.contains { domClass in
            domClass == "ProseMirror" || domClass == "ProseMirror-focused"
        }
    }

    private static func hasComposerFormAncestor<Reader: AXReading>(
        element: Reader.Element,
        reader: Reader
    ) -> Bool {
        var current = element
        for _ in 0..<ChatGPTExtractionDefaults.focusPathMaxDepth {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) else {
                return false
            }
            let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: parent,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) ?? ""
            let subrole = reader.stringAttribute(
                kAXSubroleAttribute,
                from: parent,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) ?? ""
            if role == kAXGroupRole as String,
               subrole == "AXLandmarkForm" {
                return true
            }
            current = parent
        }
        return false
    }

    private static func targetOwnsFocusRoute(
        _ target: AXUIElement,
        routeElement: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        CFEqual(target, routeElement) ||
            isAncestor(target, of: routeElement, reader: reader)
    }

    private static func isAncestor(
        _ ancestor: AXUIElement,
        of element: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        var current = element
        for _ in 0..<ChatGPTExtractionDefaults.focusPathMaxDepth {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) else {
                return false
            }
            if CFEqual(parent, ancestor) {
                return true
            }
            current = parent
        }
        return false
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
            timeout: ChatGPTExtractionDefaults.axWindowTimeout
        ) ?? element
    }

    private static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String] {
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        ) {
            return classes
        }
        guard let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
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
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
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
