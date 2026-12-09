import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    mutating func startInitialRequest(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        placement: SuggestionPlacement,
        cancellationCachePolicy: AutocompleteCancellationCachePolicy,
        clearSurfaceID: String? = nil,
        decisionName: String = "model.initialRequest",
        reason: String = "startOrRestart",
        extraFields: @autoclosure () -> [String: String] = [:],
        decisions: [AutocompleteSessionDecision] = []
    ) -> AutocompleteSessionUpdate {
        let promptPrefix = writing.promptPrefix

        let generationPolicy = generationPolicy(for: writing)
        let request = makeModelRequest(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            surroundingContextObservationRevision:
                writing.surroundingContextObservationRevision,
            prompt: writing.prompt,
            requiredPromptSuffix:
                writing.promptUserDraft,
            promptCapacityFallback:
                writing.promptCapacityFallback,
            capacityFallbackPromptUserDraft:
                writing.promptUserDraft,
            generationPolicy: generationPolicy
        )
        state = .waitingInitial(WaitingInitial(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            draft: surface.draft,
            prompt: writing.prompt,
            promptUserDraft: writing.promptUserDraft,
            requestPromptContextFrameID:
                writing.promptContextFrameID,
            requestSurroundingContextObservationRevision:
                writing.surroundingContextObservationRevision,
            promptCapacityFallback:
                writing.promptCapacityFallback,
            promptProjectionConstraints: writing.promptProjectionConstraints,
            generationPolicy: generationPolicy,
            placement: placement,
            surfaceProof: surface,
            displaySuspendedUntilSurfaceProof: false,
            isSilent: false,
            request: request,
            requestPromptPrefix: promptPrefix,
            requestPromptUserDraft: writing.promptUserDraft,
            requestSurfaceDraft: surface.draft,
            inFlightProvenPrefix: nil
        ))
        return AutocompleteSessionUpdate(
            display: .clear,
            modelRequest: request,
            modelSchedulingPolicy: .replaceActiveRequest,
            cancellationCachePolicy: cancellationCachePolicy,
            surfaceProof: surface,
            clearSurfaceID: clearSurfaceID ?? surface.surfaceID,
            requiredReadScope: .surfaceOnly,
            decisions: decisions + [
                decision(
                    decisionName,
                    fields: extraFields().merging([
                        "reason": reason,
                        "prompt": writing.prompt,
                    ]) { current, _ in current }
                ),
            ]
        )
    }

    mutating func updateNonDisplayReadyDraft(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState
    ) -> AutocompleteSessionUpdate {
        switch state {
        case .waitingInitial(var waiting):
            guard waiting.surfaceID == surface.surfaceID else {
                return startDisplaySuspendedInitialRequest(
                    writing: writing,
                    surface: surface,
                    cancellationCachePolicy: .invalidateCache,
                    clearSurfaceID: waiting.surfaceID
                )
            }
            guard surface.revisionId >= waiting.revisionId else {
                return .unchanged
            }
            guard writingExtendsRequest(
                writing,
                requestPromptPrefix: waiting.requestPromptPrefix,
                requestPromptUserDraft: waiting.requestPromptUserDraft,
                requestPromptContextFrameID:
                    waiting.requestPromptContextFrameID,
                requestSurroundingContextObservationRevision:
                    waiting
                        .requestSurroundingContextObservationRevision,
                requestPromptCapacityFallback:
                    waiting.promptCapacityFallback,
                generationPolicy: waiting.generationPolicy
            ) else {
                return startDisplaySuspendedInitialRequest(
                    writing: writing,
                    surface: surface,
                    cancellationCachePolicy: .preserveCache,
                    clearSurfaceID: waiting.surfaceID
                )
            }
            let typedAhead =
                AutocompleteUTF8Text.droppingPrefix(
                    waiting.requestPromptUserDraft,
                    from: writing.promptUserDraft
                ) ?? ""
            if shouldImmediatelyReanchorSilentInitialRequest(waiting: waiting, typedAhead: typedAhead) {
                let cachePolicy = AutocompleteCancellationCachePolicy.preserveCache
                let reanchorFields = silentInitialTypedAheadReanchorFields(
                    waiting: waiting,
                    typedAhead: typedAhead,
                    latestPrompt: writing.prompt,
                    latestPromptUserDraft: writing.promptUserDraft,
                    placement: surface.placement,
                    canInject: surface.canInject,
                    cachePolicy: cachePolicy
                )
                return startDisplaySuspendedInitialRequest(
                    writing: writing,
                    surface: surface,
                    cancellationCachePolicy: cachePolicy,
                    clearSurfaceID: waiting.surfaceID,
                    reason: "typedAheadStartedDuringSilentInitialRequest",
                    extraFields: reanchorFields,
                    decisions: [
                        decision(
                            "model.initialRequestReanchored",
                            fields: reanchorFields.merging([
                                "reason": "typedAheadStartedDuringSilentInitialRequest",
                            ]) { current, _ in current }
                        ),
                    ]
                )
            }
            let generationPolicy = generationPolicy(for: writing)
            waiting.revisionId = surface.revisionId
            waiting.draft = surface.draft
            waiting.prompt = writing.prompt
            waiting.promptUserDraft = writing.promptUserDraft
            waiting.promptCapacityFallback =
                writing.promptCapacityFallback
            waiting.promptProjectionConstraints =
                writing.promptProjectionConstraints
            waiting.generationPolicy = generationPolicy
            waiting.placement = surface.placement
            waiting.surfaceProof = surface
            waiting.displaySuspendedUntilSurfaceProof = true
            state = .waitingInitial(waiting)
            var decisions: [AutocompleteSessionDecision] = []
            if !AutocompleteUTF8Text.equals(
                writing.promptUserDraft,
                waiting.requestPromptUserDraft
            ) {
                decisions.append(decision(
                    "model.initialRequestPreserved",
                    fields: [
                        "reason": "latestPromptUserDraftExtendsActiveRequestWhileDisplayReadinessPending",
                        "requestPrompt": waiting.request.prompt,
                        "requestPromptUserDraft": waiting.requestPromptUserDraft,
                        "latestPrompt": writing.prompt,
                        "latestPromptUserDraft": writing.promptUserDraft,
                        "promptContextFrameID": writing.promptContextFrameID ?? "nil",
                    ]
                ))
            }
            decisions.append(decision(
                "surface.recheckedWaitingInitial",
                fields: [
                    "reason": "typedDraftWaitingForDisplayReadiness",
                    "isSilent": bool(waiting.isSilent),
                    "requestPrompt": waiting.request.prompt,
                    "latestPrompt": writing.prompt,
                ]
            ))
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: surface,
                requiredReadScope: .surfaceOnly,
                decisions: decisions
            )

        case .hiddenInitial(var hidden):
            guard hidden.surfaceID == surface.surfaceID else {
                return startDisplaySuspendedInitialRequest(
                    writing: writing,
                    surface: surface,
                    cancellationCachePolicy: .invalidateCache,
                    clearSurfaceID: hidden.surfaceID
                )
            }
            guard surface.revisionId >= hidden.revisionId else {
                return .unchanged
            }
            guard writingExtendsRequest(
                writing,
                requestPromptPrefix: hidden.requestPromptPrefix,
                requestPromptUserDraft: hidden.chunkPromptUserDraft,
                requestPromptContextFrameID:
                    hidden.promptContextFrameID,
                requestSurroundingContextObservationRevision:
                    hidden.surroundingContextObservationRevision,
                requestPromptCapacityFallback:
                    hidden.promptCapacityFallback,
                generationPolicy: hidden.generationPolicy
            ) else {
                return startDisplaySuspendedInitialRequest(
                    writing: writing,
                    surface: surface,
                    cancellationCachePolicy: .preserveCache,
                    clearSurfaceID: hidden.surfaceID
                )
            }
            guard hiddenInitialCanPromoteLater(
                hidden,
                promptUserDraft: writing.promptUserDraft,
                promptContextFrameID:
                    writing.promptContextFrameID,
                surface: surface,
                generationPolicy: generationPolicy(for: writing)
            ) else {
                return startDisplaySuspendedInitialRequest(
                    writing: writing,
                    surface: surface,
                    cancellationCachePolicy: .preserveCache,
                    clearSurfaceID: hidden.surfaceID
                )
            }
            hidden.revisionId = surface.revisionId
            hidden.draft = surface.draft
            hidden.prompt = writing.prompt
            hidden.promptUserDraft = writing.promptUserDraft
            hidden.promptCapacityFallback =
                writing.promptCapacityFallback
            hidden.promptProjectionConstraints =
                writing.promptProjectionConstraints
            hidden.generationPolicy = generationPolicy(for: writing)
            hidden.placement = surface.placement
            hidden.surfaceProof = surface
            state = .hiddenInitial(hidden)
            return AutocompleteSessionUpdate(
                display: .clear,
                surfaceProof: surface,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "surface.recheckedHiddenInitial",
                        fields: ["reason": "typedDraftWaitingForDisplayReadiness"]
                    ),
                ]
            )

        case .active(var active):
            return updateActiveNonDisplayReadyDraft(
                writing: writing,
                surface: surface,
                active: &active
            )

        case .idle:
            return startDisplaySuspendedInitialRequest(
                writing: writing,
                surface: surface,
                cancellationCachePolicy: .invalidateCache
            )
        }
    }

    mutating func updateActiveNonDisplayReadyDraft(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        active: inout ActiveSuggestion
    ) -> AutocompleteSessionUpdate {
        let hadPendingAcceptedTextBeforeProof = !active.pendingAcceptedText.isEmpty
        let proofReconciliation = reconcileActiveSurfaceProof(
            writing: writing,
            surface: surface,
            active: &active,
            displayReadiness: .suspended
        )
        switch proofReconciliation {
        case .differentSurface(let clearSurfaceID):
            return startDisplaySuspendedInitialRequest(
                writing: writing,
                surface: surface,
                cancellationCachePolicy: .invalidateCache,
                clearSurfaceID: clearSurfaceID
            )

        case .staleRevision:
            return .unchanged

        case .proofFailed:
            return startDisplaySuspendedInitialRequest(
                writing: writing,
                surface: surface,
                cancellationCachePolicy: .preserveCache,
                decisions: [
                    decision(
                        "surface.activeDropped",
                        fields: [
                            "reason": "nonRenderableProofFailed",
                            "reconciliationOutcome": "proofFailed",
                            "lifecycleOutcome": "proofFailure",
                        ].merging(
                            authorizationDiagnosticFields(active: active)
                        ) { current, _ in current }
                    ),
                ]
            )

        case .writingMismatch:
            return startDisplaySuspendedInitialRequest(
                writing: writing,
                surface: surface,
                cancellationCachePolicy: .preserveCache,
                decisions: [
                    decision(
                        "surface.activeDropped",
                        fields: [
                            "reason": "nonRenderableWritingMismatch",
                            "reconciliationOutcome": "writingMismatch",
                            "lifecycleOutcome": "contradiction",
                        ].merging(
                            authorizationDiagnosticFields(active: active)
                        ) { current, _ in current }
                    ),
                ]
            )

        case .waitingForFullProof:
            state = .active(active)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: active.surfaceProof,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "surface.waitingForAcceptedDraftProof",
                        fields: ["reason": "liveProofHasNotCaughtProjectedDraft"]
                    ),
                ]
            )

        case .proven(let reconciliation):
            return finish(
                active,
                preserveTabCaptureDuringTopUpGap: hadPendingAcceptedTextBeforeProof ||
                    active.preserveTabCaptureUntilTopUpDisplay,
                decisions: reconciliation.writingMatchDecisions + [
                    decision(
                        "surface.recheckedActive",
                        fields: [
                            "reason": "surfaceProofNotRenderable",
                        ]
                    ),
                ]
            )
        }
    }

    mutating func updateEmptyDraft(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState
    ) -> AutocompleteSessionUpdate {
        guard surface.draft.isEmpty,
              silentInitialIsAllowed(writing: writing) else {
            let clearSurfaceID = currentSurfaceID ?? surface.surfaceID
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: AutocompleteSessionUpdate(
                display: .clear,
                modelSchedulingPolicy: .cancelActiveRequest,
                cancellationCachePolicy: .invalidateCache,
                surfaceProof: surface,
                clearSurfaceID: clearSurfaceID,
                requiredReadScope: .fullContext,
                decisions: [
                    decision(
                        "candidate.dropped",
                        fields: ["reason": "emptyDraft"]
                    ),
                ]
                )
            )
        }

        switch state {
        case .waitingInitial(var waiting)
            where waiting.isSilent &&
            waiting.surfaceID == surface.surfaceID &&
            AutocompleteUTF8Text.equals(
                waiting.request.prompt,
                writing.prompt
            ) &&
            writing.promptPrefixMatchesExactly(
                waiting.requestPromptPrefix
            ) &&
            AutocompleteUTF8Text.equals(
                waiting.requestPromptUserDraft,
                writing.promptUserDraft
            ) &&
            waiting.requestPromptContextFrameID ==
                writing.promptContextFrameID &&
            waiting.requestSurroundingContextObservationRevision ==
                writing.surroundingContextObservationRevision &&
            waiting.promptCapacityFallback ==
                writing.promptCapacityFallback &&
            waiting.promptProjectionConstraints ==
                writing.promptProjectionConstraints &&
            waiting.generationPolicy == generationPolicy(for: writing) &&
            surface.revisionId >= waiting.revisionId:
            waiting.revisionId = surface.revisionId
            waiting.draft = surface.draft
            waiting.prompt = writing.prompt
            waiting.promptUserDraft = writing.promptUserDraft
            waiting.promptCapacityFallback =
                writing.promptCapacityFallback
            waiting.promptProjectionConstraints =
                writing.promptProjectionConstraints
            waiting.generationPolicy = generationPolicy(for: writing)
            waiting.placement = surface.placement
            waiting.surfaceProof = surface
            waiting.displaySuspendedUntilSurfaceProof = surface.placement == nil || !surface.canInject
            state = .waitingInitial(waiting)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: surface,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "surface.recheckedSilentInitial",
                        fields: ["reason": "emptyDraftSurfaceOnlyRefresh"]
                    ),
                ]
            )

        case .hiddenInitial(var hidden)
            where hidden.surfaceID == surface.surfaceID &&
            AutocompleteUTF8Text.equals(
                hidden.requestPrompt,
                writing.prompt
            ) &&
            writing.promptPrefixMatchesExactly(
                hidden.requestPromptPrefix
            ) &&
            AutocompleteUTF8Text.equals(
                hidden.chunkPromptUserDraft,
                writing.promptUserDraft
            ) &&
            hidden.promptContextFrameID ==
                writing.promptContextFrameID &&
            hidden.surroundingContextObservationRevision ==
                writing.surroundingContextObservationRevision &&
            hidden.promptCapacityFallback ==
                writing.promptCapacityFallback &&
            hidden.promptProjectionConstraints ==
                writing.promptProjectionConstraints &&
            hidden.generationPolicy == generationPolicy(for: writing) &&
            surface.revisionId >= hidden.revisionId:
            hidden.revisionId = surface.revisionId
            hidden.draft = surface.draft
            hidden.prompt = writing.prompt
            hidden.promptUserDraft = writing.promptUserDraft
            hidden.promptCapacityFallback =
                writing.promptCapacityFallback
            hidden.promptProjectionConstraints =
                writing.promptProjectionConstraints
            hidden.generationPolicy = generationPolicy(for: writing)
            hidden.placement = surface.placement
            hidden.surfaceProof = surface
            state = .hiddenInitial(hidden)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: surface,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "surface.recheckedSilentInitial",
                        fields: ["reason": "emptyDraftHiddenCandidateRefresh"]
                    ),
                ]
            )

        case .waitingInitial(let waiting):
            return startSilentInitialRequest(
                writing: writing,
                surface: surface,
                clearSurfaceID: waiting.surfaceID
            )

        case .hiddenInitial(let hidden):
            return startSilentInitialRequest(
                writing: writing,
                surface: surface,
                clearSurfaceID: hidden.surfaceID
            )

        case .active(let active):
            return startSilentInitialRequest(
                writing: writing,
                surface: surface,
                clearSurfaceID: active.surfaceID
            )

        case .idle:
            return startSilentInitialRequest(
                writing: writing,
                surface: surface
            )
        }
    }

    mutating func updateEmptySurfaceProof(
        _ surface: SuggestionSurfaceState
    ) -> AutocompleteSessionUpdate? {
        switch state {
        case .waitingInitial(var waiting)
            where waiting.isSilent &&
            waiting.surfaceID == surface.surfaceID &&
            surface.revisionId >= waiting.revisionId &&
            surface.draft.isEmpty:
            if let placement = surface.placement, surface.canInject {
                waiting.placement = placement
                waiting.displaySuspendedUntilSurfaceProof = false
            } else {
                waiting.displaySuspendedUntilSurfaceProof = true
            }
            waiting.revisionId = surface.revisionId
            waiting.draft = surface.draft
            waiting.surfaceProof = surface
            state = .waitingInitial(waiting)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: surface,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "surface.recheckedSilentInitial",
                        fields: ["reason": "emptyDraftSurfaceProofRefresh"]
                    ),
                ]
            )

        case .hiddenInitial(var hidden)
            where hidden.surfaceID == surface.surfaceID &&
            surface.revisionId >= hidden.revisionId &&
            surface.draft.isEmpty:
            if let placement = surface.placement, surface.canInject {
                hidden.placement = placement
            }
            hidden.revisionId = surface.revisionId
            hidden.draft = surface.draft
            hidden.surfaceProof = surface
            state = .hiddenInitial(hidden)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: surface,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "surface.recheckedSilentInitial",
                        fields: ["reason": "emptyDraftHiddenCandidateSurfaceProofRefresh"]
                    ),
                ]
            )

        default:
            return nil
        }
    }

    mutating func startDisplaySuspendedInitialRequest(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        cancellationCachePolicy: AutocompleteCancellationCachePolicy,
        clearSurfaceID: String? = nil,
        reason: String = "displayReadinessPending",
        extraFields: @autoclosure () -> [String: String] = [:],
        decisions: [AutocompleteSessionDecision] = []
    ) -> AutocompleteSessionUpdate {
        let generationPolicy = generationPolicy(for: writing)
        let promptPrefix = writing.promptPrefix
        let request = makeModelRequest(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            surroundingContextObservationRevision:
                writing.surroundingContextObservationRevision,
            prompt: writing.prompt,
            requiredPromptSuffix:
                writing.promptUserDraft,
            promptCapacityFallback:
                writing.promptCapacityFallback,
            capacityFallbackPromptUserDraft:
                writing.promptUserDraft,
            generationPolicy: generationPolicy
        )
        state = .waitingInitial(WaitingInitial(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            draft: surface.draft,
            prompt: writing.prompt,
            promptUserDraft: writing.promptUserDraft,
            requestPromptContextFrameID:
                writing.promptContextFrameID,
            requestSurroundingContextObservationRevision:
                writing.surroundingContextObservationRevision,
            promptCapacityFallback:
                writing.promptCapacityFallback,
            promptProjectionConstraints: writing.promptProjectionConstraints,
            generationPolicy: generationPolicy,
            placement: surface.placement,
            surfaceProof: surface,
            displaySuspendedUntilSurfaceProof: true,
            isSilent: false,
            request: request,
            requestPromptPrefix: promptPrefix,
            requestPromptUserDraft: writing.promptUserDraft,
            requestSurfaceDraft: surface.draft,
            inFlightProvenPrefix: nil
        ))
        return AutocompleteSessionUpdate(
            display: .clear,
            modelRequest: request,
            modelSchedulingPolicy: .replaceActiveRequest,
            cancellationCachePolicy: cancellationCachePolicy,
            surfaceProof: surface,
            clearSurfaceID: clearSurfaceID ?? surface.surfaceID,
            requiredReadScope: .surfaceOnly,
            decisions: decisions + [
                decision(
                    "model.initialRequest",
                    fields: extraFields().merging([
                        "reason": reason,
                        "prompt": writing.prompt,
                    ]) { current, _ in current }
                ),
            ]
        )
    }

    mutating func startSilentInitialRequest(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        clearSurfaceID: String? = nil
    ) -> AutocompleteSessionUpdate {
        let generationPolicy = generationPolicy(for: writing)
        let promptPrefix = writing.promptPrefix
        let request = makeModelRequest(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            surroundingContextObservationRevision:
                writing.surroundingContextObservationRevision,
            prompt: writing.prompt,
            requiredPromptSuffix:
                writing.promptUserDraft,
            promptCapacityFallback:
                writing.promptCapacityFallback,
            capacityFallbackPromptUserDraft:
                writing.promptUserDraft,
            generationPolicy: generationPolicy
        )
        state = .waitingInitial(WaitingInitial(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            draft: surface.draft,
            prompt: writing.prompt,
            promptUserDraft: writing.promptUserDraft,
            requestPromptContextFrameID:
                writing.promptContextFrameID,
            requestSurroundingContextObservationRevision:
                writing.surroundingContextObservationRevision,
            promptCapacityFallback:
                writing.promptCapacityFallback,
            promptProjectionConstraints: writing.promptProjectionConstraints,
            generationPolicy: generationPolicy,
            placement: surface.placement,
            surfaceProof: surface,
            displaySuspendedUntilSurfaceProof: surface.placement == nil || !surface.canInject,
            isSilent: true,
            request: request,
            requestPromptPrefix: promptPrefix,
            requestPromptUserDraft: writing.promptUserDraft,
            requestSurfaceDraft: surface.draft,
            inFlightProvenPrefix: nil
        ))
        return AutocompleteSessionUpdate(
            display: .clear,
            modelRequest: request,
            modelSchedulingPolicy: .replaceActiveRequest,
            cancellationCachePolicy: .invalidateCache,
            surfaceProof: surface,
            clearSurfaceID: clearSurfaceID ?? surface.surfaceID,
            requiredReadScope: .surfaceOnly,
            decisions: [
                decision(
                    "model.silentInitialRequest",
                    fields: [
                        "reason": "emptyDraftWarmCandidate",
                        "prompt": writing.prompt,
                    ]
                ),
            ]
        )
    }

}
