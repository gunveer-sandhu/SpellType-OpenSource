import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    mutating func terminateCurrentCandidate(
        _: AutocompleteCandidateTerminalReason,
        with update: AutocompleteSessionUpdate
    ) -> AutocompleteSessionUpdate {
        state = .idle
        return update
    }

    struct DiagnosticRequestID: Equatable, Sendable {
        #if DEBUG
        let value: UInt64

        init(_ value: @autoclosure () -> UInt64) {
            self.value = value()
        }
        #else
        init(_ value: @autoclosure () -> UInt64) {
            _ = value
        }
        #endif
    }

    #if DEBUG
    struct LifecycleTerminalTransition: Sendable {
        let snapshotFields: [String: String]
        let defaultReason: String
        let defaultOutcome: String
    }
    #endif

    enum State: Sendable {
        case idle
        case waitingInitial(WaitingInitial)
        case hiddenInitial(HiddenInitialCandidate)
        case active(ActiveSuggestion)
    }

    enum ProofResult: Equatable, Sendable {
        case failed
        case waitingForFullProof
        case proven
    }

    enum ActiveSurfaceDisplayReadiness: Equatable, Sendable {
        case renderable(SuggestionPlacement)
        case suspended
    }

    enum ActiveSurfaceProofReconciliationResult: Equatable, Sendable {
        case differentSurface(clearSurfaceID: String)
        case staleRevision
        case proofFailed
        case waitingForFullProof
        case writingMismatch
        case proven(ActiveSurfaceProofReconciliation)
    }

    struct ActiveSurfaceProofReconciliation: Equatable, Sendable {
        let displayComparisonBaseline: ActiveSuggestion
        let resolvedSurfaceProof: SuggestionSurfaceState
        let writingMatchDecisions: [AutocompleteSessionDecision]
        let revisionChanged: Bool
        let placementChanged: Bool
        let wasDisplaySuspended: Bool
    }

    struct WaitingInitial: Equatable, Sendable {
        let surfaceID: String
        var revisionId: UInt64
        var draft: String
        var prompt: String
        var promptUserDraft: String
        /// Immutable product-context identity owned by this initial request.
        /// Prompt bytes alone cannot prove that two host conversation
        /// boundaries are the same.
        let requestPromptContextFrameID: String?
        /// SurfaceAdapter observation revision bound to the initial request.
        let requestSurroundingContextObservationRevision: UInt64?
        var promptCapacityFallback:
            WritingPromptCapacityFallback?
        var promptProjectionConstraints: WritingPromptProjectionConstraints
        var generationPolicy: AutocompleteGenerationPolicy
        var placement: SuggestionPlacement?
        var surfaceProof: SuggestionSurfaceState
        var displaySuspendedUntilSurfaceProof: Bool
        let isSilent: Bool
        let request: AutocompleteModelRequest
        let requestPromptPrefix: String
        let requestPromptUserDraft: String
        /// Immutable host draft at request creation. Product prompt drafts may
        /// be projected or capped, so they cannot stand in for surface truth
        /// when raw cumulative model output is evaluated.
        let requestSurfaceDraft: String
        var inFlightProvenPrefix: ProvenInitialPrefix?
    }

    struct HiddenInitialCandidate: Equatable, Sendable {
        let surfaceID: String
        var revisionId: UInt64
        var draft: String
        var prompt: String
        var promptUserDraft: String
        /// Product-context identity that admitted the hidden candidate.
        let promptContextFrameID: String?
        /// SurfaceAdapter observation revision that admitted the candidate.
        let surroundingContextObservationRevision: UInt64?
        var promptCapacityFallback:
            WritingPromptCapacityFallback?
        var promptProjectionConstraints: WritingPromptProjectionConstraints
        var generationPolicy: AutocompleteGenerationPolicy
        var placement: SuggestionPlacement?
        var surfaceProof: SuggestionSurfaceState
        let requestPromptPrefix: String
        let requestPrompt: String
        let requestID: UInt64
        let requestPromptUserDraft: String
        let chunkPromptUserDraft: String
        let chunk: String
        let chunkFacts: AutocompleteScopedTokenEvidence?
        let chunkFactsSource: ModelChunkFactsSource
    }

    struct ActiveSuggestion: Equatable, Sendable {
        /// One ephemeral writing opportunity owns every authorization and
        /// interaction outcome until the candidate is contradicted or retired.
        /// Display IDs may change as the surface advances; this identity does not.
        let opportunityID: AutocompleteOpportunityID
        let originatingRequestID: DiagnosticRequestID
        let surfaceID: String
        var revisionId: UInt64
        var basePrompt: String
        var basePromptPrefix: String
        var basePromptUserDraft: String
        /// Product-context identity that owns this complete opportunity.
        /// It remains fixed across local draft projection and top-up requests.
        let promptContextFrameID: String?
        /// SurfaceAdapter observation revision that owns this opportunity.
        let surroundingContextObservationRevision: UInt64?
        var promptCapacityFallback:
            WritingPromptCapacityFallback?
        var promptProjectionConstraints: WritingPromptProjectionConstraints
        var generationPolicy: AutocompleteGenerationPolicy
        var lastProvenDraft: String
        var pendingAcceptedText: String
        var displayID: UInt64
        var placement: SuggestionPlacement
        var surfaceProof: SuggestionSurfaceState
        var displaySuspendedUntilSurfaceProof: Bool
        var chunk0: String
        var chunk0Facts: AutocompleteScopedTokenEvidence?
        var chunk0FactsSource: ModelChunkFactsSource
        /// Keeps completion authority and the originating initial request in
        /// one state so an in-progress prefix cannot accidentally become a
        /// one-ahead anchor.
        var chunk0ModelState: Chunk0ModelState
        var chunk0TerminalBoundaryProvenByTopUp: Bool
        var chunk1: String?
        var chunk1Facts: AutocompleteScopedTokenEvidence?
        var chunk1FactsSource: ModelChunkFactsSource?
        var chunk1ModelState: Chunk1ModelState
        /// The raw-prefix anchor of the model request that created this
        /// opportunity. Every later top-up prompt must extend it. Deriving the
        /// logical model continuation from that prompt keeps structural checks
        /// complete across consumed chunks without duplicating history when
        /// reversible ghost restoration reissues an earlier top-up anchor.
        let modelContinuationOriginPrompt: String
        /// Display-projected continuation bytes consumed since the immutable
        /// model origin. Candidate quality always analyzes this prefix plus the
        /// current two chunks, then projects its absolute authorization back
        /// onto the mutable remainder.
        var logicalCandidateConsumedPrefix: String
        var latestDisplayPlan: DisplayPlan?
        var renderedDisplayPlan: DisplayPlan?
        var retiredDisplayPlans: [DisplayPlan]
        var furthestOfferedPrompt: String?
        var manuallyConsumedText: String
        var restorableConsumedSegments: [RestorableConsumedSuggestionSegment]
        var localVisibleSuggestionText: String?
        /// Append-only authorization records. Original unit identity and the
        /// decision that admitted it never change; only the consumed prefix is
        /// advanced or restored while the opportunity remains alive.
        var authorizationLedger: [AuthorizedAcceptanceUnit] = []
        var isReconcilingAuthorizationText = false
        var authorizedVisibleSuggestionText: String? {
            didSet {
                guard !isReconcilingAuthorizationText else { return }
                reconcileAuthorizationText(authorizedVisibleSuggestionText)
            }
        }
        var locallyAcceptableDisplayID: UInt64?
        var locallyAcceptableDisplayPlan: DisplayPlan?
        var inFlightAcceptance: InFlightAcceptance?
        var preserveTabCaptureUntilTopUpDisplay: Bool

        var modelAnchorPrompt: String {
            basePrompt + chunk0
        }

        var logicalCandidateText: String {
            logicalCandidateConsumedPrefix +
                chunk0 +
                (chunk1 ?? "")
        }

        var inFlightInitial: InFlightInitialChunk? {
            guard case .inFlightInitial(let initial) =
                chunk0ModelState else {
                return nil
            }
            return initial
        }

        var inFlightTopUp: InFlightTopUp? {
            switch (chunk0ModelState, chunk1ModelState) {
            case (.inFlightTopUp, .inFlightTopUp):
                preconditionFailure(
                    "One top-up request cannot own both autocomplete chunks"
                )
            case (.inFlightTopUp(let topUp), _):
                return topUp
            case (_, .inFlightTopUp(let topUp)):
                return topUp
            default:
                return nil
            }
        }

        var inFlightTopUpSlot: ModelChunkSlot? {
            switch (chunk0ModelState, chunk1ModelState) {
            case (.inFlightTopUp, .inFlightTopUp):
                preconditionFailure(
                    "One top-up request cannot own both autocomplete chunks"
                )
            case (.inFlightTopUp, _):
                return .chunk0
            case (_, .inFlightTopUp):
                return .chunk1
            default:
                return nil
            }
        }

        var chunk0CanAnchorTopUp: Bool {
            chunk0ModelState == .completed
        }

        var exhaustedProgressivePrefixWithoutAnchor: Bool {
            guard chunk0.isEmpty,
                  chunk1 == nil,
                  remainingAuthorizedText.isEmpty,
                  chunk1ModelState == .absent else {
                return false
            }
            return chunk0ModelState ==
                .provenPrefixWithoutCompletedAnchor
        }

        var remainingAuthorizedText: String {
            authorizationLedger.map(\.remainingText).joined()
        }

        var remainingAuthorizedAcceptanceUnits: [String] {
            authorizationLedger.compactMap { unit in
                let remaining = unit.remainingText
                return remaining.isEmpty ? nil : remaining
            }
        }

        var nextAuthorizedAcceptanceUnit: String? {
            authorizationLedger.lazy
                .map(\.remainingText)
                .first { !$0.isEmpty }
        }

        var remainingAuthorizedCharacterCount: Int {
            authorizationLedger.reduce(0) { count, unit in
                count + max(0, unit.originalText.count - unit.consumedPrefix.count)
            }
        }

        var authorizedUnitCount: Int {
            authorizationLedger.count
        }

        var fullyConsumedAuthorizedUnitCount: Int {
            authorizationLedger.lazy.filter(\.isFullyConsumed).count
        }

        mutating func authorizeMatchingVisibleUnits(_ units: [String]) {
            appendAuthorizedUnits(
                units,
                kind: .matchingVisibleInput,
                displayID: displayID
            )
            refreshCompatibilityAuthorizationText()
        }

        mutating func authorizeRenderedUnits(
            _ units: [String],
            displayID: UInt64
        ) -> Bool {
            guard !units.isEmpty,
                  units.allSatisfy({ !$0.isEmpty }) else { return false }
            let remainingUnits = remainingAuthorizedAcceptanceUnits
            if authorizationLedger.isEmpty || remainingUnits.isEmpty {
                appendAuthorizedUnits(
                    units,
                    kind: .renderedDisplay,
                    displayID: displayID
                )
            } else if units.count <= remainingUnits.count,
                      AutocompleteUTF8Text.equals(
                          Array(remainingUnits.prefix(units.count)),
                          units
                      ) {
                // A narrower surface may render only a leading subset of units
                // that were already authorized by an earlier display.
            } else {
                guard units.count >= remainingUnits.count,
                      AutocompleteUTF8Text.equals(
                          Array(units.prefix(remainingUnits.count)),
                          remainingUnits
                      ) else {
                    refreshCompatibilityAuthorizationText()
                    return false
                }
                appendAuthorizedUnits(
                    Array(units.dropFirst(remainingUnits.count)),
                    kind: .renderedDisplay,
                    displayID: displayID
                )
            }
            refreshCompatibilityAuthorizationText()
            return true
        }

        mutating func consumeAuthorizedPrefix(_ text: String) -> Bool {
            guard !text.isEmpty else { return true }
            let currentlyAuthorized = remainingAuthorizedText
            guard AutocompleteUTF8Text.hasPrefix(
                text,
                in: currentlyAuthorized
            ) else {
                return false
            }

            var remaining = text
            for index in authorizationLedger.indices where !remaining.isEmpty {
                let unitRemaining = authorizationLedger[index].remainingText
                guard !unitRemaining.isEmpty else { continue }
                let consumed =
                    remaining.utf8.count < unitRemaining.utf8.count
                    ? remaining
                    : unitRemaining
                guard let nextRemaining =
                        AutocompleteUTF8Text.droppingPrefix(
                            consumed,
                            from: remaining
                        ) else {
                    return false
                }
                authorizationLedger[index].consumedPrefix += consumed
                remaining = nextRemaining
            }
            guard remaining.isEmpty else { return false }
            refreshCompatibilityAuthorizationText()
            return true
        }

        mutating func restoreAuthorizedSuffix(_ text: String) -> Bool {
            guard !text.isEmpty else { return true }
            var remaining = text
            for index in authorizationLedger.indices.reversed() where !remaining.isEmpty {
                let consumedPrefix = authorizationLedger[index].consumedPrefix
                guard !consumedPrefix.isEmpty else { continue }
                if remaining.utf8.count < consumedPrefix.utf8.count {
                    guard let retainedConsumedPrefix =
                            AutocompleteUTF8Text.droppingSuffix(
                                remaining,
                                from: consumedPrefix
                            ) else {
                        return false
                    }
                    authorizationLedger[index].consumedPrefix =
                        retainedConsumedPrefix
                    remaining.removeAll()
                } else {
                    guard let nextRemaining =
                            AutocompleteUTF8Text.droppingSuffix(
                                consumedPrefix,
                                from: remaining
                            ) else {
                        return false
                    }
                    authorizationLedger[index].consumedPrefix = ""
                    remaining = nextRemaining
                }
            }
            guard remaining.isEmpty else { return false }
            refreshCompatibilityAuthorizationText()
            return true
        }

        private mutating func reconcileAuthorizationText(_ proposedText: String?) {
            // This stored string is a compatibility view for older session
            // plumbing. Flat text can never create or repartition ledger
            // units; only exact display-plan units may append authorization.
            _ = proposedText
            refreshCompatibilityAuthorizationText()
        }

        private mutating func appendAuthorizedUnits(
            _ units: [String],
            kind: AuthorizedAcceptanceUnit.Authorization.Kind,
            displayID: UInt64?
        ) {
            guard !units.isEmpty,
                  units.allSatisfy({ !$0.isEmpty }) else { return }
            for unit in units {
                #if DEBUG
                let ordinal = authorizationLedger.count
                authorizationLedger.append(AuthorizedAcceptanceUnit(
                    originalText: unit,
                    sourceIdentity: AuthorizedAcceptanceUnit.SourceIdentity(
                        unitOrdinal: ordinal
                    ),
                    authorization: AuthorizedAcceptanceUnit.Authorization(
                        kind: kind,
                        displayID: displayID
                    ),
                    consumedPrefix: ""
                ))
                #else
                authorizationLedger.append(AuthorizedAcceptanceUnit(
                    originalText: unit,
                    consumedPrefix: ""
                ))
                #endif
            }
        }

        private mutating func refreshCompatibilityAuthorizationText() {
            let remainingText = remainingAuthorizedText
            isReconcilingAuthorizationText = true
            authorizedVisibleSuggestionText = remainingText.isEmpty ? nil : remainingText
            isReconcilingAuthorizationText = false
        }
    }

    struct AuthorizedAcceptanceUnit: Equatable, Sendable {
        struct SourceIdentity: Equatable, Sendable {
            let unitOrdinal: Int
        }

        struct Authorization: Equatable, Sendable {
            enum Kind: String, Equatable, Sendable {
                case matchingVisibleInput
                case renderedDisplay
            }

            let kind: Kind
            let displayID: UInt64?
        }

        let originalText: String
        #if DEBUG
        let sourceIdentity: SourceIdentity
        let authorization: Authorization
        #endif
        var consumedPrefix: String

        var remainingText: String {
            AutocompleteUTF8Text.droppingPrefix(
                consumedPrefix,
                from: originalText
            ) ?? originalText
        }

        var isFullyConsumed: Bool {
            AutocompleteUTF8Text.equals(
                consumedPrefix,
                originalText
            )
        }
    }

    struct ActiveSuggestionDisplayEvaluation: Equatable, Sendable {
        let fittedOutcome: AutocompleteSuggestionFitOutcome
        let visibleKey: AutocompleteVisibleSuggestionKey?
    }

    struct DisplayPlan: Equatable, Sendable {
        let displayID: UInt64
        let surfaceID: String
        let revisionId: UInt64
        let basePrompt: String
        let expectedDraft: String
        let suggestionText: String
        let acceptanceUnits: [String]
        var fittedPlacement: SuggestionPlacement
        let requiredInlineWidth: Double
        var acceptedUnitCount: Int

        func matches(displayID: UInt64, surfaceID: String, revisionId: UInt64) -> Bool {
            self.displayID == displayID && self.surfaceID == surfaceID && self.revisionId == revisionId
        }

        func exactlyMatches(_ renderedPlan: SuggestionDisplayPlan) -> Bool {
            guard matches(
                displayID: renderedPlan.displayID,
                surfaceID: renderedPlan.surfaceID,
                revisionId: renderedPlan.revisionId
            ),
                AutocompleteUTF8Text.equals(
                    expectedDraft,
                    renderedPlan.expectedDraft
                ),
                AutocompleteUTF8Text.equals(
                    suggestionText,
                    renderedPlan.suggestionText
                ),
                AutocompleteUTF8Text.equals(
                    acceptanceUnits,
                    renderedPlan.acceptanceUnits
                ),
                requiredInlineWidth == Double(renderedPlan.requiredInlineWidth),
                acceptedUnitCount >= 0,
                acceptedUnitCount < acceptanceUnits.count else {
                return false
            }
            let token = renderedPlan.nextAcceptanceToken
            return token.displayID == displayID &&
                token.surfaceID == surfaceID &&
                token.revisionId == revisionId &&
                token.nextAcceptedUnitCount == acceptedUnitCount + 1 &&
                AutocompleteUTF8Text.equals(
                    token.textToInject,
                    acceptanceUnits[acceptedUnitCount]
                )
        }

        func acceptedText(through unitCount: Int) -> String? {
            guard unitCount >= 0, unitCount <= acceptanceUnits.count else { return nil }
            return acceptanceUnits.prefix(unitCount).joined()
        }

        static func == (lhs: DisplayPlan, rhs: DisplayPlan) -> Bool {
            lhs.displayID == rhs.displayID &&
                lhs.surfaceID == rhs.surfaceID &&
                lhs.revisionId == rhs.revisionId &&
                AutocompleteUTF8Text.equals(
                    lhs.basePrompt,
                    rhs.basePrompt
                ) &&
                AutocompleteUTF8Text.equals(
                    lhs.expectedDraft,
                    rhs.expectedDraft
                ) &&
                AutocompleteUTF8Text.equals(
                    lhs.suggestionText,
                    rhs.suggestionText
                ) &&
                AutocompleteUTF8Text.equals(
                    lhs.acceptanceUnits,
                    rhs.acceptanceUnits
                ) &&
                lhs.fittedPlacement == rhs.fittedPlacement &&
                lhs.requiredInlineWidth == rhs.requiredInlineWidth &&
                lhs.acceptedUnitCount == rhs.acceptedUnitCount
        }
    }

    struct InFlightAcceptance: Equatable, Sendable {
        let displayPlan: DisplayPlan
        let localVisibleSuggestionText: String?
        let authorizedVisibleSuggestionText: String?
        let surfaceProof: SuggestionSurfaceState
    }

    struct RestorableConsumedSuggestionSegment: Equatable, Sendable {
        var text: String
        let facts: AutocompleteScopedTokenEvidence?
        let factsSource: ModelChunkFactsSource
        let consumptionKind: RestorableConsumptionKind
        let chunkTransition: RestorableChunkTransition
    }

    /// Describes how a consumed prefix crossed a model-chunk ownership
    /// boundary. The transition is attached to the first restored suffix; any
    /// older consumed prefix then prepends within the restored chunk.
    enum RestorableChunkTransition: Equatable, Sendable {
        case prependToCurrentChunk
        case restorePromotedChunk1(
            RestorableSuggestionChunk,
            originalChunk0ModelState: Chunk0ModelState
        )
        case restoreBeforeCompletedSuccessor(
            originalChunk0ModelState: Chunk0ModelState
        )
    }

    enum RestorableConsumptionKind: Equatable, Sendable {
        case tabAcceptance
        case manualGhost
    }

    struct RestorationOutcome: Equatable, Sendable {
        let source: RestorableConsumptionKind
        let invalidatedModelRequestID: UInt64?
    }

    struct RestorableSuggestionChunk: Equatable, Sendable {
        let text: String
        let facts: AutocompleteScopedTokenEvidence?
        let factsSource: ModelChunkFactsSource
    }

    struct ProvenTopUpPrefix: Equatable, Sendable {
        let requestID: UInt64
        let rawText: String
        let admittedText: String?
    }

    struct InFlightTopUp: Equatable, Sendable {
        let request: AutocompleteModelRequest
        let requestSurfaceDraft: String
        let requestPromptUserDraft: String
        var provenPrefix: ProvenTopUpPrefix?
    }

    enum ModelChunkSlot: Equatable, Sendable {
        case chunk0
        case chunk1
    }

    struct ProvenInitialPrefix: Equatable, Sendable {
        let requestID: UInt64
        let rawText: String
        let admission: ProvenInitialPrefixAdmission?
    }

    struct ProvenInitialPrefixAdmission: Equatable, Sendable {
        let prompt: String
        let promptUserDraft: String
        let promptContextFrameID: String?
        let surroundingContextObservationRevision: UInt64?
        let draft: String
        let chunk: NormalizedModelChunk
    }

    struct InFlightInitialChunk: Equatable, Sendable {
        let request: AutocompleteModelRequest
        let requestPromptPrefix: String
        let requestPromptUserDraft: String
        let requestPromptContextFrameID: String?
        let requestSurroundingContextObservationRevision: UInt64?
        let requestSurfaceDraft: String
        var provenPrefix: ProvenInitialPrefix
    }

    enum Chunk0ModelState: Equatable, Sendable {
        case completed
        case inFlightInitial(InFlightInitialChunk)
        case inFlightTopUp(InFlightTopUp)
        case provenPrefixWithoutCompletedAnchor
    }

    enum Chunk1ModelState: Equatable, Sendable {
        case absent
        case completed
        case inFlightTopUp(InFlightTopUp)
        case provenPrefixWithoutCompletedAnchor
    }

    struct DisplayCandidate: Equatable, Sendable {
        let contract: SuggestionDisplayPlan
        let acceptedUnitCount: Int
        let fittedSuggestion: AutocompleteFittedSuggestion
        let fields: [String: String]
    }

    enum DisplayCandidateUnavailableReason: String, Equatable, Sendable {
        case noFittedSuggestion
        case invalidDisplayPlan
    }

    enum DisplayCandidateOutcome: Equatable, Sendable {
        case candidate(DisplayCandidate)
        case unavailable(
            reason: DisplayCandidateUnavailableReason,
            decisions: [AutocompleteSessionDecision]
        )
    }

    enum DisplayResolutionOutcome: Equatable, Sendable {
        case inFlightAcceptance
        case surfaceProofNotRenderable
        case candidateUnavailable(DisplayCandidateUnavailableReason)
        case displayable
    }

    struct DisplayResolution: Equatable, Sendable {
        var display: AutocompleteDisplayUpdate
        var decisions: [AutocompleteSessionDecision]
        let outcome: DisplayResolutionOutcome
    }

    struct AutocompleteTextEdit: Equatable, Sendable {
        let surfaceID: String
        let fromRevisionId: UInt64
        let toRevisionId: UInt64
        let beforeDraft: String
        let afterDraft: String
        let kind: AutocompleteTextEditKind
    }

    enum AutocompleteTextEditKind: Equatable, Sendable {
        case inserted(text: String)
        case deletedBackward(text: String)
        case unknown
    }

    struct NormalizedModelChunk: Equatable, Sendable {
        let text: String
        let facts: AutocompleteScopedTokenEvidence?
        let factsSource: ModelChunkFactsSource
        let quality: AutocompleteCandidateQualityEvaluation
    }

    enum ModelChunkFactsSource: String, Equatable, Sendable {
        case unavailable
        case modelChunk
        case hiddenChunk
        case inheritedFromTypedAheadChunk
        case inheritedFromHiddenChunk
        case inheritedFromAcceptedChunk
        case inheritedFromManualGhost
        case modelProvenPrefix
        case restorationAggregate
    }

    enum ModelChunkQualityResult: Equatable, Sendable {
        case accepted(NormalizedModelChunk)
        case rejected(AutocompleteCandidateQualityEvaluation)
    }

    enum ProgressiveEvidenceHoldReason:
        String,
        Equatable,
        Sendable
    {
        case invalidProvenPrefixInvariant
        case exactScopeLostDuringBoundaryProjection
    }

    enum ProgressiveLifecycleHoldReason:
        String,
        Equatable,
        Sendable
    {
        case silentInitial
        case surfaceDisplayNotReady
        case typedAheadAwaitingMoreBytes
        case boundaryProjectionProducedNoText
        case requestOwnedChunkAwaitingConsumedPrefix
        case requestOwnedChunkNoLongerExtendsPrompt
        case requestOwnedChunkDivergedFromConsumedPrefix
    }

    enum ProgressiveHoldReason: Equatable, Sendable {
        case candidateQuality(
            AutocompleteCandidateQualityRejectionReason
        )
        case openQualityRule(
            AutocompleteCandidateQualityRule
        )
        case evidence(ProgressiveEvidenceHoldReason)
        case fit(AutocompleteSuggestionFitUnavailableReason)
        case lifecycle(ProgressiveLifecycleHoldReason)
    }

    enum InitialChunkReconciliation: Equatable, Sendable {
        case useChunk(NormalizedModelChunk, [AutocompleteSessionDecision])
        case requestLatest(String, [AutocompleteSessionDecision])
    }

    struct InteractionUpdate: Equatable, Sendable {
        let wasHandled: Bool
        let update: AutocompleteSessionUpdate
    }

    struct AcceptanceDelta: Equatable, Sendable {
        let text: String
    }

    struct TextEditUpdate: Equatable, Sendable {
        let wasHandled: Bool
        let update: AutocompleteSessionUpdate
    }
}
