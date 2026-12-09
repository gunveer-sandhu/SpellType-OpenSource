import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

/// Reads the prior message owned by the focused Gmail response composer.
///
/// This extractor deliberately starts at the focused body and walks only to
/// its nearest Gmail message container. It does not crawl the web area or use
/// message text to distinguish content from Gmail chrome.
enum GmailPriorMessageContextExtractor {
    private enum ElementSearchResult<Element> {
        case found(Element)
        case notFound
        case truncated
        case readFailed
    }

    private enum BodyRead {
        case body(String)
        case empty
        case unsupportedStructure
        case truncated
        case readFailed
    }

    private struct BodyTextFragment {
        let text: String
        let frame: CGRect?
    }

    struct Read: Equatable {
        let contextEvidence:
            SurfaceContextEvidence<[ContextTextBlock]>

        static func notRead(
            continuityProof: SurfaceContextContinuityProof?
        ) -> Read {
            Read(
                contextEvidence: .notRead(
                    continuityProof: continuityProof
                )
            )
        }
    }

    private static let messageContainerClasses: Set<String> = [
        "h7",
        "ie",
        "j23lnd",
    ]
    private static let senderHeadingClasses: Set<String> = [
        "iw",
        "gFxsud",
    ]
    private static let chromeBodyClasses: Set<String> = [
        "a3s",
        "aiL",
    ]
    private static let safariBodyStartClass = "aHl"
    private static let safariBodyBoundaryClasses: Set<String> = [
        "yj6qo",
        "adL",
        "WhmR8e",
        "aoI",
    ]

    static func extract<Reader: AXReading>(
        from candidate:
            GmailFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        browserKind: GmailBrowserKind,
        composerOwnershipProof:
            GmailComposerOwnershipProof,
        responseModeProof: GmailResponseModeProof,
        chromeDirectChildren:
            GmailComposeStructureExtractor
                .ChromeDirectChildrenRead<
                    Reader.Element
                >?,
        reader: Reader
    ) -> Read {
        let continuityProof = conversationContinuityProof(
            pageURL: candidate.pageURL
        )
        if composerOwnershipProof ==
            .standaloneNewMessage {
            return Read(
                contextEvidence: .provenEmpty(
                    proof: SurfaceContextReadProof(
                        continuityProof:
                            continuityProof
                    )
                )
            )
        }
        guard composerOwnershipProof == .response else {
            return Read(
                contextEvidence: .unavailable(
                    SurfaceContextUnavailability(
                        reason: .unsupportedStructure,
                        continuityProof: continuityProof
                    )
                )
            )
        }

        if browserKind == .chrome,
           responseModeProof == .forward,
           let structuralForwardBody =
            chromeStructuralForwardBody(
                from: chromeDirectChildren,
                reader: reader
            ) {
            return read(
                from: structuralForwardBody,
                senderLabel: nil,
                continuityProof: continuityProof
            )
        }

        let priorMessageContainer: Reader.Element
        switch messageContainer(
            from: candidate.element,
            composerOwnershipProof:
                composerOwnershipProof,
            hasConversationContinuity: continuityProof != nil,
            reader: reader
        ) {
        case .found(let element):
            priorMessageContainer = element
        case .notFound:
            return Read(
                contextEvidence: .unavailable(
                    SurfaceContextUnavailability(
                        reason: .unsupportedStructure,
                        continuityProof: continuityProof
                    )
                )
            )
        case .truncated, .readFailed:
            return Read(
                contextEvidence: .unavailable(
                    SurfaceContextUnavailability(
                        reason: .readFailed,
                        continuityProof: continuityProof
                    )
                )
            )
        }

        let bodyRead: BodyRead
        switch browserKind {
        case .chrome:
            bodyRead = chromeBody(
                in: priorMessageContainer,
                reader: reader
            )
        case .safari:
            bodyRead = safariBody(
                in: priorMessageContainer,
                reader: reader
            )
        }

        switch bodyRead {
        case .body, .empty:
            break
        case .unsupportedStructure,
             .truncated,
             .readFailed:
            return read(
                from: bodyRead,
                senderLabel: nil,
                continuityProof: continuityProof
            )
        }

        let resolvedSenderLabel: String?
        switch senderLabel(
            in: priorMessageContainer,
            reader: reader
        ) {
        case .found(let label):
            resolvedSenderLabel = label
        case .notFound:
            resolvedSenderLabel = nil
        case .truncated:
            return read(
                from: .truncated,
                senderLabel: nil,
                continuityProof: continuityProof
            )
        case .readFailed:
            return read(
                from: .readFailed,
                senderLabel: nil,
                continuityProof: continuityProof
            )
        }

        return read(
            from: bodyRead,
            senderLabel: resolvedSenderLabel,
            continuityProof: continuityProof
        )
    }

    static func continuityProof<Element>(
        from candidate:
            GmailFocusedEditableFinder.FocusedEditableCandidate<Element>
    ) -> SurfaceContextContinuityProof? {
        conversationContinuityProof(pageURL: candidate.pageURL)
    }

    private static func chromeStructuralForwardBody<
        Reader: AXReading
    >(
        from directChildren:
            GmailComposeStructureExtractor
                .ChromeDirectChildrenRead<
                    Reader.Element
                >?,
        reader: Reader
    ) -> BodyRead? {
        guard let directChildren,
              directChildren.availability == .available,
              let boundary =
                directChildren.evidence.first(
                    where: \.isQuotedBoundary
                ) else {
            return nil
        }
        var fragments: [BodyTextFragment] = []
        var visitedNodeCount = 0
        switch collectStaticText(
            from: boundary.element,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            fragments: &fragments
        ) {
        case .truncated:
            return .truncated
        case .readFailed:
            return .readFailed
        case .found, .notFound:
            let body = mechanicallyReconstructedBody(
                fragments
            )
            return body.isEmpty ? .empty : .body(body)
        }
    }

    private static func read(
        from bodyRead: BodyRead,
        senderLabel: String?,
        continuityProof:
            SurfaceContextContinuityProof?
    ) -> Read {
        let proof = SurfaceContextReadProof(
            continuityProof: continuityProof
        )
        switch bodyRead {
        case .body(let body):
            return Read(
                contextEvidence: .proven(
                    [
                        ContextTextBlock(
                            text: body,
                            proximityRank: 1,
                            speakerLabel: senderLabel
                        ),
                    ],
                    proof: proof
                )
            )
        case .empty:
            return Read(
                contextEvidence: .provenEmpty(
                    proof: proof
                )
            )
        case .unsupportedStructure:
            return Read(
                contextEvidence: .unavailable(
                    SurfaceContextUnavailability(
                        reason: .unsupportedStructure,
                        continuityProof: continuityProof
                    )
                )
            )
        case .truncated:
            return Read(
                contextEvidence: .unavailable(
                    SurfaceContextUnavailability(
                        reason: .readFailed,
                        continuityProof: continuityProof
                    )
                )
            )
        case .readFailed:
            return Read(
                contextEvidence: .unavailable(
                    SurfaceContextUnavailability(
                        reason: .readFailed,
                        continuityProof: continuityProof
                    )
                )
            )
        }
    }

    private static func nearestMessageContainer<Reader: AXReading>(
        from focusedBody: Reader.Element,
        reader: Reader
    ) -> ElementSearchResult<Reader.Element> {
        var current = reader.elementAttribute(
            kAXParentAttribute,
            from: focusedBody,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        )
        var depth = 0
        while let element = current,
              depth < GmailExtractionDefaults.focusPathMaxDepth {
            if hasClasses(
                messageContainerClasses,
                element: element,
                reader: reader
            ) {
                return .found(element)
            }
            let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: element,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            ) ?? ""
            if role == "AXWebArea" || role == kAXWindowRole as String {
                return .notFound
            }
            current = reader.elementAttribute(
                kAXParentAttribute,
                from: element,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            )
            depth += 1
        }
        return current == nil ? .notFound : .truncated
    }

    private static func messageContainer<Reader: AXReading>(
        from focusedBody: Reader.Element,
        composerOwnershipProof:
            GmailComposerOwnershipProof,
        hasConversationContinuity: Bool,
        reader: Reader
    ) -> ElementSearchResult<Reader.Element> {
        switch nearestMessageContainer(
            from: focusedBody,
            reader: reader
        ) {
        case .found(let element):
            return .found(element)
        case .readFailed:
            return .readFailed
        case .truncated:
            return .truncated
        case .notFound:
            break
        }

        guard composerOwnershipProof == .response,
              hasConversationContinuity else {
            return .notFound
        }
        switch GmailScopedStructureSearch
            .nearestUniqueSiblingDescendant(
                from: focusedBody,
                reader: reader,
                matches: { element in
                    GmailScopedStructureSearch.hasClasses(
                        messageContainerClasses,
                        element: element,
                        reader: reader
                    )
                }
            ) {
        case .found(let element):
            return .found(element)
        case .notFound, .ambiguous:
            return .notFound
        case .truncated:
            return .truncated
        case .readFailed:
            return .readFailed
        }
    }

    private static func chromeBody<Reader: AXReading>(
        in messageContainer: Reader.Element,
        reader: Reader
    ) -> BodyRead {
        var visitedNodeCount = 0
        let search = firstDescendant(
            in: messageContainer,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            matches: { element in
                hasClasses(
                    chromeBodyClasses,
                    element: element,
                    reader: reader
                )
            }
        )
        let bodyContainer: Reader.Element
        switch search {
        case .found(let element):
            bodyContainer = element
        case .notFound:
            return .unsupportedStructure
        case .truncated:
            return .truncated
        case .readFailed:
            return .readFailed
        }

        var fragments: [BodyTextFragment] = []
        var bodyVisitedNodeCount = 0
        switch collectStaticText(
            from: bodyContainer,
            reader: reader,
            depth: 0,
            visitedNodeCount: &bodyVisitedNodeCount,
            fragments: &fragments
        ) {
        case .truncated:
            return .truncated
        case .readFailed:
            return .readFailed
        case .found, .notFound:
            let body = mechanicallyReconstructedBody(
                fragments
            )
            return body.isEmpty ? .empty : .body(body)
        }
    }

    private static func safariBody<Reader: AXReading>(
        in messageContainer: Reader.Element,
        reader: Reader
    ) -> BodyRead {
        let children: [Reader.Element]
        switch reader.childrenResult(
            of: messageContainer,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let values):
            children = values
        case .noValue:
            return .unsupportedStructure
        case .failure:
            return .readFailed
        }
        guard children.count <=
                GmailExtractionDefaults
                    .fallbackChildrenLimit else {
            return .truncated
        }

        guard let bodyStartIndex = children.firstIndex(where: {
            hasClass(
                safariBodyStartClass,
                element: $0,
                reader: reader
            )
        }) else {
            return .unsupportedStructure
        }
        let bodyRangeStart = children.index(after: bodyStartIndex)
        guard let bodyRangeEnd =
            children[bodyRangeStart...].firstIndex(where: {
            !domClasses(from: $0, reader: reader)
                .isDisjoint(with: safariBodyBoundaryClasses)
        }) else {
            return .unsupportedStructure
        }

        var fragments: [BodyTextFragment] = []
        var visitedNodeCount = 0
        for element in children[bodyRangeStart..<bodyRangeEnd] {
            switch collectStaticText(
                from: element,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                fragments: &fragments
            ) {
            case .truncated:
                return .truncated
            case .readFailed:
                return .readFailed
            case .found, .notFound:
                continue
            }
        }
        let body = mechanicallyReconstructedBody(
            fragments
        )
        return body.isEmpty ? .empty : .body(body)
    }

    private static func senderLabel<Reader: AXReading>(
        in messageContainer: Reader.Element,
        reader: Reader
    ) -> ElementSearchResult<String> {
        var visitedNodeCount = 0
        let search = firstDescendant(
            in: messageContainer,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            matches: { element in
                let role = reader.stringAttribute(
                    kAXRoleAttribute,
                    from: element,
                    timeout: GmailExtractionDefaults.axTraversalTimeout
                ) ?? ""
                return role == "AXHeading" &&
                    hasClasses(
                        senderHeadingClasses,
                        element: element,
                        reader: reader
                )
            }
        )
        let heading: Reader.Element
        switch search {
        case .found(let element):
            heading = element
        case .notFound:
            return .notFound
        case .truncated:
            return .truncated
        case .readFailed:
            return .readFailed
        }
        let rawLabel = reader.stringAttribute(
            kAXTitleAttribute,
            from: heading,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? reader.stringAttribute(
            kAXValueAttribute,
            from: heading,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        return rawLabel.isEmpty
            ? .notFound
            : .found(rawLabel)
    }

    private static func firstDescendant<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        matches: (Reader.Element) -> Bool
    ) -> ElementSearchResult<Reader.Element> {
        guard depth <= GmailExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount <
                GmailExtractionDefaults.priorContextNodeBudget else {
            return .truncated
        }
        visitedNodeCount += 1
        if matches(element) {
            return .found(element)
        }

        switch reader.childrenResult(
            of: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            for child in children.prefix(
                GmailExtractionDefaults.fallbackChildrenLimit
            ) {
                switch firstDescendant(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount,
                    matches: matches
                ) {
                case .found(let found):
                    return .found(found)
                case .notFound:
                    continue
                case .truncated:
                    return .truncated
                case .readFailed:
                    return .readFailed
                }
            }
            return children.count >
                GmailExtractionDefaults.fallbackChildrenLimit
                ? .truncated
                : .notFound
        case .noValue:
            return .notFound
        case .failure:
            return .readFailed
        }
    }

    @discardableResult
    private static func collectStaticText<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        fragments: inout [BodyTextFragment]
    ) -> ElementSearchResult<Reader.Element> {
        guard depth <= GmailExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount <
                GmailExtractionDefaults.priorContextNodeBudget else {
            return .truncated
        }
        visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        if role == "AXStaticText" {
            let value = reader.stringAttribute(
                kAXValueAttribute,
                from: element,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            ) ?? ""
            if !value.isEmpty {
                let candidateFrame = reader.frame(
                    of: element,
                    timeout:
                        GmailExtractionDefaults.axTraversalTimeout
                )
                let frame = candidateFrame.flatMap {
                    isUsableTextFrame($0) ? $0 : nil
                }
                fragments.append(
                    BodyTextFragment(
                        text: value,
                        frame: frame
                    )
                )
                return .found(element)
            }
        }

        switch reader.childrenResult(
            of: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            var foundText = false
            for child in children.prefix(
                GmailExtractionDefaults.fallbackChildrenLimit
            ) {
                switch collectStaticText(
                    from: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount,
                    fragments: &fragments
                ) {
                case .found:
                    foundText = true
                case .notFound:
                    continue
                case .truncated:
                    return .truncated
                case .readFailed:
                    return .readFailed
                }
            }
            guard children.count <=
                    GmailExtractionDefaults
                        .fallbackChildrenLimit else {
                return .truncated
            }
            return foundText ? .found(element) : .notFound
        case .noValue:
            return .notFound
        case .failure:
            return .readFailed
        }
    }

    private static func mechanicallyReconstructedBody(
        _ fragments: [BodyTextFragment]
    ) -> String {
        var body = ""
        var previous: BodyTextFragment?
        for fragment in fragments {
            if let previous {
                if let previousFrame = previous.frame,
                   let currentFrame = fragment.frame,
                   isSameVisualLine(
                       previousFrame,
                       currentFrame
                   ) {
                    body += inlineSeparator(
                        previous: previous,
                        current: fragment
                    )
                } else {
                    body += "\n"
                }
            }
            body += fragment.text
            previous = fragment
        }
        return body
    }

    private static func inlineSeparator(
        previous: BodyTextFragment,
        current: BodyTextFragment
    ) -> String {
        if previous.text.last?.isWhitespace == true ||
            current.text.first?.isWhitespace == true {
            return ""
        }
        guard let previousFrame = previous.frame,
              let currentFrame = current.frame else {
            return ""
        }
        return currentFrame.minX - previousFrame.maxX > 2
            ? " "
            : ""
    }

    private static func isSameVisualLine(
        _ lhs: CGRect,
        _ rhs: CGRect
    ) -> Bool {
        let verticalOverlap = max(
            0,
            min(lhs.maxY, rhs.maxY) -
                max(lhs.minY, rhs.minY)
        )
        let minimumHeight = max(
            1,
            min(lhs.height, rhs.height)
        )
        return verticalOverlap / minimumHeight >= 0.55
    }

    private static func isUsableTextFrame(
        _ frame: CGRect
    ) -> Bool {
        !frame.isNull &&
            !frame.isInfinite &&
            frame.origin.x.isFinite &&
            frame.origin.y.isFinite &&
            frame.width.isFinite &&
            frame.height.isFinite &&
            frame.width >= 0 &&
            frame.height > 0
    }

    /// Gmail thread URLs expose the host-owned conversation boundary in their
    /// fragment path. A compose query is intentionally excluded because it
    /// identifies a compose window, not the underlying thread.
    private static func conversationContinuityProof(
        pageURL: String
    ) -> SurfaceContextContinuityProof? {
        let normalizedURL = pageURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "?compose=")
            .first ?? ""
        guard let components = URLComponents(string: normalizedURL),
              components.host?.lowercased() == "mail.google.com",
              let fragment = components.fragment?
                .components(separatedBy: "?")
                .first else {
            return nil
        }
        let fragmentSegments = fragment
            .split(separator: "/", omittingEmptySubsequences: true)
        guard fragmentSegments.count >= 2 else {
            return nil
        }
        return SurfaceContextContinuityProof(
            opaqueIdentity: [
                components.path,
                fragmentSegments.map(String.init).joined(separator: "/"),
            ].joined(separator: "#")
        )
    }

    private static func hasClass<Reader: AXReading>(
        _ expectedClass: String,
        element: Reader.Element,
        reader: Reader
    ) -> Bool {
        domClasses(from: element, reader: reader)
            .contains(expectedClass)
    }

    private static func hasClasses<Reader: AXReading>(
        _ expectedClasses: Set<String>,
        element: Reader.Element,
        reader: Reader
    ) -> Bool {
        expectedClasses.isSubset(
            of: domClasses(from: element, reader: reader)
        )
    }

    private static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> Set<String> {
        let rawValues: [String]
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
            rawValues = classes
        } else if let classes = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
            rawValues = [classes]
        } else {
            return []
        }
        return Set(rawValues.flatMap { value in
            value
                .split(separator: ",")
                .map {
                    $0.trimmingCharacters(
                        in: CharacterSet(charactersIn: " []\n\t")
                    )
                }
                .filter { !$0.isEmpty }
        })
    }
}
