import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

/// Product-provided typed message fragments paired with the authoritative full
/// message body.
///
/// Agent-chat policy uses fragment kinds only for structural projection. It
/// does not classify or delete fragment content.
public struct AgentChatSurfaceMessageUnit: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case content
        case heading
    }

    public let text: String
    public let kind: Kind

    public init(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
    }
}

/// One structurally proven completed agent-chat exchange.
///
/// The raw message strings remain copy-on-write surface facts here. Expensive
/// mechanical normalization and prompt projection happen only after the
/// observation cache proves that these facts changed.
public struct AgentChatSurfaceExchange: Equatable, Sendable {
    public let userMessage: String
    public let assistantMessageFragments: [String]
    public let assistantMessageUnits: [AgentChatSurfaceMessageUnit]

    public init(
        userMessage: String,
        assistantMessageFragments: [String],
        assistantMessageUnits: [AgentChatSurfaceMessageUnit] = []
    ) {
        self.userMessage = userMessage
        self.assistantMessageFragments = assistantMessageFragments
        self.assistantMessageUnits = assistantMessageUnits
    }
}

/// One app-product observation of the stable transcript surrounding a live
/// draft. A draft revision does not manufacture a new context observation.
public struct AgentChatSurfaceContextObservation: Equatable, Sendable {
    public let readState: SurfaceContextReadState
    public let completedExchanges: [AgentChatSurfaceExchange]

    public init(
        readState: SurfaceContextReadState,
        completedExchanges: [AgentChatSurfaceExchange]
    ) {
        self.readState = readState
        self.completedExchanges = Array(
            completedExchanges.suffix(2)
        )
    }
}

/// Product-owned selection of structurally proven transcript exchanges.
///
/// Speaker and message boundaries come from SurfaceAdapters. This reducer does
/// not rewrite message bodies or join large assistant messages while the user
/// types; it retains raw fragments for the observation-keyed projection cache.
enum AgentChatRecentTranscriptPolicy {
    private struct PendingExchange {
        let userMessage: String
        var assistantMessages: [String]
    }

    static func completedExchanges(
        from messages: [AgentTranscriptMessageEvidence]
    ) -> [AgentChatSurfaceExchange] {
        var completed: [AgentChatSurfaceExchange] = []
        var pending: PendingExchange?

        func appendPendingIfComplete() {
            guard let pending,
                  !pending.assistantMessages.isEmpty else {
                return
            }
            completed.append(
                AgentChatSurfaceExchange(
                    userMessage: pending.userMessage,
                    assistantMessageFragments:
                        pending.assistantMessages
                )
            )
            if completed.count > 2 {
                completed.removeFirst()
            }
        }

        for message in messages {
            switch message.speaker {
            case .user:
                appendPendingIfComplete()
                pending = PendingExchange(
                    userMessage: message.text,
                    assistantMessages: []
                )
            case .agent:
                guard pending != nil else { continue }
                pending?.assistantMessages.append(message.text)
            }
        }
        appendPendingIfComplete()
        return completed
    }
}

private enum AgentChatMechanicalText {
    static func bounded(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func joinedFragments(
        _ fragments: [String]
    ) -> String {
        fragments
            .map(bounded)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    static func lineCount(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return text.reduce(into: 1) { count, character in
            if character == "\n" {
                count += 1
            }
        }
    }
}

public protocol AgentChatSurfaceProduct {
    var agentChatSurfaceID: String { get }
    var agentChatRevisionId: UInt64 { get }
    var agentChatDraft: String { get }
    var agentChatContextObservation:
        AgentChatSurfaceContextObservation { get }
}

public struct AgentChatContextPolicyDiagnostics:
    Equatable,
    Sendable
{
    public let contextPolicy: String
    public let promptWordCeiling: Int
    public let promptTailWindowHeadroomWordCount: Int
    public let maxEarlierUserWords: Int
    public let maxEarlierAgentWords: Int
    public let maxLastUserWords: Int
    public let maxLastAgentWords: Int
    public let contextWordBudget: Int
    public let maxPromptContextCharacters: Int
    public let maxPromptContextLines: Int
    public let projectionStrategy: String
}

enum AgentChatContextProjectionStrategy: Equatable {
    /// Retain deterministic recent suffixes inside typed message boundaries.
    case stableTail
    /// Retain only complete mechanically parsed units, preserving both edges
    /// of a user turn when capacity permits.
    case edgePreservingCompleteUnits

    var diagnosticName: String {
        switch self {
        case .stableTail:
            return "stableTail"
        case .edgePreservingCompleteUnits:
            return "edgePreservingCompleteUnits"
        }
    }
}

/// Agent-chat context policy is deliberately content-agnostic.
///
/// The policy selects structurally extracted turns using only recency and
/// explicit prompt capacity. When a recent turn is larger than that capacity,
/// it retains a stable suffix window inside the same role/message boundary. It
/// never treats code, logs, URLs, paths, identifiers, numbers, symbols,
/// markdown, or status-like prose as lower-quality message content.
struct AgentChatContextPolicy {
    static let defaultPromptWordCeiling = 190
    static let defaultMaxEarlierUserWords = 20
    static let defaultMaxEarlierAgentWords = 30
    static let defaultMaxLastUserWords = 60
    static let defaultMaxLastAgentWords = 32
    static let defaultContextWordBudget = 36
    static let defaultMaxPromptContextCharacters = 180
    static let defaultMaxPromptContextLines = 2

    let promptWordCeiling: Int
    let promptTailWindowHeadroomWordCount: Int
    let maxEarlierUserWords: Int
    let maxEarlierAgentWords: Int
    let maxLastUserWords: Int
    let maxLastAgentWords: Int
    let contextWordBudget: Int
    let maxPromptContextCharacters: Int
    let maxPromptContextLines: Int
    let ongoingRoleBoundary: ChatProductParticipantRole?
    let projectionStrategy:
        AgentChatContextProjectionStrategy
    let promptSerializationMeasurer:
        any ChatPromptSerializationMeasuring
    let diagnostics: AgentChatContextPolicyDiagnostics

    init(
        promptWordCeiling: Int = Self.defaultPromptWordCeiling,
        promptTailWindowHeadroomWordCount: Int = 0,
        maxEarlierUserWords: Int = Self.defaultMaxEarlierUserWords,
        maxEarlierAgentWords: Int = Self.defaultMaxEarlierAgentWords,
        maxLastUserWords: Int = Self.defaultMaxLastUserWords,
        maxLastAgentWords: Int = Self.defaultMaxLastAgentWords,
        contextWordBudget: Int =
            Self.defaultContextWordBudget,
        maxPromptContextCharacters: Int =
            Self.defaultMaxPromptContextCharacters,
        maxPromptContextLines: Int =
            Self.defaultMaxPromptContextLines,
        ongoingRoleBoundary:
            ChatProductParticipantRole? = .user,
        projectionStrategy:
            AgentChatContextProjectionStrategy = .stableTail,
        contextPolicy: String =
            "agentChatStableTailV1",
        promptSerializationMeasurer:
            any ChatPromptSerializationMeasuring
    ) {
        let promptTailWindowPolicy =
            ProductPromptTailWindowPolicy(
                maximumPromptWordCount:
                    promptWordCeiling,
                headroomWordCount:
                    promptTailWindowHeadroomWordCount
            )
        self.promptWordCeiling =
            promptTailWindowPolicy.maximumPromptWordCount
        self.promptTailWindowHeadroomWordCount =
            promptTailWindowPolicy.headroomWordCount
        self.maxEarlierUserWords = max(0, maxEarlierUserWords)
        self.maxEarlierAgentWords = max(0, maxEarlierAgentWords)
        self.maxLastUserWords = max(0, maxLastUserWords)
        self.maxLastAgentWords = max(0, maxLastAgentWords)
        self.contextWordBudget =
            max(0, contextWordBudget)
        self.maxPromptContextCharacters =
            max(0, maxPromptContextCharacters)
        self.maxPromptContextLines =
            max(0, maxPromptContextLines)
        self.ongoingRoleBoundary = ongoingRoleBoundary
        self.projectionStrategy = projectionStrategy
        self.promptSerializationMeasurer =
            promptSerializationMeasurer
        self.diagnostics = AgentChatContextPolicyDiagnostics(
            contextPolicy: contextPolicy,
            promptWordCeiling:
                promptTailWindowPolicy.maximumPromptWordCount,
            promptTailWindowHeadroomWordCount:
                promptTailWindowPolicy.headroomWordCount,
            maxEarlierUserWords: max(0, maxEarlierUserWords),
            maxEarlierAgentWords: max(0, maxEarlierAgentWords),
            maxLastUserWords: max(0, maxLastUserWords),
            maxLastAgentWords: max(0, maxLastAgentWords),
            contextWordBudget: max(0, contextWordBudget),
            maxPromptContextCharacters:
                max(0, maxPromptContextCharacters),
            maxPromptContextLines:
                max(0, maxPromptContextLines),
            projectionStrategy:
                projectionStrategy.diagnosticName
        )
    }

    fileprivate func stableContextWindow(
        completedExchanges: [AgentChatSurfaceExchange]
    ) -> AgentChatContextWindowResult {
        contextWindow(
            completedExchanges:
                Array(completedExchanges.suffix(2)),
            contextWordBudget: contextWordBudget
        )
    }

    fileprivate func runtimeDiagnosticFields(
        window: AgentChatContextWindowResult,
        liveDraft: String,
        contextApplied: Bool,
        contextFrameID: String,
        contextFrameReused: Bool,
        keyPrefix: String
    ) -> [String: String] {
        let measurement =
            promptSerializationMeasurer.serializationMeasurement(
                contextTurns: window.contextTurns,
                ongoingRoleBoundary:
                    window.contextTurns.isEmpty
                        ? nil
                        : ongoingRoleBoundary,
                userContext: ""
            )
        let selectedSlots = Set(
            window.selectedTurns.map(\.slot)
        )
        var fields: [String: String] = [
            "\(keyPrefix)ContextFrameID":
                contextFrameID,
            "\(keyPrefix)ContextFrameReused":
                bool(contextFrameReused),
            "\(keyPrefix)ContextFrameAvailable":
                bool(!window.contextTurns.isEmpty),
            "\(keyPrefix)ContextDraftWords":
                String(ChatTextCleanup.words(in: liveDraft).count),
            "\(keyPrefix)ContextBudgetWords":
                String(window.contextWordBudget),
            "\(keyPrefix)ContextSelectedTurnCount":
                String(window.contextTurns.count),
            "\(keyPrefix)ContextRenderedPromptWords":
                String(measurement.serializedContextWordCount),
            "\(keyPrefix)ContextRenderedPromptCharacters":
                String(
                    measurement.serializedContextCharacterCount
                ),
            "\(keyPrefix)ContextPromptWordCeiling":
                String(promptWordCeiling),
            "\(keyPrefix)ContextPromptTailWindowHeadroomWords":
                String(
                    promptTailWindowHeadroomWordCount
                ),
            "\(keyPrefix)ContextPromptCharacterLimit":
                String(maxPromptContextCharacters),
            "\(keyPrefix)ContextPromptLineLimit":
                String(maxPromptContextLines),
            "\(keyPrefix)ContextWholeTurnBoundaries":
                "true",
            "\(keyPrefix)ContextStableTailProjection":
                bool(
                    projectionStrategy == .stableTail
                ),
            "\(keyPrefix)ContextCompleteUnitProjection":
                bool(
                    projectionStrategy ==
                        .edgePreservingCompleteUnits
                ),
            "\(keyPrefix)ContextSemanticContentFiltering":
                "false",
            "\(keyPrefix)ContextApplied":
                bool(contextApplied),
        ]
        for processing in window.messageProcessing {
            let stem =
                "\(keyPrefix)Context\(processing.slot.diagnosticName)"
            fields["\(stem)SourcePresent"] =
                bool(processing.sourceWasPresent)
            fields["\(stem)RawLength"] =
                String(processing.rawLength)
            fields["\(stem)RawWords"] =
                String(processing.rawWordCount)
            fields["\(stem)NormalizedLength"] =
                String(processing.normalizedText.count)
            fields["\(stem)NormalizedWords"] =
                String(processing.normalizedWordCount)
            fields["\(stem)Selected"] =
                bool(selectedSlots.contains(processing.slot))
            let projectedText = window.selectedTurns.first(
                where: { $0.slot == processing.slot }
            )?.text ?? ""
            fields["\(stem)ProjectedLength"] =
                String(projectedText.count)
            fields["\(stem)ProjectedWords"] =
                String(
                    ChatTextCleanup.words(
                        in: projectedText
                    ).count
                )
        }
        return fields
    }

    private func contextWindow(
        completedExchanges: [AgentChatSurfaceExchange],
        contextWordBudget: Int
    ) -> AgentChatContextWindowResult {
        let materialized = completedExchanges.compactMap(
            materializedExchange
        )
        let recent = materialized.last
        let earlier = materialized.dropLast().last
        let processing = [
            processedMessage(
                earlier?.userMessage,
                slot: .earlierUser
            ),
            processedMessage(
                earlier?.assistantMessage,
                slot: .earlierAgent,
                surfaceUnits:
                    earlier?.assistantMessageUnits ?? []
            ),
            processedMessage(
                recent?.userMessage,
                slot: .previousUser
            ),
            processedMessage(
                recent?.assistantMessage,
                slot: .lastAgent,
                surfaceUnits:
                    recent?.assistantMessageUnits ?? []
            ),
        ]
        let turnsBySlot = Dictionary(
            uniqueKeysWithValues: processing.compactMap {
                item -> (
                    AgentChatContextSlot,
                    AgentChatWholeTurn
                )? in
                guard !item.normalizedText.isEmpty else {
                    return nil
                }
                return (
                    item.slot,
                    AgentChatWholeTurn(
                        slot: item.slot,
                        role: item.slot.role,
                        text: item.normalizedText,
                        surfaceUnits: item.surfaceUnits
                    )
                )
            }
        )
        let selected: [AgentChatWholeTurn]
        switch projectionStrategy {
        case .stableTail:
            selected = selectedTailProjectedTurns(
                turnsBySlot: turnsBySlot,
                contextWordBudget: contextWordBudget
            )
        case .edgePreservingCompleteUnits:
            selected = selectedCompleteUnitTurns(
                turnsBySlot: turnsBySlot,
                contextWordBudget: contextWordBudget
            )
        }
        return AgentChatContextWindowResult(
            contextTurns: selected.map {
                ChatProductContextTurn(
                    role: $0.role,
                    text: $0.text
                )
            },
            selectedTurns: selected,
            contextWordBudget: contextWordBudget,
            messageProcessing: processing
        )
    }

    private func materializedExchange(
        _ exchange: AgentChatSurfaceExchange
    ) -> AgentChatMaterializedExchange? {
        let userMessage = AgentChatMechanicalText.bounded(
            exchange.userMessage
        )
        let assistantMessage =
            AgentChatMechanicalText.joinedFragments(
                exchange.assistantMessageFragments
            )
        guard !userMessage.isEmpty,
              !assistantMessage.isEmpty else {
            return nil
        }

        let normalizedUnits =
            exchange.assistantMessageUnits.compactMap {
                unit -> AgentChatSurfaceMessageUnit? in
                let text = AgentChatMechanicalText.bounded(
                    unit.text
                )
                guard !text.isEmpty else { return nil }
                return AgentChatSurfaceMessageUnit(
                    text: text,
                    kind: unit.kind
                )
            }
        let representedText = normalizedUnits
            .map(\.text)
            .joined(separator: "\n")
        return AgentChatMaterializedExchange(
            userMessage: userMessage,
            assistantMessage: assistantMessage,
            assistantMessageUnits:
                ProductTextBytes.equals(
                    representedText,
                    assistantMessage
                )
                    ? normalizedUnits
                    : []
        )
    }

    /// Newer exchanges have first claim on capacity. Both role boundaries must
    /// survive projection together; if the recent pair cannot fit, selection
    /// falls back to an older complete pair rather than emitting an orphan role.
    private func selectedTailProjectedTurns(
        turnsBySlot:
            [AgentChatContextSlot: AgentChatWholeTurn],
        contextWordBudget: Int
    ) -> [AgentChatWholeTurn] {
        guard contextWordBudget > 0,
              maxPromptContextCharacters > 0,
              maxPromptContextLines > 0 else {
            return []
        }

        let recent = projectedExchangeSelection(
            user: turnsBySlot[.previousUser],
            agent: turnsBySlot[.lastAgent],
            preserving: [],
            contextWordBudget: contextWordBudget
        )
        if !recent.isEmpty {
            let earlier = projectedExchangeSelection(
                user: turnsBySlot[.earlierUser],
                agent: turnsBySlot[.earlierAgent],
                preserving: recent,
                prepending: true,
                contextWordBudget: contextWordBudget
            )
            return earlier.isEmpty ? recent : earlier
        }
        return projectedExchangeSelection(
            user: turnsBySlot[.earlierUser],
            agent: turnsBySlot[.earlierAgent],
            preserving: [],
            contextWordBudget: contextWordBudget
        )
    }

    /// Some writing surfaces place the stable topic at the leading edge while
    /// the trailing unit carries the latest hard constraint. This
    /// product-selected strategy keeps those edges using complete mechanically
    /// parsed units. Oversized units are not partially rewritten; another
    /// fitting unit or older exchange is used.
    private func selectedCompleteUnitTurns(
        turnsBySlot:
            [AgentChatContextSlot: AgentChatWholeTurn],
        contextWordBudget: Int
    ) -> [AgentChatWholeTurn] {
        guard contextWordBudget > 0,
              maxPromptContextCharacters > 0,
              maxPromptContextLines > 0 else {
            return []
        }

        let recent = completeUnitExchangeSelection(
            user: turnsBySlot[.previousUser],
            agent: turnsBySlot[.lastAgent],
            preserving: [],
            contextWordBudget: contextWordBudget
        )
        if !recent.isEmpty {
            let earlier = completeUnitExchangeSelection(
                user: turnsBySlot[.earlierUser],
                agent: turnsBySlot[.earlierAgent],
                preserving: recent,
                prepending: true,
                contextWordBudget: contextWordBudget
            )
            return earlier.isEmpty ? recent : earlier
        }
        return completeUnitExchangeSelection(
            user: turnsBySlot[.earlierUser],
            agent: turnsBySlot[.earlierAgent],
            preserving: [],
            contextWordBudget: contextWordBudget
        )
    }

    private func completeUnitExchangeSelection(
        user: AgentChatWholeTurn?,
        agent: AgentChatWholeTurn?,
        preserving baseTurns: [AgentChatWholeTurn],
        prepending: Bool = false,
        contextWordBudget: Int
    ) -> [AgentChatWholeTurn] {
        guard let user, let agent else { return [] }
        let userVariants = completeUnitVariants(
            for: user,
            preservesBothEdges: true
        )
        let agentVariants = completeUnitVariants(
            for: agent,
            preservesBothEdges: false
        )

        for userVariant in userVariants {
            for agentVariant in agentVariants {
                let exchange = [
                    userVariant,
                    agentVariant,
                ]
                let candidate = prepending
                    ? exchange + baseTurns
                    : baseTurns + exchange
                if projectedTurnsFit(
                    candidate,
                    contextWordBudget:
                        contextWordBudget
                ) {
                    return candidate
                }
            }
        }
        return []
    }

    private func completeUnitVariants(
        for turn: AgentChatWholeTurn,
        preservesBothEdges: Bool
    ) -> [AgentChatWholeTurn] {
        let sourceUnits = completeSourceUnits(
            for: turn
        )
        .filter {
            preservesBothEdges || !$0.isHeading
        }
        guard !sourceUnits.isEmpty else { return [] }

        var variants: [AgentChatWholeTurn] = []
        var seen: Set<[UInt8]> = []
        func appendVariant(
            _ indices: [Int]
        ) {
            let uniqueIndices = Array(Set(indices))
                .sorted()
            guard !uniqueIndices.isEmpty else { return }
            let text = completeUnitText(
                sourceUnits: sourceUnits,
                selectedIndices: uniqueIndices
            )
            let key = ChatTextCleanup.normalizedWhitespace(
                text
            )
            guard !key.isEmpty,
                  seen.insert(
                      ProductTextBytes.key(key)
                  ).inserted else {
                return
            }
            variants.append(
                AgentChatWholeTurn(
                    slot: turn.slot,
                    role: turn.role,
                    text: text,
                    projectionUnitCount:
                        AgentChatMechanicalText.lineCount(
                            in: text
                        )
                )
            )
        }

        appendVariant(Array(sourceUnits.indices))
        if preservesBothEdges,
           let firstIndex = sourceUnits.indices.first,
           let lastIndex = sourceUnits.indices.last {
            appendVariant([firstIndex, lastIndex])
            appendVariant([lastIndex])
            appendVariant([firstIndex])
            for index in sourceUnits.indices.reversed()
            where index != firstIndex &&
                index != lastIndex {
                appendVariant([index])
            }
        } else {
            for index in sourceUnits.indices.reversed() {
                if index > sourceUnits.startIndex {
                    appendVariant([
                        sourceUnits.index(before: index),
                        index,
                    ])
                }
                appendVariant([index])
            }
        }
        return variants
    }

    private func completeSourceUnits(
        for turn: AgentChatWholeTurn
    ) -> [AgentChatCompleteSourceUnit] {
        if !turn.surfaceUnits.isEmpty {
            var result: [AgentChatCompleteSourceUnit] = []
            for surfaceUnit in turn.surfaceUnits {
                var parsed = completeSentenceUnits(
                    in: surfaceUnit.text,
                    isHeading:
                        surfaceUnit.kind == .heading
                )
                if !result.isEmpty,
                   let first = parsed.first {
                    parsed[0] =
                        AgentChatCompleteSourceUnit(
                            text: first.text,
                            isHeading: first.isHeading,
                            separatorBefore:
                                "\n" +
                                first.separatorBefore
                        )
                }
                result.append(contentsOf: parsed)
            }
            return result
        }
        return completeSentenceUnits(
            in: turn.text,
            isHeading: false
        )
    }

    /// Sentence and line boundaries are mechanical structure only. Separators
    /// remain attached to their following unit so retaining adjacent units
    /// reconstructs the original line breaks, spaces, and indentation.
    private func completeSentenceUnits(
        in source: String,
        isHeading: Bool
    ) -> [AgentChatCompleteSourceUnit] {
        let text = AgentChatMechanicalText.bounded(
            source
        )
        guard !text.isEmpty else { return [] }

        var units: [AgentChatCompleteSourceUnit] = []
        var separatorBefore = ""
        var start = text.startIndex
        var index = text.startIndex

        func appendUnit(
            endingAt end: String.Index
        ) {
            guard start < end else { return }
            let unitText = String(text[start..<end])
            guard unitText.contains(where: {
                !$0.isWhitespace
            }) else {
                return
            }
            units.append(
                AgentChatCompleteSourceUnit(
                    text: unitText,
                    isHeading: isHeading,
                    separatorBefore: separatorBefore
                )
            )
            separatorBefore = ""
        }

        func consumeSeparator(
            from lowerBound: String.Index
        ) -> String.Index {
            var upperBound = lowerBound
            while upperBound < text.endIndex,
                  text[upperBound].isWhitespace {
                upperBound = text.index(
                    after: upperBound
                )
            }
            separatorBefore +=
                String(text[lowerBound..<upperBound])
            return upperBound
        }

        while index < text.endIndex {
            let character = text[index]
            if character == "\n" {
                appendUnit(endingAt: index)
                start = consumeSeparator(from: index)
                index = start
                continue
            }
            if ".!?".contains(character) {
                let next = text.index(after: index)
                if next == text.endIndex ||
                    text[next].isWhitespace {
                    appendUnit(endingAt: next)
                    start = consumeSeparator(from: next)
                    index = start
                    continue
                }
            }
            index = text.index(after: index)
        }
        appendUnit(endingAt: text.endIndex)
        return units
    }

    private func completeUnitText(
        sourceUnits: [AgentChatCompleteSourceUnit],
        selectedIndices: [Int]
    ) -> String {
        var result = ""
        var previousIndex: Int?
        for index in selectedIndices {
            let unit = sourceUnits[index]
            if let previousIndex {
                result += index == previousIndex + 1
                    ? unit.separatorBefore
                    : "\n" +
                        leadingIndentation(
                            in: unit.separatorBefore
                        )
            } else {
                result += leadingIndentation(
                    in: unit.separatorBefore
                )
            }
            result += unit.text
            previousIndex = index
        }
        return result
    }

    private func leadingIndentation(
        in separator: String
    ) -> String {
        guard let newline = separator.lastIndex(
            of: "\n"
        ) else {
            return ""
        }
        return String(
            separator[
                separator.index(after: newline)...
            ]
        )
    }

    private func projectedExchangeSelection(
        user: AgentChatWholeTurn?,
        agent: AgentChatWholeTurn?,
        preserving baseTurns: [AgentChatWholeTurn],
        prepending: Bool = false,
        contextWordBudget: Int
    ) -> [AgentChatWholeTurn] {
        guard let user, let agent,
              let projectedCandidate =
                tailProjectedTurns(
                    [user, agent],
                    preserving: baseTurns,
                    prepending: prepending,
                    contextWordBudget:
                        contextWordBudget
                ) else {
            return []
        }
        let candidate = prepending
            ? projectedCandidate + baseTurns
            : baseTurns + projectedCandidate
        guard projectedTurnsFit(
            candidate,
            contextWordBudget: contextWordBudget
        ) else {
            return []
        }
        return candidate
    }

    private func tailProjectedTurns(
        _ sourceTurns: [AgentChatWholeTurn],
        preserving baseTurns: [AgentChatWholeTurn],
        prepending: Bool,
        contextWordBudget: Int
    ) -> [AgentChatWholeTurn]? {
        let remainingLineCount =
            maxPromptContextLines -
            baseTurns.reduce(0) {
                $0 + $1.projectionUnitCount
            }
        guard !sourceTurns.isEmpty,
              sourceTurns.count <= remainingLineCount else {
            return nil
        }
        let lineCapacities = projectedCapacities(
            available: sourceTurns.map(
                \.projectionUnitCount
            ),
            totalCapacity: remainingLineCount
        )
        guard lineCapacities.count == sourceTurns.count else {
            return nil
        }
        let lineProjected = zip(
            sourceTurns,
            lineCapacities
        ).map { source, capacity in
            AgentChatWholeTurn(
                slot: source.slot,
                role: source.role,
                text: tailLineWindow(
                    source.text,
                    maximumLines: capacity
                )
            )
        }
        guard lineProjected.allSatisfy({
            !$0.text.isEmpty
        }) else {
            return nil
        }
        let remainingWordCount =
            contextWordBudget -
            baseTurns.reduce(0) {
                $0 + $1.wordCount
            }
        guard remainingWordCount >= sourceTurns.count else {
            return nil
        }

        let structuralTurns = lineProjected.map {
            ChatProductContextTurn(
                role: $0.role,
                text: ""
            )
        }
        let baseContextTurns = baseTurns.map {
            ChatProductContextTurn(
                role: $0.role,
                text: $0.text
            )
        }
        let combinedStructuralTurns = prepending
            ? structuralTurns + baseContextTurns
            : baseContextTurns + structuralTurns
        let structuralCharacterCount =
            promptSerializationMeasurer
                .serializationMeasurement(
                    contextTurns:
                        combinedStructuralTurns,
                    ongoingRoleBoundary: nil,
                    userContext: ""
                )
                .serializedContextCharacterCount
        let remainingCharacterCount =
            maxPromptContextCharacters -
            structuralCharacterCount
        guard remainingCharacterCount >= lineProjected.count else {
            return nil
        }

        let wordCapacities = projectedCapacities(
            available: lineProjected.map {
                min(
                    $0.wordCount,
                    wordLimit(for: $0.slot)
                )
            },
            totalCapacity: remainingWordCount
        )
        guard wordCapacities.count == lineProjected.count else {
            return nil
        }
        let wordProjected = zip(
            lineProjected,
            wordCapacities
        ).map { source, capacity in
            AgentChatWholeTurn(
                slot: source.slot,
                role: source.role,
                text: tailWordWindow(
                    source.text,
                    maximumWords: capacity
                )
            )
        }
        guard wordProjected.allSatisfy({
            !$0.text.isEmpty
        }) else {
            return nil
        }

        let characterCapacities = projectedCapacities(
            available: wordProjected.map {
                $0.text.count
            },
            totalCapacity: remainingCharacterCount
        )
        guard characterCapacities.count ==
                wordProjected.count else {
            return nil
        }
        let projected = zip(
            wordProjected,
            characterCapacities
        ).map { source, capacity in
            AgentChatWholeTurn(
                slot: source.slot,
                role: source.role,
                text: tailCharacterWindow(
                    source.text,
                    maximumCharacters: capacity
                )
            )
        }
        guard projected.allSatisfy({
            !$0.text.isEmpty
        }) else {
            return nil
        }
        return projected
    }

    /// Capacity is split deterministically across message boundaries. The
    /// first (user) turn receives two fifths, matching the existing recent-pair
    /// balance, and unused capacity flows to the other turn. Every represented
    /// turn retains at least one word/character.
    private func projectedCapacities(
        available: [Int],
        totalCapacity: Int
    ) -> [Int] {
        guard !available.isEmpty,
              available.allSatisfy({ $0 > 0 }),
              totalCapacity >= available.count else {
            return []
        }
        guard available.count > 1 else {
            return [
                min(available[0], totalCapacity),
            ]
        }

        let firstTarget = max(
            1,
            totalCapacity * 2 / 5
        )
        var capacities = [
            min(available[0], firstTarget),
            min(
                available[1],
                max(1, totalCapacity - firstTarget)
            ),
        ]
        var remaining =
            totalCapacity -
            capacities.reduce(0, +)
        if remaining > 0 {
            let secondAddition = min(
                available[1] - capacities[1],
                remaining
            )
            capacities[1] += secondAddition
            remaining -= secondAddition
        }
        if remaining > 0 {
            let firstAddition = min(
                available[0] - capacities[0],
                remaining
            )
            capacities[0] += firstAddition
        }
        return capacities
    }

    private func tailLineWindow(
        _ text: String,
        maximumLines: Int
    ) -> String {
        guard maximumLines > 0 else { return "" }
        let lines = text.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        guard lines.count > maximumLines else {
            return text
        }
        return lines.suffix(maximumLines)
            .map(String.init)
            .joined(separator: "\n")
    }

    private func tailWordWindow(
        _ text: String,
        maximumWords: Int
    ) -> String {
        guard maximumWords > 0 else { return "" }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count > maximumWords else { return text }
        let firstRetainedWord =
            words[words.count - maximumWords]
        let wordStart = firstRetainedWord.startIndex
        let lineStart = text[..<wordStart]
            .lastIndex(of: "\n")
            .map { text.index(after: $0) }
        return String(text[(lineStart ?? wordStart)...])
    }

    private func tailCharacterWindow(
        _ text: String,
        maximumCharacters: Int
    ) -> String {
        guard maximumCharacters > 0 else {
            return ""
        }
        guard text.count > maximumCharacters else {
            return text
        }
        let start = text.index(
            text.endIndex,
            offsetBy: -maximumCharacters
        )
        let suffix = text[start...]
        if let boundary = suffix.firstIndex(
            where: \.isWhitespace
        ) {
            var contentStart = boundary
            while contentStart < suffix.endIndex,
                  suffix[contentStart].isWhitespace {
                contentStart = suffix.index(
                    after: contentStart
                )
            }
            if contentStart < suffix.endIndex {
                let boundaryWhitespace =
                    suffix[boundary..<contentStart]
                if let newline =
                    boundaryWhitespace.lastIndex(of: "\n") {
                    return String(
                        suffix[
                            suffix.index(after: newline)...
                        ]
                    )
                }
                return String(
                    suffix[contentStart...]
                )
            }
        }
        return String(suffix)
    }

    private func projectedTurnsFit(
        _ turns: [AgentChatWholeTurn],
        contextWordBudget: Int
    ) -> Bool {
        let projectionUnitCount = turns.reduce(0) {
            $0 + $1.projectionUnitCount
        }
        guard !turns.isEmpty,
              projectionUnitCount <=
                maxPromptContextLines else {
            return false
        }
        let contentWordCount = turns.reduce(0) {
            $0 + $1.wordCount
        }
        guard contentWordCount > 0,
              contentWordCount <= contextWordBudget,
              turns.allSatisfy({
                  $0.wordCount <= wordLimit(for: $0.slot)
              }) else {
            return false
        }
        let contextTurns = turns.map {
            ChatProductContextTurn(
                role: $0.role,
                text: $0.text
            )
        }
        let measurement =
            promptSerializationMeasurer.serializationMeasurement(
                contextTurns: contextTurns,
                ongoingRoleBoundary: nil,
                userContext: ""
            )
        return measurement.serializedContextCharacterCount <=
            maxPromptContextCharacters
    }

    private func wordLimit(
        for slot: AgentChatContextSlot
    ) -> Int {
        switch slot {
        case .earlierUser:
            return maxEarlierUserWords
        case .earlierAgent:
            return maxEarlierAgentWords
        case .previousUser:
            return maxLastUserWords
        case .lastAgent:
            return maxLastAgentWords
        }
    }

    private func processedMessage(
        _ text: String?,
        slot: AgentChatContextSlot,
        surfaceUnits:
            [AgentChatSurfaceMessageUnit] = []
    ) -> AgentChatMessageProcessing {
        let rawText = text ?? ""
        let normalized =
            AgentChatMechanicalText.bounded(rawText)
        return AgentChatMessageProcessing(
            slot: slot,
            sourceWasPresent: text != nil,
            rawLength: rawText.count,
            rawWordCount:
                ChatTextCleanup.words(in: rawText).count,
            normalizedText: normalized,
            normalizedWordCount:
                ChatTextCleanup.words(in: normalized).count,
            surfaceUnits: surfaceUnits
        )
    }

    private func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }
}

private enum AgentChatContextSlot:
    Int,
    Hashable
{
    case earlierUser
    case earlierAgent
    case previousUser
    case lastAgent

    var role: ChatProductParticipantRole {
        switch self {
        case .earlierUser, .previousUser:
            return .user
        case .earlierAgent, .lastAgent:
            return .assistant
        }
    }

    var diagnosticName: String {
        switch self {
        case .earlierUser:
            return "EarlierUser"
        case .earlierAgent:
            return "EarlierAgent"
        case .previousUser:
            return "PreviousUser"
        case .lastAgent:
            return "LastAgent"
        }
    }
}

private struct AgentChatWholeTurn {
    let slot: AgentChatContextSlot
    let role: ChatProductParticipantRole
    let text: String
    let surfaceUnits: [AgentChatSurfaceMessageUnit]
    let projectionUnitCount: Int

    init(
        slot: AgentChatContextSlot,
        role: ChatProductParticipantRole,
        text: String,
        surfaceUnits: [AgentChatSurfaceMessageUnit] = [],
        projectionUnitCount: Int? = nil
    ) {
        self.slot = slot
        self.role = role
        self.text = text
        self.surfaceUnits = surfaceUnits
        self.projectionUnitCount =
            max(
                1,
                projectionUnitCount ??
                    AgentChatMechanicalText.lineCount(
                        in: text
                    )
            )
    }

    var wordCount: Int {
        ChatTextCleanup.words(in: text).count
    }
}

private struct AgentChatCompleteSourceUnit {
    let text: String
    let isHeading: Bool
    let separatorBefore: String
}

private struct AgentChatMaterializedExchange {
    let userMessage: String
    let assistantMessage: String
    let assistantMessageUnits:
        [AgentChatSurfaceMessageUnit]
}

private struct AgentChatMessageProcessing {
    let slot: AgentChatContextSlot
    let sourceWasPresent: Bool
    let rawLength: Int
    let rawWordCount: Int
    let normalizedText: String
    let normalizedWordCount: Int
    let surfaceUnits: [AgentChatSurfaceMessageUnit]
}

private struct AgentChatContextWindowResult {
    let contextTurns: [ChatProductContextTurn]
    let selectedTurns: [AgentChatWholeTurn]
    let contextWordBudget: Int
    let messageProcessing: [AgentChatMessageProcessing]
}

private extension AgentChatSurfaceMessageUnit {
    func isByteIdentical(
        to other: AgentChatSurfaceMessageUnit
    ) -> Bool {
        kind == other.kind &&
        ProductTextBytes.equals(text, other.text)
    }
}

private extension AgentChatSurfaceExchange {
    func isByteIdentical(
        to other: AgentChatSurfaceExchange
    ) -> Bool {
        guard ProductTextBytes.equals(
            userMessage,
            other.userMessage
        ),
        assistantMessageFragments.count ==
            other.assistantMessageFragments.count,
        assistantMessageUnits.count ==
            other.assistantMessageUnits.count else {
            return false
        }
        return zip(
            assistantMessageFragments,
            other.assistantMessageFragments
        ).allSatisfy { lhs, rhs in
            ProductTextBytes.equals(lhs, rhs)
        } &&
        zip(
            assistantMessageUnits,
            other.assistantMessageUnits
        ).allSatisfy { lhs, rhs in
            lhs.isByteIdentical(to: rhs)
        }
    }
}

private extension AgentChatSurfaceContextObservation {
    func isByteIdentical(
        to other: AgentChatSurfaceContextObservation
    ) -> Bool {
        guard readState == other.readState,
              completedExchanges.count ==
                  other.completedExchanges.count else {
            return false
        }
        return zip(
            completedExchanges,
            other.completedExchanges
        ).allSatisfy { lhs, rhs in
            lhs.isByteIdentical(to: rhs)
        }
    }
}

private struct AgentChatContextFrameInput: Equatable {
    let surfaceID: String
    let observation:
        AgentChatSurfaceContextObservation

    var contextReadState: SurfaceContextReadState {
        observation.readState
    }

    init<Surface: AgentChatSurfaceProduct>(
        surface: Surface
    ) {
        self.surfaceID = surface.agentChatSurfaceID
        self.observation =
            surface.agentChatContextObservation
    }

    func isByteIdentical(
        to other: AgentChatContextFrameInput
    ) -> Bool {
        ProductTextBytes.equals(
            surfaceID,
            other.surfaceID
        ) &&
        observation.isByteIdentical(
            to: other.observation
        )
    }

    static func == (
        lhs: AgentChatContextFrameInput,
        rhs: AgentChatContextFrameInput
    ) -> Bool {
        lhs.isByteIdentical(to: rhs)
    }
}

private struct AgentChatContextFrameSource: Equatable {
    let surfaceID: String
    let contextTurns: [ChatProductContextTurn]

    init(
        surfaceID: String,
        window: AgentChatContextWindowResult
    ) {
        self.surfaceID = surfaceID
        self.contextTurns = window.contextTurns
    }

    func isByteIdentical(
        to other: AgentChatContextFrameSource
    ) -> Bool {
        guard ProductTextBytes.equals(
            surfaceID,
            other.surfaceID
        ),
        contextTurns.count == other.contextTurns.count else {
            return false
        }
        return zip(
            contextTurns,
            other.contextTurns
        ).allSatisfy { lhs, rhs in
            lhs.role == rhs.role &&
            ProductTextBytes.equals(
                lhs.text,
                rhs.text
            )
        }
    }

    static func == (
        lhs: AgentChatContextFrameSource,
        rhs: AgentChatContextFrameSource
    ) -> Bool {
        lhs.isByteIdentical(to: rhs)
    }

    var stableID: String {
        let components =
            [surfaceID] +
            contextTurns.flatMap {
                [
                    $0.role?.promptLabel ?? "",
                    $0.text,
                ]
            }
        let source = components.joined(
            separator: "\u{1f}"
        )
        return "agent-chat:\(Self.stableHash(source))"
    }

    private static func stableHash(
        _ value: String
    ) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}

private struct AgentChatContextFrame {
    let input: AgentChatContextFrameInput
    let source: AgentChatContextFrameSource
    let id: String
    let window: AgentChatContextWindowResult
}

private final class AgentChatContextFrameCache<
    Surface: AgentChatSurfaceProduct
> {
    private var cachedFrame: AgentChatContextFrame?
    /// One-shot handoff from contract construction to its adjacent
    /// diagnostics so both records describe the same unproven read.
    private var lastReturnedFrame: AgentChatContextFrame?
    private var lastReturnedFrameReused: Bool?
    private let frameIdentityNamespace =
        UUID().uuidString.lowercased()
    private var nextFrameIdentitySequence: UInt64 = 0

    func frame(
        for surface: Surface,
        policy: AgentChatContextPolicy
    ) -> (
        frame: AgentChatContextFrame,
        reused: Bool
    ) {
        let input = AgentChatContextFrameInput(
            surface: surface
        )
        let result = resolveFrame(
            for: input,
            policy: policy
        )
        lastReturnedFrame = result.frame
        lastReturnedFrameReused = result.reused
        return result
    }

    func diagnosticFrame(
        for surface: Surface,
        policy: AgentChatContextPolicy
    ) -> (
        frame: AgentChatContextFrame,
        reused: Bool,
        observedReadState: SurfaceContextReadState
    ) {
        let input = AgentChatContextFrameInput(
            surface: surface
        )
        if let lastReturnedFrame,
           lastReturnedFrame.input.isByteIdentical(
               to: input
           ) {
            let reused = lastReturnedFrameReused ?? false
            self.lastReturnedFrame = nil
            lastReturnedFrameReused = nil
            return (
                lastReturnedFrame,
                reused,
                input.contextReadState
            )
        }
        let result = resolveFrame(
            for: input,
            policy: policy
        )
        lastReturnedFrame = nil
        lastReturnedFrameReused = nil
        return (
            result.frame,
            result.reused,
            input.contextReadState
        )
    }

    private func resolveFrame(
        for input: AgentChatContextFrameInput,
        policy: AgentChatContextPolicy
    ) -> (
        frame: AgentChatContextFrame,
        reused: Bool
    ) {
        // Unresolved observations may reuse old facts only when the host proves
        // that the conversation boundary is unchanged.
        guard input.contextReadState.establishesContextContents else {
            if let cachedFrame,
               ProductTextBytes.equals(
                   cachedFrame.input.surfaceID,
                   input.surfaceID
               ),
               let continuityProof =
                   input.contextReadState.continuityProof,
               cachedFrame.input.contextReadState.continuityProof ==
                   continuityProof {
                return (cachedFrame, true)
            }
            cachedFrame = nil
            return (
                makeFrame(
                    input: input,
                    policy: policy,
                    previousFrame: nil,
                    cacheResult: false
                ),
                false
            )
        }

        if let cachedFrame,
           cachedFrame.input.isByteIdentical(to: input) {
            return (cachedFrame, true)
        }

        let previousFrame = cachedFrame
        let frame = makeFrame(
            input: input,
            policy: policy,
            previousFrame: previousFrame,
            cacheResult: true
        )
        return (
            frame,
            previousFrame?.id == frame.id
        )
    }

    private func makeFrame(
        input: AgentChatContextFrameInput,
        policy: AgentChatContextPolicy,
        previousFrame: AgentChatContextFrame?,
        cacheResult: Bool
    ) -> AgentChatContextFrame {
        let window = policy.stableContextWindow(
            completedExchanges:
                input.observation.completedExchanges
        )
        let source = AgentChatContextFrameSource(
            surfaceID: input.surfaceID,
            window: window
        )
        let preservesFrameIdentity =
            previousFrame?.source.isByteIdentical(
                to: source
            ) == true &&
            previousFrame?.input.contextReadState.continuityProof ==
                input.contextReadState.continuityProof
        let frame = AgentChatContextFrame(
            input: input,
            source: source,
            id: preservesFrameIdentity
                ? previousFrame?.id ?? source.stableID
                : freshFrameID(for: source),
            window: window
        )
        if cacheResult {
            cachedFrame = frame
        }
        return frame
    }

    private func freshFrameID(
        for source: AgentChatContextFrameSource
    ) -> String {
        nextFrameIdentitySequence &+= 1
        if nextFrameIdentitySequence == 0 {
            nextFrameIdentitySequence = 1
        }
        return [
            source.stableID,
            frameIdentityNamespace,
            String(nextFrameIdentitySequence),
        ]
        .joined(separator: ":")
    }
}

struct AgentChatProductAdapter<
    Surface: AgentChatSurfaceProduct
> {
    let policy: AgentChatContextPolicy
    private let contextFrameCache:
        AgentChatContextFrameCache<Surface>

    var contextDiagnostics:
        AgentChatContextPolicyDiagnostics {
        policy.diagnostics
    }

    init(policy: AgentChatContextPolicy) {
        self.policy = policy
        self.contextFrameCache =
            AgentChatContextFrameCache()
    }

    func chatContract(
        from surface: Surface
    ) -> ChatProductWritingContract {
        let contextFrame = contextFrameCache.frame(
            for: surface,
            policy: policy
        ).frame
        let writingContext = writingContext(
            for: surface,
            contextFrame: contextFrame
        )
        return ChatProductWritingContract(
            surfaceID: surface.agentChatSurfaceID,
            revisionId: surface.agentChatRevisionId,
            contextTurns: writingContext.contextTurns,
            contextFrameID:
                writingContext.contextFrameID,
            promptTailWindowPolicy:
                writingContext.promptTailWindowPolicy,
            promptContextCharacterLimit:
                writingContext.promptContextCharacterLimit,
            promptContextLineLimit:
                writingContext.promptContextLineLimit,
            capacityFallbackPolicy:
                .nonemptyUserContextOnly,
            ongoingRoleBoundary:
                policy.ongoingRoleBoundary,
            userContext: writingContext.userContext,
            // The live host draft remains exact. Context framing and the
            // bounded model-prefix projection never rewrite this value.
            userDraft: surface.agentChatDraft
        )
    }

    /// Resolves the product context cache before runtime contract formation.
    /// Failed reads may proceed only when their continuity proof reuses a
    /// previously established frame; resolving an unproven failure clears the
    /// cached frame even when development diagnostics are disabled.
    func contextResolutionAllowsAutocompleteContract(
        from surface: Surface
    ) -> Bool {
        let contextFrameResult = contextFrameCache.frame(
            for: surface,
            policy: policy
        )
        let observedReadState =
            surface.agentChatContextObservation.readState
        guard case .unavailable = observedReadState else {
            return true
        }
        return contextFrameResult.reused
    }

    func contextRuntimeDiagnosticFields(
        from surface: Surface,
        keyPrefix: String
    ) -> [String: String] {
        let contextFrameResult =
            contextFrameCache.diagnosticFrame(
                for: surface,
                policy: policy
            )
        var fields = policy.runtimeDiagnosticFields(
            window: contextFrameResult.frame.window,
            liveDraft: surface.agentChatDraft,
            contextApplied:
                !contextFrameResult.frame
                    .window.contextTurns.isEmpty,
            contextFrameID:
                contextFrameResult.frame.id,
            contextFrameReused:
                contextFrameResult.reused,
            keyPrefix: keyPrefix
        )
        let readState =
            contextFrameResult.observedReadState
        fields["\(keyPrefix)ContextReadState"] =
            readState.agentChatDiagnosticName
        fields[
            "\(keyPrefix)ContextContinuityProofAvailable"
        ] = readState.continuityProof == nil
            ? "false"
            : "true"
        if let unavailableReason =
            readState.agentChatUnavailableReasonName {
            fields[
                "\(keyPrefix)ContextUnavailableReason"
            ] = unavailableReason
        }
        if let omission = readState.agentChatOmissionName {
            fields[
                "\(keyPrefix)ContextOmission"
            ] = omission
        }
        return fields
    }

    private func writingContext(
        for surface: Surface,
        contextFrame: AgentChatContextFrame
    ) -> ChatContextWindow {
        let ongoingRoleWordCount: Int
        if !contextFrame.window.contextTurns.isEmpty,
           let ongoingRoleBoundary =
               policy.ongoingRoleBoundary {
            ongoingRoleWordCount =
                ChatTextCleanup.words(
                    in: ongoingRoleBoundary.promptLabel
                ).count
        } else {
            ongoingRoleWordCount = 0
        }
        return ChatContextWindow.build(
            contextTurns:
                contextFrame.window.contextTurns,
            contextFrameID: contextFrame.id,
            promptTailWindowPolicy:
                ProductPromptTailWindowPolicy(
                    maximumPromptWordCount:
                        policy.promptWordCeiling,
                    headroomWordCount:
                        policy
                            .promptTailWindowHeadroomWordCount
                ),
            reservedPromptWordCount:
                ongoingRoleWordCount,
            userDraft: surface.agentChatDraft,
            promptContextCharacterLimit:
                policy.maxPromptContextCharacters,
            promptContextLineLimit:
                policy.maxPromptContextLines
        )
    }
}

private extension SurfaceContextReadState {
    var agentChatDiagnosticName: String {
        switch self {
        case .notRead:
            return "notRead"
        case .provenEmpty:
            return "provenEmpty"
        case .proven:
            return "proven"
        case .partial:
            return "partial"
        case .unavailable:
            return "unavailable"
        }
    }

    var agentChatUnavailableReasonName: String? {
        guard case .unavailable(let unavailability) = self else {
            return nil
        }
        switch unavailability.reason {
        case .sourceMissing:
            return "sourceMissing"
        case .readFailed:
            return "readFailed"
        case .unsupportedStructure:
            return "unsupportedStructure"
        }
    }

    var agentChatOmissionName: String? {
        guard case .partial(_, let omission) = self else {
            return nil
        }
        switch omission {
        case .leadingFactsOutsideReadCapacity:
            return "leadingFactsOutsideReadCapacity"
        case .factsOmittedFromOtherwiseProvenContext:
            return "factsOmittedFromOtherwiseProvenContext"
        }
    }
}
