import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public struct ChatContextWindow: Equatable, Sendable {
    public let contextTurns: [ChatProductContextTurn]
    public let contextFrameID: String?
    public let promptTailWindowPolicy:
        ProductPromptTailWindowPolicy
    public var maximumPromptWordCount: Int? {
        promptTailWindowPolicy.maximumPromptWordCount
    }
    public let userContext: String
    public let promptContextCharacterLimit: Int?
    public let promptContextLineLimit: Int?

    /// Plain context content retained for diagnostics and compatibility.
    /// Speaker-aware prompt serialization belongs to `ChatWritingAdapter`.
    public var context: String {
        contextTurns.map(\.text).joined(separator: "\n")
    }

    public init(
        contextTurns: [ChatProductContextTurn],
        contextFrameID: String?,
        maximumPromptWordCount: Int,
        userContext: String,
        promptContextCharacterLimit: Int? = nil,
        promptContextLineLimit: Int? = nil
    ) {
        self.init(
            contextTurns: contextTurns,
            contextFrameID: contextFrameID,
            promptTailWindowPolicy:
                ProductPromptTailWindowPolicy(
                    maximumPromptWordCount:
                        maximumPromptWordCount
                ),
            userContext: userContext,
            promptContextCharacterLimit:
                promptContextCharacterLimit,
            promptContextLineLimit:
                promptContextLineLimit
        )
    }

    public init(
        contextTurns: [ChatProductContextTurn],
        contextFrameID: String?,
        promptTailWindowPolicy:
            ProductPromptTailWindowPolicy,
        userContext: String,
        promptContextCharacterLimit: Int? = nil,
        promptContextLineLimit: Int? = nil
    ) {
        self.contextTurns = contextTurns
        self.contextFrameID = contextFrameID
        self.promptTailWindowPolicy =
            promptTailWindowPolicy
        self.userContext = userContext
        self.promptContextCharacterLimit = promptContextCharacterLimit
        self.promptContextLineLimit = promptContextLineLimit
    }

    /// Applies one product-selected human-conversation window.
    ///
    /// Speaker labels are structured host truth. They remain attached through
    /// product-authored budgets, frame identity, and writing serialization.
    public static func build(
        contextBlocks: [ChatContextBlock],
        userDraft: String,
        configuration: ChatContextConfiguration,
        ongoingRoleBoundary: ChatProductParticipantRole?,
        frameScopeID: String = ""
    ) -> ChatContextWindow {
        let draftWords = ChatTextCleanup.words(in: userDraft)
        let selectedContextBlocks = shouldDropContext(
            draftIsEmpty: draftWords.isEmpty,
            configuration: configuration
        ) ? [] : windowedContextBlocks(
            contextBlocks,
            configuration: configuration
        )
        let promptContextBlocks = promptContextBlocks(
            from: selectedContextBlocks,
            configuration: configuration
        )
        let contextTurns = promptContextBlocks.map(\.productContextTurn)
        let activeRoleBoundary =
            contextTurns.isEmpty ? nil : ongoingRoleBoundary
        return build(
            contextTurns: contextTurns,
            contextFrameID: stableContextFrameID(
                frameScopeID: frameScopeID,
                turns: contextTurns,
                ongoingRoleBoundary: activeRoleBoundary
            ),
            promptTailWindowPolicy:
                ProductPromptTailWindowPolicy(
                    maximumPromptWordCount:
                        configuration.promptWordCeiling
                ),
            reservedPromptWordCount: activeRoleBoundary.map {
                ChatTextCleanup.words(in: $0.promptLabel).count
            } ?? 0,
            userDraft: userDraft,
            promptContextCharacterLimit: configuration.maxPromptContextCharacters,
            promptContextLineLimit: configuration.maxPromptContextLines
        )
    }

    /// Builds a common chat window from product-selected structured turns.
    ///
    /// Product adapters remain responsible for selecting and clipping semantic
    /// context. This helper owns only the shared exact-draft-suffix calculation
    /// required by the writing-autocomplete prompt ceiling.
    static func build(
        contextTurns: [ChatProductContextTurn],
        contextFrameID: String?,
        maximumPromptWordCount: Int,
        reservedPromptWordCount: Int = 0,
        userDraft: String,
        promptContextCharacterLimit: Int? = nil,
        promptContextLineLimit: Int? = nil
    ) -> ChatContextWindow {
        build(
            contextTurns: contextTurns,
            contextFrameID: contextFrameID,
            promptTailWindowPolicy:
                ProductPromptTailWindowPolicy(
                    maximumPromptWordCount:
                        maximumPromptWordCount
                ),
            reservedPromptWordCount:
                reservedPromptWordCount,
            userDraft: userDraft,
            promptContextCharacterLimit:
                promptContextCharacterLimit,
            promptContextLineLimit:
                promptContextLineLimit
        )
    }

    static func build(
        contextTurns: [ChatProductContextTurn],
        contextFrameID: String?,
        promptTailWindowPolicy:
            ProductPromptTailWindowPolicy,
        reservedPromptWordCount: Int = 0,
        userDraft: String,
        promptContextCharacterLimit: Int? = nil,
        promptContextLineLimit: Int? = nil
    ) -> ChatContextWindow {
        let draftWords = ChatTextCleanup.words(in: userDraft)
        return ChatContextWindow(
            contextTurns: contextTurns,
            contextFrameID: contextFrameID,
            promptTailWindowPolicy:
                promptTailWindowPolicy,
            userContext: userContext(
                from: userDraft,
                draftWords: draftWords,
                contextPromptWordCount: wordCount(in: contextTurns),
                promptTailWindowPolicy:
                    promptTailWindowPolicy,
                reservedPromptWordCount: reservedPromptWordCount
            ),
            promptContextCharacterLimit: promptContextCharacterLimit,
            promptContextLineLimit: promptContextLineLimit
        )
    }

    private static func shouldDropContext(
        draftIsEmpty: Bool,
        configuration: ChatContextConfiguration
    ) -> Bool {
        guard configuration.includesContext else {
            return true
        }
        if draftIsEmpty,
           !configuration.includeContextWhenDraftEmpty {
            return true
        }
        return configuration.maxContextWords <= 0 || configuration.maxWordsPerBlock <= 0
    }

    private static func windowedContextBlocks(
        _ contextBlocks: [ChatContextBlock],
        configuration: ChatContextConfiguration
    ) -> [ChatContextBlock] {
        guard configuration.promptWordCeiling > 0 else {
            return []
        }
        var wordBlocks = contextBlocks.compactMap {
            $0.cappedText(maxWords: configuration.maxWordsPerBlock, preferSuffix: true)
        }

        wordBlocks = cappedContextWords(from: wordBlocks, maxWords: configuration.maxContextWords, configuration: configuration)
        return wordBlocks
    }

    private static func cappedContextWords(
        from wordBlocks: [ChatContextBlock],
        maxWords: Int,
        configuration: ChatContextConfiguration
    ) -> [ChatContextBlock] {
        guard maxWords > 0 else { return [] }

        var wordBlocks = wordBlocks
        while wordCount(in: wordBlocks) > maxWords {
            let next = dropOldestWords(
                configuration.contextShrinkStepWords,
                from: wordBlocks
            )
            guard next != wordBlocks else { return wordBlocks }
            wordBlocks = next
        }
        return wordBlocks
    }

    private static func userContext(
        from userDraft: String,
        draftWords: [String],
        contextPromptWordCount: Int,
        promptTailWindowPolicy:
            ProductPromptTailWindowPolicy,
        reservedPromptWordCount: Int
    ) -> String {
        let promptWordCeiling =
            promptTailWindowPolicy.maximumPromptWordCount
        let prefixWordCount =
            contextPromptWordCount +
            max(0, reservedPromptWordCount)
        let availableDraftWords = max(
            0,
            promptWordCeiling -
                prefixWordCount
        )
        // Preserve exact live-draft truth when the stable prompt prefix leaves
        // no room for even one draft word. Writing will reject the resulting
        // over-cap prompt instead of authorizing an empty model anchor for a
        // nonempty host draft.
        guard availableDraftWords > 0 else {
            return userDraft
        }
        guard draftWords.count > availableDraftWords else {
            return userDraft
        }
        let effectiveHeadroomWordCount = min(
            promptTailWindowPolicy.headroomWordCount,
            max(0, availableDraftWords - 1)
        )
        let advancementWordCount =
            effectiveHeadroomWordCount + 1
        let overflowWordCount =
            draftWords.count - availableDraftWords
        let advancementBatchCount =
            ((overflowWordCount - 1) / advancementWordCount) + 1
        let droppedWordCount = min(
            draftWords.count,
            advancementBatchCount * advancementWordCount
        )
        return ChatTextCleanup.text(
            byDroppingFirstWords:
                droppedWordCount,
            from: userDraft
        )
    }

    private static func dropOldestWords(
        _ count: Int,
        from wordBlocks: [ChatContextBlock]
    ) -> [ChatContextBlock] {
        guard count > 0 else { return wordBlocks }

        var remainingDropCount = count
        var result: [ChatContextBlock] = []

        for block in wordBlocks {
            guard remainingDropCount > 0 else {
                result.append(block)
                continue
            }

            let words = block.words
            if block.promptWordCount <= remainingDropCount {
                remainingDropCount -= block.promptWordCount
                continue
            }
            guard words.count > remainingDropCount else {
                remainingDropCount = 0
                continue
            }

            let remainingWords = Array(words.dropFirst(remainingDropCount))
            if let remainingBlock = block.replacingText(ChatTextCleanup.text(from: remainingWords)) {
                result.append(remainingBlock)
            }
            remainingDropCount = 0
        }

        return result.filter { !$0.text.isEmpty }
    }

    private static func wordCount(in blocks: [ChatContextBlock]) -> Int {
        blocks.reduce(0) { $0 + $1.promptWordCount }
    }

    private static func wordCount(
        in turns: [ChatProductContextTurn]
    ) -> Int {
        turns.reduce(0) { count, turn in
            count +
                ChatTextCleanup.words(in: turn.speakerLabel ?? "").count +
                ChatTextCleanup.words(in: turn.text).count
        }
    }

    private static func promptContextBlocks(
        from sourceBlocks: [ChatContextBlock],
        configuration: ChatContextConfiguration
    ) -> [ChatContextBlock] {
        let maxCharacters = configuration.maxPromptContextCharacters
        let maxLines = configuration.maxPromptContextLines
        guard maxCharacters > 0,
              maxLines > 0 else {
            return []
        }

        var blocks = Array(sourceBlocks.suffix(maxLines))
        while blocks.count > 1,
              promptCharacterCount(in: blocks) > maxCharacters {
            blocks.removeFirst()
        }
        guard promptCharacterCount(in: blocks) > maxCharacters,
              let lastBlock = blocks.last else {
            return blocks
        }
        return lastBlock.cappedPromptCharacters(maxCharacters).map { [$0] } ?? []
    }

    private static func promptCharacterCount(
        in blocks: [ChatContextBlock]
    ) -> Int {
        guard !blocks.isEmpty else { return 0 }
        return blocks.reduce(0) { $0 + $1.promptCharacterCount } +
            (blocks.count - 1)
    }

    private static func stableContextFrameID(
        frameScopeID: String,
        turns: [ChatProductContextTurn],
        ongoingRoleBoundary: ChatProductParticipantRole?
    ) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037

        func append(_ text: String) {
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
        }

        append("chat-context-v2")
        append("\u{1f}")
        append(frameScopeID)
        append("\u{1d}")
        append(ongoingRoleBoundary?.promptLabel ?? "")
        for turn in turns {
            append("\u{1e}")
            append(turn.speakerLabel ?? "")
            append("\u{1f}")
            append(turn.text)
        }
        return "chat:\(String(hash, radix: 16))"
    }

}

public struct ChatContextBlock: Equatable, Sendable {
    public let text: String
    public let speakerLabel: String?
    public let displayText: String?
    public let proximityRank: Int

    public init(
        text: String,
        proximityRank: Int,
        speakerLabel: String? = nil,
        displayText: String? = nil
    ) {
        self.text = text
        self.speakerLabel = speakerLabel
        self.displayText = displayText
        self.proximityRank = proximityRank
    }

    var words: [String] {
        ChatTextCleanup.words(in: text)
    }

    var promptWordCount: Int {
        words.count + speakerWordCount
    }

    var promptCharacterCount: Int {
        speakerPrefixCharacterCount + text.count
    }

    var productContextTurn: ChatProductContextTurn {
        ChatProductContextTurn(
            speakerLabel: speakerLabel,
            text: text
        )
    }

    func cappedText(maxWords: Int, preferSuffix: Bool) -> ChatContextBlock? {
        guard maxWords > 0 else { return nil }
        let words = words
        let availableBodyWords = max(0, maxWords - speakerWordCount)
        guard !words.isEmpty,
              availableBodyWords > 0 else {
            return nil
        }
        let cappedWords = words.count > availableBodyWords
            ? (
                preferSuffix
                    ? Array(words.suffix(availableBodyWords))
                    : Array(words.prefix(availableBodyWords))
            )
            : words
        return replacingText(ChatTextCleanup.text(from: cappedWords))
    }

    func cappedPromptCharacters(_ maxCharacters: Int) -> ChatContextBlock? {
        let availableTextCharacters =
            maxCharacters - speakerPrefixCharacterCount
        guard availableTextCharacters > 0 else { return nil }
        guard text.count > availableTextCharacters else { return self }

        let start = text.index(
            text.endIndex,
            offsetBy: -availableTextCharacters
        )
        let suffix = text[start...]
        let nextText: String
        if let boundary = suffix.firstIndex(where: \.isWhitespace),
           suffix.index(after: boundary) < suffix.endIndex {
            nextText = String(suffix[suffix.index(after: boundary)...])
        } else {
            nextText = String(suffix)
        }
        return replacingText(nextText)
    }

    func replacingText(_ nextText: String) -> ChatContextBlock? {
        let cleaned = ChatTextCleanup.normalizedWhitespace(nextText)
        guard !cleaned.isEmpty else { return nil }
        return ChatContextBlock(
            text: cleaned,
            proximityRank: proximityRank,
            speakerLabel: speakerLabel,
            displayText: displayText
        )
    }

    private var speakerWordCount: Int {
        speakerLabel.map { ChatTextCleanup.words(in: $0).count } ?? 0
    }

    private var speakerPrefixCharacterCount: Int {
        speakerLabel.map { $0.count + 2 } ?? 0
    }
}

enum ChatContextBlockSelection {
    static func nearestNonemptyBlocks(
        from blocks: [ChatContextBlock],
        count: Int
    ) -> [ChatContextBlock] {
        guard count > 0 else { return [] }

        let nearestFirst = blocks
            .filter(isNonempty)
            .filter { $0.proximityRank > 0 }
            .sorted { $0.proximityRank < $1.proximityRank }
            .prefix(count)
        return Array(nearestFirst)
            .sorted { $0.proximityRank > $1.proximityRank }
    }

    static func nonemptyBlock(
        _ block: ChatContextBlock?
    ) -> ChatContextBlock? {
        block.flatMap { isNonempty($0) ? $0 : nil }
    }

    private static func isNonempty(_ block: ChatContextBlock) -> Bool {
        !ChatTextCleanup.normalizedWhitespace(block.text).isEmpty
    }
}

enum ChatContextBlockCleanup {
    static func cleanedContextTexts(from blocks: [ContextTextBlock]) -> [ChatContextBlock] {
        blocks.compactMap(cleanedContextText)
    }

    static func cleanedContextText(from block: ContextTextBlock) -> ChatContextBlock? {
        let speakerLabel = cleanedSpeakerLabel(block.speakerLabel)
        var text = cleanedContextBody(block.text)
        if let speakerLabel {
            text = strippedDuplicateSpeakerPrefix(from: text, speakerLabel: speakerLabel)
        }
        guard !text.isEmpty else { return nil }
        return ChatContextBlock(
            text: text,
            proximityRank: block.proximityRank,
            speakerLabel: speakerLabel,
            displayText: block.displayText.map(cleanedContextBody)
        )
    }

    private static func cleanedContextBody(_ text: String) -> String {
        ChatTextCleanup.normalizedWhitespace(
            text
                .replacingOccurrences(of: "\u{00a0}", with: " ")
                .replacingOccurrences(of: "\u{202f}", with: " ")
        )
    }

    private static func cleanedSpeakerLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let label = ChatTextCleanup.normalizedWhitespace(
            raw
                .replacingOccurrences(of: "\u{00a0}", with: " ")
                .replacingOccurrences(of: "\u{202f}", with: " ")
        )
        .trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        guard !label.isEmpty else {
            return nil
        }
        return label
    }

    private static func strippedDuplicateSpeakerPrefix(
        from text: String,
        speakerLabel: String
    ) -> String {
        let prefix = "\(speakerLabel):"
        guard text.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil else {
            return text
        }
        return ChatTextCleanup.normalizedWhitespace(String(text.dropFirst(prefix.count)))
    }
}
