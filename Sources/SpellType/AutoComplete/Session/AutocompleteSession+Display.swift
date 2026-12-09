import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    /// Re-derives physical display intent after an input barrier has ended.
    /// Active state uses its current chunks, surface proof, and fitting policy;
    /// a non-active state can authorize only an empty physical display.
    public mutating func retryDeferredDisplayCommit() -> AutocompleteSessionUpdate {
        switch state {
        case .active(let active):
            guard active.inFlightAcceptance == nil else {
                return .unchanged
            }
            if active.latestDisplayPlan == active.renderedDisplayPlan {
                // Semantic state can already agree on "no display" while an
                // exact physical offer remains committed behind an input
                // barrier. The physical ledger is the typed remainder; retry
                // must clear it instead of treating two nil semantic plans as
                // proof that no work remains.
                guard active.latestDisplayPlan == nil,
                      let committedDisplayPlan =
                        physicalDisplayLedgerSnapshot.committedDisplayPlan else {
                    return .unchanged
                }
                return deferredPhysicalClearUpdate(
                    committedDisplayPlan: committedDisplayPlan
                )
            }
            return finish(
                active,
                requiredReadScopeOverride: .surfaceOnly,
                decisions: [
                    decision(
                        "display.deferredCommitRetried",
                        fields: [
                            "reason": "physicalInputBarrierResolved",
                            "desiredPhysicalState": "activeDisplay",
                        ]
                    ),
                ]
            )

        case .idle, .waitingInitial, .hiddenInitial:
            // These semantic states own no visible offer. A clear can have
            // been deferred after the state already retired its active
            // candidate, so the committed physical ledger is the remaining
            // proof that an obsolete ghost still needs removal.
            guard let committedDisplayPlan =
                    physicalDisplayLedgerSnapshot.committedDisplayPlan else {
                return .unchanged
            }
            return deferredPhysicalClearUpdate(
                committedDisplayPlan: committedDisplayPlan
            )
        }
    }

    private func deferredPhysicalClearUpdate(
        committedDisplayPlan: SuggestionDisplayPlan
    ) -> AutocompleteSessionUpdate {
        AutocompleteSessionUpdate(
            display: .clear,
            cancellationCachePolicy: .preserveCache,
            clearSurfaceID: committedDisplayPlan.surfaceID,
            requiredReadScope: .surfaceOnly,
            tabCapture: .unavailable,
            decisions: [
                decision(
                    "display.deferredCommitRetried",
                    fields: [
                        "reason": "physicalInputBarrierResolved",
                        "desiredPhysicalState": "empty",
                    ]
                ),
            ]
        )
    }

    func displayCandidateOutcome(
        from active: ActiveSuggestion,
        fittedOutcome precomputedFittedOutcome: AutocompleteSuggestionFitOutcome? = nil
    ) -> DisplayCandidateOutcome {
        let fittedOutcome = precomputedFittedOutcome ?? displayableSuggestion(from: active)
        let fittedSuggestion: AutocompleteFittedSuggestion
        switch fittedOutcome {
        case .fitted(let value):
            fittedSuggestion = value

        case .unavailable(let unavailable):
            return .unavailable(
                reason: .noFittedSuggestion,
                decisions: [
                    decision(
                        "display.inlineUnavailable",
                        fields: ["reason": "noFittedSuggestion"].merging(
                            displayAvailabilityFields(
                                active: active,
                                action: "clear",
                                reason: "noFittedSuggestion"
                            )
                        ) { current, _ in current }.merging(
                            fitUnavailableFields(unavailable)
                        ) { current, _ in current }
                    ),
                ]
            )
        }
        let acceptedUnitCount = [active.latestDisplayPlan, active.renderedDisplayPlan]
            .compactMap { displayPlan -> Int? in
                guard let displayPlan,
                      displayPlan.matches(
                          displayID: active.displayID,
                          surfaceID: active.surfaceID,
                          revisionId: active.revisionId
                      ),
                      AutocompleteUTF8Text.equals(
                          displayPlan.suggestionText,
                          fittedSuggestion.suggestionText
                      ),
                      AutocompleteUTF8Text.equals(
                          displayPlan.acceptanceUnits,
                          fittedSuggestion.acceptanceUnits
                      ) else {
                    return nil
                }
                return displayPlan.acceptedUnitCount
            }
            .max() ?? 0
        guard acceptedUnitCount < fittedSuggestion.acceptanceUnits.count,
              let nextAcceptanceToken = SuggestionAcceptanceToken(
                  displayID: active.displayID,
                  surfaceID: active.surfaceID,
                  revisionId: active.revisionId,
                  nextAcceptedUnitCount: acceptedUnitCount + 1,
                  textToInject: fittedSuggestion.acceptanceUnits[acceptedUnitCount]
              ),
              let nextAcceptanceCapture = acceptanceCaptureContract(
                  token: nextAcceptanceToken,
                  active: active
              ),
              let contract = SuggestionDisplayPlan(
            displayID: active.displayID,
            surfaceID: active.surfaceID,
            revisionId: active.revisionId,
            expectedDraft: expectedDraft(for: active),
            suggestionText: fittedSuggestion.suggestionText,
            acceptanceUnits: fittedSuggestion.acceptanceUnits,
            requiredInlineWidth: CGFloat(
                fittedSuggestion.requiredInlineWidth
            ),
            nextAcceptanceCapture: nextAcceptanceCapture
        ) else {
            return .unavailable(
                reason: .invalidDisplayPlan,
                decisions: []
            )
        }
        return .candidate(DisplayCandidate(
            contract: contract,
            acceptedUnitCount: acceptedUnitCount,
            fittedSuggestion: fittedSuggestion,
            fields: displayAvailabilityFields(
                active: active,
                action: "show",
                reason: "firstAcceptanceUnitFits"
            )
        ))
    }

    mutating func finish(
        _ active: ActiveSuggestion,
        modelRequest: AutocompleteModelRequest? = nil,
        modelSchedulingPolicy: AutocompleteModelSchedulingPolicy = .preserveActiveRequest,
        cancellationCachePolicy: AutocompleteCancellationCachePolicy = .preserveCache,
        clearSurfaceID: String? = nil,
        fittedOutcome precomputedFittedOutcome: AutocompleteSuggestionFitOutcome? = nil,
        preserveTabCaptureDuringTopUpGap: Bool = false,
        requiredReadScopeOverride: AutocompleteReadScope? = nil,
        tabCaptureOverride: AutocompleteTabCaptureUpdate? = nil,
        exactPhysicalAcceptanceSettlement:
            AutocompleteExactPhysicalAcceptanceSettlement = .unchanged,
        decisions: [AutocompleteSessionDecision] = []
    ) -> AutocompleteSessionUpdate {
        var active = active
        let priorAuthorizedSuggestionText = active.authorizedVisibleSuggestionText
        let displayResolution = display(
            for: &active,
            fittedOutcome: precomputedFittedOutcome
        )
        let display = displayResolution.display
        let displayDecisions = displayResolution.decisions
        let noFittedSuggestion = displayResolution.outcome ==
            .candidateUnavailable(.noFittedSuggestion)
        let surfaceProofNotRenderable = displayResolution.outcome ==
            .surfaceProofNotRenderable
        let shouldPreserveTabCaptureForTopUpGap = preserveTabCaptureDuringTopUpGap ||
            active.preserveTabCaptureUntilTopUpDisplay
        let shouldPreserveClearForInFlightTopUp = shouldPreserveTabCaptureForTopUpGap &&
            active.inFlightTopUp != nil &&
            (noFittedSuggestion || surfaceProofNotRenderable)
        let shouldPreserveClearAfterCompletedTopUp = preserveTabCaptureDuringTopUpGap &&
            active.inFlightTopUp == nil &&
            surfaceProofNotRenderable
        let shouldPreserveClearForPendingTopUp = shouldPreserveClearForInFlightTopUp ||
            shouldPreserveClearAfterCompletedTopUp
        let shouldPreserveShowUntilRender: Bool
        if case .show = display, shouldPreserveTabCaptureForTopUpGap {
            shouldPreserveShowUntilRender = true
        } else {
            shouldPreserveShowUntilRender = false
        }
        if shouldPreserveClearForInFlightTopUp {
            active.preserveTabCaptureUntilTopUpDisplay = true
        } else if shouldPreserveShowUntilRender {
            active.preserveTabCaptureUntilTopUpDisplay = false
        } else if shouldPreserveClearAfterCompletedTopUp {
            active.preserveTabCaptureUntilTopUpDisplay = false
        }
        let requiredReadScope = requiredReadScopeOverride ?? requiredReadScope(
            display: display,
            active: active,
            displayOutcome: displayResolution.outcome
        )
        let tabCapture: AutocompleteTabCaptureUpdate?
        switch display {
        case .unchanged where active.renderedDisplayPlan != nil:
            if active.inFlightAcceptance == nil,
               let acceptanceCapture = acceptanceCaptureContract(for: active) {
                tabCapture = .available(acceptanceCapture)
            } else {
                tabCapture = .swallowUntilNextState
            }
        case .show where active.renderedDisplayPlan != nil:
            tabCapture = .swallowUntilNextState
        case .show where shouldPreserveShowUntilRender:
            tabCapture = .swallowUntilNextState
        case .clear where shouldPreserveClearForPendingTopUp:
            tabCapture = .swallowUntilNextState
        default:
            tabCapture = nil
        }
        state = .active(active)
        var finalDecisions = decisions + displayDecisions
        if let extensionDecision = visiblePrefixExtensionDecision(
            priorVisibleSuggestionText: priorAuthorizedSuggestionText,
            display: display
        ) {
            finalDecisions.append(extensionDecision)
        }
        #if DEBUG
        if shouldPreserveShowUntilRender {
            finalDecisions.append(decision(
                "display.revealProvenance",
                fields: [
                    "revealCause": "tabContinuation",
                    "reason": "postAcceptanceTopUp",
                ]
            ))
        }
        #endif
        return AutocompleteSessionUpdate(
            display: display,
            modelRequest: modelRequest,
            modelSchedulingPolicy: modelSchedulingPolicy,
            cancellationCachePolicy: cancellationCachePolicy,
            surfaceProof: active.surfaceProof,
            clearSurfaceID: clearSurfaceID,
            requiredReadScope: requiredReadScope,
            tabCapture: tabCaptureOverride ?? tabCapture,
            exactPhysicalAcceptanceSettlement:
                exactPhysicalAcceptanceSettlement,
            decisions: finalDecisions
        )
    }

    func visiblePrefixExtensionDecision(
        priorVisibleSuggestionText: String?,
        display: AutocompleteDisplayUpdate
    ) -> AutocompleteSessionDecision? {
        guard let priorVisibleSuggestionText,
              !priorVisibleSuggestionText.isEmpty,
              case .show(let displayPlan) = display,
              AutocompleteUTF8Text.hasPrefix(
                  priorVisibleSuggestionText,
                  in: displayPlan.suggestionText
              ),
              !AutocompleteUTF8Text.equals(
                  displayPlan.suggestionText,
                  priorVisibleSuggestionText
              ) else {
            return nil
        }
        let priorAcceptanceUnitCount = AutocompleteTextUnit.acceptanceUnits(
            from: priorVisibleSuggestionText
        ).count
        guard displayPlan.acceptanceUnits.count > priorAcceptanceUnitCount else {
            return nil
        }
        return decision(
            "display.visiblePrefixExtended",
            fields: [
                "priorAcceptanceUnitCount": String(priorAcceptanceUnitCount),
                "newAcceptanceUnitCount": String(displayPlan.acceptanceUnits.count),
                "appendedAcceptanceUnitCount": String(
                    displayPlan.acceptanceUnits.count - priorAcceptanceUnitCount
                ),
                "prefixPreserved": "true",
            ]
        )
    }

    func requiredReadScope(
        display: AutocompleteDisplayUpdate,
        active: ActiveSuggestion,
        displayOutcome: DisplayResolutionOutcome
    ) -> AutocompleteReadScope {
        guard case .clear = display,
              active.surfaceProof.proofKind == .projected,
              displayOutcome == .candidateUnavailable(.noFittedSuggestion) else {
            return .surfaceOnly
        }
        return .fullContext
    }

    func display(
        for active: inout ActiveSuggestion,
        fittedOutcome precomputedFittedOutcome: AutocompleteSuggestionFitOutcome? = nil
    ) -> DisplayResolution {
        if let inFlightAcceptance = active.inFlightAcceptance {
            active.renderedDisplayPlan = inFlightAcceptance.displayPlan
            active.localVisibleSuggestionText = inFlightAcceptance.localVisibleSuggestionText
            active.authorizedVisibleSuggestionText =
                inFlightAcceptance.authorizedVisibleSuggestionText
            return DisplayResolution(
                display: .unchanged,
                decisions: [
                    decision(
                        "display.frozenDuringAcceptance",
                        fields: [
                            "displayID": String(inFlightAcceptance.displayPlan.displayID),
                            "surfaceID": inFlightAcceptance.displayPlan.surfaceID,
                            "revisionId": String(inFlightAcceptance.displayPlan.revisionId),
                            "suggestionText": inFlightAcceptance.displayPlan.suggestionText,
                            "acceptanceUnitCount": String(
                                inFlightAcceptance.displayPlan.acceptanceUnits.count
                            ),
                        ]
                    ),
                ],
                outcome: .inFlightAcceptance
            )
        }
        guard !active.displaySuspendedUntilSurfaceProof else {
            if let renderedDisplayPlan = active.renderedDisplayPlan {
                retire(displayPlan: renderedDisplayPlan, active: &active)
            }
            active.latestDisplayPlan = nil
            active.renderedDisplayPlan = nil
            active.localVisibleSuggestionText = nil
            active.locallyAcceptableDisplayID = nil
            active.locallyAcceptableDisplayPlan = nil
            return DisplayResolution(
                display: .clear,
                decisions: [
                    decision(
                        "display.cleared",
                        fields: ["reason": "surfaceProofNotRenderable"]
                    ),
                ],
                outcome: .surfaceProofNotRenderable
            )
        }
        let fittedOutcome = precomputedFittedOutcome ?? displayableSuggestion(from: active)
        let candidateOutcome = displayCandidateOutcome(
            from: active,
            fittedOutcome: fittedOutcome
        )
        let candidate: DisplayCandidate
        switch candidateOutcome {
        case .candidate(let value):
            candidate = value

        case .unavailable(
            let reason,
            let decisions
        ):
            if let renderedDisplayPlan = active.renderedDisplayPlan {
                retire(displayPlan: renderedDisplayPlan, active: &active)
            }
            active.latestDisplayPlan = nil
            active.renderedDisplayPlan = nil
            active.localVisibleSuggestionText = nil
            if reason == .invalidDisplayPlan ||
                !preservesAuthorizedPrefix(through: fittedOutcome) {
                active.authorizedVisibleSuggestionText = nil
            }
            active.locallyAcceptableDisplayID = nil
            active.locallyAcceptableDisplayPlan = nil
            return DisplayResolution(
                display: .clear,
                decisions: decisions + [
                    decision(
                        "display.cleared",
                        fields: ["reason": reason.rawValue]
                    ),
                ],
                outcome: .candidateUnavailable(reason)
            )
        }
        let contract = candidate.contract
        let acceptedUnitCount = candidate.acceptedUnitCount

        let displayPlan = DisplayPlan(
            displayID: contract.displayID,
            surfaceID: contract.surfaceID,
            revisionId: contract.revisionId,
            basePrompt: active.basePrompt,
            expectedDraft: contract.expectedDraft,
            suggestionText: contract.suggestionText,
            acceptanceUnits: contract.acceptanceUnits,
            fittedPlacement: active.placement,
            requiredInlineWidth: Double(contract.requiredInlineWidth),
            acceptedUnitCount: acceptedUnitCount
        )
        if active.renderedDisplayPlan == displayPlan {
            return DisplayResolution(
                display: .unchanged,
                decisions: [
                    decision(
                        "display.reusedRendered",
                        fields: [
                            "displayID": String(displayPlan.displayID),
                            "surfaceID": displayPlan.surfaceID,
                            "revisionId": String(displayPlan.revisionId),
                            "suggestionText": displayPlan.suggestionText,
                            "acceptanceUnitCount": String(displayPlan.acceptanceUnits.count),
                        ]
                    ),
                ],
                outcome: .displayable
            )
        }
        if let latestDisplayPlan = active.latestDisplayPlan,
           latestDisplayPlan != displayPlan {
            retire(displayPlan: latestDisplayPlan, active: &active)
        }
        active.latestDisplayPlan = displayPlan
        if active.locallyAcceptableDisplayID == displayPlan.displayID {
            active.locallyAcceptableDisplayPlan = displayPlan
        }
        return DisplayResolution(
            display: .show(contract),
            decisions: [
                decision(
                    "display.fitted",
                    fields: [
                        "suggestionText": contract.suggestionText,
                        "acceptanceUnitCount": String(contract.acceptanceUnits.count),
                        "maxVisibleAcceptanceUnits": String(configuration.maxVisibleAcceptanceUnits),
                        "fitStopReason": candidate.fittedSuggestion.stopReason.rawValue,
                        "sourceInlineTextLength": String(candidate.fittedSuggestion.sourceInlineTextLength),
                        "remainingInlineTextLength": String(candidate.fittedSuggestion.remainingInlineTextLength),
                    ].merging(candidate.fields) { current, _ in current }
                ),
            ],
            outcome: .displayable
        )
    }

    func preservesAuthorizedPrefix(
        through fittedOutcome: AutocompleteSuggestionFitOutcome
    ) -> Bool {
        guard case .unavailable(let unavailable) = fittedOutcome else {
            return true
        }
        switch unavailable.reason {
        case .noInlineWidth, .firstAcceptanceUnitWidthLimit:
            return true
        case .invalidBoundary,
             .noFirstAcceptanceUnit,
             .unprovenFinalLexicalBoundary,
             .progressiveSafetyLimit:
            return false
        }
    }

    func markRenderedDisplay(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        renderedDisplayPlan committedDisplayPlan: SuggestionDisplayPlan,
        renderedPlacement: SuggestionPlacement,
        active: inout ActiveSuggestion
    ) -> Int? {
        if let renderedDisplayPlan = active.renderedDisplayPlan,
           renderedDisplayPlan.matches(displayID: displayID, surfaceID: surfaceID, revisionId: revisionId) {
            guard renderedDisplayPlan.exactlyMatches(committedDisplayPlan) else {
                return nil
            }
            var anchoredDisplayPlan = renderedDisplayPlan
            anchoredDisplayPlan.fittedPlacement = renderedPlacement
            guard recordAuthorizedVisibleSuggestion(
                anchoredDisplayPlan.acceptanceUnits,
                displayID: anchoredDisplayPlan.displayID,
                active: &active
            ) else {
                return nil
            }
            active.renderedDisplayPlan = anchoredDisplayPlan
            if active.latestDisplayPlan?.matches(
                displayID: displayID,
                surfaceID: surfaceID,
                revisionId: revisionId
            ) == true {
                active.latestDisplayPlan = anchoredDisplayPlan
            }
            return 0
        }

        if let latestDisplayPlan = active.latestDisplayPlan,
           latestDisplayPlan.matches(
               displayID: displayID,
               surfaceID: surfaceID,
               revisionId: revisionId
           ),
           !latestDisplayPlan.exactlyMatches(committedDisplayPlan) {
            // A display ID may authorize only one exact fitted contract. Never
            // reinterpret same-ID render feedback as an older retired plan.
            return nil
        }
        guard let latestDisplayPlan = active.latestDisplayPlan,
              latestDisplayPlan.exactlyMatches(committedDisplayPlan) else {
            if let retiredIndex = active.retiredDisplayPlans.firstIndex(where: {
                $0.exactlyMatches(committedDisplayPlan)
            }) {
                var renderedPlan = active.retiredDisplayPlans[retiredIndex]
                renderedPlan.fittedPlacement = renderedPlacement
                guard recordAuthorizedVisibleSuggestion(
                    renderedPlan.acceptanceUnits,
                    displayID: renderedPlan.displayID,
                    active: &active
                ) else {
                    return nil
                }
                active.retiredDisplayPlans.remove(at: retiredIndex)
                if let currentRenderedPlan = active.renderedDisplayPlan,
                   currentRenderedPlan != renderedPlan {
                    retire(displayPlan: currentRenderedPlan, active: &active)
                }
                active.renderedDisplayPlan = renderedPlan
                active.localVisibleSuggestionText = renderedPlan.suggestionText
                if active.locallyAcceptableDisplayID == renderedPlan.displayID {
                    active.locallyAcceptableDisplayID = nil
                    active.locallyAcceptableDisplayPlan = nil
                }
                return recordNewlyOfferedAcceptanceUnits(
                    in: renderedPlan,
                    active: &active
                )
            }
            if let locallyAcceptableDisplayPlan = active.locallyAcceptableDisplayPlan,
               locallyAcceptableDisplayPlan.exactlyMatches(committedDisplayPlan) {
                var renderedPlan = locallyAcceptableDisplayPlan
                renderedPlan.fittedPlacement = renderedPlacement
                guard recordAuthorizedVisibleSuggestion(
                    renderedPlan.acceptanceUnits,
                    displayID: renderedPlan.displayID,
                    active: &active
                ) else {
                    return nil
                }
                active.renderedDisplayPlan = renderedPlan
                active.localVisibleSuggestionText = renderedPlan.suggestionText
                active.locallyAcceptableDisplayID = nil
                active.locallyAcceptableDisplayPlan = nil
                return recordNewlyOfferedAcceptanceUnits(
                    in: renderedPlan,
                    active: &active
                )
            }
            return nil
        }
        if let renderedDisplayPlan = active.renderedDisplayPlan,
           !renderedDisplayPlan.matches(displayID: displayID, surfaceID: surfaceID, revisionId: revisionId) {
            retire(displayPlan: renderedDisplayPlan, active: &active)
        }
        var renderedPlan = latestDisplayPlan
        renderedPlan.fittedPlacement = renderedPlacement
        guard recordAuthorizedVisibleSuggestion(
            renderedPlan.acceptanceUnits,
            displayID: renderedPlan.displayID,
            active: &active
        ) else {
            return nil
        }
        active.latestDisplayPlan = renderedPlan
        active.renderedDisplayPlan = renderedPlan
        active.localVisibleSuggestionText = renderedPlan.suggestionText
        if active.locallyAcceptableDisplayID == renderedPlan.displayID {
            active.locallyAcceptableDisplayID = nil
            active.locallyAcceptableDisplayPlan = nil
        }
        return recordNewlyOfferedAcceptanceUnits(
            in: renderedPlan,
            active: &active
        )
    }

    func recordAuthorizedVisibleSuggestion(
        _ acceptanceUnits: [String],
        displayID: UInt64,
        active: inout ActiveSuggestion
    ) -> Bool {
        active.authorizeRenderedUnits(acceptanceUnits, displayID: displayID)
    }

    func recordNewlyOfferedAcceptanceUnits(
        in displayPlan: DisplayPlan,
        active: inout ActiveSuggestion
    ) -> Int {
        var acceptedPrompt = displayPlan.basePrompt
        var newlyOfferedCount = 0
        for (index, unit) in displayPlan.acceptanceUnits.enumerated() {
            acceptedPrompt += unit
            guard index >= displayPlan.acceptedUnitCount else { continue }

            guard let furthestOfferedPrompt = active.furthestOfferedPrompt else {
                active.furthestOfferedPrompt = acceptedPrompt
                newlyOfferedCount += 1
                continue
            }
            if AutocompleteUTF8Text.hasPrefix(
                acceptedPrompt,
                in: furthestOfferedPrompt
            ) {
                continue
            }
            active.furthestOfferedPrompt = acceptedPrompt
            newlyOfferedCount += 1
        }
        return newlyOfferedCount
    }

    func retireRenderedDisplayPlan(active: inout ActiveSuggestion) {
        if let renderedDisplayPlan = active.renderedDisplayPlan {
            retire(displayPlan: renderedDisplayPlan, active: &active)
        }
        active.renderedDisplayPlan = nil
    }

    func displayPlanForNextAcceptance(active: ActiveSuggestion) -> DisplayPlan? {
        if let renderedDisplayPlan = active.renderedDisplayPlan {
            return renderedDisplayPlan
        }
        if let locallyAcceptableDisplayPlan = active.locallyAcceptableDisplayPlan {
            return locallyAcceptableDisplayPlan
        }
        if let latestDisplayPlan = active.latestDisplayPlan,
           active.locallyAcceptableDisplayID == latestDisplayPlan.displayID {
            return latestDisplayPlan
        }
        return nil
    }

    func acceptanceToken(for active: ActiveSuggestion) -> SuggestionAcceptanceToken? {
        guard let displayPlan = active.renderedDisplayPlan,
              displayPlan.acceptedUnitCount < displayPlan.acceptanceUnits.count else {
            return nil
        }
        return SuggestionAcceptanceToken(
            displayID: displayPlan.displayID,
            surfaceID: displayPlan.surfaceID,
            revisionId: displayPlan.revisionId,
            nextAcceptedUnitCount: displayPlan.acceptedUnitCount + 1,
            textToInject: displayPlan.acceptanceUnits[displayPlan.acceptedUnitCount]
        )
    }

    func acceptanceCaptureContract(
        for active: ActiveSuggestion
    ) -> SuggestionAcceptanceCaptureContract? {
        acceptanceToken(for: active).flatMap {
            acceptanceCaptureContract(token: $0, active: active)
        }
    }

    func acceptanceCaptureContract(
        token: SuggestionAcceptanceToken,
        active: ActiveSuggestion
    ) -> SuggestionAcceptanceCaptureContract? {
        SuggestionAcceptanceCaptureContract(
            token: token,
            dispatchReadiness: active.pendingAcceptedText.isEmpty
                ? .ready
                : .awaitingAcceptedDraftProof
        )
    }

    func store(displayPlan: DisplayPlan, active: inout ActiveSuggestion) {
        if let latest = active.latestDisplayPlan,
           latest.displayID == displayPlan.displayID,
           latest.revisionId == displayPlan.revisionId {
            active.latestDisplayPlan = displayPlan
        }
        if let rendered = active.renderedDisplayPlan,
           rendered.displayID == displayPlan.displayID,
           rendered.revisionId == displayPlan.revisionId {
            active.renderedDisplayPlan = displayPlan
        }
        if let locallyAcceptable = active.locallyAcceptableDisplayPlan,
           locallyAcceptable.displayID == displayPlan.displayID,
           locallyAcceptable.revisionId == displayPlan.revisionId {
            active.locallyAcceptableDisplayPlan = displayPlan
        }
        if active.retiredDisplayPlans.contains(where: { $0.displayID == displayPlan.displayID && $0.revisionId == displayPlan.revisionId }) {
            retire(displayPlan: displayPlan, active: &active)
        }
    }

    func retireLocallyAcceptableDisplay(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        active: inout ActiveSuggestion
    ) {
        if let locallyAcceptableDisplayPlan = active.locallyAcceptableDisplayPlan,
           locallyAcceptableDisplayPlan.matches(displayID: displayID, surfaceID: surfaceID, revisionId: revisionId) {
            retire(displayPlan: locallyAcceptableDisplayPlan, active: &active)
            active.locallyAcceptableDisplayPlan = nil
        } else if let latestDisplayPlan = active.latestDisplayPlan,
                  latestDisplayPlan.matches(displayID: displayID, surfaceID: surfaceID, revisionId: revisionId),
                  active.locallyAcceptableDisplayID == displayID {
            retire(displayPlan: latestDisplayPlan, active: &active)
        }
        if let latestDisplayPlan = active.latestDisplayPlan,
           active.locallyAcceptableDisplayID == latestDisplayPlan.displayID {
            retire(displayPlan: latestDisplayPlan, active: &active)
        }
        if active.locallyAcceptableDisplayID == displayID {
            active.locallyAcceptableDisplayID = nil
        }
        if active.locallyAcceptableDisplayPlan?.displayID == displayID ||
            active.locallyAcceptableDisplayPlan?.displayID == active.locallyAcceptableDisplayID {
            active.locallyAcceptableDisplayPlan = nil
        }
        if active.latestDisplayPlan?.displayID == active.locallyAcceptableDisplayID {
            active.locallyAcceptableDisplayID = nil
        }
    }

    func retire(displayPlan: DisplayPlan, active: inout ActiveSuggestion) {
        active.retiredDisplayPlans.removeAll { $0.displayID == displayPlan.displayID }
        active.retiredDisplayPlans.append(displayPlan)
        if active.retiredDisplayPlans.count > Self.retiredDisplayPlanLimit {
            active.retiredDisplayPlans.removeFirst(
                active.retiredDisplayPlans.count - Self.retiredDisplayPlanLimit
            )
        }
    }

    func updatePlanAcceptanceProgress(active: inout ActiveSuggestion) {
        if var latestDisplayPlan = active.latestDisplayPlan {
            latestDisplayPlan.acceptedUnitCount = acceptedUnitCountAlreadyInPrompt(
                displayPlan: latestDisplayPlan,
                basePrompt: active.basePrompt
            )
            active.latestDisplayPlan = latestDisplayPlan
        }

        if var renderedDisplayPlan = active.renderedDisplayPlan {
            renderedDisplayPlan.acceptedUnitCount = acceptedUnitCountAlreadyInPrompt(
                displayPlan: renderedDisplayPlan,
                basePrompt: active.basePrompt
            )
            active.renderedDisplayPlan = renderedDisplayPlan
        }
    }

    func acceptedUnitCountAlreadyInPrompt(
        displayPlan: DisplayPlan,
        basePrompt: String
    ) -> Int {
        var acceptedUnitCount = displayPlan.acceptedUnitCount
        for unitCount in displayPlan.acceptedUnitCount...displayPlan.acceptanceUnits.count {
            guard let acceptedText = displayPlan.acceptedText(through: unitCount),
                  AutocompleteUTF8Text.hasPrefix(
                      displayPlan.basePrompt + acceptedText,
                      in: basePrompt
                  ) else {
                continue
            }
            acceptedUnitCount = unitCount
        }
        return acceptedUnitCount
    }

    func displayableSuggestion(
        from active: ActiveSuggestion
    ) -> AutocompleteSuggestionFitOutcome {
        fittedSuggestion(from: active)
    }

    func fittedSuggestion(
        from active: ActiveSuggestion
    ) -> AutocompleteSuggestionFitOutcome {
        AutocompleteSuggestionFitter.fit(
            chunk0: active.chunk0,
            chunk1: active.chunk1,
            chunk0Facts: active.chunk0Facts,
            chunk1Facts: active.chunk1Facts,
            chunk0TerminalBoundaryProvenByTopUp: active.chunk0TerminalBoundaryProvenByTopUp,
            authorizedVisibleAcceptanceUnits: active.remainingAuthorizedAcceptanceUnits,
            pendingVisibleAcceptanceUnits: active.latestDisplayPlan?.acceptanceUnits,
            precedingText: expectedDraft(for: active),
            qualityContext: activeCandidateQualityContext(active),
            candidateExtent: candidateExtent(from: active),
            placement: active.placement,
            textMeasurer: textMeasurer,
            maxAcceptanceUnits: configuration.maxVisibleAcceptanceUnits
        )
    }

    func activeCandidateQualityContext(
        _ active: ActiveSuggestion
    ) -> AutocompleteCandidateQualityContext {
        let originUserDraft =
            modelContinuationOriginUserDraft(active)
        return AutocompleteCandidateQualityContext(
            prompt: active.modelContinuationOriginPrompt,
            currentDraft: originUserDraft,
            promptUserDraft: originUserDraft,
            continuationPrefix:
                active.logicalCandidateConsumedPrefix
        )
    }

    func candidateExtent(
        from active: ActiveSuggestion
    ) -> AutocompleteCandidateExtent {
        switch active.chunk1ModelState {
        case .inFlightTopUp,
             .provenPrefixWithoutCompletedAnchor:
            return .openModelPrefix
        case .absent, .completed:
            break
        }
        switch active.chunk0ModelState {
        case .inFlightInitial,
             .inFlightTopUp,
             .provenPrefixWithoutCompletedAnchor:
            return .openModelPrefix
        case .completed:
            break
        }
        let terminalEvidence = active.chunk1 == nil
            ? active.chunk0Facts
            : active.chunk1Facts
        switch terminalEvidence?.runtimeFacts.generationTermination {
        case .stopToken, .inlineBoundary:
            return .completedChunk
        case .visibleTokenBudget,
             .healingReplayLimit,
             .modelTokenLimit,
             .producerCancelled,
             .streamEnded,
             .none:
            return .openModelPrefix
        }
    }

    func currentDisplayableSuggestion(from active: ActiveSuggestion) -> AutocompleteFittedSuggestion? {
        switch displayableSuggestion(from: active) {
        case .fitted(let fittedSuggestion):
            return fittedSuggestion
        case .unavailable:
            return nil
        }
    }

    func activeDisplayEvaluation(from active: ActiveSuggestion) -> ActiveSuggestionDisplayEvaluation {
        let fittedOutcome = displayableSuggestion(from: active)
        return ActiveSuggestionDisplayEvaluation(
            fittedOutcome: fittedOutcome,
            visibleKey: visibleSuggestionKey(from: fittedOutcome)
        )
    }

    func currentVisibleSuggestionKey(from active: ActiveSuggestion) -> AutocompleteVisibleSuggestionKey? {
        activeDisplayEvaluation(from: active).visibleKey
    }

    func visibleSuggestionKey(
        from fittedOutcome: AutocompleteSuggestionFitOutcome
    ) -> AutocompleteVisibleSuggestionKey? {
        switch fittedOutcome {
        case .fitted(let fittedSuggestion):
            return AutocompleteVisibleSuggestionKey(fittedSuggestion)
        case .unavailable:
            return nil
        }
    }

    func fitUnavailableFields(_ unavailable: AutocompleteSuggestionFitUnavailable) -> [String: String] {
        [
            "fit.reason": unavailable.reason.rawValue,
        ]
    }
}
