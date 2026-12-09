import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public enum SlackChatContextPolicy {
    private static let promptWordCeiling = 190
    private static let contextShrinkStepWords = 15
    private static let richContextWords = 64
    private static let channelContextWords = 42
    private static let maxWordsPerBlock = 26
    private static let richContextCharacters = 640
    private static let channelContextCharacters = 420
    static let fallbackOngoingRoleBoundary =
        ChatProductParticipantRole.custom("Me")

    public static func configuration(
        for kind: SlackComposeProductKind
    ) -> ChatContextConfiguration {
        switch kind {
        case .channel:
            return ChatContextConfiguration(
                promptWordCeiling: promptWordCeiling,
                contextShrinkStepWords: contextShrinkStepWords,
                includesContext: true,
                includeContextWhenDraftEmpty: true,
                maxContextWords: channelContextWords,
                maxWordsPerBlock: maxWordsPerBlock,
                maxPromptContextCharacters: channelContextCharacters,
                maxPromptContextLines: 3
            )
        case .directMessage:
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
        case .groupDirectMessage:
            return ChatContextConfiguration(
                promptWordCeiling: promptWordCeiling,
                contextShrinkStepWords: contextShrinkStepWords,
                includesContext: true,
                includeContextWhenDraftEmpty: true,
                maxContextWords: richContextWords,
                maxWordsPerBlock: maxWordsPerBlock,
                maxPromptContextCharacters: richContextCharacters,
                maxPromptContextLines: 6
            )
        case .threadReply:
            return ChatContextConfiguration(
                promptWordCeiling: promptWordCeiling,
                contextShrinkStepWords: contextShrinkStepWords,
                includesContext: true,
                includeContextWhenDraftEmpty: true,
                maxContextWords: richContextWords,
                maxWordsPerBlock: maxWordsPerBlock,
                maxPromptContextCharacters: richContextCharacters,
                maxPromptContextLines: 8
            )
        case .messageEdit,
             .newMessageModal,
             .unknown:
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
        for kind: SlackComposeProductKind,
        userDraft: String
    ) -> [ChatContextBlock] {
        guard shouldIncludeContext(for: kind, userDraft: userDraft) else {
            return []
        }
        let count = selectedNearestBlockCount(for: kind)
        return ChatContextBlockSelection.nearestNonemptyBlocks(
            from: blocks,
            count: count
        )
    }

    public static func shouldIncludeContext(
        for kind: SlackComposeProductKind,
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

    private static func selectedNearestBlockCount(
        for kind: SlackComposeProductKind
    ) -> Int {
        configuration(for: kind).maxPromptContextLines
    }

}
