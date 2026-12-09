import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    private enum InitialProgressEvaluation {
        case held(
            ProvenInitialPrefix?,
            ProgressiveHoldReason
        )
        case restart(reason: String, decisions: [AutocompleteSessionDecision])
        case candidate(
            NormalizedModelChunk,
            ProvenInitialPrefix,
            [AutocompleteSessionDecision]
        )
    }

    private enum InFlightChunkReconciliation {
        case candidate(NormalizedModelChunk?)
        case awaitingConsumedPrefix
        case incompatible
    }

    private func progressiveHoldFields(
        _ reason: ProgressiveHoldReason
    ) -> [String: String] {
        switch reason {
        case .candidateQuality(let rejectionReason):
            return [
                "hold.source": "candidateQuality",
                "hold.reason": rejectionReason.rawValue,
                "reason": rejectionReason.rawValue,
            ]
        case .openQualityRule(let rule):
            return [
                "hold.source": "openQualityRule",
                "hold.reason": rule.rawValue,
                "reason": rule.rawValue,
            ]
        case .evidence(let evidenceReason):
            return [
                "hold.source": "modelEvidence",
                "hold.reason": evidenceReason.rawValue,
                "reason": evidenceReason.rawValue,
            ]
        case .fit(let fitReason):
            return [
                "hold.source": "suggestionFit",
                "hold.reason": fitReason.rawValue,
                "reason": fitReason.rawValue,
            ]
        case .lifecycle(let lifecycleReason):
            return [
                "hold.source": "sessionLifecycle",
                "hold.reason": lifecycleReason.rawValue,
                "reason": lifecycleReason.rawValue,
            ]
        }
    }

    private func progressiveFitHoldReason(
        fittedOutcome: AutocompleteSuggestionFitOutcome,
        quality: AutocompleteCandidateQualityEvaluation
    ) -> ProgressiveHoldReason? {
        guard case .unavailable(let unavailable) =
                fittedOutcome else {
            return nil
        }
        if unavailable.reason == .progressiveSafetyLimit,
           case .openRisk(let rule, _) =
                quality.prefixAuthorization.limit {
            return .openQualityRule(rule)
        }
        return .fit(unavailable.reason)
    }

    /// Exact progressive prefix facts can reveal complete initial acceptance
    /// units and extend the single one-ahead top-up. The session remains
    /// interested for the whole initial request so the completed chunk can be
    /// reconciled into the same chunk0.
    public func shouldObserveModelProgress(requestID: UInt64) -> Bool {
        switch state {
        case .waitingInitial(let waiting):
            return waiting.request.id == requestID

        case .active(let active):
            return active.inFlightInitial?.request.id == requestID ||
                active.inFlightTopUp?.request.id == requestID

        case .idle, .hiddenInitial:
            return false
        }
    }

    /// Admits only exact, cumulative prefixes. An initial prefix becomes active
    /// only after the fitter proves at least one complete acceptance unit; the
    /// original request remains in flight and is never reclassified as a top-up.
    public mutating func receive(
        _ progress: AutocompleteProvenModelPrefix
    ) -> AutocompleteSessionUpdate {
        if case .active(var active) = state {
            if active.inFlightInitial?.request.id == progress.requestID {
                return receiveActiveInitialProgress(
                    progress,
                    active: &active
                )
            }
            return receiveActiveTopUpProgress(
                progress,
                active: &active
            )
        }
        guard case .waitingInitial(var waiting) = state,
              waiting.request.id == progress.requestID else {
            return .unchanged
        }
        guard waiting.request.surroundingContextObservationRevision ==
                waiting.requestSurroundingContextObservationRevision else {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: .clearHard
            )
        }

        let typedAhead = initialRequestTypedAhead(waiting)
        if !typedAhead.isEmpty,
           !progress.generatedPrefix.isEmpty,
           !progressPrefixIsCompatible(
               progress.generatedPrefix,
               typedAhead: typedAhead,
               after: waiting.request.prompt
           ) {
            return restartWaitingInitial(
                waiting,
                reason: "typedAheadDivergedFromProgressivePrefix",
                modelSchedulingPolicy: .replaceActiveRequest,
                cancellationCachePolicy: .preserveCache,
                decisions: [
                    decision(
                        "model.initialRequestReanchored",
                        fields: [
                            "reason": "typedAheadDivergedFromProgressivePrefix",
                            "typedAheadLength": String(typedAhead.count),
                            "generatedPrefixLength":
                                String(progress.generatedPrefix.count),
                            "sampledTokenCount":
                                String(progress.sampledTokenCount),
                            "previousRequestID":
                                String(waiting.request.id),
                        ]
                    ),
                ]
            )
        }

        guard let evaluation = evaluateInitialProgress(
            progress,
            waiting: waiting
        ) else {
            return .unchanged
        }

        switch evaluation {
        case .held(let provenPrefix, let holdReason):
            if let provenPrefix {
                waiting.inFlightProvenPrefix = provenPrefix
            }
            state = .waitingInitial(waiting)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: waiting.surfaceProof,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "model.initialPrefixHeld",
                        fields:
                            progressiveHoldFields(
                                holdReason
                            ).merging([
                                "sampledTokenCount":
                                    String(
                                        progress.sampledTokenCount
                                    ),
                                "generatedPrefixLength":
                                    String(
                                        progress
                                            .generatedPrefix
                                            .count
                                    ),
                            ]) { current, _ in current }
                    ),
                ]
            )

        case .restart(let reason, let decisions):
            return restartWaitingInitial(
                waiting,
                reason: reason,
                modelSchedulingPolicy: .replaceActiveRequest,
                cancellationCachePolicy: .preserveCache,
                decisions: decisions
            )

        case .candidate(
            let displayChunk,
            let provenPrefix,
            let decisions
        ):
            guard !waiting.isSilent,
                  let placement = waiting.placement,
                  waiting.surfaceProof.canInject else {
                waiting.inFlightProvenPrefix = provenPrefix
                state = .waitingInitial(waiting)
                return AutocompleteSessionUpdate(
                    display: .unchanged,
                    surfaceProof: waiting.surfaceProof,
                    requiredReadScope: .surfaceOnly,
                    decisions: [
                        decision(
                            "model.initialPrefixHeld",
                            fields:
                                progressiveHoldFields(
                                    .lifecycle(
                                        .surfaceDisplayNotReady
                                    )
                                ).merging([
                                    "sampledTokenCount":
                                        String(
                                            progress
                                                .sampledTokenCount
                                        ),
                                    "generatedPrefixLength":
                                        String(
                                            progress
                                                .generatedPrefix
                                                .count
                                        ),
                                ]) { current, _ in current }
                        ),
                    ]
                )
            }
            let active = initialActiveSuggestion(
                waiting: waiting,
                displayChunk: displayChunk,
                placement: placement,
                inFlightInitial: InFlightInitialChunk(
                    request: waiting.request,
                    requestPromptPrefix:
                        waiting.requestPromptPrefix,
                    requestPromptUserDraft:
                        waiting.requestPromptUserDraft,
                    requestPromptContextFrameID:
                        waiting.requestPromptContextFrameID,
                    requestSurroundingContextObservationRevision:
                        waiting
                            .requestSurroundingContextObservationRevision,
                    requestSurfaceDraft:
                        waiting.requestSurfaceDraft,
                    provenPrefix: provenPrefix
                )
            )
            let fittedOutcome = displayableSuggestion(from: active)
            guard case .fitted = fittedOutcome else {
                waiting.inFlightProvenPrefix = provenPrefix
                state = .waitingInitial(waiting)
                let holdReason =
                    progressiveFitHoldReason(
                        fittedOutcome: fittedOutcome,
                        quality: displayChunk.quality
                    ) ?? .fit(.noFirstAcceptanceUnit)
                return AutocompleteSessionUpdate(
                    display: .unchanged,
                    surfaceProof: waiting.surfaceProof,
                    requiredReadScope: .surfaceOnly,
                    decisions: [
                        decision(
                            "model.initialPrefixHeld",
                            fields:
                                progressiveHoldFields(
                                    holdReason
                                ).merging([
                                    "sampledTokenCount":
                                        String(
                                            progress
                                                .sampledTokenCount
                                        ),
                                    "generatedPrefixLength":
                                        String(
                                            progress
                                                .generatedPrefix
                                                .count
                                        ),
                                ]) { current, _ in current }
                        ),
                    ]
                )
            }
            return finish(
                active,
                fittedOutcome: fittedOutcome,
                decisions: opportunityStartedDecisions(active: active) + [
                    decision(
                        "model.initialPrefixAdmitted",
                        fields: [
                            "sampledTokenCount":
                                String(progress.sampledTokenCount),
                            "generatedPrefixLength":
                                String(progress.generatedPrefix.count),
                            "admittedPrefixLength":
                                String(displayChunk.text.count),
                        ].merging(
                            candidateQualityFields(displayChunk.quality)
                        ) { current, _ in current }
                    ),
                ] + decisions
            )
        }
    }

    private func evaluateInitialProgress(
        _ progress: AutocompleteProvenModelPrefix,
        waiting: WaitingInitial
    ) -> InitialProgressEvaluation? {
        guard !progress.generatedPrefix.isEmpty else {
            return nil
        }
        if let previous = waiting.inFlightProvenPrefix {
            guard previous.requestID == progress.requestID,
                  AutocompleteUTF8Text.hasPrefix(
                      previous.rawText,
                      in: progress.generatedPrefix
                  ),
                  !AutocompleteUTF8Text.equals(
                      progress.generatedPrefix,
                      previous.rawText
                  ) else {
                return nil
            }
        }

        let heldPrefix = ProvenInitialPrefix(
            requestID: progress.requestID,
            rawText: progress.generatedPrefix,
            admission: waiting.inFlightProvenPrefix?.admission
        )
        let facts = progress.facts
        guard facts.generationTermination == nil,
              facts.generatedTokenCount == progress.sampledTokenCount,
              facts.sampledTokenCount == progress.sampledTokenCount,
              let exactEvidence =
                AutocompleteScopedTokenEvidence.exactModelContinuation(
                    text: progress.generatedPrefix,
                    runtimeFacts: facts
                ) else {
            return .held(
                nil,
                .evidence(.invalidProvenPrefixInvariant)
            )
        }
        guard AutocompleteUTF8Text.hasPrefix(
            waiting.requestPromptUserDraft,
            in: waiting.promptUserDraft
        ) else {
            return .restart(
                reason:
                    "latestPromptUserDraftNoLongerExtendsRequestPromptUserDraft",
                decisions: [
                    decision(
                        "model.initialRequestReanchored",
                        fields: [
                            "reason":
                                "latestPromptUserDraftNoLongerExtendsRequestPromptUserDraft",
                            "previousRequestID":
                                String(waiting.request.id),
                        ]
                    ),
                ]
            )
        }

        let evaluatedPrefix = evaluateModelChunk(
            text: progress.generatedPrefix,
            evidence: exactEvidence,
            qualityContext: AutocompleteCandidateQualityContext(
                prompt: waiting.request.prompt,
                currentDraft: waiting.requestSurfaceDraft,
                promptUserDraft: waiting.requestPromptUserDraft
            ),
            factsSource: .modelProvenPrefix,
            candidateExtent: .openModelPrefix
        )
        let acceptedPrefix: NormalizedModelChunk
        switch evaluatedPrefix {
        case .accepted(let value):
            acceptedPrefix = value
        case .rejected(let quality):
            return .held(
                heldPrefix,
                .candidateQuality(
                    quality.rejectionReason ??
                        .noUsableInlineContinuation
                )
            )
        }
        guard !waiting.isSilent else {
            return .held(
                heldPrefix,
                .lifecycle(.silentInitial)
            )
        }

        let reconciledPrefix: NormalizedModelChunk
        let reconciliationDecisions: [AutocompleteSessionDecision]
        switch reconcileInitialChunk(acceptedPrefix, waiting: waiting) {
        case .useChunk(let chunk, let decisions):
            reconciledPrefix = chunk
            reconciliationDecisions = decisions

        case .requestLatest(let reason, let decisions):
            let typedAhead = initialRequestTypedAhead(waiting)
            if !typedAhead.isEmpty,
               progressPrefixIsCompatible(
                   progress.generatedPrefix,
                   typedAhead: typedAhead,
                   after: waiting.request.prompt
               ) {
                return .held(
                    heldPrefix,
                    .lifecycle(
                        .typedAheadAwaitingMoreBytes
                    )
                )
            }
            return .restart(reason: reason, decisions: decisions)
        }

        let boundaryNormalized = normalizeBoundaryWhitespace(
            in: reconciledPrefix,
            after: waiting.prompt,
            chunkName: "chunk0ProvenPrefix"
        )
        guard let boundaryPrefix = boundaryNormalized.chunk else {
            return .held(
                heldPrefix,
                .lifecycle(
                    .boundaryProjectionProducedNoText
                )
            )
        }
        // Reconciliation and boundary normalization are mechanical projections
        // of the already-admitted logical continuation. Treating the projected
        // suffix as a new candidate origin would duplicate semantic policy and
        // make admission depend on how much the user typed ahead.
        let admittedPrefix = boundaryPrefix
        guard admittedPrefix.facts?.hasExactTextScope == true else {
            return .held(
                heldPrefix,
                .evidence(
                    .exactScopeLostDuringBoundaryProjection
                )
            )
        }

        return .candidate(
            admittedPrefix,
            ProvenInitialPrefix(
                requestID: progress.requestID,
                rawText: progress.generatedPrefix,
                admission: ProvenInitialPrefixAdmission(
                    prompt: waiting.prompt,
                    promptUserDraft: waiting.promptUserDraft,
                    promptContextFrameID:
                        waiting.requestPromptContextFrameID,
                    surroundingContextObservationRevision:
                        waiting
                            .requestSurroundingContextObservationRevision,
                    draft: waiting.draft,
                    chunk: admittedPrefix
                )
            ),
            reconciliationDecisions + boundaryNormalized.decisions
        )
    }

    private mutating func initialActiveSuggestion(
        waiting: WaitingInitial,
        displayChunk: NormalizedModelChunk,
        placement: SuggestionPlacement,
        inFlightInitial: InFlightInitialChunk?
    ) -> ActiveSuggestion {
        let rawConsumedPrefix =
            AutocompleteUTF8Text.droppingPrefix(
                waiting.request.prompt,
                from: waiting.prompt
            ) ?? initialRequestTypedAhead(waiting)
        let consumedPrefix =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    rawConsumedPrefix,
                    after: waiting.request.prompt
                )
        return ActiveSuggestion(
            opportunityID: makeOpportunityID(),
            originatingRequestID:
                DiagnosticRequestID(waiting.request.id),
            surfaceID: waiting.surfaceID,
            revisionId: waiting.revisionId,
            basePrompt: waiting.prompt,
            basePromptPrefix: waiting.requestPromptPrefix,
            basePromptUserDraft: waiting.promptUserDraft,
            promptContextFrameID:
                waiting.requestPromptContextFrameID,
            surroundingContextObservationRevision:
                waiting.requestSurroundingContextObservationRevision,
            promptCapacityFallback:
                waiting.promptCapacityFallback,
            promptProjectionConstraints:
                waiting.promptProjectionConstraints,
            generationPolicy: waiting.generationPolicy,
            lastProvenDraft: waiting.draft,
            pendingAcceptedText: "",
            displayID: makeDisplayID(),
            placement: placement,
            surfaceProof: waiting.surfaceProof,
            displaySuspendedUntilSurfaceProof:
                waiting.displaySuspendedUntilSurfaceProof,
            chunk0: displayChunk.text,
            chunk0Facts: displayChunk.facts,
            chunk0FactsSource: displayChunk.factsSource,
            chunk0ModelState: inFlightInitial.map {
                .inFlightInitial($0)
            } ?? .completed,
            chunk0TerminalBoundaryProvenByTopUp: false,
            chunk1: nil,
            chunk1Facts: nil,
            chunk1FactsSource: nil,
            chunk1ModelState: .absent,
            modelContinuationOriginPrompt: waiting.request.prompt,
            logicalCandidateConsumedPrefix: consumedPrefix,
            latestDisplayPlan: nil,
            renderedDisplayPlan: nil,
            retiredDisplayPlans: [],
            furthestOfferedPrompt: nil,
            manuallyConsumedText: "",
            restorableConsumedSegments: [],
            localVisibleSuggestionText: nil,
            authorizedVisibleSuggestionText: nil,
            locallyAcceptableDisplayID: nil,
            locallyAcceptableDisplayPlan: nil,
            inFlightAcceptance: nil,
            preserveTabCaptureUntilTopUpDisplay: false
        )
    }

    /// Promotes the latest admitted progressive prefix when a later surface
    /// proof makes it renderable. The admission is bound to the exact prompt
    /// and draft against which it was reconciled, so a draft change cannot
    /// reuse stale normalized text.
    mutating func promoteRetainedInitialPrefixIfReady(
        _ waiting: WaitingInitial,
        decisions: [AutocompleteSessionDecision] = []
    ) -> AutocompleteSessionUpdate? {
        guard !waiting.isSilent,
              let placement = waiting.placement,
              waiting.surfaceProof.canInject,
              let provenPrefix = waiting.inFlightProvenPrefix,
              provenPrefix.requestID == waiting.request.id,
              let admission = provenPrefix.admission,
              AutocompleteUTF8Text.equals(
                  admission.prompt,
                  waiting.prompt
              ),
              AutocompleteUTF8Text.equals(
                  admission.promptUserDraft,
                  waiting.promptUserDraft
              ),
              admission.promptContextFrameID ==
                  waiting.requestPromptContextFrameID,
              admission.surroundingContextObservationRevision ==
                  waiting
                      .requestSurroundingContextObservationRevision,
              AutocompleteUTF8Text.equals(
                  admission.draft,
                  waiting.draft
              ) else {
            return nil
        }
        let active = initialActiveSuggestion(
            waiting: waiting,
            displayChunk: admission.chunk,
            placement: placement,
            inFlightInitial: InFlightInitialChunk(
                request: waiting.request,
                requestPromptPrefix: waiting.requestPromptPrefix,
                requestPromptUserDraft:
                    waiting.requestPromptUserDraft,
                requestPromptContextFrameID:
                    waiting.requestPromptContextFrameID,
                requestSurroundingContextObservationRevision:
                    waiting
                        .requestSurroundingContextObservationRevision,
                requestSurfaceDraft:
                    waiting.requestSurfaceDraft,
                provenPrefix: provenPrefix
            )
        )
        let fittedOutcome = displayableSuggestion(from: active)
        guard case .fitted = fittedOutcome else {
            return nil
        }
        return finish(
            active,
            fittedOutcome: fittedOutcome,
            decisions: decisions +
                opportunityStartedDecisions(active: active) + [
                    decision(
                        "model.initialPrefixAdmitted",
                        fields: [
                            "reason":
                                "retainedPrefixPromotedAfterSurfaceProof",
                            "generatedPrefixLength":
                                String(provenPrefix.rawText.count),
                            "admittedPrefixLength":
                                String(admission.chunk.text.count),
                        ].merging(
                            candidateQualityFields(
                                admission.chunk.quality
                            )
                        ) { current, _ in current }
                    ),
                ]
        )
    }

    private mutating func receiveActiveInitialProgress(
        _ progress: AutocompleteProvenModelPrefix,
        active: inout ActiveSuggestion
    ) -> AutocompleteSessionUpdate {
        guard let inFlightInitial = active.inFlightInitial,
              inFlightInitial.request.id == progress.requestID,
              active.chunk1 == nil else {
            return .unchanged
        }
        guard inFlightInitial.request
                .surroundingContextObservationRevision ==
                active.surroundingContextObservationRevision,
              inFlightInitial
                .requestSurroundingContextObservationRevision ==
                active.surroundingContextObservationRevision else {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: .clearHard
            )
        }
        let waiting = waitingInitialSnapshot(
            active: active,
            inFlightInitial: inFlightInitial
        )
        let typedAhead = initialRequestTypedAhead(waiting)
        if !typedAhead.isEmpty,
           !progress.generatedPrefix.isEmpty,
           !progressPrefixIsCompatible(
               progress.generatedPrefix,
               typedAhead: typedAhead,
               after: inFlightInitial.request.prompt
           ) {
            return restartActiveInitial(
                active,
                reason: "activeDraftDivergedFromProgressiveInitialPrefix"
            )
        }
        guard let evaluation = evaluateInitialProgress(
            progress,
            waiting: waiting
        ) else {
            return .unchanged
        }

        switch evaluation {
        case .held(let provenPrefix, let holdReason):
            if let provenPrefix {
                active.chunk0ModelState =
                    .inFlightInitial(InFlightInitialChunk(
                        request: inFlightInitial.request,
                        requestPromptPrefix:
                            inFlightInitial.requestPromptPrefix,
                        requestPromptUserDraft:
                            inFlightInitial.requestPromptUserDraft,
                        requestPromptContextFrameID:
                            inFlightInitial
                                .requestPromptContextFrameID,
                        requestSurroundingContextObservationRevision:
                            inFlightInitial
                                .requestSurroundingContextObservationRevision,
                        requestSurfaceDraft:
                            inFlightInitial.requestSurfaceDraft,
                        provenPrefix: provenPrefix
                    ))
            }
            state = .active(active)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: active.surfaceProof,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "model.initialPrefixHeld",
                        fields:
                            progressiveHoldFields(
                                holdReason
                            ).merging([
                                "sampledTokenCount":
                                    String(
                                        progress.sampledTokenCount
                                    ),
                                "generatedPrefixLength":
                                    String(
                                        progress
                                            .generatedPrefix
                                            .count
                                    ),
                            ]) { current, _ in current }
                    ),
                ]
            )

        case .restart(let reason, _):
            return restartActiveInitial(active, reason: reason)

        case .candidate(
            let displayChunk,
            let provenPrefix,
            let decisions
        ):
            guard AutocompleteUTF8Text.hasPrefix(
                      active.chunk0,
                      in: displayChunk.text
                  ),
                  AutocompleteUTF8Text.hasPrefix(
                      active.remainingAuthorizedText,
                      in: displayChunk.text
                  ) else {
                active.chunk0ModelState = .inFlightInitial(InFlightInitialChunk(
                    request: inFlightInitial.request,
                    requestPromptPrefix:
                        inFlightInitial.requestPromptPrefix,
                    requestPromptUserDraft:
                        inFlightInitial.requestPromptUserDraft,
                    requestPromptContextFrameID:
                        inFlightInitial.requestPromptContextFrameID,
                    requestSurroundingContextObservationRevision:
                        inFlightInitial
                            .requestSurroundingContextObservationRevision,
                    requestSurfaceDraft:
                        inFlightInitial.requestSurfaceDraft,
                    provenPrefix: ProvenInitialPrefix(
                        requestID: provenPrefix.requestID,
                        rawText: provenPrefix.rawText,
                        admission:
                            inFlightInitial.provenPrefix.admission
                    )
                ))
                state = .active(active)
                return .unchanged
            }

            let previousActive = active
            let previousVisibleKey =
                currentVisibleSuggestionKey(from: active)
            active.chunk0 = displayChunk.text
            active.chunk0Facts = displayChunk.facts
            active.chunk0FactsSource = displayChunk.factsSource
            active.chunk0ModelState = .inFlightInitial(InFlightInitialChunk(
                request: inFlightInitial.request,
                requestPromptPrefix:
                    inFlightInitial.requestPromptPrefix,
                requestPromptUserDraft:
                    inFlightInitial.requestPromptUserDraft,
                requestPromptContextFrameID:
                    inFlightInitial.requestPromptContextFrameID,
                requestSurroundingContextObservationRevision:
                    inFlightInitial
                        .requestSurroundingContextObservationRevision,
                requestSurfaceDraft:
                    inFlightInitial.requestSurfaceDraft,
                provenPrefix: provenPrefix
            ))
            let fittedOutcome = displayableSuggestion(from: active)
            if let previousVisibleKey,
               !fittedOutcomePreservesVisiblePrefix(
                   fittedOutcome,
                   previous: previousVisibleKey
                ) {
                var retained = previousActive
                retained.chunk0ModelState =
                    active.chunk0ModelState
                state = .active(retained)
                return .unchanged
            }
            if previousVisibleKey != visibleSuggestionKey(
                from: fittedOutcome
            ) {
                active.displayID = makeDisplayID()
            }
            return finish(
                active,
                fittedOutcome: fittedOutcome,
                decisions: decisions + [
                    decision(
                        "model.initialPrefixExtended",
                        fields: [
                            "sampledTokenCount":
                                String(progress.sampledTokenCount),
                            "generatedPrefixLength":
                                String(progress.generatedPrefix.count),
                            "admittedPrefixLength":
                                String(displayChunk.text.count),
                        ]
                    ),
                ]
            )
        }
    }

    /// Admits only exact, cumulative prefixes from the active one-ahead
    /// request. The fitter withholds the unfinished terminal lexical unit
    /// because in-progress facts deliberately have no termination. This lets
    /// complete units extend the visible ghost without creating a third chunk
    /// or exposing an unproved initial candidate.
    private mutating func receiveActiveTopUpProgress(
        _ progress: AutocompleteProvenModelPrefix,
        active: inout ActiveSuggestion
    ) -> AutocompleteSessionUpdate {
        guard var topUp = active.inFlightTopUp,
              let owningSlot = active.inFlightTopUpSlot,
              topUp.request.id == progress.requestID,
              owningSlot == .chunk0 ||
                AutocompleteUTF8Text.equals(
                    active.modelAnchorPrompt,
                    topUp.request.prompt
                ),
              owningSlot == .chunk0 ||
                active.chunk1 == nil ||
                active.chunk1FactsSource == .modelProvenPrefix,
              !progress.generatedPrefix.isEmpty else {
            return .unchanged
        }
        guard topUp.request.surroundingContextObservationRevision ==
                active.surroundingContextObservationRevision else {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: .clearHard
            )
        }
        let facts = progress.facts
        guard facts.generationTermination == nil,
              facts.generatedTokenCount == progress.sampledTokenCount,
              facts.sampledTokenCount == progress.sampledTokenCount,
              let exactEvidence =
                AutocompleteScopedTokenEvidence.exactModelContinuation(
                    text: progress.generatedPrefix,
                    runtimeFacts: facts
                ) else {
            state = .active(active)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: active.surfaceProof,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "model.topUpPrefixHeld",
                        fields: progressiveHoldFields(
                            .evidence(
                                .invalidProvenPrefixInvariant
                            )
                        ).merging([
                            "sampledTokenCount":
                                String(progress.sampledTokenCount),
                            "generatedPrefixLength":
                                String(
                                    progress.generatedPrefix.count
                                ),
                        ]) { current, _ in current }
                    ),
                ]
            )
        }
        if let previous = topUp.provenPrefix {
            guard previous.requestID == progress.requestID,
                  AutocompleteUTF8Text.hasPrefix(
                      previous.rawText,
                      in: progress.generatedPrefix
                  ),
                  !AutocompleteUTF8Text.equals(
                      progress.generatedPrefix,
                      previous.rawText
                  ) else {
                return .unchanged
            }
        }

        let priorProvenPrefix = topUp.provenPrefix
        let visibleSuggestionBeforeProgress =
            currentVisibleSuggestionKey(from: active)
        let provesExistingChunkTerminalBoundary =
            owningSlot == .chunk1 &&
            !active.chunk0.isEmpty &&
            topUpProvesChunk0TerminalBoundary(
                text: progress.generatedPrefix,
                facts: facts
            )
        guard let rawAdmittedPrefix =
                AutocompleteUTF8Text.droppingPrefix(
                    active.modelContinuationOriginPrompt,
                    from: topUp.request.prompt
                ) else {
            return .unchanged
        }
        let admittedPrefix =
            AutocompleteBoundaryWhitespace.canonicalContinuation(
                rawAdmittedPrefix,
                after: active.modelContinuationOriginPrompt
            )
        let combinedQuality =
            AutocompleteCandidateQualityPolicy.evaluateModelContinuation(
                progress.generatedPrefix,
                evidence: exactEvidence,
                context: AutocompleteCandidateQualityContext(
                    prompt:
                        active.modelContinuationOriginPrompt,
                    currentDraft:
                        modelContinuationOriginUserDraft(active),
                    continuationPrefix: admittedPrefix
                ),
                extent: .openModelPrefix
            )
        guard combinedQuality.acceptedText != nil else {
            if provesExistingChunkTerminalBoundary,
               topUpHasNoVisibleLexicalContent(progress.generatedPrefix) {
                active.chunk0TerminalBoundaryProvenByTopUp = true
            }
            topUp.provenPrefix = ProvenTopUpPrefix(
                requestID: progress.requestID,
                rawText: progress.generatedPrefix,
                admittedText: priorProvenPrefix?.admittedText
            )
            replaceInFlightTopUp(
                topUp,
                in: owningSlot,
                active: &active
            )
            let fittedOutcome = rotateDisplayIdentityIfVisibleSuggestionChanged(
                from: visibleSuggestionBeforeProgress,
                active: &active
            )
            return finish(
                active,
                fittedOutcome: fittedOutcome,
                decisions: [
                    decision(
                        "model.topUpPrefixHeld",
                        fields: progressiveHoldFields(
                            .candidateQuality(
                                combinedQuality
                                    .rejectionReason ??
                                    .noUsableInlineContinuation
                            )
                        ).merging([
                            "sampledTokenCount":
                                String(progress.sampledTokenCount),
                            "generatedPrefixLength":
                                String(progress.generatedPrefix.count),
                        ]) { current, _ in current }
                    ),
                ]
            )
        }
        let acceptedPrefix = NormalizedModelChunk(
            text: progress.generatedPrefix,
            facts: exactEvidence,
            factsSource: .modelProvenPrefix,
            quality: combinedQuality
        )

        let boundaryNormalized = normalizeBoundaryWhitespace(
            in: acceptedPrefix,
            after: topUp.request.prompt,
            chunkName: owningSlot == .chunk0
                ? "chunk0ProvenTopUpPrefix"
                : "chunk1ProvenPrefix"
        )
        guard let displayPrefix = boundaryNormalized.chunk else {
            if provesExistingChunkTerminalBoundary {
                active.chunk0TerminalBoundaryProvenByTopUp = true
            }
            topUp.provenPrefix = ProvenTopUpPrefix(
                requestID: progress.requestID,
                rawText: progress.generatedPrefix,
                admittedText: priorProvenPrefix?.admittedText
            )
            replaceInFlightTopUp(
                topUp,
                in: owningSlot,
                active: &active
            )
            let fittedOutcome = rotateDisplayIdentityIfVisibleSuggestionChanged(
                from: visibleSuggestionBeforeProgress,
                active: &active
            )
            return finish(
                active,
                fittedOutcome: fittedOutcome,
                decisions: boundaryNormalized.decisions + [
                    decision(
                        "model.topUpPrefixHeld",
                        fields: progressiveHoldFields(
                            .lifecycle(
                                .boundaryProjectionProducedNoText
                            )
                        )
                    ),
                ]
            )
        }

        guard displayPrefix.facts?.hasExactTextScope == true else {
            if provesExistingChunkTerminalBoundary {
                active.chunk0TerminalBoundaryProvenByTopUp = true
            }
            topUp.provenPrefix = ProvenTopUpPrefix(
                requestID: progress.requestID,
                rawText: progress.generatedPrefix,
                admittedText: priorProvenPrefix?.admittedText
            )
            replaceInFlightTopUp(
                topUp,
                in: owningSlot,
                active: &active
            )
            let fittedOutcome = rotateDisplayIdentityIfVisibleSuggestionChanged(
                from: visibleSuggestionBeforeProgress,
                active: &active
            )
            return finish(
                active,
                fittedOutcome: fittedOutcome,
                decisions: boundaryNormalized.decisions + [
                    decision(
                        "model.topUpPrefixHeld",
                        fields: progressiveHoldFields(
                            .evidence(
                                .exactScopeLostDuringBoundaryProjection
                            )
                        ).merging([
                            "sampledTokenCount":
                                String(progress.sampledTokenCount),
                            "generatedPrefixLength":
                                String(progress.generatedPrefix.count),
                        ]) { current, _ in current }
                    ),
                ]
            )
        }

        if provesExistingChunkTerminalBoundary {
            active.chunk0TerminalBoundaryProvenByTopUp = true
        }
        let admittedDisplayPrefix: NormalizedModelChunk?
        if owningSlot == .chunk0 {
            guard let typedAhead = topUpTypedAhead(
                active: active,
                topUp: topUp
            ) else {
                abandonInFlightTopUp(
                    in: owningSlot,
                    active: &active
                )
                return finish(
                    active,
                    decisions: [
                        decision(
                            "model.topUpPrefixHeld",
                            fields: progressiveHoldFields(
                                .lifecycle(
                                    .requestOwnedChunkNoLongerExtendsPrompt
                                )
                            )
                        ),
                    ]
                )
            }
            switch reconcileInFlightChunk(
                displayPrefix,
                typedAhead: typedAhead,
                after: topUp.request.prompt
            ) {
            case .candidate(let remainder):
                admittedDisplayPrefix = remainder
            case .awaitingConsumedPrefix:
                topUp.provenPrefix = ProvenTopUpPrefix(
                    requestID: progress.requestID,
                    rawText: progress.generatedPrefix,
                    admittedText: priorProvenPrefix?.admittedText
                )
                replaceInFlightTopUp(
                    topUp,
                    in: owningSlot,
                    active: &active
                )
                return finish(
                    active,
                    decisions: [
                        decision(
                            "model.topUpPrefixHeld",
                            fields: progressiveHoldFields(
                                .lifecycle(
                                    .requestOwnedChunkAwaitingConsumedPrefix
                                )
                            )
                        ),
                    ]
                )
            case .incompatible:
                abandonInFlightTopUp(
                    in: owningSlot,
                    active: &active
                )
                return finish(
                    active,
                    decisions: [
                        decision(
                            "model.topUpPrefixHeld",
                            fields: progressiveHoldFields(
                                .lifecycle(
                                    .requestOwnedChunkDivergedFromConsumedPrefix
                                )
                            )
                        ),
                    ]
                )
            }
        } else {
            admittedDisplayPrefix = displayPrefix
        }

        let latestDisplayPrefix = admittedDisplayPrefix

        switch owningSlot {
        case .chunk0:
            active.chunk0 = latestDisplayPrefix?.text ?? ""
            active.chunk0Facts = latestDisplayPrefix?.facts
            active.chunk0FactsSource =
                latestDisplayPrefix?.factsSource ?? .unavailable
        case .chunk1:
            active.chunk1 = latestDisplayPrefix?.text
            active.chunk1Facts = latestDisplayPrefix?.facts
            active.chunk1FactsSource = latestDisplayPrefix == nil
                ? nil
                : .modelProvenPrefix
        }
        topUp.provenPrefix = ProvenTopUpPrefix(
            requestID: progress.requestID,
            rawText: progress.generatedPrefix,
            admittedText: latestDisplayPrefix?.text
        )
        replaceInFlightTopUp(
            topUp,
            in: owningSlot,
            active: &active
        )
        let fittedOutcome = rotateDisplayIdentityIfVisibleSuggestionChanged(
            from: visibleSuggestionBeforeProgress,
            active: &active
        )
        return finish(
            active,
            fittedOutcome: fittedOutcome,
            decisions: boundaryNormalized.decisions + [
                decision(
                    "model.topUpPrefixAdmitted",
                    fields: [
                        "sampledTokenCount": String(progress.sampledTokenCount),
                        "generatedPrefixLength":
                            String(progress.generatedPrefix.count),
                        "admittedPrefixLength":
                            String(latestDisplayPrefix?.text.count ?? 0),
                    ]
                ),
            ]
        )
    }

    private func progressPrefixIsCompatible(
        _ generatedPrefix: String,
        typedAhead: String,
        after precedingText: String
    ) -> Bool {
        let canonicalGenerated =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    generatedPrefix,
                    after: precedingText
                )
        let canonicalTypedAhead =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    typedAhead,
                    after: precedingText
                )
        return AutocompleteUTF8Text.hasPrefix(
            canonicalTypedAhead,
            in: canonicalGenerated
        ) ||
            AutocompleteUTF8Text.hasPrefix(
                canonicalGenerated,
                in: canonicalTypedAhead
            )
    }

    private func reconcileInFlightChunk(
        _ chunk: NormalizedModelChunk,
        typedAhead: String,
        after precedingText: String
    ) -> InFlightChunkReconciliation {
        guard !typedAhead.isEmpty else {
            return .candidate(chunk)
        }

        let canonicalChunk =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    chunk.text,
                    after: precedingText
                )
        let canonicalTypedAhead =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    typedAhead,
                    after: precedingText
                )
        let remainingText: String
        if let exactRemainder =
            AutocompleteUTF8Text.droppingPrefix(
                canonicalTypedAhead,
                from: canonicalChunk
            ) {
            remainingText = exactRemainder
        } else if AutocompleteUTF8Text.hasPrefix(
            canonicalChunk,
            in: canonicalTypedAhead
        ) {
            return .awaitingConsumedPrefix
        } else {
            return .incompatible
        }

        guard !remainingText.isEmpty else {
            return .candidate(nil)
        }
        let scopedFacts = AutocompleteTokenEvidenceProjection.keepingSuffix(
            remainingText,
            from: chunk.text,
            facts: chunk.facts
        )
        return .candidate(NormalizedModelChunk(
            text: remainingText,
            facts: scopedFacts,
            factsSource: scopedFacts == nil
                ? .unavailable
                : .inheritedFromTypedAheadChunk,
            quality: chunk.quality
        ))
    }

    private func topUpTypedAhead(
        active: ActiveSuggestion,
        topUp: InFlightTopUp
    ) -> String? {
        AutocompleteUTF8Text.droppingPrefix(
            topUp.request.prompt,
            from: active.basePrompt
        )
    }

    private func replaceInFlightTopUp(
        _ topUp: InFlightTopUp,
        in slot: ModelChunkSlot,
        active: inout ActiveSuggestion
    ) {
        switch slot {
        case .chunk0:
            active.chunk0ModelState = .inFlightTopUp(topUp)
        case .chunk1:
            active.chunk1ModelState = .inFlightTopUp(topUp)
        }
    }

    func abandonInFlightTopUp(
        in slot: ModelChunkSlot,
        active: inout ActiveSuggestion
    ) {
        switch slot {
        case .chunk0:
            active.chunk0ModelState =
                .provenPrefixWithoutCompletedAnchor
        case .chunk1:
            active.chunk1ModelState = active.chunk1 == nil
                ? .absent
                : .provenPrefixWithoutCompletedAnchor
        }
        active.preserveTabCaptureUntilTopUpDisplay = false
    }

    private func waitingInitialSnapshot(
        active: ActiveSuggestion,
        inFlightInitial: InFlightInitialChunk
    ) -> WaitingInitial {
        WaitingInitial(
            surfaceID: active.surfaceID,
            revisionId: active.revisionId,
            draft: expectedDraft(for: active),
            prompt: active.basePrompt,
            promptUserDraft: active.basePromptUserDraft,
            requestPromptContextFrameID:
                active.promptContextFrameID,
            requestSurroundingContextObservationRevision:
                active.surroundingContextObservationRevision,
            promptCapacityFallback:
                active.promptCapacityFallback,
            promptProjectionConstraints:
                active.promptProjectionConstraints,
            generationPolicy: active.generationPolicy,
            placement: active.placement,
            surfaceProof: active.surfaceProof,
            displaySuspendedUntilSurfaceProof:
                active.displaySuspendedUntilSurfaceProof,
            isSilent: false,
            request: inFlightInitial.request,
            requestPromptPrefix:
                inFlightInitial.requestPromptPrefix,
            requestPromptUserDraft:
                inFlightInitial.requestPromptUserDraft,
            requestSurfaceDraft:
                inFlightInitial.requestSurfaceDraft,
            inFlightProvenPrefix: inFlightInitial.provenPrefix
        )
    }

    private mutating func restartActiveInitial(
        _ active: ActiveSuggestion,
        reason: String
    ) -> AutocompleteSessionUpdate {
        startProjectedInitialModelRequest(
            prompt: active.basePrompt,
            promptPrefix: active.basePromptPrefix,
            promptUserDraft: active.basePromptUserDraft,
            promptContextFrameID:
                active.promptContextFrameID,
            surroundingContextObservationRevision:
                active.surroundingContextObservationRevision,
            promptCapacityFallback:
                active.promptCapacityFallback,
            promptProjectionConstraints:
                active.promptProjectionConstraints,
            generationPolicy: active.generationPolicy,
            surface: active.surfaceProof,
            placement: active.surfaceProof.canInject
                ? active.placement
                : nil,
            displaySuspendedUntilSurfaceProof:
                active.displaySuspendedUntilSurfaceProof,
            modelSchedulingPolicy: .replaceActiveRequest,
            cancellationCachePolicy: .preserveCache,
            clearSurfaceID: active.surfaceID,
            reason: reason,
            decisions: [
                decision(
                    "model.initialRequestReanchored",
                    fields: [
                        "reason": reason,
                        "previousRequestID":
                            active.inFlightInitial.map {
                                String($0.request.id)
                            } ?? "nil",
                    ]
                ),
            ]
        )
    }

    private func fittedOutcomePreservesVisiblePrefix(
        _ fittedOutcome: AutocompleteSuggestionFitOutcome,
        previous: AutocompleteVisibleSuggestionKey
    ) -> Bool {
        guard case .fitted(let fitted) = fittedOutcome,
              AutocompleteUTF8Text.hasPrefix(
                  previous.suggestionText,
                  in: fitted.suggestionText
              ),
              fitted.acceptanceUnits.count >=
                  previous.acceptanceUnits.count,
              AutocompleteUTF8Text.equals(
                  Array(
                      fitted.acceptanceUnits.prefix(
                          previous.acceptanceUnits.count
                      )
                  ),
                  previous.acceptanceUnits
              ) else {
            return false
        }
        return true
    }

    public mutating func receive(
        _ chunk: AutocompleteModelChunk
    ) -> AutocompleteSessionUpdate {
        switch state {
        case .idle:
            return .unchanged

        case .waitingInitial(let waiting):
            return receiveWaitingInitial(chunk, waiting: waiting)

        case .hiddenInitial:
            return .unchanged

        case .active(var active):
            if active.inFlightInitial?.request.id == chunk.requestID {
                return receiveActiveInitial(
                    chunk,
                    active: &active
                )
            }
            return receiveActiveTopUp(chunk, active: &active)
        }
    }

    private mutating func receiveActiveInitial(
        _ chunk: AutocompleteModelChunk,
        active: inout ActiveSuggestion
    ) -> AutocompleteSessionUpdate {
        guard let inFlightInitial = active.inFlightInitial,
              inFlightInitial.request.id == chunk.requestID,
              active.chunk1 == nil else {
            return .unchanged
        }
        guard inFlightInitial.request
                .surroundingContextObservationRevision ==
                active.surroundingContextObservationRevision,
              inFlightInitial
                .requestSurroundingContextObservationRevision ==
                active.surroundingContextObservationRevision else {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: .clearHard
            )
        }
        guard AutocompleteUTF8Text.hasPrefix(
            inFlightInitial.provenPrefix.rawText,
            in: chunk.text
        ) else {
            return restartActiveInitial(
                active,
                reason: "completedInitialContradictedProvenPrefix"
            )
        }

        let waiting = waitingInitialSnapshot(
            active: active,
            inFlightInitial: inFlightInitial
        )
        let evaluatedChunk = evaluateModelChunk(
            text: chunk.text,
            facts: chunk.facts,
            qualityContext: AutocompleteCandidateQualityContext(
                prompt: inFlightInitial.request.prompt,
                currentDraft: inFlightInitial.requestSurfaceDraft,
                promptUserDraft: waiting.requestPromptUserDraft
            )
        )
        let normalizedChunk: NormalizedModelChunk
        switch evaluatedChunk {
        case .accepted(let value):
            normalizedChunk = value
        case .rejected(let quality):
            active.chunk0ModelState =
                .provenPrefixWithoutCompletedAnchor
            return finish(
                active,
                decisions: [
                    decision(
                        "model.initialCompletionHeld",
                        fields: [
                            "reason":
                                quality.rejectionReason?.rawValue ??
                                    "candidateQualityRejected",
                            "retainedProvenPrefix": "true",
                        ]
                    ),
                ]
            )
        }

        if initialChunkWasFullyConsumed(
            normalizedChunk.text,
            waiting: waiting
        ) {
            active.chunk0ModelState = .completed
            active.chunk0 = ""
            active.chunk0Facts = nil
            active.chunk0FactsSource = .unavailable
            let fittedOutcome = displayableSuggestion(from: active)
            let topUpRequest = ensureTopUp(for: &active)
            return finish(
                active,
                modelRequest: topUpRequest,
                fittedOutcome: fittedOutcome,
                decisions: topUpRequest.map {
                    [
                        decision(
                            "model.initialChunkCompletedAfterConsumption",
                            fields: [
                                "requestID":
                                    String(inFlightInitial.request.id),
                                "topUpRequestID": String($0.id),
                            ]
                        ),
                    ]
                } ?? [
                    decision(
                        "model.initialChunkCompletedAfterConsumption",
                        fields: [
                            "requestID":
                                String(inFlightInitial.request.id),
                            "topUpRequestID": "nil",
                        ]
                    ),
                ]
            )
        }

        let reconciledChunk: NormalizedModelChunk
        let reconciliationDecisions: [AutocompleteSessionDecision]
        switch reconcileInitialChunk(normalizedChunk, waiting: waiting) {
        case .useChunk(let value, let decisions):
            reconciledChunk = value
            reconciliationDecisions = decisions
        case .requestLatest(let reason, _):
            return restartActiveInitial(active, reason: reason)
        }

        let boundaryNormalized = normalizeBoundaryWhitespace(
            in: reconciledChunk,
            after: active.basePrompt,
            chunkName: "chunk0"
        )
        guard let boundaryDisplayChunk = boundaryNormalized.chunk else {
            active.chunk0ModelState =
                .provenPrefixWithoutCompletedAnchor
            return finish(
                active,
                decisions: reconciliationDecisions +
                    boundaryNormalized.decisions
            )
        }

        let displayChunk = boundaryDisplayChunk

        guard AutocompleteUTF8Text.hasPrefix(
                  active.chunk0,
                  in: displayChunk.text
              ),
              AutocompleteUTF8Text.hasPrefix(
                  active.remainingAuthorizedText,
                  in: displayChunk.text
              ) else {
            active.chunk0ModelState =
                .provenPrefixWithoutCompletedAnchor
            return finish(
                active,
                decisions: [
                    decision(
                        "model.initialCompletionHeld",
                        fields: [
                            "reason":
                                "completedChunkDidNotPreserveAdmittedPrefix",
                            "retainedProvenPrefix": "true",
                        ]
                    ),
                ]
            )
        }

        let previousActive = active
        let previousVisibleKey =
            currentVisibleSuggestionKey(from: active)
        active.chunk0ModelState = .completed
        active.chunk0 = displayChunk.text
        active.chunk0Facts = displayChunk.facts
        active.chunk0FactsSource = displayChunk.factsSource
        let fittedOutcome = displayableSuggestion(from: active)
        if let previousVisibleKey,
           !fittedOutcomePreservesVisiblePrefix(
               fittedOutcome,
               previous: previousVisibleKey
        ) {
            var retained = previousActive
            retained.chunk0ModelState =
                .provenPrefixWithoutCompletedAnchor
            return finish(
                retained,
                decisions: [
                    decision(
                        "model.initialCompletionHeld",
                        fields: [
                            "reason":
                                "completedChunkDidNotPreserveVisiblePrefix",
                            "retainedProvenPrefix": "true",
                        ]
                    ),
                ]
            )
        }
        if previousVisibleKey != visibleSuggestionKey(
            from: fittedOutcome
        ) {
            active.displayID = makeDisplayID()
        }
        let topUpResult = ensureTopUpIfPolicyRequests(
            for: &active,
            fittedOutcome: fittedOutcome
        )
        let topUpDecisions = topUpResult.request.map {
            [
                modelTopUpRequestedDecision(
                    $0,
                    context: "progressiveInitialChunkCompleted",
                    evaluation: topUpResult.evaluation,
                    opportunityID: active.opportunityID
                ),
            ]
        } ?? []
        return finish(
            active,
            modelRequest: topUpResult.request,
            fittedOutcome: fittedOutcome,
            decisions: reconciliationDecisions +
                boundaryNormalized.decisions + [
                    decision(
                        "model.initialPrefixCompleted",
                        fields: [
                            "requestID":
                                String(inFlightInitial.request.id),
                            "chunk0Length":
                                String(displayChunk.text.count),
                        ]
                    ),
                ] + topUpDecisions
        )
    }

    private func initialChunkWasFullyConsumed(
        _ chunkText: String,
        waiting: WaitingInitial
    ) -> Bool {
        let typedAhead = initialRequestTypedAhead(waiting)
        guard !typedAhead.isEmpty else { return false }
        return AutocompleteUTF8Text.equals(
            AutocompleteBoundaryWhitespace.canonicalContinuation(
                chunkText,
                after: waiting.request.prompt
            ),
            AutocompleteBoundaryWhitespace.canonicalContinuation(
                typedAhead,
                after: waiting.request.prompt
            )
        )
    }

    mutating func receiveWaitingInitial(
        _ chunk: AutocompleteModelChunk,
        waiting: WaitingInitial
    ) -> AutocompleteSessionUpdate {
        guard waiting.request.id == chunk.requestID else {
            return .unchanged
        }
        guard waiting.request.surroundingContextObservationRevision ==
                waiting.requestSurroundingContextObservationRevision else {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: .clearHard
            )
        }
        if let provenPrefix = waiting.inFlightProvenPrefix,
           !AutocompleteUTF8Text.hasPrefix(
               provenPrefix.rawText,
               in: chunk.text
           ) {
            return restartWaitingInitial(
                waiting,
                reason: "completedInitialContradictedProvenPrefix",
                modelSchedulingPolicy: .replaceActiveRequest,
                cancellationCachePolicy: .preserveCache,
                decisions: [
                    decision(
                        "model.initialRequestReanchored",
                        fields: [
                            "reason":
                                "completedInitialContradictedProvenPrefix",
                            "previousRequestID":
                                String(waiting.request.id),
                        ]
                    ),
                ]
            )
        }
        let evaluatedChunk = evaluateModelChunk(
            text: chunk.text,
            facts: chunk.facts,
            qualityContext: AutocompleteCandidateQualityContext(
                prompt: waiting.request.prompt,
                currentDraft: waiting.requestSurfaceDraft,
                promptUserDraft: waiting.requestPromptUserDraft
            )
        )
        let normalizedChunk: NormalizedModelChunk
        switch evaluatedChunk {
        case .accepted(let acceptedChunk):
            normalizedChunk = acceptedChunk

        case .rejected(let quality):
            let reason = quality.rejectionReason?.rawValue ?? "candidateQualityRejected"
            let rejectedChunkDecision = decision(
                "display.inlineUnavailable",
                fields: rawChunkAvailabilityFields(
                    text: chunk.text,
                    facts: chunk.facts,
                    fieldPrefix: "modelEvidence.chunk0.",
                    action: AutocompleteUTF8Text.equals(
                        waiting.prompt,
                        waiting.request.prompt
                    ) ? "clear" : "requestLatest",
                    reason: reason,
                    quality: quality
                )
            )
            guard AutocompleteUTF8Text.equals(
                waiting.prompt,
                waiting.request.prompt
            ) else {
                return restartWaitingInitial(
                    waiting,
                    reason: "staleRejectedInitialChunk:\(reason)",
                    decisions: [
                        rejectedChunkDecision,
                        decision(
                            "model.initialChunkDropped",
                            fields: [
                                "reason": "staleRejectedInitialChunk",
                                "candidateQuality.reason": reason,
                                "requestPrompt": waiting.request.prompt,
                                "requestPromptUserDraft": waiting.requestPromptUserDraft,
                                "latestPrompt": waiting.prompt,
                                "latestPromptUserDraft": waiting.promptUserDraft,
                                "typedAhead": initialRequestTypedAhead(waiting),
                            ]
                        ),
                    ]
                )
            }
            state = .idle
            return AutocompleteSessionUpdate(
                display: .clear,
                surfaceProof: waiting.surfaceProof,
                requiredReadScope: .surfaceOnly,
                decisions: [rejectedChunkDecision]
            )
        }
        if waiting.isSilent && isEmptyUserDraft(waiting.draft) {
            let boundaryNormalized = normalizeBoundaryWhitespace(
                in: normalizedChunk,
                after: waiting.prompt,
                chunkName: "chunk0"
            )
            guard let hiddenChunk = boundaryNormalized.chunk else {
                state = .idle
                return AutocompleteSessionUpdate(
                    display: .clear,
                    surfaceProof: waiting.surfaceProof,
                    requiredReadScope: .surfaceOnly,
                    decisions: [
                        decision(
                            "display.inlineUnavailable",
                            fields: [
                                "inlineAvailability.policy": Self.inlineAvailabilityPolicyName,
                                "inlineAvailability.action": "clear",
                                "inlineAvailability.reason": "boundaryWhitespaceConsumedReturnedChunk",
                                "candidate.chunk0Text": normalizedChunk.text,
                                "candidate.chunk0Length": String(normalizedChunk.text.count),
                            ]
                        ),
                    ] + boundaryNormalized.decisions
                )
            }
            state = .hiddenInitial(HiddenInitialCandidate(
                surfaceID: waiting.surfaceID,
                revisionId: waiting.revisionId,
                draft: waiting.draft,
                prompt: waiting.prompt,
                promptUserDraft: waiting.promptUserDraft,
                promptContextFrameID:
                    waiting.requestPromptContextFrameID,
                surroundingContextObservationRevision:
                    waiting
                        .requestSurroundingContextObservationRevision,
                promptCapacityFallback:
                    waiting.promptCapacityFallback,
                promptProjectionConstraints:
                    waiting.promptProjectionConstraints,
                generationPolicy: waiting.generationPolicy,
                placement: waiting.placement,
                surfaceProof: waiting.surfaceProof,
                requestPromptPrefix: waiting.requestPromptPrefix,
                requestPrompt: waiting.request.prompt,
                requestID: waiting.request.id,
                requestPromptUserDraft: waiting.requestPromptUserDraft,
                chunkPromptUserDraft: waiting.promptUserDraft,
                chunk: hiddenChunk.text,
                chunkFacts: hiddenChunk.facts,
                chunkFactsSource: hiddenChunk.factsSource
            ))
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: waiting.surfaceProof,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "candidate.qualityAccepted",
                        fields: candidateQualityFields(hiddenChunk.quality)
                    ),
                    decision(
                        "model.initialChunkHeld",
                        fields: [
                            "reason": "emptyDraftCandidateHeld",
                            "requestPrompt": waiting.request.prompt,
                            "requestPromptUserDraft": waiting.requestPromptUserDraft,
                            "chunkPromptUserDraft": waiting.promptUserDraft,
                            "chunkText": hiddenChunk.text,
                        ]
                    ),
                ] + boundaryNormalized.decisions
            )
        }
        let reconciledChunk: NormalizedModelChunk
        let reconciliationDecisions: [AutocompleteSessionDecision]
        switch reconcileInitialChunk(normalizedChunk, waiting: waiting) {
        case .useChunk(let chunk, let decisions):
            reconciledChunk = chunk
            reconciliationDecisions = decisions

        case .requestLatest(let reason, let decisions):
            return restartWaitingInitial(
                waiting,
                reason: reason,
                decisions: decisions
            )
        }
        let boundaryNormalized = normalizeBoundaryWhitespace(
            in: reconciledChunk,
            after: waiting.prompt,
            chunkName: "chunk0"
        )
        guard let boundaryDisplayChunk = boundaryNormalized.chunk else {
            state = .idle
            return AutocompleteSessionUpdate(
                display: .clear,
                surfaceProof: waiting.surfaceProof,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "display.inlineUnavailable",
                        fields: [
                            "inlineAvailability.policy": Self.inlineAvailabilityPolicyName,
                            "inlineAvailability.action": "clear",
                            "inlineAvailability.reason": "boundaryWhitespaceConsumedReturnedChunk",
                            "candidate.chunk0Text": reconciledChunk.text,
                            "candidate.chunk0Length": String(reconciledChunk.text.count),
                        ]
                    ),
                ] + reconciliationDecisions + boundaryNormalized.decisions
            )
        }
        let displayChunk = boundaryDisplayChunk
        guard let placement = waiting.placement,
              waiting.surfaceProof.canInject else {
            state = .hiddenInitial(HiddenInitialCandidate(
                surfaceID: waiting.surfaceID,
                revisionId: waiting.revisionId,
                draft: waiting.draft,
                prompt: waiting.prompt,
                promptUserDraft: waiting.promptUserDraft,
                promptContextFrameID:
                    waiting.requestPromptContextFrameID,
                surroundingContextObservationRevision:
                    waiting
                        .requestSurroundingContextObservationRevision,
                promptCapacityFallback:
                    waiting.promptCapacityFallback,
                promptProjectionConstraints:
                    waiting.promptProjectionConstraints,
                generationPolicy: waiting.generationPolicy,
                placement: waiting.placement,
                surfaceProof: waiting.surfaceProof,
                requestPromptPrefix: waiting.requestPromptPrefix,
                requestPrompt: waiting.request.prompt,
                requestID: waiting.request.id,
                requestPromptUserDraft: waiting.requestPromptUserDraft,
                chunkPromptUserDraft: waiting.promptUserDraft,
                chunk: displayChunk.text,
                chunkFacts: displayChunk.facts,
                chunkFactsSource: displayChunk.factsSource
            ))
            return AutocompleteSessionUpdate(
                display: .clear,
                surfaceProof: waiting.surfaceProof,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "candidate.qualityAccepted",
                        fields: candidateQualityFields(displayChunk.quality)
                    ),
                ] + reconciliationDecisions + boundaryNormalized.decisions + [
                    decision(
                        "model.initialChunkHeld",
                        fields: [
                            "reason": "waitingForDisplayReadiness",
                            "isSilent": bool(waiting.isSilent),
                            "requestPrompt": waiting.request.prompt,
                            "requestPromptUserDraft": waiting.requestPromptUserDraft,
                            "latestPrompt": waiting.prompt,
                            "chunkPromptUserDraft": waiting.promptUserDraft,
                            "chunkText": displayChunk.text,
                        ]
                    ),
                ]
            )
        }
        var active = initialActiveSuggestion(
            waiting: waiting,
            displayChunk: displayChunk,
            placement: placement,
            inFlightInitial: nil
        )
        let fittedOutcome = displayableSuggestion(from: active)
        let topUpResult = ensureTopUpIfPolicyRequests(
            for: &active,
            fittedOutcome: fittedOutcome
        )
        let topUpDecisions: [AutocompleteSessionDecision] = topUpResult.request.map { request in
            [
                modelTopUpRequestedDecision(
                    request,
                    context: "initialChunk",
                    evaluation: topUpResult.evaluation,
                    opportunityID: active.opportunityID
                ),
            ]
        } ?? []
        return finish(
            active,
            modelRequest: topUpResult.request,
            fittedOutcome: fittedOutcome,
            decisions: opportunityStartedDecisions(active: active) + [
                decision(
                    "candidate.qualityAccepted",
                    fields: candidateQualityFields(displayChunk.quality).merging(
                        authorizationDiagnosticFields(active: active)
                    ) { current, _ in current }
                ),
            ] + reconciliationDecisions + boundaryNormalized.decisions + topUpDecisions
        )
    }

    mutating func receiveActiveTopUp(
        _ chunk: AutocompleteModelChunk,
        active: inout ActiveSuggestion
    ) -> AutocompleteSessionUpdate {
        guard let topUp = active.inFlightTopUp,
              let owningSlot = active.inFlightTopUpSlot,
              topUp.request.id == chunk.requestID else {
            return .unchanged
        }
        guard topUp.request.surroundingContextObservationRevision ==
                active.surroundingContextObservationRevision else {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: .clearHard
            )
        }
        let request = topUp.request
        let preserveTabCaptureForTopUpDisplay = active.preserveTabCaptureUntilTopUpDisplay
        let provenPrefix = topUp.provenPrefix
        let visibleSuggestionBeforeTopUp =
            currentVisibleSuggestionKey(from: active)
        active.preserveTabCaptureUntilTopUpDisplay = false

        if let provenPrefix {
            guard AutocompleteUTF8Text.hasPrefix(
                provenPrefix.rawText,
                in: chunk.text
            ) else {
                if owningSlot == .chunk1,
                   active.chunk1FactsSource == .modelProvenPrefix,
                   let activeChunk1 = active.chunk1,
                   let admittedText = provenPrefix.admittedText,
                   AutocompleteUTF8Text.equals(
                       activeChunk1,
                       admittedText
                   ) {
                    active.chunk1 = nil
                    active.chunk1Facts = nil
                    active.chunk1FactsSource = nil
                }
                abandonInFlightTopUp(
                    in: owningSlot,
                    active: &active
                )
                active.chunk0TerminalBoundaryProvenByTopUp = false
                let fittedOutcome =
                    rotateDisplayIdentityIfVisibleSuggestionChanged(
                        from: visibleSuggestionBeforeTopUp,
                        active: &active
                    )
                let replacementRequest = ensureTopUp(for: &active)
                return finish(
                    active,
                    modelRequest: replacementRequest,
                    fittedOutcome: fittedOutcome,
                    preserveTabCaptureDuringTopUpGap:
                        preserveTabCaptureForTopUpDisplay,
                    decisions: [
                        decision(
                            "model.topUpDropped",
                            fields: [
                                "inlineAvailability.action": "retry",
                                "inlineAvailability.reason":
                                    "finalChunkContradictedProvenPrefix",
                                "provenPrefixLength":
                                    String(provenPrefix.rawText.count),
                                "finalChunkLength":
                                    String(chunk.text.count),
                            ]
                        ),
                    ]
                )
            }
        }
        let provesExistingChunkTerminalBoundary =
            owningSlot == .chunk1 &&
            !active.chunk0.isEmpty &&
            topUpProvesChunk0TerminalBoundary(
                text: chunk.text,
                facts: chunk.facts
            )

        guard let rawAdmittedPrefix =
                AutocompleteUTF8Text.droppingPrefix(
                    active.modelContinuationOriginPrompt,
                    from: request.prompt
                ) else {
            abandonInFlightTopUp(
                in: owningSlot,
                active: &active
            )
            let fittedOutcome =
                rotateDisplayIdentityIfVisibleSuggestionChanged(
                    from: visibleSuggestionBeforeTopUp,
                    active: &active
                )
            return finish(
                active,
                fittedOutcome: fittedOutcome,
                preserveTabCaptureDuringTopUpGap:
                    preserveTabCaptureForTopUpDisplay,
                decisions: [
                    decision(
                        "model.topUpDropped",
                        fields: [
                            "inlineAvailability.policy":
                                Self.inlineAvailabilityPolicyName,
                            "inlineAvailability.action": "ignore",
                            "inlineAvailability.reason":
                                "modelContinuationOriginMismatch",
                            "candidate.originPromptLength": String(
                                active.modelContinuationOriginPrompt.count
                            ),
                            "candidate.requestPromptLength":
                                String(request.prompt.count),
                        ]
                    ),
                ]
            )
        }
        let admittedPrefix =
            AutocompleteBoundaryWhitespace.canonicalContinuation(
                rawAdmittedPrefix,
                after: active.modelContinuationOriginPrompt
            )
        let freshEvidence = chunk.facts.map {
            AutocompleteScopedTokenEvidence.modelContinuation(
                text: chunk.text,
                runtimeFacts: $0
            )
        }
        let combinedQuality =
            AutocompleteCandidateQualityPolicy.evaluateModelContinuation(
                chunk.text,
                evidence: freshEvidence,
                context: AutocompleteCandidateQualityContext(
                    prompt:
                        active.modelContinuationOriginPrompt,
                    currentDraft:
                        modelContinuationOriginUserDraft(active),
                    continuationPrefix: admittedPrefix
                )
            )
        guard combinedQuality.acceptedText != nil else {
            let quality = combinedQuality
            let reason = quality.rejectionReason?.rawValue ?? "candidateQualityRejected"
            abandonInFlightTopUp(
                in: owningSlot,
                active: &active
            )
            if provesExistingChunkTerminalBoundary,
               topUpHasNoVisibleLexicalContent(chunk.text) {
                active.chunk0TerminalBoundaryProvenByTopUp = true
            }
            let fittedOutcome = rotateDisplayIdentityIfVisibleSuggestionChanged(
                from: visibleSuggestionBeforeTopUp,
                active: &active
            )
            return finish(
                active,
                fittedOutcome: fittedOutcome,
                preserveTabCaptureDuringTopUpGap: preserveTabCaptureForTopUpDisplay,
                decisions: [
                    decision(
                        "model.topUpDropped",
                        fields: rawChunkAvailabilityFields(
                            text: chunk.text,
                            facts: chunk.facts,
                            fieldPrefix: "modelEvidence.chunk1.",
                            action: "ignore",
                            reason: reason,
                            quality: quality
                        )
                    ),
                ]
            )
        }
        let normalizedChunk = NormalizedModelChunk(
            text: chunk.text,
            facts: freshEvidence,
            factsSource:
                freshEvidence == nil
                    ? .unavailable
                    : .modelChunk,
            quality: combinedQuality
        )
        let boundaryNormalized = normalizeBoundaryWhitespace(
            in: normalizedChunk,
            after: request.prompt,
            chunkName: active.chunk0.isEmpty ? "chunk0" : "chunk1"
        )
        guard let displayChunk = boundaryNormalized.chunk else {
            abandonInFlightTopUp(
                in: owningSlot,
                active: &active
            )
            if provesExistingChunkTerminalBoundary {
                // Boundary normalization can erase only inline whitespace here.
                // That empty sample proves chunk0 ended without contributing
                // rejected lexical content to the candidate.
                active.chunk0TerminalBoundaryProvenByTopUp = true
            }
            let fittedOutcome = rotateDisplayIdentityIfVisibleSuggestionChanged(
                from: visibleSuggestionBeforeTopUp,
                active: &active
            )
            return finish(
                active,
                fittedOutcome: fittedOutcome,
                preserveTabCaptureDuringTopUpGap: preserveTabCaptureForTopUpDisplay,
                decisions: [
                    decision(
                        "model.topUpDropped",
                        fields: [
                            "inlineAvailability.policy": Self.inlineAvailabilityPolicyName,
                            "inlineAvailability.action": "ignore",
                            "inlineAvailability.reason": "boundaryWhitespaceConsumedReturnedChunk",
                            "candidate.rawText": normalizedChunk.text,
                            "candidate.rawLength": String(normalizedChunk.text.count),
                        ]
                    ),
                ] + boundaryNormalized.decisions
            )
        }
        if provesExistingChunkTerminalBoundary {
            active.chunk0TerminalBoundaryProvenByTopUp = true
        }
        let completedDisplayChunk: NormalizedModelChunk?
        if owningSlot == .chunk0 {
            guard let typedAhead = topUpTypedAhead(
                active: active,
                topUp: topUp
            ) else {
                abandonInFlightTopUp(
                    in: owningSlot,
                    active: &active
                )
                return finish(
                    active,
                    decisions: [
                        decision(
                            "model.topUpDropped",
                            fields: [
                                "inlineAvailability.reason":
                                    "requestOwnedChunkNoLongerExtendsRequestPrompt",
                            ]
                        ),
                    ]
                )
            }
            switch reconcileInFlightChunk(
                displayChunk,
                typedAhead: typedAhead,
                after: topUp.request.prompt
            ) {
            case .candidate(let remainder):
                completedDisplayChunk = remainder
            case .awaitingConsumedPrefix:
                active.chunk0ModelState = .completed
                active.chunk0 = ""
                active.chunk0Facts = nil
                active.chunk0FactsSource = .unavailable
                completedDisplayChunk = nil
            case .incompatible:
                abandonInFlightTopUp(
                    in: owningSlot,
                    active: &active
                )
                return finish(
                    active,
                    decisions: [
                        decision(
                            "model.topUpDropped",
                            fields: [
                                "inlineAvailability.reason":
                                    "requestOwnedChunkDivergedFromConsumedPrefix",
                            ]
                        ),
                    ]
                )
            }
        } else {
            completedDisplayChunk = displayChunk
        }

        let latestCompletedDisplayChunk = completedDisplayChunk

        switch owningSlot {
        case .chunk0:
            if let latestCompletedDisplayChunk {
                guard AutocompleteUTF8Text.hasPrefix(
                    active.chunk0,
                    in: latestCompletedDisplayChunk.text
                ) else {
                    abandonInFlightTopUp(
                        in: owningSlot,
                        active: &active
                    )
                    return finish(
                        active,
                        decisions: [
                            decision(
                                "model.topUpDropped",
                                fields: [
                                    "inlineAvailability.reason":
                                        "completedTopUpDidNotPreserveAdmittedPrefix",
                                ]
                            ),
                        ]
                    )
                }
                active.chunk0 = latestCompletedDisplayChunk.text
                active.chunk0Facts = latestCompletedDisplayChunk.facts
                active.chunk0FactsSource =
                    latestCompletedDisplayChunk.factsSource
            } else {
                active.chunk0 = ""
                active.chunk0Facts = nil
                active.chunk0FactsSource = .unavailable
            }
            active.chunk0ModelState = .completed
            active.chunk0TerminalBoundaryProvenByTopUp = false

        case .chunk1:
            if active.chunk0.isEmpty {
                active.chunk0 = latestCompletedDisplayChunk?.text ?? ""
                active.chunk0Facts = latestCompletedDisplayChunk?.facts
                active.chunk0FactsSource =
                    latestCompletedDisplayChunk?.factsSource ?? .unavailable
                active.chunk0ModelState = .completed
                active.chunk0TerminalBoundaryProvenByTopUp = false
                active.chunk1 = nil
                active.chunk1Facts = nil
                active.chunk1FactsSource = nil
                active.chunk1ModelState = .absent
            } else {
                active.chunk1 = latestCompletedDisplayChunk?.text
                active.chunk1Facts = latestCompletedDisplayChunk?.facts
                active.chunk1FactsSource =
                    latestCompletedDisplayChunk?.factsSource
                active.chunk1ModelState =
                    latestCompletedDisplayChunk == nil
                        ? .absent
                        : .completed
            }
        }
        let fittedOutcome = rotateDisplayIdentityIfVisibleSuggestionChanged(
            from: visibleSuggestionBeforeTopUp,
            active: &active
        )
        let topUpResult = ensureTopUpIfPolicyRequests(
            for: &active,
            fittedOutcome: fittedOutcome
        )
        let topUpDecisions: [AutocompleteSessionDecision] = topUpResult.request.map { request in
            [
                modelTopUpRequestedDecision(
                    request,
                    context: "topUpChunkReceived",
                    evaluation: topUpResult.evaluation,
                    opportunityID: active.opportunityID
                ),
            ]
        } ?? []
        return finish(
            active,
            modelRequest: topUpResult.request,
            fittedOutcome: fittedOutcome,
            preserveTabCaptureDuringTopUpGap: preserveTabCaptureForTopUpDisplay,
            decisions: [
                decision(
                    "candidate.qualityAccepted",
                    fields: candidateQualityFields(displayChunk.quality).merging(
                        authorizationDiagnosticFields(active: active)
                    ) { current, _ in current }
                ),
            ] + boundaryNormalized.decisions + topUpDecisions
        )
    }

    private mutating func rotateDisplayIdentityIfVisibleSuggestionChanged(
        from previousKey: AutocompleteVisibleSuggestionKey?,
        active: inout ActiveSuggestion
    ) -> AutocompleteSuggestionFitOutcome {
        let fittedOutcome = displayableSuggestion(from: active)
        if previousKey != visibleSuggestionKey(from: fittedOutcome) {
            active.displayID = makeDisplayID()
        }
        return fittedOutcome
    }

    /// A one-ahead sample can prove that chunk0's last lexical unit is complete.
    /// Callers hold this fact provisionally until the combined continuation is
    /// structurally admitted. A rejected sample may commit it only when the
    /// sample has no visible lexical content at all.
    private func topUpProvesChunk0TerminalBoundary(
        text: String,
        facts: InferenceTokenDistributionFacts?
    ) -> Bool {
        if let first = text.first {
            guard !leadingCharacterRequiresPreviousBase(first) else {
                return false
            }
            if first.isLetter || first.isNumber {
                return false
            }
            if ["'", "’", "-", "_"].contains(first),
               text.dropFirst().first.map({ $0.isLetter || $0.isNumber }) == true {
                return false
            }
            return true
        }
        switch facts?.generationTermination {
        case .stopToken, .inlineBoundary:
            return true
        case .visibleTokenBudget,
             .healingReplayLimit,
             .modelTokenLimit,
             .producerCancelled,
             .streamEnded,
             .none:
            return false
        }
    }

    private func leadingCharacterRequiresPreviousBase(
        _ character: Character
    ) -> Bool {
        character.unicodeScalars.contains { scalar in
            if scalar.properties.isEmojiModifier {
                return true
            }
            switch scalar.properties.generalCategory {
            case .nonspacingMark,
                 .spacingMark,
                 .enclosingMark,
                 .format:
                return true
            default:
                return false
            }
        }
    }

    private func topUpHasNoVisibleLexicalContent(_ text: String) -> Bool {
        let inlinePrefix = AutocompleteTextUnit.inlineSuggestionPrefix(
            from: text
        )
        return !inlinePrefix.contains {
            $0.isLetter || $0.isNumber
        }
    }

    public mutating func fail(
        _ request: AutocompleteModelRequest
    ) -> AutocompleteSessionUpdate {
        switch state {
        case .idle:
            return .unchanged

        case .waitingInitial(let waiting):
            guard waiting.request.id == request.id else {
                return .unchanged
            }
            state = .idle
            return .clear

        case .hiddenInitial:
            return .unchanged

        case .active(var active):
            if active.inFlightInitial?.request.id == request.id {
                active.chunk0ModelState =
                    .provenPrefixWithoutCompletedAnchor
                return finish(
                    active,
                    decisions: [
                        decision(
                            "model.initialCompletionHeld",
                            fields: [
                                "reason": "initialRequestFailed",
                                "retainedProvenPrefix": "true",
                            ]
                        ),
                    ]
                )
            }
            guard active.inFlightTopUp?.request.id == request.id,
                  let owningSlot = active.inFlightTopUpSlot else {
                return .unchanged
            }
            let preserveTabCaptureForTopUpDisplay = active.preserveTabCaptureUntilTopUpDisplay
            abandonInFlightTopUp(
                in: owningSlot,
                active: &active
            )
            return finish(
                active,
                preserveTabCaptureDuringTopUpGap: preserveTabCaptureForTopUpDisplay
            )
        }
    }

    mutating func startProjectedInitialModelRequest(
        prompt: String,
        promptPrefix: String,
        promptUserDraft: String,
        promptContextFrameID: String?,
        surroundingContextObservationRevision: UInt64?,
        promptCapacityFallback:
            WritingPromptCapacityFallback?,
        promptProjectionConstraints: WritingPromptProjectionConstraints,
        generationPolicy: AutocompleteGenerationPolicy,
        surface: SuggestionSurfaceState,
        placement: SuggestionPlacement?,
        displaySuspendedUntilSurfaceProof: Bool,
        modelSchedulingPolicy: AutocompleteModelSchedulingPolicy = .replaceActiveRequest,
        cancellationCachePolicy: AutocompleteCancellationCachePolicy,
        clearSurfaceID: String?,
        decisionName: String = "model.initialRequest",
        reason: String,
        tabCapture:
            AutocompleteTabCaptureUpdate? = nil,
        extraFields: @autoclosure () -> [String: String] = [:],
        decisions: [AutocompleteSessionDecision] = []
    ) -> AutocompleteSessionUpdate {
        let request = makeModelRequest(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            surroundingContextObservationRevision:
                surroundingContextObservationRevision,
            prompt: prompt,
            requiredPromptSuffix: promptUserDraft,
            promptCapacityFallback:
                promptCapacityFallback,
            capacityFallbackPromptUserDraft:
                promptUserDraft,
            generationPolicy: generationPolicy
        )
        state = .waitingInitial(WaitingInitial(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            draft: surface.draft,
            prompt: prompt,
            promptUserDraft: promptUserDraft,
            requestPromptContextFrameID:
                promptContextFrameID,
            requestSurroundingContextObservationRevision:
                surroundingContextObservationRevision,
            promptCapacityFallback:
                promptCapacityFallback,
            promptProjectionConstraints: promptProjectionConstraints,
            generationPolicy: generationPolicy,
            placement: placement,
            surfaceProof: surface,
            displaySuspendedUntilSurfaceProof: displaySuspendedUntilSurfaceProof,
            isSilent: false,
            request: request,
            requestPromptPrefix: promptPrefix,
            requestPromptUserDraft: promptUserDraft,
            requestSurfaceDraft: surface.draft,
            inFlightProvenPrefix: nil
        ))
        return AutocompleteSessionUpdate(
            display: .clear,
            modelRequest: request,
            modelSchedulingPolicy: modelSchedulingPolicy,
            cancellationCachePolicy: cancellationCachePolicy,
            surfaceProof: surface,
            clearSurfaceID: clearSurfaceID,
            requiredReadScope: .surfaceOnly,
            tabCapture: tabCapture,
            decisions: decisions + [
                decision(
                    decisionName,
                    fields: extraFields().merging([
                        "reason": reason,
                        "prompt": prompt,
                    ]) { current, _ in current }
                ),
            ]
        )
    }

    /// A cumulative progress prefix has no model-completed boundary from
    /// which chunk1 can continue. Once the user consumes every admitted byte,
    /// the current draft is the only valid next-generation anchor. Both Tab
    /// and manual ghost consumption use this transition so the session cannot
    /// strand an empty active candidate behind `chunk0Incomplete`.
    mutating func startFreshInitialAfterExhaustedProgressivePrefix(
        active: ActiveSuggestion,
        surface: SuggestionSurfaceState,
        placement: SuggestionPlacement?,
        displaySuspendedUntilSurfaceProof: Bool,
        tabCapture: AutocompleteTabCaptureUpdate? = nil,
        source: String,
        decisions: [AutocompleteSessionDecision]
    ) -> AutocompleteSessionUpdate {
        startProjectedInitialModelRequest(
            prompt: active.basePrompt,
            promptPrefix: active.basePromptPrefix,
            promptUserDraft: active.basePromptUserDraft,
            promptContextFrameID:
                active.promptContextFrameID,
            surroundingContextObservationRevision:
                active.surroundingContextObservationRevision,
            promptCapacityFallback:
                active.promptCapacityFallback,
            promptProjectionConstraints:
                active.promptProjectionConstraints,
            generationPolicy: active.generationPolicy,
            surface: surface,
            placement: placement,
            displaySuspendedUntilSurfaceProof:
                displaySuspendedUntilSurfaceProof,
            modelSchedulingPolicy: .replaceActiveRequest,
            cancellationCachePolicy: .preserveCache,
            clearSurfaceID: active.surfaceID,
            reason:
                "progressivePrefixExhaustedWithoutCompletedAnchor",
            tabCapture: tabCapture,
            extraFields: [
                "modelRequestPurpose":
                    "freshInitialAfterProgressivePrefix",
                "reanchorSource": source,
            ],
            decisions: decisions
        )
    }

    mutating func restartWaitingInitial(
        _ waiting: WaitingInitial,
        reason: String,
        modelSchedulingPolicy: AutocompleteModelSchedulingPolicy = .preserveActiveRequest,
        cancellationCachePolicy: AutocompleteCancellationCachePolicy = .invalidateCache,
        decisions: [AutocompleteSessionDecision]
    ) -> AutocompleteSessionUpdate {
        let request = makeModelRequest(
            surfaceID: waiting.surfaceID,
            revisionId: waiting.revisionId,
            surroundingContextObservationRevision:
                waiting
                    .requestSurroundingContextObservationRevision,
            prompt: waiting.prompt,
            requiredPromptSuffix:
                waiting.promptUserDraft,
            promptCapacityFallback:
                waiting.promptCapacityFallback,
            capacityFallbackPromptUserDraft:
                waiting.promptUserDraft,
            generationPolicy: waiting.generationPolicy
        )
        state = .waitingInitial(WaitingInitial(
            surfaceID: waiting.surfaceID,
            revisionId: waiting.revisionId,
            draft: waiting.draft,
            prompt: waiting.prompt,
            promptUserDraft: waiting.promptUserDraft,
            requestPromptContextFrameID:
                waiting.requestPromptContextFrameID,
            requestSurroundingContextObservationRevision:
                waiting
                    .requestSurroundingContextObservationRevision,
            promptCapacityFallback:
                waiting.promptCapacityFallback,
            promptProjectionConstraints: waiting.promptProjectionConstraints,
            generationPolicy: waiting.generationPolicy,
            placement: waiting.placement,
            surfaceProof: waiting.surfaceProof,
            displaySuspendedUntilSurfaceProof: waiting.displaySuspendedUntilSurfaceProof,
            isSilent: waiting.isSilent && isEmptyUserDraft(waiting.draft),
            request: request,
            requestPromptPrefix: waiting.requestPromptPrefix,
            requestPromptUserDraft: waiting.promptUserDraft,
            requestSurfaceDraft: waiting.draft,
            inFlightProvenPrefix: nil
        ))
        return AutocompleteSessionUpdate(
            display: .unchanged,
            modelRequest: request,
            modelSchedulingPolicy: modelSchedulingPolicy,
            cancellationCachePolicy: cancellationCachePolicy,
            surfaceProof: waiting.surfaceProof,
            requiredReadScope: .surfaceOnly,
            decisions: decisions + [
                decision(
                    "model.initialRequest",
                    fields: [
                        "reason": reason,
                        "prompt": waiting.prompt,
                    ]
                ),
            ]
        )
    }

    func reconcileInitialChunk(
        _ chunk: NormalizedModelChunk,
        waiting: WaitingInitial
    ) -> InitialChunkReconciliation {
        let chunkText = chunk.text
        guard AutocompleteUTF8Text.hasPrefix(
            waiting.requestPromptUserDraft,
            in: waiting.promptUserDraft
        ) else {
            return .requestLatest(
                "latestPromptUserDraftNoLongerExtendsRequestPromptUserDraft",
                [
                    decision(
                        "model.initialChunkDropped",
                        fields: [
                            "reason": "latestPromptUserDraftNoLongerExtendsRequestPromptUserDraft",
                            "requestPrompt": waiting.request.prompt,
                            "requestPromptUserDraft": waiting.requestPromptUserDraft,
                            "latestPrompt": waiting.prompt,
                            "latestPromptUserDraft": waiting.promptUserDraft,
                        ]
                    ),
                ]
            )
        }

        let typedAhead = initialRequestTypedAhead(waiting)
        guard !typedAhead.isEmpty else {
            return .useChunk(
                chunk,
                [
                    decision(
                        "model.initialChunkAccepted",
                        fields: ["reason": "exactPromptMatch"]
                    ),
                ]
            )
        }

        let canonicalChunk =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    chunkText,
                    after: waiting.request.prompt
                )
        let canonicalTypedAhead =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    typedAhead,
                    after: waiting.request.prompt
                )
        if let remainingChunk =
            AutocompleteUTF8Text.droppingPrefix(
                canonicalTypedAhead,
                from: canonicalChunk
            ) {
            return reconciledTypedAheadChunk(
                remainingChunk: remainingChunk,
                typedAhead: typedAhead,
                chunkText: chunkText,
                sourceFacts: chunk.facts,
                sourceQuality: chunk.quality,
                reason:
                    "canonicalTypedAheadMatchedChunkPrefix"
            )
        }

        if AutocompleteUTF8Text.hasPrefix(
            canonicalChunk,
            in: canonicalTypedAhead
        ) {
            return .requestLatest(
                "typedAheadAlreadyPassedReturnedChunk",
                [
                    decision(
                        "model.initialChunkDropped",
                        fields: [
                            "reason": "typedAheadAlreadyPassedReturnedChunk",
                            "typedAhead": typedAhead,
                            "chunkText": chunkText,
                        ]
                    ),
                ]
            )
        }

        return .requestLatest(
            "typedAheadDivergedFromReturnedChunk",
            [
                decision(
                    "model.initialChunkDropped",
                    fields: [
                        "reason": "typedAheadDivergedFromReturnedChunk",
                        "typedAhead": typedAhead,
                        "chunkText": chunkText,
                    ]
                ),
            ]
        )
    }

    mutating func makeModelRequest(
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64?,
        prompt: String,
        requiredPromptSuffix: String,
        promptCapacityFallback:
            WritingPromptCapacityFallback?,
        capacityFallbackPromptUserDraft: String,
        capacityFallbackModelContinuation: String = "",
        generationPolicy: AutocompleteGenerationPolicy
    ) -> AutocompleteModelRequest {
        let request = AutocompleteModelRequest(
            id: nextRequestID,
            surfaceID: surfaceID,
            revisionId: revisionId,
            surroundingContextObservationRevision:
                surroundingContextObservationRevision,
            prompt: prompt,
            requiredPromptSuffix:
                requiredPromptSuffix,
            capacityFallbackPrompt:
                capacityFallbackPrompt(
                    fallback:
                        promptCapacityFallback,
                    promptUserDraft:
                        capacityFallbackPromptUserDraft,
                    modelContinuation:
                        capacityFallbackModelContinuation
                ),
            generationPolicy: generationPolicy
        )
        nextRequestID += 1
        return request
    }

    private func capacityFallbackPrompt(
        fallback: WritingPromptCapacityFallback?,
        promptUserDraft: String,
        modelContinuation: String
    ) -> String? {
        fallback?.serializedPrompt(
            promptUserDraft: promptUserDraft,
            modelContinuation: modelContinuation
        )
    }

    func normalizedChunk(_ text: String) -> String? {
        let inlineText = AutocompleteTextUnit.inlineSuggestionPrefix(from: text)
        guard !inlineText.isEmpty,
              inlineText.contains(where: { !$0.isWhitespace }) else {
            return nil
        }
        return inlineText
    }

    func normalizedChunkAndFacts(
        text: String,
        facts: AutocompleteScopedTokenEvidence?,
        qualityContext: AutocompleteCandidateQualityContext? = nil,
        factsSource: ModelChunkFactsSource = .modelChunk,
        candidateExtent: AutocompleteCandidateExtent =
            .completedChunk
    ) -> NormalizedModelChunk? {
        guard case .accepted(let chunk) = evaluateModelChunk(
            text: text,
            evidence: facts,
            qualityContext: qualityContext,
            factsSource: factsSource,
            candidateExtent: candidateExtent
        ) else {
            return nil
        }
        return chunk
    }

    func evaluateModelChunk(
        text: String,
        facts: InferenceTokenDistributionFacts?,
        qualityContext: AutocompleteCandidateQualityContext? = nil,
        factsSource: ModelChunkFactsSource = .modelChunk,
        candidateExtent: AutocompleteCandidateExtent =
            .completedChunk
    ) -> ModelChunkQualityResult {
        let quality = AutocompleteCandidateQualityPolicy.evaluateModelContinuation(
            text,
            facts: facts,
            context: qualityContext,
            extent: candidateExtent
        )
        guard let acceptedText = quality.acceptedText else {
            return .rejected(quality)
        }
        let sourceEvidence = facts.map {
            AutocompleteScopedTokenEvidence.modelContinuation(
                text: text,
                runtimeFacts: $0
            )
        }
        let normalizedFacts = normalizedEvidence(
            quality: quality,
            sourceEvidence: sourceEvidence
        )
        return .accepted(NormalizedModelChunk(
            text: acceptedText,
            facts: normalizedFacts,
            factsSource: normalizedFacts == nil ? .unavailable : factsSource,
            quality: quality
        ))
    }

    func evaluateModelChunk(
        text: String,
        evidence: AutocompleteScopedTokenEvidence?,
        qualityContext: AutocompleteCandidateQualityContext? = nil,
        factsSource: ModelChunkFactsSource = .modelChunk,
        candidateExtent: AutocompleteCandidateExtent =
            .completedChunk
    ) -> ModelChunkQualityResult {
        let quality = AutocompleteCandidateQualityPolicy.evaluateModelContinuation(
            text,
            evidence: evidence,
            context: qualityContext,
            extent: candidateExtent
        )
        guard let acceptedText = quality.acceptedText else {
            return .rejected(quality)
        }
        let normalizedFacts = normalizedEvidence(
            quality: quality,
            sourceEvidence: evidence
        )
        return .accepted(NormalizedModelChunk(
            text: acceptedText,
            facts: normalizedFacts,
            factsSource: normalizedFacts == nil ? .unavailable : factsSource,
            quality: quality
        ))
    }

    private func normalizedEvidence(
        quality: AutocompleteCandidateQualityEvaluation,
        sourceEvidence: AutocompleteScopedTokenEvidence?
    ) -> AutocompleteScopedTokenEvidence? {
        guard let sourceEvidence else { return nil }
        guard quality.preservesTokenFacts else {
            return sourceEvidence.invalidatingScope(
                because: .unavailableAfterCandidateTransformation
            )
        }
        return sourceEvidence
    }

    func modelContinuationOriginUserDraft(
        _ active: ActiveSuggestion
    ) -> String {
        return AutocompleteUTF8Text.droppingPrefix(
            active.basePromptPrefix,
            from: active.modelContinuationOriginPrompt
        ) ?? active.basePromptUserDraft
    }

    private func initialRequestTypedAhead(_ waiting: WaitingInitial) -> String {
        AutocompleteUTF8Text.droppingPrefix(
            waiting.requestPromptUserDraft,
            from: waiting.promptUserDraft
        ) ?? ""
    }

    func promptForCurrentProof(_ active: ActiveSuggestion) -> String? {
        guard !active.pendingAcceptedText.isEmpty else { return active.basePrompt }
        guard let promptUserDraft = promptUserDraftForCurrentProof(active) else { return nil }
        return active.basePromptPrefix + promptUserDraft
    }

    func promptUserDraftForCurrentProof(_ active: ActiveSuggestion) -> String? {
        guard !active.pendingAcceptedText.isEmpty else { return active.basePromptUserDraft }
        return AutocompleteUTF8Text.droppingSuffix(
            active.pendingAcceptedText,
            from: active.basePromptUserDraft
        )
    }

    func canAdvance(active: ActiveSuggestion, acceptedText: String) -> Bool {
        AutocompleteUTF8Text.hasPrefix(
            acceptedText,
            in: active.chunk0 + (active.chunk1 ?? "")
        )
    }

    func advance(active: inout ActiveSuggestion, acceptedText: String) -> Bool {
        guard canAdvance(active: active, acceptedText: acceptedText) else {
            return false
        }
        active.basePrompt += acceptedText
        active.basePromptUserDraft += acceptedText
        active.pendingAcceptedText += acceptedText
        return consumeSuggestion(
            active: &active,
            text: acceptedText,
            partialFactsSource: .inheritedFromAcceptedChunk,
            consumptionKind: .tabAcceptance
        )
    }

    func normalizeBoundaryWhitespace(
        in chunk: NormalizedModelChunk,
        after prompt: String,
        chunkName: String
    ) -> (chunk: NormalizedModelChunk?, decisions: [AutocompleteSessionDecision]) {
        guard chunk.text.first.map(isInlineBoundaryWhitespace) == true else {
            return (chunk, [])
        }

        let normalizedText =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    chunk.text,
                    after: prompt
                )
        let removedCount = max(
            0,
            chunk.text.count - normalizedText.count
        )
        let promptAlreadyEndsWithWhitespace =
            prompt.last.map(isInlineBoundaryWhitespace) ==
                true

        guard !AutocompleteUTF8Text.equals(
            normalizedText,
            chunk.text
        ) else {
            return (chunk, [])
        }

        let scopedFacts = AutocompleteTokenEvidenceProjection.keepingSuffix(
            normalizedText,
            from: chunk.text,
            facts: chunk.facts
        )
        guard !normalizedText.isEmpty else {
            return (
                nil,
                [
                    decision(
                        "model.boundaryWhitespaceConsumed",
                        fields: [
                            "reason": promptAlreadyEndsWithWhitespace
                                ? "promptAlreadyEndsWithWhitespace"
                                : "canonicalizedLeadingWhitespace",
                            "chunk": chunkName,
                            "removedLeadingWhitespaceLength": String(removedCount),
                            "originalText": chunk.text,
                            "normalizedText": normalizedText,
                            "result": "empty",
                        ]
                    ),
                ]
            )
        }
        // The whole model continuation was admitted before boundary
        // canonicalization. Re-evaluating this suffix turns a harmless text
        // projection into a second candidate-quality gate and can revoke the
        // original decision solely because its first token changed.
        let normalizedChunk = NormalizedModelChunk(
            text: normalizedText,
            facts: scopedFacts,
            factsSource: scopedFacts == nil ? .unavailable : chunk.factsSource,
            quality: chunk.quality
        )

        return (
            normalizedChunk,
            [
                decision(
                    "model.boundaryWhitespaceConsumed",
                    fields: [
                        "reason": promptAlreadyEndsWithWhitespace
                            ? "promptAlreadyEndsWithWhitespace"
                            : "canonicalizedLeadingWhitespace",
                        "chunk": chunkName,
                        "removedLeadingWhitespaceLength": String(removedCount),
                        "originalText": chunk.text,
                        "normalizedText": normalizedChunk.text,
                        "result": "accepted",
                    ]
                ),
            ]
        )
    }

    func reconciledTypedAheadChunk(
        remainingChunk: String,
        typedAhead: String,
        chunkText: String,
        sourceFacts: AutocompleteScopedTokenEvidence?,
        sourceQuality: AutocompleteCandidateQualityEvaluation,
        reason: String
    ) -> InitialChunkReconciliation {
        guard normalizedChunk(remainingChunk) != nil else {
            return .requestLatest(
                "typedAheadConsumedReturnedChunk",
                [
                    decision(
                        "model.initialChunkDropped",
                        fields: [
                            "reason": "typedAheadConsumedReturnedChunk",
                            "typedAhead": typedAhead,
                            "chunkText": chunkText,
                            "tokenFactsSource": sourceFacts == nil
                                ? ModelChunkFactsSource.unavailable.rawValue
                                : ModelChunkFactsSource.inheritedFromTypedAheadChunk.rawValue,
                        ]
                    ),
                ]
            )
        }
        let scopedFacts = AutocompleteTokenEvidenceProjection.keepingSuffix(
            remainingChunk,
            from: chunkText,
            facts: sourceFacts
        )
        let normalizedRemainingChunk = NormalizedModelChunk(
            text: remainingChunk,
            facts: scopedFacts,
            factsSource: scopedFacts == nil
                ? .unavailable
                : .inheritedFromTypedAheadChunk,
            quality: sourceQuality
        )
        return .useChunk(
            normalizedRemainingChunk,
            [
                decision(
                    "model.initialChunkReconciled",
                    fields: [
                        "reason": reason,
                        "typedAhead": typedAhead,
                        "remainingChunk": normalizedRemainingChunk.text,
                        "tokenFactsSource": normalizedRemainingChunk.factsSource.rawValue,
                    ]
                ),
            ]
        )
    }

    func isInlineBoundaryWhitespace(_ character: Character) -> Bool {
        AutocompleteBoundaryWhitespace.isInlineBoundaryWhitespace(character)
    }

    func consumeSuggestion(
        active: inout ActiveSuggestion,
        text: String,
        partialFactsSource: ModelChunkFactsSource,
        consumptionKind: RestorableConsumptionKind
    ) -> Bool {
        let combinedSuggestion = active.chunk0 + (active.chunk1 ?? "")
        guard AutocompleteUTF8Text.hasPrefix(
            text,
            in: combinedSuggestion
        ) else {
            return false
        }

        var remainingText = text
        while !remainingText.isEmpty {
            if active.chunk0.isEmpty {
                guard promoteChunk1ToChunk0(active: &active) else {
                    return false
                }
                continue
            }

            if remainingText.utf8.count < active.chunk0.utf8.count {
                let originalChunk0 = active.chunk0
                let originalFacts = active.chunk0Facts
                let consumedText = remainingText
                guard let remainingChunk0 =
                        AutocompleteUTF8Text.droppingPrefix(
                            consumedText,
                            from: originalChunk0
                        ) else {
                    return false
                }
                let consumedFacts = AutocompleteTokenEvidenceProjection.keepingPrefix(
                    consumedText,
                    from: originalChunk0,
                    facts: originalFacts
                )
                appendRestorableConsumedSegment(
                    text: consumedText,
                    facts: consumedFacts,
                    factsSource: partialFactsSource,
                    consumptionKind: consumptionKind,
                    chunkTransition: .prependToCurrentChunk,
                    active: &active
                )
                active.chunk0 = remainingChunk0
                active.chunk0Facts = AutocompleteTokenEvidenceProjection.droppingPrefix(
                    consumedText,
                    from: originalChunk0,
                    facts: originalFacts
                )
                active.chunk0FactsSource = active.chunk0Facts == nil
                    ? .unavailable
                    : partialFactsSource
                remainingText.removeAll()
                continue
            }

            let consumedText = active.chunk0
            guard let nextRemainingText =
                    AutocompleteUTF8Text.droppingPrefix(
                        consumedText,
                        from: remainingText
                    ) else {
                return false
            }
            let originalChunk0ModelState = active.chunk0ModelState
            let promotedChunk = active.chunk1.map {
                RestorableSuggestionChunk(
                    text: $0,
                    facts: active.chunk1Facts,
                    factsSource: active.chunk1FactsSource ?? .unavailable
                )
            }
            let chunkTransition: RestorableChunkTransition
            if let promotedChunk {
                chunkTransition = .restorePromotedChunk1(
                    promotedChunk,
                    originalChunk0ModelState:
                        originalChunk0ModelState
                )
            } else {
                switch originalChunk0ModelState {
                case .completed:
                    chunkTransition =
                        .restoreBeforeCompletedSuccessor(
                            originalChunk0ModelState:
                                originalChunk0ModelState
                        )
                case .inFlightInitial,
                     .inFlightTopUp,
                     .provenPrefixWithoutCompletedAnchor:
                    chunkTransition = .prependToCurrentChunk
                }
            }
            appendRestorableConsumedSegment(
                text: consumedText,
                facts: active.chunk0Facts,
                factsSource: partialFactsSource,
                consumptionKind: consumptionKind,
                chunkTransition: chunkTransition,
                active: &active
            )
            remainingText = nextRemainingText
            active.chunk0.removeAll()
            active.chunk0Facts = nil
            active.chunk0FactsSource = .unavailable
            _ = promoteChunk1ToChunk0(active: &active)
        }
        active.logicalCandidateConsumedPrefix += text
        return true
    }

    func appendRestorableConsumedSegment(
        text: String,
        facts: AutocompleteScopedTokenEvidence?,
        factsSource: ModelChunkFactsSource,
        consumptionKind: RestorableConsumptionKind,
        chunkTransition: RestorableChunkTransition,
        active: inout ActiveSuggestion
    ) {
        guard !text.isEmpty else { return }
        active.restorableConsumedSegments.append(RestorableConsumedSuggestionSegment(
            text: text,
            facts: facts,
            factsSource: facts == nil ? .unavailable : factsSource,
            consumptionKind: consumptionKind,
            chunkTransition: chunkTransition
        ))
    }

    func promoteChunk1ToChunk0(active: inout ActiveSuggestion) -> Bool {
        guard let chunk1 = active.chunk1 else { return false }
        active.chunk0 = chunk1
        active.chunk0Facts = active.chunk1Facts
        active.chunk0FactsSource = active.chunk1FactsSource ?? .unavailable
        switch active.chunk1ModelState {
        case .completed:
            active.chunk0ModelState = .completed
        case .inFlightTopUp(let topUp):
            active.chunk0ModelState = .inFlightTopUp(topUp)
        case .provenPrefixWithoutCompletedAnchor:
            active.chunk0ModelState =
                .provenPrefixWithoutCompletedAnchor
        case .absent:
            active.chunk0ModelState =
                active.chunk1FactsSource == .modelProvenPrefix
                    ? .provenPrefixWithoutCompletedAnchor
                    : .completed
        }
        active.chunk0TerminalBoundaryProvenByTopUp = false
        active.chunk1 = nil
        active.chunk1Facts = nil
        active.chunk1FactsSource = nil
        active.chunk1ModelState = .absent
        return true
    }

    mutating func ensureTopUp(
        for active: inout ActiveSuggestion
    ) -> AutocompleteModelRequest? {
        guard active.chunk0CanAnchorTopUp,
              active.chunk1 == nil,
              active.inFlightTopUp == nil else {
            return nil
        }

        // Product prompt ceilings constrain the product-authored base prompt.
        // `chunk0` is the mandatory model continuation anchor for the single
        // one-ahead top-up; applying the base ceiling again here would disable
        // chunk1 exactly when the user's draft reaches that ceiling.
        let request = makeModelRequest(
            surfaceID: active.surfaceID,
            revisionId: active.revisionId,
            surroundingContextObservationRevision:
                active.surroundingContextObservationRevision,
            prompt: active.modelAnchorPrompt,
            requiredPromptSuffix:
                active.basePromptUserDraft +
                active.chunk0,
            promptCapacityFallback:
                active.promptCapacityFallback,
            capacityFallbackPromptUserDraft:
                active.basePromptUserDraft,
            capacityFallbackModelContinuation:
                active.chunk0,
            generationPolicy: active.generationPolicy
        )
        active.chunk1ModelState = .inFlightTopUp(InFlightTopUp(
            request: request,
            requestSurfaceDraft: expectedDraft(for: active),
            requestPromptUserDraft: active.basePromptUserDraft,
            provenPrefix: nil
        ))
        return request
    }

    @discardableResult
    public mutating func cancelInFlightModelRequest(
        matching requestID: UInt64
    ) -> Bool {
        switch state {
        case .idle:
            return false

        case .waitingInitial(let waiting):
            guard waiting.request.id == requestID else { return false }
            state = .idle
            return true

        case .hiddenInitial:
            return false

        case .active(var active):
            if active.inFlightInitial?.request.id == requestID {
                active.chunk0ModelState =
                    .provenPrefixWithoutCompletedAnchor
                state = .active(active)
                return true
            }
            guard active.inFlightTopUp?.request.id == requestID,
                  let owningSlot = active.inFlightTopUpSlot else {
                return false
            }
            abandonInFlightTopUp(
                in: owningSlot,
                active: &active
            )
            state = .active(active)
            return true
        }
    }

}
