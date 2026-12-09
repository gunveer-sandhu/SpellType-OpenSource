import Foundation
import MLX

/// Evidence captured for one deterministic generation step.
///
/// `rawValidVocabulary*` is always defined against the base model logits after
/// removing output-head rows with no tokenizer token and the proven pad token,
/// but before token healing. `selectionDomain*` is defined after the optional
/// token-healing constraint. The two domains are deliberately never combined.
struct InferenceTokenModelEvidence: Sendable, Equatable {
    var selectedTokenId: Int?
    let rawValidVocabularyTokenLogProbability: Float?
    let rawValidVocabularyEntropyNats: Float?
    let rawValidVocabularySelectedTokenRank: Int?
    let rawValidVocabularySelectedToTopLogitDelta: Float?
    let rawValidVocabularyTop1ToTop2LogitMargin: Float?
    let rawModelValidGenerationVocabularyProbabilityMass: Float?
    let rawModelNonTokenOutputProbabilityMass: Float?
    let rawModelPadTokenProbability: Float?
    let healingCompatibleRawProbabilityMass: Float?
    let selectionDomainTokenLogProbability: Float?
    let selectionDomainEntropyNats: Float?
    let selectionWasConstrainedByTokenHealing: Bool
    let modelOutputVocabularySize: Int?
    let validGenerationVocabularySize: Int?
    let excludedPadTokenId: Int?
    let generationVocabularyMaskWasApplied: Bool
}

/// Sequential trace shared by the raw-vocabulary processor and deterministic
/// sampler. The demand-driven stepper calls processor → sampler →
/// didSample serially for each explicitly requested token.
final class InferenceLogProbTrace: @unchecked Sendable {
    private struct PendingModelStep {
        #if DEBUG
        let rawOutputLogits: MLXArray?
        let rawValidVocabularyLogits: MLXArray?
        #endif
        let modelOutputVocabularySize: Int
        let validGenerationVocabularySize: Int?
        let excludedPadTokenId: Int?
        let generationVocabularyMaskWasApplied: Bool
        var selectionWasConstrainedByTokenHealing = false
        var forcedTerminationTokenId: Int?

        init(
            rawOutputLogits: MLXArray,
            rawValidVocabularyLogits: MLXArray?,
            modelOutputVocabularySize: Int,
            validGenerationVocabularySize: Int?,
            excludedPadTokenId: Int?,
            generationVocabularyMaskWasApplied: Bool,
            capturesFullEvidence: Bool
        ) {
            #if DEBUG
            self.rawOutputLogits = capturesFullEvidence
                ? InferenceLogProbTrace.floatLogits(rawOutputLogits)
                : nil
            self.rawValidVocabularyLogits = capturesFullEvidence
                ? rawValidVocabularyLogits.map(
                    InferenceLogProbTrace.floatLogits
                )
                : nil
            #else
            _ = rawOutputLogits
            _ = rawValidVocabularyLogits
            _ = capturesFullEvidence
            #endif
            self.modelOutputVocabularySize = modelOutputVocabularySize
            self.validGenerationVocabularySize = validGenerationVocabularySize
            self.excludedPadTokenId = excludedPadTokenId
            self.generationVocabularyMaskWasApplied =
                generationVocabularyMaskWasApplied
        }
    }

    private let evidenceCollectionMode: InferenceEvidenceCollectionMode
    private let samplesLock = NSLock()
    private var samples: [InferenceTokenModelEvidence]
    private var pendingModelStep: PendingModelStep?

    init(
        evidenceCollectionMode: InferenceEvidenceCollectionMode = .runtime
    ) {
        self.evidenceCollectionMode = evidenceCollectionMode
        self.samples = []
    }

    private init(
        evidenceCollectionMode: InferenceEvidenceCollectionMode,
        samples: [InferenceTokenModelEvidence]
    ) {
        self.evidenceCollectionMode = evidenceCollectionMode
        self.samples = samples
    }

    var tokenCount: Int {
        samplesLock.withLock { samples.count }
    }

    /// Returns an immutable evidence prefix safe to inspect before generation
    /// requests later tokens.
    func frozenPrefix(upTo upperBound: Int) -> InferenceLogProbTrace {
        let frozenSamples = samplesLock.withLock {
            Array(samples.prefix(max(0, upperBound)))
        }
        return InferenceLogProbTrace(
            evidenceCollectionMode: evidenceCollectionMode,
            samples: frozenSamples
        )
    }

    /// Binds the token IDs materialized by demand-driven generation to the
    /// corresponding model-evidence steps.
    ///
    /// Runtime evidence deliberately avoids synchronously materializing the
    /// sampler's lazy MLX argmax. The demand-driven stepper subsequently
    /// materializes that exact sampled ID, so binding here retains the ID in
    /// Release without adding another per-token synchronization point.
    @discardableResult
    func bindSampledTokenIDs(_ sampledTokenIDs: [Int]) -> Bool {
        samplesLock.withLock {
            guard sampledTokenIDs.count <= samples.count else {
                return false
            }
            for (index, sampledTokenID) in sampledTokenIDs.enumerated() {
                if let boundTokenID = samples[index].selectedTokenId,
                   boundTokenID != sampledTokenID {
                    return false
                }
            }
            for (index, sampledTokenID) in sampledTokenIDs.enumerated()
            where samples[index].selectedTokenId == nil {
                samples[index].selectedTokenId = sampledTokenID
            }
            return true
        }
    }

    func matchesSampledTokenIDs(_ sampledTokenIDs: [Int]) -> Bool {
        samplesLock.withLock {
            guard sampledTokenIDs.count <= samples.count else {
                return false
            }
            return sampledTokenIDs.enumerated().allSatisfy {
                samples[$0.offset].selectedTokenId == $0.element
            }
        }
    }

    func beginModelStep(
        rawOutputLogits: MLXArray,
        rawValidVocabularyLogits: MLXArray?,
        modelOutputVocabularySize: Int,
        validGenerationVocabularySize: Int?,
        excludedPadTokenId: Int?,
        generationVocabularyMaskWasApplied: Bool
    ) {
        pendingModelStep = PendingModelStep(
            rawOutputLogits: rawOutputLogits,
            rawValidVocabularyLogits: rawValidVocabularyLogits,
            modelOutputVocabularySize: modelOutputVocabularySize,
            validGenerationVocabularySize: validGenerationVocabularySize,
            excludedPadTokenId: excludedPadTokenId,
            generationVocabularyMaskWasApplied:
                generationVocabularyMaskWasApplied,
            capturesFullEvidence:
                evidenceCollectionMode == .qualityEvaluation
        )
    }

    func forcePendingStepToTerminate(tokenId: Int) {
        pendingModelStep?.forcedTerminationTokenId = tokenId
    }

    var forcedTerminationTokenIdForPendingStep: Int? {
        pendingModelStep?.forcedTerminationTokenId
    }

    func markSelectionDomainAsHealingConstrained() {
        pendingModelStep?.selectionWasConstrainedByTokenHealing = true
    }

    func completeModelStep(
        selectedToken: MLXArray,
        selectionDomainLogits: MLXArray
    ) {
        #if !DEBUG
        _ = selectionDomainLogits
        _ = selectedToken
        appendRuntimeEvidence()
        return
        #else

        guard evidenceCollectionMode == .qualityEvaluation,
              !Task.isCancelled else {
            _ = selectionDomainLogits
            _ = selectedToken
            appendRuntimeEvidence()
            return
        }
        guard let pendingModelStep,
              let rawOutputLogits = pendingModelStep.rawOutputLogits,
              let rawValidVocabularyLogits = pendingModelStep.rawValidVocabularyLogits,
              let validVocabularySize = pendingModelStep.validGenerationVocabularySize,
              validVocabularySize > 0 else {
            eval(selectedToken)
            let selectedTokenId = selectedToken.flattened().item(Int.self)
            let evidence = InferenceTokenModelEvidence(
                selectedTokenId: selectedTokenId,
                rawValidVocabularyTokenLogProbability: nil,
                rawValidVocabularyEntropyNats: nil,
                rawValidVocabularySelectedTokenRank: nil,
                rawValidVocabularySelectedToTopLogitDelta: nil,
                rawValidVocabularyTop1ToTop2LogitMargin: nil,
                rawModelValidGenerationVocabularyProbabilityMass: nil,
                rawModelNonTokenOutputProbabilityMass: nil,
                rawModelPadTokenProbability: nil,
                healingCompatibleRawProbabilityMass: nil,
                selectionDomainTokenLogProbability: nil,
                selectionDomainEntropyNats: nil,
                selectionWasConstrainedByTokenHealing:
                    pendingModelStep?.selectionWasConstrainedByTokenHealing ?? false,
                modelOutputVocabularySize: pendingModelStep?.modelOutputVocabularySize,
                validGenerationVocabularySize: nil,
                excludedPadTokenId: pendingModelStep?.excludedPadTokenId,
                generationVocabularyMaskWasApplied:
                    pendingModelStep?.generationVocabularyMaskWasApplied ?? false
            )
            samplesLock.withLock {
                samples.append(evidence)
            }
            self.pendingModelStep = nil
            return
        }

        let rawValidLogNormalizer = MLX.logSumExp(rawValidVocabularyLogits)
        let rawValidLogProbabilities = rawValidVocabularyLogits - rawValidLogNormalizer
        let rawValidEntropy = Self.entropy(
            logProbabilities: rawValidLogProbabilities
        )
        let rawTopLogProbabilities = MLX.top(
            rawValidLogProbabilities,
            k: min(2, validVocabularySize)
        )
        let rawTopLogProbability = rawTopLogProbabilities.max()
        let rawSecondLogProbability = validVocabularySize > 1
            ? rawTopLogProbabilities.min()
            : rawTopLogProbability

        let selectionTopLogProbability: MLXArray
        let selectionEntropy: MLXArray
        let selectionLogNormalizer: MLXArray?
        if pendingModelStep.selectionWasConstrainedByTokenHealing {
            let selectionLogits = Self.floatLogits(selectionDomainLogits)
            let normalizer = MLX.logSumExp(selectionLogits)
            let selectionLogProbabilities = selectionLogits - normalizer
            selectionTopLogProbability = selectionLogProbabilities.max()
            selectionEntropy = Self.entropy(
                logProbabilities: selectionLogProbabilities
            )
            selectionLogNormalizer = normalizer
        } else {
            selectionTopLogProbability = rawTopLogProbability
            selectionEntropy = rawValidEntropy
            selectionLogNormalizer = nil
        }

        let rawOutputLogNormalizer = MLX.logSumExp(rawOutputLogits)
        let validGenerationMass = MLX.exp(
            rawValidLogNormalizer - rawOutputLogNormalizer
        )
        let padProbability: MLXArray
        if let padTokenId = pendingModelStep.excludedPadTokenId,
           padTokenId >= 0,
           padTokenId < pendingModelStep.modelOutputVocabularySize {
            padProbability = MLX.exp(
                rawOutputLogits[padTokenId] - rawOutputLogNormalizer
            )
        } else {
            padProbability = MLXArray(Float(0))
        }

        let healingCompatibleMass: MLXArray
        if let selectionLogNormalizer {
            healingCompatibleMass = MLX.exp(
                selectionLogNormalizer - rawValidLogNormalizer
            )
        } else {
            healingCompatibleMass = MLXArray(Float(1))
        }

        eval(
            selectedToken,
            selectionTopLogProbability,
            selectionEntropy,
            rawValidLogProbabilities,
            rawValidEntropy,
            rawTopLogProbability,
            rawSecondLogProbability,
            validGenerationMass,
            padProbability,
            healingCompatibleMass
        )

        let selectedTokenId = selectedToken.flattened().item(Int.self)
        let selectedTokenIsInOutput = selectedTokenId >= 0 &&
            selectedTokenId < pendingModelStep.modelOutputVocabularySize
        let rawSelectedLogProbability: Float?
        if selectedTokenIsInOutput {
            rawSelectedLogProbability = Self.sanitizedLogProbability(
                rawValidLogProbabilities[selectedTokenId].item(Float.self)
            )
        } else {
            rawSelectedLogProbability = nil
        }

        let rawTop = Self.sanitizedLogProbability(
            rawTopLogProbability.item(Float.self)
        )
        let rawSecond = validVocabularySize > 1
            ? Self.sanitizedLogProbability(rawSecondLogProbability.item(Float.self))
            : nil
        let selectedRank: Int?
        if !selectedTokenIsInOutput || rawSelectedLogProbability == nil {
            selectedRank = nil
        } else if !pendingModelStep.selectionWasConstrainedByTokenHealing {
            // Deterministic selection over the raw-valid domain is top-ranked
            // by construction; avoid a second vocabulary-wide reduction.
            selectedRank = 1
        } else {
            let selectedLogit = rawValidVocabularyLogits[selectedTokenId]
            let greaterTokenCount = MLX.sum(
                (rawValidVocabularyLogits .> selectedLogit).asType(.int32)
            )
            eval(greaterTokenCount)
            selectedRank = greaterTokenCount.item(Int.self) + 1
        }

        let validMass = Self.clampedProbability(
            validGenerationMass.item(Float.self)
        )
        let padMass = pendingModelStep.excludedPadTokenId == nil
            ? nil
            : Self.clampedProbability(padProbability.item(Float.self))
        let nonTokenMass: Float?
        if let validMass {
            nonTokenMass = Self.clampedProbability(
                1 - validMass - (padMass ?? 0)
            )
        } else {
            nonTokenMass = nil
        }

        let evidence = InferenceTokenModelEvidence(
            selectedTokenId: selectedTokenId,
            rawValidVocabularyTokenLogProbability: rawSelectedLogProbability,
            rawValidVocabularyEntropyNats: Self.sanitizedNonNegative(
                rawValidEntropy.item(Float.self)
            ),
            rawValidVocabularySelectedTokenRank: selectedRank,
            rawValidVocabularySelectedToTopLogitDelta: Self.delta(
                upper: rawTop,
                lower: rawSelectedLogProbability
            ),
            rawValidVocabularyTop1ToTop2LogitMargin: Self.delta(
                upper: rawTop,
                lower: rawSecond
            ),
            rawModelValidGenerationVocabularyProbabilityMass: validMass,
            rawModelNonTokenOutputProbabilityMass: nonTokenMass,
            rawModelPadTokenProbability: padMass,
            healingCompatibleRawProbabilityMass:
                pendingModelStep.selectionWasConstrainedByTokenHealing
                    ? Self.clampedProbability(healingCompatibleMass.item(Float.self))
                    : nil,
            selectionDomainTokenLogProbability: Self.sanitizedLogProbability(
                selectionTopLogProbability.item(Float.self)
            ),
            selectionDomainEntropyNats: Self.sanitizedNonNegative(
                selectionEntropy.item(Float.self)
            ),
            selectionWasConstrainedByTokenHealing:
                pendingModelStep.selectionWasConstrainedByTokenHealing,
            modelOutputVocabularySize: pendingModelStep.modelOutputVocabularySize,
            validGenerationVocabularySize: validVocabularySize,
            excludedPadTokenId: pendingModelStep.excludedPadTokenId,
            generationVocabularyMaskWasApplied:
                pendingModelStep.generationVocabularyMaskWasApplied
        )
        samplesLock.withLock {
            samples.append(evidence)
        }
        self.pendingModelStep = nil
        #endif
    }

    private func appendRuntimeEvidence() {
        let step = pendingModelStep
        let evidence = InferenceTokenModelEvidence(
            selectedTokenId: nil,
            rawValidVocabularyTokenLogProbability: nil,
            rawValidVocabularyEntropyNats: nil,
            rawValidVocabularySelectedTokenRank: nil,
            rawValidVocabularySelectedToTopLogitDelta: nil,
            rawValidVocabularyTop1ToTop2LogitMargin: nil,
            rawModelValidGenerationVocabularyProbabilityMass: nil,
            rawModelNonTokenOutputProbabilityMass: nil,
            rawModelPadTokenProbability: nil,
            healingCompatibleRawProbabilityMass: nil,
            selectionDomainTokenLogProbability: nil,
            selectionDomainEntropyNats: nil,
            selectionWasConstrainedByTokenHealing:
                step?.selectionWasConstrainedByTokenHealing ?? false,
            modelOutputVocabularySize: step?.modelOutputVocabularySize,
            validGenerationVocabularySize: step?.validGenerationVocabularySize,
            excludedPadTokenId: step?.excludedPadTokenId,
            generationVocabularyMaskWasApplied:
                step?.generationVocabularyMaskWasApplied ?? false
        )
        samplesLock.withLock {
            samples.append(evidence)
        }
        pendingModelStep = nil
    }

    func rawValidVocabularyMeanTokenLogProbability(
        range: Range<Int>
    ) -> Float? {
        mean(samples(in: range).map(\.rawValidVocabularyTokenLogProbability))
    }

    func rawValidVocabularyMeanTokenProbability(
        range: Range<Int>
    ) -> Float? {
        mean(samples(in: range).map {
            $0.rawValidVocabularyTokenLogProbability.map { Foundation.exp($0) }
        })
    }

    func rawValidVocabularyPivotTokenProbability(at index: Int) -> Float? {
        sample(at: index)?.rawValidVocabularyTokenLogProbability.map { Foundation.exp($0) }
    }

    func rawValidVocabularyMinimumTokenProbability(
        range: Range<Int>
    ) -> Float? {
        minimum(samples(in: range).map {
            $0.rawValidVocabularyTokenLogProbability.map { Foundation.exp($0) }
        })
    }

    func rawValidVocabularyMeanEntropyNats(range: Range<Int>) -> Float? {
        mean(samples(in: range).map(\.rawValidVocabularyEntropyNats))
    }

    func rawValidVocabularyPivotEntropyNats(at index: Int) -> Float? {
        sample(at: index)?.rawValidVocabularyEntropyNats
    }

    func rawValidVocabularyMaximumEntropyNats(range: Range<Int>) -> Float? {
        maximum(samples(in: range).map(\.rawValidVocabularyEntropyNats))
    }

    func rawValidVocabularyMeanTop1ToTop2LogitMargin(
        range: Range<Int>
    ) -> Float? {
        mean(samples(in: range).map(\.rawValidVocabularyTop1ToTop2LogitMargin))
    }

    func rawValidVocabularyPivotTop1ToTop2LogitMargin(at index: Int) -> Float? {
        sample(at: index)?.rawValidVocabularyTop1ToTop2LogitMargin
    }

    func rawValidVocabularyMaximumSelectedTokenRank(
        range: Range<Int>
    ) -> Int? {
        let values = samples(in: range).map(\.rawValidVocabularySelectedTokenRank)
        guard !values.isEmpty, !values.contains(where: { $0 == nil }) else {
            return nil
        }
        return values.compactMap { $0 }.max()
    }

    func healingCompatibleMeanRawProbabilityMass(range: Range<Int>) -> Float? {
        meanAvailable(samples(in: range).map(\.healingCompatibleRawProbabilityMass))
    }

    func healingCompatiblePivotRawProbabilityMass(at index: Int) -> Float? {
        sample(at: index)?.healingCompatibleRawProbabilityMass
    }

    func selectionDomainMeanTokenProbability(range: Range<Int>) -> Float? {
        mean(samples(in: range).map {
            $0.selectionDomainTokenLogProbability.map { Foundation.exp($0) }
        })
    }

    func rawModelMeanNonTokenOutputProbabilityMass(
        range: Range<Int>
    ) -> Float? {
        mean(samples(in: range).map(\.rawModelNonTokenOutputProbabilityMass))
    }

    func rawModelMeanPadTokenProbability(range: Range<Int>) -> Float? {
        mean(samples(in: range).map(\.rawModelPadTokenProbability))
    }

    func generationVocabularyMaskWasAppliedToAllSamples(
        range: Range<Int>
    ) -> Bool {
        let measured = samples(in: range)
        return !measured.isEmpty && measured.allSatisfy(\.generationVocabularyMaskWasApplied)
    }

    func generationVocabularyFailureCount(range: Range<Int>) -> Int {
        samples(in: range).lazy.filter {
            !$0.generationVocabularyMaskWasApplied
        }.count
    }

    func modelOutputVocabularySize(range: Range<Int>) -> Int? {
        consistentValue(samples(in: range).map(\.modelOutputVocabularySize))
    }

    func validGenerationVocabularySize(range: Range<Int>) -> Int? {
        consistentValue(samples(in: range).map(\.validGenerationVocabularySize))
    }

    func excludedPadTokenId(range: Range<Int>) -> Int? {
        firstAvailableValue(samples(in: range).map(\.excludedPadTokenId))
    }

    func tokenEvidence(at index: Int) -> InferenceTokenModelEvidence? {
        sample(at: index)
    }

    private func sample(at index: Int) -> InferenceTokenModelEvidence? {
        samplesLock.withLock {
            guard index >= 0, index < samples.count else { return nil }
            return samples[index]
        }
    }

    private func samples(in range: Range<Int>) -> ArraySlice<InferenceTokenModelEvidence> {
        let snapshot = samplesLock.withLock { samples }
        let lowerBound = max(0, range.lowerBound)
        let upperBound = min(snapshot.count, range.upperBound)
        guard lowerBound < upperBound else { return [] }
        return snapshot[lowerBound..<upperBound]
    }

    private func mean(_ values: [Float?]) -> Float? {
        guard !values.isEmpty,
              !values.contains(where: { $0 == nil }) else { return nil }
        let measured = values.compactMap { $0 }
        return measured.reduce(0, +) / Float(measured.count)
    }

    /// Healing-compatible mass is intentionally nil on unconstrained samples;
    /// aggregate the constrained subset instead of treating nil as 1 or 0.
    private func meanAvailable(_ values: [Float?]) -> Float? {
        let measured = values.compactMap { $0 }
        guard !measured.isEmpty else { return nil }
        return measured.reduce(0, +) / Float(measured.count)
    }

    private func minimum(_ values: [Float?]) -> Float? {
        guard !values.isEmpty,
              !values.contains(where: { $0 == nil }) else { return nil }
        return values.compactMap { $0 }.min()
    }

    private func maximum(_ values: [Float?]) -> Float? {
        guard !values.isEmpty,
              !values.contains(where: { $0 == nil }) else { return nil }
        return values.compactMap { $0 }.max()
    }

    private func consistentValue(_ values: [Int?]) -> Int? {
        guard !values.isEmpty,
              !values.contains(where: { $0 == nil }) else { return nil }
        let measured = values.compactMap { $0 }
        guard let first = measured.first,
              measured.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private func firstAvailableValue(_ values: [Int?]) -> Int? {
        values.compactMap { $0 }.first
    }

    private static func floatLogits(_ logits: MLXArray) -> MLXArray {
        let flattened = logits.reshaped(-1)
        return flattened.dtype == .bfloat16
            ? flattened.asType(.float32)
            : flattened
    }

    private static func entropy(logProbabilities: MLXArray) -> MLXArray {
        let finiteMask = MLX.isFinite(logProbabilities)
        let safeLogProbabilities = MLX.where(
            finiteMask,
            logProbabilities,
            MLXArray(Float(0))
        )
        let probabilities = MLX.where(
            finiteMask,
            MLX.exp(logProbabilities),
            MLXArray(Float(0))
        )
        return -MLX.sum(probabilities * safeLogProbabilities)
    }

    private static func sanitizedLogProbability(_ value: Float) -> Float? {
        guard value.isFinite else { return nil }
        return min(value, 0)
    }

    private static func sanitizedNonNegative(_ value: Float) -> Float? {
        guard value.isFinite else { return nil }
        return max(0, value)
    }

    private static func clampedProbability(_ value: Float) -> Float? {
        guard value.isFinite else { return nil }
        return min(max(0, value), 1)
    }

    private static func delta(upper: Float?, lower: Float?) -> Float? {
        guard let upper, let lower else { return nil }
        return max(0, upper - lower)
    }
}
