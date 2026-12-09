import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

/// Reads product-relevant structure inside the focused Gmail composer.
///
/// The read follows the focused body's ancestor corridor, scanning only sibling
/// subtrees and stopping at the owning Gmail web area. Local composer evidence
/// is completed at the nearest `aoI`; response subjects may then be resolved at
/// the nearest complete outer sibling level. The authored body is never crawled,
/// and localized labels are never interpreted.
enum GmailComposerStructureExtractor {
    struct Read {
        let responseSubject: String?
        let standaloneSubject: String?
        let responseModeProof: GmailResponseModeProof
        let composerOwnershipProof:
            GmailComposerOwnershipProof
        let isComplete: Bool

        static let unavailable = Read(
            responseSubject: nil,
            standaloneSubject: nil,
            responseModeProof: .unknown,
            composerOwnershipProof: .unknown,
            isComplete: false
        )

        func subject(
            for ownershipProof:
                GmailComposerOwnershipProof
        ) -> String {
            switch ownershipProof {
            case .response:
                return responseSubject ?? ""
            case .standaloneNewMessage:
                return standaloneSubject ?? ""
            case .unknown:
                return responseSubject ??
                    standaloneSubject ??
                    ""
            }
        }
    }

    private static let composerContainerClass = "aoI"
    private static let responseSubjectHeadingClass = "hP"
    private static let standaloneSubjectFieldClass = "aoT"
    private static let responseControlClasses: Set<String> = [
        "J-JN-M-I",
        "J-J5-Ji",
        "Un",
        "L3",
    ]
    private static let forwardResponseControlClass =
        "J-JN-M-I-JW"

    private struct SemanticEvidence<Element> {
        var responseSubjectHeadings: [Element] = []
        var standaloneSubjectFields: [Element] = []
        var responseControls: [Element] = []

        mutating func merge(
            _ other: SemanticEvidence<Element>
        ) {
            responseSubjectHeadings.append(
                contentsOf:
                    other.responseSubjectHeadings
            )
            standaloneSubjectFields.append(
                contentsOf:
                    other.standaloneSubjectFields
            )
            responseControls.append(
                contentsOf: other.responseControls
            )
        }

        var isAmbiguous: Bool {
            responseSubjectHeadings.count > 1 ||
                standaloneSubjectFields.count > 1 ||
                responseControls.count > 1 ||
                (
                    !standaloneSubjectFields.isEmpty &&
                    (
                        !responseSubjectHeadings
                            .isEmpty ||
                        !responseControls.isEmpty
                    )
                )
        }
    }

    private struct SemanticLevelRead<Element> {
        let evidence: SemanticEvidence<Element>
        let completion:
            GmailScopedStructureSearch
                .TraversalCompletion
    }

    private struct SemanticScopeRead<Element> {
        let localEvidence: SemanticEvidence<Element>
        let localCompletion:
            GmailScopedStructureSearch
                .TraversalCompletion
        let reachedComposerContainer: Bool
        let responseSubject:
            GmailScopedStructureSearch.Result<Element>
    }

    static func read<Reader: AXReading>(
        from focusedBody: Reader.Element,
        webArea: Reader.Element,
        composerPresentation: GmailComposerPresentation,
        reader: Reader
    ) -> Read {
        let scopeRead = semanticScopeRead(
            from: focusedBody,
            webArea: webArea,
            reader: reader
        )

        let localEvidence = scopeRead.localEvidence
        let localStructureIsComplete =
            scopeRead.localCompletion == .complete &&
            scopeRead.reachedComposerContainer
        let localEvidenceIsExact =
            localStructureIsComplete &&
            !localEvidence.isAmbiguous

        let responseSubject =
            scopeRead.responseSubject.foundElement.map {
                exactResponseSubject(
                    from: $0,
                    reader: reader
                )
            }
        let standaloneSubject =
            localEvidenceIsExact &&
            localEvidence.standaloneSubjectFields
                .count == 1
                ? exactStandaloneSubject(
                    from:
                        localEvidence
                        .standaloneSubjectFields[0],
                    reader: reader
                )
                : nil
        let hasForwardControl =
            localEvidenceIsExact &&
            localEvidence.responseControls.count == 1 &&
            localEvidence.responseControls.contains { element in
                GmailScopedStructureSearch.hasClass(
                    forwardResponseControlClass,
                    element: element,
                    reader: reader
                )
            }
        let responseModeProof: GmailResponseModeProof =
            hasForwardControl ? .forward : .unknown

        let hasResponseControl =
            localEvidenceIsExact &&
            localEvidence.responseControls.count == 1
        let hasResponseSubject =
            scopeRead.responseSubject.foundElement != nil
        let hasStandaloneSubject =
            localEvidenceIsExact &&
            localEvidence.standaloneSubjectFields.count == 1
        let hasConflictingLocalSemantics =
            hasStandaloneSubject &&
            (
                hasResponseControl ||
                !localEvidence
                    .responseSubjectHeadings.isEmpty
            )
        let composerOwnershipProof:
            GmailComposerOwnershipProof
        if composerPresentation == .inlineResponse {
            composerOwnershipProof = .response
        } else if !hasConflictingLocalSemantics,
                  hasResponseControl ||
                    hasResponseSubject {
            composerOwnershipProof = .response
        } else if composerPresentation ==
                    .standalone,
                  hasStandaloneSubject,
                  !hasResponseControl,
                  !hasResponseSubject {
            composerOwnershipProof =
                .standaloneNewMessage
        } else {
            composerOwnershipProof = .unknown
        }

        return Read(
            responseSubject: responseSubject,
            standaloneSubject: standaloneSubject,
            responseModeProof: responseModeProof,
            composerOwnershipProof:
                composerOwnershipProof,
            isComplete:
                localStructureIsComplete &&
                scopeRead.responseSubject
                    .completedWithoutCapacityFailure
        )
    }

    private static func semanticScopeRead<
        Reader: AXReading
    >(
        from focusedBody: Reader.Element,
        webArea: Reader.Element,
        reader: Reader
    ) -> SemanticScopeRead<Reader.Element> {
        var branch = focusedBody
        var focusDepth = 0
        var visitedNodeCount = 0
        var localEvidence =
            SemanticEvidence<Reader.Element>()
        var reachedComposerContainer = false

        while focusDepth <
                GmailExtractionDefaults
                    .fallbackMaxDepth {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: branch,
                timeout:
                    GmailExtractionDefaults
                        .axTraversalTimeout
            ) else {
                return SemanticScopeRead(
                    localEvidence: localEvidence,
                    localCompletion: .readFailed,
                    reachedComposerContainer:
                        reachedComposerContainer,
                    responseSubject: .readFailed
                )
            }
            let levelRead = semanticLevelRead(
                parent: parent,
                excluding: branch,
                reader: reader,
                visitedNodeCount:
                    &visitedNodeCount
            )
            let parentRole = reader.stringAttribute(
                kAXRoleAttribute,
                from: parent,
                timeout:
                    GmailExtractionDefaults
                        .axTraversalTimeout
            ) ?? ""
            let isComposerContainer =
                parentRole == "AXGroup" &&
                GmailScopedStructureSearch.hasClass(
                    composerContainerClass,
                    element: parent,
                    reader: reader
                )
            let isWebArea =
                reader.elementsEqual(parent, webArea) ||
                parentRole == "AXWebArea"

            if !reachedComposerContainer {
                guard levelRead.completion ==
                        .complete else {
                    return SemanticScopeRead(
                        localEvidence:
                            localEvidence,
                        localCompletion:
                            levelRead.completion,
                        reachedComposerContainer:
                            false,
                        responseSubject:
                            result(
                                for:
                                    levelRead
                                    .completion
                            )
                    )
                }
                localEvidence.merge(
                    levelRead.evidence
                )
                if isComposerContainer {
                    reachedComposerContainer = true
                    if localEvidence.isAmbiguous {
                        return SemanticScopeRead(
                            localEvidence:
                                localEvidence,
                            localCompletion:
                                .complete,
                            reachedComposerContainer:
                                true,
                            responseSubject:
                                .ambiguous
                        )
                    }
                    if !localEvidence
                        .standaloneSubjectFields
                        .isEmpty {
                        return SemanticScopeRead(
                            localEvidence:
                                localEvidence,
                            localCompletion:
                                .complete,
                            reachedComposerContainer:
                                true,
                            responseSubject:
                                nearestUniqueResult(
                                    localEvidence
                                        .responseSubjectHeadings
                                )
                        )
                    }
                    if let localHeading =
                        localEvidence
                        .responseSubjectHeadings
                        .first {
                        return SemanticScopeRead(
                            localEvidence:
                                localEvidence,
                            localCompletion:
                                .complete,
                            reachedComposerContainer:
                                true,
                            responseSubject:
                                .found(
                                    localHeading
                                )
                        )
                    }
                }
            } else {
                guard levelRead.completion ==
                        .complete else {
                    return SemanticScopeRead(
                        localEvidence:
                            localEvidence,
                        localCompletion:
                            .complete,
                        reachedComposerContainer:
                            true,
                        responseSubject:
                            result(
                                for:
                                    levelRead
                                    .completion
                            )
                    )
                }
                let headings =
                    levelRead.evidence
                        .responseSubjectHeadings
                if headings.count > 1 {
                    return SemanticScopeRead(
                        localEvidence:
                            localEvidence,
                        localCompletion:
                            .complete,
                        reachedComposerContainer:
                            true,
                        responseSubject:
                            .ambiguous
                    )
                }
                if let heading = headings.first {
                    return SemanticScopeRead(
                        localEvidence:
                            localEvidence,
                        localCompletion:
                            .complete,
                        reachedComposerContainer:
                            true,
                        responseSubject:
                            .found(heading)
                    )
                }
            }

            if isWebArea {
                let localSubjectResult =
                    nearestUniqueResult(
                        localEvidence
                            .responseSubjectHeadings
                    )
                return SemanticScopeRead(
                    localEvidence: localEvidence,
                    localCompletion:
                        reachedComposerContainer
                            ? .complete
                            : .readFailed,
                    reachedComposerContainer:
                        reachedComposerContainer,
                    responseSubject:
                        localSubjectResult
                )
            }
            branch = parent
            focusDepth += 1
        }
        return SemanticScopeRead(
            localEvidence: localEvidence,
            localCompletion: .truncated,
            reachedComposerContainer:
                reachedComposerContainer,
            responseSubject: .truncated
        )
    }

    private static func semanticLevelRead<
        Reader: AXReading
    >(
        parent: Reader.Element,
        excluding branch: Reader.Element,
        reader: Reader,
        visitedNodeCount: inout Int
    ) -> SemanticLevelRead<Reader.Element> {
        let children: [Reader.Element]
        switch reader.childrenResult(
            of: parent,
            timeout:
                GmailExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let values):
            children = values
        case .noValue, .failure:
            return SemanticLevelRead(
                evidence:
                    SemanticEvidence<Reader.Element>(),
                completion: .readFailed
            )
        }
        guard children.count <=
                GmailExtractionDefaults
                    .fallbackChildrenLimit else {
            return SemanticLevelRead(
                evidence:
                    SemanticEvidence<Reader.Element>(),
                completion: .truncated
            )
        }
        guard children.contains(where: {
            reader.elementsEqual($0, branch)
        }) else {
            return SemanticLevelRead(
                evidence:
                    SemanticEvidence<Reader.Element>(),
                completion: .readFailed
            )
        }

        var evidence =
            SemanticEvidence<Reader.Element>()
        var completion:
            GmailScopedStructureSearch
                .TraversalCompletion = .complete
        for sibling in children where
            !reader.elementsEqual(sibling, branch) {
            let subtreeCompletion =
                GmailScopedStructureSearch
                .traverseSubtree(
                    in: sibling,
                    reader: reader,
                    depth: 0,
                    maximumDepth:
                        GmailExtractionDefaults
                        .composerStructureMaxDepth,
                    nodeBudget:
                        GmailExtractionDefaults
                        .composerStructureNodeBudget,
                    visitedNodeCount:
                        &visitedNodeCount,
                    visit: { element in
                        collectSemanticEvidence(
                            from: element,
                            into: &evidence,
                            reader: reader
                        )
                        return .descend
                    }
                )
            completion = completion.merging(
                subtreeCompletion
            )
            if completion == .readFailed {
                break
            }
        }
        return SemanticLevelRead(
            evidence: evidence,
            completion: completion
        )
    }

    private static func collectSemanticEvidence<
        Reader: AXReading
    >(
        from element: Reader.Element,
        into evidence:
            inout SemanticEvidence<Reader.Element>,
        reader: Reader
    ) {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout:
                GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
        if role == "AXHeading",
           GmailScopedStructureSearch.hasClass(
               responseSubjectHeadingClass,
               element: element,
               reader: reader
           ) {
            evidence.responseSubjectHeadings
                .append(element)
        } else if role == "AXTextField",
                  GmailScopedStructureSearch.hasClass(
                      standaloneSubjectFieldClass,
                      element: element,
                      reader: reader
                  ) {
            evidence.standaloneSubjectFields
                .append(element)
        } else if role == "AXPopUpButton",
                  GmailScopedStructureSearch.hasClasses(
                      responseControlClasses,
                      element: element,
                      reader: reader
                  ) {
            evidence.responseControls.append(element)
        }
    }

    private static func nearestUniqueResult<Element>(
        _ elements: [Element]
    ) -> GmailScopedStructureSearch.Result<Element> {
        switch elements.count {
        case 0:
            return .notFound
        case 1:
            return .found(elements[0])
        default:
            return .ambiguous
        }
    }

    private static func result<Element>(
        for completion:
            GmailScopedStructureSearch
            .TraversalCompletion
    ) -> GmailScopedStructureSearch.Result<Element> {
        switch completion {
        case .complete:
            return .notFound
        case .truncated:
            return .truncated
        case .readFailed:
            return .readFailed
        }
    }

    private static func exactResponseSubject<
        Reader: AXReading
    >(
        from element: Reader.Element,
        reader: Reader
    ) -> String {
        reader.stringAttribute(
            kAXTitleAttribute,
            from: element,
            timeout:
                GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
    }

    private static func exactStandaloneSubject<
        Reader: AXReading
    >(
        from element: Reader.Element,
        reader: Reader
    ) -> String {
        reader.stringAttribute(
            kAXValueAttribute,
            from: element,
            timeout:
                GmailExtractionDefaults.axTraversalTimeout
        ) ?? ""
    }
}

private extension GmailScopedStructureSearch.Result {
    var foundElement: Element? {
        guard case .found(let element) = self else {
            return nil
        }
        return element
    }

    var completedWithoutCapacityFailure: Bool {
        switch self {
        case .found, .notFound, .ambiguous:
            return true
        case .truncated, .readFailed:
            return false
        }
    }
}
