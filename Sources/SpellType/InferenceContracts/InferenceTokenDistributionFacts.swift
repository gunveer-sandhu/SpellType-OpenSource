import Foundation

/// Why the returned inline generation stopped.
public enum InferenceGenerationTermination: String, Sendable, Equatable {
    case stopToken
    case visibleTokenBudget
    case healingReplayLimit
    case modelTokenLimit
    case inlineBoundary
    case producerCancelled
    case streamEnded
}

/// Token selection performed by ModelRuntime. This is provenance, not a
/// usefulness or confidence judgment.
public enum InferenceTokenSelectionMethod: String, Sendable, Equatable {
    case deterministicArgmax
}

/// Authoritative version of the ModelRuntime evidence-domain contract.
/// Runtime diagnostics stamps this value beside emitted facts so a changed
/// model schema cannot be mislabeled by AutoComplete.
public enum InferenceEvidenceSchema {
    public static let currentVersion = "raw-valid-vocabulary-v1"
}

/// Explicit model and selection evidence for one sampled token contribution
/// that remains in the returned continuation.
///
/// Raw-valid-vocabulary fields are measured from OLMo's output logits after
/// excluding output-head rows with no tokenizer token and the proven pad token,
/// but before token healing. Selection-domain fields are measured after the
/// optional healing constraint. Neither domain is calibrated user usefulness.
///
/// UTF-8 offsets are relative to the exact continuation returned beside these
/// facts. Multiple samples may share a range when byte-level detokenization
/// needs several samples before it can emit text.
public struct InferenceVisibleTokenFact: Sendable, Equatable {
    public let sampledTokenIndex: Int
    public let selectedTokenId: Int?
    public let text: String
    public let utf8Offset: Int
    public let utf8Length: Int

    public let rawValidVocabularyTokenProbability: Float?
    public let rawValidVocabularyTokenLogProbability: Float?
    public let rawValidVocabularyEntropyNats: Float?
    public let rawValidVocabularySelectedTokenRank: Int?
    public let rawValidVocabularySelectedToTopLogitDelta: Float?
    public let rawValidVocabularyTop1ToTop2LogitMargin: Float?

    /// Raw-valid-vocabulary probability mass admitted by token healing. Nil for
    /// an unconstrained sample.
    public let healingCompatibleRawProbabilityMass: Float?

    public let selectionDomainTokenProbability: Float?
    public let selectionDomainTokenLogProbability: Float?
    public let selectionDomainEntropyNats: Float?
    public let selectionWasConstrainedByTokenHealing: Bool

    public let rawModelValidGenerationVocabularyProbabilityMass: Float?
    public let rawModelNonTokenOutputProbabilityMass: Float?
    public let rawModelPadTokenProbability: Float?
    public let modelOutputVocabularySize: Int?
    public let validGenerationVocabularySize: Int?
    public let excludedPadTokenId: Int?
    public let generationVocabularyMaskWasApplied: Bool

    public init(
        sampledTokenIndex: Int,
        selectedTokenId: Int? = nil,
        text: String,
        utf8Offset: Int,
        utf8Length: Int,
        rawValidVocabularyTokenProbability: Float? = nil,
        rawValidVocabularyTokenLogProbability: Float? = nil,
        rawValidVocabularyEntropyNats: Float? = nil,
        rawValidVocabularySelectedTokenRank: Int? = nil,
        rawValidVocabularySelectedToTopLogitDelta: Float? = nil,
        rawValidVocabularyTop1ToTop2LogitMargin: Float? = nil,
        healingCompatibleRawProbabilityMass: Float? = nil,
        selectionDomainTokenProbability: Float? = nil,
        selectionDomainTokenLogProbability: Float? = nil,
        selectionDomainEntropyNats: Float? = nil,
        selectionWasConstrainedByTokenHealing: Bool = false,
        rawModelValidGenerationVocabularyProbabilityMass: Float? = nil,
        rawModelNonTokenOutputProbabilityMass: Float? = nil,
        rawModelPadTokenProbability: Float? = nil,
        modelOutputVocabularySize: Int? = nil,
        validGenerationVocabularySize: Int? = nil,
        excludedPadTokenId: Int? = nil,
        generationVocabularyMaskWasApplied: Bool = false
    ) {
        self.sampledTokenIndex = sampledTokenIndex
        self.selectedTokenId = selectedTokenId
        self.text = text
        self.utf8Offset = utf8Offset
        self.utf8Length = utf8Length
        self.rawValidVocabularyTokenProbability = rawValidVocabularyTokenProbability
        self.rawValidVocabularyTokenLogProbability = rawValidVocabularyTokenLogProbability
        self.rawValidVocabularyEntropyNats = rawValidVocabularyEntropyNats
        self.rawValidVocabularySelectedTokenRank = rawValidVocabularySelectedTokenRank
        self.rawValidVocabularySelectedToTopLogitDelta =
            rawValidVocabularySelectedToTopLogitDelta
        self.rawValidVocabularyTop1ToTop2LogitMargin =
            rawValidVocabularyTop1ToTop2LogitMargin
        self.healingCompatibleRawProbabilityMass = healingCompatibleRawProbabilityMass
        self.selectionDomainTokenProbability = selectionDomainTokenProbability
        self.selectionDomainTokenLogProbability = selectionDomainTokenLogProbability
        self.selectionDomainEntropyNats = selectionDomainEntropyNats
        self.selectionWasConstrainedByTokenHealing =
            selectionWasConstrainedByTokenHealing
        self.rawModelValidGenerationVocabularyProbabilityMass =
            rawModelValidGenerationVocabularyProbabilityMass
        self.rawModelNonTokenOutputProbabilityMass = rawModelNonTokenOutputProbabilityMass
        self.rawModelPadTokenProbability = rawModelPadTokenProbability
        self.modelOutputVocabularySize = modelOutputVocabularySize
        self.validGenerationVocabularySize = validGenerationVocabularySize
        self.excludedPadTokenId = excludedPadTokenId
        self.generationVocabularyMaskWasApplied =
            generationVocabularyMaskWasApplied
    }
}

/// Immutable generation evidence and execution facts returned by ModelRuntime.
///
/// Aggregate names state their exact distribution domain. Product policy must
/// derive any text-scoped features from `visibleTokenFacts`; these aggregates
/// are execution diagnostics only and never candidate authorization.
public struct InferenceTokenDistributionFacts: Sendable, Equatable {
    public let selectionMethod: InferenceTokenSelectionMethod
    public let rawValidVocabularyMeanTokenProbability: Float?
    public let rawValidVocabularyMeanTokenLogProbability: Float?
    public let rawValidVocabularyPivotTokenProbability: Float?
    public let rawValidVocabularyMinimumTokenProbability: Float?
    public let rawValidVocabularyMeanEntropyNats: Float?
    public let rawValidVocabularyPivotEntropyNats: Float?
    public let rawValidVocabularyMaximumEntropyNats: Float?
    public let rawValidVocabularyMaximumSelectedTokenRank: Int?
    public let rawValidVocabularyMeanTop1ToTop2LogitMargin: Float?
    public let rawValidVocabularyPivotTop1ToTop2LogitMargin: Float?
    public let healingCompatibleMeanRawProbabilityMass: Float?
    public let healingCompatiblePivotRawProbabilityMass: Float?
    public let selectionDomainMeanTokenProbability: Float?
    public let rawModelMeanNonTokenOutputProbabilityMass: Float?
    public let rawModelMeanPadTokenProbability: Float?
    public let generationVocabularyMaskWasAppliedToAllSamples: Bool
    public let generationVocabularyFailureCount: Int
    public let modelOutputVocabularySize: Int?
    public let validGenerationVocabularySize: Int?
    public let excludedPadTokenId: Int?

    public let generatedTokenCount: Int
    public let healingSkippedTokenCount: Int
    public let healingVisibleConstrainedTokenCount: Int
    public let sampledTokenCount: Int
    public let requestedVisibleTokenBudget: Int?
    public let replayHeadroomTokenLimit: Int
    public let nonReplaySampledTokenCount: Int
    public let returnedVisibleTokenCount: Int
    public let generationTermination: InferenceGenerationTermination?
    public let visibleTokenFacts: [InferenceVisibleTokenFact]

    public init(
        selectionMethod: InferenceTokenSelectionMethod = .deterministicArgmax,
        rawValidVocabularyMeanTokenProbability: Float? = nil,
        rawValidVocabularyMeanTokenLogProbability: Float? = nil,
        rawValidVocabularyPivotTokenProbability: Float? = nil,
        rawValidVocabularyMinimumTokenProbability: Float? = nil,
        rawValidVocabularyMeanEntropyNats: Float? = nil,
        rawValidVocabularyPivotEntropyNats: Float? = nil,
        rawValidVocabularyMaximumEntropyNats: Float? = nil,
        rawValidVocabularyMaximumSelectedTokenRank: Int? = nil,
        rawValidVocabularyMeanTop1ToTop2LogitMargin: Float? = nil,
        rawValidVocabularyPivotTop1ToTop2LogitMargin: Float? = nil,
        healingCompatibleMeanRawProbabilityMass: Float? = nil,
        healingCompatiblePivotRawProbabilityMass: Float? = nil,
        selectionDomainMeanTokenProbability: Float? = nil,
        rawModelMeanNonTokenOutputProbabilityMass: Float? = nil,
        rawModelMeanPadTokenProbability: Float? = nil,
        generationVocabularyMaskWasAppliedToAllSamples: Bool = false,
        generationVocabularyFailureCount: Int = 0,
        modelOutputVocabularySize: Int? = nil,
        validGenerationVocabularySize: Int? = nil,
        excludedPadTokenId: Int? = nil,
        generatedTokenCount: Int,
        healingSkippedTokenCount: Int,
        healingVisibleConstrainedTokenCount: Int,
        sampledTokenCount: Int,
        requestedVisibleTokenBudget: Int? = nil,
        replayHeadroomTokenLimit: Int = 0,
        nonReplaySampledTokenCount: Int? = nil,
        returnedVisibleTokenCount: Int? = nil,
        generationTermination: InferenceGenerationTermination? = nil,
        visibleTokenFacts: [InferenceVisibleTokenFact] = []
    ) {
        self.selectionMethod = selectionMethod
        self.rawValidVocabularyMeanTokenProbability =
            rawValidVocabularyMeanTokenProbability
        self.rawValidVocabularyMeanTokenLogProbability =
            rawValidVocabularyMeanTokenLogProbability
        self.rawValidVocabularyPivotTokenProbability =
            rawValidVocabularyPivotTokenProbability
        self.rawValidVocabularyMinimumTokenProbability =
            rawValidVocabularyMinimumTokenProbability
        self.rawValidVocabularyMeanEntropyNats = rawValidVocabularyMeanEntropyNats
        self.rawValidVocabularyPivotEntropyNats = rawValidVocabularyPivotEntropyNats
        self.rawValidVocabularyMaximumEntropyNats =
            rawValidVocabularyMaximumEntropyNats
        self.rawValidVocabularyMaximumSelectedTokenRank =
            rawValidVocabularyMaximumSelectedTokenRank
        self.rawValidVocabularyMeanTop1ToTop2LogitMargin =
            rawValidVocabularyMeanTop1ToTop2LogitMargin
        self.rawValidVocabularyPivotTop1ToTop2LogitMargin =
            rawValidVocabularyPivotTop1ToTop2LogitMargin
        self.healingCompatibleMeanRawProbabilityMass =
            healingCompatibleMeanRawProbabilityMass
        self.healingCompatiblePivotRawProbabilityMass =
            healingCompatiblePivotRawProbabilityMass
        self.selectionDomainMeanTokenProbability = selectionDomainMeanTokenProbability
        self.rawModelMeanNonTokenOutputProbabilityMass =
            rawModelMeanNonTokenOutputProbabilityMass
        self.rawModelMeanPadTokenProbability = rawModelMeanPadTokenProbability
        self.generationVocabularyMaskWasAppliedToAllSamples =
            generationVocabularyMaskWasAppliedToAllSamples
        self.generationVocabularyFailureCount = generationVocabularyFailureCount
        self.modelOutputVocabularySize = modelOutputVocabularySize
        self.validGenerationVocabularySize = validGenerationVocabularySize
        self.excludedPadTokenId = excludedPadTokenId
        self.generatedTokenCount = generatedTokenCount
        self.healingSkippedTokenCount = healingSkippedTokenCount
        self.healingVisibleConstrainedTokenCount = healingVisibleConstrainedTokenCount
        self.sampledTokenCount = sampledTokenCount
        self.requestedVisibleTokenBudget = requestedVisibleTokenBudget
        self.replayHeadroomTokenLimit = replayHeadroomTokenLimit
        self.nonReplaySampledTokenCount = nonReplaySampledTokenCount
            ?? max(0, generatedTokenCount - healingSkippedTokenCount)
        self.returnedVisibleTokenCount = returnedVisibleTokenCount
            ?? Set(visibleTokenFacts.map(\.sampledTokenIndex)).count
        self.generationTermination = generationTermination
        self.visibleTokenFacts = visibleTokenFacts
    }
}
