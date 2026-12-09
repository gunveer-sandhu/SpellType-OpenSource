import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public enum WhatsAppChatContextPolicy {
    private static let promptWordCeiling = 190
    private static let contextShrinkStepWords = 15
    private static let richContextWords = 64
    private static let maxWordsPerBlock = 26
    private static let maxContextCharacters = 640
    private static let maxContextTurns = 5
    static let ongoingRoleBoundary =
        ChatProductParticipantRole.custom("Me")

    public static func configuration(
        for kind: WhatsAppComposeProductKind
    ) -> ChatContextConfiguration {
        switch kind {
        case .directChat, .groupChat:
            return ChatContextConfiguration(
                promptWordCeiling: promptWordCeiling,
                contextShrinkStepWords: contextShrinkStepWords,
                includesContext: true,
                includeContextWhenDraftEmpty: true,
                maxContextWords: richContextWords,
                maxWordsPerBlock: maxWordsPerBlock,
                maxPromptContextCharacters: maxContextCharacters,
                maxPromptContextLines: maxContextTurns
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
        for kind: WhatsAppComposeProductKind,
        userDraft: String
    ) -> [ChatContextBlock] {
        guard shouldIncludeContext(for: kind, userDraft: userDraft) else {
            return []
        }

        return ChatContextBlockSelection.nearestNonemptyBlocks(
            from: blocks,
            count: configuration(for: kind).maxPromptContextLines
        )
    }

    public static func shouldIncludeContext(
        for kind: WhatsAppComposeProductKind,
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
