import ApplicationServices
import Foundation
import SpellTypeAccessibility

public enum OpenAIDesktopSurfaceRoute: Equatable, Sendable {
    case codex
    case chatGPT
    case unsupported
}

/// Why a pretyping OpenAI Desktop route read did not select a product surface.
/// A transient result means host focus publication is incomplete and permits
/// one focus-fenced retry. `definitivelyUnsupported` is positive focus evidence
/// for a non-writing control and must not be retried by Runtime.
public enum OpenAIDesktopRouteAcquisitionDisposition:
    Equatable,
    Sendable
{
    case available
    case transientlyUnavailable(
        OpenAIDesktopTransientRouteUnavailabilityReason
    )
    case definitivelyUnsupported
}

public enum OpenAIDesktopTransientRouteUnavailabilityReason:
    String,
    Equatable,
    Sendable
{
    case applicationRootMissing
    case focusedWindowMissing
    case focusedOwnerMissing
    case composerRouteAncestryMissing
    case composerRouteProofAmbiguous
    case accessibilityBridgeUnavailable
}

/// Content-free structural proof selected by the shared OpenAI Desktop
/// surface router. Runtime may record this fact, but product behavior remains
/// owned by the selected surface adapter.
public enum OpenAIDesktopRouteProofVariant:
    String,
    Equatable,
    Sendable
{
    case chatComposerFormApplicationDialog
    case chatComposerFormLandmarkRegion
    case chatComposerFormLandmarkMain
    case codexThreadContainerLandmarkMain
    case codexNewTaskHomeLandmarkMain
    case codexResponseAnnotationLandmarkMain
}

public enum OpenAIDesktopFocusOwnerProof: Equatable, Sendable {
    case focusedUIElement
    case uniqueFocusedDescendant
}

public enum OpenAIDesktopWritingTarget: Equatable, Sendable {
    case taskComposer
    case responseAnnotationComment
}

public struct OpenAIDesktopLiveSurfaceResolution {
    public let route: OpenAIDesktopSurfaceRoute
    public let routeAcquisitionDisposition:
        OpenAIDesktopRouteAcquisitionDisposition
    public let writingTarget: OpenAIDesktopWritingTarget?
    public let responseAnnotationIdentity: String?
    public let focusedEditable: AXUIElement?
    public let focusOwner: AXUIElement?
    public let focusOwnerProof: OpenAIDesktopFocusOwnerProof?
    public let routeProofVariant: OpenAIDesktopRouteProofVariant?

    public init(
        route: OpenAIDesktopSurfaceRoute,
        routeAcquisitionDisposition:
            OpenAIDesktopRouteAcquisitionDisposition,
        writingTarget: OpenAIDesktopWritingTarget?,
        responseAnnotationIdentity: String?,
        focusedEditable: AXUIElement?,
        focusOwner: AXUIElement?,
        focusOwnerProof: OpenAIDesktopFocusOwnerProof?,
        routeProofVariant: OpenAIDesktopRouteProofVariant? = nil
    ) {
        self.route = route
        self.routeAcquisitionDisposition =
            routeAcquisitionDisposition
        self.writingTarget = writingTarget
        self.responseAnnotationIdentity = responseAnnotationIdentity
        self.focusedEditable = focusedEditable
        self.focusOwner = focusOwner
        self.focusOwnerProof = focusOwnerProof
        self.routeProofVariant = routeProofVariant
    }
}

struct OpenAIDesktopSurfaceResolution<Element> {
    let route: OpenAIDesktopSurfaceRoute
    let routeAcquisitionDisposition:
        OpenAIDesktopRouteAcquisitionDisposition
    let writingTarget: OpenAIDesktopWritingTarget?
    let responseAnnotationIdentity: String?
    let focusedEditable: Element?
    let focusOwner: Element?
    let focusOwnerProof: OpenAIDesktopFocusOwnerProof?
    let routeProofVariant: OpenAIDesktopRouteProofVariant?
    let chatTranscriptBoundary: Element?
    let codexTranscriptBoundary: Element?
}

private struct FocusedComposerResolution<Element> {
    let focusedEditable: Element
    let focusOwner: Element
    let focusOwnerProof: OpenAIDesktopFocusOwnerProof
    let targetProof: OpenAIDesktopWritingTargetProof<Element>
}

private enum FocusedComposerSearch<Element> {
    case resolved(FocusedComposerResolution<Element>)
    case transientlyUnavailable(
        OpenAIDesktopTransientRouteUnavailabilityReason
    )
    case unsupportedFocus
}

private enum OpenAIDesktopWritingTargetProof<Element> {
    case taskComposer
    case responseAnnotationComment(
        annotationIdentity: String,
        codexMain: Element
    )

    var writingTarget: OpenAIDesktopWritingTarget {
        switch self {
        case .taskComposer:
            return .taskComposer
        case .responseAnnotationComment:
            return .responseAnnotationComment
        }
    }
}

private struct ResponseAnnotationsAttachmentProof {
    let count: Int

    var annotationIdentity: String {
        "response-annotations-attachment:\(count)"
    }
}

private enum OptionalResponseAnnotationMarkerProof {
    case absent
    case present(indices: Set<Int>)
}

private enum ResponseAnnotationsAttachmentSearch {
    case notFound
    case valid(ResponseAnnotationsAttachmentProof)
    case malformed
}

private struct ComposerRouteResolution<Element> {
    let route: OpenAIDesktopSurfaceRoute
    let disposition: OpenAIDesktopRouteAcquisitionDisposition
    let routeProofVariant: OpenAIDesktopRouteProofVariant?
    let chatTranscriptBoundary: Element?
    let codexTranscriptBoundary: Element?
}

private enum LegacyChatBoundaryProof<Element> {
    case applicationDialog(Element)
    case landmarkRegion(Element)

    var boundary: Element {
        switch self {
        case .applicationDialog(let boundary),
             .landmarkRegion(let boundary):
            return boundary
        }
    }

    var routeProofVariant: OpenAIDesktopRouteProofVariant {
        switch self {
        case .applicationDialog:
            return .chatComposerFormApplicationDialog
        case .landmarkRegion:
            return .chatComposerFormLandmarkRegion
        }
    }
}

public enum OpenAIDesktopSurfaceRouter {
    private static let traversalTimeout: Float = 0.03
    private static let focusPathMaxDepth = 8
    private static let ancestorMaxDepth = 40
    private static let focusedFallbackMaxDepth = 48
    private static let focusedFallbackChildrenLimit = 200
    private static let focusedFallbackNodeBudget = 2_500
    private static let codexThreadContainerClass = "thread-scroll-container"
    private static let codexNewTaskHomeMainClass =
        "[container-name:home-main-content]"
    private static let annotationOverlayClass =
        "paged-annotation-editor-enter"
    private static let annotationEditorDescription = "Note"

    public static func route(from axRoot: AXUIElement?) -> OpenAIDesktopSurfaceRoute {
        route(in: axRoot, reader: LiveAXReader())
    }

    public static func liveResolution(
        from axRoot: AXUIElement?
    ) -> OpenAIDesktopLiveSurfaceResolution {
        let resolution = resolution(in: axRoot, reader: LiveAXReader())
        return OpenAIDesktopLiveSurfaceResolution(
            route: resolution.route,
            routeAcquisitionDisposition:
                resolution.routeAcquisitionDisposition,
            writingTarget: resolution.writingTarget,
            responseAnnotationIdentity:
                resolution.responseAnnotationIdentity,
            focusedEditable: resolution.focusedEditable,
            focusOwner: resolution.focusOwner,
            focusOwnerProof: resolution.focusOwnerProof,
            routeProofVariant: resolution.routeProofVariant
        )
    }

    @_spi(Validation)
    public static func route<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> OpenAIDesktopSurfaceRoute {
        resolution(in: root, reader: reader).route
    }

    static func resolution<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> OpenAIDesktopSurfaceResolution<Reader.Element> {
        let focused: FocusedComposerResolution<Reader.Element>
        switch focusedComposerSearch(in: root, reader: reader) {
        case .resolved(let resolution):
            focused = resolution
        case .transientlyUnavailable(let reason):
            return OpenAIDesktopSurfaceResolution(
                route: .unsupported,
                routeAcquisitionDisposition:
                    .transientlyUnavailable(reason),
                writingTarget: nil,
                responseAnnotationIdentity: nil,
                focusedEditable: nil,
                focusOwner: nil,
                focusOwnerProof: nil,
                routeProofVariant: nil,
                chatTranscriptBoundary: nil,
                codexTranscriptBoundary: nil
            )
        case .unsupportedFocus:
            return OpenAIDesktopSurfaceResolution(
                route: .unsupported,
                routeAcquisitionDisposition:
                    .definitivelyUnsupported,
                writingTarget: nil,
                responseAnnotationIdentity: nil,
                focusedEditable: nil,
                focusOwner: nil,
                focusOwnerProof: nil,
                routeProofVariant: nil,
                chatTranscriptBoundary: nil,
                codexTranscriptBoundary: nil
            )
        }
        let focusedEditable = focused.focusedEditable
        let route: OpenAIDesktopSurfaceRoute
        let responseAnnotationIdentity: String?
        let chatTranscriptBoundary: Reader.Element?
        let codexTranscriptBoundary: Reader.Element?
        let routeProofVariant: OpenAIDesktopRouteProofVariant?
        let routeAcquisitionDisposition:
            OpenAIDesktopRouteAcquisitionDisposition
        switch focused.targetProof {
        case .taskComposer:
            let composerRoute = composerRouteResolution(
                from: focusedEditable,
                reader: reader
            )
            route = composerRoute.route
            routeAcquisitionDisposition = composerRoute.disposition
            responseAnnotationIdentity = nil
            routeProofVariant = composerRoute.routeProofVariant
            chatTranscriptBoundary = composerRoute.chatTranscriptBoundary
            codexTranscriptBoundary = composerRoute.codexTranscriptBoundary
        case .responseAnnotationComment(
            let annotationIdentity,
            let codexMain
        ):
            route = .codex
            routeAcquisitionDisposition = .available
            responseAnnotationIdentity = annotationIdentity
            routeProofVariant = .codexResponseAnnotationLandmarkMain
            chatTranscriptBoundary = nil
            codexTranscriptBoundary = codexMain
        }
        return OpenAIDesktopSurfaceResolution(
            route: route,
            routeAcquisitionDisposition:
                routeAcquisitionDisposition,
            writingTarget: focused.targetProof.writingTarget,
            responseAnnotationIdentity: responseAnnotationIdentity,
            focusedEditable: focusedEditable,
            focusOwner: focused.focusOwner,
            focusOwnerProof: focused.focusOwnerProof,
            routeProofVariant: routeProofVariant,
            chatTranscriptBoundary:
                chatTranscriptBoundary,
            codexTranscriptBoundary: codexTranscriptBoundary
        )
    }

    static func focusedComposer<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> Reader.Element? {
        guard case .resolved(let resolution) =
                focusedComposerSearch(in: root, reader: reader) else {
            return nil
        }
        return resolution.focusedEditable
    }

    public static func route<Reader: AXReading>(
        forFocusedEditable element: Reader.Element,
        reader: Reader
    ) -> OpenAIDesktopSurfaceRoute {
        guard let targetProof = writingTargetProof(
            for: element,
            reader: reader
        ) else {
            return .unsupported
        }

        if case .responseAnnotationComment = targetProof {
            return .codex
        }
        return composerRouteResolution(
            from: element,
            reader: reader
        ).route
    }

    /// Revalidates the exact editable inside an already-proven focus owner.
    /// This intentionally performs the same bounded, transcript-skipping
    /// uniqueness proof used by initial routing so a replaced or overlay
    /// composer cannot inherit a stale cached route.
    public static func uniqueComposer<Reader: AXReading>(
        inFocusOwner focusOwner: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        uniqueComposerDescendant(in: focusOwner, reader: reader)
    }

    /// Revalidates the proof that selected a cached focus owner. Direct
    /// AXFocusedUIElement proofs stay cheap. Chromium's generic AXFocused
    /// fallback repeats the bounded window-wide uniqueness proof so an overlay
    /// cannot leave a stale owner eligible for cached routing.
    public static func focusOwnerIsCurrent<Reader: AXReading>(
        _ focusOwner: Reader.Element,
        proof: OpenAIDesktopFocusOwnerProof,
        root: Reader.Element,
        focusedWindow: Reader.Element,
        reader: Reader
    ) -> Bool {
        let rootFocused = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: traversalTimeout
        )
        let windowFocused = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: focusedWindow,
            timeout: traversalTimeout
        )

        switch proof {
        case .focusedUIElement:
            if let rootFocused {
                return reader.elementsEqual(rootFocused, focusOwner)
            }
            guard let windowFocused else { return false }
            return reader.elementsEqual(windowFocused, focusOwner)

        case .uniqueFocusedDescendant:
            if let rootFocused,
               !reader.elementsEqual(rootFocused, focusOwner) {
                return false
            }
            if let windowFocused,
               !reader.elementsEqual(windowFocused, focusOwner) {
                return false
            }
            guard let uniqueFocusOwner = uniqueFocusedOwnerDescendant(
                in: focusedWindow,
                reader: reader
            ) else {
                return false
            }
            return reader.elementsEqual(uniqueFocusOwner, focusOwner)
        }
    }

    @_spi(Validation)
    public static func focusedChatTranscriptBoundary<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        composerRouteResolution(
            from: element,
            reader: reader
        ).chatTranscriptBoundary
    }

    private static func focusedComposerSearch<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> FocusedComposerSearch<Reader.Element> {
        guard !Task.isCancelled else {
            return .transientlyUnavailable(
                .focusedOwnerMissing
            )
        }
        guard let root else {
            return .transientlyUnavailable(
                .applicationRootMissing
            )
        }
        var observedExplicitFocus = false
        var rootFocusedComposer:
            FocusedComposerResolution<Reader.Element>?
        if let focused = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: traversalTimeout
        ) {
            observedExplicitFocus = true
            rootFocusedComposer = composerResolution(
                in: focused,
                focusOwner: focused,
                focusOwnerProof: .focusedUIElement,
                reader: reader
            )
        }
        guard let focusedWindow = reader.elementAttribute(
            kAXFocusedWindowAttribute,
            from: root,
            timeout: traversalTimeout
        ) else {
            return .transientlyUnavailable(
                .focusedWindowMissing
            )
        }
        if let rootFocusedComposer {
            return .resolved(rootFocusedComposer)
        }
        if let focused = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: focusedWindow,
            timeout: traversalTimeout
        ) {
            observedExplicitFocus = true
            if let resolution = composerResolution(
                in: focused,
                focusOwner: focused,
                focusOwnerProof: .focusedUIElement,
                reader: reader
            ) {
                return .resolved(resolution)
            }
        }
        guard let focusOwner = uniqueFocusedOwnerDescendant(
            in: focusedWindow,
            reader: reader
        ) else {
            return observedExplicitFocus
                ? .unsupportedFocus
                : .transientlyUnavailable(
                    .focusedOwnerMissing
                )
        }
        guard let focusedEditable = uniqueComposerDescendant(
            in: focusOwner,
            reader: reader
        ), let targetProof = writingTargetProof(
            for: focusedEditable,
            reader: reader
        ) else {
            return .unsupportedFocus
        }
        return .resolved(
            FocusedComposerResolution(
                focusedEditable: focusedEditable,
                focusOwner: focusOwner,
                focusOwnerProof: .uniqueFocusedDescendant,
                targetProof: targetProof
            )
        )
    }

    private static func composerResolution<Reader: AXReading>(
        in focusedScope: Reader.Element,
        focusOwner: Reader.Element,
        focusOwnerProof: OpenAIDesktopFocusOwnerProof,
        reader: Reader
    ) -> FocusedComposerResolution<Reader.Element>? {
        guard !Task.isCancelled else { return nil }
        let editable = editableOnFocusPath(
            from: focusedScope,
            reader: reader
        ) ?? uniqueComposerDescendant(
            in: focusedScope,
            reader: reader
        )
        guard let editable,
              let targetProof = writingTargetProof(
                  for: editable,
                  reader: reader
              ) else {
            return nil
        }
        return FocusedComposerResolution(
            focusedEditable: editable,
            focusOwner: focusOwner,
            focusOwnerProof: focusOwnerProof,
            targetProof: targetProof
        )
    }

    /// Chromium can omit AXFocusedUIElement while exposing one generic descendant
    /// as AXFocused. A focus owner is proof only when the entire bounded window
    /// scope contains exactly one such node. Once found, its subtree is deliberately
    /// left to the separate composer search.
    private static func uniqueFocusedOwnerDescendant<Reader: AXReading>(
        in root: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        guard !Task.isCancelled else { return nil }
        let roots: [Reader.Element]
        switch reader.childrenResult(of: root, timeout: traversalTimeout) {
        case .available(let children):
            guard children.count <= focusedFallbackChildrenLimit else {
                return nil
            }
            roots = children
        case .noValue, .failure:
            return nil
        }

        var matches: [Reader.Element] = []
        var visitedNodeCount = 0
        var traversalCompleted = true
        for child in roots.reversed() {
            guard !Task.isCancelled else { return nil }
            let childCompleted = collectFocusedOwners(
                in: child,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                matches: &matches
            )
            if matches.count >= 2 {
                return nil
            }
            traversalCompleted = traversalCompleted && childCompleted
        }
        return traversalCompleted && matches.count == 1 ? matches[0] : nil
    }

    private static func collectFocusedOwners<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        matches: inout [Reader.Element]
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        if matches.count >= 2 {
            return true
        }
        guard depth <= focusedFallbackMaxDepth,
              visitedNodeCount < focusedFallbackNodeBudget else {
            return false
        }
        visitedNodeCount += 1

        if reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: traversalTimeout
        ) == true {
            matches.append(element)
            return true
        }

        let children: [Reader.Element]
        switch reader.childrenResult(of: element, timeout: traversalTimeout) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return isKnownLeaf(element, reader: reader)
        case .failure:
            return false
        }

        if depth == focusedFallbackMaxDepth {
            return children.isEmpty
        }

        var traversalCompleted = children.count <= focusedFallbackChildrenLimit
        for child in children.prefix(focusedFallbackChildrenLimit).reversed() {
            let childCompleted = collectFocusedOwners(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                matches: &matches
            )
            if matches.count >= 2 {
                return true
            }
            traversalCompleted = traversalCompleted && childCompleted
        }
        return traversalCompleted
    }

    private static func uniqueComposerDescendant<Reader: AXReading>(
        in root: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        uniqueComposerDescendant(
            in: [root],
            reader: reader
        )
    }

    private static func uniqueComposerDescendant<Reader: AXReading>(
        in roots: [Reader.Element],
        reader: Reader
    ) -> Reader.Element? {
        guard !Task.isCancelled else { return nil }
        var matches: [Reader.Element] = []
        var visitedNodeCount = 0
        var traversalCompleted = true
        for root in roots.reversed() {
            guard !Task.isCancelled else { return nil }
            let rootCompleted = collectComposerDescendants(
                in: root,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                matches: &matches
            )
            if matches.count >= 2 {
                return nil
            }
            traversalCompleted = traversalCompleted && rootCompleted
        }
        return traversalCompleted && matches.count == 1 ? matches[0] : nil
    }

    /// Returns true only when the declared search scope was traversed completely.
    /// A sole match is not proof of uniqueness when a depth, child, or node bound
    /// omitted part of the scope.
    private static func collectComposerDescendants<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        matches: inout [Reader.Element]
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        if matches.count >= 2 {
            return true
        }
        guard depth <= focusedFallbackMaxDepth,
              visitedNodeCount < focusedFallbackNodeBudget else {
            return false
        }
        visitedNodeCount += 1

        if writingTargetProof(for: element, reader: reader) != nil {
            matches.append(element)
            return true
        }

        let isCodexThreadContainer = domClasses(
            from: element,
            reader: reader
        ).contains(codexThreadContainerClass)
        let children: [Reader.Element]
        switch reader.childrenResult(of: element, timeout: traversalTimeout) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return isKnownLeaf(element, reader: reader)
        case .failure:
            return false
        }

        if depth == focusedFallbackMaxDepth {
            return children.isEmpty
        }

        if isCodexThreadContainer {
            guard children.count >= 2,
                  children.count <= focusedFallbackChildrenLimit else {
                return false
            }
        }
        let childrenToSearch: ArraySlice<Reader.Element> = isCodexThreadContainer
            ? children.dropFirst()
            : children.prefix(focusedFallbackChildrenLimit)
        var traversalCompleted = children.count <= focusedFallbackChildrenLimit
        for child in childrenToSearch.reversed() {
            let childCompleted = collectComposerDescendants(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                matches: &matches
            )
            if matches.count >= 2 {
                return true
            }
            traversalCompleted = traversalCompleted && childCompleted
        }
        return traversalCompleted
    }

    private static func editableOnFocusPath<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var current = element
        for _ in 0..<focusPathMaxDepth {
            guard !Task.isCancelled else { return nil }
            if writingTargetProof(for: current, reader: reader) != nil {
                return current
            }
            guard let focused = reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: current,
                timeout: traversalTimeout
            ) else {
                return nil
            }
            current = focused
        }
        return nil
    }

    private static func writingTargetProof<Reader: AXReading>(
        for element: Reader.Element,
        reader: Reader
    ) -> OpenAIDesktopWritingTargetProof<Reader.Element>? {
        guard !Task.isCancelled,
              reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: traversalTimeout
        ) == kAXTextAreaRole as String,
        reader.boolAttribute(
            kAXEnabledAttribute,
            from: element,
            timeout: traversalTimeout
        ) != false,
        reader.boolAttribute(
            "AXEditable",
            from: element,
            timeout: traversalTimeout
        ) != false,
        reader.isAttributeSettable(
            kAXValueAttribute,
            from: element,
            timeout: traversalTimeout
        ) == true else {
            return nil
        }

        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: traversalTimeout
        ) ?? ""
        let domClasses = domClasses(from: element, reader: reader)
        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: traversalTimeout
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if description == annotationEditorDescription {
            return responseAnnotationAuthoringProof(
                for: element,
                domIdentifier: domIdentifier,
                domClasses: domClasses,
                reader: reader
            )
        }
        guard matchesComposerIdentity(
            domIdentifier: domIdentifier,
            domClasses: domClasses
        ) else {
            return nil
        }
        return .taskComposer
    }

    private static func responseAnnotationAuthoringProof<Reader: AXReading>(
        for element: Reader.Element,
        domIdentifier: String,
        domClasses: [String],
        reader: Reader
    ) -> OpenAIDesktopWritingTargetProof<Reader.Element>? {
        guard reader.boolAttribute(
                  kAXEnabledAttribute,
                  from: element,
                  timeout: traversalTimeout
              ) == true,
              reader.boolAttribute(
                  kAXFocusedAttribute,
                  from: element,
                  timeout: traversalTimeout
              ) == true,
              domIdentifier.isEmpty,
              domClasses.count == 2,
              Set(domClasses) == Set([
                  "ProseMirror",
                  "ProseMirror-focused",
              ]) else {
            return nil
        }

        guard let formAndOverlay = annotationFormAndOverlay(
            from: element,
            reader: reader
        ), annotationFormControlsAreExact(
            in: formAndOverlay.form,
            expectedEditor: element,
            reader: reader
        ), let markerProof = optionalResponseAnnotationMarkerProof(
            beside: formAndOverlay.overlay,
            reader: reader
        ) else {
            return nil
        }

        guard let webArea = ancestor(
                  of: formAndOverlay.overlay,
                  role: "AXWebArea",
                  reader: reader
              ),
              let codexMain = uniqueDescendant(
                  in: webArea,
                  reader: reader,
                  matching: { candidate in
                      reader.stringAttribute(
                          kAXSubroleAttribute,
                          from: candidate,
                          timeout: traversalTimeout
                      ) == "AXLandmarkMain"
                  }
              ),
              let mainComposer = uniqueComposerDescendant(
                  in: codexMain,
                  reader: reader
              ),
              case .taskComposer? = writingTargetProof(
                  for: mainComposer,
                  reader: reader
              ),
              let attachmentProof =
                responseAnnotationsAttachmentProof(
                    for: mainComposer,
                    reader: reader
              ),
              markerProofFitsAttachmentCount(
                  markerProof,
                  attachmentCount: attachmentProof.count
              ) else {
            return nil
        }
        let mainComposerRoute = composerRouteResolution(
            from: mainComposer,
            reader: reader
        )
        guard mainComposerRoute.route == .codex,
              let provenMain = mainComposerRoute.codexTranscriptBoundary,
              reader.elementsEqual(provenMain, codexMain),
              mainComposerRoute.chatTranscriptBoundary == nil else {
            return nil
        }

        return .responseAnnotationComment(
            annotationIdentity: attachmentProof.annotationIdentity,
            codexMain: codexMain
        )
    }

    private static func markerProofFitsAttachmentCount(
        _ markerProof: OptionalResponseAnnotationMarkerProof,
        attachmentCount: Int
    ) -> Bool {
        switch markerProof {
        case .absent:
            return attachmentCount > 0
        case .present(let indices):
            return !indices.isEmpty && indices.allSatisfy {
                $0 > 0 && $0 <= attachmentCount
            }
        }
    }

    private static func annotationFormAndOverlay<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> (form: Reader.Element, overlay: Reader.Element)? {
        var current = element
        var form: Reader.Element?
        for _ in 0..<12 {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: traversalTimeout
            ) else {
                return nil
            }
            if reader.stringAttribute(
                kAXSubroleAttribute,
                from: parent,
                timeout: traversalTimeout
            ) == "AXLandmarkForm" {
                guard form == nil else { return nil }
                form = parent
                if let markerAnchor =
                        structuralAnnotationMarkerAnchor(
                            outside: parent,
                            reader: reader
                        ) {
                    return (parent, markerAnchor)
                }
            }
            if domClasses(
                from: parent,
                reader: reader
            ).contains(annotationOverlayClass) {
                guard let form else { return nil }
                return (form, parent)
            }
            current = parent
        }
        return nil
    }

    /// Follows the single-child structural envelope outside the exact
    /// annotation form. It stops at either the numbered response marker or the
    /// detached overlay boundary exposed by Chromium. No presentation class,
    /// width, radius, color, or generated identifier is part of the proof.
    private static func structuralAnnotationMarkerAnchor<Reader: AXReading>(
        outside form: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var current = form
        var lastSingleChildAnchor: Reader.Element?
        for _ in 0..<8 {
            guard let parent = reader.elementAttribute(
                      kAXParentAttribute,
                      from: current,
                      timeout: traversalTimeout
                  ), case .available(let children) =
                    reader.childrenResult(
                        of: parent,
                        timeout: traversalTimeout
                    ) else {
                return nil
            }
            guard children.contains(where: {
                reader.elementsEqual($0, current)
            }) else {
                return lastSingleChildAnchor
            }
            let siblings = children.filter {
                !reader.elementsEqual($0, current)
            }
            if siblings.isEmpty {
                lastSingleChildAnchor = current
                current = parent
                continue
            }
            let markerIndices = siblings.compactMap {
                responseAnnotationMarkerIndex(
                    from: $0,
                    reader: reader
                )
            }
            if markerIndices.isEmpty {
                // The source marker can be virtualized while the focused
                // editor stays open. The last single-child anchor is still
                // corroborated later by the exact pending attachment.
                return lastSingleChildAnchor
            }
            guard markerIndices.count == siblings.count,
                  Set(markerIndices).count ==
                    markerIndices.count else {
                return nil
            }
            return current
        }
        return nil
    }

    private static func annotationFormControlsAreExact<Reader: AXReading>(
        in form: Reader.Element,
        expectedEditor: Reader.Element,
        reader: Reader
    ) -> Bool {
        var textAreas: [Reader.Element] = []
        var buttons: [(title: String, description: String)] = []
        var visitedNodeCount = 0
        guard collectAnnotationFormControls(
            in: form,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            textAreas: &textAreas,
            buttons: &buttons
        ), textAreas.count == 1,
           reader.elementsEqual(textAreas[0], expectedEditor) else {
            return false
        }
        let normalized = Set(buttons.map {
            "\($0.title.trimmingCharacters(in: .whitespacesAndNewlines))\u{1f}" +
                $0.description.trimmingCharacters(in: .whitespacesAndNewlines)
        })
        guard normalized.count == buttons.count else { return false }
        let createEmpty = Set([
            "\u{1f}Dictate",
        ])
        let createWithDraft = Set([
            "\u{1f}Comment",
        ])
        let createWithDraftAndDictate = Set([
            "\u{1f}Dictate",
            "\u{1f}Comment",
        ])
        return normalized == createEmpty
            || normalized == createWithDraft
            || normalized == createWithDraftAndDictate
    }

    private static func collectAnnotationFormControls<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        textAreas: inout [Reader.Element],
        buttons: inout [(title: String, description: String)]
    ) -> Bool {
        guard !Task.isCancelled,
              depth <= 12,
              visitedNodeCount < 256 else {
            return false
        }
        visitedNodeCount += 1
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: traversalTimeout
        ) ?? ""
        if role == kAXTextAreaRole as String {
            textAreas.append(element)
            return true
        }
        if role == kAXButtonRole as String {
            buttons.append((
                title: reader.stringAttribute(
                    kAXTitleAttribute,
                    from: element,
                    timeout: traversalTimeout
                ) ?? "",
                description: reader.stringAttribute(
                    kAXDescriptionAttribute,
                    from: element,
                    timeout: traversalTimeout
                ) ?? ""
            ))
            return true
        }

        switch reader.childrenResult(
            of: element,
            timeout: traversalTimeout
        ) {
        case .available(let children):
            guard children.count <= focusedFallbackChildrenLimit else {
                return false
            }
            if depth == 12 {
                return children.isEmpty
            }
            for child in children {
                guard collectAnnotationFormControls(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount,
                    textAreas: &textAreas,
                    buttons: &buttons
                ) else {
                    return false
                }
            }
            return true
        case .noValue:
            return isKnownLeaf(element, reader: reader)
        case .failure:
            return false
        }
    }

    private static func optionalResponseAnnotationMarkerProof<
        Reader: AXReading
    >(
        beside overlay: Reader.Element,
        reader: Reader
    ) -> OptionalResponseAnnotationMarkerProof? {
        guard let container = reader.elementAttribute(
                  kAXParentAttribute,
                  from: overlay,
                  timeout: traversalTimeout
              ),
              case .available(let children) = reader.childrenResult(
                  of: container,
                  timeout: traversalTimeout
              ),
              children.count <= focusedFallbackChildrenLimit,
              children.contains(where: {
                  reader.elementsEqual($0, overlay)
              }) else {
            return nil
        }
        let siblings = children.filter {
            !reader.elementsEqual($0, overlay)
        }
        guard !siblings.isEmpty else {
            return .absent
        }
        let markerIndices = siblings.compactMap {
            responseAnnotationMarkerIndex(
                from: $0,
                reader: reader
            )
        }
        guard markerIndices.count == siblings.count,
              Set(markerIndices).count == markerIndices.count else {
            return nil
        }
        return .present(indices: Set(markerIndices))
    }

    private static func responseAnnotationMarkerIndex<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> Int? {
        guard reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: traversalTimeout
        ) == kAXButtonRole as String else {
            return nil
        }
        let title = reader.stringAttribute(
            kAXTitleAttribute,
            from: element,
            timeout: traversalTimeout
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: traversalTimeout
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard title.isEmpty,
              let indexText = description
                .split(separator: " ")
                .last,
              let index = Int(indexText),
              index > 0,
              description == "Response annotation \(index)" else {
            return nil
        }
        return index
    }

    private static func responseAnnotationsAttachmentProof<
        Reader: AXReading
    >(
        for mainComposer: Reader.Element,
        reader: Reader
    ) -> ResponseAnnotationsAttachmentProof? {
        var current = mainComposer
        for _ in 0..<8 {
            guard !Task.isCancelled else { return nil }
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: traversalTimeout
            ) else {
                return nil
            }
            switch responseAnnotationsAttachmentSearch(
                in: parent,
                reader: reader
            ) {
            case .notFound:
                current = parent
            case .valid(let proof):
                return proof
            case .malformed:
                return nil
            }
        }
        return nil
    }

    private static func responseAnnotationsAttachmentSearch<
        Reader: AXReading
    >(
        in scope: Reader.Element,
        reader: Reader
    ) -> ResponseAnnotationsAttachmentSearch {
        guard !Task.isCancelled else { return .malformed }
        var popUpButtons: [Reader.Element] = []
        var visitedNodeCount = 0
        guard collectPopUpButtons(
            in: scope,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            popUpButtons: &popUpButtons
        ) else {
            return .malformed
        }
        let candidates = popUpButtons.filter { candidate in
            let title = reader.stringAttribute(
                kAXTitleAttribute,
                from: candidate,
                timeout: traversalTimeout
            )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.hasSuffix("Remove annotations attachment")
        }
        guard !candidates.isEmpty else { return .notFound }
        guard candidates.count == 1,
              let proof = exactResponseAnnotationsAttachmentProof(
                  from: candidates[0],
                  reader: reader
              ) else {
            return .malformed
        }
        return .valid(proof)
    }

    private static func collectPopUpButtons<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        popUpButtons: inout [Reader.Element]
    ) -> Bool {
        guard !Task.isCancelled,
              depth <= 3,
              visitedNodeCount < 128 else {
            return false
        }
        visitedNodeCount += 1
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: traversalTimeout
        ) ?? ""
        if role == kAXPopUpButtonRole as String {
            popUpButtons.append(element)
            return true
        }
        if role == kAXTextAreaRole as String {
            return true
        }
        switch reader.childrenResult(
            of: element,
            timeout: traversalTimeout
        ) {
        case .available(let children):
            guard children.count <= focusedFallbackChildrenLimit else {
                return false
            }
            if depth == 3 {
                return children.isEmpty
            }
            for child in children {
                guard collectPopUpButtons(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount,
                    popUpButtons: &popUpButtons
                ) else {
                    return false
                }
            }
            return true
        case .noValue:
            return isKnownLeaf(element, reader: reader)
        case .failure:
            return false
        }
    }

    private static func exactResponseAnnotationsAttachmentProof<
        Reader: AXReading
    >(
        from element: Reader.Element,
        reader: Reader
    ) -> ResponseAnnotationsAttachmentProof? {
        let title = reader.stringAttribute(
            kAXTitleAttribute,
            from: element,
            timeout: traversalTimeout
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: traversalTimeout
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard description.isEmpty,
              let count = responseAnnotationsAttachmentCount(
                  from: title
              ),
              case .available(let children) = reader.childrenResult(
                  of: element,
                  timeout: traversalTimeout
              ),
              children.count == 3,
              reader.stringAttribute(
                  kAXRoleAttribute,
                  from: children[0],
                  timeout: traversalTimeout
              ) == kAXImageRole as String,
              reader.stringAttribute(
                  kAXRoleAttribute,
                  from: children[1],
                  timeout: traversalTimeout
              ) == kAXGroupRole as String,
              exactSoleStaticText(
                  in: children[1],
                  reader: reader,
                  remainingWrapperDepth: 1
              ) == responseAnnotationsAttachmentLabel(count: count),
              exactRemoveAnnotationsButton(
                  children[2],
                  reader: reader
              ) else {
            return nil
        }
        return ResponseAnnotationsAttachmentProof(count: count)
    }

    private static func responseAnnotationsAttachmentCount(
        from title: String
    ) -> Int? {
        guard let countText = title.split(separator: " ").first,
              let count = Int(countText),
              count > 0 else {
            return nil
        }
        let label = responseAnnotationsAttachmentLabel(count: count)
        guard title ==
                "\(label) Remove annotations attachment" else {
            return nil
        }
        return count
    }

    private static func responseAnnotationsAttachmentLabel(
        count: Int
    ) -> String {
        "\(count) \(count == 1 ? "annotation" : "annotations")"
    }

    private static func exactRemoveAnnotationsButton<
        Reader: AXReading
    >(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        guard reader.stringAttribute(
                  kAXRoleAttribute,
                  from: element,
                  timeout: traversalTimeout
              ) == kAXButtonRole as String,
              (
                  reader.stringAttribute(
                      kAXTitleAttribute,
                      from: element,
                      timeout: traversalTimeout
                  ) ?? ""
              ).trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              (
                  reader.stringAttribute(
                      kAXDescriptionAttribute,
                      from: element,
                      timeout: traversalTimeout
                  ) ?? ""
              ).trimmingCharacters(
                  in: .whitespacesAndNewlines
              ) == "Remove annotations attachment",
              case .available(let children) = reader.childrenResult(
                  of: element,
                  timeout: traversalTimeout
              ),
              children.count == 1 else {
            return false
        }
        return reader.stringAttribute(
            kAXRoleAttribute,
            from: children[0],
            timeout: traversalTimeout
        ) == kAXImageRole as String
    }

    private static func exactSoleStaticText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        remainingWrapperDepth: Int
    ) -> String? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: traversalTimeout
        ) ?? ""
        if role == kAXStaticTextRole as String {
            return reader.stringAttribute(
                kAXValueAttribute,
                from: element,
                timeout: traversalTimeout
            )
        }
        guard remainingWrapperDepth >= 0,
              case .available(let children) = reader.childrenResult(
                  of: element,
                  timeout: traversalTimeout
              ),
              children.count == 1,
              let child = children.first else {
            return nil
        }
        return exactSoleStaticText(
            in: child,
            reader: reader,
            remainingWrapperDepth: remainingWrapperDepth - 1
        )
    }

    private static func ancestor<Reader: AXReading>(
        of element: Reader.Element,
        role: String,
        reader: Reader
    ) -> Reader.Element? {
        var current = element
        for _ in 0..<ancestorMaxDepth {
            guard !Task.isCancelled else { return nil }
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: traversalTimeout
            ) else {
                return nil
            }
            if reader.stringAttribute(
                kAXRoleAttribute,
                from: parent,
                timeout: traversalTimeout
            ) == role {
                return parent
            }
            current = parent
        }
        return nil
    }

    private static func uniqueDescendant<Reader: AXReading>(
        in root: Reader.Element,
        reader: Reader,
        matching predicate: (Reader.Element) -> Bool
    ) -> Reader.Element? {
        guard !Task.isCancelled else { return nil }
        var matches: [Reader.Element] = []
        var visitedNodeCount = 0
        let completed = collectDescendants(
            in: root,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            matches: &matches,
            matching: predicate
        )
        return completed && matches.count == 1 ? matches[0] : nil
    }

    private static func collectDescendants<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        matches: inout [Reader.Element],
        matching predicate: (Reader.Element) -> Bool
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        guard matches.count < 2,
              depth <= focusedFallbackMaxDepth,
              visitedNodeCount < focusedFallbackNodeBudget else {
            return matches.count >= 2
        }
        visitedNodeCount += 1
        if predicate(element) {
            matches.append(element)
            // A landmark boundary owns its subtree. Do not traverse the
            // transcript after finding it; continue only across siblings so
            // uniqueness stays proven without adding hot-path AX churn.
            return true
        }
        switch reader.childrenResult(
            of: element,
            timeout: traversalTimeout
        ) {
        case .available(let children):
            guard children.count <= focusedFallbackChildrenLimit else {
                return false
            }
            if depth == focusedFallbackMaxDepth {
                return children.isEmpty
            }
            var completed = true
            for child in children {
                completed = collectDescendants(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount,
                    matches: &matches,
                    matching: predicate
                ) && completed
                if matches.count >= 2 {
                    return true
                }
            }
            return completed
        case .noValue:
            return isKnownLeaf(element, reader: reader)
        case .failure:
            return false
        }
    }

    static func matchesComposerIdentity(
        domIdentifier: String,
        domClasses: [String]
    ) -> Bool {
        domIdentifier == "prompt-textarea" ||
            domClasses.contains("ProseMirror") ||
            domClasses.contains("ProseMirror-focused")
    }

    private static func isKnownLeaf<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: traversalTimeout
        ) ?? ""
        switch role {
        case "AXStaticText", "AXButton", "AXImage", "AXTextArea", "AXTextField",
             "AXLink", "AXCheckBox", "AXRadioButton":
            return true
        default:
            return false
        }
    }

    private static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String] {
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: traversalTimeout
        ) {
            return classes.flatMap { classString in
                classString.split(whereSeparator: \.isWhitespace).map(String.init)
            }
        }
        guard let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: traversalTimeout
        ) else {
            return []
        }
        return classString.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func composerRouteResolution<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> ComposerRouteResolution<Reader.Element> {
        let ancestry = composerAncestry(
            from: element,
            reader: reader
        )
        let hasChatStructuralEvidence =
            ancestry.hasComposerForm ||
            ancestry.legacyChatBoundary != nil
        let hasCodexStructuralEvidence =
            ancestry.codexThreadContainerCount > 0 ||
            ancestry.validCodexNewTaskHomeMainCount > 0
        if (hasChatStructuralEvidence && hasCodexStructuralEvidence) ||
            ancestry.codexThreadContainerCount > 1 ||
            ancestry.validCodexNewTaskHomeMainCount > 1 {
            return ComposerRouteResolution(
                route: .unsupported,
                disposition: .transientlyUnavailable(
                    .composerRouteProofAmbiguous
                ),
                routeProofVariant: nil,
                chatTranscriptBoundary: nil,
                codexTranscriptBoundary: nil
            )
        }

        if ancestry.hasComposerForm {
            if let legacyChatBoundary = ancestry.legacyChatBoundary {
                return ComposerRouteResolution(
                    route: .chatGPT,
                    disposition: .available,
                    routeProofVariant:
                        legacyChatBoundary.routeProofVariant,
                    chatTranscriptBoundary:
                        legacyChatBoundary.boundary,
                    codexTranscriptBoundary: nil
                )
            }
            if let landmarkMain = ancestry.landmarkMain {
                return ComposerRouteResolution(
                    route: .chatGPT,
                    disposition: .available,
                    routeProofVariant:
                        .chatComposerFormLandmarkMain,
                    chatTranscriptBoundary: landmarkMain,
                    codexTranscriptBoundary: nil
                )
            }
        }

        if ancestry.validCodexThreadContainerCount == 1,
           let landmarkMain = ancestry.landmarkMain {
            return ComposerRouteResolution(
                route: .codex,
                disposition: .available,
                routeProofVariant:
                    .codexThreadContainerLandmarkMain,
                chatTranscriptBoundary: nil,
                codexTranscriptBoundary: landmarkMain
            )
        }

        if ancestry.validCodexNewTaskHomeMainCount == 1,
           let landmarkMain = ancestry.landmarkMain {
            return ComposerRouteResolution(
                route: .codex,
                disposition: .available,
                routeProofVariant:
                    .codexNewTaskHomeLandmarkMain,
                chatTranscriptBoundary: nil,
                codexTranscriptBoundary: landmarkMain
            )
        }

        return ComposerRouteResolution(
            route: .unsupported,
            disposition: .transientlyUnavailable(
                .composerRouteAncestryMissing
            ),
            routeProofVariant: nil,
            chatTranscriptBoundary: nil,
            codexTranscriptBoundary: nil
        )
    }

    private static func composerAncestry<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> ComposerAncestry<Reader.Element> {
        var current = element
        var hasComposerForm = false
        var legacyChatBoundary:
            LegacyChatBoundaryProof<Reader.Element>?
        var landmarkMain: Reader.Element?
        var codexThreadContainerCount = 0
        var validCodexThreadContainerCount = 0
        var validCodexNewTaskHomeMainCount = 0

        for _ in 0..<ancestorMaxDepth {
            if Task.isCancelled {
                return ComposerAncestry(
                    hasComposerForm: false,
                    legacyChatBoundary: nil,
                    landmarkMain: nil,
                    codexThreadContainerCount: 0,
                    validCodexThreadContainerCount: 0,
                    validCodexNewTaskHomeMainCount: 0
                )
            }
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: traversalTimeout
            ) else {
                break
            }
            let subrole = reader.stringAttribute(
                kAXSubroleAttribute,
                from: parent,
                timeout: traversalTimeout
            ) ?? ""
            if domClasses(
                from: parent,
                reader: reader
            ).contains(codexThreadContainerClass) {
                codexThreadContainerCount += 1
                if hasExactCodexThreadContainerShape(
                    parent,
                    composerBranch: current,
                    reader: reader
                ) {
                    validCodexThreadContainerCount += 1
                }
            }
            switch subrole {
            case "AXLandmarkForm":
                hasComposerForm = true
            case "AXApplicationDialog":
                if legacyChatBoundary == nil {
                    legacyChatBoundary = .applicationDialog(parent)
                }
            case "AXLandmarkRegion":
                if legacyChatBoundary == nil {
                    legacyChatBoundary = .landmarkRegion(parent)
                }
            case "AXLandmarkMain":
                if hasProvenCodexNewTaskHomeShape(
                    parent,
                    composerBranch: current,
                    reader: reader
                ) {
                    validCodexNewTaskHomeMainCount += 1
                }
                landmarkMain = parent
                return ComposerAncestry(
                    hasComposerForm: hasComposerForm,
                    legacyChatBoundary: legacyChatBoundary,
                    landmarkMain: parent,
                    codexThreadContainerCount:
                        codexThreadContainerCount,
                    validCodexThreadContainerCount:
                        validCodexThreadContainerCount,
                    validCodexNewTaskHomeMainCount:
                        validCodexNewTaskHomeMainCount
                )
            default:
                break
            }
            current = parent
        }
        return ComposerAncestry(
            hasComposerForm: hasComposerForm,
            legacyChatBoundary: legacyChatBoundary,
            landmarkMain: landmarkMain,
            codexThreadContainerCount: codexThreadContainerCount,
            validCodexThreadContainerCount:
                validCodexThreadContainerCount,
            validCodexNewTaskHomeMainCount:
                validCodexNewTaskHomeMainCount
        )
    }

    private static func hasExactCodexThreadContainerShape<Reader: AXReading>(
        _ threadContainer: Reader.Element,
        composerBranch: Reader.Element,
        reader: Reader
    ) -> Bool {
        guard case .available(let children) = reader.childrenResult(
                  of: threadContainer,
                  timeout: traversalTimeout
              ),
              children.count == 2 else {
            return false
        }
        return children.filter {
            reader.elementsEqual($0, composerBranch)
        }.count == 1
    }

    /// Codex 26.730 publishes a zero-turn task on its home surface rather than
    /// inside the populated task's `thread-scroll-container`. Keep this proof
    /// separate from the established-task route: the home landmark must own
    /// exactly the focused composer branch and the captured Codex project
    /// prompt branch. Starter suggestions are intentionally optional because
    /// Codex removes that transient third child as soon as the user types.
    private static func hasProvenCodexNewTaskHomeShape<Reader: AXReading>(
        _ homeMain: Reader.Element,
        composerBranch: Reader.Element,
        reader: Reader
    ) -> Bool {
        guard domClasses(
                  from: homeMain,
                  reader: reader
              ).contains(codexNewTaskHomeMainClass),
              case .available(let homeChildren) = reader.childrenResult(
                  of: homeMain,
                  timeout: traversalTimeout
              ),
              homeChildren.count == 2,
              homeChildren.filter({
                  reader.elementsEqual($0, composerBranch)
              }).count == 1,
              let projectPromptBranch = homeChildren.first(where: {
                  !reader.elementsEqual($0, composerBranch)
              }),
              reader.stringAttribute(
                  kAXRoleAttribute,
                  from: projectPromptBranch,
                  timeout: traversalTimeout
              ) == "AXGroup",
              case .available(let promptChildren) = reader.childrenResult(
                  of: projectPromptBranch,
                  timeout: traversalTimeout
              ),
              (2...3).contains(promptChildren.count) else {
            return false
        }
        let observedRoles = promptChildren.map {
            reader.stringAttribute(
                kAXRoleAttribute,
                from: $0,
                timeout: traversalTimeout
            ) ?? ""
        }
        guard Array(observedRoles.prefix(2)) == [
                  "AXStaticText",
                  "AXPopUpButton",
              ],
              promptChildren.count == 2 || observedRoles[2] == "AXGroup",
              reader.stringAttribute(
                  kAXValueAttribute,
                  from: promptChildren[0],
                  timeout: traversalTimeout
              )?.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ) == "What should we build in" else {
            return false
        }
        return true
    }
}

private struct ComposerAncestry<Element> {
    let hasComposerForm: Bool
    let legacyChatBoundary: LegacyChatBoundaryProof<Element>?
    let landmarkMain: Element?
    let codexThreadContainerCount: Int
    let validCodexThreadContainerCount: Int
    let validCodexNewTaskHomeMainCount: Int
}
