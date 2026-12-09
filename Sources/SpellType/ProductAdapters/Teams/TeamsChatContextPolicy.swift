import Foundation
import SpellTypeProductWritingContracts

public enum TeamsChatContextPolicy {
    private static let promptWordCeiling = 190
    private static let contextShrinkStepWords = 15
    private static let richContextWords = 64
    private static let maxWordsPerBlock = 26
    private static let quotedReplyContextWords = 48
    private static let richContextCharacters = 640
    private static let quotedReplyContextCharacters = 480
    static let ongoingRoleBoundary =
        ChatProductParticipantRole.custom("Me")

    public static func configuration(
        for kind: TeamsComposeProductKind
    ) -> ChatContextConfiguration {
        switch kind {
        case .directChat:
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
        case .groupChat:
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
        case .quotedReply(.channel),
             .quotedReply(.unknown),
             .channel,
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
        case .quotedReply:
            return ChatContextConfiguration(
                promptWordCeiling: promptWordCeiling,
                contextShrinkStepWords: contextShrinkStepWords,
                includesContext: true,
                includeContextWhenDraftEmpty: true,
                maxContextWords: quotedReplyContextWords,
                maxWordsPerBlock: quotedReplyContextWords,
                maxPromptContextCharacters:
                    quotedReplyContextCharacters,
                maxPromptContextLines: 1
            )
        }
    }

    public static func selectedContextBlocks(
        from blocks: [ChatContextBlock],
        quotedReplyContext: ChatContextBlock?,
        for kind: TeamsComposeProductKind,
        userDraft: String
    ) -> [ChatContextBlock] {
        guard shouldIncludeContext(for: kind, userDraft: userDraft) else {
            return []
        }
        if case .quotedReply = kind {
            return ChatContextBlockSelection
                .nonemptyBlock(quotedReplyContext)
                .map { [$0] } ?? []
        }
        let count = selectedNearestBlockCount(for: kind)
        return ChatContextBlockSelection.nearestNonemptyBlocks(
            from: blocks,
            count: count
        )
    }

    public static func shouldIncludeContext(
        for kind: TeamsComposeProductKind,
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
        for kind: TeamsComposeProductKind
    ) -> Int {
        configuration(for: kind).maxPromptContextLines
    }
}
