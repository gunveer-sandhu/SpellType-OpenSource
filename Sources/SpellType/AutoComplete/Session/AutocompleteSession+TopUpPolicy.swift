extension AutocompleteSession {
    static let proactiveTopUpRemainingInlineTextThreshold = 12

    enum TopUpPolicyReason: String, Equatable, Sendable {
        case fittedInlineExhausted
        case unprovenFinalLexicalBoundary
        case progressiveSafetyLimit
        case widthLimitedNearExhausted
        case visibleUnitLimitedNearExhausted
        case noFittedSuggestion
        case bufferedInlineRemainderAvailable
        case fitStopReasonNotEligible
        case chunk1AlreadyAvailable
        case topUpAlreadyInFlight
        case chunk0Incomplete
    }

    struct TopUpPolicyEvaluation: Equatable, Sendable {
        let shouldRequest: Bool
        let decisionReason: TopUpPolicyReason
        let triggerReason: TopUpPolicyReason?
        let fitStopReason: AutocompleteSuggestionFitStopReason?
        let fitUnavailableReason: AutocompleteSuggestionFitUnavailableReason?
        let remainingInlineTextLength: Int?
        let sourceInlineTextLength: Int?
        let acceptanceUnitCount: Int?
        let hadChunk1: Bool
        let hadInFlightTopUp: Bool
        let remainingInlineTextThreshold: Int

        var shouldPreserveTopUpGap: Bool {
            !shouldRequest &&
                decisionReason == .topUpAlreadyInFlight &&
                triggerReason != nil
        }
    }

    struct TopUpPolicyResult: Equatable, Sendable {
        let request: AutocompleteModelRequest?
        let evaluation: TopUpPolicyEvaluation
    }

    mutating func ensureTopUpIfPolicyRequests(
        for active: inout ActiveSuggestion
    ) -> TopUpPolicyResult {
        ensureTopUpIfPolicyRequests(
            for: &active,
            fittedOutcome: displayableSuggestion(from: active)
        )
    }

    mutating func ensureTopUpIfPolicyRequests(
        for active: inout ActiveSuggestion,
        fittedOutcome: AutocompleteSuggestionFitOutcome
    ) -> TopUpPolicyResult {
        let evaluation = topUpPolicyEvaluation(
            active: active,
            fittedOutcome: fittedOutcome
        )
        guard active.chunk0CanAnchorTopUp else {
            return TopUpPolicyResult(
                request: nil,
                evaluation: TopUpPolicyEvaluation(
                    shouldRequest: false,
                    decisionReason: .chunk0Incomplete,
                    triggerReason: evaluation.triggerReason,
                    fitStopReason: evaluation.fitStopReason,
                    fitUnavailableReason:
                        evaluation.fitUnavailableReason,
                    remainingInlineTextLength:
                        evaluation.remainingInlineTextLength,
                    sourceInlineTextLength:
                        evaluation.sourceInlineTextLength,
                    acceptanceUnitCount:
                        evaluation.acceptanceUnitCount,
                    hadChunk1: evaluation.hadChunk1,
                    hadInFlightTopUp:
                        evaluation.hadInFlightTopUp,
                    remainingInlineTextThreshold:
                        evaluation.remainingInlineTextThreshold
                )
            )
        }
        guard evaluation.shouldRequest else {
            return TopUpPolicyResult(request: nil, evaluation: evaluation)
        }
        return TopUpPolicyResult(
            request: ensureTopUp(for: &active),
            evaluation: evaluation
        )
    }

    func topUpPolicyEvaluation(
        active: ActiveSuggestion,
        fittedOutcome: AutocompleteSuggestionFitOutcome
    ) -> TopUpPolicyEvaluation {
        let hadChunk1 = active.chunk1 != nil
        let hadInFlightTopUp = active.inFlightTopUp != nil
        switch fittedOutcome {
        case .unavailable(let unavailable):
            let unavailableNeedsTopUp =
                unavailable.reason == .unprovenFinalLexicalBoundary ||
                unavailable.reason == .progressiveSafetyLimit
            let boundaryTrigger: TopUpPolicyReason? =
                unavailable.reason == .unprovenFinalLexicalBoundary
                    ? .unprovenFinalLexicalBoundary
                    : unavailable.reason == .progressiveSafetyLimit
                        ? .progressiveSafetyLimit
                        : nil
            let shouldRequestBoundaryProof = unavailableNeedsTopUp &&
                !hadChunk1 &&
                !hadInFlightTopUp
            let boundaryDecisionReason: TopUpPolicyReason
            if unavailableNeedsTopUp, hadChunk1 {
                boundaryDecisionReason = .chunk1AlreadyAvailable
            } else if unavailableNeedsTopUp, hadInFlightTopUp {
                boundaryDecisionReason = .topUpAlreadyInFlight
            } else if let boundaryTrigger {
                boundaryDecisionReason = boundaryTrigger
            } else {
                boundaryDecisionReason = .noFittedSuggestion
            }
            return TopUpPolicyEvaluation(
                shouldRequest: shouldRequestBoundaryProof,
                decisionReason: boundaryDecisionReason,
                triggerReason: boundaryTrigger,
                fitStopReason: nil,
                fitUnavailableReason: unavailable.reason,
                remainingInlineTextLength: nil,
                sourceInlineTextLength: nil,
                acceptanceUnitCount: nil,
                hadChunk1: hadChunk1,
                hadInFlightTopUp: hadInFlightTopUp,
                remainingInlineTextThreshold: Self.proactiveTopUpRemainingInlineTextThreshold
            )

        case .fitted(let fitted):
            return topUpPolicyEvaluation(
                fitted: fitted,
                hadChunk1: hadChunk1,
                hadInFlightTopUp: hadInFlightTopUp
            )
        }
    }

    func shouldPreserveTopUpGap(
        topUpRequest: AutocompleteModelRequest?,
        evaluation: TopUpPolicyEvaluation
    ) -> Bool {
        topUpRequest != nil || evaluation.shouldPreserveTopUpGap
    }

    func topUpPolicyDiagnosticFields(
        evaluation: TopUpPolicyEvaluation,
        request: AutocompleteModelRequest?,
        opportunityID: AutocompleteOpportunityID? = nil
    ) -> [String: String] {
        #if DEBUG
        var fields = [
            "topUpRequested": bool(request != nil),
            "topUpDecisionReason": evaluation.decisionReason.rawValue,
            "topUpTriggerReason": evaluation.triggerReason?.rawValue ?? "none",
            "fitStopReason": evaluation.fitStopReason?.rawValue ?? "nil",
            "fitUnavailableReason": evaluation.fitUnavailableReason?.rawValue ?? "nil",
            "remainingInlineTextLength": evaluation.remainingInlineTextLength.map(String.init) ?? "nil",
            "sourceInlineTextLength": evaluation.sourceInlineTextLength.map(String.init) ?? "nil",
            "acceptanceUnitCount": evaluation.acceptanceUnitCount.map(String.init) ?? "nil",
            "hadChunk1": bool(evaluation.hadChunk1),
            "hadInFlightTopUp": bool(evaluation.hadInFlightTopUp),
            "nearExhaustionThreshold": String(evaluation.remainingInlineTextThreshold),
        ]
        if let opportunityID {
            fields["candidate.opportunityID"] =
                opportunityID.diagnosticDescription
        }
        return fields
        #else
        _ = evaluation
        _ = request
        _ = opportunityID
        return [:]
        #endif
    }

    func modelTopUpRequestedDecision(
        _ request: AutocompleteModelRequest,
        context: String,
        evaluation: TopUpPolicyEvaluation,
        opportunityID: AutocompleteOpportunityID? = nil
    ) -> AutocompleteSessionDecision {
        #if DEBUG
        var fields = [
            "reason": evaluation.triggerReason?.rawValue ?? evaluation.decisionReason.rawValue,
            "requestContext": context,
        ]
        fields["topUpPrompt"] = request.prompt
        fields.merge(
            topUpPolicyDiagnosticFields(
                evaluation: evaluation,
                request: request,
                opportunityID: opportunityID
            )
        ) { current, _ in current }
        #else
        let fields: [String: String] = [:]
        #endif
        return decision(
            "model.topUpRequested",
            fields: fields
        )
    }

    private func topUpPolicyEvaluation(
        fitted: AutocompleteFittedSuggestion,
        hadChunk1: Bool,
        hadInFlightTopUp: Bool
    ) -> TopUpPolicyEvaluation {
        let triggerReason = topUpTriggerReason(for: fitted)
        let decisionReason: TopUpPolicyReason
        let shouldRequest: Bool
        if let triggerReason {
            if hadChunk1 {
                decisionReason = .chunk1AlreadyAvailable
                shouldRequest = false
            } else if hadInFlightTopUp {
                decisionReason = .topUpAlreadyInFlight
                shouldRequest = false
            } else {
                decisionReason = triggerReason
                shouldRequest = true
            }
        } else {
            decisionReason = topUpNonTriggerReason(for: fitted)
            shouldRequest = false
        }

        return TopUpPolicyEvaluation(
            shouldRequest: shouldRequest,
            decisionReason: decisionReason,
            triggerReason: triggerReason,
            fitStopReason: fitted.stopReason,
            fitUnavailableReason: nil,
            remainingInlineTextLength: fitted.remainingInlineTextLength,
            sourceInlineTextLength: fitted.sourceInlineTextLength,
            acceptanceUnitCount: fitted.acceptanceUnits.count,
            hadChunk1: hadChunk1,
            hadInFlightTopUp: hadInFlightTopUp,
            remainingInlineTextThreshold: Self.proactiveTopUpRemainingInlineTextThreshold
        )
    }

    private func topUpTriggerReason(
        for fitted: AutocompleteFittedSuggestion
    ) -> TopUpPolicyReason? {
        switch fitted.terminalGenerationTermination {
        case .stopToken, .inlineBoundary:
            return nil
        case .visibleTokenBudget,
             .healingReplayLimit,
             .modelTokenLimit,
             .producerCancelled,
             .streamEnded,
             .none:
            break
        }
        if fitted.stopReason == .inputExhausted {
            return .fittedInlineExhausted
        }
        if fitted.stopReason == .unprovenFinalLexicalBoundary {
            return .unprovenFinalLexicalBoundary
        }
        if fitted.stopReason == .progressiveSafetyLimit {
            return .progressiveSafetyLimit
        }
        guard fitted.remainingInlineTextLength <= Self.proactiveTopUpRemainingInlineTextThreshold else {
            return nil
        }

        switch fitted.stopReason {
        case .widthLimit:
            return .widthLimitedNearExhausted
        case .visibleUnitLimit:
            return .visibleUnitLimitedNearExhausted
        case .inputExhausted,
             .unprovenFinalLexicalBoundary,
             .progressiveSafetyLimit:
            return nil
        }
    }

    private func topUpNonTriggerReason(
        for fitted: AutocompleteFittedSuggestion
    ) -> TopUpPolicyReason {
        switch fitted.stopReason {
        case .progressiveSafetyLimit:
            return .progressiveSafetyLimit
        case .widthLimit, .visibleUnitLimit:
            return .bufferedInlineRemainderAvailable
        case .inputExhausted, .unprovenFinalLexicalBoundary:
            return .fitStopReasonNotEligible
        }
    }
}
