import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

/// Reads structural facts owned by the focused Gmail body.
///
/// Chrome places quoted forward content after one direct `gmail_attr` child.
/// Safari exposes an empty reply body as exactly one direct `ahx` list. These
/// facts are host boundaries, not interpretations of user-authored text.
enum GmailComposeStructureExtractor {
    struct ChromeDirectChildEvidence<Element> {
        let element: Element
        let domClasses: Set<String>

        var isQuotedBoundary: Bool {
            domClasses.contains(chromeQuotedBoundaryClass)
        }
    }

    struct ChromeDirectChildrenRead<Element> {
        enum Availability: Equatable {
            case available
            case noValue
            case failure
        }

        let availability: Availability
        let evidence: [ChromeDirectChildEvidence<Element>]
        let totalChildCount: Int?
        let hitEvidenceLimit: Bool
    }

    struct ChromeAuthoredTextLeaf<Element> {
        let element: Element
        let role: String
        let text: String
    }

    struct ChromeAuthoredDirectNodeEvidence<Element> {
        let terminalTextLeaves:
            [ChromeAuthoredTextLeaf<Element>]
        let isQuotedBoundary: Bool
    }

    struct ChromeAuthoredStructureRead<Element> {
        enum Availability: Equatable {
            case available
            case unsupported
            case failure
            case nodeBudgetExceeded
        }

        let availability: Availability
        let authoredText: String?
        let directNodeEvidence:
            [ChromeAuthoredDirectNodeEvidence<Element>]
        let visitedNodeCount: Int
    }

    struct Read: Equatable {
        let provesEmptyDraft: Bool
        let responseModeProof: GmailResponseModeProof
        let selectionMatchesAuthoredBoundary: Bool

        static let unavailable = Read(
            provesEmptyDraft: false,
            responseModeProof: .unknown,
            selectionMatchesAuthoredBoundary: false
        )
    }

    static let chromeQuotedBoundaryClass = "gmail_attr"

    private static let chromeEmptyPopoutHostClass = "jKzJCd"
    private static let safariEmptyBodyListClass = "ahx"

    private struct ChromeAuthoredNodeRead<Element> {
        let role: String
        let text: String
        let terminalTextLeaves:
            [ChromeAuthoredTextLeaf<Element>]
        let isEmptyGroup: Bool
    }

    private enum ChromeAuthoredNodeReadAttempt<Element> {
        case success(ChromeAuthoredNodeRead<Element>)
        case unsupported
        case failure
        case nodeBudgetExceeded
    }

    static func chromeDirectChildren<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> ChromeDirectChildrenRead<Reader.Element> {
        switch reader.childrenResult(
            of: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            var evidence:
                [ChromeDirectChildEvidence<Reader.Element>] = []
            let limit =
                GmailExtractionDefaults
                    .chromeDirectChildEvidenceLimit
            for child in children.prefix(limit) {
                let childEvidence = ChromeDirectChildEvidence(
                    element: child,
                    domClasses:
                        GmailScopedStructureSearch.domClasses(
                            from: child,
                            reader: reader
                        )
                )
                evidence.append(childEvidence)
                if childEvidence.isQuotedBoundary {
                    break
                }
            }
            return ChromeDirectChildrenRead(
                availability: .available,
                evidence: evidence,
                totalChildCount: children.count,
                hitEvidenceLimit:
                    evidence.count == limit &&
                    !evidence.contains(where: \.isQuotedBoundary) &&
                    children.count > limit
            )
        case .noValue:
            return ChromeDirectChildrenRead(
                availability: .noValue,
                evidence: [],
                totalChildCount: nil,
                hitEvidenceLimit: false
            )
        case .failure:
            return ChromeDirectChildrenRead(
                availability: .failure,
                evidence: [],
                totalChildCount: nil,
                hitEvidenceLimit: false
            )
        }
    }

    static func chromeAuthoredStructure<Reader: AXReading>(
        from directChildren:
            ChromeDirectChildrenRead<Reader.Element>,
        reader: Reader
    ) -> ChromeAuthoredStructureRead<Reader.Element> {
        guard directChildren.availability == .available,
              !directChildren.hitEvidenceLimit else {
            return ChromeAuthoredStructureRead(
                availability:
                    directChildren.hitEvidenceLimit
                        ? .nodeBudgetExceeded
                        : .failure,
                authoredText: nil,
                directNodeEvidence: [],
                visitedNodeCount: 0
            )
        }

        let boundaryIndex =
            directChildren.evidence.firstIndex(
                where: \.isQuotedBoundary
            )
        let authoredEvidence:
            ArraySlice<
                ChromeDirectChildEvidence<
                    Reader.Element
                >
            >
        if let boundaryIndex {
            authoredEvidence =
                directChildren.evidence[..<boundaryIndex]
        } else if directChildren.totalChildCount ==
                    directChildren.evidence.count {
            authoredEvidence =
                directChildren.evidence[...]
        } else {
            return ChromeAuthoredStructureRead(
                availability: .failure,
                authoredText: nil,
                directNodeEvidence: [],
                visitedNodeCount: 0
            )
        }

        var remainingNodeBudget =
            GmailExtractionDefaults
                .chromeAuthoredStructureNodeBudget
        var authoredText = ""
        var nodeEvidence:
            [ChromeAuthoredDirectNodeEvidence<
                Reader.Element
            >] = []
        let directEvidence = Array(authoredEvidence)
        for (index, evidence) in directEvidence.enumerated() {
            let read = chromeAuthoredNode(
                evidence.element,
                directDOMClasses: evidence.domClasses,
                isDirectChild: true,
                reader: reader,
                depth: 0,
                remainingNodeBudget:
                    &remainingNodeBudget
            )
            let nodeRead: ChromeAuthoredNodeRead<
                Reader.Element
            >
            switch read {
            case .success(let value):
                nodeRead = value
            case .unsupported:
                return ChromeAuthoredStructureRead(
                    availability: .unsupported,
                    authoredText: nil,
                    directNodeEvidence: nodeEvidence,
                    visitedNodeCount:
                        GmailExtractionDefaults
                            .chromeAuthoredStructureNodeBudget -
                        remainingNodeBudget
                )
            case .failure:
                return ChromeAuthoredStructureRead(
                    availability: .failure,
                    authoredText: nil,
                    directNodeEvidence: nodeEvidence,
                    visitedNodeCount:
                        GmailExtractionDefaults
                            .chromeAuthoredStructureNodeBudget -
                        remainingNodeBudget
                )
            case .nodeBudgetExceeded:
                return ChromeAuthoredStructureRead(
                    availability: .nodeBudgetExceeded,
                    authoredText: nil,
                    directNodeEvidence: nodeEvidence,
                    visitedNodeCount:
                        GmailExtractionDefaults
                            .chromeAuthoredStructureNodeBudget
                )
            }

            authoredText += nodeRead.text
            if !nodeRead.isEmptyGroup,
               nodeRead.role == "AXGroup",
               index < directEvidence.index(
                   before: directEvidence.endIndex
               ) {
                authoredText += "\n"
            }
            nodeEvidence.append(
                ChromeAuthoredDirectNodeEvidence(
                    terminalTextLeaves:
                        nodeRead.terminalTextLeaves,
                    isQuotedBoundary: false
                )
            )
        }
        if boundaryIndex != nil {
            nodeEvidence.append(
                ChromeAuthoredDirectNodeEvidence(
                    terminalTextLeaves: [],
                    isQuotedBoundary: true
                )
            )
        }
        return ChromeAuthoredStructureRead(
            availability: .available,
            authoredText: authoredText,
            directNodeEvidence: nodeEvidence,
            visitedNodeCount:
                GmailExtractionDefaults
                    .chromeAuthoredStructureNodeBudget -
                remainingNodeBudget
        )
    }

    static func read<Reader: AXReading>(
        from element: Reader.Element,
        browserKind: GmailBrowserKind,
        selectedRange: GmailTextRange,
        userDraft: String,
        rawPostCaretContext: String,
        chromeDirectChildren:
            ChromeDirectChildrenRead<Reader.Element>?,
        chromeAuthoredStructure: inout
            ChromeAuthoredStructureRead<Reader.Element>?,
        reader: Reader
    ) -> Read {
        switch browserKind {
        case .chrome:
            guard let chromeDirectChildren else {
                return .unavailable
            }
            return chromeRead(
                directChildren: chromeDirectChildren,
                selectedRange: selectedRange,
                userDraft: userDraft,
                rawPostCaretContext:
                    rawPostCaretContext,
                authoredStructure:
                    &chromeAuthoredStructure,
                reader: reader
            )
        case .safari:
            let children: [Reader.Element]
            switch reader.childrenResult(
                of: element,
                timeout:
                    GmailExtractionDefaults.axTraversalTimeout
            ) {
            case .available(let values):
                children = values
            case .noValue, .failure:
                return .unavailable
            }
            return safariRead(
                children: children,
                selectedRange: selectedRange,
                reader: reader
            )
        }
    }

    private static func chromeRead<Reader: AXReading>(
        directChildren:
            ChromeDirectChildrenRead<Reader.Element>,
        selectedRange: GmailTextRange,
        userDraft: String,
        rawPostCaretContext: String,
        authoredStructure: inout
            ChromeAuthoredStructureRead<Reader.Element>?,
        reader: Reader
    ) -> Read {
        switch directChildren.availability {
        case .noValue:
            return Read(
                provesEmptyDraft:
                    selectedRange.location == 0 &&
                    selectedRange.length == 0 &&
                    GmailAXTextEquivalence
                        .normalizedForStructuralComparison(
                            userDraft
                        )
                        .isEmpty,
                responseModeProof: .unknown,
                selectionMatchesAuthoredBoundary: false
            )
        case .failure:
            return .unavailable
        case .available:
            break
        }
        let provesEmptyDraft =
            selectedRange.location == 0 &&
            selectedRange.length == 0 &&
            directChildren.totalChildCount == 0 &&
            GmailAXTextEquivalence
                .normalizedForStructuralComparison(
                    userDraft
                )
                .isEmpty

        let boundaryIndex =
            directChildren.evidence.firstIndex(
                where: \.isQuotedBoundary
            )
        let authoredEvidence:
            ArraySlice<
                ChromeDirectChildEvidence<
                    Reader.Element
                >
            >
        if let boundaryIndex {
            authoredEvidence =
                directChildren.evidence[..<boundaryIndex]
        } else if !directChildren.hitEvidenceLimit,
                  directChildren.totalChildCount ==
                    directChildren.evidence.count {
            authoredEvidence =
                directChildren.evidence[...]
        } else {
            return Read(
                provesEmptyDraft: provesEmptyDraft,
                responseModeProof: .unknown,
                selectionMatchesAuthoredBoundary: false
            )
        }

        let authoredPrefix: String?
        if boundaryIndex == nil,
           GmailAXTextEquivalence.isTrailingAXWhitespaceOnly(
               rawPostCaretContext
           ),
           let directText = chromeSimpleDirectAuthoredText(
               in: authoredEvidence,
               reader: reader
           ) {
            authoredPrefix = directText
        } else {
            if authoredStructure == nil {
                authoredStructure =
                    chromeAuthoredStructure(
                        from: directChildren,
                        reader: reader
                    )
            }
            authoredPrefix =
                authoredStructure?.availability ==
                    .available
                    ? authoredStructure?.authoredText
                    : nil
        }
        let selectionMatchesAuthoredBoundary =
            selectedRange.length == 0 &&
            authoredPrefix.map {
                GmailAXTextEquivalence
                    .normalizedForStructuralComparison(
                        $0
                    ) ==
                    GmailAXTextEquivalence
                    .normalizedForStructuralComparison(
                        userDraft
                    )
            } == true

        return Read(
            provesEmptyDraft: provesEmptyDraft,
            responseModeProof:
                boundaryIndex == nil ? .unknown : .forward,
            selectionMatchesAuthoredBoundary:
                selectionMatchesAuthoredBoundary
        )
    }

    private static func safariRead<Reader: AXReading>(
        children: [Reader.Element],
        selectedRange: GmailTextRange,
        reader: Reader
    ) -> Read {
        guard selectedRange.location == 0,
              selectedRange.length == 0,
              children.count == 1 else {
            return .unavailable
        }
        let onlyChild = children[0]
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: onlyChild,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        return Read(
            provesEmptyDraft:
                role == "AXList" &&
                GmailScopedStructureSearch.hasClass(
                    safariEmptyBodyListClass,
                    element: onlyChild,
                    reader: reader
                ),
            responseModeProof: .unknown,
            selectionMatchesAuthoredBoundary: false
        )
    }

    /// Reads the exact simple authored text and the ordered terminal leaves
    /// once. The one shared budget covers all direct nodes and descendants;
    /// callers reuse the resulting text for currentness and the leaves for
    /// placement geometry.
    private static func chromeAuthoredNode<
        Reader: AXReading
    >(
        _ element: Reader.Element,
        directDOMClasses: Set<String> = [],
        isDirectChild: Bool,
        reader: Reader,
        depth: Int,
        remainingNodeBudget: inout Int
    ) -> ChromeAuthoredNodeReadAttempt<
        Reader.Element
    > {
        guard depth <= 4 else {
            return .unsupported
        }
        guard remainingNodeBudget > 0 else {
            return .nodeBudgetExceeded
        }
        remainingNodeBudget -= 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout:
                GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        switch role {
        case "AXStaticText":
            guard case .available(let value) =
                reader.stringAttributeResult(
                    kAXValueAttribute,
                    from: element,
                    timeout:
                        GmailExtractionDefaults
                            .axTraversalTimeout
                ) else {
                return .failure
            }
            return .success(
                ChromeAuthoredNodeRead(
                    role: role,
                    text: value,
                    terminalTextLeaves: [
                        ChromeAuthoredTextLeaf(
                            element: element,
                            role: role,
                            text: value
                        ),
                    ],
                    isEmptyGroup: false
                )
            )

        case "AXImage":
            guard let description = reader.stringAttribute(
                kAXDescriptionAttribute,
                from: element,
                timeout:
                    GmailExtractionDefaults
                        .axTraversalTimeout
            ),
                  !description.isEmpty else {
                return .unsupported
            }
            return .success(
                ChromeAuthoredNodeRead(
                    role: role,
                    text: description,
                    terminalTextLeaves: [],
                    isEmptyGroup: false
                )
            )

        case "AXGroup", "AXLink":
            break

        default:
            return .unsupported
        }

        let attributes = [
            reader.stringAttribute(
                kAXValueAttribute,
                from: element,
                timeout:
                    GmailExtractionDefaults
                        .axTraversalTimeout
            ),
            reader.stringAttribute(
                kAXTitleAttribute,
                from: element,
                timeout:
                    GmailExtractionDefaults
                        .axTraversalTimeout
            ),
            reader.stringAttribute(
                kAXDescriptionAttribute,
                from: element,
                timeout:
                    GmailExtractionDefaults
                        .axTraversalTimeout
            ),
        ].compactMap { value in
            value?.isEmpty == false ? value : nil
        }

        switch reader.childrenResult(
            of: element,
            timeout:
                GmailExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children)
            where !children.isEmpty:
            var text = ""
            var leaves:
                [ChromeAuthoredTextLeaf<
                    Reader.Element
                >] = []
            for child in children {
                switch chromeAuthoredNode(
                    child,
                    isDirectChild: false,
                    reader: reader,
                    depth: depth + 1,
                    remainingNodeBudget:
                        &remainingNodeBudget
                ) {
                case .success(let childRead):
                    text += childRead.text
                    leaves +=
                        childRead.terminalTextLeaves
                case .unsupported:
                    return .unsupported
                case .failure:
                    return .failure
                case .nodeBudgetExceeded:
                    return .nodeBudgetExceeded
                }
            }
            return .success(
                ChromeAuthoredNodeRead(
                    role: role,
                    text: text,
                    terminalTextLeaves: leaves,
                    isEmptyGroup: false
                )
            )

        case .available, .noValue:
            if role == "AXGroup",
               isDirectChild {
                if directDOMClasses.contains(
                    chromeEmptyPopoutHostClass
                ) {
                    guard attributes.isEmpty else {
                        return .unsupported
                    }
                    return .success(
                        ChromeAuthoredNodeRead(
                            role: role,
                            text: "",
                            terminalTextLeaves: [],
                            isEmptyGroup: true
                        )
                    )
                }
                guard attributes.isEmpty else {
                    return .unsupported
                }
                return .success(
                    ChromeAuthoredNodeRead(
                        role: role,
                        text: "\n",
                        terminalTextLeaves: [],
                        isEmptyGroup: true
                    )
                )
            }
            guard let text = attributes.first else {
                return .unsupported
            }
            return .success(
                ChromeAuthoredNodeRead(
                    role: role,
                    text: text,
                    terminalTextLeaves:
                        role == "AXLink"
                        ? [
                            ChromeAuthoredTextLeaf(
                                element: element,
                                role: role,
                                text: text
                            ),
                        ]
                        : [],
                    isEmptyGroup: false
                )
            )

        case .failure:
            return .failure
        }
    }

    /// Chrome adds one AX-only trailing line break to captured new-message
    /// values. When the entire bounded direct-child list contains only simple
    /// authored leaves and no quote boundary, matching those leaves proves the
    /// caret is at the authored boundary without descending the draft tree.
    private static func chromeSimpleDirectAuthoredText<
        Reader: AXReading,
        Elements: Collection
    >(
        in elements: Elements,
        reader: Reader
    ) -> String? where
        Elements.Element ==
            ChromeDirectChildEvidence<Reader.Element> {
        var text = ""
        for evidence in elements {
            let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: evidence.element,
                timeout:
                    GmailExtractionDefaults
                        .axTraversalTimeout
            ) ?? ""
            switch role {
            case "AXStaticText":
                guard case .available(let value) =
                    reader.stringAttributeResult(
                        kAXValueAttribute,
                        from: evidence.element,
                        timeout:
                            GmailExtractionDefaults
                                .axTraversalTimeout
                    ) else {
                    return nil
                }
                text += value
            case "AXImage":
                guard let description = reader.stringAttribute(
                    kAXDescriptionAttribute,
                    from: evidence.element,
                    timeout:
                        GmailExtractionDefaults
                            .axTraversalTimeout
                ),
                      !description.isEmpty else {
                    return nil
                }
                text += description
            default:
                return nil
            }
        }
        return text
    }

}
