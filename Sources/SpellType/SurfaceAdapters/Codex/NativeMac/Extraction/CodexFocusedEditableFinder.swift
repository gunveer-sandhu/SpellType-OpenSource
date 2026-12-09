import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

struct CodexFocusedEditableFinder {
    struct FocusedEditableCandidate<Element> {
        let element: Element
        let transcriptScope: CodexTranscriptScope<Element>?
        let role: String
        let subrole: String
        let description: String
        let title: String
        let placeholder: String
        let identifier: String
        let help: String
        let domIdentifier: String
        let domClasses: [String]
        let frame: CGRect
        let writingTarget: OpenAIDesktopWritingTarget
        let responseAnnotationIdentity: String?
        let taskTranscriptIsProvenEmpty: Bool

        var transcriptRoot: Element? {
            transcriptScope?.transcriptRoot
        }
    }

    static func find<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader,
        includeTaskTranscriptScope: Bool = true
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard !Task.isCancelled, let root else { return nil }
        let resolution = OpenAIDesktopSurfaceRouter.resolution(in: root, reader: reader)
        guard !Task.isCancelled,
              resolution.route == .codex,
              let writingTarget = resolution.writingTarget,
              let focusedEditable = resolution.focusedEditable else {
            return nil
        }
        return candidate(
            from: focusedEditable,
            reader: reader,
            focusConfirmed: true,
            codexMain: resolution.codexTranscriptBoundary,
            writingTarget: writingTarget,
            responseAnnotationIdentity:
                resolution.responseAnnotationIdentity,
            includeTaskTranscriptScope:
                includeTaskTranscriptScope,
            taskTranscriptIsProvenEmpty:
                resolution.routeProofVariant ==
                    .codexNewTaskHomeLandmarkMain
        )
    }

    static func candidate<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader,
        focusConfirmed: Bool,
        codexMain: Reader.Element?,
        writingTarget: OpenAIDesktopWritingTarget,
        responseAnnotationIdentity: String?,
        includeTaskTranscriptScope: Bool = true,
        taskTranscriptIsProvenEmpty: Bool = false
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard !Task.isCancelled else { return nil }
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard role == kAXTextAreaRole as String else {
            return nil
        }
        let hasAXFocus = reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) == true
        guard reader.boolAttribute(
            kAXEnabledAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) != false else {
            return nil
        }
        guard reader.boolAttribute(
            "AXEditable",
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) != false else {
            return nil
        }
        guard reader.isAttributeSettable(
            kAXValueAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) == true else {
            return nil
        }

        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let domClasses = domClasses(from: element, reader: reader)
        guard OpenAIDesktopSurfaceRouter.matchesComposerIdentity(
            domIdentifier: domIdentifier,
            domClasses: domClasses
        ),
              (focusConfirmed || hasAXFocus || domClasses.contains("ProseMirror-focused")) else {
            return nil
        }
        guard let frame = reader.frame(
                  of: element,
                  timeout: CodexExtractionDefaults.axTraversalTimeout
              ),
              frame.isFiniteNonEmpty else {
            return nil
        }

        let subrole = reader.stringAttribute(
            kAXSubroleAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let title = reader.stringAttribute(
            kAXTitleAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let placeholder = reader.stringAttribute(
            "AXPlaceholderValue",
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) ?? reader.stringAttribute(
            "AXPlaceholder",
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let identifier = reader.stringAttribute(
            kAXIdentifierAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let help = reader.stringAttribute(
            kAXHelpAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) ?? ""

        let transcriptScope: CodexTranscriptScope<Reader.Element>?
        switch writingTarget {
        case .taskComposer:
            if includeTaskTranscriptScope &&
                !taskTranscriptIsProvenEmpty {
                transcriptScope = codexMain.flatMap {
                    CodexTranscriptScopeResolver.resolve(
                        from: element,
                        within: $0,
                        reader: reader
                    )
                }
            } else {
                transcriptScope = nil
            }
        case .responseAnnotationComment:
            // Annotation context is bound to the exact response selection by
            // CodexResponseSelectionCaptureStore. The task transcript is not
            // part of that proof, so resolving its composer branch here adds
            // host traversal without adding any usable context.
            guard responseAnnotationIdentity != nil else { return nil }
            transcriptScope = nil
        }

        return FocusedEditableCandidate(
            element: element,
            transcriptScope: transcriptScope,
            role: role,
            subrole: subrole,
            description: description,
            title: title,
            placeholder: placeholder,
            identifier: identifier,
            help: help,
            domIdentifier: domIdentifier,
            domClasses: domClasses,
            frame: frame,
            writingTarget: writingTarget,
            responseAnnotationIdentity: responseAnnotationIdentity,
            taskTranscriptIsProvenEmpty:
                taskTranscriptIsProvenEmpty
        )
    }

    private static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String] {
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) {
            return classes.flatMap {
                $0.split(whereSeparator: \.isWhitespace).map(String.init)
            }
        }
        guard let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) else {
            return []
        }
        return classString.split(whereSeparator: \.isWhitespace).map(String.init)
    }
}

struct CodexTranscriptScope<Element> {
    let threadContainer: Element
    let transcriptRoot: Element
    let composerBranch: Element
}

enum CodexTranscriptScopeResolver {
    private static let ancestorMaxDepth = 40
    private static let threadContainerClass = "thread-scroll-container"

    static func resolve<Reader: AXReading>(
        from composer: Reader.Element,
        within codexMain: Reader.Element,
        reader: Reader
    ) -> CodexTranscriptScope<Reader.Element>? {
        var current = composer
        for _ in 0..<ancestorMaxDepth {
            guard !Task.isCancelled else { return nil }
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: CodexExtractionDefaults.axTraversalTimeout
            ) else {
                return nil
            }
            if domClasses(from: parent, reader: reader).contains(threadContainerClass) {
                return scope(
                    threadContainer: parent,
                    composerBranch: current,
                    reader: reader
                )
            }
            if reader.elementsEqual(parent, codexMain) {
                return nil
            }
            current = parent
        }
        return nil
    }

    private static func scope<Reader: AXReading>(
        threadContainer: Reader.Element,
        composerBranch: Reader.Element,
        reader: Reader
    ) -> CodexTranscriptScope<Reader.Element>? {
        guard !Task.isCancelled,
              let children = reader.children(
            of: threadContainer,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ), children.count == 2 else {
            return nil
        }
        let composerMatches = children.filter {
            reader.elementsEqual($0, composerBranch)
        }
        guard composerMatches.count == 1,
              let transcriptRoot = children.first(where: {
                  !reader.elementsEqual($0, composerBranch)
              }) else {
            return nil
        }
        return CodexTranscriptScope(
            threadContainer: threadContainer,
            transcriptRoot: transcriptRoot,
            composerBranch: composerBranch
        )
    }

    private static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String] {
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) {
            return classes.flatMap {
                $0.split(whereSeparator: \.isWhitespace).map(String.init)
            }
        }
        guard let classes = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: CodexExtractionDefaults.axTraversalTimeout
        ) else {
            return []
        }
        return classes.split(whereSeparator: \.isWhitespace).map(String.init)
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
