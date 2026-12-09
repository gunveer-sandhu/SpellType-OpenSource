import Foundation
import MLX
import MLXLMCommon

enum TokenHealingMask {
    static func make(
        allowedIds: [Int],
        actualVocabSize: Int
    ) -> [Float] {
        let validAllowedIds = allowedIds.filter { $0 >= 0 && $0 < actualVocabSize }
        guard !validAllowedIds.isEmpty else {
            return [Float](repeating: 0.0, count: actualVocabSize)
        }

        var mask = [Float](repeating: -Float.infinity, count: actualVocabSize)
        for id in validAllowedIds {
            mask[id] = 0.0
        }
        return mask
    }
}

enum TokenHealingSampleKind: Sendable, Equatable {
    case pureReplay
    case visibleConstrained
    case visibleUnconstrained
}

/// Records prefix-healing sample ownership so generation budgeting and
/// token-distribution facts can skip only tokens that replay typed text without
/// contributing visible continuation. The ordered trace is aligned with the
/// sampler trace and raw generated token stream.
final class TokenHealingConstraintCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var sampleKinds: [TokenHealingSampleKind] = []
    private var prefixSatisfiedAfterSamples: [Bool] = []

    func counts(upTo upperBound: Int) -> (pureReplay: Int, visibleConstrained: Int) {
        lock.lock()
        defer { lock.unlock() }
        let clampedUpperBound = max(0, min(upperBound, sampleKinds.count))
        let measured = sampleKinds.prefix(clampedUpperBound)
        return (
            measured.lazy.filter { $0 == .pureReplay }.count,
            measured.lazy.filter { $0 == .visibleConstrained }.count
        )
    }

    func sampleKind(at index: Int) -> TokenHealingSampleKind? {
        lock.lock()
        defer { lock.unlock() }
        guard index >= 0, index < sampleKinds.count else { return nil }
        return sampleKinds[index]
    }

    func prefixWasSatisfied(afterSampleAt index: Int) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        guard index >= 0, index < prefixSatisfiedAfterSamples.count else { return nil }
        return prefixSatisfiedAfterSamples[index]
    }

    func record(
        _ kind: TokenHealingSampleKind,
        prefixSatisfiedAfterSample: Bool
    ) {
        lock.lock()
        sampleKinds.append(kind)
        prefixSatisfiedAfterSamples.append(prefixSatisfiedAfterSample)
        lock.unlock()
    }
}

/// Captures the base model's unmodified output domain, then removes output-head
/// padding rows and a proven tokenizer padding token before any token-healing
/// constraint or token selection occurs.
///
/// This processor deliberately owns no product policy and no prompt-wide
/// repetition state. Its returned logits are the generation-valid vocabulary
/// on which deterministic autocomplete operates.
struct RawValidVocabularyEvidenceProcessor: LogitProcessor, @unchecked Sendable {
    private final class RuntimeState: @unchecked Sendable {
        var outputVocabularySize: Int?
        var validGenerationTokenCount = 0
        var mask: MLXArray?
    }

    private struct CachedDomain {
        let validGenerationTokenCount: Int
        let mask: MLXArray
    }

    private struct DomainCacheKey: Hashable {
        let vocabularyIdentifier: String
        let outputVocabularySize: Int
        let excludedPadTokenId: Int?
        let safeTerminationTokenId: Int
    }

    private final class DomainCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [DomainCacheKey: CachedDomain] = [:]

        func value(for key: DomainCacheKey) -> CachedDomain? {
            lock.lock()
            defer { lock.unlock() }
            return values[key]
        }

        func store(_ value: CachedDomain, for key: DomainCacheKey) {
            lock.lock()
            values[key] = value
            lock.unlock()
        }
    }

    private let convertIdToToken: @Sendable (Int) -> String?
    private let vocabularyIdentifier: String
    private let excludedPadTokenId: Int?
    private let safeTerminationTokenId: Int
    private let evidenceTrace: InferenceLogProbTrace
    private let runtimeState = RuntimeState()
    private static let domainCache = DomainCache()

    init(
        convertIdToToken: @escaping @Sendable (Int) -> String?,
        vocabularyIdentifier: String =
            ModelCacheConfiguration.primaryModel.cacheNamespaceID,
        excludedPadTokenId: Int?,
        safeTerminationTokenId: Int,
        evidenceTrace: InferenceLogProbTrace
    ) {
        self.convertIdToToken = convertIdToToken
        self.vocabularyIdentifier = vocabularyIdentifier
        self.excludedPadTokenId = excludedPadTokenId
        self.safeTerminationTokenId = safeTerminationTokenId
        self.evidenceTrace = evidenceTrace
    }

    mutating func prompt(_: MLXArray) {}

    func process(logits: MLXArray) -> MLXArray {
        let outputVocabularySize = logits.dim(-1)
        prepareMaskIfNeeded(outputVocabularySize: outputVocabularySize)

        guard let mask = runtimeState.mask,
              runtimeState.validGenerationTokenCount > 0 else {
            // Fail closed: the sampler emits the tokenizer-proven termination
            // token instead of taking argmax over unvalidated output rows.
            evidenceTrace.beginModelStep(
                rawOutputLogits: logits,
                rawValidVocabularyLogits: nil,
                modelOutputVocabularySize: outputVocabularySize,
                validGenerationVocabularySize: nil,
                excludedPadTokenId: excludedPadTokenId,
                generationVocabularyMaskWasApplied: false
            )
            evidenceTrace.forcePendingStepToTerminate(
                tokenId: safeTerminationTokenId
            )
            return logits
        }

        let validVocabularyLogits = logits + mask
        evidenceTrace.beginModelStep(
            rawOutputLogits: logits,
            rawValidVocabularyLogits: validVocabularyLogits,
            modelOutputVocabularySize: outputVocabularySize,
            validGenerationVocabularySize: runtimeState.validGenerationTokenCount,
            excludedPadTokenId: excludedPadTokenId,
            generationVocabularyMaskWasApplied: true
        )
        return validVocabularyLogits
    }

    mutating func didSample(token _: MLXArray) {}

    private func prepareMaskIfNeeded(outputVocabularySize: Int) {
        guard runtimeState.outputVocabularySize != outputVocabularySize else {
            return
        }
        runtimeState.outputVocabularySize = outputVocabularySize

        let cacheKey = DomainCacheKey(
            vocabularyIdentifier: vocabularyIdentifier,
            outputVocabularySize: outputVocabularySize,
            excludedPadTokenId: excludedPadTokenId,
            safeTerminationTokenId: safeTerminationTokenId
        )
        if let cached = Self.domainCache.value(for: cacheKey) {
            runtimeState.validGenerationTokenCount = cached.validGenerationTokenCount
            runtimeState.mask = cached.mask
            return
        }

        let index = TokenHealingVocabularyIndex.shared(
            vocabSize: outputVocabularySize,
            vocabularyIdentifier: vocabularyIdentifier,
            convertIdToToken: convertIdToToken
        )
        var excludedIds = Set<Int>()
        if let excludedPadTokenId,
           excludedPadTokenId >= 0,
           excludedPadTokenId < outputVocabularySize {
            excludedIds.insert(excludedPadTokenId)
        }
        let validIds = index.validGenerationTokenIds(
            actualVocabSize: outputVocabularySize,
            excluding: excludedIds
        )
        runtimeState.validGenerationTokenCount = validIds.count
        guard !validIds.isEmpty else {
            runtimeState.mask = nil
            return
        }
        let mask = MLXArray(TokenHealingMask.make(
                allowedIds: validIds,
                actualVocabSize: outputVocabularySize
            ))
        runtimeState.mask = mask
        Self.domainCache.store(CachedDomain(
            validGenerationTokenCount: validIds.count,
            mask: mask
        ), for: cacheKey)
    }
}

/// Prefix-aware token healing for partial words that span multiple BPE tokens.
///
/// Instead of constraining only the first generated token, this processor keeps
/// constraining generation until the sampled raw BPE token stream has covered
/// the full typed partial-word prefix. This supports cases like a user-typed
/// "secu" that tokenizes as "Ġsec" + "u": generation is rolled back to the
/// word boundary, then constrained through "Ġsecu" before continuing freely.
///
/// When the remaining raw prefix has an exact token, that token competes with
/// every overlong token that begins with the same raw prefix. This preserves the
/// model's ability to complete a word in the constrained sample instead of
/// forcing a hidden exact replay before useful generation can begin.
struct TokenPrefixHealingProcessor: LogitProcessor, @unchecked Sendable {
    private final class RuntimeState: @unchecked Sendable {
        var lastStepWasConstrained = false
        var fallbackReached = false
    }

    private final class MaskCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [MaskCacheKey: MLXArray] = [:]

        func value(for key: MaskCacheKey) -> MLXArray? {
            lock.lock()
            defer { lock.unlock() }
            return values[key]
        }

        func store(
            _ value: MLXArray,
            for key: MaskCacheKey,
            maxSize: Int
        ) {
            lock.lock()
            defer { lock.unlock() }
            if values.count >= maxSize, let evictKey = values.keys.first {
                values.removeValue(forKey: evictKey)
            }
            values[key] = value
        }
    }

    private struct MaskCacheKey: Hashable {
        let vocabularyIdentifier: String
        let targetRawPrefixUTF8: Data
        let generatedRawPrefixUTF8: Data
        let actualVocabSize: Int
    }

    private let targetRawPrefixUTF8: Data
    private let convertIdToToken: @Sendable (Int) -> String?
    private let vocabularyIdentifier: String
    private let constraintCounter: TokenHealingConstraintCounter?
    private let evidenceTrace: InferenceLogProbTrace?
    private let runtimeState = RuntimeState()
    private var generatedRawPrefixUTF8 = Data()
    private var prefixSatisfied = false
    private var inner: LogitProcessor?

    private static let maskCache = MaskCache()
    private static let maxCacheSize = 128

    init(
        targetRawPrefix: String,
        convertIdToToken: @escaping @Sendable (Int) -> String?,
        vocabularyIdentifier: String =
            ModelCacheConfiguration.primaryModel.cacheNamespaceID,
        inner: LogitProcessor?,
        constraintCounter: TokenHealingConstraintCounter? = nil,
        evidenceTrace: InferenceLogProbTrace? = nil
    ) {
        self.targetRawPrefixUTF8 =
            Data(targetRawPrefix.utf8)
        self.convertIdToToken = convertIdToToken
        self.vocabularyIdentifier = vocabularyIdentifier
        self.constraintCounter = constraintCounter
        self.evidenceTrace = evidenceTrace
        self.inner = inner
    }

    mutating func prompt(_ prompt: MLXArray) {
        inner?.prompt(prompt)
    }

    func process(logits: MLXArray) -> MLXArray {
        let processed = inner?.process(logits: logits) ?? logits
        guard !prefixSatisfied,
              !runtimeState.fallbackReached,
              !targetRawPrefixUTF8.isEmpty
        else {
            return processed
        }

        let actualVocabSize = processed.dim(-1)
        guard let mask = Self.constrainedMask(
            targetRawPrefixUTF8:
                targetRawPrefixUTF8,
            generatedRawPrefixUTF8:
                generatedRawPrefixUTF8,
            actualVocabSize: actualVocabSize,
            vocabularyIdentifier: vocabularyIdentifier,
            convertIdToToken: convertIdToToken
        ) else {
            runtimeState.lastStepWasConstrained = false
            runtimeState.fallbackReached = true
            return processed
        }
        runtimeState.lastStepWasConstrained = true
        evidenceTrace?.markSelectionDomainAsHealingConstrained()
        return processed + mask
    }

    mutating func didSample(token: MLXArray) {
        defer { inner?.didSample(token: token) }
        guard !prefixSatisfied else {
            constraintCounter?.record(
                .visibleUnconstrained,
                prefixSatisfiedAfterSample: true
            )
            return
        }
        let wasConstrained = runtimeState.lastStepWasConstrained
        runtimeState.lastStepWasConstrained = false
        guard wasConstrained else {
            prefixSatisfied = true
            constraintCounter?.record(
                .visibleUnconstrained,
                prefixSatisfiedAfterSample: true
            )
            return
        }
        let ids = token.asArray(Int.self)
        guard let sampledId = ids.first,
              let rawToken = convertIdToToken(sampledId)
        else {
            prefixSatisfied = true
            constraintCounter?.record(
                .visibleUnconstrained,
                prefixSatisfiedAfterSample: true
            )
            return
        }

        var nextGeneratedRawPrefixUTF8 =
            generatedRawPrefixUTF8
        nextGeneratedRawPrefixUTF8.append(
            contentsOf: rawToken.utf8
        )
        let prefixSatisfiedAfterSample =
            nextGeneratedRawPrefixUTF8.starts(
                with: targetRawPrefixUTF8
            )
        if targetRawPrefixUTF8.starts(
            with: nextGeneratedRawPrefixUTF8
        ) {
            constraintCounter?.record(
                .pureReplay,
                prefixSatisfiedAfterSample: prefixSatisfiedAfterSample
            )
        } else if nextGeneratedRawPrefixUTF8
            .starts(with: targetRawPrefixUTF8) {
            constraintCounter?.record(
                .visibleConstrained,
                prefixSatisfiedAfterSample: true
            )
        } else {
            constraintCounter?.record(
                .visibleUnconstrained,
                prefixSatisfiedAfterSample: false
            )
        }

        generatedRawPrefixUTF8 =
            nextGeneratedRawPrefixUTF8
        if prefixSatisfiedAfterSample {
            prefixSatisfied = true
        }
    }

    private static func constrainedMask(
        targetRawPrefixUTF8: Data,
        generatedRawPrefixUTF8: Data,
        actualVocabSize: Int,
        vocabularyIdentifier: String,
        convertIdToToken: @Sendable (Int) -> String?
    ) -> MLXArray? {
        let cacheKey = MaskCacheKey(
            vocabularyIdentifier:
                vocabularyIdentifier,
            targetRawPrefixUTF8:
                targetRawPrefixUTF8,
            generatedRawPrefixUTF8:
                generatedRawPrefixUTF8,
            actualVocabSize:
                actualVocabSize
        )
        if let cached = maskCache.value(for: cacheKey) {
            return cached
        }

        let index = TokenHealingVocabularyIndex.shared(
            vocabSize: actualVocabSize,
            vocabularyIdentifier: vocabularyIdentifier,
            convertIdToToken: convertIdToToken
        )
        let allowedIds = index.idsForHealingStep(
            targetRawPrefixUTF8:
                targetRawPrefixUTF8,
            generatedRawPrefixUTF8:
                generatedRawPrefixUTF8,
            actualVocabSize: actualVocabSize
        )
        guard !allowedIds.isEmpty else {
            return nil
        }
        let mask = TokenHealingMask.make(
            allowedIds: allowedIds,
            actualVocabSize: actualVocabSize
        )

        let mlxMask = MLXArray(mask)
        maskCache.store(mlxMask, for: cacheKey, maxSize: maxCacheSize)
        return mlxMask
    }
}
