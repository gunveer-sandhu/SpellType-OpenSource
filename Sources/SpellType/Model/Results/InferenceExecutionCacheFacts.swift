public struct InferenceExecutionCacheFacts: Sendable, Equatable {
    public let promptTokenCount: Int
    public let cachedPromptTokenCountBefore: Int
    public let commonPrefixTokenCount: Int
    public let deltaTokenCount: Int
    public let trimmedTokenCount: Int
    public let hadCacheBefore: Bool
    public let reusedCache: Bool
    public let createdFreshCache: Bool
    public let droppedOutOfSyncCache: Bool
    public let scopeChangedInvalidatedCache: Bool
    public let pendingInvalidationConsumed: Bool
    public let finalizedCache: Bool

    init(
        promptTokenCount: Int,
        cachedPromptTokenCountBefore: Int,
        commonPrefixTokenCount: Int,
        deltaTokenCount: Int,
        trimmedTokenCount: Int,
        hadCacheBefore: Bool,
        reusedCache: Bool,
        createdFreshCache: Bool,
        droppedOutOfSyncCache: Bool,
        scopeChangedInvalidatedCache: Bool,
        pendingInvalidationConsumed: Bool = false,
        finalizedCache: Bool = false
    ) {
        self.promptTokenCount = promptTokenCount
        self.cachedPromptTokenCountBefore = cachedPromptTokenCountBefore
        self.commonPrefixTokenCount = commonPrefixTokenCount
        self.deltaTokenCount = deltaTokenCount
        self.trimmedTokenCount = trimmedTokenCount
        self.hadCacheBefore = hadCacheBefore
        self.reusedCache = reusedCache
        self.createdFreshCache = createdFreshCache
        self.droppedOutOfSyncCache = droppedOutOfSyncCache
        self.scopeChangedInvalidatedCache = scopeChangedInvalidatedCache
        self.pendingInvalidationConsumed = pendingInvalidationConsumed
        self.finalizedCache = finalizedCache
    }

    func withFinalizedCache(_ finalizedCache: Bool) -> InferenceExecutionCacheFacts {
        InferenceExecutionCacheFacts(
            promptTokenCount: promptTokenCount,
            cachedPromptTokenCountBefore: cachedPromptTokenCountBefore,
            commonPrefixTokenCount: commonPrefixTokenCount,
            deltaTokenCount: deltaTokenCount,
            trimmedTokenCount: trimmedTokenCount,
            hadCacheBefore: hadCacheBefore,
            reusedCache: reusedCache,
            createdFreshCache: createdFreshCache,
            droppedOutOfSyncCache: droppedOutOfSyncCache,
            scopeChangedInvalidatedCache: scopeChangedInvalidatedCache,
            pendingInvalidationConsumed: pendingInvalidationConsumed,
            finalizedCache: finalizedCache
        )
    }
}
