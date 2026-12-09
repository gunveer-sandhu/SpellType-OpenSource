public struct ChatContextConfiguration: Equatable, Sendable {
    public let promptWordCeiling: Int
    public let contextShrinkStepWords: Int

    public let includesContext: Bool
    public let includeContextWhenDraftEmpty: Bool
    public let maxContextWords: Int
    public let maxWordsPerBlock: Int
    public let maxPromptContextCharacters: Int
    public let maxPromptContextLines: Int

    public init(
        promptWordCeiling: Int,
        contextShrinkStepWords: Int,
        includesContext: Bool,
        includeContextWhenDraftEmpty: Bool = false,
        maxContextWords: Int,
        maxWordsPerBlock: Int,
        maxPromptContextCharacters: Int,
        maxPromptContextLines: Int
    ) {
        self.promptWordCeiling = promptWordCeiling
        self.contextShrinkStepWords = contextShrinkStepWords
        self.includesContext = includesContext
        self.includeContextWhenDraftEmpty = includeContextWhenDraftEmpty
        self.maxContextWords = maxContextWords
        self.maxWordsPerBlock = maxWordsPerBlock
        self.maxPromptContextCharacters = maxPromptContextCharacters
        self.maxPromptContextLines = maxPromptContextLines
    }
}
