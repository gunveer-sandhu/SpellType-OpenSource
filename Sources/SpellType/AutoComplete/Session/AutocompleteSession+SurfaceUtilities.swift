import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    enum ActiveWritingProofMatch: Equatable, Sendable {
        case exact
        case boundaryWhitespaceProjection
        case continuationPromptReframe
        case mismatch
    }

    func isEmptyUserDraft(_ draft: String) -> Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func canPreserveRenderedDisplayOnSurfaceRefresh(
        _ active: ActiveSuggestion,
        wasDisplaySuspended: Bool,
        placementChanged: Bool,
        suggestionChanged: Bool
    ) -> Bool {
        guard !wasDisplaySuspended,
              !placementChanged,
              !suggestionChanged,
              active.locallyAcceptableDisplayID == nil,
              let latestDisplayPlan = active.latestDisplayPlan,
              let renderedDisplayPlan = active.renderedDisplayPlan,
              latestDisplayPlan == renderedDisplayPlan,
              SuggestionRenderedPlacementPreservationCompatibility.isCompatible(
                  active.placement,
                  renderedDisplayPlan.fittedPlacement,
                  requiredInlineWidth: CGFloat(
                      renderedDisplayPlan.requiredInlineWidth
                  )
              ) else {
            return false
        }
        return true
    }

    /// Publishes only the readiness transition for the exact display token
    /// that was already on screen while a Tab-injected draft suffix remained
    /// unproven. A projected proof cannot settle host mutation, and a partial
    /// proof must keep the token held.
    func exactPhysicalAcceptanceSettlement(
        hadPendingAcceptedTextBeforeProof: Bool,
        proofKind: SuggestionSurfaceProofKind,
        active: ActiveSuggestion
    ) -> AutocompleteExactPhysicalAcceptanceSettlement {
        guard hadPendingAcceptedTextBeforeProof,
              proofKind == .live,
              active.pendingAcceptedText.isEmpty,
              active.inFlightAcceptance == nil,
              let acceptanceCapture = acceptanceCaptureContract(
                  for: active
              ),
              acceptanceCapture.dispatchReadiness == .ready else {
            return .unchanged
        }
        return .ready(acceptanceCapture)
    }

    mutating func invalidWritingSurfaceUpdate(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState
    ) -> AutocompleteSessionUpdate? {
        guard writing.surfaceID == surface.surfaceID,
              writing.revisionId == surface.revisionId,
              surfaceObservationDoesNotContradict(
                  expected:
                      writing.surroundingContextObservationRevision,
                  observed:
                      surface.surroundingContextObservationRevision
              ) else {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: .clearHard
            )
        }
        if let reason = writing.promptProjectionConstraints
            .projectedPromptRejectionReason(prompt: writing.prompt) {
            return invalidWritingContractUpdate(
                writing: writing,
                surface: surface,
                reason: reason
            )
        }
        guard AutocompleteUTF8Text.equals(
            writing.userDraft,
            surface.draft
        ) else {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: AutocompleteSessionUpdate(
                display: .clear,
                modelSchedulingPolicy: .cancelActiveRequest,
                cancellationCachePolicy: .invalidateCache,
                surfaceProof: surface,
                requiredReadScope: .fullContext,
                decisions: [
                    decision(
                        "writingContract.invalid",
                        fields: ["reason": "userDraftDoesNotMatchSurfaceDraft"]
                    ),
                ]
                )
            )
        }
        return nil
    }

    mutating func invalidWritingContractUpdate(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        reason: String
    ) -> AutocompleteSessionUpdate {
        _ = writing
        return terminateCurrentCandidate(
            .staleOrSuperseded,
            with: AutocompleteSessionUpdate(
            display: .clear,
            modelSchedulingPolicy: .cancelActiveRequest,
            cancellationCachePolicy: .invalidateCache,
            surfaceProof: surface,
            requiredReadScope: .fullContext,
            decisions: [
                decision(
                    "writingContract.invalid",
                    fields: ["reason": reason]
                ),
            ]
            )
        )
    }

    func writingExtendsRequest(
        _ writing: WritingAutocompleteContract,
        requestPromptPrefix: String,
        requestPromptUserDraft: String,
        requestPromptContextFrameID: String?,
        requestSurroundingContextObservationRevision: UInt64?,
        requestPromptCapacityFallback:
            WritingPromptCapacityFallback?,
        generationPolicy: AutocompleteGenerationPolicy
    ) -> Bool {
        writing.promptPrefixMatchesExactly(requestPromptPrefix) &&
            AutocompleteUTF8Text.hasPrefix(
                requestPromptUserDraft,
                in: writing.promptUserDraft
            ) &&
            writing.promptContextFrameID ==
                requestPromptContextFrameID &&
            writing.surroundingContextObservationRevision ==
                requestSurroundingContextObservationRevision &&
            writing.promptCapacityFallback ==
                requestPromptCapacityFallback &&
            self.generationPolicy(for: writing) == generationPolicy
    }

    /// A missing surface observation is an absence of evidence, so callers may
    /// preserve a candidate only under the bounded full-context revalidation
    /// lease. A present observation is stronger and must identify the exact
    /// context that admitted the candidate.
    func surfaceObservationDoesNotContradict(
        expected: UInt64?,
        observed: UInt64?
    ) -> Bool {
        guard let observed else { return true }
        return expected == observed
    }

    func currentCandidateObservationMatches(
        _ surface: SuggestionSurfaceState
    ) -> Bool {
        let expected: UInt64?
        switch state {
        case .idle:
            return true
        case .waitingInitial(let waiting):
            expected =
                waiting.requestSurroundingContextObservationRevision
        case .hiddenInitial(let hidden):
            expected = hidden.surroundingContextObservationRevision
        case .active(let active):
            expected = active.surroundingContextObservationRevision
        }
        return surfaceObservationDoesNotContradict(
            expected: expected,
            observed: surface.surroundingContextObservationRevision
        )
    }

    func surfaceOnlyDraftProjection(
        previousDraft: String,
        latestDraft: String,
        promptUserDraft: String,
        promptPrefix: String,
        minimumPromptUserDraft: String,
        constraints: WritingPromptProjectionConstraints,
        trustedAppendedText: String? = nil
    ) -> (
        prompt: String,
        promptUserDraft: String,
        typedAhead: String,
        requiresModelReanchor: Bool
    )? {
        guard AutocompleteUTF8Text.hasPrefix(
            minimumPromptUserDraft,
            in: promptUserDraft
        ) else {
            return nil
        }

        let latestPromptUserDraft: String
        let projectedText: String?
        if let trustedAppendedText {
            guard AutocompleteUTF8Text.equals(
                latestDraft,
                previousDraft + trustedAppendedText
            ) else {
                return nil
            }
            latestPromptUserDraft = promptUserDraft + trustedAppendedText
            projectedText = trustedAppendedText
        } else if let insertedText =
            AutocompleteUTF8Text.droppingPrefix(
                previousDraft,
                from: latestDraft
            ) {
            if previousDraft.isEmpty {
                guard promptUserDraft.isEmpty else { return nil }
            } else {
                guard !promptUserDraft.isEmpty,
                      AutocompleteUTF8Text.hasSuffix(
                          promptUserDraft,
                          in: previousDraft
                      ) else {
                    return nil
                }
            }
            latestPromptUserDraft = promptUserDraft + insertedText
            projectedText = insertedText
        } else if let insertion = insertionProjection(
            previousDraft: previousDraft,
            latestDraft: latestDraft,
            promptUserDraft: promptUserDraft
        ) {
            latestPromptUserDraft = insertion.promptUserDraft
            projectedText = insertion.insertedText
        } else {
            return nil
        }
        guard let promptProjection = constraints.projectPrompt(
            promptPrefix: promptPrefix,
            promptUserDraft: latestPromptUserDraft,
            insertedText: projectedText
        ) else {
            return nil
        }
        let anchoredTypedAhead =
            AutocompleteUTF8Text.droppingPrefix(
                minimumPromptUserDraft,
                from: promptProjection.promptUserDraft
            )
        let preservesModelAnchor = anchoredTypedAhead != nil
        let typedAhead =
            anchoredTypedAhead ?? (projectedText ?? "")
        return (
            prompt: promptProjection.prompt,
            promptUserDraft: promptProjection.promptUserDraft,
            typedAhead: typedAhead,
            requiresModelReanchor: !preservesModelAnchor
        )
    }

    func trustedPromptProjectionRequiresFullContext(
        insertedText: String,
        constraints: WritingPromptProjectionConstraints
    ) -> Bool {
        constraints.invalidatesOnNewline &&
            insertedText.contains(where: \.isNewline)
    }

    func promptProjectionConstraints(
        for surfaceID: String
    ) -> WritingPromptProjectionConstraints? {
        switch state {
        case .waitingInitial(let waiting) where waiting.surfaceID == surfaceID:
            return waiting.promptProjectionConstraints
        case .hiddenInitial(let hidden) where hidden.surfaceID == surfaceID:
            return hidden.promptProjectionConstraints
        case .active(let active) where active.surfaceID == surfaceID:
            return active.promptProjectionConstraints
        case .idle, .waitingInitial, .hiddenInitial, .active:
            return nil
        }
    }

    func shouldImmediatelyReanchorSilentInitialRequest(
        waiting: WaitingInitial,
        typedAhead: String
    ) -> Bool {
        guard waiting.isSilent,
              isEmptyUserDraft(waiting.draft),
              waiting.requestPromptUserDraft.isEmpty else {
            return false
        }
        return typedAhead.contains { !$0.isWhitespace }
    }

    func silentInitialTypedAheadReanchorFields(
        waiting: WaitingInitial,
        typedAhead: String,
        latestPrompt: String,
        latestPromptUserDraft: String,
        placement: SuggestionPlacement?,
        canInject: Bool,
        cachePolicy: AutocompleteCancellationCachePolicy
    ) -> [String: String] {
        #if DEBUG
        return [
            "typedAhead": typedAhead,
            "typedAheadLength": String(typedAhead.count),
            "requestPrompt": waiting.request.prompt,
            "requestPromptUserDraft": waiting.requestPromptUserDraft,
            "requestPromptUserDraftIsEmpty": bool(waiting.requestPromptUserDraft.isEmpty),
            "requestDraftWasEmpty": bool(isEmptyUserDraft(waiting.draft)),
            "previousRequestID": String(waiting.request.id),
            "latestPrompt": latestPrompt,
            "latestPromptUserDraft": latestPromptUserDraft,
            "placementAvailable": bool(placement != nil),
            "canInject": bool(canInject),
            "cachePolicy": cachePolicy.rawValue,
        ]
        #else
        _ = waiting
        _ = typedAhead
        _ = latestPrompt
        _ = latestPromptUserDraft
        _ = placement
        _ = canInject
        _ = cachePolicy
        return [:]
        #endif
    }

    private func insertionProjection(
        previousDraft: String,
        latestDraft: String,
        promptUserDraft: String
    ) -> (promptUserDraft: String, insertedText: String)? {
        guard !promptUserDraft.isEmpty,
              AutocompleteUTF8Text.hasSuffix(
                  promptUserDraft,
                  in: previousDraft
              ),
              let insertion = AutocompleteUTF8Text.insertion(
                  from: previousDraft,
                  to: latestDraft
              ) else {
            return nil
        }
        let promptStartOffset =
            previousDraft.utf8.count - promptUserDraft.utf8.count
        guard insertion.utf8Offset >= promptStartOffset else {
            return nil
        }

        let promptInsertionOffset =
            insertion.utf8Offset - promptStartOffset
        guard let projectedPromptUserDraft =
            AutocompleteUTF8Text.inserting(
                insertion.text,
                atUTF8Offset: promptInsertionOffset,
                in: promptUserDraft
            ) else {
            return nil
        }
        return (
            promptUserDraft: projectedPromptUserDraft,
            insertedText: insertion.text
        )
    }

    func boundaryWhitespaceCollapsedSurfaceProof(
        _ surface: SuggestionSurfaceState,
        expectedDraft: String,
        preservingProjectedGeometryFrom projectedSurface:
            SuggestionSurfaceState?,
        allowsMissingSuffix: (String) -> Bool
    ) -> SuggestionSurfaceState? {
        guard let missingSuffix = boundaryWhitespaceMissingSuffix(
            surfaceDraft: surface.draft,
            expectedDraft: expectedDraft
        ),
              allowsMissingSuffix(missingSuffix),
              let projectedSurface,
              projectedSurface.surfaceID ==
                surface.surfaceID,
              projectedSurface.proofKind ==
                .projected,
              surfaceObservationDoesNotContradict(
                  expected:
                      projectedSurface
                          .surroundingContextObservationRevision,
                  observed:
                      surface.surroundingContextObservationRevision
              ),
              AutocompleteUTF8Text.equals(
                  projectedSurface.draft,
                  expectedDraft
              ),
              let projectionBaseDraft =
                projectedSurface.projectionBaseDraft,
              AutocompleteUTF8Text.hasPrefix(
                  projectionBaseDraft,
                  in: surface.draft
              ) else {
            return nil
        }
        return SuggestionSurfaceState(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            surroundingContextObservationRevision:
                projectedSurface
                    .surroundingContextObservationRevision,
            draft: expectedDraft,
            placementReadiness:
                projectedSurface.placementReadiness,
            canInject:
                surface.canInject &&
                projectedSurface.canInject,
            proofKind: .projected,
            projectionBaseDraft: projectionBaseDraft
        )
    }

    mutating func laggingSurfaceReadSuffix(
        surfaceID: String,
        surfaceDraft: String,
        expectedDraft: String
    ) -> String? {
        guard surfaceRefreshCoordinator.isLaggingTextMutationRead(
                  surfaceID: surfaceID,
                  surfaceDraft: surfaceDraft,
                  expectedDraft: expectedDraft
              ) else {
            return nil
        }
        return AutocompleteUTF8Text.droppingPrefix(
            surfaceDraft,
            from: expectedDraft
        )
    }

    func provenSurfaceProof(
        _ surface: SuggestionSurfaceState,
        active: ActiveSuggestion
    ) -> SuggestionSurfaceState {
        boundaryWhitespaceCollapsedSurfaceProof(
            surface,
            expectedDraft: expectedDraft(for: active),
            preservingProjectedGeometryFrom:
                active.surfaceProof,
            allowsMissingSuffix: { missingSuffix in
                active.pendingAcceptedText.isEmpty &&
                    AutocompleteUTF8Text.hasSuffix(
                        missingSuffix,
                        in: active.manuallyConsumedText
                    )
            }
        ) ?? surface
    }

    mutating func reconcileActiveSurfaceProof(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        active: inout ActiveSuggestion,
        displayReadiness: ActiveSurfaceDisplayReadiness
    ) -> ActiveSurfaceProofReconciliationResult {
        reconcileActiveSurfaceProofState(
            writing: writing,
            surface: surface,
            active: &active,
            displayReadiness: displayReadiness
        )
    }

    mutating func reconcileActiveSurfaceOnlyProof(
        surface: SuggestionSurfaceState,
        active: inout ActiveSuggestion,
        displayReadiness: ActiveSurfaceDisplayReadiness
    ) -> ActiveSurfaceProofReconciliationResult {
        reconcileActiveSurfaceProofState(
            writing: nil,
            surface: surface,
            active: &active,
            displayReadiness: displayReadiness
        )
    }

    private mutating func reconcileActiveSurfaceProofState(
        writing: WritingAutocompleteContract?,
        surface: SuggestionSurfaceState,
        active: inout ActiveSuggestion,
        displayReadiness: ActiveSurfaceDisplayReadiness
    ) -> ActiveSurfaceProofReconciliationResult {
        guard active.surfaceID == surface.surfaceID else {
            return .differentSurface(clearSurfaceID: active.surfaceID)
        }
        guard surface.revisionId >= active.revisionId else {
            return .staleRevision
        }
        guard surfaceObservationDoesNotContradict(
            expected: active.surroundingContextObservationRevision,
            observed: surface.surroundingContextObservationRevision
        ) else {
            return .writingMismatch
        }

        let pendingAcceptanceLengthBeforeProof =
            active.pendingAcceptedText.count
        let proofResult = prove(
            surfaceDraft: surface.draft,
            proofKind: surface.proofKind,
            active: &active
        )
        #if DEBUG
        if surface.proofKind == .live {
            let confirmedLength = max(
                0,
                pendingAcceptanceLengthBeforeProof -
                    active.pendingAcceptedText.count
            )
            if confirmedLength > 0 {
                confirmPendingAcceptanceVerification(
                    textLength: confirmedLength,
                    surfaceID: active.surfaceID,
                    opportunityID: active.opportunityID,
                    proofSource: "liveSurfaceProof",
                    proofRevisionId: surface.revisionId
                )
            } else if proofResult == .failed,
                      pendingAcceptanceLengthBeforeProof > 0 {
                contradictPendingAcceptanceVerification(
                    surfaceID: active.surfaceID,
                    opportunityID: active.opportunityID,
                    proofSource: "liveSurfaceProof",
                    proofRevisionId: surface.revisionId
                )
            }
        }
        #endif

        switch proofResult {
        case .failed:
            return .proofFailed

        case .waitingForFullProof:
            if let writing {
                guard let expectedPrompt = promptForCurrentProof(active),
                      let expectedPromptUserDraft = promptUserDraftForCurrentProof(active),
                      AutocompleteUTF8Text.equals(
                          writing.prompt,
                          expectedPrompt
                      ),
                      AutocompleteUTF8Text.equals(
                          writing.promptUserDraft,
                          expectedPromptUserDraft
                      ),
                      writing.promptCapacityFallback ==
                          active.promptCapacityFallback,
                      generationPolicy(for: writing) == active.generationPolicy else {
                    return .writingMismatch
                }
            }
            return .waitingForFullProof

        case .proven:
            let resolvedSurfaceProof = provenSurfaceProof(surface, active: active)
            let writingMatchDecisions: [AutocompleteSessionDecision]
            if let writing {
                let writingMatch = activeWritingProofMatch(
                    writing,
                    surface: surface,
                    active: active
                )
                guard writingMatch != .mismatch else {
                    return .writingMismatch
                }
                writingMatchDecisions = activeWritingProofMatchDecisions(
                    writingMatch,
                    writing: writing,
                    active: active
                )
            } else {
                writingMatchDecisions = []
            }
            let displayComparisonBaseline = active
            let revisionChanged = active.revisionId != resolvedSurfaceProof.revisionId
            let wasDisplaySuspended = active.displaySuspendedUntilSurfaceProof
            let placementChanged: Bool
            active.revisionId = resolvedSurfaceProof.revisionId
            active.surfaceProof = resolvedSurfaceProof

            switch displayReadiness {
            case .renderable(let placement):
                let resolvedPlacement = resolvedSurfaceProof.placement ?? placement
                placementChanged = !SuggestionPlacementCompatibility.isCompatible(
                    active.placement,
                    resolvedPlacement
                )
                active.placement = resolvedPlacement
                active.displaySuspendedUntilSurfaceProof = false

            case .suspended:
                placementChanged = false
                active.displaySuspendedUntilSurfaceProof = true
            }

            return .proven(ActiveSurfaceProofReconciliation(
                displayComparisonBaseline: displayComparisonBaseline,
                resolvedSurfaceProof: resolvedSurfaceProof,
                writingMatchDecisions: writingMatchDecisions,
                revisionChanged: revisionChanged,
                placementChanged: placementChanged,
                wasDisplaySuspended: wasDisplaySuspended
            ))
        }
    }

    func activeAllowsBoundaryWhitespaceCollapsedProof(
        surfaceDraft: String,
        active: ActiveSuggestion
    ) -> Bool {
        guard active.pendingAcceptedText.isEmpty,
              let missingSuffix = boundaryWhitespaceMissingSuffix(
                  surfaceDraft: surfaceDraft,
                  expectedDraft: expectedDraft(for: active)
              ) else {
            return false
        }
        return AutocompleteUTF8Text.hasSuffix(
            missingSuffix,
            in: active.manuallyConsumedText
        )
    }

    func writingMatchesActiveDraftOrBoundaryWhitespaceProjection(
        _ writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        active: ActiveSuggestion
    ) -> Bool {
        activeWritingProofMatch(
            writing,
            surface: surface,
            active: active
        ) != .mismatch
    }

    func activeWritingProofMatch(
        _ writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        active: ActiveSuggestion
    ) -> ActiveWritingProofMatch {
        guard writing.promptContextFrameID ==
                  active.promptContextFrameID,
              writing.surroundingContextObservationRevision ==
                  active.surroundingContextObservationRevision,
              writing.promptCapacityFallback ==
                  active.promptCapacityFallback,
              generationPolicy(for: writing) ==
                  active.generationPolicy else {
            return .mismatch
        }
        if AutocompleteUTF8Text.equals(
            writing.prompt,
            active.basePrompt
        ),
           AutocompleteUTF8Text.equals(
               writing.promptUserDraft,
               active.basePromptUserDraft
           ) {
            return .exact
        }
        if activeWritingMatchesBoundaryWhitespaceProjection(
            writing,
            surface: surface,
            active: active
        ) {
            return .boundaryWhitespaceProjection
        }
        if activeWritingMatchesContinuationPromptReframe(
            writing,
            surface: surface,
            active: active
        ) {
            return .continuationPromptReframe
        }
        return .mismatch
    }

    func activeWritingProofMatchDecisions(
        _ match: ActiveWritingProofMatch,
        writing: WritingAutocompleteContract,
        active: ActiveSuggestion
    ) -> [AutocompleteSessionDecision] {
        guard match == .continuationPromptReframe else { return [] }
        return [
            decision(
                "activeContinuation.promptReframePreserved",
                fields: [
                    "reason": "promptUserDraftTailWindowAdvanced",
                    "previousPromptUserDraftLength": String(active.basePromptUserDraft.count),
                    "latestPromptUserDraftLength": String(writing.promptUserDraft.count),
                    "previousPromptLength": String(active.basePrompt.count),
                    "latestPromptLength": String(writing.prompt.count),
                    "inFlightTopUpID": active.inFlightTopUp.map {
                        String($0.request.id)
                    } ?? "nil",
                    "preserveTabCaptureUntilTopUpDisplay": bool(active.preserveTabCaptureUntilTopUpDisplay),
                ]
            ),
        ]
    }

    func activeWritingMatchesBoundaryWhitespaceProjection(
        _ writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        active: ActiveSuggestion
    ) -> Bool {
        guard active.pendingAcceptedText.isEmpty,
              writing.promptPrefixMatchesExactly(
                  active.basePromptPrefix
              ),
              let missingSuffix = boundaryWhitespaceMissingSuffix(
                  surfaceDraft: surface.draft,
                  expectedDraft: expectedDraft(for: active)
              ),
              AutocompleteUTF8Text.hasSuffix(
                  missingSuffix,
                  in: active.manuallyConsumedText
              ),
              AutocompleteUTF8Text.equals(
                  writing.promptUserDraft + missingSuffix,
                  active.basePromptUserDraft
              ) else {
            return false
        }
        return true
    }

    func activeWritingMatchesContinuationPromptReframe(
        _ writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        active: ActiveSuggestion
    ) -> Bool {
        guard active.pendingAcceptedText.isEmpty,
              AutocompleteUTF8Text.equals(
                  surface.draft,
                  expectedDraft(for: active)
              ),
              AutocompleteUTF8Text.equals(
                  writing.userDraft,
                  surface.draft
              ),
              !AutocompleteUTF8Text.equals(
                  writing.promptUserDraft,
                  active.basePromptUserDraft
              ),
              !writing.promptUserDraft.isEmpty,
              AutocompleteUTF8Text.hasSuffix(
                  writing.promptUserDraft,
                  in: active.basePromptUserDraft
              ),
              writing.promptPrefixMatchesExactly(
                  active.basePromptPrefix
              ) else {
            return false
        }
        return true
    }

    private func boundaryWhitespaceMissingSuffix(
        surfaceDraft: String,
        expectedDraft: String
    ) -> String? {
        guard let missingSuffix =
                AutocompleteUTF8Text.droppingPrefix(
                    surfaceDraft,
                    from: expectedDraft
                ),
              !missingSuffix.isEmpty else {
            return nil
        }
        guard AutocompleteBoundaryWhitespace.isInlineBoundaryWhitespaceOnly(missingSuffix) else {
            return nil
        }
        return missingSuffix
    }

    func prove(
        surfaceDraft: String,
        proofKind: SuggestionSurfaceProofKind,
        active: inout ActiveSuggestion
    ) -> ProofResult {
        if active.pendingAcceptedText.isEmpty {
            if AutocompleteUTF8Text.equals(
                surfaceDraft,
                active.lastProvenDraft
            ) {
                return .proven
            }
            return activeAllowsBoundaryWhitespaceCollapsedProof(
                surfaceDraft: surfaceDraft,
                active: active
            ) ? .proven : .failed
        }

        // A locally projected draft is useful for immediate placement and
        // visible-contract advancement, but it cannot prove that the host
        // actually committed an earlier injected unit.
        guard proofKind == .live else {
            return .waitingForFullProof
        }

        guard let provenSuffix =
                AutocompleteUTF8Text.droppingPrefix(
                    active.lastProvenDraft,
                    from: surfaceDraft
                ) else {
            return .failed
        }

        guard !provenSuffix.isEmpty else {
            return .waitingForFullProof
        }
        guard let remainingPendingAcceptedText =
                AutocompleteUTF8Text.droppingPrefix(
                    provenSuffix,
                    from: active.pendingAcceptedText
                ) else {
            return .failed
        }
        guard discardProvenPendingAcceptancePrefix(
            provenSuffix,
            active: &active
        ) else {
            return .failed
        }

        active.lastProvenDraft = surfaceDraft
        active.pendingAcceptedText = remainingPendingAcceptedText
        return active.pendingAcceptedText.isEmpty ? .proven : .waitingForFullProof
    }

}
