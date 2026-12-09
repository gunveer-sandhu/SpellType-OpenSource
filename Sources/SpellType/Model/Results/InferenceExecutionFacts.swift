import Foundation
import SpellTypeInferenceContracts

struct InferenceExecutionFacts: Sendable, Equatable {
    let continuation: String
    let tokenDistributionFacts: InferenceTokenDistributionFacts
    let tokenHealing: InferenceTokenHealingMetadata?

    static func build(
        evidenceSampler: DeterministicModelEvidenceSampler,
        generatedTokenCount: Int,
        preparedPrompt: InferencePreparedPrompt,
        pureHealingReplayTokenCount: Int,
        visibleHealingConstrainedTokenCount: Int,
        rawContinuation: String,
        tokenTextSegments: [InferenceGeneratedTextSegment],
        sampledTokenIDs: [Int],
        generationBudget: InferenceGenerationBudget,
        generationTermination: InferenceGenerationTermination,
        nonReplaySampledTokenCount: Int,
        healingTrace: TokenHealingConstraintCounter?
    ) -> InferenceExecutionFacts {
        let tokenHealing = tokenHealingMetadata(
            preparedPrompt: preparedPrompt,
            pureReplayTokenCount: pureHealingReplayTokenCount,
            visibleConstrainedTokenCount: visibleHealingConstrainedTokenCount
        )
        let sampledTokenSequenceIsBound =
            sampledTokenIDs.count == generatedTokenCount &&
            evidenceSampler.logProbTrace.matchesSampledTokenIDs(
                sampledTokenIDs
            )
        let projectedContinuation = visibleContinuationProjection(
            rawContinuation: sampledTokenSequenceIsBound
                ? rawContinuation
                : "",
            tokenHealing: tokenHealing
        )
        let candidateVisibleTokenFacts = visibleTokenFacts(
            tokenTextSegments: tokenTextSegments,
            removedPrefixUTF8Count:
                projectedContinuation.removedPrefixUTF8Count,
            projectedContinuation: projectedContinuation.text,
            logProbTrace: evidenceSampler.logProbTrace,
            sampledTokenIDs: sampledTokenIDs,
            healingTrace: healingTrace
        )
        let visibleEvidenceExactlyCoversContinuation =
            projectedContinuation.text.isEmpty ||
            visibleTokenFactsExactlyCover(
                candidateVisibleTokenFacts,
                continuation: projectedContinuation.text
            )
        let continuation = visibleEvidenceExactlyCoversContinuation
            ? projectedContinuation.text
            : ""
        let visibleTokenFacts = visibleEvidenceExactlyCoversContinuation
            ? candidateVisibleTokenFacts
            : []
        let returnedVisibleTokenCount = Set(
            visibleTokenFacts.map(\.sampledTokenIndex)
        ).count
        let tokenDistributionFacts = Self.tokenDistributionFacts(
            logProbTrace: evidenceSampler.logProbTrace,
            generatedTokenCount: generatedTokenCount,
            healingSkip: pureHealingReplayTokenCount,
            visibleHealingConstrainedTokenCount: visibleHealingConstrainedTokenCount,
            sampledTokenCount: evidenceSampler.tokenCount,
            requestedVisibleTokenBudget: generationBudget.visibleTokenLimit,
            replayHeadroomTokenLimit: generationBudget.replayHeadroomTokenLimit,
            nonReplaySampledTokenCount: nonReplaySampledTokenCount,
            returnedVisibleTokenCount: returnedVisibleTokenCount,
            generationTermination: generationTermination,
            visibleTokenFacts: visibleTokenFacts
        )
        return InferenceExecutionFacts(
            continuation: continuation,
            tokenDistributionFacts: tokenDistributionFacts,
            tokenHealing: tokenHealing
        )
    }

    static func tokenHealingMetadata(
        preparedPrompt: InferencePreparedPrompt,
        pureReplayTokenCount: Int,
        visibleConstrainedTokenCount: Int
    ) -> InferenceTokenHealingMetadata? {
        guard preparedPrompt.tokenHealingMode != "none" else { return nil }
        return InferenceTokenHealingMetadata(
            mode: preparedPrompt.tokenHealingMode,
            decodedPrefix: preparedPrompt.healingDecodedPrefix,
            visiblePrefix: preparedPrompt.healingVisiblePrefix,
            rawPrefix: preparedPrompt.healingRawPrefix,
            rolledBackTokens: preparedPrompt.tokenHealingRolledBackTokens,
            retainedPromptTokens: preparedPrompt.promptTokens.count,
            syntheticAnchorTokenCount: preparedPrompt.syntheticAnchorTokenCount,
            pureReplayTokenCount: pureReplayTokenCount,
            visibleConstrainedTokenCount: visibleConstrainedTokenCount
        )
    }

    static func tokenDistributionFacts(
        logProbTrace: InferenceLogProbTrace,
        generatedTokenCount: Int,
        healingSkip: Int,
        visibleHealingConstrainedTokenCount: Int = 0,
        sampledTokenCount: Int? = nil,
        requestedVisibleTokenBudget: Int? = nil,
        replayHeadroomTokenLimit: Int = 0,
        nonReplaySampledTokenCount: Int? = nil,
        returnedVisibleTokenCount: Int? = nil,
        generationTermination: InferenceGenerationTermination? = nil,
        visibleTokenFacts: [InferenceVisibleTokenFact] = []
    ) -> InferenceTokenDistributionFacts {
        let generatedUpperBound = max(0, min(generatedTokenCount, logProbTrace.tokenCount))
        let start = max(0, min(healingSkip, generatedUpperBound))
        let measuredRange = start..<generatedUpperBound
        let fullSampleRange = 0..<logProbTrace.tokenCount

        return InferenceTokenDistributionFacts(
            selectionMethod: .deterministicArgmax,
            rawValidVocabularyMeanTokenProbability:
                logProbTrace.rawValidVocabularyMeanTokenProbability(range: measuredRange),
            rawValidVocabularyMeanTokenLogProbability:
                logProbTrace.rawValidVocabularyMeanTokenLogProbability(range: measuredRange),
            rawValidVocabularyPivotTokenProbability: start < generatedUpperBound
                ? logProbTrace.rawValidVocabularyPivotTokenProbability(at: start)
                : nil,
            rawValidVocabularyMinimumTokenProbability:
                logProbTrace.rawValidVocabularyMinimumTokenProbability(range: measuredRange),
            rawValidVocabularyMeanEntropyNats:
                logProbTrace.rawValidVocabularyMeanEntropyNats(range: measuredRange),
            rawValidVocabularyPivotEntropyNats: start < generatedUpperBound
                ? logProbTrace.rawValidVocabularyPivotEntropyNats(at: start)
                : nil,
            rawValidVocabularyMaximumEntropyNats:
                logProbTrace.rawValidVocabularyMaximumEntropyNats(range: measuredRange),
            rawValidVocabularyMaximumSelectedTokenRank:
                logProbTrace.rawValidVocabularyMaximumSelectedTokenRank(range: measuredRange),
            rawValidVocabularyMeanTop1ToTop2LogitMargin:
                logProbTrace.rawValidVocabularyMeanTop1ToTop2LogitMargin(range: measuredRange),
            rawValidVocabularyPivotTop1ToTop2LogitMargin: start < generatedUpperBound
                ? logProbTrace.rawValidVocabularyPivotTop1ToTop2LogitMargin(at: start)
                : nil,
            healingCompatibleMeanRawProbabilityMass:
                logProbTrace.healingCompatibleMeanRawProbabilityMass(range: measuredRange),
            healingCompatiblePivotRawProbabilityMass: start < generatedUpperBound
                ? logProbTrace.healingCompatiblePivotRawProbabilityMass(at: start)
                : nil,
            selectionDomainMeanTokenProbability:
                logProbTrace.selectionDomainMeanTokenProbability(range: measuredRange),
            rawModelMeanNonTokenOutputProbabilityMass:
                logProbTrace.rawModelMeanNonTokenOutputProbabilityMass(range: measuredRange),
            rawModelMeanPadTokenProbability:
                logProbTrace.rawModelMeanPadTokenProbability(range: measuredRange),
            generationVocabularyMaskWasAppliedToAllSamples:
                logProbTrace.generationVocabularyMaskWasAppliedToAllSamples(
                    range: fullSampleRange
                ),
            generationVocabularyFailureCount:
                logProbTrace.generationVocabularyFailureCount(range: fullSampleRange),
            modelOutputVocabularySize:
                logProbTrace.modelOutputVocabularySize(range: fullSampleRange),
            validGenerationVocabularySize:
                logProbTrace.validGenerationVocabularySize(range: fullSampleRange),
            excludedPadTokenId:
                logProbTrace.excludedPadTokenId(range: fullSampleRange),
            generatedTokenCount: generatedTokenCount,
            healingSkippedTokenCount: healingSkip,
            healingVisibleConstrainedTokenCount: visibleHealingConstrainedTokenCount,
            sampledTokenCount: sampledTokenCount ?? logProbTrace.tokenCount,
            requestedVisibleTokenBudget: requestedVisibleTokenBudget,
            replayHeadroomTokenLimit: replayHeadroomTokenLimit,
            nonReplaySampledTokenCount: nonReplaySampledTokenCount,
            returnedVisibleTokenCount: returnedVisibleTokenCount,
            generationTermination: generationTermination,
            visibleTokenFacts: visibleTokenFacts
        )
    }

    private struct VisibleContinuationProjection {
        let text: String
        let removedPrefixUTF8Count: Int
    }

    /// Builds evidence only when every UTF-8 byte in the projected prefix is
    /// covered by cumulative sampled-token facts. Generation is still active,
    /// so termination is deliberately unknown.
    static func provenPrefixProgress(
        logProbTrace: InferenceLogProbTrace,
        rawPrefix: String,
        sampledTokenCount: Int,
        sampledTokenIDs: [Int],
        nonReplaySampledTokenCount: Int,
        tokenTextSegments: [InferenceGeneratedTextSegment],
        preparedPrompt: InferencePreparedPrompt,
        generationBudget: InferenceGenerationBudget,
        healingTrace: TokenHealingConstraintCounter?
    ) -> InferenceProvenPrefixProgress? {
        guard sampledTokenCount > 0,
              sampledTokenIDs.count == sampledTokenCount,
              logProbTrace.tokenCount == sampledTokenCount,
              logProbTrace.matchesSampledTokenIDs(sampledTokenIDs) else {
            return nil
        }
        let healingCounts = healingTrace?.counts(upTo: sampledTokenCount)
            ?? (pureReplay: 0, visibleConstrained: 0)
        let tokenHealing = tokenHealingMetadata(
            preparedPrompt: preparedPrompt,
            pureReplayTokenCount: healingCounts.pureReplay,
            visibleConstrainedTokenCount:
                healingCounts.visibleConstrained
        )
        let projection = visibleContinuationProjection(
            rawContinuation: rawPrefix,
            tokenHealing: tokenHealing
        )
        guard !projection.text.isEmpty else { return nil }

        let visibleTokenFacts = visibleTokenFacts(
            tokenTextSegments: tokenTextSegments,
            removedPrefixUTF8Count:
                projection.removedPrefixUTF8Count,
            projectedContinuation: projection.text,
            logProbTrace: logProbTrace,
            sampledTokenIDs: sampledTokenIDs,
            healingTrace: healingTrace
        )
        guard visibleTokenFactsExactlyCover(
            visibleTokenFacts,
            continuation: projection.text
        ), visibleTokenFacts.allSatisfy({
            $0.sampledTokenIndex >= 0 &&
                $0.sampledTokenIndex < sampledTokenCount
        }) else {
            return nil
        }

        let returnedVisibleTokenCount = Set(
            visibleTokenFacts.map(\.sampledTokenIndex)
        ).count
        let distributionFacts = tokenDistributionFacts(
            logProbTrace: logProbTrace,
            generatedTokenCount: sampledTokenCount,
            healingSkip: healingCounts.pureReplay,
            visibleHealingConstrainedTokenCount:
                healingCounts.visibleConstrained,
            sampledTokenCount: sampledTokenCount,
            requestedVisibleTokenBudget:
                generationBudget.visibleTokenLimit,
            replayHeadroomTokenLimit:
                generationBudget.replayHeadroomTokenLimit,
            nonReplaySampledTokenCount:
                nonReplaySampledTokenCount,
            returnedVisibleTokenCount: returnedVisibleTokenCount,
            generationTermination: nil,
            visibleTokenFacts: visibleTokenFacts
        )
        guard distributionFacts.generationTermination == nil else {
            return nil
        }
        return InferenceProvenPrefixProgress(
            visiblePrefix: projection.text,
            sampledTokenCount: sampledTokenCount,
            tokenDistributionFacts: distributionFacts
        )
    }

    private static func visibleContinuationProjection(
        rawContinuation: String,
        tokenHealing: InferenceTokenHealingMetadata?
    ) -> VisibleContinuationProjection {
        guard let tokenHealing else {
            return VisibleContinuationProjection(
                text: rawContinuation,
                removedPrefixUTF8Count: 0
            )
        }

        if let visiblePrefix = tokenHealing.visiblePrefix,
           !visiblePrefix.isEmpty,
           let visibleSuffix = exactUTF8Suffix(
               of: rawContinuation,
               after: visiblePrefix
           ) {
            return VisibleContinuationProjection(
                text: visibleSuffix,
                removedPrefixUTF8Count: visiblePrefix.utf8.count
            )
        }

        if let decodedPrefix = tokenHealing.decodedPrefix,
           !decodedPrefix.isEmpty,
           let visibleSuffix = exactUTF8Suffix(
               of: rawContinuation,
               after: decodedPrefix
           ) {
            return VisibleContinuationProjection(
                text: visibleSuffix,
                removedPrefixUTF8Count: decodedPrefix.utf8.count
            )
        }

        // A constrained healing sequence that cannot prove it replayed the typed
        // prefix is unsafe to expose. Preserve the raw text for diagnostics but
        // return no candidate rather than leaking replay or mismatched text.
        return VisibleContinuationProjection(
            text: "",
            removedPrefixUTF8Count: rawContinuation.utf8.count
        )
    }

    private static func visibleTokenFacts(
        tokenTextSegments: [InferenceGeneratedTextSegment],
        removedPrefixUTF8Count: Int,
        projectedContinuation: String,
        logProbTrace: InferenceLogProbTrace,
        sampledTokenIDs: [Int],
        healingTrace: TokenHealingConstraintCounter?
    ) -> [InferenceVisibleTokenFact] {
        guard !projectedContinuation.isEmpty else { return [] }

        var remainingUTF8BytesToRemove = max(0, removedPrefixUTF8Count)
        var projectedSegments: [(text: String, sampledTokenIndices: [Int])] = []
        projectedSegments.reserveCapacity(tokenTextSegments.count)

        for segment in tokenTextSegments {
            var visibleSegment = segment.text
            if remainingUTF8BytesToRemove > 0, !visibleSegment.isEmpty {
                let removedFromSegment = min(
                    remainingUTF8BytesToRemove,
                    visibleSegment.utf8.count
                )
                let suffixBytes = Array(
                    visibleSegment.utf8.dropFirst(removedFromSegment)
                )
                guard let strictSuffix = String(
                    bytes: suffixBytes,
                    encoding: .utf8
                ) else {
                    return []
                }
                visibleSegment = strictSuffix
                remainingUTF8BytesToRemove -= removedFromSegment
            }

            guard !visibleSegment.isEmpty else { continue }
            projectedSegments.append((
                text: visibleSegment,
                sampledTokenIndices: segment.sampledTokenIndices
            ))
        }

        guard remainingUTF8BytesToRemove == 0,
              projectedSegments.map(\.text).joined().utf8.elementsEqual(
                projectedContinuation.utf8
              ) else {
            return []
        }

        var utf8Offset = 0
        var facts: [InferenceVisibleTokenFact] = []
        for segment in projectedSegments {
            let utf8Length = segment.text.utf8.count
            let contributingIndices = segment.sampledTokenIndices.filter { sampledTokenIndex in
                let sampleKind = healingTrace?.sampleKind(at: sampledTokenIndex)
                    ?? .visibleUnconstrained
                return sampleKind != .pureReplay
            }
            guard !contributingIndices.isEmpty else { return [] }

            for sampledTokenIndex in contributingIndices {
                guard sampledTokenIndex >= 0,
                      sampledTokenIndex < sampledTokenIDs.count else {
                    return []
                }
                let sampleKind = healingTrace?.sampleKind(at: sampledTokenIndex)
                    ?? .visibleUnconstrained
                let evidence = logProbTrace.tokenEvidence(at: sampledTokenIndex)
                guard evidence?.selectedTokenId ==
                        sampledTokenIDs[sampledTokenIndex] else {
                    return []
                }
                let rawLogProbability = evidence?.rawValidVocabularyTokenLogProbability
                let rawEntropy = evidence?.rawValidVocabularyEntropyNats
                facts.append(InferenceVisibleTokenFact(
                    sampledTokenIndex: sampledTokenIndex,
                    selectedTokenId: evidence?.selectedTokenId,
                    text: segment.text,
                    utf8Offset: utf8Offset,
                    utf8Length: utf8Length,
                    rawValidVocabularyTokenProbability:
                        rawLogProbability.map { Foundation.exp($0) },
                    rawValidVocabularyTokenLogProbability: rawLogProbability,
                    rawValidVocabularyEntropyNats: rawEntropy,
                    rawValidVocabularySelectedTokenRank:
                        evidence?.rawValidVocabularySelectedTokenRank,
                    rawValidVocabularySelectedToTopLogitDelta:
                        evidence?.rawValidVocabularySelectedToTopLogitDelta,
                    rawValidVocabularyTop1ToTop2LogitMargin:
                        evidence?.rawValidVocabularyTop1ToTop2LogitMargin,
                    healingCompatibleRawProbabilityMass:
                        evidence?.healingCompatibleRawProbabilityMass,
                    selectionDomainTokenProbability:
                        evidence?.selectionDomainTokenLogProbability.map { Foundation.exp($0) },
                    selectionDomainTokenLogProbability:
                        evidence?.selectionDomainTokenLogProbability,
                    selectionDomainEntropyNats:
                        evidence?.selectionDomainEntropyNats,
                    selectionWasConstrainedByTokenHealing:
                        evidence?.selectionWasConstrainedByTokenHealing
                            ?? (sampleKind == .visibleConstrained),
                    rawModelValidGenerationVocabularyProbabilityMass:
                        evidence?.rawModelValidGenerationVocabularyProbabilityMass,
                    rawModelNonTokenOutputProbabilityMass:
                        evidence?.rawModelNonTokenOutputProbabilityMass,
                    rawModelPadTokenProbability:
                        evidence?.rawModelPadTokenProbability,
                    modelOutputVocabularySize:
                        evidence?.modelOutputVocabularySize,
                    validGenerationVocabularySize:
                        evidence?.validGenerationVocabularySize,
                    excludedPadTokenId: evidence?.excludedPadTokenId,
                    generationVocabularyMaskWasApplied:
                        evidence?.generationVocabularyMaskWasApplied ?? false
                ))
            }
            utf8Offset += utf8Length
        }
        return facts
    }

    private static func visibleTokenFactsExactlyCover(
        _ facts: [InferenceVisibleTokenFact],
        continuation: String
    ) -> Bool {
        guard !facts.isEmpty else { return false }

        var coveredText = ""
        var nextUTF8Offset = 0
        var previousRange: (
            offset: Int,
            length: Int,
            text: String
        )?
        for fact in facts {
            let range = (
                offset: fact.utf8Offset,
                length: fact.utf8Length,
                text: fact.text
            )
            if let previousRange,
               previousRange.offset == range.offset,
               previousRange.length == range.length,
               previousRange.text.utf8.elementsEqual(range.text.utf8) {
                continue
            }
            guard range.offset == nextUTF8Offset,
                  range.length == range.text.utf8.count,
                  range.length > 0 else {
                return false
            }
            coveredText += range.text
            nextUTF8Offset += range.length
            previousRange = range
        }
        return coveredText.utf8.elementsEqual(continuation.utf8) &&
            nextUTF8Offset == continuation.utf8.count
    }

    private static func exactUTF8Suffix(
        of text: String,
        after prefix: String
    ) -> String? {
        guard text.utf8.starts(with: prefix.utf8) else { return nil }
        return String(
            bytes: text.utf8.dropFirst(prefix.utf8.count),
            encoding: .utf8
        )
    }
}
