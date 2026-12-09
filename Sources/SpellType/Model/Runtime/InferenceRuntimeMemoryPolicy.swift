import Foundation
import MLX

/// ModelRuntime-owned MLX allocator facts.
///
/// MLX recycles Metal buffers after an operation finishes. Its platform default
/// scales with the machine's recommended working set and is much too large for
/// a background autocomplete utility, whose inference shapes are small and
/// repetitive. A bounded cache preserves hot-buffer reuse without allowing an
/// editing session to accumulate several gigabytes of recyclable allocations.
public struct InferenceRuntimeMemorySnapshot: Codable, Equatable, Sendable {
    public let activeBytes: Int
    public let cacheBytes: Int
    public let peakBytes: Int
    public let cacheLimitBytes: Int

    public var totalAllocatedBytes: Int {
        activeBytes + cacheBytes
    }
}

enum InferenceRuntimeMemoryPolicy {
    /// The measured minimum that preserved exact Codex benchmark output and
    /// interactive latency for the five-token autocomplete workload. The limit
    /// is intentionally independent of total machine RAM: larger machines do
    /// not make multi-gigabyte recyclable buffers useful to autocomplete.
    static let defaultCacheLimitBytes = 16 * 1_024 * 1_024
    /// MLX's general-purpose 256-token growth step reserves roughly 68 MB for
    /// even a tiny OLMo prompt. Autocomplete prompts grow a few tokens at a
    /// time; a 32-token step keeps exact full-precision KV state while avoiding
    /// most of that unused reservation.
    static let defaultPromptCacheAllocationStepTokens = 32

    #if DEBUG
    private static let debugCacheLimitEnvironmentKey =
        "SPELLTYPE_DEBUG_MLX_CACHE_LIMIT_MB"
    private static let debugPromptCacheStepEnvironmentKey =
        "SPELLTYPE_DEBUG_MLX_KV_CACHE_STEP_TOKENS"
    #endif

    @discardableResult
    static func configureCacheLimit() -> Int {
        let limit = configuredCacheLimitBytes()
        Memory.cacheLimit = limit
        return limit
    }

    static func snapshot() -> InferenceRuntimeMemorySnapshot {
        let snapshot = Memory.snapshot()
        return InferenceRuntimeMemorySnapshot(
            activeBytes: snapshot.activeMemory,
            cacheBytes: snapshot.cacheMemory,
            peakBytes: snapshot.peakMemory,
            cacheLimitBytes: Memory.cacheLimit
        )
    }

    static func clearRecyclableBuffers() {
        Memory.clearCache()
    }

    static var promptCacheAllocationStepTokens: Int {
        #if DEBUG
        if let rawValue = ProcessInfo.processInfo.environment[
            debugPromptCacheStepEnvironmentKey
        ],
           let tokens = Int(rawValue),
           (16...256).contains(tokens) {
            return tokens
        }
        #endif
        return defaultPromptCacheAllocationStepTokens
    }

    private static func configuredCacheLimitBytes() -> Int {
        #if DEBUG
        if let rawValue = ProcessInfo.processInfo.environment[
            debugCacheLimitEnvironmentKey
        ],
           let megabytes = Int(rawValue),
           (0...4_096).contains(megabytes) {
            return megabytes * 1_024 * 1_024
        }
        #endif
        return defaultCacheLimitBytes
    }
}
