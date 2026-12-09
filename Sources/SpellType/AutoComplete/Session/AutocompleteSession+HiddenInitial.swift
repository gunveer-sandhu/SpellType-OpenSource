import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    func silentInitialIsAllowed(
        writing: WritingAutocompleteContract
    ) -> Bool {
        writing.prompt.contains { !$0.isWhitespace }
    }

    func hiddenInitialCanPromoteLater(
        _ hidden: HiddenInitialCandidate,
        promptUserDraft: String,
        promptContextFrameID: String?,
        surface: SuggestionSurfaceState,
        generationPolicy: AutocompleteGenerationPolicy
    ) -> Bool {
        guard let typedAhead =
                AutocompleteUTF8Text.droppingPrefix(
                    hidden.chunkPromptUserDraft,
                    from: promptUserDraft
                ),
              promptContextFrameID ==
                  hidden.promptContextFrameID,
              generationPolicy == hidden.generationPolicy else {
            return false
        }
        guard !typedAhead.isEmpty else {
            return !isEmptyUserDraft(surface.draft) &&
                normalizedChunkAndFacts(
                    text: hidden.chunk,
                    facts: hidden.chunkFacts,
                    qualityContext: AutocompleteCandidateQualityContext(
                        prompt: hidden.requestPrompt,
                        currentDraft:
                            hidden.requestPromptUserDraft,
                        promptUserDraft:
                            hidden.requestPromptUserDraft
                    ),
                    factsSource: hidden.chunkFactsSource
                ) != nil
        }
        guard let remainingChunk = remainingHiddenChunk(
            after: typedAhead,
            in: hidden.chunk,
            following: hidden.requestPrompt
        ) else {
            return false
        }
        let remainingFacts = AutocompleteTokenEvidenceProjection.keepingSuffix(
            remainingChunk,
            from: hidden.chunk,
            facts: hidden.chunkFacts
        )
        return normalizedChunkAndFacts(
            text: remainingChunk,
            facts: remainingFacts,
            qualityContext: AutocompleteCandidateQualityContext(
                prompt: hidden.requestPrompt,
                currentDraft:
                    hidden.requestPromptUserDraft,
                promptUserDraft:
                    hidden.requestPromptUserDraft,
                continuationPrefix: typedAhead
            ),
            factsSource: .inheritedFromHiddenChunk
        ) != nil
    }

    mutating func promoteOrRestartHiddenInitial(
        _ hidden: HiddenInitialCandidate,
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        placement: SuggestionPlacement
    ) -> AutocompleteSessionUpdate {
        guard hidden.surfaceID == surface.surfaceID else {
            return startInitialRequest(
                writing: writing,
                surface: surface,
                placement: placement,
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
            return startInitialRequest(
                writing: writing,
                surface: surface,
                placement: placement,
                cancellationCachePolicy: .preserveCache
            )
        }

        guard let promotedUpdate = promoteHiddenInitialIfReady(
            hidden,
            prompt: writing.prompt,
            promptUserDraft: writing.promptUserDraft,
            promptContextFrameID:
                writing.promptContextFrameID,
            generationPolicy: generationPolicy(for: writing),
            surface: surface,
            placement: placement
        ) else {
            return startInitialRequest(
                writing: writing,
                surface: surface,
                placement: placement,
                cancellationCachePolicy: .preserveCache
            )
        }
        return promotedUpdate
    }

    mutating func promoteHiddenInitialIfReady(
        _ hidden: HiddenInitialCandidate,
        prompt: String,
        promptUserDraft: String,
        promptContextFrameID: String?,
        generationPolicy: AutocompleteGenerationPolicy,
        surface: SuggestionSurfaceState,
        placement: SuggestionPlacement
    ) -> AutocompleteSessionUpdate? {
        guard let typedAhead =
                AutocompleteUTF8Text.droppingPrefix(
                    hidden.chunkPromptUserDraft,
                    from: promptUserDraft
                ),
              promptContextFrameID ==
                  hidden.promptContextFrameID,
              generationPolicy == hidden.generationPolicy else {
            return nil
        }
        guard !typedAhead.isEmpty else {
            guard !isEmptyUserDraft(surface.draft),
                  let normalizedHiddenChunk = normalizedChunkAndFacts(
                      text: hidden.chunk,
                      facts: hidden.chunkFacts,
                      qualityContext: AutocompleteCandidateQualityContext(
                          prompt: hidden.requestPrompt,
                          currentDraft:
                              hidden.requestPromptUserDraft,
                          promptUserDraft:
                              hidden.requestPromptUserDraft
                      ),
                      factsSource: hidden.chunkFactsSource
                  ) else {
                var refreshedHidden = hidden
                refreshedHidden.revisionId = surface.revisionId
                refreshedHidden.draft = surface.draft
                refreshedHidden.prompt = prompt
                refreshedHidden.promptUserDraft = promptUserDraft
                refreshedHidden.generationPolicy = generationPolicy
                refreshedHidden.placement = placement
                refreshedHidden.surfaceProof = surface
                state = .hiddenInitial(refreshedHidden)
                return .unchanged
            }
            return activateHiddenInitial(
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
                generationPolicy: generationPolicy,
                requestID: hidden.requestID,
                surface: surface,
                placement: placement,
                chunk: normalizedHiddenChunk,
                modelContinuationOriginPrompt: hidden.requestPrompt,
                chunkPromptUserDraft: hidden.chunkPromptUserDraft,
                typedAhead: ""
            )
        }

        guard let remainingChunk = remainingHiddenChunk(
            after: typedAhead,
            in: hidden.chunk,
            following: hidden.requestPrompt
        ) else {
            return nil
        }

        let remainingFacts = AutocompleteTokenEvidenceProjection.keepingSuffix(
            remainingChunk,
            from: hidden.chunk,
            facts: hidden.chunkFacts
        )
        guard let normalizedRemainingChunk = normalizedChunkAndFacts(
            text: remainingChunk,
            facts: remainingFacts,
            qualityContext: AutocompleteCandidateQualityContext(
                prompt: hidden.requestPrompt,
                currentDraft:
                    hidden.requestPromptUserDraft,
                promptUserDraft:
                    hidden.requestPromptUserDraft,
                continuationPrefix: typedAhead
            ),
            factsSource: .inheritedFromHiddenChunk
        ) else {
            return nil
        }

        return activateHiddenInitial(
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
            generationPolicy: generationPolicy,
            requestID: hidden.requestID,
            surface: surface,
            placement: placement,
            chunk: normalizedRemainingChunk,
            modelContinuationOriginPrompt: hidden.requestPrompt,
            chunkPromptUserDraft: hidden.chunkPromptUserDraft,
            typedAhead: typedAhead
        )
    }

    mutating func activateHiddenInitial(
        prompt: String,
        promptPrefix: String,
        promptUserDraft: String,
        promptContextFrameID: String?,
        surroundingContextObservationRevision: UInt64?,
        promptCapacityFallback:
            WritingPromptCapacityFallback?,
        promptProjectionConstraints: WritingPromptProjectionConstraints,
        generationPolicy: AutocompleteGenerationPolicy,
        requestID: UInt64,
        surface: SuggestionSurfaceState,
        placement: SuggestionPlacement,
        chunk: NormalizedModelChunk,
        modelContinuationOriginPrompt: String,
        chunkPromptUserDraft: String,
        typedAhead: String
    ) -> AutocompleteSessionUpdate {
        let boundaryNormalized = normalizeBoundaryWhitespace(
            in: chunk,
            after: prompt,
            chunkName: "chunk0"
        )
        guard let activeChunk = boundaryNormalized.chunk else {
            return terminateCurrentCandidate(
                .staleOrSuperseded,
                with: AutocompleteSessionUpdate(
                display: .clear,
                surfaceProof: surface,
                requiredReadScope: .surfaceOnly,
                decisions: [
                    decision(
                        "display.inlineUnavailable",
                        fields: [
                            "inlineAvailability.policy": Self.inlineAvailabilityPolicyName,
                            "inlineAvailability.action": "clear",
                            "inlineAvailability.reason": "boundaryWhitespaceConsumedReturnedChunk",
                            "candidate.chunk0Text": chunk.text,
                            "candidate.chunk0Length": String(chunk.text.count),
                        ]
                    ),
                ] + boundaryNormalized.decisions
                )
            )
        }
        var active = ActiveSuggestion(
            opportunityID: makeOpportunityID(),
            originatingRequestID: DiagnosticRequestID(requestID),
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            basePrompt: prompt,
            basePromptPrefix: promptPrefix,
            basePromptUserDraft: promptUserDraft,
            promptContextFrameID:
                promptContextFrameID,
            surroundingContextObservationRevision:
                surroundingContextObservationRevision,
            promptCapacityFallback:
                promptCapacityFallback,
            promptProjectionConstraints: promptProjectionConstraints,
            generationPolicy: generationPolicy,
            lastProvenDraft: surface.draft,
            pendingAcceptedText: "",
            displayID: makeDisplayID(),
            placement: placement,
            surfaceProof: surface,
            displaySuspendedUntilSurfaceProof: false,
            chunk0: activeChunk.text,
            chunk0Facts: activeChunk.facts,
            chunk0FactsSource: activeChunk.factsSource,
            chunk0ModelState: .completed,
            chunk0TerminalBoundaryProvenByTopUp: false,
            chunk1: nil,
            chunk1Facts: nil,
            chunk1FactsSource: nil,
            chunk1ModelState: .absent,
            modelContinuationOriginPrompt:
                modelContinuationOriginPrompt,
            logicalCandidateConsumedPrefix:
                AutocompleteBoundaryWhitespace
                    .canonicalContinuation(
                        typedAhead,
                        after:
                            modelContinuationOriginPrompt
                    ),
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
        let fittedOutcome = displayableSuggestion(from: active)
        let topUpResult = ensureTopUpIfPolicyRequests(
            for: &active,
            fittedOutcome: fittedOutcome
        )
        let topUpDecisions: [AutocompleteSessionDecision] = topUpResult.request.map { request in
            [
                modelTopUpRequestedDecision(
                    request,
                    context: "hiddenInitialPromotion",
                    evaluation: topUpResult.evaluation
                ),
            ]
        } ?? []
        return finish(
            active,
            modelRequest: topUpResult.request,
            fittedOutcome: fittedOutcome,
            decisions: opportunityStartedDecisions(active: active) + [
                decision(
                    "model.hiddenInitialPromoted",
                    fields: [
                        "reason": "typedPrefixMatchedHiddenChunk",
                        "typedAhead": typedAhead,
                        "chunkPromptUserDraft": chunkPromptUserDraft,
                        "latestPromptUserDraft": promptUserDraft,
                        "remainingChunk": activeChunk.text,
                        "tokenFactsSource": activeChunk.factsSource.rawValue,
                    ]
                ),
            ] + boundaryNormalized.decisions + topUpDecisions
        )
    }

    func remainingHiddenChunk(
        after typedAhead: String,
        in chunkText: String,
        following precedingText: String
    ) -> String? {
        let canonicalChunk =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    chunkText,
                    after: precedingText
                )
        let canonicalTypedAhead =
            AutocompleteBoundaryWhitespace
                .canonicalContinuation(
                    typedAhead,
                    after: precedingText
                )
        return AutocompleteUTF8Text.droppingPrefix(
            canonicalTypedAhead,
            from: canonicalChunk
        )
    }

}
