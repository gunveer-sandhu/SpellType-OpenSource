import MLX
import MLXLLM
import MLXLMCommon

struct InferencePromptCachePreparation {
    let cache: [KVCache]
    let deltaTokens: [Int]
    let facts: InferenceExecutionCacheFacts
}

final class InferencePromptCache {
    private var cache: [KVCache]?
    private var cachedPromptTokens: [Int] = []
    private var cachedScope: InferenceCacheScope?

    var hasCache: Bool {
        cache != nil || !cachedPromptTokens.isEmpty
    }

    func isFinalized(for promptTokens: [Int]) -> Bool {
        cache != nil && cachedPromptTokens == promptTokens
    }

    @discardableResult
    func invalidate() -> Bool {
        let hadCache = hasCache
        cache = nil
        cachedPromptTokens = []
        cachedScope = nil
        return hadCache
    }

    @discardableResult
    func updateScope(_ nextScope: InferenceCacheScope?) -> Bool {
        guard cachedScope != nextScope else { return false }

        let invalidatedCache = hasCache
        if hasCache {
            dropCacheContents()
        }
        cachedScope = nextScope
        return invalidatedCache
    }

    internal nonisolated static func commonPrefixLength(_ a: [Int], _ b: [Int]) -> Int {
        let maxLen = min(a.count, b.count)
        var i = 0
        while i < maxLen && a[i] == b[i] { i += 1 }
        return i
    }

    func prepareForPrompt(
        promptTokens: [Int],
        model: any LanguageModel,
        parameters: GenerateParameters,
        scopeChangedInvalidatedCache: Bool = false,
        pendingInvalidationConsumed: Bool = false
    ) -> InferencePromptCachePreparation {
        let hadCacheBefore = hasCache
        let cachedPromptTokenCountBefore = cachedPromptTokens.count
        var droppedOutOfSyncCache = false
        if let cache {
            let offsets = cache.map(\.offset)
            let allInSync = offsets.allSatisfy { $0 == cachedPromptTokens.count }
            if !allInSync {
                droppedOutOfSyncCache = true
                dropCacheContents()
            }
        }

        let commonLen = Self.commonPrefixLength(promptTokens, cachedPromptTokens)
        guard let existingCache = cache, !existingCache.isEmpty, commonLen > 0 else {
            let fresh = model.newCache(parameters: parameters)
            for case let layer as KVCacheSimple in fresh {
                layer.step =
                    InferenceRuntimeMemoryPolicy
                        .promptCacheAllocationStepTokens
            }
            cache = fresh
            cachedPromptTokens = []
            return InferencePromptCachePreparation(
                cache: fresh,
                deltaTokens: promptTokens,
                facts: InferenceExecutionCacheFacts(
                    promptTokenCount: promptTokens.count,
                    cachedPromptTokenCountBefore: cachedPromptTokenCountBefore,
                    commonPrefixTokenCount: 0,
                    deltaTokenCount: promptTokens.count,
                    trimmedTokenCount: 0,
                    hadCacheBefore: hadCacheBefore,
                    reusedCache: false,
                    createdFreshCache: true,
                    droppedOutOfSyncCache: droppedOutOfSyncCache,
                    scopeChangedInvalidatedCache: scopeChangedInvalidatedCache,
                    pendingInvalidationConsumed: pendingInvalidationConsumed
                )
            )
        }

        var effectiveCommon = commonLen
        if effectiveCommon >= promptTokens.count {
            effectiveCommon = promptTokens.count - 1
        }

        let toTrim = cachedPromptTokens.count - effectiveCommon
        if toTrim > 0 {
            for layer in existingCache { _ = layer.trim(toTrim) }
        }

        return InferencePromptCachePreparation(
            cache: existingCache,
            deltaTokens: Array(promptTokens[effectiveCommon...]),
            facts: InferenceExecutionCacheFacts(
                promptTokenCount: promptTokens.count,
                cachedPromptTokenCountBefore: cachedPromptTokenCountBefore,
                commonPrefixTokenCount: effectiveCommon,
                deltaTokenCount: promptTokens.count - effectiveCommon,
                trimmedTokenCount: toTrim,
                hadCacheBefore: hadCacheBefore,
                // Reusing an allocated cache object is not prompt-KV reuse. The
                // final prompt token is always replayed to recover next-token
                // logits, so one-token prompts retain zero reusable KV tokens.
                reusedCache: effectiveCommon > 0,
                createdFreshCache: false,
                droppedOutOfSyncCache: droppedOutOfSyncCache,
                scopeChangedInvalidatedCache: scopeChangedInvalidatedCache,
                pendingInvalidationConsumed: pendingInvalidationConsumed
            )
        )
    }

    @discardableResult
    func finalizeAfterGeneration(promptTokens: [Int]) -> Bool {
        guard let cache, !cache.isEmpty else { return false }

        eval(cache)

        guard let first = cache.first else { return false }
        let offsets = cache.map(\.offset)
        if !offsets.allSatisfy({ $0 == first.offset }) {
            dropCacheContents()
            return false
        }

        let overshoot = first.offset - promptTokens.count
        if overshoot > 0 {
            for layer in cache {
                let trimmed = layer.trim(overshoot)
                if trimmed != overshoot {
                    dropCacheContents()
                    return false
                }
            }
        } else if overshoot < 0 {
            dropCacheContents()
            return false
        }

        cachedPromptTokens = promptTokens
        return true
    }

    @discardableResult
    func finalizePreparedPrefix(promptTokens: [Int], prefixTokenCount: Int) -> Bool {
        let clampedCount = Swift.max(0, Swift.min(prefixTokenCount, promptTokens.count))
        return finalizeAfterGeneration(promptTokens: Array(promptTokens.prefix(clampedCount)))
    }

    private func dropCacheContents() {
        cache = nil
        cachedPromptTokens = []
    }
}
