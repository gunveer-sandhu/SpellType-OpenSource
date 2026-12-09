import MLX
import MLXLMCommon

/// Deterministic next-token selector that commits evidence for the exact
/// post-vocabulary, post-healing selection domain.
///
/// The base-model domain is captured independently by
/// `RawValidVocabularyEvidenceProcessor`. No top-p, top-k, min-p, temperature,
/// or random state participates in production autocomplete selection.
final class DeterministicModelEvidenceSampler: LogitSampler, @unchecked Sendable {
    private let evidenceTrace: InferenceLogProbTrace

    var tokenCount: Int { evidenceTrace.tokenCount }
    var logProbTrace: InferenceLogProbTrace { evidenceTrace }

    init(evidenceTrace: InferenceLogProbTrace) {
        self.evidenceTrace = evidenceTrace
    }

    func sample(logits: MLXArray) -> MLXArray {
        let selectedToken = evidenceTrace.forcedTerminationTokenIdForPendingStep
            .map { MLXArray([$0]) }
            ?? MLX.argMax(logits, axis: -1)
        evidenceTrace.completeModelStep(
            selectedToken: selectedToken,
            selectionDomainLogits: logits
        )
        return selectedToken
    }
}
