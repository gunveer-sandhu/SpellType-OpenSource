import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    func acceptedDelta(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        acceptedUnitCount: Int,
        acceptedText: String,
        active: inout ActiveSuggestion
    ) -> AcceptanceDelta? {
        guard acceptedUnitCount >= 0 else { return nil }

        guard var displayPlan = acceptableDisplayPlan(
            displayID: displayID,
            surfaceID: surfaceID,
            revisionId: revisionId,
            active: &active
        ) else {
            return retiredAcceptedDelta(
                displayID: displayID,
                surfaceID: surfaceID,
                revisionId: revisionId,
                acceptedUnitCount: acceptedUnitCount,
                acceptedText: acceptedText,
                active: &active
            )
        }

        guard let expectedAcceptedText = displayPlan.acceptedText(through: acceptedUnitCount),
              AutocompleteUTF8Text.equals(
                  expectedAcceptedText,
                  acceptedText
              ) else {
            return nil
        }

        if acceptedUnitCount <= displayPlan.acceptedUnitCount {
            return AcceptanceDelta(text: "")
        }
        guard acceptedUnitCount == displayPlan.acceptedUnitCount + 1 else {
            return nil
        }

        guard let previouslyAcceptedText = displayPlan.acceptedText(through: displayPlan.acceptedUnitCount) else {
            return nil
        }

        let targetPrompt = displayPlan.basePrompt + acceptedText
        if AutocompleteUTF8Text.hasPrefix(
            targetPrompt,
            in: active.basePrompt
        ) {
            displayPlan.acceptedUnitCount = acceptedUnitCount
            store(displayPlan: displayPlan, active: &active)
            return AcceptanceDelta(text: "")
        }

        guard AutocompleteUTF8Text.equals(
            active.basePrompt,
            displayPlan.basePrompt + previouslyAcceptedText
        ),
              let delta = AutocompleteUTF8Text.droppingPrefix(
                  previouslyAcceptedText,
                  from: acceptedText
              ) else {
            return nil
        }

        guard !delta.isEmpty,
              canAdvance(active: active, acceptedText: delta) else {
            return nil
        }

        displayPlan.acceptedUnitCount = acceptedUnitCount
        store(displayPlan: displayPlan, active: &active)
        return AcceptanceDelta(text: delta)
    }

    mutating func handleTextEdit(
        _ edit: AutocompleteTextEdit,
        active: inout ActiveSuggestion,
        allowsReversibleGhostEdit: Bool = false
    ) -> TextEditUpdate {
        switch edit.kind {
        case .inserted(let text):
            if let acknowledged = acknowledgePendingAcceptedInsertionPrefix(text, edit: edit, active: &active) {
                #if DEBUG
                confirmPendingAcceptanceVerification(
                    textLength:
                        acknowledged.pendingAcceptedText.count,
                    surfaceID: active.surfaceID,
                    opportunityID: active.opportunityID,
                    proofSource: "typedEditAcknowledgement",
                    proofRevisionId: edit.toRevisionId
                )
                #endif
                guard !acknowledged.manualSuffix.isEmpty else {
                    active.displayID = makeDisplayID()
                    return TextEditUpdate(
                        wasHandled: true,
                        update: finish(
                            active,
                            decisions: [
                                decision(
                                    "pendingAcceptance.acknowledged",
                                    fields: [
                                        "text": acknowledged.pendingAcceptedText,
                                    ]
                                ),
                            ]
                        )
                    )
                }
                guard allowsReversibleGhostEdit else {
                    state = .idle
                    return TextEditUpdate(wasHandled: false, update: .clear)
                }
                let manualSuffixEdit = AutocompleteTextEdit(
                    surfaceID: edit.surfaceID,
                    fromRevisionId: edit.fromRevisionId,
                    toRevisionId: edit.toRevisionId,
                    beforeDraft: edit.beforeDraft + acknowledged.pendingAcceptedText,
                    afterDraft: edit.afterDraft,
                    kind: .inserted(text: acknowledged.manualSuffix)
                )
                guard consumeManualInsertion(
                    acknowledged.manualSuffix,
                    edit: manualSuffixEdit,
                    active: &active
                ) else {
                    state = .idle
                    return TextEditUpdate(wasHandled: false, update: .clear)
                }
                return TextEditUpdate(
                    wasHandled: true,
                    update: finishManualEdit(
                        active,
                        decisionName: "manualGhost.inserted",
                        text: acknowledged.manualSuffix
                    )
                )
            }
            guard allowsReversibleGhostEdit else {
                state = .idle
                return TextEditUpdate(wasHandled: false, update: .clear)
            }
            guard consumeManualInsertion(
                text,
                edit: edit,
                active: &active
            ) else {
                state = .idle
                return TextEditUpdate(wasHandled: false, update: .clear)
            }
            return TextEditUpdate(
                wasHandled: true,
                update: finishManualEdit(
                    active,
                    decisionName: "manualGhost.inserted",
                    text: text
                )
            )

        case .deletedBackward(let text):
            guard allowsReversibleGhostEdit else {
                state = .idle
                return TextEditUpdate(wasHandled: false, update: .clear)
            }
            guard let restoration = restoreDeletedBackwardText(
                text,
                edit: edit,
                active: &active
            ) else {
                state = .idle
                return TextEditUpdate(wasHandled: false, update: .clear)
            }
            return TextEditUpdate(
                wasHandled: true,
                update: finishManualEdit(
                    active,
                    decisionName: "manualGhost.restored",
                    text: text,
                    restorationSource: restoration.source,
                    invalidatedModelRequestID:
                        restoration.invalidatedModelRequestID
                )
            )

        case .unknown:
            state = .idle
            return TextEditUpdate(wasHandled: false, update: .clear)
        }
    }

    func applyAcceptanceSurfaceProof(
        _ surfaceProof: SuggestionSurfaceState,
        active: inout ActiveSuggestion,
        allowsPreparedOlderRevision: Bool = false
    ) -> Bool {
        guard surfaceProof.surfaceID == active.surfaceID,
              (allowsPreparedOlderRevision || surfaceProof.revisionId >= active.revisionId),
              surfaceObservationDoesNotContradict(
                  expected:
                      active.surroundingContextObservationRevision,
                  observed:
                      surfaceProof.surroundingContextObservationRevision
              ),
              surfaceProof.canInject,
              let placement = surfaceProof.placement else {
            return false
        }

        guard prove(
            surfaceDraft: surfaceProof.draft,
            proofKind: surfaceProof.proofKind,
            active: &active
        ) == .proven else {
            return false
        }

        let resolvedSurfaceProof = provenSurfaceProof(surfaceProof, active: active)
        let resolvedRevisionId = max(active.revisionId, resolvedSurfaceProof.revisionId)
        active.revisionId = resolvedRevisionId
        active.surfaceProof = SuggestionSurfaceState(
            surfaceID: resolvedSurfaceProof.surfaceID,
            revisionId: resolvedRevisionId,
            surroundingContextObservationRevision:
                active.surroundingContextObservationRevision,
            draft: resolvedSurfaceProof.draft,
            placementReadiness: resolvedSurfaceProof.placementReadiness,
            canInject: resolvedSurfaceProof.canInject,
            proofKind: resolvedSurfaceProof.proofKind,
            projectionBaseDraft: resolvedSurfaceProof.projectionBaseDraft
        )
        active.placement =
            resolvedSurfaceProof.placement ?? placement
        active.displaySuspendedUntilSurfaceProof = false
        return true
    }

    mutating func applyAcceptanceSurfaceProofRecordingVerification(
        _ surfaceProof: SuggestionSurfaceState,
        active: inout ActiveSuggestion,
        allowsPreparedOlderRevision: Bool = false
    ) -> Bool {
        let pendingLengthBeforeProof =
            active.pendingAcceptedText.count
        guard applyAcceptanceSurfaceProof(
            surfaceProof,
            active: &active,
            allowsPreparedOlderRevision:
                allowsPreparedOlderRevision
        ) else {
            return false
        }
        #if DEBUG
        if surfaceProof.proofKind == .live {
            confirmPendingAcceptanceVerification(
                textLength: max(
                    0,
                    pendingLengthBeforeProof -
                        active.pendingAcceptedText.count
                ),
                surfaceID: active.surfaceID,
                opportunityID: active.opportunityID,
                proofSource: "liveAcceptanceSurfaceProof",
                proofRevisionId: surfaceProof.revisionId
            )
        }
        #endif
        return true
    }

    func acceptedSurfaceProof(
        _ surfaceProof: SuggestionSurfaceState?,
        for edit: AutocompleteTextEdit
    ) -> SuggestionSurfaceState? {
        guard let surfaceProof,
              surfaceProof.surfaceID == edit.surfaceID,
              surfaceProof.revisionId == edit.toRevisionId,
              AutocompleteUTF8Text.equals(
                  surfaceProof.draft,
                  edit.afterDraft
              ),
              surfaceProof.canInject,
              surfaceProof.placement != nil else {
            return nil
        }
        return surfaceProof
    }

    mutating func handleTextEditInteraction(
        _ edit: AutocompleteTextEdit,
        surfaceProof: SuggestionSurfaceState?
    ) -> InteractionUpdate {
        guard case .active(var active) = state,
              active.surfaceID == edit.surfaceID else {
            state = .idle
            return InteractionUpdate(wasHandled: false, update: .clearHard)
        }
        guard active.revisionId == edit.fromRevisionId,
              edit.toRevisionId > edit.fromRevisionId else {
            state = .idle
            return InteractionUpdate(wasHandled: false, update: .clearHard)
        }
        guard let surfaceProof = acceptedSurfaceProof(
            surfaceProof,
            for: edit
        ) else {
            state = .idle
            return InteractionUpdate(wasHandled: false, update: .clearHard)
        }
        active.surfaceProof = surfaceProof
        if let placement = surfaceProof.placement {
            active.placement = placement
        }
        let textEditUpdate = handleTextEdit(
            edit,
            active: &active,
            allowsReversibleGhostEdit: false
        )
        return InteractionUpdate(
            wasHandled: textEditUpdate.wasHandled,
            update: textEditUpdate.update
        )
    }

    mutating func handleSurfaceTextChangeInteraction(
        before: SuggestionSurfaceState,
        after: SuggestionSurfaceState,
        surfaceProof: SuggestionSurfaceState?
    ) -> InteractionUpdate {
        if let update = handleBoundaryWhitespaceCollapsedSurfaceTextChange(
            before: before,
            after: after
        ) {
            return update
        }
        guard let edit = textEdit(from: before, to: after) else {
            return InteractionUpdate(wasHandled: false, update: .unchanged)
        }
        return handleTextEditInteraction(edit, surfaceProof: surfaceProof)
    }

    mutating func handleBoundaryWhitespaceCollapsedSurfaceTextChange(
        before: SuggestionSurfaceState,
        after: SuggestionSurfaceState
    ) -> InteractionUpdate? {
        guard case .active(var active) = state,
              active.surfaceID == before.surfaceID,
              before.surfaceID == after.surfaceID,
              after.revisionId > before.revisionId,
              after.revisionId >= active.revisionId,
              AutocompleteUTF8Text.equals(
                  before.draft,
                  expectedDraft(for: active)
              ),
              let resolvedSurfaceProof = boundaryWhitespaceCollapsedSurfaceProof(
                  after,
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
              ) else {
            return nil
        }
        active.revisionId = resolvedSurfaceProof.revisionId
        if let placement = resolvedSurfaceProof.placement {
            active.placement = placement
        }
        active.surfaceProof = resolvedSurfaceProof
        active.displaySuspendedUntilSurfaceProof =
            resolvedSurfaceProof.placement == nil || !resolvedSurfaceProof.canInject
        return InteractionUpdate(
            wasHandled: true,
            update: finish(
                active,
                decisions: [
                    decision(
                        "surface.recheckedActive",
                        fields: [
                            "reason": "boundaryWhitespaceCollapsedSurfaceTextChange",
                        ]
                    ),
                ]
            )
        )
    }

    func textEdit(
        from before: SuggestionSurfaceState,
        to after: SuggestionSurfaceState
    ) -> AutocompleteTextEdit? {
        guard before.surfaceID == after.surfaceID,
              after.revisionId > before.revisionId,
              !AutocompleteUTF8Text.equals(
                  before.draft,
                  after.draft
              ) else {
            return nil
        }
        return AutocompleteTextEdit(
            surfaceID: before.surfaceID,
            fromRevisionId: before.revisionId,
            toRevisionId: after.revisionId,
            beforeDraft: before.draft,
            afterDraft: after.draft,
            kind: textEditKind(from: before.draft, to: after.draft)
        )
    }

    func textEditKind(
        from beforeDraft: String,
        to afterDraft: String
    ) -> AutocompleteTextEditKind {
        if let insertedText = AutocompleteUTF8Text.droppingPrefix(
            beforeDraft,
            from: afterDraft
        ) {
            return insertedText.isEmpty ? .unknown : .inserted(text: insertedText)
        }
        if let deletedText = AutocompleteUTF8Text.droppingPrefix(
            afterDraft,
            from: beforeDraft
        ) {
            return .deletedBackward(text: deletedText)
        }
        return .unknown
    }

    func currentStateMatches(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState
    ) -> Bool {
        guard writing.surfaceID == surface.surfaceID,
              writing.revisionId == surface.revisionId else {
            return false
        }

        switch state {
        case .idle:
            return false

        case .waitingInitial(let waiting):
            return waiting.surfaceID == surface.surfaceID &&
                waiting.revisionId == surface.revisionId &&
                AutocompleteUTF8Text.equals(
                    waiting.draft,
                    surface.draft
                ) &&
                AutocompleteUTF8Text.equals(
                    waiting.prompt,
                    writing.prompt
                ) &&
                AutocompleteUTF8Text.equals(
                    waiting.promptUserDraft,
                    writing.promptUserDraft
                ) &&
                waiting.requestPromptContextFrameID ==
                    writing.promptContextFrameID &&
                waiting.requestSurroundingContextObservationRevision ==
                    writing.surroundingContextObservationRevision &&
                surfaceObservationDoesNotContradict(
                    expected:
                        waiting
                            .requestSurroundingContextObservationRevision,
                    observed:
                        surface.surroundingContextObservationRevision
                ) &&
                waiting.generationPolicy == generationPolicy(for: writing)

        case .hiddenInitial(let hidden):
            return hidden.surfaceID == surface.surfaceID &&
                hidden.revisionId == surface.revisionId &&
                AutocompleteUTF8Text.equals(
                    hidden.draft,
                    surface.draft
                ) &&
                AutocompleteUTF8Text.equals(
                    hidden.prompt,
                    writing.prompt
                ) &&
                AutocompleteUTF8Text.equals(
                    hidden.promptUserDraft,
                    writing.promptUserDraft
                ) &&
                hidden.promptContextFrameID ==
                    writing.promptContextFrameID &&
                hidden.surroundingContextObservationRevision ==
                    writing.surroundingContextObservationRevision &&
                surfaceObservationDoesNotContradict(
                    expected:
                        hidden.surroundingContextObservationRevision,
                    observed:
                        surface.surroundingContextObservationRevision
                ) &&
                hidden.generationPolicy == generationPolicy(for: writing)

        case .active(let active):
            guard active.surfaceID == surface.surfaceID,
                  active.revisionId == surface.revisionId else {
                return false
            }
            let surfaceDraftMatches = AutocompleteUTF8Text.equals(
                expectedDraft(for: active),
                surface.draft
            ) ||
                activeAllowsBoundaryWhitespaceCollapsedProof(
                    surfaceDraft: surface.draft,
                    active: active
                )
            return surfaceDraftMatches &&
                surfaceObservationDoesNotContradict(
                    expected:
                        active.surroundingContextObservationRevision,
                    observed:
                        surface.surroundingContextObservationRevision
                ) &&
                writingMatchesActiveDraftOrBoundaryWhitespaceProjection(
                    writing,
                    surface: surface,
                    active: active
                )
        }
    }

    func acknowledgePendingAcceptedInsertionPrefix(
        _ text: String,
        edit: AutocompleteTextEdit,
        active: inout ActiveSuggestion
    ) -> (pendingAcceptedText: String, manualSuffix: String)? {
        guard !text.isEmpty,
              !active.pendingAcceptedText.isEmpty,
              AutocompleteUTF8Text.equals(
                  edit.beforeDraft,
                  active.lastProvenDraft
              ),
              AutocompleteUTF8Text.equals(
                  edit.afterDraft,
                  edit.beforeDraft + text
              ),
              let manualSuffix =
                AutocompleteUTF8Text.droppingPrefix(
                    active.pendingAcceptedText,
                    from: text
                ) else {
            return nil
        }

        let pendingAcceptedText = active.pendingAcceptedText
        guard discardRestorableConsumedSuffix(
            pendingAcceptedText,
            requiredKind: .tabAcceptance,
            active: &active
        ) else {
            return nil
        }
        // The newly proven Tab text separates every older reversible segment
        // from the draft end. Do not let a later Backspace cross that barrier.
        active.restorableConsumedSegments.removeAll()
        active.manuallyConsumedText = ""
        active.lastProvenDraft = edit.beforeDraft + pendingAcceptedText
        active.pendingAcceptedText = ""
        active.revisionId = edit.toRevisionId
        active.locallyAcceptableDisplayID = nil
        active.locallyAcceptableDisplayPlan = nil
        return (pendingAcceptedText, manualSuffix)
    }

    mutating func consumeManualInsertion(
        _ text: String,
        edit: AutocompleteTextEdit,
        active: inout ActiveSuggestion
    ) -> Bool {
        guard !text.isEmpty,
              AutocompleteUTF8Text.equals(
                  edit.beforeDraft,
                  expectedDraft(for: active)
              ),
              AutocompleteUTF8Text.equals(
                  edit.afterDraft,
                  edit.beforeDraft + text
              ),
              active.localVisibleSuggestionText?.hasPrefix(text) == true,
              canAdvance(active: active, acceptedText: text) else {
            return false
        }
        if !active.pendingAcceptedText.isEmpty {
            let provenPendingText = active.pendingAcceptedText
            guard discardRestorableConsumedSuffix(
                provenPendingText,
                requiredKind: .tabAcceptance,
                active: &active
            ) else {
                return false
            }
            active.lastProvenDraft = edit.beforeDraft
            active.pendingAcceptedText = ""
            active.manuallyConsumedText = ""
            active.restorableConsumedSegments.removeAll()
        }
        let nextPromptUserDraft = active.basePromptUserDraft + text

        guard consumeSuggestion(
            active: &active,
            text: text,
            partialFactsSource: .inheritedFromManualGhost,
            consumptionKind: .manualGhost
        ) else {
            return false
        }
        guard consumeLocalVisiblePrefix(text, active: &active) else {
            return false
        }

        active.basePromptUserDraft = nextPromptUserDraft
        active.basePrompt = active.basePromptPrefix + nextPromptUserDraft
        active.lastProvenDraft = edit.afterDraft
        active.pendingAcceptedText = ""
        active.manuallyConsumedText += text
        active.revisionId = edit.toRevisionId
        active.displayID = makeDisplayID()
        active.locallyAcceptableDisplayID = active.displayID
        active.locallyAcceptableDisplayPlan = nil
        return true
    }

    mutating func restoreDeletedBackwardText(
        _ text: String,
        edit: AutocompleteTextEdit,
        active: inout ActiveSuggestion
    ) -> RestorationOutcome? {
        guard !text.isEmpty,
              AutocompleteUTF8Text.equals(
                  edit.beforeDraft,
                  expectedDraft(for: active)
              ),
              let nextEditDraft =
                AutocompleteUTF8Text.droppingSuffix(
                    text,
                    from: edit.beforeDraft
                ),
              AutocompleteUTF8Text.equals(
                  edit.afterDraft,
                  nextEditDraft
              ),
              let nextPromptUserDraft =
                AutocompleteUTF8Text.droppingSuffix(
                    text,
                    from: active.basePromptUserDraft
                ) else {
            return nil
        }
        let requestIDBeforeRestoration =
            activeModelRequestID(from: active)
        let nextBasePrompt = active.basePromptPrefix + nextPromptUserDraft

        if let nextPendingAcceptedText =
            AutocompleteUTF8Text.droppingSuffix(
                text,
                from: active.pendingAcceptedText
            ) {
            guard restoreSuggestionPrefix(
                text,
                requiredKind: .tabAcceptance,
                active: &active
            ) else {
                return nil
            }
            guard restoreLocalVisiblePrefix(text, active: &active) else {
                return nil
            }
            active.basePromptUserDraft = nextPromptUserDraft
            active.basePrompt = nextBasePrompt
            active.pendingAcceptedText =
                nextPendingAcceptedText
            #if DEBUG
            reversePendingAcceptanceVerification(
                textLength: text.count,
                surfaceID: active.surfaceID,
                opportunityID: active.opportunityID,
                proofRevisionId: edit.toRevisionId
            )
            #endif
            active.revisionId = edit.toRevisionId
            active.displayID = makeDisplayID()
            active.locallyAcceptableDisplayID = active.displayID
            active.locallyAcceptableDisplayPlan = nil
            return restorationOutcome(
                source: .tabAcceptance,
                requestIDBeforeRestoration:
                    requestIDBeforeRestoration,
                active: active
            )
        }

        if let nextManuallyConsumedText =
            AutocompleteUTF8Text.droppingSuffix(
                text,
                from: active.manuallyConsumedText
            ) {
            guard restoreSuggestionPrefix(
                text,
                requiredKind: .manualGhost,
                active: &active
            ) else {
                return nil
            }
            guard restoreLocalVisiblePrefix(text, active: &active) else {
                return nil
            }
            active.basePromptUserDraft = nextPromptUserDraft
            active.basePrompt = nextBasePrompt
            active.lastProvenDraft = edit.afterDraft
            active.manuallyConsumedText =
                nextManuallyConsumedText
            active.revisionId = edit.toRevisionId
            active.displayID = makeDisplayID()
            active.locallyAcceptableDisplayID = active.displayID
            active.locallyAcceptableDisplayPlan = nil
            return restorationOutcome(
                source: .manualGhost,
                requestIDBeforeRestoration:
                    requestIDBeforeRestoration,
                active: active
            )
        }

        return nil
    }

    func restorationOutcome(
        source: RestorableConsumptionKind,
        requestIDBeforeRestoration: UInt64?,
        active: ActiveSuggestion
    ) -> RestorationOutcome {
        let requestIDAfterRestoration =
            activeModelRequestID(from: active)
        return RestorationOutcome(
            source: source,
            invalidatedModelRequestID:
                requestIDBeforeRestoration.flatMap { requestID in
                    requestIDAfterRestoration == requestID
                        ? nil
                        : requestID
                }
        )
    }

    mutating func finishManualEdit(
        _ active: ActiveSuggestion,
        decisionName: String,
        text: String,
        restorationSource: RestorableConsumptionKind? = nil,
        invalidatedModelRequestID: UInt64? = nil
    ) -> AutocompleteSessionUpdate {
        var active = active
        if active.exhaustedProgressivePrefixWithoutAnchor {
            return startFreshInitialAfterExhaustedProgressivePrefix(
                active: active,
                surface: active.surfaceProof,
                placement: active.placement,
                displaySuspendedUntilSurfaceProof:
                    active.displaySuspendedUntilSurfaceProof,
                source: "manualGhostConsumption",
                decisions: [
                    decision(
                        decisionName,
                        fields: [
                            "text": text,
                            "textLength": String(text.count),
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
                ]
            )
        }
        let postEditFittedOutcome = displayableSuggestion(from: active)
        let topUpResult = ensureTopUpIfPolicyRequests(
            for: &active,
            fittedOutcome: postEditFittedOutcome
        )
        let topUpRequest = topUpResult.request
        let modelSchedulingPolicy:
            AutocompleteModelSchedulingPolicy
        if invalidatedModelRequestID != nil {
            modelSchedulingPolicy =
                topUpRequest == nil
                    ? .cancelActiveRequest
                    : .replaceActiveRequest
        } else {
            modelSchedulingPolicy = .preserveActiveRequest
        }
        #if DEBUG
        var decisionFields = [
            "text": text,
            "textLength": String(text.count),
            "topUpRequested": bool(topUpRequest != nil),
            "topUpReason": topUpResult.evaluation.decisionReason.rawValue,
            "topUpPrompt": topUpRequest?.prompt ?? "nil",
            "modelRequestPurpose": "continuationTopUp",
            "fittedRemainingInlineTextLength": topUpResult.evaluation
                .remainingInlineTextLength
                .map(String.init) ?? "nil",
            "remainingChunk0Length": String(active.chunk0.count),
            "hasChunk1": bool(active.chunk1 != nil),
            "invalidatedModelRequestID":
                invalidatedModelRequestID.map(String.init) ?? "nil",
        ]
        if let restorationSource {
            switch restorationSource {
            case .manualGhost:
                decisionFields["restorationSource"] = "manualGhostConsumption"
            case .tabAcceptance:
                decisionFields["restorationSource"] = "pendingTabAcceptance"
            }
        }
        #else
        let decisionFields: [String: String] = [:]
        #endif
        let update = finish(
            active,
            modelRequest: topUpRequest,
            modelSchedulingPolicy: modelSchedulingPolicy,
            fittedOutcome: postEditFittedOutcome,
            decisions: [
                decision(
                    decisionName,
                    fields: decisionFields.merging(
                        authorizationDiagnosticFields(active: active)
                    ) { current, _ in current }.merging(
                        topUpPolicyDiagnosticFields(
                            evaluation: topUpResult.evaluation,
                            request: topUpRequest,
                            opportunityID: active.opportunityID
                        )
                    ) { current, _ in current }
                ),
            ]
        )
        return update
    }

    func expectedDraft(for active: ActiveSuggestion) -> String {
        active.lastProvenDraft + active.pendingAcceptedText
    }

    func activeModelRequestID(
        from active: ActiveSuggestion
    ) -> UInt64? {
        active.inFlightInitial?.request.id ??
            active.inFlightTopUp?.request.id
    }

    func restoreSuggestionPrefix(
        _ text: String,
        requiredKind: RestorableConsumptionKind,
        active: inout ActiveSuggestion
    ) -> Bool {
        guard !text.isEmpty else { return true }
        guard let remainingLogicalConsumedPrefix =
                AutocompleteUTF8Text.droppingSuffix(
                    text,
                    from:
                        active
                            .logicalCandidateConsumedPrefix
                ) else {
            return false
        }
        guard let segments = takeRestorableConsumedSuffix(
            text,
            requiredKind: requiredKind,
            active: &active
        ) else {
            return false
        }
        for segment in segments {
            restore(segment, active: &active)
        }
        active.logicalCandidateConsumedPrefix =
            remainingLogicalConsumedPrefix
        return true
    }

    func takeRestorableConsumedSuffix(
        _ text: String,
        requiredKind: RestorableConsumptionKind,
        active: inout ActiveSuggestion
    ) -> [RestorableConsumedSuggestionSegment]? {
        var remaining = text
        var consumedSegments = active.restorableConsumedSegments
        var restored: [RestorableConsumedSuggestionSegment] = []
        while !remaining.isEmpty {
            guard var last = consumedSegments.popLast() else {
                return nil
            }
            guard last.consumptionKind == requiredKind else {
                return nil
            }

            if remaining.utf8.count <= last.text.utf8.count {
                let sourceText = last.text
                let sourceFacts = last.facts
                guard let retainedPrefix =
                        AutocompleteUTF8Text.droppingSuffix(
                            remaining,
                            from: sourceText
                        ) else {
                    return nil
                }
                let suffix = remaining
                let suffixFacts = AutocompleteTokenEvidenceProjection.keepingSuffix(
                    suffix,
                    from: sourceText,
                    facts: sourceFacts
                )
                last.text = retainedPrefix
                restored.append(RestorableConsumedSuggestionSegment(
                    text: suffix,
                    facts: suffixFacts,
                    factsSource: suffixFacts == nil ? .unavailable : last.factsSource,
                    consumptionKind: last.consumptionKind,
                    chunkTransition: last.chunkTransition
                ))
                if !last.text.isEmpty {
                    let prefixFacts = AutocompleteTokenEvidenceProjection.keepingPrefix(
                        last.text,
                        from: sourceText,
                        facts: sourceFacts
                    )
                    consumedSegments.append(RestorableConsumedSuggestionSegment(
                        text: last.text,
                        facts: prefixFacts,
                        factsSource: prefixFacts == nil ? .unavailable : last.factsSource,
                        consumptionKind: last.consumptionKind,
                        chunkTransition: .prependToCurrentChunk
                    ))
                }
                remaining.removeAll()
            } else {
                guard let nextRemaining =
                        AutocompleteUTF8Text.droppingSuffix(
                            last.text,
                            from: remaining
                        ) else {
                    return nil
                }
                remaining = nextRemaining
                restored.append(last)
            }
        }
        active.restorableConsumedSegments = consumedSegments
        return restored
    }

    func restore(
        _ segment: RestorableConsumedSuggestionSegment,
        active: inout ActiveSuggestion
    ) {
        switch segment.chunkTransition {
        case .restorePromotedChunk1(
            let promotedChunk1,
            let originalChunk0ModelState
        ) where AutocompleteUTF8Text.hasPrefix(
            promotedChunk1.text,
            in: active.chunk0
        ):
            reduceCurrentChunksToRestorationSuccessor(
                active: &active
            )
            restoreConsumedSegmentAsChunk0(
                segment,
                originalChunk0ModelState:
                    originalChunk0ModelState,
                active: &active
            )
            return

        case .restoreBeforeCompletedSuccessor(
            let originalChunk0ModelState
        ):
            reduceCurrentChunksToRestorationSuccessor(
                active: &active
            )
            restoreConsumedSegmentAsChunk0(
                segment,
                originalChunk0ModelState:
                    originalChunk0ModelState,
                active: &active
            )
            return

        case .prependToCurrentChunk,
             .restorePromotedChunk1:
            let appendedToExistingChunk = !active.chunk0.isEmpty
            active.chunk0 = segment.text + active.chunk0
            active.chunk0Facts = appendedToExistingChunk
                ? AutocompleteTokenEvidenceProjection
                    .invalidatingMergedScope(
                        segment.facts,
                        active.chunk0Facts
                    )
                : segment.facts
            active.chunk0FactsSource =
                active.chunk0Facts == nil
                    ? .unavailable
                    : segment.factsSource
        }
    }

    /// Restoring an older consumed chunk must still obey the two-chunk
    /// continuation contract. If both current chunks contain successor text,
    /// they become one ordered chunk1 aggregate instead of crashing, dropping
    /// text, or inventing a third buffer. Any request that owned only the
    /// farther chunk is deliberately orphaned because its prompt cannot own the
    /// aggregate's earlier bytes.
    func reduceCurrentChunksToRestorationSuccessor(
        active: inout ActiveSuggestion
    ) {
        let currentChunk0 = active.chunk0
        let currentChunk0Facts = active.chunk0Facts
        let currentChunk0FactsSource = active.chunk0FactsSource
        let currentChunk0ModelState = active.chunk0ModelState
        let currentChunk1 = active.chunk1
        let currentChunk1Facts = active.chunk1Facts
        let currentChunk1FactsSource = active.chunk1FactsSource
        let currentChunk1ModelState = active.chunk1ModelState
        let hasLogicalChunk1 =
            currentChunk1 != nil ||
            currentChunk1ModelState != .absent

        if currentChunk0.isEmpty, hasLogicalChunk1 {
            // The restored chunk occupies chunk0; an existing chunk1 request or
            // prefix already has the correct relative slot.
            active.chunk1 = currentChunk1
            active.chunk1Facts = currentChunk1Facts
            active.chunk1FactsSource = currentChunk1FactsSource
            active.chunk1ModelState = currentChunk1ModelState
        } else if hasLogicalChunk1 {
            let fartherText = currentChunk1 ?? ""
            active.chunk1 = currentChunk0 + fartherText
            if fartherText.isEmpty {
                // A farther request with no admitted bytes cannot remain
                // attached after the preceding chunk is moved into its slot.
                active.chunk1Facts = currentChunk0Facts
                active.chunk1FactsSource =
                    currentChunk0Facts == nil
                        ? .unavailable
                        : currentChunk0FactsSource
                active.chunk1ModelState =
                    successorModelState(
                        for: currentChunk0ModelState,
                        hasText: !currentChunk0.isEmpty
                    )
            } else {
                // Runtime termination belongs to the rightmost generated
                // chunk. Preserve those immutable facts while explicitly
                // invalidating their exact token-to-text scope after merging.
                active.chunk1Facts = currentChunk1Facts?
                    .invalidatingScope(
                        because: .unavailableAfterChunkMerge
                    )
                active.chunk1FactsSource =
                    active.chunk1Facts == nil
                        ? .unavailable
                        : .restorationAggregate
                active.chunk1ModelState =
                    successorAggregateIsCompleted(
                        chunk0State: currentChunk0ModelState,
                        chunk1State: currentChunk1ModelState
                    )
                        ? .completed
                        : .provenPrefixWithoutCompletedAnchor
            }
        } else if currentChunk0.isEmpty {
            active.chunk1 = nil
            active.chunk1Facts = nil
            active.chunk1FactsSource = nil
            active.chunk1ModelState = .absent
        } else {
            active.chunk1 = currentChunk0
            active.chunk1Facts = currentChunk0Facts
            active.chunk1FactsSource =
                currentChunk0Facts == nil
                    ? .unavailable
                    : currentChunk0FactsSource
            active.chunk1ModelState =
                successorModelState(
                    for: currentChunk0ModelState,
                    hasText: true
                )
        }

        active.chunk0TerminalBoundaryProvenByTopUp = false
        active.preserveTabCaptureUntilTopUpDisplay = false
    }

    func successorModelState(
        for chunk0State: Chunk0ModelState,
        hasText: Bool
    ) -> Chunk1ModelState {
        switch chunk0State {
        case .inFlightTopUp(let topUp):
            return .inFlightTopUp(topUp)
        case .completed:
            return hasText ? .completed : .absent
        case .provenPrefixWithoutCompletedAnchor,
             .inFlightInitial:
            return hasText
                ? .provenPrefixWithoutCompletedAnchor
                : .absent
        }
    }

    func successorAggregateIsCompleted(
        chunk0State: Chunk0ModelState,
        chunk1State: Chunk1ModelState
    ) -> Bool {
        guard chunk0State == .completed else {
            return false
        }
        switch chunk1State {
        case .completed:
            return true
        case .absent:
            return false
        case .inFlightTopUp,
             .provenPrefixWithoutCompletedAnchor:
            return false
        }
    }

    func restoreConsumedSegmentAsChunk0(
        _ segment: RestorableConsumedSuggestionSegment,
        originalChunk0ModelState: Chunk0ModelState,
        active: inout ActiveSuggestion
    ) {
        active.chunk0 = segment.text
        active.chunk0Facts = segment.facts
        active.chunk0FactsSource =
            segment.facts == nil
                ? .unavailable
                : segment.factsSource
        active.chunk0ModelState = originalChunk0ModelState
    }

    func discardRestorableConsumedSuffix(
        _ text: String,
        requiredKind: RestorableConsumptionKind,
        active: inout ActiveSuggestion
    ) -> Bool {
        guard !text.isEmpty else { return true }
        var remaining = text
        var consumedSegments = active.restorableConsumedSegments
        while !remaining.isEmpty {
            guard !consumedSegments.isEmpty else {
                return false
            }
            guard var last = consumedSegments.popLast() else {
                return false
            }
            guard last.consumptionKind == requiredKind else {
                return false
            }
            if remaining.utf8.count < last.text.utf8.count {
                let sourceText = last.text
                guard let retainedPrefix =
                        AutocompleteUTF8Text.droppingSuffix(
                            remaining,
                            from: sourceText
                        ) else {
                    return false
                }
                last.text = retainedPrefix
                let prefixFacts = AutocompleteTokenEvidenceProjection.keepingPrefix(
                    last.text,
                    from: sourceText,
                    facts: last.facts
                )
                consumedSegments.append(RestorableConsumedSuggestionSegment(
                    text: last.text,
                    facts: prefixFacts,
                    factsSource: prefixFacts == nil ? .unavailable : last.factsSource,
                    consumptionKind: last.consumptionKind,
                    chunkTransition: last.chunkTransition
                ))
                remaining.removeAll()
            } else {
                guard let nextRemaining =
                        AutocompleteUTF8Text.droppingSuffix(
                            last.text,
                            from: remaining
                        ) else {
                    return false
                }
                remaining = nextRemaining
            }
        }
        active.restorableConsumedSegments = consumedSegments
        return true
    }

    /// Once the host proves the front of pending Tab-injected text, that text
    /// becomes ordinary draft and must never remain backspace-restorable. This
    /// removes only the unproven suffix that remains after the barrier and
    /// invalidates all older manual-ghost restoration history.
    func discardProvenPendingAcceptancePrefix(
        _ text: String,
        active: inout ActiveSuggestion
    ) -> Bool {
        guard !text.isEmpty else { return true }
        var segments = active.restorableConsumedSegments
        var trailingStart = segments.endIndex
        while trailingStart > segments.startIndex,
              segments[segments.index(before: trailingStart)].consumptionKind == .tabAcceptance {
            trailingStart = segments.index(before: trailingStart)
        }

        let trailingTabSegments = Array(segments[trailingStart...])
        guard AutocompleteUTF8Text.hasPrefix(
            text,
            in: trailingTabSegments.map(\.text).joined()
        ) else {
            return false
        }

        var remaining = text
        var remainingSegments: [RestorableConsumedSuggestionSegment] = []
        for segment in trailingTabSegments {
            guard !remaining.isEmpty else {
                remainingSegments.append(segment)
                continue
            }
            if remaining.utf8.count >= segment.text.utf8.count {
                guard let nextRemaining =
                        AutocompleteUTF8Text.droppingPrefix(
                            segment.text,
                            from: remaining
                        ) else {
                    return false
                }
                remaining = nextRemaining
                continue
            }

            guard let unprovenSuffix =
                    AutocompleteUTF8Text.droppingPrefix(
                        remaining,
                        from: segment.text
                    ) else {
                return false
            }
            let suffixFacts = AutocompleteTokenEvidenceProjection.keepingSuffix(
                unprovenSuffix,
                from: segment.text,
                facts: segment.facts
            )
            remainingSegments.append(RestorableConsumedSuggestionSegment(
                text: unprovenSuffix,
                facts: suffixFacts,
                factsSource: suffixFacts == nil ? .unavailable : segment.factsSource,
                consumptionKind: .tabAcceptance,
                chunkTransition: segment.chunkTransition
            ))
            remaining.removeAll()
        }
        guard remaining.isEmpty else { return false }
        // Proven Tab text is an impenetrable restoration barrier: any older
        // manual consumption is no longer contiguous with the draft end.
        active.manuallyConsumedText = ""
        segments = remainingSegments
        active.restorableConsumedSegments = segments
        return true
    }

    func consumeLocalVisiblePrefix(_ text: String, active: inout ActiveSuggestion) -> Bool {
        guard !text.isEmpty else { return true }
        guard var localVisibleSuggestionText = active.localVisibleSuggestionText,
              localVisibleSuggestionText.hasPrefix(text) else {
            return false
        }
        if active.authorizationLedger.isEmpty {
            // Matching live input is itself continuity proof for a locally
            // prepared display that has not received render confirmation yet.
            // Preserve the plan's exact unit partition; flat text is not
            // allowed to invent new injection boundaries.
            let exactAcceptanceUnits = [
                active.locallyAcceptableDisplayPlan,
                active.latestDisplayPlan,
                active.renderedDisplayPlan,
            ].compactMap { plan -> [String]? in
                guard let plan,
                      AutocompleteUTF8Text.equals(
                          plan.suggestionText,
                          localVisibleSuggestionText
                      ) else {
                    return nil
                }
                return plan.acceptanceUnits
            }.first
            guard let exactAcceptanceUnits else { return false }
            active.authorizeMatchingVisibleUnits(exactAcceptanceUnits)
        }
        guard active.consumeAuthorizedPrefix(text) else { return false }
        localVisibleSuggestionText.removeFirst(text.count)
        active.localVisibleSuggestionText = localVisibleSuggestionText
        return true
    }

    func restoreLocalVisiblePrefix(_ text: String, active: inout ActiveSuggestion) -> Bool {
        guard active.restoreAuthorizedSuffix(text) else { return false }
        active.localVisibleSuggestionText = text + (active.localVisibleSuggestionText ?? "")
        return true
    }

    func acceptableDisplayPlan(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        active: inout ActiveSuggestion
    ) -> DisplayPlan? {
        if let renderedDisplayPlan = renderedDisplayPlan(
            displayID: displayID,
            surfaceID: surfaceID,
            revisionId: revisionId,
            active: &active
        ) {
            return renderedDisplayPlan
        }

        guard active.locallyAcceptableDisplayID == displayID,
              let latestDisplayPlan = active.latestDisplayPlan,
              latestDisplayPlan.matches(displayID: displayID, surfaceID: surfaceID, revisionId: revisionId),
              active.localVisibleSuggestionText.map({
                  AutocompleteUTF8Text.hasPrefix(
                      latestDisplayPlan.suggestionText,
                      in: $0
                  )
              }) == true else {
            if let locallyAcceptableDisplayPlan = active.locallyAcceptableDisplayPlan,
               locallyAcceptableDisplayPlan.matches(displayID: displayID, surfaceID: surfaceID, revisionId: revisionId),
               active.localVisibleSuggestionText.map({
                   AutocompleteUTF8Text.hasPrefix(
                       locallyAcceptableDisplayPlan.suggestionText,
                       in: $0
                   )
               }) == true {
                return locallyAcceptableDisplayPlan
            }
            if let retiredDisplayPlan = active.retiredDisplayPlans.first(where: {
                $0.matches(displayID: displayID, surfaceID: surfaceID, revisionId: revisionId)
            }),
                AutocompleteUTF8Text.equals(
                    retiredDisplayPlan.basePrompt,
                    active.basePrompt
                ),
                active.localVisibleSuggestionText.map({
                    AutocompleteUTF8Text.hasPrefix(
                        retiredDisplayPlan.suggestionText,
                        in: $0
                    )
                }) == true {
                return retiredDisplayPlan
            }
            return nil
        }
        return latestDisplayPlan
    }

    func renderedDisplayPlan(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        active: inout ActiveSuggestion
    ) -> DisplayPlan? {
        guard let renderedDisplayPlan = active.renderedDisplayPlan,
              renderedDisplayPlan.matches(displayID: displayID, surfaceID: surfaceID, revisionId: revisionId) else {
            return nil
        }
        return renderedDisplayPlan
    }

    func retiredAcceptedDelta(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        acceptedUnitCount: Int,
        acceptedText: String,
        active: inout ActiveSuggestion
    ) -> AcceptanceDelta? {
        guard var displayPlan = active.retiredDisplayPlans.first(where: {
            $0.matches(displayID: displayID, surfaceID: surfaceID, revisionId: revisionId)
        }),
            let expectedAcceptedText = displayPlan.acceptedText(through: acceptedUnitCount),
            AutocompleteUTF8Text.equals(
                expectedAcceptedText,
                acceptedText
            ) else {
            return nil
        }

        if acceptedUnitCount <= displayPlan.acceptedUnitCount {
            guard AutocompleteUTF8Text.hasPrefix(
                displayPlan.basePrompt + acceptedText,
                in: active.basePrompt
            ) else {
                return nil
            }
            displayPlan.acceptedUnitCount = max(displayPlan.acceptedUnitCount, acceptedUnitCount)
            retire(displayPlan: displayPlan, active: &active)
            return AcceptanceDelta(text: "")
        }

        guard acceptedUnitCount == displayPlan.acceptedUnitCount + 1,
              let previouslyAcceptedText = displayPlan.acceptedText(through: displayPlan.acceptedUnitCount) else {
            return nil
        }

        if AutocompleteUTF8Text.hasPrefix(
            displayPlan.basePrompt + acceptedText,
            in: active.basePrompt
        ) {
            displayPlan.acceptedUnitCount = acceptedUnitCount
            retire(displayPlan: displayPlan, active: &active)
            return AcceptanceDelta(text: "")
        }

        guard AutocompleteUTF8Text.equals(
            active.basePrompt,
            displayPlan.basePrompt +
                previouslyAcceptedText
        ),
              let delta = AutocompleteUTF8Text.droppingPrefix(
                  previouslyAcceptedText,
                  from: acceptedText
              ) else {
            return nil
        }

        guard !delta.isEmpty,
              canAdvance(active: active, acceptedText: delta) else {
            return nil
        }
        displayPlan.acceptedUnitCount = acceptedUnitCount
        retire(displayPlan: displayPlan, active: &active)
        return AcceptanceDelta(text: delta)
    }

    public mutating func handleAcceptanceInjectionFailed(
        surfaceProof: SuggestionSurfaceState? = nil,
        reason: String,
        afterVisualCommit: Bool
    ) -> AutocompleteSessionUpdate {
        let clearSurfaceID = surfaceProof?.surfaceID ?? currentSurfaceID
        let cachePolicy = cancellationCachePolicyForClear(surfaceID: clearSurfaceID)
        surfaceRefreshCoordinator.clear()
        state = .idle
        return AutocompleteSessionUpdate(
            display: .clear,
            modelSchedulingPolicy: .cancelActiveRequest,
            cancellationCachePolicy: cachePolicy,
            clearSurfaceID: clearSurfaceID,
            requiredReadScope: .fullContext,
            tabCapture: .unavailable,
            decisions: [
                decision(
                    "acceptance.injectionFailed",
                    fields: [
                        "reason": reason,
                        "afterVisualCommit": bool(afterVisualCommit),
                        "clearSurfaceID": clearSurfaceID ?? "nil",
                        "cachePolicy": cachePolicy.rawValue,
                    ]
                ),
            ]
        )
    }

    public mutating func handleAcceptanceInjectionNotAttempted(
        surfaceProof: SuggestionSurfaceState? = nil,
        reason: String
    ) -> AutocompleteSessionUpdate {
        guard case .active(var active) = state,
              active.inFlightAcceptance != nil else {
            return .unchanged
        }
        if let surfaceProof,
           surfaceProof.surfaceID == active.surfaceID,
           surfaceProof.revisionId >= active.revisionId,
           surfaceProof.canInject,
           let placement = surfaceProof.placement {
            active.revisionId = surfaceProof.revisionId
            active.surfaceProof = surfaceProof
            active.placement = placement
        }
        active.inFlightAcceptance = nil
        return finish(
            active,
            decisions: [
                decision(
                    "acceptance.injectionNotAttempted",
                    fields: [
                        "reason": reason,
                        "surfaceID": active.surfaceID,
                        "revisionId": String(active.revisionId),
                        "deferredDisplayReconciled": "true",
                    ]
                ),
            ]
        )
    }

    public mutating func handleAcceptancePreparationFailed(
        surfaceProof: SuggestionSurfaceState? = nil,
        reason: String = "acceptancePreparationFailed"
    ) -> AutocompleteSessionUpdate {
        let clearSurfaceID = surfaceProof?.surfaceID ?? currentSurfaceID
        let cachePolicy = cancellationCachePolicyForClear(surfaceID: clearSurfaceID)
        surfaceRefreshCoordinator.clear()
        state = .idle
        return AutocompleteSessionUpdate(
            display: .clear,
            modelSchedulingPolicy: .cancelActiveRequest,
            cancellationCachePolicy: cachePolicy,
            clearSurfaceID: clearSurfaceID,
            requiredReadScope: .fullContext,
            tabCapture: .unavailable,
            decisions: [
                decision(
                    "acceptance.preparationFailed",
                    fields: [
                        "reason": reason,
                        "clearSurfaceID": clearSurfaceID ?? "nil",
                        "cachePolicy": cachePolicy.rawValue,
                    ]
                ),
            ]
        )
    }

}
