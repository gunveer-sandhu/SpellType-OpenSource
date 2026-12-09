import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public enum MessagesChatContextPolicy {
    private static let promptWordCeiling = 190
    private static let contextShrinkStepWords = 15
    private static let richContextWords = 64
    private static let maxWordsPerBlock = 26
    private static let replyContextWords = 48
    private static let richContextCharacters = 640
    private static let replyContextCharacters = 480
    static let ongoingRoleBoundary =
        ChatProductParticipantRole.custom("Me")

    public static func configuration(
        for kind: MessagesComposeProductKind
    ) -> ChatContextConfiguration {
        switch kind {
        case .conversation:
            return ChatContextConfiguration(
                promptWordCeiling: promptWordCeiling,
                contextShrinkStepWords: contextShrinkStepWords,
                includesContext: true,
                includeContextWhenDraftEmpty: true,
                maxContextWords: richContextWords,
                maxWordsPerBlock: maxWordsPerBlock,
                maxPromptContextCharacters: richContextCharacters,
                maxPromptContextLines: 5
            )
        case .reply:
            return ChatContextConfiguration(
                promptWordCeiling: promptWordCeiling,
                contextShrinkStepWords: contextShrinkStepWords,
                includesContext: true,
                includeContextWhenDraftEmpty: true,
                maxContextWords: replyContextWords,
                maxWordsPerBlock: replyContextWords,
                maxPromptContextCharacters: replyContextCharacters,
                maxPromptContextLines: 1
            )
        case .unknown:
            return ChatContextConfiguration(
                promptWordCeiling: promptWordCeiling,
                contextShrinkStepWords: contextShrinkStepWords,
                includesContext: false,
                maxContextWords: 0,
                maxWordsPerBlock: 0,
                maxPromptContextCharacters: 0,
                maxPromptContextLines: 0
            )
        }
    }

    public static func selectedContextBlocks(
        from blocks: [ChatContextBlock],
        transcriptProvenance:
            MessagesTranscriptProductProvenance,
        for kind: MessagesComposeProductKind,
        userDraft: String
    ) -> [ChatContextBlock] {
        guard shouldIncludeContext(for: kind, userDraft: userDraft) else {
            return []
        }
        if kind == .reply {
            guard transcriptProvenance == .reply else {
                return []
            }
            return ChatContextBlockSelection.nearestNonemptyBlocks(
                from: blocks,
                count: 1
            )
        }
        guard kind == .conversation,
              transcriptProvenance == .conversation else {
            return []
        }

        return ChatContextBlockSelection.nearestNonemptyBlocks(
            from: blocks,
            count: configuration(for: kind).maxPromptContextLines
        )
    }

    public static func shouldIncludeContext(
        for kind: MessagesComposeProductKind,
        userDraft: String
    ) -> Bool {
        let configuration = configuration(for: kind)
        guard configuration.includesContext else {
            return false
        }
        if userDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return configuration.includeContextWhenDraftEmpty
        }
        return true
    }
}
