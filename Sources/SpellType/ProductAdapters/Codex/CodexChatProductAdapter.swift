import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public enum CodexAutocompleteContractAvailability: Equatable, Sendable {
    case available
    case transcriptUnavailable(SurfaceContextUnavailableReason)

    public var diagnosticReason: String? {
        guard case .transcriptUnavailable(let reason) = self else {
            return nil
        }
        switch reason {
        case .sourceMissing:
            return "sourceMissing"
        case .readFailed:
            return "readFailed"
        case .unsupportedStructure:
            return "unsupportedStructure"
        }
    }
}

public struct CodexChatProductAdapter {
    private static let productionPromptTailWindowHeadroomWordCount = 24

    private let agentChatAdapter: AgentChatProductAdapter<CodexSurfaceProductContract>
    private let annotationContextCache:
        CodexAnnotationContextCache
    private let promptSerializationMeasurer:
        any ChatPromptSerializationMeasuring
    private let promptTailWindowHeadroomWordCount: Int

    public init(
        promptSerializationMeasurer: any ChatPromptSerializationMeasuring
    ) {
        self.init(
            agentChatAdapter: AgentChatProductAdapter(
                policy: AgentChatContextPolicy(
                    promptTailWindowHeadroomWordCount:
                        Self.productionPromptTailWindowHeadroomWordCount,
                    contextWordBudget: 56,
                    maxPromptContextCharacters: 336,
                    maxPromptContextLines: 5,
                    ongoingRoleBoundary: .user,
                    projectionStrategy:
                        .edgePreservingCompleteUnits,
                    contextPolicy: "codexSemanticContextV10",
                    promptSerializationMeasurer:
                        promptSerializationMeasurer
                )
            ),
            annotationContextCache:
                CodexAnnotationContextCache(),
            promptSerializationMeasurer: promptSerializationMeasurer,
            promptTailWindowHeadroomWordCount:
                Self.productionPromptTailWindowHeadroomWordCount
        )
    }

    /// Standalone quality evaluation can ablate Codex's product-owned context
    /// and tail-window capacity while retaining the production projection and
    /// serialization path. This SPI is not available to app runtime wiring.
    @_spi(QualityEvaluation)
    public init(
        promptSerializationMeasurer:
            any ChatPromptSerializationMeasuring,
        evaluationContextWordBudget: Int,
        evaluationMaximumContextCharacters: Int,
        evaluationMaximumContextLines: Int,
        evaluationPromptTailWindowHeadroomWordCount: Int? = nil
    ) {
        let promptTailWindowHeadroomWordCount =
            evaluationPromptTailWindowHeadroomWordCount ??
            Self.productionPromptTailWindowHeadroomWordCount
        self.init(
            agentChatAdapter: AgentChatProductAdapter(
                policy: AgentChatContextPolicy(
                    promptTailWindowHeadroomWordCount:
                        promptTailWindowHeadroomWordCount,
                    contextWordBudget: evaluationContextWordBudget,
                    maxPromptContextCharacters:
                        evaluationMaximumContextCharacters,
                    maxPromptContextLines:
                        evaluationMaximumContextLines,
                    ongoingRoleBoundary: .user,
                    projectionStrategy:
                        .edgePreservingCompleteUnits,
                    contextPolicy: "codexQualityEvaluation",
                    promptSerializationMeasurer:
                        promptSerializationMeasurer
                )
            ),
            annotationContextCache: CodexAnnotationContextCache(),
            promptSerializationMeasurer: promptSerializationMeasurer,
            promptTailWindowHeadroomWordCount:
                promptTailWindowHeadroomWordCount
        )
    }

    public func chatContract(
        from surface: CodexSurfaceProductContract
    ) -> ChatProductWritingContract {
        switch surface.compose.writingTarget {
        case .taskComposer:
            return agentChatAdapter.chatContract(from: surface)
        case .responseAnnotationComment(let context):
            return annotationCommentContract(
                from: surface,
                context: context
            )
        }
    }

    /// An explicit failed transcript read may proceed only when continuity
    /// reuses a previously proven frame. Otherwise it cannot authorize a
    /// draft-only contract for an existing task. Skipped, proven-empty,
    /// proven, and partial reads remain valid.
    public func autocompleteContractAvailability(
        from surface: CodexSurfaceProductContract
    ) -> CodexAutocompleteContractAvailability {
        switch surface.compose.writingTarget {
        case .taskComposer:
            guard case .unavailable(let unavailability) =
                surface.transcriptEvidence else {
                return .available
            }
            if agentChatAdapter
                .contextResolutionAllowsAutocompleteContract(
                    from: surface
                ) {
                return .available
            }
            return .transcriptUnavailable(
                unavailability.reason
            )
        case .responseAnnotationComment:
            return .available
        }
    }

    public var contextDiagnostics: AgentChatContextPolicyDiagnostics {
        agentChatAdapter.contextDiagnostics
    }

    public func contextRuntimeDiagnosticFields(
        from surface: CodexSurfaceProductContract
    ) -> [String: String] {
        switch surface.compose.writingTarget {
        case .taskComposer:
            var fields = agentChatAdapter.contextRuntimeDiagnosticFields(
                from: surface,
                keyPrefix: "codex"
            )
            fields["codex.writingTarget"] = "taskComposer"
            return fields
        case .responseAnnotationComment(let context):
            let writing = annotationCommentContract(
                from: surface,
                context: context
            )
            let serializationMeasurement =
                promptSerializationMeasurer.serializationMeasurement(
                    contextTurns: writing.contextTurns,
                    ongoingUserSpeakerLabel:
                        writing.ongoingUserSpeakerLabel,
                    userContext: writing.userContext
                )
            return [
                "codex.writingTarget": "responseAnnotationComment",
                "codexAnnotationContextFrameID":
                    writing.contextFrameID ?? "nil",
                "codexAnnotationContextTurnCount":
                    String(writing.contextTurns.count),
                "codexAnnotationContextRenderedCharacters":
                    String(
                        serializationMeasurement
                            .serializedContextCharacterCount
                    ),
                "codexAnnotationContextDraftWords":
                    String(
                        ChatTextCleanup.words(
                            in: surface.compose.draft
                        ).count
                    ),
                "codexAnnotationContextPromptCharacterLimit":
                    String(writing.promptContextCharacterLimit ?? 0),
                "codexAnnotationContextPromptWordCeiling":
                    String(
                        writing.promptTailWindowPolicy?
                            .maximumPromptWordCount ?? 0
                    ),
                "codexAnnotationContextPromptTailWindowHeadroomWords":
                    String(
                        writing.promptTailWindowPolicy?
                            .headroomWordCount ?? 0
                    ),
            ]
        }
    }

    private func annotationCommentContract(
        from surface: CodexSurfaceProductContract,
        context: CodexResponseAnnotationCommentContext
    ) -> ChatProductWritingContract {
        let projection = annotationContextCache.projection(
            for: CodexAnnotationContextCacheKey(
                surfaceID: surface.surfaceID,
                annotationIdentity:
                    context.annotationIdentity,
                sourceSelectionIdentity:
                    context.sourceSelectionIdentity
            )
        ) {
            makeAnnotationContextProjection(
                context: context
            )
        }
        let writingContext = ChatContextWindow.build(
            contextTurns: projection.contextTurns,
            contextFrameID: projection.contextFrameID,
            promptTailWindowPolicy:
                projection.promptTailWindowPolicy,
            reservedPromptWordCount:
                ChatTextCleanup.words(in: "User comment").count,
            userDraft: surface.compose.draft,
            promptContextCharacterLimit:
                projection.contextCharacterLimit,
            promptContextLineLimit: nil
        )
        return ChatProductWritingContract(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            contextTurns: writingContext.contextTurns,
            contextFrameID:
                writingContext.contextFrameID,
            promptTailWindowPolicy:
                writingContext.promptTailWindowPolicy,
            promptContextCharacterLimit:
                writingContext.promptContextCharacterLimit,
            promptContextLineLimit: nil,
            capacityFallbackPolicy:
                .nonemptyUserContextOnly,
            ongoingUserSpeakerLabel: "User comment",
            userContext: writingContext.userContext,
            userDraft: surface.compose.draft
        )
    }

    private func makeAnnotationContextProjection(
        context: CodexResponseAnnotationCommentContext
    ) -> CodexAnnotationContextProjection {
        // Keep the exact host-selected range when it fits. Leading/trailing
        // newlines and indentation can carry code meaning; only the
        // deterministic size window below may alter an oversized selection.
        let rawSelectedText = Self.normalizedAnnotationText(
            context.selectedExcerpt
        )
        let rawUserMessage = Self.normalizedAnnotationText(
            context.originatingUserTurn.codexPromptContextText ?? ""
        )
        let contextCharacterLimit = 640
        let annotationTurnShape = [
            ChatProductContextTurn(
                speakerLabel: "User",
                text: ""
            ),
            ChatProductContextTurn(
                speakerLabel: "Assistant",
                text: ""
            ),
            ChatProductContextTurn(
                speakerLabel: "Selected text",
                text: ""
            ),
        ]
        let framingMeasurement =
            promptSerializationMeasurer.serializationMeasurement(
                contextTurns: annotationTurnShape,
                ongoingUserSpeakerLabel: "User comment",
                userContext: ""
            )
        let availableContentCharacterCount = max(
            0,
            contextCharacterLimit -
                framingMeasurement.serializedContextCharacterCount
        )
        let promptTailWindowPolicy =
            ProductPromptTailWindowPolicy(
                maximumPromptWordCount: 190,
                headroomWordCount:
                    promptTailWindowHeadroomWordCount
            )
        let minimumLiveCommentWordCapacity = 32
        let selectedTextWordLimit = 80
        let userMessageWordLimit = 24
        let assistantContextWordLimit = max(
            0,
            promptTailWindowPolicy.maximumPromptWordCount -
                minimumLiveCommentWordCapacity -
                framingMeasurement.serializedPromptWordCount -
                selectedTextWordLimit -
                userMessageWordLimit
        )
        let selectedText = Self.boundedSemanticWindow(
            rawSelectedText,
            maximumCharacterCount:
                min(360, availableContentCharacterCount),
            maximumWordCount: selectedTextWordLimit
        )
        let userMessage = Self.boundedSemanticWindow(
            rawUserMessage,
            maximumCharacterCount: min(
                120,
                max(
                    0,
                    availableContentCharacterCount - selectedText.count
                )
            ),
            maximumWordCount: userMessageWordLimit
        )
        let assistantCharacterBudget = max(
            0,
            availableContentCharacterCount -
                selectedText.count -
                userMessage.count
        )
        let assistantContext = Self.edgePreservingWordWindow(
            Self.normalizedAnnotationText(
                Self.assistantContext(
                    around: context.selectedExcerptUTF16Range,
                    selectedExcerpt: context.selectedExcerpt,
                    in: context.originatingAssistantMessage,
                    maximumCharacterCount: assistantCharacterBudget
                )
            ),
            maximumWordCount: assistantContextWordLimit
        )
        let contextTurns = [
            ChatProductContextTurn(
                speakerLabel: "User",
                text: userMessage
            ),
            ChatProductContextTurn(
                speakerLabel: "Assistant",
                text: assistantContext
            ),
            ChatProductContextTurn(
                speakerLabel: "Selected text",
                text: selectedText
            ),
        ]
        let contextFrameID = Self.stableContextFrameID(
            annotationIdentity: context.annotationIdentity,
            sourceSelectionIdentity: context.sourceSelectionIdentity
        )

        return CodexAnnotationContextProjection(
            contextTurns: contextTurns,
            contextFrameID: contextFrameID,
            promptTailWindowPolicy:
                promptTailWindowPolicy,
            contextCharacterLimit:
                contextCharacterLimit
        )
    }

    private static func boundedSemanticWindow(
        _ text: String,
        maximumCharacterCount: Int,
        maximumWordCount: Int
    ) -> String {
        edgePreservingWordWindow(
            edgePreservingWindow(
                text,
                maximumCharacterCount: maximumCharacterCount
            ),
            maximumWordCount: maximumWordCount
        )
    }

    private static func normalizedAnnotationText(
        _ text: String
    ) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func edgePreservingWordWindow(
        _ text: String,
        maximumWordCount: Int
    ) -> String {
        guard maximumWordCount > 0 else { return "" }
        var wordRanges: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex,
                  text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }
            let lowerBound = index
            while index < text.endIndex,
                  !text[index].isWhitespace {
                index = text.index(after: index)
            }
            wordRanges.append(lowerBound..<index)
        }
        guard wordRanges.count > maximumWordCount else {
            return text
        }
        guard maximumWordCount > 1 else {
            return String(text[wordRanges[0]])
        }
        let retainedSourceWordCount = maximumWordCount - 1
        let prefixWordCount = (retainedSourceWordCount + 1) / 2
        let suffixWordCount =
            retainedSourceWordCount - prefixWordCount
        let prefixEnd = wordRanges[prefixWordCount - 1].upperBound
        guard suffixWordCount > 0 else {
            return String(text[..<prefixEnd]) + " …"
        }
        let suffixStart =
            wordRanges[wordRanges.count - suffixWordCount].lowerBound
        return String(text[..<prefixEnd]) +
            "\n…\n" +
            String(text[suffixStart...])
    }

    private static func assistantContext(
        around selectedExcerptUTF16Range: Range<Int>,
        selectedExcerpt: String,
        in assistantMessage: String,
        maximumCharacterCount: Int
    ) -> String {
        guard maximumCharacterCount > 0 else { return "" }
        let message = assistantMessage
        guard !selectedExcerpt.isEmpty,
              let excerptRange = stringRange(
                  forUTF16Range: selectedExcerptUTF16Range,
                  in: message
              ),
              ProductTextBytes.equals(
                  String(message[excerptRange]),
                  selectedExcerpt
              ) else {
            return ""
        }
        let trimmedMessage = message.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard trimmedMessage.count > maximumCharacterCount else {
            return trimmedMessage
        }

        let excerptCount = message.distance(
            from: excerptRange.lowerBound,
            to: excerptRange.upperBound
        )
        guard excerptCount < maximumCharacterCount else {
            return edgePreservingWindow(
                selectedExcerpt,
                maximumCharacterCount: maximumCharacterCount
            )
        }
        let surroundingBudget = max(
            0,
            maximumCharacterCount - excerptCount
        )
        let leadingBudget = surroundingBudget / 2
        let trailingBudget = surroundingBudget - leadingBudget
        let lowerBound = message.index(
            excerptRange.lowerBound,
            offsetBy: -min(
                leadingBudget,
                message.distance(
                    from: message.startIndex,
                    to: excerptRange.lowerBound
                )
            )
        )
        let upperBound = message.index(
            excerptRange.upperBound,
            offsetBy: min(
                trailingBudget,
                message.distance(
                    from: excerptRange.upperBound,
                    to: message.endIndex
                )
            )
        )
        var window = String(message[lowerBound..<upperBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if lowerBound != message.startIndex {
            window = "…\(window)"
        }
        if upperBound != message.endIndex {
            window.append("…")
        }
        return edgePreservingWindow(
            window,
            maximumCharacterCount: maximumCharacterCount
        )
    }

    private static func stringRange(
        forUTF16Range range: Range<Int>,
        in text: String
    ) -> Range<String.Index>? {
        guard range.lowerBound >= 0,
              range.lowerBound < range.upperBound,
              range.upperBound <= text.utf16.count else {
            return nil
        }
        let utf16 = text.utf16
        let lowerUTF16 = utf16.index(
            utf16.startIndex,
            offsetBy: range.lowerBound
        )
        let upperUTF16 = utf16.index(
            utf16.startIndex,
            offsetBy: range.upperBound
        )
        guard let lowerBound = String.Index(
                  lowerUTF16,
                  within: text
              ),
              let upperBound = String.Index(
                  upperUTF16,
                  within: text
              ) else {
            return nil
        }
        return lowerBound..<upperBound
    }

    private static func edgePreservingWindow(
        _ text: String,
        maximumCharacterCount: Int
    ) -> String {
        guard maximumCharacterCount > 0 else { return "" }
        guard text.count > maximumCharacterCount else { return text }
        guard maximumCharacterCount > 1 else {
            return String(text.prefix(maximumCharacterCount))
        }
        let retainedCharacterCount = maximumCharacterCount - 1
        let prefixCount = (retainedCharacterCount + 1) / 2
        let suffixCount = retainedCharacterCount - prefixCount
        return String(text.prefix(prefixCount)) +
            "…" +
            String(text.suffix(suffixCount))
    }

    private static func stableContextFrameID(
        annotationIdentity: String,
        sourceSelectionIdentity: String
    ) -> String {
        let value = [
            annotationIdentity,
            sourceSelectionIdentity,
        ].joined(separator: "\u{1f}")
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "codex-annotation:\(String(hash, radix: 16))"
    }
}

extension CodexSurfaceProductContract: AgentChatSurfaceProduct {
    public var agentChatSurfaceID: String { surfaceID }
    public var agentChatRevisionId: UInt64 { revisionId }
    public var agentChatDraft: String { compose.draft }
    public var agentChatContextObservation:
        AgentChatSurfaceContextObservation {
        var newestFirst:
            [AgentChatSurfaceExchange] = []
        for exchange in
            (transcriptEvidence.provenValue ?? []).reversed() {
            guard let assistantMessage =
                    exchange.agentMessage else {
                continue
            }
            newestFirst.append(
                AgentChatSurfaceExchange(
                    userMessage:
                        exchange.userTurn
                            .codexPromptContextText ?? "",
                    assistantMessageFragments: [
                        assistantMessage,
                    ],
                    assistantMessageUnits:
                        exchange.agentMessageUnits.map {
                            AgentChatSurfaceMessageUnit(
                                text: $0.text,
                                kind: $0.kind == .heading
                                    ? .heading
                                    : .content
                            )
                        }
                )
            )
            if newestFirst.count == 2 {
                break
            }
        }
        return AgentChatSurfaceContextObservation(
            readState: transcriptEvidence.readState,
            completedExchanges:
                Array(newestFirst.reversed())
        )
    }
}

private extension CodexUserTurn {
    var codexPromptContextText: String? {
        switch self {
        case .text(let text):
            return text
        case .responseAnnotations(let annotations):
            let count = annotations.count
            guard count > 0 else { return nil }
            let noun = count == 1
                ? "response annotation"
                : "response annotations"
            return "Feedback was provided in \(count) \(noun)."
        }
    }
}

private extension CodexChatProductAdapter {
    init(
        agentChatAdapter: AgentChatProductAdapter<CodexSurfaceProductContract>,
        annotationContextCache:
            CodexAnnotationContextCache,
        promptSerializationMeasurer:
            any ChatPromptSerializationMeasuring,
        promptTailWindowHeadroomWordCount: Int
    ) {
        self.agentChatAdapter = agentChatAdapter
        self.annotationContextCache =
            annotationContextCache
        self.promptSerializationMeasurer = promptSerializationMeasurer
        self.promptTailWindowHeadroomWordCount =
            ProductPromptTailWindowPolicy(
                maximumPromptWordCount: 190,
                headroomWordCount:
                    promptTailWindowHeadroomWordCount
            ).headroomWordCount
    }
}

private struct CodexAnnotationContextProjection {
    let contextTurns: [ChatProductContextTurn]
    let contextFrameID: String
    let promptTailWindowPolicy:
        ProductPromptTailWindowPolicy
    let contextCharacterLimit: Int
}

private struct CodexAnnotationContextCacheKey: Equatable {
    let surfaceID: String
    let annotationIdentity: String
    let sourceSelectionIdentity: String
}

private final class CodexAnnotationContextCache {
    private let lock = NSLock()
    private var entry: (
        key: CodexAnnotationContextCacheKey,
        projection: CodexAnnotationContextProjection
    )?

    func projection(
        for key: CodexAnnotationContextCacheKey,
        make: () -> CodexAnnotationContextProjection
    ) -> CodexAnnotationContextProjection {
        lock.lock()
        defer { lock.unlock() }
        if let entry, entry.key == key {
            return entry.projection
        }
        let projection = make()
        entry = (key, projection)
        return projection
    }
}
