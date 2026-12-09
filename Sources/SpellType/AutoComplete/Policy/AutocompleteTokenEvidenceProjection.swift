import Foundation
import SpellTypeInferenceContracts

/// Why exact ordered token evidence is or is not available for the current
/// AutoComplete-owned chunk text. Raw ModelRuntime facts remain untouched.
enum AutocompleteScopedTokenEvidenceAvailability: String, Equatable, Sendable {
    case exactModelContinuation
    case exactLocalProjection
    case unavailableMissingVisibleTokenFacts
    case unavailableAfterCandidateTransformation
    case unavailableAfterNonExactProjection
    case unavailableAfterChunkMerge
    case invalidRuntimeAlignment

    var hasExactTextScope: Bool {
        switch self {
        case .exactModelContinuation, .exactLocalProjection:
            return true
        case .unavailableMissingVisibleTokenFacts,
             .unavailableAfterCandidateTransformation,
             .unavailableAfterNonExactProjection,
             .unavailableAfterChunkMerge,
             .invalidRuntimeAlignment:
            return false
        }
    }

}

/// An AutoComplete-local view over immutable ModelRuntime facts.
///
/// `runtimeFacts` always retains the exact execution counters and termination
/// facts produced by ModelRuntime. `visibleTokenFacts` are the only values
/// clipped and rebased as AutoComplete consumes or restores local chunk text.
/// Multiple raw samples may share an exact UTF-8 range; every contributing fact
/// is preserved and coverage is validated as a union of ranges.
struct AutocompleteScopedTokenEvidence: Equatable, Sendable {
    let runtimeFacts: InferenceTokenDistributionFacts
    let visibleTokenFacts: [InferenceVisibleTokenFact]
    let availability: AutocompleteScopedTokenEvidenceAvailability

    var hasExactTextScope: Bool {
        availability.hasExactTextScope
    }

    var distributionSummary: AutocompleteScopedTokenDistributionSummary? {
        guard hasExactTextScope, !visibleTokenFacts.isEmpty else { return nil }
        return AutocompleteScopedTokenDistributionSummary(visibleTokenFacts: visibleTokenFacts)
    }

    static func exactModelContinuation(
        text: String,
        runtimeFacts: InferenceTokenDistributionFacts
    ) -> AutocompleteScopedTokenEvidence? {
        let visibleFacts = runtimeFacts.visibleTokenFacts
        guard validatesExactCoverage(
            of: text,
            with: visibleFacts
        ) else {
            return nil
        }
        return AutocompleteScopedTokenEvidence(
            runtimeFacts: runtimeFacts,
            visibleTokenFacts: visibleFacts,
            availability: .exactModelContinuation
        )
    }

    /// Preserves ModelRuntime's immutable execution facts even when it could
    /// not provide ordered spans for a nonempty continuation. Only the exact
    /// branch may participate in local projection or ordered-unit policy.
    static func modelContinuation(
        text: String,
        runtimeFacts: InferenceTokenDistributionFacts
    ) -> AutocompleteScopedTokenEvidence {
        if let exact = exactModelContinuation(text: text, runtimeFacts: runtimeFacts) {
            return exact
        }
        return unavailable(
            runtimeFacts: runtimeFacts,
            because: runtimeFacts.visibleTokenFacts.isEmpty
                ? .unavailableMissingVisibleTokenFacts
                : .invalidRuntimeAlignment
        )
    }

    static func unavailable(
        runtimeFacts: InferenceTokenDistributionFacts,
        because availability: AutocompleteScopedTokenEvidenceAvailability
    ) -> AutocompleteScopedTokenEvidence {
        precondition(!availability.hasExactTextScope)
        return AutocompleteScopedTokenEvidence(
            runtimeFacts: runtimeFacts,
            visibleTokenFacts: [],
            availability: availability
        )
    }

    func invalidatingScope(
        because reason: AutocompleteScopedTokenEvidenceAvailability
    ) -> AutocompleteScopedTokenEvidence {
        Self.unavailable(runtimeFacts: runtimeFacts, because: reason)
    }

    static func validatesExactCoverage(
        of text: String,
        with facts: [InferenceVisibleTokenFact]
    ) -> Bool {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty else { return facts.isEmpty }
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(facts.count)
        for fact in facts where fact.utf8Length > 0 {
            let end = fact.utf8Offset + fact.utf8Length
            guard fact.utf8Offset >= 0,
                  fact.utf8Length == fact.text.utf8.count,
                  end <= bytes.count,
                  bytes[fact.utf8Offset..<end].elementsEqual(fact.text.utf8) else {
                return false
            }
            ranges.append(fact.utf8Offset..<end)
        }
        ranges.sort {
            if $0.lowerBound == $1.lowerBound {
                return $0.upperBound < $1.upperBound
            }
            return $0.lowerBound < $1.lowerBound
        }
        var coveredThrough = 0
        for range in ranges {
            guard range.lowerBound <= coveredThrough else { return false }
            coveredThrough = max(coveredThrough, range.upperBound)
            if coveredThrough >= bytes.count { return true }
        }
        return false
    }
}

/// AutoComplete-owned aggregate evidence for the exact current text scope. This
/// is deliberately not an `InferenceTokenDistributionFacts`: it does not claim
/// that local slicing changed how many tokens ModelRuntime sampled.
struct AutocompleteScopedTokenDistributionSummary: Equatable, Sendable {
    let rawValidVocabularyMeanTokenProbability: Float?
    let rawValidVocabularyPivotTokenProbability: Float?
    let rawValidVocabularyMinimumTokenProbability: Float?
    let rawValidVocabularyMeanEntropyNats: Float?
    let rawValidVocabularyPivotEntropyNats: Float?
    let rawValidVocabularyMaximumEntropyNats: Float?
    let visibleHealingConstrainedTokenCount: Int
    let evidenceCount: Int

    var hasDistributionEvidence: Bool {
        rawValidVocabularyMeanTokenProbability != nil ||
            rawValidVocabularyPivotTokenProbability != nil ||
            rawValidVocabularyMinimumTokenProbability != nil ||
            rawValidVocabularyMeanEntropyNats != nil ||
            rawValidVocabularyPivotEntropyNats != nil ||
            rawValidVocabularyMaximumEntropyNats != nil ||
            visibleHealingConstrainedTokenCount > 0
    }

    init(visibleTokenFacts: [InferenceVisibleTokenFact]) {
        let ordered = visibleTokenFacts.sorted { lhs, rhs in
            if lhs.utf8Offset == rhs.utf8Offset {
                return lhs.sampledTokenIndex < rhs.sampledTokenIndex
            }
            return lhs.utf8Offset < rhs.utf8Offset
        }
        let probabilities = ordered.compactMap(\.rawValidVocabularyTokenProbability)
        let entropies = ordered.compactMap(\.rawValidVocabularyEntropyNats)
        rawValidVocabularyMeanTokenProbability = Self.mean(probabilities)
        rawValidVocabularyPivotTokenProbability = ordered.first?
            .rawValidVocabularyTokenProbability
        rawValidVocabularyMinimumTokenProbability = probabilities.min()
        rawValidVocabularyMeanEntropyNats = Self.mean(entropies)
        rawValidVocabularyPivotEntropyNats = ordered.first?
            .rawValidVocabularyEntropyNats
        rawValidVocabularyMaximumEntropyNats = entropies.max()
        visibleHealingConstrainedTokenCount = ordered.filter(
            \.selectionWasConstrainedByTokenHealing
        ).count
        evidenceCount = ordered.count
    }

    private static func mean(_ values: [Float]) -> Float? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Float(values.count)
    }
}

/// Rebases exact ordered facts as AutoComplete moves text between its prompt,
/// live chunks, and reversible-consumption history. Runtime counters are never
/// projected or rewritten.
enum AutocompleteTokenEvidenceProjection {
    static func droppingPrefix(
        _ prefix: String,
        from sourceText: String,
        facts: AutocompleteScopedTokenEvidence?
    ) -> AutocompleteScopedTokenEvidence? {
        guard AutocompleteUTF8Text.hasPrefix(prefix, in: sourceText) else {
            return facts?.invalidatingScope(because: .unavailableAfterNonExactProjection)
        }
        return project(
            sourceText: sourceText,
            utf8Range: prefix.utf8.count..<sourceText.utf8.count,
            facts: facts
        )
    }

    static func keepingPrefix(
        _ prefix: String,
        from sourceText: String,
        facts: AutocompleteScopedTokenEvidence?
    ) -> AutocompleteScopedTokenEvidence? {
        guard AutocompleteUTF8Text.hasPrefix(prefix, in: sourceText) else {
            return facts?.invalidatingScope(because: .unavailableAfterNonExactProjection)
        }
        return project(
            sourceText: sourceText,
            utf8Range: 0..<prefix.utf8.count,
            facts: facts
        )
    }

    static func keepingSuffix(
        _ suffix: String,
        from sourceText: String,
        facts: AutocompleteScopedTokenEvidence?
    ) -> AutocompleteScopedTokenEvidence? {
        guard AutocompleteUTF8Text.hasSuffix(suffix, in: sourceText) else {
            return facts?.invalidatingScope(because: .unavailableAfterNonExactProjection)
        }
        let start = sourceText.utf8.count - suffix.utf8.count
        return project(
            sourceText: sourceText,
            utf8Range: start..<sourceText.utf8.count,
            facts: facts
        )
    }

    static func invalidatingMergedScope(
        _: AutocompleteScopedTokenEvidence?,
        _ rhs: AutocompleteScopedTokenEvidence?
    ) -> AutocompleteScopedTokenEvidence? {
        // A concatenated scope terminates with its right-hand chunk. Only that
        // chunk's immutable runtime facts can describe aggregate termination;
        // left-hand facts would manufacture a false boundary when RHS evidence
        // is absent or came from a different request.
        return rhs?.invalidatingScope(
            because: .unavailableAfterChunkMerge
        )
    }

    private static func project(
        sourceText: String,
        utf8Range: Range<Int>,
        facts: AutocompleteScopedTokenEvidence?
    ) -> AutocompleteScopedTokenEvidence? {
        guard let facts else { return nil }
        guard facts.hasExactTextScope, !facts.visibleTokenFacts.isEmpty else {
            return facts.invalidatingScope(because: .unavailableAfterNonExactProjection)
        }
        let sourceBytes = Array(sourceText.utf8)
        guard utf8Range.lowerBound >= 0,
              utf8Range.upperBound <= sourceBytes.count,
              !utf8Range.isEmpty else {
            return facts.invalidatingScope(because: .unavailableAfterNonExactProjection)
        }

        var projectedFacts: [InferenceVisibleTokenFact] = []
        projectedFacts.reserveCapacity(facts.visibleTokenFacts.count)
        for fact in facts.visibleTokenFacts {
            let factEnd = fact.utf8Offset + fact.utf8Length
            guard fact.utf8Offset >= 0,
                  fact.utf8Length == fact.text.utf8.count,
                  factEnd <= sourceBytes.count,
                  sourceBytes[fact.utf8Offset..<factEnd].elementsEqual(fact.text.utf8) else {
                return facts.invalidatingScope(because: .unavailableAfterNonExactProjection)
            }
            let lowerBound = max(fact.utf8Offset, utf8Range.lowerBound)
            let upperBound = min(factEnd, utf8Range.upperBound)
            guard lowerBound < upperBound else { continue }
            guard let text = String(bytes: sourceBytes[lowerBound..<upperBound], encoding: .utf8) else {
                return facts.invalidatingScope(because: .unavailableAfterNonExactProjection)
            }
            projectedFacts.append(InferenceVisibleTokenFact(
                sampledTokenIndex: fact.sampledTokenIndex,
                selectedTokenId: fact.selectedTokenId,
                text: text,
                utf8Offset: lowerBound - utf8Range.lowerBound,
                utf8Length: upperBound - lowerBound,
                rawValidVocabularyTokenProbability:
                    fact.rawValidVocabularyTokenProbability,
                rawValidVocabularyTokenLogProbability:
                    fact.rawValidVocabularyTokenLogProbability,
                rawValidVocabularyEntropyNats: fact.rawValidVocabularyEntropyNats,
                rawValidVocabularySelectedTokenRank:
                    fact.rawValidVocabularySelectedTokenRank,
                rawValidVocabularySelectedToTopLogitDelta:
                    fact.rawValidVocabularySelectedToTopLogitDelta,
                rawValidVocabularyTop1ToTop2LogitMargin:
                    fact.rawValidVocabularyTop1ToTop2LogitMargin,
                healingCompatibleRawProbabilityMass:
                    fact.healingCompatibleRawProbabilityMass,
                selectionDomainTokenProbability:
                    fact.selectionDomainTokenProbability,
                selectionDomainTokenLogProbability:
                    fact.selectionDomainTokenLogProbability,
                selectionDomainEntropyNats: fact.selectionDomainEntropyNats,
                selectionWasConstrainedByTokenHealing:
                    fact.selectionWasConstrainedByTokenHealing,
                rawModelValidGenerationVocabularyProbabilityMass:
                    fact.rawModelValidGenerationVocabularyProbabilityMass,
                rawModelNonTokenOutputProbabilityMass:
                    fact.rawModelNonTokenOutputProbabilityMass,
                rawModelPadTokenProbability: fact.rawModelPadTokenProbability,
                modelOutputVocabularySize: fact.modelOutputVocabularySize,
                validGenerationVocabularySize: fact.validGenerationVocabularySize,
                excludedPadTokenId: fact.excludedPadTokenId,
                generationVocabularyMaskWasApplied:
                    fact.generationVocabularyMaskWasApplied
            ))
        }

        let projectedText = String(bytes: sourceBytes[utf8Range], encoding: .utf8)
        guard let projectedText,
              !projectedFacts.isEmpty,
              AutocompleteScopedTokenEvidence.validatesExactCoverage(
                  of: projectedText,
                  with: projectedFacts
              ) else {
            return facts.invalidatingScope(because: .unavailableAfterNonExactProjection)
        }

        return AutocompleteScopedTokenEvidence(
            runtimeFacts: facts.runtimeFacts,
            visibleTokenFacts: projectedFacts,
            availability: .exactLocalProjection
        )
    }
}
