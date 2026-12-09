import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    public mutating func handle(
        _ interaction: SuggestionInteraction,
        surfaceProof: SuggestionSurfaceState? = nil
    ) -> AutocompleteSessionUpdate {
        switch interaction {
        case .dismiss(let surfaceID, let revisionId):
            guard canDismiss(surfaceID: surfaceID, revisionId: revisionId) else {
                return .unchanged
            }
            let candidateFields: [String: String]
            if case .active(let active) = state {
                candidateFields = authorizationDiagnosticFields(active: active)
            } else {
                candidateFields = [:]
            }
            surfaceRefreshCoordinator.clear()
            return terminateCurrentCandidate(
                .explicitDismissal,
                with: AutocompleteSessionUpdate(
                display: .clear,
                modelSchedulingPolicy: .cancelActiveRequest,
                cancellationCachePolicy: .invalidateCache,
                clearSurfaceID: surfaceID,
                requiredReadScope: .fullContext,
                decisions: [
                    decision(
                        "candidate.terminal",
                        fields: [
                            "reason": "explicitDismiss",
                            "lifecycleOutcome": "dismissed",
                        ].merging(candidateFields) { current, _ in current }
                    ),
                ]
                )
            )

        case .displayRendered(
            let displayID,
            let surfaceID,
            let revisionId,
            let renderedDisplayPlan,
            let renderedSurfaceProof
        ):
            guard case .active(var active) = state,
                  active.surfaceID == surfaceID,
                  renderedDisplayPlan.displayID == displayID,
                  renderedDisplayPlan.surfaceID == surfaceID,
                  renderedDisplayPlan.revisionId == revisionId,
                  let renderedPlacement = renderedSurfaceProof.placement else {
                return .unchanged
            }
            if let inFlightAcceptance = active.inFlightAcceptance {
                guard inFlightAcceptance.displayPlan.exactlyMatches(
                    renderedDisplayPlan
                ) else {
                    surfaceRefreshCoordinator.clear()
                    return terminalHardClear(
                        active: active,
                        reason: "renderedDisplayDidNotMatchInFlightAcceptance",
                        outcome: "authorizationFailure"
                    )
                }
                var renderedDisplayPlan = inFlightAcceptance.displayPlan
                renderedDisplayPlan.fittedPlacement = renderedPlacement
                active.renderedDisplayPlan = renderedDisplayPlan
                if active.latestDisplayPlan?.matches(
                    displayID: displayID,
                    surfaceID: surfaceID,
                    revisionId: revisionId
                ) == true {
                    active.latestDisplayPlan = renderedDisplayPlan
                }
                active.localVisibleSuggestionText = inFlightAcceptance.localVisibleSuggestionText
                active.authorizedVisibleSuggestionText =
                    inFlightAcceptance.authorizedVisibleSuggestionText
                state = .active(active)
                return AutocompleteSessionUpdate(
                    display: .unchanged,
                    surfaceProof: active.surfaceProof,
                    requiredReadScope: .surfaceOnly,
                    tabCapture: .swallowUntilNextState,
                    decisions: [
                        decision(
                            "display.rendered",
                            fields: [
                                "displayID": String(displayID),
                                "surfaceID": surfaceID,
                                "revisionId": String(revisionId),
                                "newlyOfferedAcceptanceUnitCount": "0",
                                "duplicateConfirmationDuringAcceptance": "true",
                            ].merging(
                                authorizationDiagnosticFields(active: active)
                            ) { current, _ in current }
                        ),
                    ]
                )
            }

            guard let newlyOfferedAcceptanceUnitCount = markRenderedDisplay(
                displayID: displayID,
                surfaceID: surfaceID,
                revisionId: revisionId,
                renderedDisplayPlan: renderedDisplayPlan,
                renderedPlacement: renderedPlacement,
                active: &active
            ) else {
                return terminalHardClear(
                    active: active,
                    reason: "renderedDisplayAuthorizationMismatch",
                    outcome: "authorizationFailure"
                )
            }
            state = .active(active)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: active.surfaceProof,
                requiredReadScope: .surfaceOnly,
                tabCapture: active.inFlightAcceptance == nil
                    ? acceptanceCaptureContract(for: active)
                        .map(AutocompleteTabCaptureUpdate.available) ?? .unavailable
                    : .swallowUntilNextState,
                newlyOfferedAcceptanceUnitCount: newlyOfferedAcceptanceUnitCount,
                decisions: [
                    decision(
                        "display.rendered",
                        fields: [
                            "displayID": String(displayID),
                            "surfaceID": surfaceID,
                            "revisionId": String(revisionId),
                            "newlyOfferedAcceptanceUnitCount": String(
                                newlyOfferedAcceptanceUnitCount
                            ),
                        ].merging(
                            authorizationDiagnosticFields(active: active)
                        ) { current, _ in current }
                    ),
                ]
            )

        case .displayPlacementChanged(
            let displayID,
            let surfaceID,
            let revisionId,
            let currentSurfaceProof
        ):
            guard case .active(var active) = state,
                  active.inFlightAcceptance == nil,
                  active.surfaceID == surfaceID,
                  currentSurfaceProof.surfaceID == surfaceID,
                  currentSurfaceProof.revisionId >= revisionId,
                  AutocompleteUTF8Text.equals(
                      currentSurfaceProof.draft,
                      expectedDraft(for: active)
                  ),
                  currentSurfaceProof.canInject,
                  let currentPlacement = currentSurfaceProof.placement,
                  active.latestDisplayPlan?.matches(
                      displayID: displayID,
                      surfaceID: surfaceID,
                      revisionId: revisionId
                  ) == true else {
                return .unchanged
            }
            if let renderedDisplayPlan = active.renderedDisplayPlan {
                retire(displayPlan: renderedDisplayPlan, active: &active)
            }
            if let latestDisplayPlan = active.latestDisplayPlan,
               latestDisplayPlan != active.renderedDisplayPlan {
                retire(displayPlan: latestDisplayPlan, active: &active)
            }
            active.latestDisplayPlan = nil
            active.renderedDisplayPlan = nil
            active.localVisibleSuggestionText = nil
            active.locallyAcceptableDisplayID = nil
            active.locallyAcceptableDisplayPlan = nil
            active.revisionId = currentSurfaceProof.revisionId
            active.surfaceProof = currentSurfaceProof
            active.placement = currentPlacement
            active.displaySuspendedUntilSurfaceProof = false
            active.displayID = makeDisplayID()
            return finish(
                active,
                requiredReadScopeOverride: .surfaceOnly,
                tabCaptureOverride: .unavailable,
                decisions: [
                    decision(
                        "display.refitFromRenderProof",
                        fields: [
                            "replacedDisplayID": String(displayID),
                            "surfaceID": surfaceID,
                            "priorRevisionId": String(revisionId),
                            "currentRevisionId": String(
                                currentSurfaceProof.revisionId
                            ),
                            "usedExistingHostRead": "true",
                        ].merging(
                            authorizationDiagnosticFields(active: active)
                        ) { current, _ in current }
                    ),
                ]
            )

        case .displayRenderRejected(let displayID, let surfaceID, let revisionId, let reason):
            guard case .active(var active) = state,
                  active.surfaceID == surfaceID else {
                return .unchanged
            }
            let rejectionRecovery =
                AutocompleteRenderRejectionPolicy.recovery(for: reason)
            if active.inFlightAcceptance != nil {
                let candidateFields = authorizationDiagnosticFields(active: active)
                surfaceRefreshCoordinator.clear()
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: AutocompleteSessionUpdate(
                    display: .clear,
                    modelSchedulingPolicy: .cancelActiveRequest,
                    cancellationCachePolicy: .preserveCache,
                    clearSurfaceID: surfaceID,
                    requiredReadScope: .fullContext,
                    tabCapture: .unavailable,
                    decisions: [
                        decision(
                            "display.renderRejectedDuringAcceptance",
                            fields: [
                                "displayID": String(displayID),
                                "surfaceID": surfaceID,
                                "revisionId": String(revisionId),
                                "reason": reason.rawValue,
                                "disposition": rejectionRecovery.rawValue,
                            ].merging(candidateFields) { current, _ in current }
                        ),
                        decision(
                            "candidate.terminal",
                            fields: [
                                "reason": "renderRejectedDuringAcceptance:\(reason.rawValue)",
                                "lifecycleOutcome": "proofFailure",
                            ].merging(candidateFields) { current, _ in current }
                        ),
                    ]
                    )
                )
            }

            let rejectedLatestPlan = active.latestDisplayPlan?.matches(
                displayID: displayID,
                surfaceID: surfaceID,
                revisionId: revisionId
            ) == true

            switch rejectionRecovery {
            case .surfaceSettling, .requiresRefit:
                // The physical display has been revoked, so no Tab token may
                // remain armed. Preserve the candidate, chunks, authorization
                // ledger, and latest fitted plan while a surface-only read
                // obtains live proof. A refit is derived by AutoComplete from
                // that proof; the renderer does not choose recovery policy.
                active.renderedDisplayPlan = nil
                active.localVisibleSuggestionText = nil
                active.locallyAcceptableDisplayID = nil
                active.locallyAcceptableDisplayPlan = nil
                active.displaySuspendedUntilSurfaceProof = true
                state = .active(active)
                return AutocompleteSessionUpdate(
                    display: .clear,
                    surfaceProof: active.surfaceProof,
                    clearSurfaceID: surfaceID,
                    requiredReadScope: .surfaceOnly,
                    tabCapture: .unavailable,
                    decisions: [
                        decision(
                            rejectionRecovery == .requiresRefit
                                ? "display.renderNeedsRefit"
                                : "display.renderDeferredForSurfaceProof",
                            fields: [
                                "displayID": String(displayID),
                                "surfaceID": surfaceID,
                                "revisionId": String(revisionId),
                                "reason": reason.rawValue,
                                "disposition": rejectionRecovery.rawValue,
                                "rejectedLatestPlan": bool(rejectedLatestPlan),
                                "candidateRetained": "true",
                                "retainedPendingLatestPlan": bool(
                                    active.latestDisplayPlan != nil
                                ),
                            ].merging(
                                authorizationDiagnosticFields(active: active)
                            ) { current, _ in current }
                        ),
                    ]
                )

            case .definitiveContradiction:
                break
            }

            if let renderedDisplayPlan = active.renderedDisplayPlan {
                retire(displayPlan: renderedDisplayPlan, active: &active)
            }
            active.renderedDisplayPlan = nil
            active.localVisibleSuggestionText = nil
            active.locallyAcceptableDisplayID = nil
            active.locallyAcceptableDisplayPlan = nil

            if rejectedLatestPlan,
               let latestDisplayPlan = active.latestDisplayPlan {
                if !active.retiredDisplayPlans.contains(latestDisplayPlan) {
                    retire(displayPlan: latestDisplayPlan, active: &active)
                }
                active.latestDisplayPlan = nil
                active.displaySuspendedUntilSurfaceProof = true
            }
            state = .active(active)
            return AutocompleteSessionUpdate(
                display: .clear,
                clearSurfaceID: surfaceID,
                requiredReadScope: .fullContext,
                tabCapture: .unavailable,
                decisions: [
                    decision(
                        "display.renderRejected",
                        fields: [
                            "displayID": String(displayID),
                            "surfaceID": surfaceID,
                            "revisionId": String(revisionId),
                            "reason": reason.rawValue,
                            "disposition": rejectionRecovery.rawValue,
                            "rejectedLatestPlan": bool(rejectedLatestPlan),
                            "retainedPendingLatestPlan": bool(active.latestDisplayPlan != nil),
                        ].merging(
                            authorizationDiagnosticFields(active: active)
                        ) { current, _ in current }
                    ),
                ]
            )

        case .acceptedRenderedPrefix(
            let displayID,
            let surfaceID,
            let revisionId,
            let acceptedUnitCount,
            let acceptedText
        ):
            guard case .active(var active) = state,
                  active.surfaceID == surfaceID else {
                return .unchanged
            }

            guard let surfaceProof,
                  surfaceProof.surfaceID == active.surfaceID else {
                return terminalHardClear(
                    active: active,
                    reason: "acceptedSurfaceProofMissingOrWrongSurface",
                    outcome: "proofFailure"
                )
            }

            let preAcceptanceSurfaceProof: SuggestionSurfaceState
            if let inFlightAcceptance = active.inFlightAcceptance {
                let preparedSurfaceProof = inFlightAcceptance.surfaceProof
                let currentSurfaceProof = active.surfaceProof
                let hasCompatibleCurrentProof =
                    currentSurfaceProof.surfaceID == preparedSurfaceProof.surfaceID &&
                    currentSurfaceProof.revisionId >= preparedSurfaceProof.revisionId &&
                    AutocompleteUTF8Text.equals(
                        currentSurfaceProof.draft,
                        preparedSurfaceProof.draft
                    )
                guard hasCompatibleCurrentProof else {
                    return terminalHardClear(
                        active: active,
                        reason: "acceptanceCurrentProofIncompatible",
                        outcome: "proofFailure"
                    )
                }
                let currentProofIsRenderable = currentSurfaceProof.canInject &&
                    currentSurfaceProof.placement != nil
                let commitSurfaceProof = currentProofIsRenderable
                    ? currentSurfaceProof
                    : preparedSurfaceProof
                guard applyAcceptanceSurfaceProofRecordingVerification(
                    commitSurfaceProof,
                    active: &active,
                    allowsPreparedOlderRevision: true
                ) else {
                    return terminalHardClear(
                        active: active,
                        reason: "preparedAcceptanceProofRejected",
                        outcome: "proofFailure"
                    )
                }
                preAcceptanceSurfaceProof =
                    commitSurfaceProof
            } else {
                let currentSurfaceProof =
                    active.surfaceProof
                guard applyAcceptanceSurfaceProofRecordingVerification(
                    currentSurfaceProof,
                    active: &active
                ) else {
                    return terminalHardClear(
                        active: active,
                        reason: "liveAcceptanceProofRejected",
                        outcome: "proofFailure"
                    )
                }
                preAcceptanceSurfaceProof =
                    currentSurfaceProof
            }

            guard let acceptanceDelta = acceptedDelta(
                displayID: displayID,
                surfaceID: surfaceID,
                revisionId: revisionId,
                acceptedUnitCount: acceptedUnitCount,
                acceptedText: acceptedText,
                active: &active
            ) else {
                return terminalHardClear(
                    active: active,
                    reason: "acceptedDeltaNotAuthorized",
                    outcome: "authorizationFailure"
                )
            }

            let acceptedDelta = acceptanceDelta.text
            guard !acceptedDelta.isEmpty else {
                active.inFlightAcceptance = nil
                state = .active(active)
                return AutocompleteSessionUpdate(
                    display: .unchanged,
                    surfaceProof: active.surfaceProof,
                    requiredReadScope: .surfaceOnly
                )
            }

            let acceptedDisplayFittedOutcome = displayableSuggestion(from: active)
            guard advance(active: &active, acceptedText: acceptedDelta) else {
                return terminalHardClear(
                    active: active,
                    reason: "acceptedDeltaCouldNotAdvanceCandidate",
                    outcome: "authorizationFailure"
                )
            }
            guard consumeLocalVisiblePrefix(acceptedDelta, active: &active) else {
                return terminalHardClear(
                    active: active,
                    reason: "acceptedDeltaCouldNotConsumeAuthorizedUnit",
                    outcome: "authorizationFailure"
                )
            }
            active.inFlightAcceptance = nil
            guard applyPostAcceptanceSurfaceProof(
                surfaceProof,
                active: &active
            ) else {
                return terminalHardClear(
                    active: active,
                    reason:
                        "postAcceptanceSurfaceProofRejected",
                    outcome: "proofFailure"
                )
            }
            surfaceRefreshCoordinator.rememberAcceptedTab(
                before: preAcceptanceSurfaceProof,
                after: active.surfaceProof
            )
            updatePlanAcceptanceProgress(active: &active)
            retireLocallyAcceptableDisplay(
                displayID: displayID,
                surfaceID: surfaceID,
                revisionId: revisionId,
                active: &active
            )
            active.displayID = makeDisplayID()
            #if DEBUG
            registerAcceptanceVerification(
                opportunityID: active.opportunityID,
                surfaceID: surfaceID,
                displayID: displayID,
                revisionId: revisionId,
                acceptedUnitCount: acceptedUnitCount,
                acceptedTextLength: acceptedDelta.count
            )
            #endif
            let postAcceptanceFittedOutcome = displayableSuggestion(from: active)
            if active.exhaustedProgressivePrefixWithoutAnchor {
                let projectedProof = active.surfaceProof
                return startFreshInitialAfterExhaustedProgressivePrefix(
                    active: active,
                    surface: projectedProof,
                    placement: nil,
                    displaySuspendedUntilSurfaceProof: true,
                    tabCapture: .swallowUntilNextState,
                    source: "tabAcceptance",
                    decisions: [
                        decision(
                            "tab.accepted",
                            fields: [
                                "acceptedDelta":
                                    acceptedDelta,
                                "acceptedDeltaLength":
                                    String(
                                        acceptedDelta.count
                                    ),
                                "topUpRequested": "false",
                                "topUpReason":
                                    "progressivePrefixExhaustedWithoutCompletedAnchor",
                                "modelRequestPurpose":
                                    "freshInitialAfterProgressivePrefix",
                            ].merging(
                                authorizationDiagnosticFields(
                                    active: active
                                )
                            ) { current, _ in current }
                        ),
                        decision(
                            "model.progressivePrefixReanchored",
                            fields: [
                                "reason":
                                    "authorizedBytesExhaustedWithoutCompletedAnchor",
                            ]
                        ),
                    ]
                )
            }
            let topUpResult = ensureTopUpIfPolicyRequests(
                for: &active,
                fittedOutcome: postAcceptanceFittedOutcome
            )
            let request = topUpResult.request
            let shouldPreservePostAcceptanceTopUpGap = shouldPreserveTopUpGap(
                topUpRequest: request,
                evaluation: topUpResult.evaluation
            )
            let acceptedDisplayTopUpEvaluation = topUpPolicyEvaluation(
                active: active,
                fittedOutcome: acceptedDisplayFittedOutcome
            )
            let shouldPreserveAcceptedDisplayTopUpGap = shouldPreserveTopUpGap(
                topUpRequest: request,
                evaluation: acceptedDisplayTopUpEvaluation
            )
            let topUpDiagnosticEvaluation: TopUpPolicyEvaluation
            if !shouldPreservePostAcceptanceTopUpGap, shouldPreserveAcceptedDisplayTopUpGap {
                topUpDiagnosticEvaluation = acceptedDisplayTopUpEvaluation
            } else {
                topUpDiagnosticEvaluation = topUpResult.evaluation
            }
            if shouldPreservePostAcceptanceTopUpGap || shouldPreserveAcceptedDisplayTopUpGap {
                active.preserveTabCaptureUntilTopUpDisplay = true
            }
            return finish(
                active,
                modelRequest: request,
                modelSchedulingPolicy: .preserveActiveRequest,
                fittedOutcome: postAcceptanceFittedOutcome,
                tabCaptureOverride: .swallowUntilNextState,
                decisions: [
                    decision(
                        "tab.accepted",
                        fields: [
                            "acceptedDelta": acceptedDelta,
                            "acceptedDeltaLength": String(acceptedDelta.count),
                            "topUpRequested": bool(request != nil),
                            "topUpReason": topUpDiagnosticEvaluation.decisionReason.rawValue,
                            "topUpPrompt": request?.prompt ?? "nil",
                            "modelRequestPurpose": "continuationTopUp",
                            "fittedRemainingInlineTextLength": topUpDiagnosticEvaluation
                                .remainingInlineTextLength
                                .map(String.init) ?? "nil",
                        ].merging(
                            authorizationDiagnosticFields(active: active)
                        ) { current, _ in current }.merging(
                            topUpPolicyDiagnosticFields(
                                evaluation: topUpDiagnosticEvaluation,
                                request: request,
                                opportunityID: active.opportunityID
                            )
                        ) { current, _ in current }
                    ),
                ]
            )

        case .surfaceTextChanged(let before, let after):
            return handleSurfaceTextChangeInteraction(
                before: before,
                after: after,
                surfaceProof: surfaceProof
            ).update

        case .keystroke(
            let surfaceID,
            let fromRevisionId,
            let toRevisionId,
            let insertedText,
            let deletedCount,
            _,
            let modifiers,
            let surfaceAdapterProjectedProof,
            let projectedDisplayReadiness,
            let unsupportedProjectionBehavior
        ):
            let interactionSurfaceProof = currentSurfaceProof ?? surfaceProof
            surfaceRefreshCoordinator.rememberTextMutation(
                insertedText: insertedText,
                deletedCount: deletedCount,
                surface: interactionSurfaceProof
            )
            if let insertedText,
               let constraints = promptProjectionConstraints(for: surfaceID),
               trustedPromptProjectionRequiresFullContext(
                   insertedText: insertedText,
                   constraints: constraints
               ) {
                let projectedProof: SuggestionSurfaceState?
                if let interactionSurfaceProof,
                   let edit = projectedKeystrokeEdit(
                       surfaceID: surfaceID,
                       fromRevisionId: fromRevisionId,
                       toRevisionId: toRevisionId,
                       insertedText: insertedText,
                       deletedCount: deletedCount,
                       modifiers: modifiers,
                       currentRevisionId: interactionSurfaceProof.revisionId,
                       beforeDraft: interactionSurfaceProof.draft
                   ) {
                    projectedProof = validatedProjectedSurfaceProof(
                        surfaceAdapterProjectedProof,
                        from: interactionSurfaceProof,
                        edit: edit,
                        displayReadiness: projectedDisplayReadiness
                    )
                } else {
                    projectedProof = nil
                }
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: AutocompleteSessionUpdate(
                    display: .clear,
                    modelSchedulingPolicy: .cancelActiveRequest,
                    cancellationCachePolicy: .preserveCache,
                    surfaceProof: projectedProof,
                    clearSurfaceID: surfaceID,
                    requiredReadScope: .fullContext,
                    decisions: [
                        decision(
                            "model.initialRequestReanchorRequired",
                            fields: [
                                "reason": "trustedLineBoundaryNeedsProductContext",
                                "insertedTextLength": String(insertedText.count),
                            ]
                        ),
                    ]
                    )
                )
            }
            // Project safe same-surface edits immediately. If the prompt moved
            // forward, the waiting model work is replaced with the latest prompt
            // while the delayed surface refresh catches up with live proof.
            if case .waitingInitial(let waiting) = state,
               waiting.surfaceID == surfaceID {
                if let update = handleProjectedInitialKeystroke(
                    surfaceID: surfaceID,
                    fromRevisionId: fromRevisionId,
                    toRevisionId: toRevisionId,
                    insertedText: insertedText,
                    deletedCount: deletedCount,
                    modifiers: modifiers,
                    currentRevisionId: waiting.revisionId,
                    beforeDraft: waiting.draft,
                    currentSurfaceProof: waiting.surfaceProof,
                    surfaceAdapterProjectedProof:
                        surfaceAdapterProjectedProof,
                    projectedDisplayReadiness: projectedDisplayReadiness,
                    unsupportedProjectionBehavior: unsupportedProjectionBehavior
                ) {
                    return update
                }
                return cancelUnprojectableInitialKeystroke(
                    surfaceID: surfaceID,
                    insertedText: insertedText,
                    deletedCount: deletedCount
                )
            }
            // Hidden initial on same surface — also preserve.
            if case .hiddenInitial(let hidden) = state,
               hidden.surfaceID == surfaceID {
                if let update = handleProjectedInitialKeystroke(
                    surfaceID: surfaceID,
                    fromRevisionId: fromRevisionId,
                    toRevisionId: toRevisionId,
                    insertedText: insertedText,
                    deletedCount: deletedCount,
                    modifiers: modifiers,
                    currentRevisionId: hidden.revisionId,
                    beforeDraft: hidden.draft,
                    currentSurfaceProof: hidden.surfaceProof,
                    surfaceAdapterProjectedProof:
                        surfaceAdapterProjectedProof,
                    projectedDisplayReadiness: projectedDisplayReadiness,
                    unsupportedProjectionBehavior: unsupportedProjectionBehavior
                ) {
                    return update
                }
                return cancelUnprojectableInitialKeystroke(
                    surfaceID: surfaceID,
                    insertedText: insertedText,
                    deletedCount: deletedCount
                )
            }
            guard case .active(var active) = state,
                  active.surfaceID == surfaceID else {
                if let update = idleKeystrokeCatchUp(
                    surfaceID: surfaceID,
                    fromRevisionId: fromRevisionId,
                    toRevisionId: toRevisionId,
                    insertedText: insertedText,
                    deletedCount: deletedCount,
                    modifiers: modifiers,
                    projectedDisplayReadiness: projectedDisplayReadiness,
                    surfaceProof: interactionSurfaceProof,
                    surfaceAdapterProjectedProof:
                        surfaceAdapterProjectedProof
                ) {
                    return update
                }
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: .clearHard
                )
            }
            guard active.surfaceProof.surfaceID == surfaceID else {
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: .clearHard
                )
            }
            guard active.revisionId == fromRevisionId,
                  toRevisionId > fromRevisionId else {
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: .clearHard
                )
            }

            guard let edit = projectedKeystrokeEdit(
                surfaceID: surfaceID,
                fromRevisionId: fromRevisionId,
                toRevisionId: toRevisionId,
                insertedText: insertedText,
                deletedCount: deletedCount,
                modifiers: modifiers,
                currentRevisionId: active.revisionId,
                beforeDraft: expectedDraft(for: active)
            ) else {
                if let update = unsupportedKeystrokeProjectionUpdate(
                    surfaceID: surfaceID,
                    behavior: unsupportedProjectionBehavior,
                    insertedText: insertedText,
                    deletedCount: deletedCount
                ) {
                    return update
                }
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: .clearHard
                )
            }

            guard let projectedSurfaceProof =
                    validatedProjectedSurfaceProof(
                surfaceAdapterProjectedProof,
                from: active.surfaceProof,
                edit: edit,
                displayReadiness: projectedDisplayReadiness
                    ) else {
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: AutocompleteSessionUpdate(
                        display: .clear,
                        modelSchedulingPolicy:
                            .cancelActiveRequest,
                        cancellationCachePolicy:
                            .preserveCache,
                        clearSurfaceID: surfaceID,
                        requiredReadScope: .surfaceOnly,
                        decisions: [
                            decision(
                                "surface.projectedProofRejected",
                                fields: [
                                    "reason":
                                        "surfaceAdapterProjectionMissingOrInvalid",
                                    "fromRevisionId":
                                        String(fromRevisionId),
                                    "toRevisionId":
                                        String(toRevisionId),
                                ]
                            ),
                        ]
                    )
                )
            }

            switch edit.kind {
            case .inserted(let insertedText):
                if trustedPromptProjectionRequiresFullContext(
                    insertedText: insertedText,
                    constraints: active.promptProjectionConstraints
                ) {
                    return terminateCurrentCandidate(
                        .staleOrSuperseded,
                        with: AutocompleteSessionUpdate(
                        display: .clear,
                        modelSchedulingPolicy: .cancelActiveRequest,
                        cancellationCachePolicy: .preserveCache,
                        surfaceProof: projectedSurfaceProof,
                        clearSurfaceID: surfaceID,
                        requiredReadScope: .fullContext,
                        decisions: [
                            decision(
                                "model.initialRequestReanchorRequired",
                                fields: [
                                    "reason":
                                        "lineBoundaryRequiresProductContext",
                                    "source": "activeKeystrokeProjection",
                                    "insertedTextLength": String(insertedText.count),
                                ]
                            ),
                        ]
                        )
                    )
                }
                if active.localVisibleSuggestionText == nil,
                   let update = startProjectedInitialRequestAfterInvisibleSuggestionTyping(
                       insertedText,
                       edit: edit,
                       active: active,
                       surfaceProof: projectedSurfaceProof
                   ) {
                    return update
                }

                guard consumeManualInsertion(
                    insertedText,
                    edit: edit,
                    active: &active
                ) else {
                    return terminateCurrentCandidate(
                        .staleOrSuperseded,
                        with: AutocompleteSessionUpdate(
                        display: .clear,
                        modelSchedulingPolicy: .cancelActiveRequest,
                        cancellationCachePolicy: .preserveCache,
                        surfaceProof: projectedSurfaceProof,
                        clearSurfaceID: surfaceID,
                        requiredReadScope: .surfaceOnly,
                        decisions: [
                            decision(
                                "surface.typedInsertionCleared",
                                fields: [
                                    "reason": "manualInsertionDidNotConsumeVisibleSuggestion",
                                    "text": insertedText,
                                    "fromRevisionId": String(fromRevisionId),
                                    "toRevisionId": String(toRevisionId),
                                ]
                            ),
                        ]
                        )
                    )
                }
                applyProjectedSurfaceProof(
                    projectedSurfaceProof,
                    active: &active
                )

                return finishManualEdit(
                    active,
                    decisionName: "manualGhost.inserted",
                    text: insertedText
                )

            case .deletedBackward(let textToRestore):
                guard let restoration = restoreDeletedBackwardText(
                    textToRestore,
                    edit: edit,
                    active: &active
                ) else {
                    return clearAfterDeleteCatchUp(
                        surfaceID: surfaceID,
                        surfaceProof: projectedSurfaceProof,
                        reason: "activeNormalDeleteBackward"
                    )
                }
                applyProjectedSurfaceProof(
                    projectedSurfaceProof,
                    active: &active
                )

                return finishManualEdit(
                    active,
                    decisionName: "manualGhost.restored",
                    text: textToRestore,
                    restorationSource: restoration.source,
                    invalidatedModelRequestID:
                        restoration.invalidatedModelRequestID
                )

            case .unknown:
                return terminateCurrentCandidate(
                    .staleOrSuperseded,
                    with: .clearHard
                )
            }
        }
    }

    private mutating func terminalHardClear(
        active: ActiveSuggestion,
        reason: String,
        outcome: String
    ) -> AutocompleteSessionUpdate {
        terminateCurrentCandidate(
            .staleOrSuperseded,
            with: AutocompleteSessionUpdate(
            display: .clear,
            modelSchedulingPolicy: .cancelActiveRequest,
            cancellationCachePolicy: .invalidateCache,
            clearSurfaceID: active.surfaceID,
            requiredReadScope: .fullContext,
            tabCapture: .unavailable,
            decisions: [
                decision(
                    "candidate.terminal",
                    fields: [
                        "reason": reason,
                        "lifecycleOutcome": outcome,
                    ].merging(
                        authorizationDiagnosticFields(active: active)
                    ) { current, _ in current }
                ),
            ]
            )
        )
    }

    mutating func idleKeystrokeCatchUp(
        surfaceID: String,
        fromRevisionId: UInt64,
        toRevisionId: UInt64,
        insertedText: String?,
        deletedCount: Int,
        modifiers: SuggestionKeystrokeModifiers,
        projectedDisplayReadiness: SuggestionKeystrokeProjectionDisplayReadiness,
        surfaceProof: SuggestionSurfaceState?,
        surfaceAdapterProjectedProof:
            SuggestionSurfaceState?
    ) -> AutocompleteSessionUpdate? {
        guard let surfaceProof,
              surfaceProof.surfaceID == surfaceID,
              surfaceProof.revisionId == fromRevisionId else {
            return nil
        }
        guard let edit = projectedKeystrokeEdit(
            surfaceID: surfaceID,
            fromRevisionId: fromRevisionId,
            toRevisionId: toRevisionId,
            insertedText: insertedText,
            deletedCount: deletedCount,
            modifiers: modifiers,
            currentRevisionId: surfaceProof.revisionId,
            beforeDraft: surfaceProof.draft
        ) else {
            return nil
        }
        guard let projectedSurfaceProof =
                validatedProjectedSurfaceProof(
            surfaceAdapterProjectedProof,
            from: surfaceProof,
            edit: edit,
            displayReadiness: projectedDisplayReadiness
                ) else {
            return nil
        }
        switch edit.kind {
        case .inserted(let text):
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: projectedSurfaceProof,
                requiredReadScope: .surfaceOnly,
                routingOutcome: .projectedIdleKeystroke,
                decisions: [
                    decision(
                        "surface.idleKeystrokeProjected",
                        fields: idleNonEmptyDraftReadScopeFields(
                            surface: projectedSurfaceProof,
                            reason: "insertedTextAfterClearedSuggestionNeedsSurfaceProof",
                            policy: "idleProjectedInsertUsesSurfaceOnly"
                        ).merging([
                            "text": text,
                            "fromRevisionId": String(fromRevisionId),
                            "toRevisionId": String(toRevisionId),
                        ]) { current, _ in current }
                    ),
                ]
                )
            )

        case .deletedBackward:
            return clearAfterDeleteCatchUp(
                surfaceID: surfaceID,
                surfaceProof: projectedSurfaceProof,
                reason: "idleDeleteBackward"
            )

        case .unknown:
            return nil
        }
    }

    mutating func clearAfterDeleteCatchUp(
        surfaceID: String,
        surfaceProof: SuggestionSurfaceState? = nil,
        reason: String
    ) -> AutocompleteSessionUpdate {
        surfaceRefreshCoordinator.clearReadinessStabilization()
        return terminateCurrentCandidate(
            .staleOrSuperseded,
            with: AutocompleteSessionUpdate(
            display: .clear,
            modelSchedulingPolicy: .cancelActiveRequest,
            cancellationCachePolicy: .preserveCache,
            surfaceProof: surfaceProof,
            clearSurfaceID: surfaceID,
            requiredReadScope: .surfaceOnly,
            decisions: [
                decision(
                    "model.initialRequestSuppressed",
                    fields: [
                        "reason": reason,
                        "clearSurfaceID": surfaceID,
                    ]
                ),
            ]
            )
        )
    }

    mutating func handleProjectedInitialKeystroke(
        surfaceID: String,
        fromRevisionId: UInt64,
        toRevisionId: UInt64,
        insertedText: String?,
        deletedCount: Int,
        modifiers: SuggestionKeystrokeModifiers,
        currentRevisionId: UInt64,
        beforeDraft: String,
        currentSurfaceProof: SuggestionSurfaceState,
        surfaceAdapterProjectedProof:
            SuggestionSurfaceState?,
        projectedDisplayReadiness: SuggestionKeystrokeProjectionDisplayReadiness,
        unsupportedProjectionBehavior: SuggestionKeystrokeUnsupportedProjectionBehavior
    ) -> AutocompleteSessionUpdate? {
        guard currentSurfaceProof.surfaceID == surfaceID else {
            return unsupportedKeystrokeProjectionUpdate(
                surfaceID: surfaceID,
                behavior: unsupportedProjectionBehavior,
                insertedText: insertedText,
                deletedCount: deletedCount
            )
        }
        guard let edit = projectedKeystrokeEdit(
            surfaceID: surfaceID,
            fromRevisionId: fromRevisionId,
            toRevisionId: toRevisionId,
            insertedText: insertedText,
            deletedCount: deletedCount,
            modifiers: modifiers,
            currentRevisionId: currentRevisionId,
            beforeDraft: beforeDraft
        ) else {
            return unsupportedKeystrokeProjectionUpdate(
                surfaceID: surfaceID,
                behavior: unsupportedProjectionBehavior,
                insertedText: insertedText,
                deletedCount: deletedCount
            )
        }
        guard let surfaceProof =
                validatedProjectedSurfaceProof(
            surfaceAdapterProjectedProof,
            from: currentSurfaceProof,
            edit: edit,
            displayReadiness: projectedDisplayReadiness
                ) else {
            return unsupportedKeystrokeProjectionUpdate(
                surfaceID: surfaceID,
                behavior: unsupportedProjectionBehavior,
                insertedText: insertedText,
                deletedCount: deletedCount
            )
        }
        switch edit.kind {
        case .inserted(let insertedText):
            return updateSurface(
                surfaceProof,
                trustedAppendedText: insertedText
            )

        case .deletedBackward:
            return clearAfterDeleteCatchUp(
                surfaceID: surfaceID,
                surfaceProof: surfaceProof,
                reason: "projectedInitialDeleteBackward"
            )

        case .unknown:
            return nil
        }
    }

    func projectedKeystrokeEdit(
        surfaceID: String,
        fromRevisionId: UInt64,
        toRevisionId: UInt64,
        insertedText: String?,
        deletedCount: Int,
        modifiers: SuggestionKeystrokeModifiers,
        currentRevisionId: UInt64,
        beforeDraft: String
    ) -> AutocompleteTextEdit? {
        guard currentRevisionId == fromRevisionId,
              toRevisionId > fromRevisionId else {
            return nil
        }

        if let insertedText, !insertedText.isEmpty {
            let allowed: SuggestionKeystrokeModifiers = [.shift, .option, .capsLock, .numericPad]
            guard deletedCount == 0,
                  modifiers.subtracting(allowed).isEmpty else {
                return nil
            }
            return AutocompleteTextEdit(
                surfaceID: surfaceID,
                fromRevisionId: fromRevisionId,
                toRevisionId: toRevisionId,
                beforeDraft: beforeDraft,
                afterDraft: beforeDraft + insertedText,
                kind: .inserted(text: insertedText)
            )
        }

        if deletedCount > 0 {
            let allowed: SuggestionKeystrokeModifiers = [.capsLock]
            guard insertedText == nil,
                  modifiers.subtracting(allowed).isEmpty,
                  beforeDraft.count >= deletedCount else {
                return nil
            }
            let textToRestore = String(beforeDraft.suffix(deletedCount))
            return AutocompleteTextEdit(
                surfaceID: surfaceID,
                fromRevisionId: fromRevisionId,
                toRevisionId: toRevisionId,
                beforeDraft: beforeDraft,
                afterDraft: String(beforeDraft.dropLast(deletedCount)),
                kind: .deletedBackward(text: textToRestore)
            )
        }

        return nil
    }

    func validatedProjectedSurfaceProof(
        _ projectedSurfaceProof:
            SuggestionSurfaceState?,
        from surface: SuggestionSurfaceState,
        edit: AutocompleteTextEdit,
        displayReadiness: SuggestionKeystrokeProjectionDisplayReadiness
    ) -> SuggestionSurfaceState? {
        guard let projectedSurfaceProof,
              projectedSurfaceProof.surfaceID ==
                surface.surfaceID,
              projectedSurfaceProof.revisionId ==
                edit.toRevisionId,
              AutocompleteUTF8Text.equals(
                  projectedSurfaceProof.draft,
                  edit.afterDraft
              ),
              projectedSurfaceProof.proofKind ==
                .projected,
              let projectionBaseDraft =
                projectedSurfaceProof
                    .projectionBaseDraft,
              AutocompleteUTF8Text.hasPrefix(
                  projectionBaseDraft,
                  in: projectedSurfaceProof.draft
              ) else {
            return nil
        }
        switch edit.kind {
        case .inserted:
            guard AutocompleteUTF8Text.hasPrefix(
                surface.draft,
                in: projectedSurfaceProof.draft
            ) else {
                return nil
            }
        case .deletedBackward:
            guard AutocompleteUTF8Text.hasPrefix(
                projectedSurfaceProof.draft,
                in: surface.draft
            ) else {
                return nil
            }
        case .unknown:
            return nil
        }
        if displayReadiness ==
                .suspendUntilLiveProof {
            guard projectedSurfaceProof.placement == nil,
                  !projectedSurfaceProof.canInject else {
                return nil
            }
        }
        return projectedSurfaceProof
    }

    mutating func unsupportedKeystrokeProjectionUpdate(
        surfaceID: String,
        behavior: SuggestionKeystrokeUnsupportedProjectionBehavior,
        insertedText: String?,
        deletedCount: Int
    ) -> AutocompleteSessionUpdate? {
        guard behavior == .invalidateSurface else {
            return nil
        }
        let reason = unsupportedKeystrokeProjectionReason(
            insertedText: insertedText,
            deletedCount: deletedCount
        )
        surfaceRefreshCoordinator.clear()
        return terminateCurrentCandidate(
            .staleOrSuperseded,
            with: AutocompleteSessionUpdate(
            display: .clear,
            modelSchedulingPolicy: .cancelActiveRequest,
            cancellationCachePolicy: .invalidateCache,
            clearSurfaceID: surfaceID,
            requiredReadScope: .fullContext,
            decisions: [
                decision(
                    "session.unsupportedKeystrokeProjection",
                    fields: [
                        "reason": reason,
                        "clearSurfaceID": surfaceID,
                        "unsupportedProjectionBehavior": String(describing: behavior),
                    ]
                ),
            ]
            )
        )
    }

    mutating func cancelUnprojectableInitialKeystroke(
        surfaceID: String,
        insertedText: String?,
        deletedCount: Int
    ) -> AutocompleteSessionUpdate {
        let reason = unsupportedKeystrokeProjectionReason(
            insertedText: insertedText,
            deletedCount: deletedCount
        )
        surfaceRefreshCoordinator.clearReadinessStabilization()
        return terminateCurrentCandidate(
            .staleOrSuperseded,
            with: AutocompleteSessionUpdate(
            display: .clear,
            modelSchedulingPolicy: .cancelActiveRequest,
            cancellationCachePolicy: .preserveCache,
            clearSurfaceID: surfaceID,
            requiredReadScope: .fullContext,
            decisions: [
                decision(
                    "model.initialRequestCancelled",
                    fields: [
                        "reason": reason,
                        "clearSurfaceID": surfaceID,
                    ]
                ),
            ]
            )
        )
    }

    func unsupportedKeystrokeProjectionReason(
        insertedText: String?,
        deletedCount: Int
    ) -> String {
        if insertedText?.isEmpty == false {
            return "unsupportedKeystrokeProjection:insertedText"
        }
        if deletedCount > 0 {
            return "unsupportedKeystrokeProjection:deleteBackward"
        }
        return "unsupportedKeystrokeProjection:unknown"
    }

    func applyProjectedSurfaceProof(
        _ projectedSurfaceProof: SuggestionSurfaceState,
        active: inout ActiveSuggestion
    ) {
        if let placement = projectedSurfaceProof.placement {
            active.placement = placement
        }
        active.surfaceProof = projectedSurfaceProof
        active.displaySuspendedUntilSurfaceProof = projectedSurfaceProof.placement == nil ||
            !projectedSurfaceProof.canInject
    }

    func applyPostAcceptanceSurfaceProof(
        _ projectedSurfaceProof: SuggestionSurfaceState,
        active: inout ActiveSuggestion
    ) -> Bool {
        guard projectedSurfaceProof.surfaceID ==
                active.surfaceID,
              projectedSurfaceProof.revisionId >=
                active.revisionId,
              AutocompleteUTF8Text.equals(
                  projectedSurfaceProof.draft,
                  expectedDraft(for: active)
              ),
              projectedSurfaceProof.proofKind ==
                .projected,
              let projectionBaseDraft =
                projectedSurfaceProof
                    .projectionBaseDraft,
              AutocompleteUTF8Text.hasPrefix(
                  projectionBaseDraft,
                  in: projectedSurfaceProof.draft
              ) else {
            return false
        }
        active.revisionId =
            projectedSurfaceProof.revisionId
        active.surfaceProof =
            projectedSurfaceProof
        if let placement =
                projectedSurfaceProof.placement {
            active.placement = placement
        }
        active.displaySuspendedUntilSurfaceProof =
            projectedSurfaceProof.placement == nil ||
            !projectedSurfaceProof.canInject
        return true
    }

    mutating func startProjectedInitialRequestAfterInvisibleSuggestionTyping(
        _ text: String,
        edit: AutocompleteTextEdit,
        active: ActiveSuggestion,
        surfaceProof: SuggestionSurfaceState?
    ) -> AutocompleteSessionUpdate? {
        guard !text.isEmpty,
              active.localVisibleSuggestionText == nil,
              AutocompleteUTF8Text.equals(
                  edit.beforeDraft,
                  expectedDraft(for: active)
              ),
              AutocompleteUTF8Text.equals(
                  edit.afterDraft,
                  edit.beforeDraft + text
              ),
              AutocompleteUTF8Text.equals(
                  active.basePrompt,
                  active.basePromptPrefix +
                      active.basePromptUserDraft
              ),
              active.pendingAcceptedText.isEmpty ||
                  AutocompleteUTF8Text.hasSuffix(
                      active.pendingAcceptedText,
                      in: active.basePromptUserDraft
                  ),
              let surfaceProof,
              surfaceProof.proofKind == .projected,
              surfaceProof.surfaceID == edit.surfaceID,
              surfaceProof.revisionId == edit.toRevisionId,
              AutocompleteUTF8Text.equals(
                  surfaceProof.draft,
                  edit.afterDraft
              ),
              let projection = surfaceOnlyDraftProjection(
                  previousDraft: edit.beforeDraft,
                  latestDraft: edit.afterDraft,
                  promptUserDraft: active.basePromptUserDraft,
                  promptPrefix: active.basePromptPrefix,
                  minimumPromptUserDraft: active.basePromptUserDraft,
                  constraints: active.promptProjectionConstraints
              ) else {
            return nil
        }

        guard AutocompleteUTF8Text.equals(
            projection.prompt,
            active.basePromptPrefix +
                projection.promptUserDraft
        ) else {
            return nil
        }

        let collapsedPendingAcceptedText = !active.pendingAcceptedText.isEmpty
        let hadInFlightInitial = active.inFlightInitial != nil
        let hadInFlightTopUp = active.inFlightTopUp != nil
        let hadInFlightModelRequest =
            hadInFlightInitial || hadInFlightTopUp
        let modelSchedulingPolicy: AutocompleteModelSchedulingPolicy =
            hadInFlightModelRequest
            ? .replaceActiveRequest
            : .preserveActiveRequest
        #if DEBUG
        let initialRequestDiagnosticFields = [
            "typedAhead": projection.typedAhead,
            "collapsedPendingAcceptedText": bool(collapsedPendingAcceptedText),
            "pendingAcceptedTextLength": String(active.pendingAcceptedText.count),
            "replacedInFlightInitial": bool(hadInFlightInitial),
            "replacedInFlightTopUp": bool(hadInFlightTopUp),
            "previousChunk0Length": String(active.chunk0.count),
            "previousHasChunk1": bool(active.chunk1 != nil),
        ]
        #else
        let initialRequestDiagnosticFields: [String: String] = [:]
        #endif

        return startProjectedInitialModelRequest(
            prompt: projection.prompt,
            promptPrefix: active.basePromptPrefix,
            promptUserDraft: projection.promptUserDraft,
            promptContextFrameID:
                active.promptContextFrameID,
            surroundingContextObservationRevision:
                active.surroundingContextObservationRevision,
            promptCapacityFallback:
                active.promptCapacityFallback,
            promptProjectionConstraints: active.promptProjectionConstraints,
            generationPolicy: active.generationPolicy,
            surface: surfaceProof,
            placement: surfaceProof.placement,
            displaySuspendedUntilSurfaceProof: surfaceProof.placement == nil || !surfaceProof.canInject,
            modelSchedulingPolicy: modelSchedulingPolicy,
            cancellationCachePolicy: .preserveCache,
            clearSurfaceID: nil,
            decisionName: "model.initialRequestProjected",
            reason: "manualTypingAfterInvisibleSuggestion",
            extraFields: initialRequestDiagnosticFields
        )
    }

    public func canAccept(
        _ interaction: SuggestionInteraction,
        surfaceProof: SuggestionSurfaceState
    ) -> Bool {
        guard case .acceptedRenderedPrefix(
            let displayID,
            let surfaceID,
            let revisionId,
            let acceptedUnitCount,
            let acceptedText
        ) = interaction else {
            return false
        }
        return expectedAcceptanceDelta(
            displayID: displayID,
            surfaceID: surfaceID,
            revisionId: revisionId,
            acceptedUnitCount: acceptedUnitCount,
            acceptedText: acceptedText,
            surfaceProof: surfaceProof
        ) != nil
    }

    func expectedAcceptanceDelta(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        acceptedUnitCount: Int,
        acceptedText: String,
        surfaceProof: SuggestionSurfaceState
    ) -> String? {
        guard case .active(var active) = state,
              active.surfaceID == surfaceID,
              applyAcceptanceSurfaceProof(
                  surfaceProof,
                  active: &active
              ),
              let acceptanceDelta = acceptedDelta(
                  displayID: displayID,
                  surfaceID: surfaceID,
                  revisionId: revisionId,
                  acceptedUnitCount: acceptedUnitCount,
                  acceptedText: acceptedText,
                  active: &active
              ),
              !acceptanceDelta.text.isEmpty else {
            return nil
        }
        return acceptanceDelta.text
    }

    public mutating func prepareAcceptance(
        surfaceProof: SuggestionSurfaceState,
        expectedToken: SuggestionAcceptanceToken
    ) -> AutocompletePreparedAcceptance? {
        guard case .active(var active) = state,
              active.surfaceID == surfaceProof.surfaceID,
              active.inFlightAcceptance == nil,
              applyAcceptanceSurfaceProofRecordingVerification(
                  surfaceProof,
                  active: &active
              ),
              active.pendingAcceptedText.isEmpty,
              let displayPlan = displayPlanForNextAcceptance(active: active),
              displayPlan.acceptedUnitCount < displayPlan.acceptanceUnits.count,
              expectedToken.displayID == displayPlan.displayID,
              expectedToken.surfaceID == displayPlan.surfaceID,
              expectedToken.revisionId == displayPlan.revisionId,
              expectedToken.nextAcceptedUnitCount == displayPlan.acceptedUnitCount + 1,
              AutocompleteUTF8Text.equals(
                  expectedToken.textToInject,
                  displayPlan.acceptanceUnits[
                      displayPlan.acceptedUnitCount
                  ]
              ),
              AutocompleteUTF8Text.equals(
                  active.nextAuthorizedAcceptanceUnit,
                  expectedToken.textToInject
              ) else {
            return nil
        }

        let nextAcceptedUnitCount = displayPlan.acceptedUnitCount + 1
        guard let acceptedText = displayPlan.acceptedText(through: nextAcceptedUnitCount) else {
            return nil
        }
        let interaction = SuggestionInteraction.acceptedRenderedPrefix(
            displayID: displayPlan.displayID,
            surfaceID: displayPlan.surfaceID,
            revisionId: displayPlan.revisionId,
            acceptedUnitCount: nextAcceptedUnitCount,
            acceptedText: acceptedText
        )
        guard canAccept(interaction, surfaceProof: surfaceProof) else {
            return nil
        }
        guard let authorizedInjection = SuggestionAuthorizedInjection(
            displayID: displayPlan.displayID,
            surfaceID: displayPlan.surfaceID,
            revisionId: displayPlan.revisionId,
            acceptedUnitCount: nextAcceptedUnitCount,
            acceptedText: acceptedText,
            textToInject: displayPlan.acceptanceUnits[displayPlan.acceptedUnitCount]
        ) else {
            return nil
        }
        active.inFlightAcceptance = InFlightAcceptance(
            displayPlan: displayPlan,
            localVisibleSuggestionText: active.localVisibleSuggestionText,
            authorizedVisibleSuggestionText: active.authorizedVisibleSuggestionText,
            surfaceProof: active.surfaceProof
        )
        state = .active(active)
        return AutocompletePreparedAcceptance(
            interaction: interaction,
            authorizedInjection: authorizedInjection
        )
    }

    public func canPrepareAcceptance(
        surfaceProof: SuggestionSurfaceState,
        expectedToken: SuggestionAcceptanceToken
    ) -> Bool {
        var copy = self
        return copy.prepareAcceptance(
            surfaceProof: surfaceProof,
            expectedToken: expectedToken
        ) != nil
    }

    func canDismiss(surfaceID: String, revisionId: UInt64) -> Bool {
        switch state {
        case .idle:
            return false
        case .waitingInitial(let waiting):
            return waiting.surfaceID == surfaceID && waiting.revisionId == revisionId
        case .hiddenInitial(let hidden):
            return hidden.surfaceID == surfaceID && hidden.revisionId == revisionId
        case .active(let active):
            return active.surfaceID == surfaceID && active.revisionId == revisionId
        }
    }

}
