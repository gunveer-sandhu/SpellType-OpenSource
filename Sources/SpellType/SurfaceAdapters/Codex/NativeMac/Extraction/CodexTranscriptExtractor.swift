import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

struct CodexTranscriptContext: Equatable {
    let exchanges: [CodexTranscriptExchange]
}

enum CodexTranscriptRead: Equatable {
    case provenEmpty
    case proven(CodexTranscriptContext)
    case partial(
        CodexTranscriptContext,
        omission: SurfaceContextOmission
    )
    case unavailable(SurfaceContextUnavailableReason)
}

struct CodexTranscriptExtractor {
    private enum SemanticGapKind: Equatable {
        /// Content inside an already proven assistant turn could not be
        /// represented. Known sibling fragments remain independently useful.
        case assistantContentFragment
        /// The missing structure could contain or alter a user/turn boundary.
        /// No surrounding text may be attributed across this gap.
        case possibleTurnBoundary
    }

    private enum EntryKind: Equatable {
        case text
        case userHeading
        case agentHeading
        case userMessage
        case responseAnnotations(count: Int)
        case copyControl
        case agentEndControl
        case semanticGap(SemanticGapKind)
        case other
    }

    private struct Entry {
        let kind: EntryKind
        let text: String
        let isHeading: Bool

        init(kind: EntryKind, text: String, isHeading: Bool = false) {
            self.kind = kind
            self.text = text
            self.isHeading = isHeading
        }
    }

    private struct SemanticTextBlock {
        let text: String
        let isPreformatted: Bool
        let isHeading: Bool
    }

    private struct TranscriptChild<Element> {
        let element: Element
        let role: String
    }

    private struct TranscriptReadWindow<Element> {
        let children: [TranscriptChild<Element>]
        let omittedLeadingFacts: Bool
    }

    private enum ResponseAnnotationAttachmentRecognition {
        case notCandidate
        case valid(count: Int)
        case malformed
        case readFailed
    }

    private enum MarkdownTableRecognition {
        case notCandidate
        case valid(text: String, omittedSiblingFacts: Bool)
        case unprovenStructure
        case unreadableTable
        case readFailed
    }

    private enum StructuralRecognition {
        case valid
        case malformed
        case readFailed
    }

    private enum SemanticValueRecognition<Value> {
        case value(Value)
        case noValue
        case readFailed
    }

    private enum BoundedChildrenRecognition<Element> {
        case available([Element])
        case overLimit
        case readFailed
    }

    private enum SemanticStringRead {
        case value(String)
        case noValue
        case readFailed
    }

    private static let wrapperCollapseLimit = 3
    private static let tableChromeDepthLimit = 6
    private static let tableChromeNodeBudget = 32
    /// Archive capture `openai.codex.transcript.completed-controls` contains
    /// 229 top-level branches. Its trailing 96 branches contain 1,772 nodes
    /// and fit the 1,800-node AX traversal budget; 112 branches contain 1,830.
    /// This is surface read capacity, not product context relevance.
    private static let topLevelBranchCapacity = 96

    static func context<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> CodexTranscriptContext? {
        switch read(in: root, reader: reader) {
        case .proven(let context),
             .partial(let context, _):
            return context
        case .provenEmpty, .unavailable:
            return nil
        }
    }

    static func read<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> CodexTranscriptRead {
        guard !Task.isCancelled else {
            return .unavailable(.readFailed)
        }
        guard let root else {
            return .unavailable(.sourceMissing)
        }
        var visitedNodeCount = 0
        guard let transcriptWindow = Self.transcriptWindow(
            in: root,
            reader: reader,
            visitedNodeCount: &visitedNodeCount
        ) else {
            return .unavailable(.readFailed)
        }
        var entries: [Entry] = []
        for (index, child) in transcriptWindow.children.enumerated() {
            guard !Task.isCancelled else {
                return .unavailable(.readFailed)
            }
            if isProvenInlineCodeCommentSummary(
                at: index,
                in: transcriptWindow.children,
                reader: reader
            ) {
                continue
            }
            guard collectEntries(
                in: child.element,
                knownRole: child.role,
                nodeAlreadyVisited: true,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                entries: &entries
            ) else {
                return .unavailable(.readFailed)
            }
        }
        if transcriptWindow.omittedLeadingFacts {
            guard let firstProvenTurnBoundary = entries.firstIndex(
                where: isProvenTurnBoundary
            ) else {
                return .unavailable(.unsupportedStructure)
            }
            entries.removeSubrange(
                entries.startIndex..<firstProvenTurnBoundary
            )
        }

        let structuralUserTurnCount = entries.reduce(into: 0) { count, entry in
            switch entry.kind {
            case .userMessage, .responseAnnotations:
                count += 1
            default:
                break
            }
        }
        guard structuralUserTurnCount > 0 else {
            let copyControlCount = entries.filter { $0.kind == .copyControl }.count
            if copyControlCount > 0 {
                CodexSurfaceDiagnostics.recordTranscriptBoundaryFailure(
                    reason: "userBubbleNotRecognized",
                    fields: [
                        "copyControlCount": String(copyControlCount),
                        "entryCount": String(entries.count),
                        "textEntryCount": String(entries.filter { $0.kind == .text }.count),
                    ]
                )
            }
            if entries.isEmpty {
                return .provenEmpty
            }
            return .unavailable(.unsupportedStructure)
        }

        var completedExchanges: [CodexTranscriptExchange] = []
        var lastUserCandidate: CodexUserTurn?
        var currentAgentSegment: [CodexAgentMessageUnit] = []
        var collectingAgent = false
        var pendingUserHeading = false
        var currentTurnRequiresCompletedResponse = false
        var currentTurnSawAgentHeading = false
        var ownershipUnproven = false
        var completedResponseBoundaryProven = false
        var omittedAssistantFragmentCount = 0
        var discardedBoundaryGapCount = 0
        var omittedIncompleteNewestResponse = false

        func joinedSegment(_ segment: [CodexAgentMessageUnit]) -> String? {
            let text = segment.map(\.text).joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }

        func flushCurrentSegment(hasCompletionControl: Bool) -> Bool {
            guard let userTurn = lastUserCandidate else {
                currentAgentSegment = []
                return true
            }
            let agentMessage = joinedSegment(currentAgentSegment)
            if currentTurnRequiresCompletedResponse,
               (!hasCompletionControl ||
                   !currentTurnSawAgentHeading ||
                   agentMessage == nil) {
                return false
            }
            completedExchanges.append(CodexTranscriptExchange(
                userTurn: userTurn,
                agentMessage: agentMessage,
                agentMessageUnits: currentAgentSegment
            ))
            lastUserCandidate = nil
            currentAgentSegment = []
            currentTurnRequiresCompletedResponse = false
            currentTurnSawAgentHeading = false
            completedResponseBoundaryProven = false
            return true
        }

        func discardThroughUnprovenBoundary() {
            completedExchanges = []
            lastUserCandidate = nil
            currentAgentSegment = []
            collectingAgent = false
            pendingUserHeading = false
            currentTurnRequiresCompletedResponse = false
            currentTurnSawAgentHeading = false
            completedResponseBoundaryProven = false
            ownershipUnproven = true
            discardedBoundaryGapCount += 1
        }

        for entry in entries {
            switch entry.kind {
            case .userHeading:
                completedResponseBoundaryProven = false
                if pendingUserHeading {
                    discardThroughUnprovenBoundary()
                    pendingUserHeading = true
                } else if ownershipUnproven {
                    pendingUserHeading = true
                } else if currentTurnRequiresCompletedResponse {
                    discardThroughUnprovenBoundary()
                    pendingUserHeading = true
                } else {
                    pendingUserHeading = true
                }
            case .agentHeading:
                completedResponseBoundaryProven = false
                let hadPendingUserHeading = pendingUserHeading
                pendingUserHeading = false
                if hadPendingUserHeading {
                    discardThroughUnprovenBoundary()
                } else if ownershipUnproven {
                    continue
                } else if collectingAgent {
                    currentTurnSawAgentHeading = true
                } else {
                    discardThroughUnprovenBoundary()
                }
            case .userMessage:
                completedResponseBoundaryProven = false
                if ownershipUnproven {
                    ownershipUnproven = false
                } else if collectingAgent {
                    if currentTurnRequiresCompletedResponse {
                        discardThroughUnprovenBoundary()
                        ownershipUnproven = false
                    } else if !flushCurrentSegment(
                        hasCompletionControl: false
                    ) {
                        discardThroughUnprovenBoundary()
                        ownershipUnproven = false
                    }
                }
                pendingUserHeading = false
                lastUserCandidate = .text(entry.text)
                collectingAgent = true
                currentAgentSegment = []
                currentTurnRequiresCompletedResponse = false
                currentTurnSawAgentHeading = false
            case .responseAnnotations(let count):
                completedResponseBoundaryProven = false
                guard pendingUserHeading else {
                    discardThroughUnprovenBoundary()
                    break
                }
                if ownershipUnproven {
                    ownershipUnproven = false
                } else if collectingAgent {
                    if currentTurnRequiresCompletedResponse ||
                        !flushCurrentSegment(
                            hasCompletionControl: false
                        ) {
                        discardThroughUnprovenBoundary()
                        break
                    }
                }
                pendingUserHeading = false
                lastUserCandidate = .responseAnnotations(
                    CodexResponseAnnotations(count: count)
                )
                collectingAgent = true
                currentAgentSegment = []
                currentTurnRequiresCompletedResponse = true
                currentTurnSawAgentHeading = false
            case .agentEndControl:
                if pendingUserHeading {
                    discardThroughUnprovenBoundary()
                } else if ownershipUnproven {
                    continue
                } else if collectingAgent {
                    if !flushCurrentSegment(hasCompletionControl: true) {
                        discardThroughUnprovenBoundary()
                        break
                    }
                    completedResponseBoundaryProven = true
                }
                collectingAgent = false
                lastUserCandidate = nil
                currentAgentSegment = []
            case .text:
                if completedResponseBoundaryProven,
                   !collectingAgent,
                   !pendingUserHeading,
                   !ownershipUnproven {
                    // Codex places status and timestamp text after its proven
                    // end-of-response control. That chrome is outside the
                    // completed exchange and cannot start another turn; the
                    // next user heading remains the structural boundary.
                    continue
                } else if pendingUserHeading {
                    discardThroughUnprovenBoundary()
                } else if ownershipUnproven {
                    continue
                } else if collectingAgent {
                    if currentTurnRequiresCompletedResponse,
                       !currentTurnSawAgentHeading {
                        discardThroughUnprovenBoundary()
                        break
                    }
                    currentAgentSegment.append(CodexAgentMessageUnit(
                        text: entry.text,
                        kind: entry.isHeading ? .heading : .content
                    ))
                } else {
                    discardThroughUnprovenBoundary()
                }
            case .semanticGap(.assistantContentFragment):
                if collectingAgent,
                   lastUserCandidate != nil,
                   !pendingUserHeading,
                   !ownershipUnproven {
                    omittedAssistantFragmentCount += 1
                } else {
                    discardThroughUnprovenBoundary()
                }
            case .semanticGap(.possibleTurnBoundary):
                discardThroughUnprovenBoundary()
            case .copyControl, .other:
                if pendingUserHeading {
                    discardThroughUnprovenBoundary()
                }
            }
        }

        guard !pendingUserHeading else {
            CodexSurfaceDiagnostics.recordTranscriptBoundaryFailure(
                reason: "newestUserTurnIncomplete",
                fields: [
                    "entryCount": String(entries.count),
                    "structuralUserTurnCount": String(structuralUserTurnCount),
                ]
            )
            return .unavailable(.unsupportedStructure)
        }
        guard !ownershipUnproven else {
            CodexSurfaceDiagnostics.recordTranscriptBoundaryFailure(
                reason: "newestTurnOwnershipUnproven",
                fields: [
                    "discardedBoundaryGapCount": String(discardedBoundaryGapCount),
                    "entryCount": String(entries.count),
                    "omittedAssistantFragmentCount": String(omittedAssistantFragmentCount),
                    "structuralUserTurnCount": String(structuralUserTurnCount),
                ]
            )
            return .unavailable(.unsupportedStructure)
        }
        if collectingAgent {
            guard !currentTurnRequiresCompletedResponse else {
                CodexSurfaceDiagnostics.recordTranscriptBoundaryFailure(
                    reason: "incompleteResponseAnnotationsTurn",
                    fields: [
                        "entryCount": String(entries.count),
                        "structuralUserTurnCount": String(structuralUserTurnCount),
                    ]
                )
                return .unavailable(.unsupportedStructure)
            }

            // A later user message proves that the preceding ordinary response
            // ended even if its controls have scrolled out of the AX window.
            // At EOF there is no equivalent boundary: Codex may still be
            // streaming the newest response. Keep the earlier completed
            // exchanges stable and omit this unfinished user/assistant pair
            // until its end control appears.
            lastUserCandidate = nil
            currentAgentSegment = []
            collectingAgent = false
            omittedIncompleteNewestResponse = true
        }

        guard completedExchanges.contains(where: {
            $0.agentMessage != nil
        }) else {
            CodexSurfaceDiagnostics.recordTranscriptBoundaryFailure(
                reason: omittedIncompleteNewestResponse
                    ? "newestAssistantResponseIncomplete"
                    : "noCompletedAssistantResponse",
                fields: [
                    "entryCount": String(entries.count),
                    "structuralUserTurnCount": String(structuralUserTurnCount),
                ]
            )
            return .unavailable(.unsupportedStructure)
        }
        let context = CodexTranscriptContext(
            exchanges: completedExchanges
        )
        if omittedIncompleteNewestResponse ||
            omittedAssistantFragmentCount > 0 ||
            discardedBoundaryGapCount > 0 {
            CodexSurfaceDiagnostics.recordTranscriptOmission(
                fields: [
                    "discardedBoundaryGapCount": String(discardedBoundaryGapCount),
                    "omittedIncompleteNewestResponse": String(
                        omittedIncompleteNewestResponse
                    ),
                    "omittedAssistantFragmentCount": String(omittedAssistantFragmentCount),
                    "omittedLeadingFacts": String(transcriptWindow.omittedLeadingFacts),
                    "returnedExchangeCount": String(completedExchanges.count),
                ]
            )
            return .partial(
                context,
                omission: .factsOmittedFromOtherwiseProvenContext
            )
        }
        if transcriptWindow.omittedLeadingFacts {
            return .partial(
                context,
                omission: .leadingFactsOutsideReadCapacity
            )
        }
        return .proven(context)
    }

    private static func transcriptWindow<Reader: AXReading>(
        in root: Reader.Element,
        reader: Reader,
        visitedNodeCount: inout Int
    ) -> TranscriptReadWindow<Reader.Element>? {
        guard let contentRoot = collapsedContentRoot(from: root, reader: reader) else {
            return nil
        }
        guard let children = reader.children(
            of: contentRoot,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ), !children.isEmpty else {
            return nil
        }

        var windowStartIndex = max(
            children.startIndex,
            children.endIndex - topLevelBranchCapacity
        )
        var rolesByIndex: [Int: String] = [:]
        for index in windowStartIndex..<children.endIndex {
            guard consumeNodeBudget(&visitedNodeCount) else {
                return nil
            }
            guard let role = requiredRole(from: children[index], reader: reader) else {
                return nil
            }
            rolesByIndex[index] = role
        }

        let boundedTailContainsUserHeading =
            (windowStartIndex..<children.endIndex).contains { index in
                guard let role = rolesByIndex[index] else { return false }
                return isProvenTopLevelUserHeading(
                    children[index],
                    role: role,
                    reader: reader
                )
            }
        if windowStartIndex > children.startIndex,
           !boundedTailContainsUserHeading {
            var precedingIndex = windowStartIndex
            var foundUserHeading = false
            while precedingIndex > children.startIndex {
                precedingIndex = children.index(before: precedingIndex)
                guard consumeNodeBudget(&visitedNodeCount),
                      let role = requiredRole(
                          from: children[precedingIndex],
                          reader: reader
                      ) else {
                    return nil
                }
                rolesByIndex[precedingIndex] = role
                if isProvenTopLevelUserHeading(
                    children[precedingIndex],
                    role: role,
                    reader: reader
                ) {
                    windowStartIndex = precedingIndex
                    foundUserHeading = true
                    break
                }
            }
            guard foundUserHeading else { return nil }
        }

        let windowRange = windowStartIndex..<children.endIndex
        guard let windowChildren = transcriptChildren(
            children: children,
            range: windowRange,
            rolesByIndex: rolesByIndex
        ) else {
            return nil
        }
        return TranscriptReadWindow(
            children: windowChildren,
            omittedLeadingFacts:
                windowStartIndex > children.startIndex
        )
    }

    /// A long Codex response can contain more activity and prose branches than
    /// the bounded tail. If that tail starts mid-response, extend it only to a
    /// structurally proven hidden user heading so transcript extraction keeps a
    /// complete newest turn without globally raising the branch capacity.
    private static func isProvenTopLevelUserHeading<Reader: AXReading>(
        _ element: Reader.Element,
        role: String,
        reader: Reader
    ) -> Bool {
        guard role == "AXHeading",
              let heading = firstNonEmptyAttribute(
                  [
                      kAXTitleAttribute,
                      kAXValueAttribute,
                      kAXDescriptionAttribute,
                  ],
                  from: element,
                  reader: reader
              ),
              isUserSpeakerHeading(heading),
              let classes = domClasses(from: element, reader: reader) else {
            return false
        }
        return isProvenSpeakerHeadingClasses(classes)
    }

    /// Codex renders inline review comments as top-level response chrome:
    ///
    ///     AXImage [size-5]
    ///     AXStaticText "<count> comment(s)"
    ///     AXButton "View …" × visible count
    ///     AXButton "Show <count> more comment(s)" when rows are collapsed
    ///
    /// The summary text has no identifying DOM class, so text alone is not
    /// sufficient proof. Keep unknown top-level static text fail-closed and
    /// ignore this node only when the ordered sibling structure accounts for
    /// the exact advertised count.
    private static func isProvenInlineCodeCommentSummary<Reader: AXReading>(
        at index: Int,
        in children: [TranscriptChild<Reader.Element>],
        reader: Reader
    ) -> Bool {
        guard children.indices.contains(index),
              children[index].role == kAXStaticTextRole as String,
              let summaryText = firstNonEmptyAttribute(
                  [
                      kAXValueAttribute,
                      kAXTitleAttribute,
                      kAXDescriptionAttribute,
                  ],
                  from: children[index].element,
                  reader: reader
              ),
              let advertisedCount = inlineCodeCommentCount(
                  inSummary: summaryText
              ),
              index > children.startIndex else {
            return false
        }

        let icon = children[index - 1]
        guard icon.role == "AXImage",
              let iconClasses = domClasses(
                  from: icon.element,
                  reader: reader
              ),
              hasExactClassSet(
                  iconClasses,
                  expected: ["size-5"]
              ) else {
            return false
        }

        var visibleCommentCount = 0
        var hiddenCommentCount = 0
        var cursor = index + 1
        while children.indices.contains(cursor),
              children[cursor].role == kAXButtonRole as String {
            let button = children[cursor]
            guard let classes = domClasses(
                from: button.element,
                reader: reader
            ) else {
                return false
            }
            if isInlineCodeCommentViewButton(classes: classes),
               let description = firstNonEmptyAttribute(
                   [kAXDescriptionAttribute],
                   from: button.element,
                   reader: reader
               ),
               description.hasPrefix("View ") {
                visibleCommentCount += 1
                cursor += 1
                continue
            }
            if isInlineCodeCommentMoreButton(classes: classes),
               let title = firstNonEmptyAttribute(
                [kAXTitleAttribute],
                from: button.element,
                reader: reader
            ),
               let moreCount = inlineCodeCommentCount(
                   inMoreButtonTitle: title
               ) {
                hiddenCommentCount = moreCount
                cursor += 1
            }
            break
        }

        return visibleCommentCount > 0 &&
            visibleCommentCount + hiddenCommentCount ==
                advertisedCount
    }

    private static func inlineCodeCommentCount(
        inSummary text: String
    ) -> Int? {
        let parts = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
        guard parts.count == 2,
              let count = Int(parts[0]),
              count > 0 else {
            return nil
        }
        let expectedNoun = count == 1 ? "comment" : "comments"
        return parts[1] == expectedNoun ? count : nil
    }

    private static func inlineCodeCommentCount(
        inMoreButtonTitle text: String
    ) -> Int? {
        let parts = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
        guard parts.count == 4,
              parts[0] == "show",
              let count = Int(parts[1]),
              count > 0,
              parts[2] == "more" else {
            return nil
        }
        let expectedNoun = count == 1 ? "comment" : "comments"
        return parts[3] == expectedNoun ? count : nil
    }

    private static func isInlineCodeCommentViewButton(
        classes: [String]
    ) -> Bool {
        hasExactClassSet(
            classes,
            expected: [
                "text-size-chat",
                "flex",
                "h-9",
                "w-full",
                "cursor-interaction",
                "items-center",
                "text-left",
                "hover:bg-token-list-hover-background/30",
                "focus-visible:ring-1",
                "focus-visible:ring-token-focus-border",
                "focus-visible:outline-none",
                "focus-visible:ring-inset",
            ]
        )
    }

    private static func isInlineCodeCommentMoreButton(
        classes: [String]
    ) -> Bool {
        hasExactClassSet(
            classes,
            expected: [
                "text-size-chat",
                "flex",
                "h-9",
                "w-full",
                "cursor-interaction",
                "items-center",
                "px-4",
                "py-2",
                "text-left",
                "text-token-text-primary",
                "hover:bg-token-list-hover-background/30",
                "focus-visible:ring-1",
                "focus-visible:ring-token-focus-border",
                "focus-visible:outline-none",
                "focus-visible:ring-inset",
            ]
        )
    }

    private static func isProvenTurnBoundary(_ entry: Entry) -> Bool {
        switch entry.kind {
        case .userHeading, .userMessage:
            return true
        case .text,
             .agentHeading,
             .responseAnnotations,
             .copyControl,
             .agentEndControl,
             .semanticGap,
             .other:
            return false
        }
    }

    private static func transcriptChildren<Element>(
        children: [Element],
        range: Range<Int>,
        rolesByIndex: [Int: String]
    ) -> [TranscriptChild<Element>]? {
        var transcript: [TranscriptChild<Element>] = []
        transcript.reserveCapacity(range.count)
        for index in range {
            guard let role = rolesByIndex[index] else { return nil }
            transcript.append(TranscriptChild(
                element: children[index],
                role: role
            ))
        }
        return transcript
    }

    private static func collapsedContentRoot<Reader: AXReading>(
        from root: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var current = root
        for _ in 0..<wrapperCollapseLimit {
            guard let role = requiredRole(from: current, reader: reader) else {
                return nil
            }
            guard role == kAXGroupRole as String else {
                break
            }
            guard let children = reader.children(
                      of: current,
                      timeout: CodexExtractionDefaults.axTranscriptTimeout
                  ) else {
                return nil
            }
            guard children.count == 1 else {
                break
            }
            current = children[0]
        }
        return current
    }

    private static func collectEntries<Reader: AXReading>(
        in element: Reader.Element,
        knownRole: String? = nil,
        nodeAlreadyVisited: Bool = false,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        entries: inout [Entry]
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        let role: String
        if let knownRole {
            role = knownRole
        } else {
            guard let resolvedRole = requiredRole(from: element, reader: reader) else {
                return false
            }
            role = resolvedRole
        }
        if isControlRole(role) {
            guard nodeAlreadyVisited || consumeNodeBudget(&visitedNodeCount) else {
                return false
            }
            guard let entry = controlEntry(from: element, reader: reader) else {
                return false
            }
            if depth == 0, entry.kind == .other {
                guard let classes = domClasses(from: element, reader: reader) else {
                    return false
                }
                if isUserMessageContainer(classes) {
                    guard let message = renderedUserMessage(
                        in: element,
                        role: role,
                        reader: reader,
                        depth: depth,
                        nodeAlreadyVisited: true,
                        knownDOMClasses: classes,
                        visitedNodeCount: &visitedNodeCount
                    ) else {
                        return false
                    }
                    entries.append(Entry(kind: .userMessage, text: message))
                    return true
                }
                if isEditUserMessageControl(entry.text) ||
                    isUserMessageCandidateContainer(classes) {
                    entries.append(Entry(
                        kind: .semanticGap(.possibleTurnBoundary),
                        text: "unrecognizedUserControl"
                    ))
                    return true
                }
            }
            entries.append(entry)
            return true
        }

        let topLevelDOMClasses: [String]?
        if depth == 0, role == kAXGroupRole as String {
            guard let classes = domClasses(from: element, reader: reader) else {
                return false
            }
            topLevelDOMClasses = classes
        } else {
            topLevelDOMClasses = nil
        }

        if depth == 0,
           let topLevelDOMClasses,
           isUserMessageContainer(topLevelDOMClasses) {
            guard let message = renderedUserMessage(
                in: element,
                role: role,
                reader: reader,
                depth: depth,
                nodeAlreadyVisited: nodeAlreadyVisited,
                knownDOMClasses: topLevelDOMClasses,
                visitedNodeCount: &visitedNodeCount
            ) else {
                return false
            }
            entries.append(Entry(kind: .userMessage, text: message))
            return true
        }
        if depth == 0,
           let topLevelDOMClasses,
           isUserMessageCandidateContainer(topLevelDOMClasses) {
            entries.append(Entry(
                kind: .semanticGap(.possibleTurnBoundary),
                text: "unrecognizedUserContainer"
            ))
            return true
        }
        if depth == 0,
           role == kAXGroupRole as String,
           let topLevelDOMClasses {
            switch responseAnnotationAttachment(
                in: element,
                domClasses: topLevelDOMClasses,
                reader: reader,
                visitedNodeCount: &visitedNodeCount
            ) {
            case .valid(let count):
                let noun = count == 1 ? "annotation" : "annotations"
                entries.append(Entry(
                    kind: .responseAnnotations(count: count),
                    text: "\(count) \(noun)"
                ))
                return true
            case .malformed:
                entries.append(Entry(
                    kind: .semanticGap(.possibleTurnBoundary),
                    text: "malformedResponseAnnotations"
                ))
                return true
            case .readFailed:
                return false
            case .notCandidate:
                break
            }
        }
        if depth == 0,
           let topLevelDOMClasses,
           isKnownTopLevelTranscriptChromeContainer(topLevelDOMClasses) {
            return true
        }
        let isSupportedTopLevelAgentTextContainer =
            depth == 0 &&
            isSupportedAgentTextContainer(
                role: role,
                domClasses: topLevelDOMClasses ?? []
            )
        let hasTableRoutingHint =
            topLevelDOMClasses?.contains(where: {
                $0.localizedCaseInsensitiveContains("table")
            }) == true
        if depth == 0,
           role == kAXGroupRole as String,
           (hasTableRoutingHint ||
               !isSupportedTopLevelAgentTextContainer) {
            switch markdownTable(
                in: element,
                reader: reader,
                visitedNodeCount: &visitedNodeCount
            ) {
            case .valid(let text, let omittedSiblingFacts):
                entries.append(Entry(kind: .text, text: text))
                if omittedSiblingFacts {
                    entries.append(Entry(
                        kind: .semanticGap(.assistantContentFragment),
                        text: "unreadableMarkdownTableSibling"
                    ))
                }
                return true
            case .unprovenStructure:
                entries.append(Entry(
                    kind: .semanticGap(.possibleTurnBoundary),
                    text: "unprovenMarkdownTableStructure"
                ))
                return true
            case .unreadableTable:
                entries.append(Entry(
                    kind: .semanticGap(.assistantContentFragment),
                    text: "unreadableMarkdownTable"
                ))
                return true
            case .readFailed:
                return false
            case .notCandidate:
                break
            }
        }
        if depth == 0,
           role == "AXHeading",
           let heading = firstNonEmptyAttribute(
               [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute],
               from: element,
               reader: reader
           ),
           let headingClasses = domClasses(from: element, reader: reader),
           isProvenSpeakerHeadingClasses(headingClasses) {
            if isUserSpeakerHeading(heading) {
                entries.append(Entry(kind: .userHeading, text: heading, isHeading: true))
                return true
            }
            if isAgentSpeakerHeading(heading) {
                entries.append(Entry(kind: .agentHeading, text: heading, isHeading: true))
                return true
            }
        }

        // Do not recursively interpret an unknown top-level group. The table
        // path above already recognizes a direct semantic AXTable even when
        // its wrapper classes change. Every other unknown wrapper lacks turn
        // ownership, so resume only at a later proven user turn instead of
        // spending the shared traversal budget inside it.
        if depth == 0,
           role == kAXGroupRole as String,
           !isSupportedTopLevelAgentTextContainer {
            entries.append(Entry(
                kind: .semanticGap(.possibleTurnBoundary),
                text: "unrecognizedTextContainer"
            ))
            return true
        }

        guard let blocks = semanticTextBlocks(
            in: element,
            role: role,
            reader: reader,
            depth: depth,
            nodeAlreadyVisited: nodeAlreadyVisited,
            knownDOMClasses: topLevelDOMClasses,
            visitedNodeCount: &visitedNodeCount
        ) else {
            return false
        }
        let renderedBlocks = blocks.compactMap { block -> CodexAgentMessageUnit? in
            guard let text = renderedSemanticBlock(block) else { return nil }
            return CodexAgentMessageUnit(
                text: text,
                kind: block.isHeading ? .heading : .content
            )
        }
        guard !renderedBlocks.isEmpty else { return true }
        if depth == 0,
           role == "AXHeading",
           renderedBlocks.count == 1 {
            let heading = renderedBlocks[0].text
            if isUserSpeakerHeading(heading) ||
                isAgentSpeakerHeading(heading) {
                guard let headingClasses = domClasses(
                    from: element,
                    reader: reader
                ) else {
                    return false
                }
                guard isProvenSpeakerHeadingClasses(
                    headingClasses
                ) else {
                    entries.append(Entry(
                        kind: .semanticGap(.possibleTurnBoundary),
                        text: "unprovenSpeakerHeading"
                    ))
                    return true
                }
                entries.append(Entry(
                    kind: isUserSpeakerHeading(heading)
                        ? .userHeading
                        : .agentHeading,
                    text: heading,
                    isHeading: true
                ))
                return true
            }
        }
        if depth == 0,
           role == kAXStaticTextRole as String,
           renderedBlocks.count == 1 {
            if isTopLevelTranscriptTimestamp(renderedBlocks[0].text) ||
                isTopLevelStoppedStatus(renderedBlocks[0].text) ||
                isTopLevelSentAsGoalStatus(renderedBlocks[0].text) {
                return true
            }
            entries.append(Entry(
                kind: .semanticGap(.possibleTurnBoundary),
                text: "unrecognizedStaticText"
            ))
            return true
        }
        if depth == 0,
           !isSupportedAgentTextContainer(
               role: role,
               domClasses: topLevelDOMClasses ?? []
           ) {
            entries.append(Entry(
                kind: .semanticGap(.possibleTurnBoundary),
                text: "unrecognizedTextContainer"
            ))
            return true
        }
        entries.append(contentsOf: renderedBlocks.map {
            Entry(
                kind: .text,
                text: $0.text,
                isHeading: $0.kind == .heading
            )
        })
        return true
    }

    private static func renderedUserMessage<Reader: AXReading>(
        in element: Reader.Element,
        role: String,
        reader: Reader,
        depth: Int,
        nodeAlreadyVisited: Bool,
        knownDOMClasses: [String],
        visitedNodeCount: inout Int
    ) -> String? {
        let blocks: [SemanticTextBlock]
        if isControlRole(role) {
            guard nodeAlreadyVisited || consumeNodeBudget(&visitedNodeCount),
                  let children = boundedChildren(of: element, reader: reader) else {
                return nil
            }
            var childBlocks: [SemanticTextBlock] = []
            for child in children {
                guard let text = inlineText(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount
                ) else {
                    return nil
                }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    childBlocks.append(SemanticTextBlock(
                        text: text,
                        isPreformatted: false,
                        isHeading: false
                    ))
                }
            }
            blocks = childBlocks
        } else {
            guard let semanticBlocks = semanticTextBlocks(
                in: element,
                role: role,
                reader: reader,
                depth: depth,
                nodeAlreadyVisited: nodeAlreadyVisited,
                knownDOMClasses: knownDOMClasses,
                visitedNodeCount: &visitedNodeCount
            ) else {
                return nil
            }
            blocks = semanticBlocks
        }
        let message = blocks
            .compactMap(renderedSemanticBlock)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? nil : message
    }

    private static func renderedSemanticBlock(_ block: SemanticTextBlock) -> String? {
        let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if block.isPreformatted {
            return "```\n\(text)\n```"
        }
        return text
    }

    /// Codex exposes one transcript as an ordered list of semantic top-level
    /// blocks. Rich prose is split into adjacent AXStaticText runs, while list
    /// items are AXGroup children of AXList. Reconstruct those blocks before
    /// product cleanup so inline emphasis/code and list boundaries do not turn
    /// into unrelated message fragments.
    private static func semanticTextBlocks<Reader: AXReading>(
        in element: Reader.Element,
        role: String,
        reader: Reader,
        depth: Int,
        nodeAlreadyVisited: Bool = false,
        knownDOMClasses: [String]? = nil,
        visitedNodeCount: inout Int
    ) -> [SemanticTextBlock]? {
        guard depth <= CodexExtractionDefaults.transcriptMaxDepth else {
            return nil
        }
        let rootDOMClasses: [String]
        if let knownDOMClasses {
            rootDOMClasses = knownDOMClasses
        } else if role == kAXGroupRole as String {
            guard let classes = domClasses(from: element, reader: reader) else {
                return nil
            }
            rootDOMClasses = classes
        } else {
            rootDOMClasses = []
        }
        if depth == 0,
           role == kAXGroupRole as String,
           isTopLevelTranscriptChromeContainer(rootDOMClasses) {
            return []
        }
        if role == kAXListRole as String {
            guard (nodeAlreadyVisited || consumeNodeBudget(&visitedNodeCount)),
                  let children = boundedChildren(of: element, reader: reader) else {
                return nil
            }
            var blocks: [SemanticTextBlock] = []
            for child in children {
                guard let text = inlineText(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount
                ) else {
                    return nil
                }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(SemanticTextBlock(
                        text: text,
                        isPreformatted: false,
                        isHeading: false
                    ))
                }
            }
            return blocks
        }

        if containsPreformattedCodeContainerClass(rootDOMClasses) {
            guard (nodeAlreadyVisited || consumeNodeBudget(&visitedNodeCount)),
                  let text = firstPreformattedDescendantText(
                      in: element,
                      reader: reader,
                      depth: depth,
                      visitedNodeCount: &visitedNodeCount
                  ) else {
                return nil
            }
            return [SemanticTextBlock(
                text: text,
                isPreformatted: true,
                isHeading: false
            )]
        }

        guard let text = inlineText(
            in: element,
            reader: reader,
            depth: depth,
            visitedNodeCount: &visitedNodeCount,
            knownRole: role,
            nodeAlreadyVisited: nodeAlreadyVisited,
            knownDOMClasses: rootDOMClasses
        ) else {
            return nil
        }
        return [SemanticTextBlock(
            text: text,
            isPreformatted: false,
            isHeading: role == "AXHeading"
        )]
    }

    private static func inlineText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        knownRole: String? = nil,
        nodeAlreadyVisited: Bool = false,
        knownDOMClasses: [String]? = nil
    ) -> String? {
        guard depth <= CodexExtractionDefaults.transcriptMaxDepth,
              (nodeAlreadyVisited || consumeNodeBudget(&visitedNodeCount)) else {
            return nil
        }
        let role: String
        if let knownRole {
            role = knownRole
        } else {
            guard let resolvedRole = requiredRole(from: element, reader: reader) else {
                return nil
            }
            role = resolvedRole
        }
        let elementDOMClasses: [String]
        if let knownDOMClasses {
            elementDOMClasses = knownDOMClasses
        } else if role == kAXGroupRole as String {
            guard let classes = domClasses(from: element, reader: reader) else {
                return nil
            }
            elementDOMClasses = classes
        } else {
            elementDOMClasses = []
        }
        if role == kAXTextAreaRole as String ||
            (role == kAXGroupRole as String && containsNonTranscriptChromeClass(elementDOMClasses)) {
            return ""
        }
        if role == kAXStaticTextRole as String || role == "AXListMarker" {
            return firstAttributePreservingWhitespace(
                [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute],
                from: element,
                reader: reader
            )
        }
        if isControlRole(role) {
            guard let entry = controlEntry(from: element, reader: reader) else {
                return nil
            }
            switch entry.kind {
            case .userHeading,
                 .agentHeading,
                 .userMessage,
                 .responseAnnotations,
                 .copyControl,
                 .agentEndControl,
                 .semanticGap:
                return ""
            case .other:
                return isInlineChromeControl(entry.text) ? "" : entry.text
            case .text:
                return entry.text
            }
        }
        if role == "AXImage" {
            return ""
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let availableChildren):
            guard availableChildren.count <= CodexExtractionDefaults.transcriptChildrenLimit else {
                return nil
            }
            children = availableChildren
        case .noValue:
            return isKnownTranscriptLeafRole(role) ? "" : nil
        case .failure:
            return nil
        }
        var text = ""
        for child in children {
            guard let childText = inlineText(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) else {
                return nil
            }
            text.append(childText)
        }
        return text
    }

    private static func firstPreformattedDescendantText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> String? {
        guard depth <= CodexExtractionDefaults.transcriptMaxDepth,
              let children = boundedChildren(of: element, reader: reader) else {
            return nil
        }
        for child in children {
            guard consumeNodeBudget(&visitedNodeCount) else { return nil }
            guard let role = requiredRole(from: child, reader: reader) else {
                return nil
            }
            let childDOMClasses: [String]
            if role == kAXGroupRole as String {
                guard let classes = domClasses(from: child, reader: reader) else {
                    return nil
                }
                childDOMClasses = classes
            } else {
                childDOMClasses = []
            }
            if containsPreformattedTextClass(childDOMClasses) {
                return inlineText(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount,
                    knownRole: role,
                    nodeAlreadyVisited: true,
                    knownDOMClasses: childDOMClasses
                )
            }
            if role != kAXStaticTextRole as String,
               let text = firstPreformattedDescendantText(
                   in: child,
                   reader: reader,
                   depth: depth + 1,
                   visitedNodeCount: &visitedNodeCount
               ) {
                return text
            }
        }
        return nil
    }

    private static func boundedChildren<Reader: AXReading>(
        of element: Reader.Element,
        reader: Reader
    ) -> [Reader.Element]? {
        guard !Task.isCancelled else { return nil }
        switch reader.childrenResult(
            of: element,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let children):
            guard children.count <= CodexExtractionDefaults.transcriptChildrenLimit else {
                return nil
            }
            return children
        case .noValue:
            return []
        case .failure:
            return nil
        }
    }

    /// Structural recognizers need to distinguish a transient AX read failure
    /// from a readable node whose shape simply exceeds the supported bound.
    /// The former invalidates the snapshot; the latter is an unsupported local
    /// fragment that can be omitted without attributing text across it.
    private static func boundedChildrenRecognition<Reader: AXReading>(
        of element: Reader.Element,
        reader: Reader
    ) -> BoundedChildrenRecognition<Reader.Element> {
        guard !Task.isCancelled else { return .readFailed }
        switch reader.childrenResult(
            of: element,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let children):
            guard children.count <=
                    CodexExtractionDefaults.transcriptChildrenLimit else {
                return .overLimit
            }
            return .available(children)
        case .noValue:
            return .available([])
        case .failure:
            return .readFailed
        }
    }

    private static func consumeNodeBudget(_ visitedNodeCount: inout Int) -> Bool {
        guard !Task.isCancelled,
              visitedNodeCount <
                CodexExtractionDefaults.transcriptNodeBudget else {
            return false
        }
        visitedNodeCount += 1
        return true
    }

    private static func consumeTableChromeNodeBudget(
        _ visitedNodeCount: inout Int
    ) -> Bool {
        guard !Task.isCancelled,
              visitedNodeCount < tableChromeNodeBudget else {
            return false
        }
        visitedNodeCount += 1
        return true
    }

    private static func isKnownTranscriptLeafRole(_ role: String) -> Bool {
        switch role {
        case "AXStaticText", "AXListMarker", "AXImage", "AXButton", "AXLink":
            return true
        default:
            return false
        }
    }

    private static func controlEntry<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> Entry? {
        guard let controlText = controlText(from: element, reader: reader) else {
            return nil
        }
        let normalized = controlText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "copy message" {
            return Entry(kind: .copyControl, text: controlText)
        }
        if normalized == "fork from this point" ||
            normalized == "continue in new task from here" ||
            normalized == "continue in new chat from here" {
            return Entry(kind: .agentEndControl, text: controlText)
        }
        return Entry(kind: .other, text: controlText)
    }

    private static func textEntry<Reader: AXReading>(
        from element: Reader.Element,
        role: String,
        reader: Reader
    ) -> Entry? {
        guard role == kAXStaticTextRole as String,
              let text = firstNonEmptyAttribute(
                  [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute],
                  from: element,
                  reader: reader
              ) else {
            return nil
        }
        return Entry(kind: .text, text: text)
    }

    private static func controlText<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> String? {
        firstNonEmptyAttribute(
            [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute],
            from: element,
            reader: reader
        ) ?? firstDescendantStaticText(in: element, reader: reader, depth: 0)
    }

    private static func firstDescendantStaticText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int
    ) -> String? {
        guard !Task.isCancelled,
              depth < 2,
              let children = reader.children(
                  of: element,
                  timeout: CodexExtractionDefaults.axTranscriptTimeout
              ) else {
            return nil
        }
        for child in children.prefix(CodexExtractionDefaults.transcriptChildrenLimit) {
            guard !Task.isCancelled else { return nil }
            guard let role = requiredRole(from: child, reader: reader) else {
                return nil
            }
            if let entry = textEntry(from: child, role: role, reader: reader) {
                return entry.text
            }
            if let text = firstDescendantStaticText(
                in: child,
                reader: reader,
                depth: depth + 1
            ) {
                return text
            }
        }
        return nil
    }

    private static func isControlRole(_ role: String) -> Bool {
        role == kAXButtonRole as String ||
            role == kAXCheckBoxRole as String ||
            role == kAXPopUpButtonRole as String ||
            role == "AXMenuButton"
    }

    private static func containsNonTranscriptChromeClass(_ classes: [String]) -> Bool {
        guard !classes.isEmpty else { return false }
        return classes.contains { className in
            let normalized = className.lowercased()
            return normalized == "group/end-resource" ||
                normalized == "group/turn-diff-header" ||
                normalized.contains("summary-panel") ||
                normalized.contains("thread-floating-content")
        }
    }

    private static func isTopLevelTranscriptChromeContainer(_ classes: [String]) -> Bool {
        // Current Codex activity rows expose exactly `[outline-none]`. User
        // message bubbles instead contain `focus-visible:outline-none`, so
        // token substring matching would discard real conversation text.
        hasExactClassSet(classes, expected: ["outline-none"]) ||
            hasExactClassSet(
                classes,
                expected: ["min-w-0", "text-size-chat", "py-0"]
            ) ||
            hasExactClassSet(
                classes,
                expected: ["min-w-0", "text-size-chat", "relative", "overflow-visible", "py-0"]
            ) ||
            hasExactClassSet(
                classes,
                expected: ["text-size-chat", "text-token-text-secondary"]
            )
    }

    private static func isKnownTopLevelTranscriptChromeContainer(_ classes: [String]) -> Bool {
        isTopLevelTranscriptChromeContainer(classes) ||
            containsNonTranscriptChromeClass(classes)
    }

    /// Codex exposes Markdown tables through a semantic AX grid plus duplicate
    /// column/header references. Styling wrappers and adjacent controls can
    /// change independently, so table proof comes only from coordinates and
    /// ordered references. Only row-major cells enter transcript context.
    private static func markdownTable<Reader: AXReading>(
        in wrapper: Reader.Element,
        reader: Reader,
        visitedNodeCount: inout Int
    ) -> MarkdownTableRecognition {
        let wrapperChildren: [Reader.Element]
        switch boundedChildrenRecognition(of: wrapper, reader: reader) {
        case .available(let children):
            wrapperChildren = children
        case .overLimit:
            return .unprovenStructure
        case .readFailed:
            return .readFailed
        }
        guard let firstChild = wrapperChildren.first else {
            return .unprovenStructure
        }
        guard consumeNodeBudget(&visitedNodeCount) else {
            return .readFailed
        }
        switch semanticRole(from: firstChild, reader: reader) {
        case .value("AXTable"):
            break
        case .value:
            return .notCandidate
        case .noValue:
            return .unprovenStructure
        case .readFailed:
            return .readFailed
        }
        let tableSiblings = wrapperChildren.dropFirst()
        let declaredRowCount: Int
        switch semanticInt(
            "AXARIARowCount",
            from: wrapperChildren[0],
            reader: reader
        ) {
        case .value(let count) where count > 0:
            declaredRowCount = count
        case .value, .noValue:
            return .unreadableTable
        case .readFailed:
            return .readFailed
        }
        let declaredColumnCount: Int
        switch semanticInt(
            "AXARIAColumnCount",
            from: wrapperChildren[0],
            reader: reader
        ) {
        case .value(let count) where count > 0:
            declaredColumnCount = count
        case .value, .noValue:
            return .unreadableTable
        case .readFailed:
            return .readFailed
        }
        let (gridCellCount, gridOverflow) =
            declaredRowCount.multipliedReportingOverflow(
                by: declaredColumnCount
            )
        let (axisCount, axisOverflow) =
            declaredRowCount.addingReportingOverflow(
                declaredColumnCount
            )
        let (expectedChildCount, childCountOverflow) =
            axisCount.addingReportingOverflow(1)
        guard !gridOverflow,
              !axisOverflow,
              !childCountOverflow,
              gridCellCount <=
                  CodexExtractionDefaults.transcriptChildrenLimit,
              expectedChildCount <=
                  CodexExtractionDefaults.transcriptChildrenLimit else {
            return .unreadableTable
        }
        let tableChildren: [Reader.Element]
        switch boundedChildrenRecognition(
            of: wrapperChildren[0],
            reader: reader
        ) {
        case .available(let children):
            tableChildren = children
        case .overLimit:
            return .unreadableTable
        case .readFailed:
            return .readFailed
        }
        guard tableChildren.count == expectedChildCount else {
            return .unreadableTable
        }

        var rows: [Reader.Element] = []
        var columns: [Reader.Element] = []
        var headerReferenceGroup: Reader.Element?
        var reachedColumnMetadata = false
        for (index, child) in tableChildren.enumerated() {
            guard consumeNodeBudget(&visitedNodeCount) else {
                return .readFailed
            }
            let role: String
            switch semanticRole(from: child, reader: reader) {
            case .value(let resolvedRole):
                role = resolvedRole
            case .noValue:
                return .unreadableTable
            case .readFailed:
                return .readFailed
            }
            switch role {
            case "AXRow" where !reachedColumnMetadata:
                rows.append(child)
            case "AXColumn" where !rows.isEmpty && headerReferenceGroup == nil:
                reachedColumnMetadata = true
                columns.append(child)
            case "AXGroup"
                where !rows.isEmpty &&
                    !columns.isEmpty &&
                    headerReferenceGroup == nil &&
                    index == tableChildren.index(before: tableChildren.endIndex):
                reachedColumnMetadata = true
                headerReferenceGroup = child
            default:
                return .unreadableTable
            }
        }
        guard !rows.isEmpty,
              !columns.isEmpty,
              let headerReferenceGroup,
              rows.count == declaredRowCount,
              columns.count == declaredColumnCount else {
            return .unreadableTable
        }

        var rowCells: [[Reader.Element]] = []
        var renderedRows: [String] = []
        for (rowIndex, row) in rows.enumerated() {
            let cells: [Reader.Element]
            switch boundedChildrenRecognition(of: row, reader: reader) {
            case .available(let children):
                cells = children
            case .overLimit:
                return .unreadableTable
            case .readFailed:
                return .readFailed
            }
            guard cells.count == declaredColumnCount else {
                return .unreadableTable
            }

            var renderedCells: [String] = []
            for (columnIndex, cell) in cells.enumerated() {
                guard consumeNodeBudget(&visitedNodeCount) else {
                    return .readFailed
                }
                switch semanticRole(from: cell, reader: reader) {
                case .value("AXCell"):
                    break
                case .value, .noValue:
                    return .unreadableTable
                case .readFailed:
                    return .readFailed
                }
                switch semanticInt(
                    "AXARIARowIndex",
                    from: cell,
                    reader: reader
                ) {
                case .value(let value) where value == rowIndex + 1:
                    break
                case .value, .noValue:
                    return .unreadableTable
                case .readFailed:
                    return .readFailed
                }
                switch semanticInt(
                    "AXARIAColumnIndex",
                    from: cell,
                    reader: reader
                ) {
                case .value(let value) where value == columnIndex + 1:
                    break
                case .value, .noValue:
                    return .unreadableTable
                case .readFailed:
                    return .readFailed
                }
                guard let cellText = inlineText(
                    in: cell,
                    reader: reader,
                    depth: 3,
                    visitedNodeCount: &visitedNodeCount,
                    knownRole: "AXCell",
                    nodeAlreadyVisited: true,
                    knownDOMClasses: []
                ) else {
                    // The grid, row, cell role, and coordinates are already
                    // proven. An unreadable cell can lose assistant content,
                    // but it cannot hide a transcript turn boundary. Preserve
                    // cancellation and global traversal exhaustion as failed
                    // snapshots; otherwise omit this table locally.
                    if Task.isCancelled ||
                        visitedNodeCount >=
                            CodexExtractionDefaults.transcriptNodeBudget {
                        return .readFailed
                    }
                    return .unreadableTable
                }
                let renderedCell = cellText.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                renderedCells.append(renderedCell)
            }
            rowCells.append(cells)
            renderedRows.append(renderedCells.joined(separator: " | "))
        }

        guard columns.count == declaredColumnCount else {
            return .unreadableTable
        }
        switch tableReferenceMetadata(
            columns: columns,
            headerReferenceGroup: headerReferenceGroup,
            rowCells: rowCells,
            reader: reader,
            visitedNodeCount: &visitedNodeCount
        ) {
        case .valid:
            break
        case .malformed:
            return .unreadableTable
        case .readFailed:
            return .readFailed
        }
        var omittedSiblingFacts = false
        var chromeVisitedNodeCount = 0
        for sibling in tableSiblings {
            guard !Task.isCancelled else { return .readFailed }
            switch nonTextualTableChrome(
                in: sibling,
                reader: reader,
                depth: 0,
                visitedNodeCount: &chromeVisitedNodeCount
            ) {
            case .valid:
                break
            case .malformed:
                omittedSiblingFacts = true
            case .readFailed:
                guard !Task.isCancelled else { return .readFailed }
                omittedSiblingFacts = true
            }
        }
        return .valid(
            text: renderedRows.joined(separator: "\n"),
            omittedSiblingFacts: omittedSiblingFacts
        )
    }

    private static func nonTextualTableChrome<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> StructuralRecognition {
        guard depth <= tableChromeDepthLimit else { return .malformed }
        guard consumeTableChromeNodeBudget(&visitedNodeCount) else {
            return .readFailed
        }
        let role: String
        switch semanticRole(from: element, reader: reader) {
        case .value(let resolvedRole):
            role = resolvedRole
        case .noValue:
            return .malformed
        case .readFailed:
            return .readFailed
        }
        if role == kAXGroupRole as String {
            let children: [Reader.Element]
            switch boundedChildrenRecognition(of: element, reader: reader) {
            case .available(let availableChildren):
                children = availableChildren
            case .overLimit:
                return .malformed
            case .readFailed:
                return .readFailed
            }
            for child in children {
                switch nonTextualTableChrome(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    visitedNodeCount: &visitedNodeCount
                ) {
                case .valid:
                    break
                case .malformed:
                    return .malformed
                case .readFailed:
                    return .readFailed
                }
            }
            return .valid
        }
        if isControlRole(role) || role == "AXImage" {
            return .valid
        }
        return .malformed
    }

    private static func tableReferenceMetadata<Reader: AXReading>(
        columns: [Reader.Element],
        headerReferenceGroup: Reader.Element,
        rowCells: [[Reader.Element]],
        reader: Reader,
        visitedNodeCount: inout Int
    ) -> StructuralRecognition {
        for (columnIndex, column) in columns.enumerated() {
            let referencedCells: [Reader.Element]
            switch boundedChildrenRecognition(of: column, reader: reader) {
            case .available(let children):
                referencedCells = children
            case .overLimit:
                return .malformed
            case .readFailed:
                return .readFailed
            }
            guard referencedCells.count == rowCells.count else {
                return .malformed
            }
            for rowIndex in rowCells.indices {
                guard consumeNodeBudget(&visitedNodeCount) else {
                    return .readFailed
                }
                guard reader.elementsEqual(
                    referencedCells[rowIndex],
                    rowCells[rowIndex][columnIndex]
                ) else {
                    return .malformed
                }
            }
        }

        let referencedHeaders: [Reader.Element]
        switch boundedChildrenRecognition(
            of: headerReferenceGroup,
            reader: reader
        ) {
        case .available(let children):
            referencedHeaders = children
        case .overLimit:
            return .malformed
        case .readFailed:
            return .readFailed
        }
        guard referencedHeaders.count == rowCells[0].count else {
            return .malformed
        }
        for index in rowCells[0].indices {
            guard consumeNodeBudget(&visitedNodeCount) else {
                return .readFailed
            }
            guard reader.elementsEqual(
                referencedHeaders[index],
                rowCells[0][index]
            ) else {
                return .malformed
            }
        }
        return .valid
    }

    private static func responseAnnotationAttachment<Reader: AXReading>(
        in element: Reader.Element,
        domClasses wrapperDOMClasses: [String],
        reader: Reader,
        visitedNodeCount: inout Int
    ) -> ResponseAnnotationAttachmentRecognition {
        guard hasExactClassSet(
            wrapperDOMClasses,
            expected: ["group", "relative", "inline-flex"]
        ) else {
            return .notCandidate
        }
        let children: [Reader.Element]
        switch boundedChildrenRecognition(of: element, reader: reader) {
        case .available(let availableChildren):
            children = availableChildren
        case .overLimit:
            return .malformed
        case .readFailed:
            return .readFailed
        }
        guard children.count == 1,
              let popUpButton = children.first else {
            return .malformed
        }
        guard consumeNodeBudget(&visitedNodeCount) else {
            return .readFailed
        }
        switch semanticRole(from: popUpButton, reader: reader) {
        case .value(let role)
            where role == kAXPopUpButtonRole as String:
            break
        case .value, .noValue:
            return .malformed
        case .readFailed:
            return .readFailed
        }
        guard let popUpClasses = domClasses(
                  from: popUpButton,
                  reader: reader
              ),
              popUpClasses.contains(where: {
                  $0.lowercased() == "composer-attachment-surface"
              }) else {
            return .malformed
        }
        let title: String
        switch reader.stringAttributeResult(
            kAXTitleAttribute,
            from: popUpButton,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let value):
            title = value
        case .noValue:
            return .malformed
        case .failure:
            return .readFailed
        }
        guard let count = responseAnnotationCount(from: title) else {
            return .malformed
        }
        switch semanticBool(
            kAXExpandedAttribute,
            from: popUpButton,
            reader: reader
        ) {
        case .value(false):
            break
        case .value, .noValue:
            return .malformed
        case .readFailed:
            return .readFailed
        }
        switch semanticBool(
            "AXHasPopup",
            from: popUpButton,
            reader: reader
        ) {
        case .value(true):
            break
        case .value, .noValue:
            return .malformed
        case .readFailed:
            return .readFailed
        }
        return .valid(count: count)
    }

    private static func responseAnnotationCount(from title: String) -> Int? {
        let parts = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
        guard parts.count == 2,
              let count = Int(parts[0]),
              count > 0 else {
            return nil
        }
        let expectedNoun = count == 1 ? "annotation" : "annotations"
        guard parts[1] == expectedNoun else { return nil }
        return count
    }

    private static func isUserSpeakerHeading(_ text: String) -> Bool {
        normalizedSpeakerHeading(text) == "you said:"
    }

    private static func isAgentSpeakerHeading(_ text: String) -> Bool {
        normalizedSpeakerHeading(text) == "chatgpt said:"
    }

    private static func isProvenSpeakerHeadingClasses(
        _ classes: [String]
    ) -> Bool {
        hasExactClassSet(
            classes,
            expected: ["sr-only", "select-none"]
        )
    }

    private static func normalizedSpeakerHeading(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func isUserMessageContainer(_ classes: [String]) -> Bool {
        let classSet = Set(classes.map { $0.lowercased() })
        return classSet.contains("bg-token-foreground/5") &&
            classSet.contains("max-w-[77%]")
    }

    private static func isUserMessageCandidateContainer(_ classes: [String]) -> Bool {
        let classSet = Set(classes.map { $0.lowercased() })
        return classSet.contains("break-words") &&
            classSet.contains("rounded-2xl") &&
            classSet.contains("px-3") &&
            classSet.contains("py-2")
    }

    private static func isEditUserMessageControl(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ==
            "edit user message"
    }

    private static func isSupportedAgentTextContainer(
        role: String,
        domClasses: [String]
    ) -> Bool {
        if role == kAXListRole as String || role == "AXHeading" {
            return true
        }
        guard role == kAXGroupRole as String else { return false }
        if containsPreformattedCodeContainerClass(domClasses) {
            return true
        }
        if domClasses.contains(where: {
            $0.lowercased().hasPrefix("_markdowntext_")
        }) {
            return true
        }
        // Codex 26.803 capture `live-1786295446-4DE36A66` exposes each
        // assistant prose paragraph as a top-level AXGroup whose complete
        // class list is one generated `_Paragraph_*` class. Match that exact
        // shape so unrelated or structurally ambiguous groups remain gaps.
        if hasExactGeneratedClassShape(
            domClasses,
            fixed: [],
            generatedPrefixes: ["_paragraph_"]
        ) {
            return true
        }
        return false
    }

    private static func isTopLevelTranscriptTimestamp(_ text: String) -> Bool {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard tokens.count == 1 || tokens.count == 2 else { return false }
        if tokens.count == 2,
           !weekdayNames.contains(tokens[0].lowercased()) {
            return false
        }
        guard let timeToken = tokens.last else { return false }
        let components = timeToken.split(separator: ":", omittingEmptySubsequences: false)
        guard components.count == 2,
              (1...2).contains(components[0].count),
              components[1].count == 2,
              let hour = Int(components[0]),
              let minute = Int(components[1]) else {
            return false
        }
        return (0...23).contains(hour) && (0...59).contains(minute)
    }

    private static var weekdayNames: Set<String> {
        [
            "monday", "tuesday", "wednesday", "thursday",
            "friday", "saturday", "sunday",
        ]
    }

    private static func isTopLevelStoppedStatus(_ text: String) -> Bool {
        let normalized = text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
        return normalized.range(
            of: #"^you stopped after \d+(?:h|m|s)(?:\s+\d+(?:h|m|s))*$"#,
            options: .regularExpression
        ) != nil
    }

    private static func isTopLevelSentAsGoalStatus(_ text: String) -> Bool {
        text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased() == "sent as goal"
    }

    private static func hasExactClassSet(_ classes: [String], expected: Set<String>) -> Bool {
        classes.count == expected.count &&
            Set(classes.map { $0.lowercased() }) == expected
    }

    private static func hasExactGeneratedClassShape(
        _ classes: [String],
        fixed: Set<String>,
        generatedPrefixes: [String]
    ) -> Bool {
        var remainingClasses = classes.map { $0.lowercased() }
        for prefix in generatedPrefixes {
            guard let index = remainingClasses.firstIndex(where: {
                $0.hasPrefix(prefix)
            }) else {
                return false
            }
            remainingClasses.remove(at: index)
        }
        return remainingClasses.count == fixed.count &&
            Set(remainingClasses) == fixed
    }

    private static func containsPreformattedCodeContainerClass(_ classes: [String]) -> Bool {
        classes.contains { className in
            className.lowercased().contains("codeblock")
        }
    }

    private static func containsPreformattedTextClass(_ classes: [String]) -> Bool {
        classes.contains { className in
            className.lowercased().contains("whitespace-pre")
        }
    }

    private static func isInlineChromeControl(_ text: String) -> Bool {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return [
            "bad response",
            "copy",
            "good response",
            "redo",
            "review",
            "undo",
        ].contains(normalized)
    }

    private static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String]? {
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ) {
            return classes
        }
        guard let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ) else {
            return nil
        }
        return classString
            .split(separator: ",")
            .map {
                $0.trimmingCharacters(
                    in: CharacterSet(charactersIn: " []\n\t")
                )
            }
            .filter { !$0.isEmpty }
    }

    private static func requiredRole<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> String? {
        guard let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ), !role.isEmpty else {
            return nil
        }
        return role
    }

    private static func semanticRole<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> SemanticStringRead {
        switch reader.stringAttributeResult(
            kAXRoleAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let role):
            return role.isEmpty ? .noValue : .value(role)
        case .noValue:
            return .noValue
        case .failure:
            return .readFailed
        }
    }

    private static func semanticInt<Reader: AXReading>(
        _ attribute: String,
        from element: Reader.Element,
        reader: Reader
    ) -> SemanticValueRecognition<Int> {
        switch reader.intAttributeResult(
            attribute,
            from: element,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let value):
            return .value(value)
        case .noValue:
            return .noValue
        case .failure:
            return .readFailed
        }
    }

    private static func semanticBool<Reader: AXReading>(
        _ attribute: String,
        from element: Reader.Element,
        reader: Reader
    ) -> SemanticValueRecognition<Bool> {
        switch reader.boolAttributeResult(
            attribute,
            from: element,
            timeout: CodexExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let value):
            return .value(value)
        case .noValue:
            return .noValue
        case .failure:
            return .readFailed
        }
    }

    private static func firstNonEmptyAttribute<Reader: AXReading>(
        _ attributes: [String],
        from element: Reader.Element,
        reader: Reader
    ) -> String? {
        for attribute in attributes {
            guard let value = reader.stringAttribute(
                attribute,
                from: element,
                timeout: CodexExtractionDefaults.axTranscriptTimeout
            )?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else {
                continue
            }
            return value
        }
        return nil
    }

    private static func firstAttributePreservingWhitespace<Reader: AXReading>(
        _ attributes: [String],
        from element: Reader.Element,
        reader: Reader
    ) -> String? {
        for attribute in attributes {
            guard let value = reader.stringAttribute(
                attribute,
                from: element,
                timeout: CodexExtractionDefaults.axTranscriptTimeout
            ), !value.isEmpty else {
                continue
            }
            return value
        }
        return nil
    }
}
