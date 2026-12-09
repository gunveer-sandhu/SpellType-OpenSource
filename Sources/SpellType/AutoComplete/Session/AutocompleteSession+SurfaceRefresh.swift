import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    public mutating func updateSurface(
        _ surface: SuggestionSurfaceState
    ) -> AutocompleteSessionUpdate {
        updateSurface(surface, trustedAppendedText: nil)
    }

    mutating func updateSurface(
        _ surface: SuggestionSurfaceState,
        trustedAppendedText: String?
    ) -> AutocompleteSessionUpdate {
        if let currentSurfaceProof,
           currentSurfaceProof.surfaceID == surface.surfaceID,
           surface.revisionId < currentSurfaceProof.revisionId {
            return .unchanged
        }
        if currentSurfaceID == surface.surfaceID,
           !currentCandidateObservationMatches(surface) {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: AutocompleteSessionUpdate(
                    display: .clear,
                    modelSchedulingPolicy: .cancelActiveRequest,
                    cancellationCachePolicy: .invalidateCache,
                    surfaceProof: surface,
                    clearSurfaceID: surface.surfaceID,
                    requiredReadScope: .fullContext,
                    decisions: [
                        decision(
                            "candidate.dropped",
                            fields: [
                                "reason":
                                    "surroundingContextObservationChanged",
                            ]
                        ),
                    ]
                )
            )
        }
        if let expectedDraft = expectedDraftForSurfaceRefresh(
            surfaceID: surface.surfaceID
        ),
           let laggingSuffix = laggingSurfaceReadSuffix(
               surfaceID: surface.surfaceID,
               surfaceDraft: surface.draft,
               expectedDraft: expectedDraft
           ) {
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: currentSurfaceProof,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "surface.laggingTextMutationReadIgnored",
                        fields: [
                            "expectedDraft": expectedDraft,
                            "surfaceDraft": surface.draft,
                            "laggingSuffix": laggingSuffix,
                        ]
                    ),
                ]
            )
        }
        guard !isEmptyUserDraft(surface.draft) else {
            if let update = updateEmptySurfaceProof(surface) {
                return update
            }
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
        case .idle:
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: surface,
                requiredReadScope: .fullContext,
                routingOutcome: .idleNonEmptySurfaceRecheck,
                decisions: [
                    decision(
                        "surface.recheckedIdle",
                        fields: idleNonEmptyDraftFullContextFields(
                            surface: surface,
                            reason: "idleNonEmptyDraftNeedsFullContext"
                        )
                    ),
                ]
            )

        case .waitingInitial(var waiting):
            guard waiting.surfaceID == surface.surfaceID else {
                state = .idle
                return AutocompleteSessionUpdate(
                    display: .clear,
                    modelSchedulingPolicy: .cancelActiveRequest,
                    cancellationCachePolicy: .invalidateCache,
                    requiredReadScope: .surfaceOnly,
                    decisions: [
                        decision(
                            "surface.waitingInitialDropped",
                            fields: ["reason": "surfaceChanged"]
                        ),
                    ]
                )
            }
            guard surface.revisionId >= waiting.revisionId else {
                return .unchanged
            }
            if !AutocompleteUTF8Text.equals(
                surface.draft,
                waiting.draft
            ) {
                if let projectedSurface = boundaryWhitespaceCollapsedSurfaceProof(
                    surface,
                    expectedDraft: waiting.draft,
                    preservingProjectedGeometryFrom:
                        waiting.surfaceProof,
                    allowsMissingSuffix: {
                        AutocompleteUTF8Text.hasSuffix(
                            $0,
                            in: waiting.promptUserDraft
                        )
                    }
                ) {
                    waiting.revisionId = projectedSurface.revisionId
                    waiting.placement = projectedSurface.placement
                    waiting.surfaceProof = projectedSurface
                    waiting.displaySuspendedUntilSurfaceProof =
                        projectedSurface.placement == nil || !projectedSurface.canInject
                    let decisions = [
                        decision(
                            "surface.recheckedWaitingInitial",
                            fields: [
                                "reason":
                                    "boundaryWhitespaceCollapsedSurfaceRead",
                            ]
                        ),
                    ]
                    if let promoted =
                        promoteRetainedInitialPrefixIfReady(
                            waiting,
                            decisions: decisions
                        ) {
                        return promoted
                    }
                    state = .waitingInitial(waiting)
                    return AutocompleteSessionUpdate(
                        display: .unchanged,
                        surfaceProof: projectedSurface,
                        requiredReadScope: .surfaceOnly,
                        decisions: decisions
                    )
                }
                guard let projection = surfaceOnlyDraftProjection(
                    previousDraft: waiting.draft,
                    latestDraft: surface.draft,
                    promptUserDraft: waiting.promptUserDraft,
                    promptPrefix: waiting.requestPromptPrefix,
                    minimumPromptUserDraft: waiting.requestPromptUserDraft,
                    constraints: waiting.promptProjectionConstraints,
                    trustedAppendedText: trustedAppendedText
                ) else {
                    if let laggingSuffix = laggingSurfaceReadSuffix(
                        surfaceID: surface.surfaceID,
                        surfaceDraft: surface.draft,
                        expectedDraft: waiting.draft
                    ) {
                        waiting.placement = nil
                        waiting.displaySuspendedUntilSurfaceProof = true
                        state = .waitingInitial(waiting)
                        return AutocompleteSessionUpdate(
                            display: .unchanged,
                            surfaceProof: waiting.surfaceProof,
                            requiredReadScope: .surfaceOnly,
                            decisions: [
                                decision(
                                    "surface.recheckedWaitingInitial",
                                    fields: [
                                        "reason": "surfaceOnlyLaggingDraftRead",
                                        "waitingDraft": waiting.draft,
                                        "surfaceDraft": surface.draft,
                                        "laggingSuffix": laggingSuffix,
                                    ]
                                ),
                            ]
                        )
                    }
                    state = .idle
                    return AutocompleteSessionUpdate(
                        display: .clear,
                        modelSchedulingPolicy: .cancelActiveRequest,
                        cancellationCachePolicy: .preserveCache,
                        clearSurfaceID: surface.surfaceID,
                        requiredReadScope: .fullContext,
                        routingOutcome: .surfaceOnlyDraftDiverged,
                        decisions: [
                            decision(
                                "surface.waitingInitialDropped",
                                fields: [
                                    "reason": "surfaceOnlyDraftDiverged",
                                    "waitingDraft": waiting.draft,
                                    "surfaceDraft": surface.draft,
                                ]
                            ),
                        ]
                    )
                }
                if projection.requiresModelReanchor {
                    return startProjectedInitialModelRequest(
                        prompt: projection.prompt,
                        promptPrefix: waiting.requestPromptPrefix,
                        promptUserDraft: projection.promptUserDraft,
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
                        surface: surface,
                        placement: surface.placement,
                        displaySuspendedUntilSurfaceProof:
                            surface.placement == nil || !surface.canInject,
                        cancellationCachePolicy: .preserveCache,
                        clearSurfaceID: waiting.surfaceID,
                        decisionName: "model.initialRequestReanchored",
                        reason:
                            "promptTailWindowAdvancedDuringSurfaceOnlyRefresh",
                        extraFields: [
                            "typedAhead": projection.typedAhead,
                            "previousPromptUserDraft":
                                waiting.promptUserDraft,
                            "latestPromptUserDraft":
                                projection.promptUserDraft,
                        ]
                    )
                }
                if shouldImmediatelyReanchorSilentInitialRequest(
                    waiting: waiting,
                    typedAhead: projection.typedAhead
                ) {
                    let cachePolicy = AutocompleteCancellationCachePolicy.preserveCache
                    let reanchorFields = silentInitialTypedAheadReanchorFields(
                        waiting: waiting,
                        typedAhead: projection.typedAhead,
                        latestPrompt: projection.prompt,
                        latestPromptUserDraft: projection.promptUserDraft,
                        placement: surface.placement,
                        canInject: surface.canInject,
                        cachePolicy: cachePolicy
                    )
                    return startProjectedInitialModelRequest(
                        prompt: projection.prompt,
                        promptPrefix: waiting.requestPromptPrefix,
                        promptUserDraft: projection.promptUserDraft,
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
                        surface: surface,
                        placement: surface.placement,
                        displaySuspendedUntilSurfaceProof: surface.placement == nil || !surface.canInject,
                        modelSchedulingPolicy: .replaceActiveRequest,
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
                waiting.revisionId = surface.revisionId
                waiting.draft = surface.draft
                waiting.prompt = projection.prompt
                waiting.promptUserDraft = projection.promptUserDraft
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
                            "model.initialRequestPreserved",
                            fields: [
                                "reason": "latestPromptUserDraftExtendsActiveRequestDuringSurfaceOnlyRefresh",
                                "typedAhead": projection.typedAhead,
                                "requestPrompt": waiting.request.prompt,
                                "requestPromptUserDraft": waiting.requestPromptUserDraft,
                                "latestPrompt": waiting.prompt,
                                "latestPromptUserDraft": waiting.promptUserDraft,
                            ]
                        ),
                        decision(
                            "surface.recheckedWaitingInitial",
                            fields: [
                                "reason": "typedAheadSurfaceOnlyRefresh",
                                "typedAhead": projection.typedAhead,
                                "requestPrompt": waiting.request.prompt,
                                "latestPrompt": waiting.prompt,
                            ]
                        ),
                    ]
                )
            }
            guard let placement = surface.placement,
                  surface.canInject else {
                waiting.revisionId = surface.revisionId
                waiting.surfaceProof = surface
                waiting.displaySuspendedUntilSurfaceProof = true
                state = .waitingInitial(waiting)
                return AutocompleteSessionUpdate(
                    display: .unchanged,
                    surfaceProof: surface,
                    requiredReadScope: .surfaceOnly,
                    decisions: [
                        decision(
                            "surface.recheckedWaitingInitial",
                            fields: [
                                "reason": "surfaceProofNotRenderable",
                            ]
                        ),
                    ]
                )
            }
            waiting.revisionId = surface.revisionId
            waiting.placement = placement
            waiting.surfaceProof = surface
            waiting.displaySuspendedUntilSurfaceProof = false
            let decisions = [
                decision(
                    "surface.recheckedWaitingInitial",
                    fields: ["reason": "surfaceOnlyRefresh"]
                ),
            ]
            if let promoted = promoteRetainedInitialPrefixIfReady(
                waiting,
                decisions: decisions
            ) {
                return promoted
            }
            state = .waitingInitial(waiting)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: surface,
                requiredReadScope: .surfaceOnly,
                decisions: decisions
            )

        case .hiddenInitial(var hidden):
            guard hidden.surfaceID == surface.surfaceID else {
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: AutocompleteSessionUpdate(
                    display: .clear,
                    modelSchedulingPolicy: .cancelActiveRequest,
                    cancellationCachePolicy: .invalidateCache,
                    requiredReadScope: .fullContext,
                    decisions: [
                        decision(
                            "surface.hiddenInitialDropped",
                            fields: ["reason": "surfaceChanged"]
                        ),
                    ]
                    )
                )
            }
            guard surface.revisionId >= hidden.revisionId else {
                return .unchanged
            }
            if !AutocompleteUTF8Text.equals(
                surface.draft,
                hidden.draft
            ) {
                if let projectedSurface = boundaryWhitespaceCollapsedSurfaceProof(
                    surface,
                    expectedDraft: hidden.draft,
                    preservingProjectedGeometryFrom:
                        hidden.surfaceProof,
                    allowsMissingSuffix: {
                        AutocompleteUTF8Text.hasSuffix(
                            $0,
                            in: hidden.promptUserDraft
                        )
                    }
                ) {
                    guard let placement = projectedSurface.placement,
                          projectedSurface.canInject else {
                        hidden.revisionId = projectedSurface.revisionId
                        hidden.placement = projectedSurface.placement
                        hidden.surfaceProof = projectedSurface
                        state = .hiddenInitial(hidden)
                        return AutocompleteSessionUpdate(
                            display: .unchanged,
                            surfaceProof: projectedSurface,
                            requiredReadScope: .surfaceOnly,
                            decisions: [
                                decision(
                                    "surface.recheckedHiddenInitial",
                                    fields: [
                                        "reason": "boundaryWhitespaceCollapsedSurfaceRead",
                                    ]
                                ),
                            ]
                        )
                    }
                    if let promoted = promoteHiddenInitialIfReady(
                        hidden,
                        prompt: hidden.prompt,
                        promptUserDraft: hidden.promptUserDraft,
                        promptContextFrameID:
                            hidden.promptContextFrameID,
                        generationPolicy: hidden.generationPolicy,
                        surface: projectedSurface,
                        placement: placement
                    ) {
                        return promoted
                    }
                    hidden.revisionId = projectedSurface.revisionId
                    hidden.placement = placement
                    hidden.surfaceProof = projectedSurface
                    state = .hiddenInitial(hidden)
                    return AutocompleteSessionUpdate(
                        display: .unchanged,
                        surfaceProof: projectedSurface,
                        requiredReadScope: .surfaceOnly,
                        decisions: [
                            decision(
                                "surface.recheckedHiddenInitial",
                                fields: [
                                    "reason": "boundaryWhitespaceCollapsedSurfaceRead",
                                ]
                            ),
                        ]
                    )
                }
                guard let projection = surfaceOnlyDraftProjection(
                    previousDraft: hidden.draft,
                    latestDraft: surface.draft,
                    promptUserDraft: hidden.promptUserDraft,
                    promptPrefix: hidden.requestPromptPrefix,
                    minimumPromptUserDraft: hidden.chunkPromptUserDraft,
                    constraints: hidden.promptProjectionConstraints,
                    trustedAppendedText: trustedAppendedText
                ) else {
                    if let laggingSuffix = laggingSurfaceReadSuffix(
                        surfaceID: surface.surfaceID,
                        surfaceDraft: surface.draft,
                        expectedDraft: hidden.draft
                    ) {
                        hidden.placement = nil
                        state = .hiddenInitial(hidden)
                        return AutocompleteSessionUpdate(
                            display: .unchanged,
                            surfaceProof: hidden.surfaceProof,
                            requiredReadScope: .surfaceOnly,
                            decisions: [
                                decision(
                                    "surface.recheckedHiddenInitial",
                                    fields: [
                                        "reason": "surfaceOnlyLaggingDraftRead",
                                        "hiddenDraft": hidden.draft,
                                        "surfaceDraft": surface.draft,
                                        "laggingSuffix": laggingSuffix,
                                    ]
                                ),
                            ]
                        )
                    }
                    return terminateCurrentCandidate(
                        .staleOrSuperseded,
                        with: AutocompleteSessionUpdate(
                        display: .clear,
                        modelSchedulingPolicy: .cancelActiveRequest,
                        cancellationCachePolicy: .preserveCache,
                        clearSurfaceID: surface.surfaceID,
                        requiredReadScope: .fullContext,
                        routingOutcome: .surfaceOnlyDraftDiverged,
                        decisions: [
                            decision(
                                "surface.hiddenInitialDropped",
                                fields: [
                                    "reason": "surfaceOnlyDraftDiverged",
                                    "hiddenDraft": hidden.draft,
                                    "surfaceDraft": surface.draft,
                                ]
                            ),
                        ]
                        )
                    )
                }
                if !hiddenInitialCanPromoteLater(
                    hidden,
                    promptUserDraft:
                        projection.promptUserDraft,
                    promptContextFrameID:
                        hidden.promptContextFrameID,
                    surface: surface,
                    generationPolicy:
                        hidden.generationPolicy
                ) {
                    return restartDivergedHiddenInitial(
                        hidden,
                        prompt: projection.prompt,
                        promptUserDraft:
                            projection.promptUserDraft,
                        surface: surface,
                        placement: surface.placement
                    )
                }
                if projection.requiresModelReanchor {
                    return startProjectedInitialModelRequest(
                        prompt: projection.prompt,
                        promptPrefix: hidden.requestPromptPrefix,
                        promptUserDraft: projection.promptUserDraft,
                        promptContextFrameID:
                            hidden.promptContextFrameID,
                        surroundingContextObservationRevision:
                            hidden.surroundingContextObservationRevision,
                        promptCapacityFallback:
                            hidden.promptCapacityFallback,
                        promptProjectionConstraints:
                            hidden.promptProjectionConstraints,
                        generationPolicy: hidden.generationPolicy,
                        surface: surface,
                        placement: surface.placement,
                        displaySuspendedUntilSurfaceProof:
                            surface.placement == nil || !surface.canInject,
                        cancellationCachePolicy: .preserveCache,
                        clearSurfaceID: hidden.surfaceID,
                        decisionName: "model.initialRequestReanchored",
                        reason:
                            "promptTailWindowAdvancedDuringSurfaceOnlyRefresh",
                        extraFields: [
                            "typedAhead": projection.typedAhead,
                            "previousPromptUserDraft":
                                hidden.promptUserDraft,
                            "latestPromptUserDraft":
                                projection.promptUserDraft,
                        ]
                    )
                }
                guard let placement = surface.placement,
                      surface.canInject else {
                    hidden.revisionId = surface.revisionId
                    hidden.draft = surface.draft
                    hidden.prompt = projection.prompt
                    hidden.promptUserDraft = projection.promptUserDraft
                    hidden.placement = surface.placement
                    hidden.surfaceProof = surface
                    state = .hiddenInitial(hidden)
                    return AutocompleteSessionUpdate(
                        display: .unchanged,
                        surfaceProof: surface,
                        requiredReadScope: .surfaceOnly,
                        decisions: [
                            decision(
                                "surface.recheckedHiddenInitial",
                                fields: [
                                    "reason": "typedAheadSurfaceOnlyRefresh",
                                    "typedAhead": projection.typedAhead,
                                ]
                            ),
                        ]
                    )
                }
                if let promoted = promoteHiddenInitialIfReady(
                    hidden,
                    prompt: projection.prompt,
                    promptUserDraft: projection.promptUserDraft,
                    promptContextFrameID:
                        hidden.promptContextFrameID,
                    generationPolicy: hidden.generationPolicy,
                    surface: surface,
                    placement: placement
                ) {
                    return promoted
                }
                hidden.revisionId = surface.revisionId
                hidden.draft = surface.draft
                hidden.prompt = projection.prompt
                hidden.promptUserDraft = projection.promptUserDraft
                hidden.placement = placement
                hidden.surfaceProof = surface
                state = .hiddenInitial(hidden)
                return AutocompleteSessionUpdate(
                    display: .unchanged,
                    surfaceProof: surface,
                    requiredReadScope: .surfaceOnly,
                    decisions: [
                        decision(
                            "surface.recheckedHiddenInitial",
                            fields: [
                                "reason": "typedAheadSurfaceOnlyRefresh",
                                "typedAhead": projection.typedAhead,
                            ]
                        ),
                    ]
                )
            }
            guard let placement = surface.placement,
                  surface.canInject else {
                hidden.revisionId = surface.revisionId
                hidden.surfaceProof = surface
                state = .hiddenInitial(hidden)
                return AutocompleteSessionUpdate(
                    display: .unchanged,
                    surfaceProof: surface,
                    requiredReadScope: .surfaceOnly,
                    decisions: [
                        decision(
                            "surface.recheckedHiddenInitial",
                            fields: ["reason": "surfaceProofNotRenderable"]
                        ),
                    ]
                )
            }
            hidden.revisionId = surface.revisionId
            hidden.placement = placement
            hidden.surfaceProof = surface
            if let promotedUpdate = promoteHiddenInitialIfReady(
                hidden,
                prompt: hidden.prompt,
                promptUserDraft: hidden.promptUserDraft,
                promptContextFrameID:
                    hidden.promptContextFrameID,
                generationPolicy: hidden.generationPolicy,
                surface: surface,
                placement: placement
            ) {
                return promotedUpdate
            }
            return restartDivergedHiddenInitial(
                hidden,
                prompt: hidden.prompt,
                promptUserDraft: hidden.promptUserDraft,
                surface: surface,
                placement: placement
            )

        case .active(var active):
            if active.surfaceID == surface.surfaceID,
               surface.revisionId >= active.revisionId,
               let laggingSuffix = laggingSurfaceReadSuffix(
                   surfaceID: surface.surfaceID,
                   surfaceDraft: surface.draft,
                   expectedDraft: expectedDraft(for: active)
               ) {
                state = .active(active)
                return AutocompleteSessionUpdate(
                    display: .unchanged,
                    surfaceProof: active.surfaceProof,
                    requiredReadScope: .surfaceOnly,
                    decisions: [
                        decision(
                            "surface.recheckedActive",
                            fields: [
                                "reason": "surfaceOnlyLaggingDraftRead",
                                "activeDraft": expectedDraft(for: active),
                                "surfaceDraft": surface.draft,
                                "laggingSuffix": laggingSuffix,
                            ]
                        ),
                    ]
                )
            }
            let displayReadiness: ActiveSurfaceDisplayReadiness
            if let placement = surface.placement, surface.canInject {
                displayReadiness = .renderable(placement)
            } else {
                displayReadiness = .suspended
            }
            let hadPendingAcceptedTextBeforeProof = !active.pendingAcceptedText.isEmpty
            let proofReconciliation = reconcileActiveSurfaceOnlyProof(
                surface: surface,
                active: &active,
                displayReadiness: displayReadiness
            )
            switch proofReconciliation {
            case .differentSurface:
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: .clearHard
                )

            case .staleRevision:
                state = .active(active)
                return .unchanged

            case .proofFailed:
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: AutocompleteSessionUpdate(
                    display: .clear,
                    modelSchedulingPolicy: .cancelActiveRequest,
                    cancellationCachePolicy: .preserveCache,
                    clearSurfaceID: surface.surfaceID,
                    requiredReadScope: .fullContext,
                    decisions: [
                        decision(
                            "surface.activeDropped",
                            fields: [
                                "reason": "surfaceOnlyProofFailed",
                                "reconciliationOutcome": "proofFailed",
                                "lifecycleOutcome": "proofFailure",
                                "activeDraft": expectedDraft(for: active),
                                "surfaceDraft": surface.draft,
                            ]
                        ),
                    ]
                    )
                )

            case .writingMismatch:
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: AutocompleteSessionUpdate(
                    display: .clear,
                    modelSchedulingPolicy: .cancelActiveRequest,
                    cancellationCachePolicy: .preserveCache,
                    clearSurfaceID: surface.surfaceID,
                    requiredReadScope: .fullContext,
                    decisions: [
                        decision(
                            "surface.activeDropped",
                            fields: [
                                "reason": "surfaceOnlyWritingMismatch",
                                "reconciliationOutcome": "writingMismatch",
                                "lifecycleOutcome": "contradiction",
                                "activeDraft": expectedDraft(for: active),
                                "surfaceDraft": surface.draft,
                            ]
                        ),
                    ]
                    )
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
                            fields: [
                                "reason": "liveProofHasNotCaughtProjectedDraft",
                            ]
                        ),
                    ]
                )

            case .proven(let reconciliation):
                let previousDisplayEvaluation = activeDisplayEvaluation(
                    from: reconciliation.displayComparisonBaseline
                )
                let currentDisplayEvaluation = activeDisplayEvaluation(from: active)
                let suggestionChanged = previousDisplayEvaluation.visibleKey != currentDisplayEvaluation.visibleKey
                let exactPhysicalAcceptanceSettlement =
                    exactPhysicalAcceptanceSettlement(
                        hadPendingAcceptedTextBeforeProof:
                            hadPendingAcceptedTextBeforeProof,
                        proofKind:
                            reconciliation.resolvedSurfaceProof.proofKind,
                        active: active
                    )
                guard !active.displaySuspendedUntilSurfaceProof else {
                    return finish(
                        active,
                        fittedOutcome: currentDisplayEvaluation.fittedOutcome,
                        exactPhysicalAcceptanceSettlement:
                            exactPhysicalAcceptanceSettlement,
                        decisions: [
                            decision(
                                "surface.recheckedActive",
                                fields: [
                                    "reason": "surfaceProofNotRenderable",
                                ]
                            ),
                        ]
                    )
                }
                if canPreserveRenderedDisplayOnSurfaceRefresh(
                    active,
                    wasDisplaySuspended: reconciliation.wasDisplaySuspended,
                    placementChanged: reconciliation.placementChanged,
                    suggestionChanged: suggestionChanged
                ) {
                    state = .active(active)
                    return AutocompleteSessionUpdate(
                        display: .unchanged,
                        surfaceProof: reconciliation.resolvedSurfaceProof,
                        requiredReadScope: .surfaceOnly,
                        tabCapture: active.inFlightAcceptance == nil
                            ? acceptanceCaptureContract(for: active)
                                .map(AutocompleteTabCaptureUpdate.available) ?? .unavailable
                            : .swallowUntilNextState,
                        exactPhysicalAcceptanceSettlement:
                            exactPhysicalAcceptanceSettlement,
                        decisions: [
                            decision(
                                "surface.recheckedActive",
                                fields: [
                                    "reason": "surfaceOnlyRefresh",
                                    "revisionChanged": bool(reconciliation.revisionChanged),
                                    "placementChanged": bool(false),
                                    "suggestionChanged": bool(false),
                                ]
                            ),
                        ]
                    )
                }
                if reconciliation.wasDisplaySuspended ||
                    reconciliation.placementChanged ||
                    suggestionChanged ||
                    reconciliation.revisionChanged {
                    active.displayID = makeDisplayID()
                }
                return finish(
                    active,
                    fittedOutcome: currentDisplayEvaluation.fittedOutcome,
                    preserveTabCaptureDuringTopUpGap: hadPendingAcceptedTextBeforeProof,
                    exactPhysicalAcceptanceSettlement:
                        exactPhysicalAcceptanceSettlement,
                    decisions: [
                        decision(
                            "surface.recheckedActive",
                            fields: [
                                "reason": "surfaceOnlyRefresh",
                                "revisionChanged": bool(reconciliation.revisionChanged),
                                "placementChanged": bool(reconciliation.placementChanged),
                                "suggestionChanged": bool(suggestionChanged),
                            ]
                        ),
                    ]
                )
            }
        }
    }

    mutating func restartDivergedHiddenInitial(
        _ hidden: HiddenInitialCandidate,
        prompt: String,
        promptUserDraft: String,
        surface: SuggestionSurfaceState,
        placement: SuggestionPlacement?
    ) -> AutocompleteSessionUpdate {
        startProjectedInitialModelRequest(
            prompt: prompt,
            promptPrefix: hidden.requestPromptPrefix,
            promptUserDraft: promptUserDraft,
            promptContextFrameID:
                hidden.promptContextFrameID,
            surroundingContextObservationRevision:
                hidden.surroundingContextObservationRevision,
            promptCapacityFallback:
                hidden.promptCapacityFallback,
            promptProjectionConstraints:
                hidden.promptProjectionConstraints,
            generationPolicy: hidden.generationPolicy,
            surface: surface,
            placement: placement,
            displaySuspendedUntilSurfaceProof:
                placement == nil || !surface.canInject,
            cancellationCachePolicy: .preserveCache,
            clearSurfaceID: hidden.surfaceID,
            decisionName: "model.initialRequestReanchored",
            reason:
                "hiddenInitialDivergedOnSurfaceRefresh",
            extraFields: [
                "previousRequestID":
                    String(hidden.requestID),
                "latestPromptUserDraft":
                    promptUserDraft,
            ],
            decisions: [
                decision(
                    "candidate.dropped",
                    fields: [
                        "reason":
                            "hiddenInitialDivergedOnSurfaceRefresh",
                    ]
                ),
            ]
        )
    }

    public mutating func handleSurfaceProofUnavailable(
        clearSurfaceID: String? = nil,
        reason: String = "surfaceProofUnavailable"
    ) -> AutocompleteSessionUpdate {
        let cachePolicy = cancellationCachePolicyForClear(surfaceID: clearSurfaceID)
        surfaceRefreshCoordinator.clear()
        invalidateModelOwnershipAndSuspendDisplayUntilSurfaceProof()
        return AutocompleteSessionUpdate(
            display: .clear,
            modelSchedulingPolicy: .cancelActiveRequest,
            cancellationCachePolicy: cachePolicy,
            clearSurfaceID: clearSurfaceID,
            requiredReadScope: .fullContext,
            decisions: [
                decision(
                    "session.surfaceProofUnavailable",
                    fields: [
                        "reason": reason,
                        "clearSurfaceID": clearSurfaceID ?? "nil",
                        "cachePolicy": cachePolicy.rawValue,
                    ]
                ),
            ]
        )
    }

    public var hasPendingSurfaceTextMutationRead: Bool {
        surfaceRefreshCoordinator.hasPendingTextMutation
    }

    public var hasVisibleRenderedDisplay: Bool {
        switch state {
        case .active(let active):
            return !active.displaySuspendedUntilSurfaceProof &&
                active.renderedDisplayPlan != nil

        case .idle, .waitingInitial, .hiddenInitial:
            return false
        }
    }

    public func shouldDeferSurfaceProofRefreshForPendingTextMutation() -> Bool {
        surfaceRefreshCoordinator.hasPendingTextMutation
    }

    public mutating func beginSurfaceProofRefresh() {
        surfaceRefreshCoordinator.clearReadinessStabilization()
    }

    public mutating func textMutationSurfaceReadDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String? = nil,
        reason: String = "textMutationSurfaceRead"
    ) -> AutocompleteSurfaceRefreshDecision {
        let expectedDraft = expectedDraftForSurfaceRefresh(
            surfaceID: surface.surfaceID
        )
        let command = surfaceRefreshCoordinator.textMutationReadDecision(
            for: surface,
            expectedDraft: expectedDraft
        )
        return surfaceRefreshDecision(
            command: command,
            clearSurfaceID: clearSurfaceID ?? surface.surfaceID,
            reason: reason
        )
    }

    private func expectedDraftForSurfaceRefresh(
        surfaceID: String
    ) -> String? {
        switch state {
        case .idle:
            return nil
        case .waitingInitial(let waiting):
            return waiting.surfaceID == surfaceID ? waiting.draft : nil
        case .hiddenInitial(let hidden):
            return hidden.surfaceID == surfaceID ? hidden.draft : nil
        case .active(let active):
            return active.surfaceID == surfaceID ? expectedDraft(for: active) : nil
        }
    }

    public mutating func surfaceReadMissingDecision(
        clearSurfaceID: String? = nil,
        reason: String = "surfaceReadMissing"
    ) -> AutocompleteSurfaceRefreshDecision {
        let missingSurfaceID = clearSurfaceID ?? currentSurfaceID
        let command = surfaceRefreshCoordinator.missingTextMutationReadDecision(
            missingSurfaceID: missingSurfaceID
        )
        guard command.action == .proceed else {
            return surfaceRefreshDecision(
                command: command,
                clearSurfaceID: missingSurfaceID,
                reason: reason
            )
        }
        return surfaceRefreshDecision(
            action: .surfaceProofUnavailable,
            clearSurfaceID: missingSurfaceID,
            reason: reason
        )
    }

    public mutating func placementReadinessDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String? = nil,
        reason: String = "placementReadiness"
    ) -> AutocompleteSurfaceRefreshDecision {
        let action = surfaceRefreshCoordinator.placementReadinessDecision(for: surface)
        return surfaceRefreshDecision(
            command: AutocompleteSurfaceRefreshCommand(
                action: action,
                retryTiming: .normal
            ),
            clearSurfaceID: clearSurfaceID ?? surface.surfaceID,
            reason: reason
        )
    }

    public mutating func geometryStabilityDecision(
        previous: SuggestionSurfaceState?,
        current: SuggestionSurfaceState,
        clearSurfaceID: String? = nil,
        reason: String = "geometryStability"
    ) -> AutocompleteSurfaceRefreshDecision {
        let action = surfaceRefreshCoordinator.geometryStabilityDecision(
            previous: previous,
            current: current
        )
        return surfaceRefreshDecision(
            command: AutocompleteSurfaceRefreshCommand(
                action: action,
                retryTiming: .normal
            ),
            clearSurfaceID: clearSurfaceID ?? previous?.surfaceID ?? current.surfaceID,
            reason: reason
        )
    }

    mutating func invalidateModelOwnershipAndSuspendDisplayUntilSurfaceProof() {
        switch state {
        case .idle:
            break

        case .waitingInitial:
            // Surface loss cancels the runtime request. Leaving the session in
            // waitingInitial would retain ownership of work that can no longer
            // complete, so full-context reconstruction starts from idle.
            state = .idle

        case .hiddenInitial:
            break

        case .active(var active):
            if active.inFlightInitial != nil {
                active.chunk0ModelState =
                    .provenPrefixWithoutCompletedAnchor
            }
            if let owningSlot = active.inFlightTopUpSlot {
                abandonInFlightTopUp(
                    in: owningSlot,
                    active: &active
                )
            }
            active.displaySuspendedUntilSurfaceProof = true
            if let latestDisplayPlan = active.latestDisplayPlan {
                retire(displayPlan: latestDisplayPlan, active: &active)
            }
            active.latestDisplayPlan = nil
            active.renderedDisplayPlan = nil
            active.localVisibleSuggestionText = nil
            active.locallyAcceptableDisplayID = nil
            active.locallyAcceptableDisplayPlan = nil
            state = .active(active)
        }
    }

    public func cancellationCachePolicyForClear(surfaceID: String?) -> AutocompleteCancellationCachePolicy {
        guard let surfaceID else {
            return currentSurfaceID == nil ? .invalidateCache : .preserveCache
        }
        return currentSurfaceID == surfaceID ? .preserveCache : .invalidateCache
    }

    var currentSurfaceID: String? {
        switch state {
        case .idle:
            return nil
        case .waitingInitial(let waiting):
            return waiting.surfaceID
        case .hiddenInitial(let hidden):
            return hidden.surfaceID
        case .active(let active):
            return active.surfaceID
        }
    }

    var currentSurfaceProof: SuggestionSurfaceState? {
        switch state {
        case .idle:
            return nil
        case .waitingInitial(let waiting):
            return waiting.surfaceProof
        case .hiddenInitial(let hidden):
            return hidden.surfaceProof
        case .active(let active):
            return active.surfaceProof
        }
    }

    mutating func surfaceRefreshDecision(
        action: AutocompleteSurfaceRefreshAction,
        clearSurfaceID: String?,
        reason: String
    ) -> AutocompleteSurfaceRefreshDecision {
        surfaceRefreshDecision(
            command: AutocompleteSurfaceRefreshCommand(
                action: action,
                retryTiming: action == .retry ? .typingFlow : .normal
            ),
            clearSurfaceID: clearSurfaceID,
            reason: reason
        )
    }

    mutating func surfaceRefreshDecision(
        command: AutocompleteSurfaceRefreshCommand,
        clearSurfaceID: String?,
        reason: String
    ) -> AutocompleteSurfaceRefreshDecision {
        switch command.action {
        case .proceed:
            return AutocompleteSurfaceRefreshDecision(action: command.action)
        case .retry:
            return AutocompleteSurfaceRefreshDecision(
                action: command.action,
                retryTiming: command.retryTiming
            )
        case .holdCurrent:
            return AutocompleteSurfaceRefreshDecision(action: command.action)
        case .surfaceProofUnavailable:
            return AutocompleteSurfaceRefreshDecision(
                action: command.action,
                sessionUpdate: handleSurfaceProofUnavailable(
                    clearSurfaceID: clearSurfaceID,
                    reason: reason
                )
            )
        }
    }

}
