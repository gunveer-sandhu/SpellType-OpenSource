public struct InferenceTokenHealingMetadata: Sendable, Equatable {
    public let mode: String
    public let decodedPrefix: String?
    public let visiblePrefix: String?
    public let rawPrefix: String?
    public let rolledBackTokens: Int
    public let retainedPromptTokens: Int
    public let syntheticAnchorTokenCount: Int
    public let pureReplayTokenCount: Int
    public let visibleConstrainedTokenCount: Int

    init(
        mode: String,
        decodedPrefix: String?,
        visiblePrefix: String?,
        rawPrefix: String?,
        rolledBackTokens: Int,
        retainedPromptTokens: Int,
        syntheticAnchorTokenCount: Int,
        pureReplayTokenCount: Int,
        visibleConstrainedTokenCount: Int
    ) {
        self.mode = mode
        self.decodedPrefix = decodedPrefix
        self.visiblePrefix = visiblePrefix
        self.rawPrefix = rawPrefix
        self.rolledBackTokens = rolledBackTokens
        self.retainedPromptTokens = retainedPromptTokens
        self.syntheticAnchorTokenCount = syntheticAnchorTokenCount
        self.pureReplayTokenCount = pureReplayTokenCount
        self.visibleConstrainedTokenCount = visibleConstrainedTokenCount
    }
}
