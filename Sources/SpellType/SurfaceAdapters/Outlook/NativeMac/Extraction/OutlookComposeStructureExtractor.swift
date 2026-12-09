import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct OutlookComposeBodyStructureRead: Equatable {
    let draftBoundaryProof: OutlookDraftBoundaryProof
    let composerOwnershipProof: OutlookComposerOwnershipProof?
    let priorMessageBlocks: [ContextTextBlock]?
}

/// Reads only host-owned Outlook editor structure.
///
/// The focused `ms-outlook-mac-text-editor` exposes the current authored draft
/// in its first direct child. Prior messages are separate direct children whose
/// positive `AXBlockQuoteLevel` proves quoted response ownership. Text outside
/// those quoted blocks is not classified by English headers, signatures, or
/// client boilerplate.
enum OutlookComposeStructureExtractor {
    static func read<Reader: AXReading>(
        from editor: Reader.Element,
        exactUserDraft: String,
        includeProductEvidence: Bool,
        reader: Reader
    ) -> OutlookComposeBodyStructureRead? {
        guard let directChildren = directChildren(
            from: editor,
            includeAll: includeProductEvidence,
            reader: reader
        ),
            let firstChild = directChildren.first,
            reader.intAttribute(
                "AXBlockQuoteLevel",
                from: firstChild,
                timeout:
                    OutlookExtractionDefaults
                        .axTraversalTimeout
            ) == 0 else {
            return nil
        }

        var draftNodeBudget =
            OutlookExtractionDefaults.composeBodyTextNodeBudget
        guard let draftFragments = terminalTextFragments(
            in: firstChild,
            reader: reader,
            remainingNodeBudget: &draftNodeBudget
        ),
            SuggestionTextBytes.equals(
                draftFragments.joined(),
                exactUserDraft
            ) else {
            return nil
        }

        guard includeProductEvidence else {
            return OutlookComposeBodyStructureRead(
                draftBoundaryProof:
                    .firstDirectDraftNodeEnd,
                composerOwnershipProof: nil,
                priorMessageBlocks: nil
            )
        }

        var quoteLevels: [Int] = []
        quoteLevels.reserveCapacity(directChildren.count)
        for child in directChildren {
            guard let quoteLevel = reader.intAttribute(
                "AXBlockQuoteLevel",
                from: child,
                timeout:
                    OutlookExtractionDefaults
                        .axTraversalTimeout
            ),
                quoteLevel >= 0 else {
                return nil
            }
            quoteLevels.append(quoteLevel)
        }

        guard quoteLevels.contains(where: { $0 > 0 }) else {
            return OutlookComposeBodyStructureRead(
                draftBoundaryProof:
                    .firstDirectDraftNodeEnd,
                composerOwnershipProof:
                    .standaloneNewMessage,
                priorMessageBlocks: []
            )
        }
        guard quoteLevels.contains(1) else {
            // A nested quote without a level-one owner is not a supported
            // Outlook response structure.
            return nil
        }

        var contextNodeBudget =
            OutlookExtractionDefaults.composeBodyTextNodeBudget
        var contextFragments: [String] = []
        for (child, quoteLevel) in zip(
            directChildren,
            quoteLevels
        ) where quoteLevel == 1 {
            guard let fragments = terminalTextFragments(
                in: child,
                reader: reader,
                remainingNodeBudget:
                    &contextNodeBudget
            ) else {
                return nil
            }
            contextFragments.append(contentsOf: fragments)
        }

        let priorMessageText = mechanicallyJoinedContext(
            contextFragments
        )
        let blocks = priorMessageText.isEmpty
            ? []
            : [
                ContextTextBlock(
                    text: priorMessageText,
                    proximityRank: 1
                ),
            ]
        return OutlookComposeBodyStructureRead(
            draftBoundaryProof:
                .firstDirectDraftNodeEnd,
            composerOwnershipProof: .response,
            priorMessageBlocks: blocks
        )
    }

    private static func directChildren<Reader: AXReading>(
        from editor: Reader.Element,
        includeAll: Bool,
        reader: Reader
    ) -> [Reader.Element]? {
        if includeAll {
            guard case .available(let children) =
                reader.childrenResult(
                    of: editor,
                    timeout:
                        OutlookExtractionDefaults
                            .axTraversalTimeout
                ),
                !children.isEmpty,
                children.count <=
                    OutlookExtractionDefaults
                        .composeBodyDirectChildLimit else {
                return nil
            }
            return children
        }

        guard let childCount = reader.childCount(
            of: editor,
            timeout:
                OutlookExtractionDefaults.axTraversalTimeout
        ),
            childCount > 0,
            childCount <=
                OutlookExtractionDefaults
                    .composeBodyDirectChildLimit else {
            return nil
        }
        return reader.children(
            of: editor,
            in: 0..<1,
            timeout:
                OutlookExtractionDefaults.axTraversalTimeout
        )
    }

    private static func terminalTextFragments<
        Reader: AXReading
    >(
        in element: Reader.Element,
        reader: Reader,
        remainingNodeBudget: inout Int
    ) -> [String]? {
        guard remainingNodeBudget > 0 else { return nil }
        remainingNodeBudget -= 1

        switch reader.childrenResult(
            of: element,
            timeout:
                OutlookExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            guard children.count <=
                OutlookExtractionDefaults
                    .composeBodyDirectChildLimit else {
                return nil
            }
            guard !children.isEmpty else {
                return terminalValue(
                    from: element,
                    reader: reader
                )
            }

            var fragments: [String] = []
            for child in children {
                guard let childFragments =
                    terminalTextFragments(
                        in: child,
                        reader: reader,
                        remainingNodeBudget:
                            &remainingNodeBudget
                    ) else {
                    return nil
                }
                fragments.append(
                    contentsOf: childFragments
                )
            }
            return fragments

        case .noValue:
            return terminalValue(
                from: element,
                reader: reader
            )

        case .failure:
            return nil
        }
    }

    private static func terminalValue<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String]? {
        switch reader.stringAttributeResult(
            kAXValueAttribute,
            from: element,
            timeout:
                OutlookExtractionDefaults.axSurfaceReadTimeout
        ) {
        case .available(let value):
            return value.isEmpty ? [] : [value]
        case .noValue:
            return []
        case .failure:
            return nil
        }
    }

    private static func mechanicallyJoinedContext(
        _ fragments: [String]
    ) -> String {
        fragments.map { fragment in
            fragment
                .replacingOccurrences(
                    of: "\r\n",
                    with: "\n"
                )
                .replacingOccurrences(
                    of: "\r",
                    with: "\n"
                )
        }
        .joined(separator: "\n")
        .trimmingCharacters(
            in: .whitespacesAndNewlines
        )
    }
}
