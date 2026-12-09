import Foundation
import SpellTypeInferenceContracts

struct AutocompleteCandidateQualityEvaluation: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case accepted(String)
        case rejected(AutocompleteCandidateQualityRejectionReason)
    }

    let outcome: Outcome
    let originalText: String
    let inlineText: String
    let evidence: AutocompleteCandidateQualityEvidence
    let evidenceScopeAvailability: String?
    let exactVisibleTokenFactCount: Int
    let exactHealingConstrainedTokenFactCount: Int
    let contextPromptLength: Int?
    let contextDraftLength: Int?
    let prefixAuthorization: AutocompleteCandidatePrefixAuthorization

    var acceptedText: String? {
        guard case .accepted(let text) = outcome else { return nil }
        return text
    }

    var rejectionReason: AutocompleteCandidateQualityRejectionReason? {
        guard case .rejected(let reason) = outcome else { return nil }
        return reason
    }

    var preservesTokenFacts: Bool {
        guard let acceptedText else { return false }
        return AutocompleteUTF8Text.equals(
            acceptedText,
            originalText
        )
    }
}

enum AutocompleteCandidateExtent: Equatable, Sendable {
    /// More cumulative bytes may still arrive from the same logical model
    /// continuation, including a one-ahead request after a budget stop.
    case openModelPrefix
    /// The model proved a terminal boundary for this continuation.
    case completedChunk
}

enum AutocompleteCandidateQualityRule: String, Equatable, Sendable {
    case pathologicalCharacterLoop
    case ambiguousLeadingPunctuation
    case terminalPunctuationJoin
    case terminalNumericJoin
}

struct AutocompleteCandidatePrefixAuthorization: Equatable, Sendable {
    enum Limit: Equatable, Sendable {
        /// The range is absolute within the immutable logical continuation,
        /// not relative to the currently displayed remainder.
        case openRisk(
            rule: AutocompleteCandidateQualityRule,
            unsafeUTF8Range: Range<Int>
        )
        /// The range is absolute within the immutable logical continuation,
        /// not relative to the currently displayed remainder.
        case tainted(
            reason: AutocompleteCandidateQualityRejectionReason,
            unsafeUTF8Range: Range<Int>
        )
    }

    /// Bytes authorized inside `currentUTF8Range`, measured from the start of
    /// the current mutable display remainder.
    let safeUTF8Count: Int
    /// Absolute safe frontier inside the immutable logical continuation.
    let absoluteSafeUTF8Count: Int
    /// Absolute range occupied by the current mutable display remainder.
    let currentUTF8Range: Range<Int>
    /// Total byte count of the immutable logical continuation analyzed.
    let logicalContinuationUTF8Count: Int
    let limit: Limit?

    var isFullyAuthorized: Bool {
        limit == nil
    }
}

struct AutocompleteCandidateQualityContext: Equatable, Sendable {
    let prompt: String
    let currentDraft: String
    let promptUserDraft: String
    let continuationPrefix: String

    init(
        prompt: String,
        currentDraft: String,
        promptUserDraft: String? = nil,
        continuationPrefix: String = ""
    ) {
        self.prompt = prompt
        self.currentDraft = currentDraft
        self.promptUserDraft = promptUserDraft ?? currentDraft
        self.continuationPrefix = continuationPrefix
    }

}

/// Objective common usefulness failures emitted by candidate admission.
enum AutocompleteCandidateQualityRejectionReason: String, Equatable, Sendable {
    case noUsableInlineContinuation
    case repetitiveOutput
    case incoherentBoundaryArtifact
}

enum AutocompleteCandidateQualityEvidence: Equatable, Sendable {
    case unavailable
    case accepted(reason: String)
    case rejected(reason: String)

    var action: String {
        switch self {
        case .unavailable:
            return "unavailable"
        case .accepted:
            return "accepted"
        case .rejected:
            return "rejected"
        }
    }

    var reason: String {
        switch self {
        case .unavailable:
            return "missingFacts"
        case .accepted(let reason), .rejected(let reason):
            return reason
        }
    }
}

/// Performs product-neutral candidate usefulness admission.
///
/// Model probabilities are evidence about a decoding distribution, not a
/// calibrated judgment of autocomplete usefulness. This policy consumes only
/// exact continuation-scoped facts, never runtime aggregates or a universal
/// probability threshold. The facts distinguish generated text from
/// token-healing-constrained text in diagnostics; objective text/context
/// contradictions remain rejectable when distribution facts are unavailable.
enum AutocompleteCandidateQualityPolicy {
    static let diagnosticPolicyName = "contextualCandidateAdmission"

    /// Separates immutable candidate identity from the mutable bytes that are
    /// still visible. Rules always analyze `text` from logical byte zero. The
    /// current range exists only to project that absolute decision back onto
    /// the remaining chunk slots.
    private struct LogicalCandidateProjection {
        let text: String
        let context: AutocompleteCandidateQualityContext?
        let currentUTF8Range: Range<Int>
    }

    private static func logicalCandidateProjection(
        currentText: String,
        context: AutocompleteCandidateQualityContext?
    ) -> LogicalCandidateProjection {
        let continuationPrefix = context?.continuationPrefix ?? ""
        let logicalText = continuationPrefix + currentText
        let currentStart = continuationPrefix.utf8.count
        let originContext = context.map {
            AutocompleteCandidateQualityContext(
                prompt: $0.prompt,
                currentDraft: $0.currentDraft,
                promptUserDraft: $0.promptUserDraft
            )
        }
        return LogicalCandidateProjection(
            text: logicalText,
            context: originContext,
            currentUTF8Range:
                currentStart..<logicalText.utf8.count
        )
    }

    static func evaluateModelContinuation(
        _ text: String,
        facts: InferenceTokenDistributionFacts?,
        context: AutocompleteCandidateQualityContext? = nil,
        extent: AutocompleteCandidateExtent = .completedChunk
    ) -> AutocompleteCandidateQualityEvaluation {
        let evidence = facts.map {
            AutocompleteScopedTokenEvidence.modelContinuation(
                text: text,
                runtimeFacts: $0
            )
        }
        return evaluateModelContinuation(
            text,
            evidence: evidence,
            context: context,
            extent: extent
        )
    }

    static func evaluateModelContinuation(
        _ text: String,
        evidence: AutocompleteScopedTokenEvidence?,
        context: AutocompleteCandidateQualityContext? = nil,
        extent: AutocompleteCandidateExtent = .completedChunk
    ) -> AutocompleteCandidateQualityEvaluation {
        let inlineText = AutocompleteTextUnit.inlineSuggestionPrefix(from: text)
        let evidenceAvailability = evidence.map { $0.availability.rawValue }
        let projection = logicalCandidateProjection(
            currentText: text,
            context: context
        )
        let prefixAuthorization = prefixAuthorization(
            for: text,
            context: context,
            extent: extent
        )

        guard !text.isEmpty,
              text.contains(where: { !$0.isWhitespace }),
              inlineText == text else {
            return rejected(
                .noUsableInlineContinuation,
                originalText: text,
                inlineText: inlineText,
                evidenceReason: evidenceReason(
                    "structuralInlineValidation",
                    evidence: evidence
                ),
                evidence: evidence,
                logicalText: projection.text,
                logicalInlineText:
                    AutocompleteTextUnit.inlineSuggestionPrefix(
                        from: projection.text
                    ),
                context: projection.context,
                prefixAuthorization: prefixAuthorization
            )
        }

        if hasIncoherentBoundaryArtifact(projection.text) {
            return rejected(
                .incoherentBoundaryArtifact,
                originalText: text,
                inlineText: inlineText,
                evidenceReason: evidenceReason(
                    "malformedInlineBoundary",
                    evidence: evidence
                ),
                evidence: evidence,
                logicalText: projection.text,
                logicalInlineText: projection.text,
                context: projection.context,
                prefixAuthorization: prefixAuthorization
            )
        }

        if isPathologicallyRepetitive(projection.text) {
            return rejected(
                .repetitiveOutput,
                originalText: text,
                inlineText: inlineText,
                evidenceReason: evidenceReason(
                    "consecutiveGeneratedLoop",
                    evidence: evidence
                ),
                evidence: evidence,
                logicalText: projection.text,
                logicalInlineText: projection.text,
                context: projection.context,
                prefixAuthorization: prefixAuthorization
            )
        }

        let evidenceSnapshot = evidenceSnapshot(evidence)
        return AutocompleteCandidateQualityEvaluation(
            outcome: .accepted(text),
            originalText: text,
            inlineText: text,
            evidence: acceptedEvidence(
                evidence,
                hasContext: context != nil
            ),
            evidenceScopeAvailability: evidenceAvailability,
            exactVisibleTokenFactCount: evidenceSnapshot.visibleFactCount,
            exactHealingConstrainedTokenFactCount:
                evidenceSnapshot.healingConstrainedFactCount,
            contextPromptLength: context?.prompt.count,
            contextDraftLength: context?.currentDraft.count,
            prefixAuthorization: prefixAuthorization
        )
    }

    /// Computes the largest prefix whose already-produced bytes cannot be
    /// reinterpreted by a later cumulative model byte as one of the existing
    /// candidate-quality artifacts. The fitter maps this byte boundary onto
    /// whole acceptance units; it never learns repetition or punctuation
    /// vocabulary.
    static func prefixAuthorization(
        for text: String,
        context: AutocompleteCandidateQualityContext?,
        extent: AutocompleteCandidateExtent
    ) -> AutocompleteCandidatePrefixAuthorization {
        let projection = logicalCandidateProjection(
            currentText: text,
            context: context
        )
        let absoluteAuthorization = absolutePrefixAuthorization(
            for: projection.text,
            extent: extent
        )
        return project(
            absoluteAuthorization,
            onto: projection.currentUTF8Range
        )
    }

    private static func absolutePrefixAuthorization(
        for text: String,
        extent: AutocompleteCandidateExtent
    ) -> AutocompleteCandidatePrefixAuthorization {
        let fullRange = 0..<text.utf8.count
        guard extent == .openModelPrefix else {
            return AutocompleteCandidatePrefixAuthorization(
                safeUTF8Count: text.utf8.count,
                absoluteSafeUTF8Count: text.utf8.count,
                currentUTF8Range: fullRange,
                logicalContinuationUTF8Count: text.utf8.count,
                limit: nil
            )
        }

        let risks = [
            openPathologicalCharacterLoopRisk(in: text),
            openLeadingPunctuationRisk(in: text),
            openTerminalPunctuationJoinRisk(in: text),
            openTerminalNumericJoinRisk(in: text),
        ].compactMap { $0 }
        guard let earliest = risks.min(by: {
            if $0.startUTF8Offset != $1.startUTF8Offset {
                return $0.startUTF8Offset < $1.startUTF8Offset
            }
            return $0.rule.rawValue < $1.rule.rawValue
        }) else {
            return AutocompleteCandidatePrefixAuthorization(
                safeUTF8Count: text.utf8.count,
                absoluteSafeUTF8Count: text.utf8.count,
                currentUTF8Range: fullRange,
                logicalContinuationUTF8Count: text.utf8.count,
                limit: nil
            )
        }
        return AutocompleteCandidatePrefixAuthorization(
            safeUTF8Count: earliest.startUTF8Offset,
            absoluteSafeUTF8Count: earliest.startUTF8Offset,
            currentUTF8Range: fullRange,
            logicalContinuationUTF8Count: text.utf8.count,
            limit: .openRisk(
                rule: earliest.rule,
                unsafeUTF8Range:
                    earliest.startUTF8Offset..<text.utf8.count
            )
        )
    }

    private static func project(
        _ authorization: AutocompleteCandidatePrefixAuthorization,
        onto currentUTF8Range: Range<Int>
    ) -> AutocompleteCandidatePrefixAuthorization {
        precondition(
            currentUTF8Range.lowerBound >= 0 &&
                currentUTF8Range.upperBound <=
                    authorization.logicalContinuationUTF8Count,
            "Candidate projection must stay inside its logical continuation"
        )
        let projectedSafeCount = max(
            0,
            min(
                currentUTF8Range.count,
                authorization.absoluteSafeUTF8Count -
                    currentUTF8Range.lowerBound
            )
        )
        return AutocompleteCandidatePrefixAuthorization(
            safeUTF8Count: projectedSafeCount,
            absoluteSafeUTF8Count:
                authorization.absoluteSafeUTF8Count,
            currentUTF8Range: currentUTF8Range,
            logicalContinuationUTF8Count:
                authorization.logicalContinuationUTF8Count,
            limit: authorization.limit
        )
    }

    private struct ProgressiveOpenRisk {
        let rule: AutocompleteCandidateQualityRule
        let startUTF8Offset: Int
    }

    private static func openPathologicalCharacterLoopRisk(
        in text: String
    ) -> ProgressiveOpenRisk? {
        pathologicalCharacterLoopUTF8Start(
            in: text,
            acceptsPartialFinalRepetition: true
        ).map {
            ProgressiveOpenRisk(
                rule: .pathologicalCharacterLoop,
                startUTF8Offset: $0
            )
        }
    }

    private static func openLeadingPunctuationRisk(
        in text: String
    ) -> ProgressiveOpenRisk? {
        guard let firstContent = text.firstIndex(where: {
            !$0.isWhitespace
        }) else {
            return nil
        }
        let visible = text[firstContent...]
        guard visible == "." || visible == ".." else {
            return nil
        }
        return ProgressiveOpenRisk(
            rule: .ambiguousLeadingPunctuation,
            startUTF8Offset: text[..<firstContent].utf8.count
        )
    }

    private static func openTerminalPunctuationJoinRisk(
        in text: String
    ) -> ProgressiveOpenRisk? {
        guard let last = text.last,
              last == "," || last == ";" else {
            return nil
        }
        return ProgressiveOpenRisk(
            rule: .terminalPunctuationJoin,
            startUTF8Offset: text.dropLast().utf8.count
        )
    }

    private static func openTerminalNumericJoinRisk(
        in text: String
    ) -> ProgressiveOpenRisk? {
        guard let punctuation = text.last,
              [".", ",", ":", "/", "-"].contains(punctuation),
              text.dropLast().last?.isNumber == true else {
            return nil
        }
        return ProgressiveOpenRisk(
            rule: .terminalNumericJoin,
            startUTF8Offset: text.dropLast().utf8.count
        )
    }

    private static func rejected(
        _ reason: AutocompleteCandidateQualityRejectionReason,
        originalText: String,
        inlineText: String,
        evidenceReason: String,
        evidence: AutocompleteScopedTokenEvidence?,
        logicalText: String,
        logicalInlineText: String,
        context: AutocompleteCandidateQualityContext?,
        prefixAuthorization: AutocompleteCandidatePrefixAuthorization
    ) -> AutocompleteCandidateQualityEvaluation {
        let evidenceSnapshot = evidenceSnapshot(evidence)
        let taintedAuthorization = taintedPrefixAuthorization(
            reason: reason,
            logicalText: logicalText,
            logicalInlineText: logicalInlineText,
            openAuthorization: prefixAuthorization
        )
        return AutocompleteCandidateQualityEvaluation(
            outcome: .rejected(reason),
            originalText: originalText,
            inlineText: inlineText,
            evidence: .rejected(reason: evidenceReason),
            evidenceScopeAvailability: evidence?.availability.rawValue,
            exactVisibleTokenFactCount: evidenceSnapshot.visibleFactCount,
            exactHealingConstrainedTokenFactCount:
                evidenceSnapshot.healingConstrainedFactCount,
            contextPromptLength: context?.prompt.count,
            contextDraftLength: context?.currentDraft.count,
            prefixAuthorization: taintedAuthorization
        )
    }

    private static func taintedPrefixAuthorization(
        reason: AutocompleteCandidateQualityRejectionReason,
        logicalText: String,
        logicalInlineText: String,
        openAuthorization: AutocompleteCandidatePrefixAuthorization
    ) -> AutocompleteCandidatePrefixAuthorization {
        let fallbackStart: Int
        switch openAuthorization.limit {
        case .openRisk(_, let unsafeUTF8Range):
            fallbackStart = unsafeUTF8Range.lowerBound
        case .tainted(_, let unsafeUTF8Range):
            fallbackStart = unsafeUTF8Range.lowerBound
        case nil:
            fallbackStart = 0
        }

        let taintStart: Int
        switch reason {
        case .noUsableInlineContinuation:
            taintStart = min(
                logicalInlineText.utf8.count,
                logicalText.utf8.count
            )

        case .repetitiveOutput:
            taintStart = pathologicalCharacterLoopUTF8Start(
                in: logicalText,
                acceptsPartialFinalRepetition: false
            ) ?? fallbackStart

        case .incoherentBoundaryArtifact:
            taintStart = fallbackStart
        }

        let clampedStart = min(
            max(0, taintStart),
            logicalText.utf8.count
        )
        let absoluteAuthorization =
            AutocompleteCandidatePrefixAuthorization(
            safeUTF8Count: clampedStart,
            absoluteSafeUTF8Count: clampedStart,
            currentUTF8Range: 0..<logicalText.utf8.count,
            logicalContinuationUTF8Count: logicalText.utf8.count,
            limit: .tainted(
                reason: reason,
                unsafeUTF8Range:
                    clampedStart..<logicalText.utf8.count
            )
        )
        return project(
            absoluteAuthorization,
            onto: openAuthorization.currentUTF8Range
        )
    }

    private struct EvidenceSnapshot {
        let visibleFactCount: Int
        let healingConstrainedFactCount: Int
    }

    private static func evidenceSnapshot(
        _ evidence: AutocompleteScopedTokenEvidence?
    ) -> EvidenceSnapshot {
        guard let evidence,
              evidence.hasExactTextScope else {
            return EvidenceSnapshot(
                visibleFactCount: 0,
                healingConstrainedFactCount: 0
            )
        }
        return EvidenceSnapshot(
            visibleFactCount: evidence.visibleTokenFacts.count,
            healingConstrainedFactCount: evidence.visibleTokenFacts.filter(
                \.selectionWasConstrainedByTokenHealing
            ).count
        )
    }

    private static func acceptedEvidence(
        _ evidence: AutocompleteScopedTokenEvidence?,
        hasContext: Bool
    ) -> AutocompleteCandidateQualityEvidence {
        switch evidence {
        case .none:
            return hasContext
                ? .accepted(reason: "contextChecksAppliedWithoutTokenFacts")
                : .unavailable
        case .some(let evidence):
            let contextScope = hasContext ? "withContext" : "withoutContext"
            return .accepted(
                reason: "\(evidence.availability.rawValue):\(contextScope)"
            )
        }
    }

    private static func evidenceReason(
        _ rule: String,
        evidence: AutocompleteScopedTokenEvidence?
    ) -> String {
        "\(rule):\(evidence?.availability.rawValue ?? "missingTokenFacts")"
    }

    private static func hasIncoherentBoundaryArtifact(_ text: String) -> Bool {
        let leadingWhitespaceCount = text.prefix(while: \.isWhitespace).count
        let visible = text.drop(while: \.isWhitespace)
        guard let first = visible.first else { return false }

        if first == "\u{FFFD}" {
            return true
        }

        if leadingWhitespaceCount > 0 {
            if [",", ")", "]", "}"].contains(first) {
                return true
            }
            if first == ".",
               !visible.hasPrefix("...") {
                return true
            }
            if first == "'" || first == "\u{2019}" {
                let lowercased = visible.lowercased()
                if ["'s", "'re", "'ve", "'ll", "'d", "'m", "’s", "’re", "’ve", "’ll", "’d", "’m"]
                    .contains(where: { lowercased.hasPrefix($0) }) {
                    return true
                }
            }
        }

        return first.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark:
                return true
            default:
                return false
            }
        }
    }

    /// Detects a generated loop only when the same contiguous character block
    /// repeats back-to-back. Repeated topics or words elsewhere in natural text
    /// are not treated as a loop.
    private static func isPathologicallyRepetitive(_ text: String) -> Bool {
        pathologicalCharacterLoopUTF8Start(
            in: text,
            acceptsPartialFinalRepetition: false
        ) != nil
    }

    /// Localizes the repetition that crosses the existing pathological-loop
    /// threshold. Open progress may authorize bytes before that repetition,
    /// but not a partial final repetition that can still complete the loop.
    private static func pathologicalCharacterLoopUTF8Start(
        in text: String,
        acceptsPartialFinalRepetition: Bool
    ) -> Int? {
        let originalCharacters = Array(text)
        let characters = originalCharacters.map {
            String($0).lowercased()
        }
        let minimumRepeatedSpanLength = 24
        let maximumBlockLength = min(
            32,
            max(0, characters.count / 2)
        )
        guard maximumBlockLength >= 3 else { return nil }
        var unsafeCharacterOffsets: [Int] = []
        for blockLength in 3...maximumBlockLength {
            let requiredRepetitions = max(
                3,
                (minimumRepeatedSpanLength + blockLength - 1) / blockLength
            )
            let safeRepetitionLength =
                blockLength * (requiredRepetitions - 1)
            guard safeRepetitionLength < characters.count else {
                continue
            }
            for start in 0..<(characters.count - safeRepetitionLength) {
                let block = characters[start..<(start + blockLength)]
                guard originalCharacters[
                    start..<(start + blockLength)
                ].contains(where: {
                    $0.isLetter || $0.isNumber
                }) else {
                    continue
                }
                var matches = true
                for repetition in 1..<(requiredRepetitions - 1) {
                    let lowerBound = start + (repetition * blockLength)
                    let upperBound = lowerBound + blockLength
                    if !characters[lowerBound..<upperBound]
                        .elementsEqual(block) {
                        matches = false
                        break
                    }
                }
                guard matches else { continue }

                let unsafeStart =
                    start + safeRepetitionLength
                let availableCount = min(
                    blockLength,
                    characters.count - unsafeStart
                )
                guard availableCount > 0 else { continue }
                let unsafePrefix = characters[
                    unsafeStart..<(unsafeStart + availableCount)
                ]
                guard unsafePrefix.elementsEqual(
                    block.prefix(availableCount)
                ) else {
                    continue
                }
                if availableCount == blockLength ||
                    acceptsPartialFinalRepetition {
                    unsafeCharacterOffsets.append(unsafeStart)
                }
            }
        }
        guard let earliest = unsafeCharacterOffsets.min() else {
            return nil
        }
        let index = text.index(
            text.startIndex,
            offsetBy: earliest
        )
        return text[..<index].utf8.count
    }
}

@_spi(Validation)
public enum AutocompleteCandidateUsefulnessValidation {
    public static func candidateRejectionReason(
        continuation: String,
        prompt: String,
        currentDraft: String,
        facts: InferenceTokenDistributionFacts? = nil
    ) -> String? {
        AutocompleteCandidateQualityPolicy.evaluateModelContinuation(
            continuation,
            facts: facts,
            context: AutocompleteCandidateQualityContext(
                prompt: prompt,
                currentDraft: currentDraft
            )
        ).rejectionReason?.rawValue
    }

}
