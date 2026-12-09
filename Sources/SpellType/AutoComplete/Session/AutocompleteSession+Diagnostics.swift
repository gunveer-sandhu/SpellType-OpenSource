import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

extension AutocompleteSession {
    #if DEBUG
    mutating func registerAcceptanceVerification(
        opportunityID: AutocompleteOpportunityID,
        surfaceID: String,
        displayID: UInt64,
        revisionId: UInt64,
        acceptedUnitCount: Int,
        acceptedTextLength: Int
    ) {
        guard !surfaceID.isEmpty,
              acceptedUnitCount > 0,
              acceptedTextLength > 0 else {
            return
        }
        retireAcceptanceVerificationRecords {
            $0.surfaceID != surfaceID ||
                $0.opportunityID != opportunityID
        }
        pendingAcceptanceVerificationRecords.append(
            AcceptanceVerificationRecord(
                opportunityID: opportunityID,
                surfaceID: surfaceID,
                displayID: displayID,
                revisionId: revisionId,
                acceptedUnitCount: acceptedUnitCount,
                acceptedTextLength: acceptedTextLength,
                confirmedTextLength: 0,
                reversedTextLength: 0
            )
        )
        let maximumPendingAcceptanceCount = 8
        while pendingAcceptanceVerificationRecords.count >
                maximumPendingAcceptanceCount {
            let retired =
                pendingAcceptanceVerificationRecords.removeFirst()
            appendAcceptanceVerificationDecision(
                record: retired,
                status: "supersededByVerificationCapacity",
                terminal: true,
                deltaLength: 0,
                proofSource: "verificationCapacity",
                proofRevisionId: nil
            )
        }
    }

    public func acceptanceVerificationCorrelationFields(
        displayID: UInt64,
        revisionId: UInt64,
        acceptedUnitCount: Int
    ) -> [String: String]? {
        pendingAcceptanceVerificationRecords.last {
            $0.displayID == displayID &&
                $0.revisionId == revisionId &&
                $0.acceptedUnitCount == acceptedUnitCount
        }.map(acceptanceVerificationLifecycleFields)
    }

    mutating func confirmPendingAcceptanceVerification(
        textLength: Int,
        surfaceID: String,
        opportunityID: AutocompleteOpportunityID,
        proofSource: String,
        proofRevisionId: UInt64?
    ) {
        var remainingLength = max(0, textLength)
        while remainingLength > 0,
              let recordIndex =
                  pendingAcceptanceVerificationRecords.firstIndex(
                      where: {
                          $0.surfaceID == surfaceID &&
                              $0.opportunityID == opportunityID
                      }
                  ) {
            var record =
                pendingAcceptanceVerificationRecords[recordIndex]
            let unverifiedLength = max(
                0,
                record.acceptedTextLength -
                    record.confirmedTextLength -
                    record.reversedTextLength
            )
            if unverifiedLength == 0 {
                pendingAcceptanceVerificationRecords.remove(
                    at: recordIndex
                )
                continue
            }
            let confirmedDelta = min(
                remainingLength,
                unverifiedLength
            )
            record.confirmedTextLength += confirmedDelta
            remainingLength -= confirmedDelta
            let terminal =
                record.confirmedTextLength +
                    record.reversedTextLength ==
                    record.acceptedTextLength
            appendAcceptanceVerificationDecision(
                record: record,
                status: terminal ? "confirmed" : "partiallyConfirmed",
                terminal: terminal,
                deltaLength: confirmedDelta,
                proofSource: proofSource,
                proofRevisionId: proofRevisionId
            )
            if terminal {
                pendingAcceptanceVerificationRecords.remove(
                    at: recordIndex
                )
            } else {
                pendingAcceptanceVerificationRecords[recordIndex] =
                    record
            }
        }
    }

    mutating func reversePendingAcceptanceVerification(
        textLength: Int,
        surfaceID: String,
        opportunityID: AutocompleteOpportunityID,
        proofRevisionId: UInt64?
    ) {
        var remainingLength = max(0, textLength)
        while remainingLength > 0,
              let recordIndex =
                  pendingAcceptanceVerificationRecords.lastIndex(
                      where: {
                          $0.surfaceID == surfaceID &&
                              $0.opportunityID == opportunityID
                      }
                  ) {
            var record =
                pendingAcceptanceVerificationRecords[recordIndex]
            let unverifiedLength = max(
                0,
                record.acceptedTextLength -
                    record.confirmedTextLength -
                    record.reversedTextLength
            )
            if unverifiedLength == 0 {
                pendingAcceptanceVerificationRecords.remove(
                    at: recordIndex
                )
                continue
            }
            let reversedDelta = min(
                remainingLength,
                unverifiedLength
            )
            record.reversedTextLength += reversedDelta
            remainingLength -= reversedDelta
            let terminal =
                record.confirmedTextLength +
                    record.reversedTextLength ==
                    record.acceptedTextLength
            let terminalStatus = record.confirmedTextLength > 0
                ? "partiallyConfirmedThenReversed"
                : "reversed"
            appendAcceptanceVerificationDecision(
                record: record,
                status: terminal
                    ? terminalStatus
                    : "partiallyReversed",
                terminal: terminal,
                deltaLength: reversedDelta,
                proofSource: "typedBackwardDeletion",
                proofRevisionId: proofRevisionId
            )
            if terminal {
                pendingAcceptanceVerificationRecords.remove(
                    at: recordIndex
                )
            } else {
                pendingAcceptanceVerificationRecords[recordIndex] =
                    record
            }
        }
    }

    mutating func contradictPendingAcceptanceVerification(
        surfaceID: String,
        opportunityID: AutocompleteOpportunityID,
        proofSource: String,
        proofRevisionId: UInt64?
    ) {
        let contradicted = pendingAcceptanceVerificationRecords.filter {
            $0.surfaceID == surfaceID &&
                $0.opportunityID == opportunityID
        }
        pendingAcceptanceVerificationRecords.removeAll {
            $0.surfaceID == surfaceID &&
                $0.opportunityID == opportunityID
        }
        for record in contradicted {
            appendAcceptanceVerificationDecision(
                record: record,
                status: "contradicted",
                terminal: true,
                deltaLength: 0,
                proofSource: proofSource,
                proofRevisionId: proofRevisionId
            )
        }
    }

    private mutating func retireAcceptanceVerificationRecords(
        where shouldRetire: (AcceptanceVerificationRecord) -> Bool
    ) {
        let retired = pendingAcceptanceVerificationRecords.filter(
            shouldRetire
        )
        pendingAcceptanceVerificationRecords.removeAll(
            where: shouldRetire
        )
        for record in retired {
            appendAcceptanceVerificationDecision(
                record: record,
                status: "candidateRetiredBeforeHostProof",
                terminal: true,
                deltaLength: 0,
                proofSource: "candidateLifecycle",
                proofRevisionId: nil
            )
        }
    }

    public mutating func takeAcceptanceVerificationDecisions()
        -> [AutocompleteSessionDecision] {
        let decisions = pendingAcceptanceVerificationDecisions
        pendingAcceptanceVerificationDecisions.removeAll(
            keepingCapacity: true
        )
        return decisions
    }

    private func acceptanceVerificationLifecycleFields(
        _ record: AcceptanceVerificationRecord
    ) -> [String: String] {
        [
            "lifecycle.opportunityID":
                record.opportunityID.diagnosticDescription,
            "lifecycle.surfaceID": record.surfaceID,
            "lifecycle.displayID": String(record.displayID),
            "lifecycle.revisionId": String(record.revisionId),
            "lifecycle.acceptedUnitCount":
                String(record.acceptedUnitCount),
            "acceptedTextLength": String(record.acceptedTextLength),
            "confirmedTextLength":
                String(record.confirmedTextLength),
            "reversedTextLength":
                String(record.reversedTextLength),
        ]
    }

    private mutating func appendAcceptanceVerificationDecision(
        record: AcceptanceVerificationRecord,
        status: String,
        terminal: Bool,
        deltaLength: Int,
        proofSource: String,
        proofRevisionId: UInt64?
    ) {
        let resolvedLength =
            record.confirmedTextLength +
                record.reversedTextLength
        pendingAcceptanceVerificationDecisions.append(
            decision(
                "acceptance.verification",
                fields: acceptanceVerificationLifecycleFields(record)
                    .merging([
                        "verificationStatus": status,
                        "verificationTerminal": bool(terminal),
                        "verificationDeltaLength":
                            String(deltaLength),
                        "verificationRemainingLength":
                            String(
                                max(
                                    0,
                                    record.acceptedTextLength -
                                        resolvedLength
                                )
                            ),
                        "proofSource": proofSource,
                        "proofRevisionId":
                            proofRevisionId.map(String.init) ?? "nil",
                    ]) { current, _ in current }
            )
        )
        let maximumPendingDecisionCount = 24
        if pendingAcceptanceVerificationDecisions.count >
                maximumPendingDecisionCount {
            pendingAcceptanceVerificationDecisions.removeFirst(
                pendingAcceptanceVerificationDecisions.count -
                    maximumPendingDecisionCount
            )
        }
    }

    mutating func captureLifecycleTerminalTransition(
        from priorState: State,
        to nextState: State
    ) {
        guard case .active(let priorActive) = priorState else { return }
        if case .active(let nextActive) = nextState,
           nextActive.opportunityID == priorActive.opportunityID {
            return
        }
        retireAcceptanceVerificationRecords {
            $0.opportunityID == priorActive.opportunityID
        }

        let destination: String
        let outcome: String
        switch nextState {
        case .idle:
            destination = "idle"
            outcome = "retired"
        case .waitingInitial:
            destination = "waitingInitial"
            outcome = "superseded"
        case .hiddenInitial:
            destination = "hiddenInitial"
            outcome = "superseded"
        case .active:
            destination = "replacementActive"
            outcome = "superseded"
        }
        pendingLifecycleTerminalTransitions.append(LifecycleTerminalTransition(
            snapshotFields: authorizationDiagnosticFields(active: priorActive),
            defaultReason: "activeStateExitedTo\(destination.prefix(1).uppercased())\(destination.dropFirst())",
            defaultOutcome: outcome
        ))
        if pendingLifecycleTerminalTransitions.count > 4 {
            pendingLifecycleTerminalTransitions.removeFirst(
                pendingLifecycleTerminalTransitions.count - 4
            )
        }
    }

    public mutating func lifecycleDiagnosticDecisions(
        merging decisions: [AutocompleteSessionDecision]
    ) -> [AutocompleteSessionDecision] {
        guard !pendingLifecycleTerminalTransitions.isEmpty else { return decisions }
        let transitions = pendingLifecycleTerminalTransitions
        pendingLifecycleTerminalTransitions.removeAll(keepingCapacity: true)
        var resolved = decisions

        for transition in transitions {
            let opportunityID = transition.snapshotFields["candidate.opportunityID"]
            let matchingTerminalIndex = resolved.lastIndex { decision in
                guard decision.name == "candidate.terminal" else { return false }
                let decisionOpportunityID = decision.fields["candidate.opportunityID"]
                return decisionOpportunityID == nil || decisionOpportunityID == opportunityID
            }
            if let matchingTerminalIndex {
                let terminal = resolved[matchingTerminalIndex]
                resolved[matchingTerminalIndex] = AutocompleteSessionDecision(
                    name: terminal.name,
                    fields: terminal.fields.merging(transition.snapshotFields) {
                        terminalValue, _ in terminalValue
                    }
                )
                continue
            }

            let semanticDecision = resolved.last { decision in
                decision.fields["lifecycleOutcome"] != nil ||
                    [
                        "candidate.dropped",
                        "session.reset",
                        "surface.activeDropped",
                        "surface.typedInsertionCleared",
                    ].contains(decision.name)
            }
            let reason = semanticDecision?.fields["reason"] ??
                resolved.reversed().compactMap { $0.fields["reason"] }.first ??
                transition.defaultReason
            let outcome = semanticDecision?.fields["lifecycleOutcome"] ??
                transition.defaultOutcome
            resolved.append(AutocompleteSessionDecision(
                name: "candidate.terminal",
                fields: [
                    "reason": reason,
                    "lifecycleOutcome": outcome,
                    "terminalSource": "activeStateTransition",
                ].merging(transition.snapshotFields) { terminalValue, _ in terminalValue }
            ))
        }
        return resolved
    }
    #else
    public mutating func lifecycleDiagnosticDecisions(
        merging decisions: [AutocompleteSessionDecision]
    ) -> [AutocompleteSessionDecision] {
        decisions
    }
    #endif

    func displayAvailabilityFields(
        active: ActiveSuggestion,
        action: String,
        reason: String
    ) -> [String: String] {
        #if DEBUG
        var fields: [String: String] = [
            "inlineAvailability.policy": Self.inlineAvailabilityPolicyName,
            "inlineAvailability.action": action,
            "inlineAvailability.reason": reason,
            "candidate.chunk0Text": active.chunk0,
            "candidate.chunk0Length": String(active.chunk0.count),
            "candidate.chunk0InlinePrefix": normalizedChunk(active.chunk0) ?? "nil",
            "candidate.hasChunk1": bool(active.chunk1 != nil),
            "candidate.chunk0CanAnchorTopUp":
                bool(active.chunk0CanAnchorTopUp),
            "candidate.inFlightInitialID":
                active.inFlightInitial.map {
                    String($0.request.id)
                } ?? "nil",
            "candidate.inFlightTopUpID":
                active.inFlightTopUp.map {
                    String($0.request.id)
                } ?? "nil",
        ]
        #if DEBUG
        fields.merge(authorizationDiagnosticFields(active: active)) { current, _ in current }
        #endif
        if let chunk0Facts = active.chunk0Facts {
            fields["candidate.chunk0FactsSource"] = active.chunk0FactsSource.rawValue
            fields.merge(modelEvidenceFields(
                chunk0Facts.runtimeFacts,
                fieldPrefix: "modelEvidence.chunk0."
            )) { current, _ in current }
            fields.merge(scopedEvidenceFields(
                chunk0Facts,
                fieldPrefix: "scopedEvidence.chunk0."
            )) { current, _ in current }
        } else {
            fields["candidate.chunk0FactsSource"] = ModelChunkFactsSource.unavailable.rawValue
        }
        if let chunk1 = active.chunk1 {
            fields["candidate.chunk1Text"] = chunk1
            fields["candidate.chunk1Length"] = String(chunk1.count)
            fields["candidate.chunk1InlinePrefix"] = normalizedChunk(chunk1) ?? "nil"
            if let chunk1Facts = active.chunk1Facts {
                fields["candidate.chunk1FactsSource"] = (
                    active.chunk1FactsSource ?? .unavailable
                ).rawValue
                fields.merge(modelEvidenceFields(
                    chunk1Facts.runtimeFacts,
                    fieldPrefix: "modelEvidence.chunk1."
                )) { current, _ in current }
                fields.merge(scopedEvidenceFields(
                    chunk1Facts,
                    fieldPrefix: "scopedEvidence.chunk1."
                )) { current, _ in current }
            } else {
                fields["candidate.chunk1FactsSource"] = ModelChunkFactsSource.unavailable.rawValue
            }
        }
        return fields
        #else
        return [:]
        #endif
    }

    func authorizationDiagnosticFields(
        active: ActiveSuggestion
    ) -> [String: String] {
        #if DEBUG
        [
            "candidate.opportunityID":
                active.opportunityID.diagnosticDescription,
            "candidate.surfaceID": active.surfaceID,
            "candidate.originatingRequestID": String(active.originatingRequestID.value),
            "authorization.unitCount": String(active.authorizedUnitCount),
            "authorization.fullyConsumedUnitCount": String(
                active.fullyConsumedAuthorizedUnitCount
            ),
            "authorization.remainingTextLength": String(
                active.remainingAuthorizedCharacterCount
            ),
            "authorization.ledger": active.authorizationLedger.map { unit in
                let displayID = unit.authorization.displayID.map(String.init) ?? "nil"
                return [
                    String(unit.sourceIdentity.unitOrdinal),
                    unit.authorization.kind.rawValue,
                    displayID,
                    String(unit.consumedPrefix.count),
                    String(unit.originalText.count),
                ].joined(separator: ":")
            }.joined(separator: "|")
        ]
        #else
        [:]
        #endif
    }

    func opportunityStartedDecisions(
        active: ActiveSuggestion
    ) -> [AutocompleteSessionDecision] {
        #if DEBUG
        [
            decision(
                "candidate.opportunityStarted",
                fields: [
                    "lifecycleOutcome": "started",
                ].merging(
                    authorizationDiagnosticFields(active: active)
                ) { current, _ in current }
            ),
        ]
        #else
        []
        #endif
    }

    func rawChunkAvailabilityFields(
        text: String,
        facts: InferenceTokenDistributionFacts?,
        fieldPrefix: String,
        action: String,
        reason: String,
        quality: AutocompleteCandidateQualityEvaluation? = nil
    ) -> [String: String] {
        #if DEBUG
        var fields = [
            "inlineAvailability.policy": Self.inlineAvailabilityPolicyName,
            "inlineAvailability.action": action,
            "inlineAvailability.reason": reason,
            "candidate.rawText": text,
            "candidate.rawLength": String(text.count),
            "candidate.inlinePrefix": normalizedChunk(text) ?? "nil",
        ]
        if let facts {
            fields.merge(modelEvidenceFields(
                facts,
                fieldPrefix: fieldPrefix
            )) { current, _ in current }
        }
        if let quality {
            fields.merge(candidateQualityFields(quality)) { current, _ in current }
        }
        return fields
        #else
        return [:]
        #endif
    }

    func rawChunkAvailabilityFields(
        text: String,
        facts: AutocompleteScopedTokenEvidence?,
        fieldPrefix: String,
        action: String,
        reason: String,
        quality: AutocompleteCandidateQualityEvaluation? = nil
    ) -> [String: String] {
        #if DEBUG
        var fields = rawChunkAvailabilityFields(
            text: text,
            facts: facts?.runtimeFacts,
            fieldPrefix: fieldPrefix,
            action: action,
            reason: reason,
            quality: quality
        )
        if let facts {
            fields.merge(scopedEvidenceFields(
                facts,
                fieldPrefix: fieldPrefix.replacingOccurrences(
                    of: "modelEvidence.",
                    with: "scopedEvidence."
                )
            )) { current, _ in current }
        }
        return fields
        #else
        return [:]
        #endif
    }

    func candidateQualityFields(
        _ quality: AutocompleteCandidateQualityEvaluation
    ) -> [String: String] {
        #if DEBUG
        var fields: [String: String] = [
            "candidateQuality.policy": AutocompleteCandidateQualityPolicy.diagnosticPolicyName,
            "candidateQuality.action": quality.acceptedText == nil ? "reject" : "accept",
            "candidateQuality.reason": quality.rejectionReason?.rawValue ?? "accepted",
            "candidateQuality.originalText": quality.originalText,
            "candidateQuality.originalLength": String(quality.originalText.count),
            "candidateQuality.inlineText": quality.inlineText,
            "candidateQuality.inlineLength": String(quality.inlineText.count),
            "candidateQuality.evidenceAction": quality.evidence.action,
            "candidateQuality.evidenceReason": quality.evidence.reason,
            "candidateQuality.evidenceScopeAvailability":
                quality.evidenceScopeAvailability ?? "nil",
            "candidateQuality.exactVisibleTokenFactCount": String(
                quality.exactVisibleTokenFactCount
            ),
            "candidateQuality.exactHealingConstrainedTokenFactCount": String(
                quality.exactHealingConstrainedTokenFactCount
            ),
            "candidateQuality.contextPromptLength":
                quality.contextPromptLength.map(String.init) ?? "nil",
            "candidateQuality.contextDraftLength":
                quality.contextDraftLength.map(String.init) ?? "nil",
            "candidateQuality.preservedTokenFacts": bool(quality.preservesTokenFacts),
            "candidateQuality.safePrefixUTF8Count": String(
                quality.prefixAuthorization.safeUTF8Count
            ),
            "candidateQuality.absoluteSafePrefixUTF8Count": String(
                quality.prefixAuthorization.absoluteSafeUTF8Count
            ),
            "candidateQuality.currentUTF8Start": String(
                quality.prefixAuthorization.currentUTF8Range.lowerBound
            ),
            "candidateQuality.currentUTF8End": String(
                quality.prefixAuthorization.currentUTF8Range.upperBound
            ),
            "candidateQuality.logicalContinuationUTF8Count": String(
                quality.prefixAuthorization.logicalContinuationUTF8Count
            ),
        ]
        switch quality.prefixAuthorization.limit {
        case .openRisk(let rule, let unsafeRange):
            fields["candidateQuality.prefixLimit"] = "openRisk"
            fields["candidateQuality.prefixLimitRule"] =
                rule.rawValue
            fields["candidateQuality.unsafeUTF8Start"] =
                String(unsafeRange.lowerBound)
            fields["candidateQuality.unsafeUTF8End"] =
                String(unsafeRange.upperBound)
            fields["candidateQuality.unsafeUTF8RangeScope"] =
                "logicalContinuationAbsolute"
        case .tainted(let reason, let unsafeRange):
            fields["candidateQuality.prefixLimit"] = "tainted"
            fields["candidateQuality.prefixLimitRule"] =
                reason.rawValue
            fields["candidateQuality.unsafeUTF8Start"] =
                String(unsafeRange.lowerBound)
            fields["candidateQuality.unsafeUTF8End"] =
                String(unsafeRange.upperBound)
            fields["candidateQuality.unsafeUTF8RangeScope"] =
                "logicalContinuationAbsolute"
        case nil:
            fields["candidateQuality.prefixLimit"] = "none"
        }
        if let acceptedText = quality.acceptedText {
            fields["candidateQuality.acceptedText"] = acceptedText
            fields["candidateQuality.acceptedLength"] = String(acceptedText.count)
        }
        return fields
        #else
        return [:]
        #endif
    }

    func modelEvidenceFields(
        _ facts: InferenceTokenDistributionFacts,
        fieldPrefix: String
    ) -> [String: String] {
        #if DEBUG
        tokenDistributionFields(facts, fieldPrefix: fieldPrefix)
        #else
        [:]
        #endif
    }

    func scopedEvidenceFields(
        _ evidence: AutocompleteScopedTokenEvidence,
        fieldPrefix: String
    ) -> [String: String] {
        #if DEBUG
        let summary = evidence.distributionSummary
        return [
            "\(fieldPrefix)availability": evidence.availability.rawValue,
            "\(fieldPrefix)visibleTokenFactCount": String(evidence.visibleTokenFacts.count),
            "\(fieldPrefix)rawValidVocabularyMeanTokenProbability": modelFactText(
                summary?.rawValidVocabularyMeanTokenProbability
            ),
            "\(fieldPrefix)rawValidVocabularyPivotTokenProbability": modelFactText(
                summary?.rawValidVocabularyPivotTokenProbability
            ),
            "\(fieldPrefix)rawValidVocabularyMinimumTokenProbability": modelFactText(
                summary?.rawValidVocabularyMinimumTokenProbability
            ),
            "\(fieldPrefix)rawValidVocabularyMeanEntropyNats": modelFactText(
                summary?.rawValidVocabularyMeanEntropyNats
            ),
            "\(fieldPrefix)rawValidVocabularyPivotEntropyNats": modelFactText(
                summary?.rawValidVocabularyPivotEntropyNats
            ),
            "\(fieldPrefix)rawValidVocabularyMaximumEntropyNats": modelFactText(
                summary?.rawValidVocabularyMaximumEntropyNats
            ),
            "\(fieldPrefix)healingConstrainedFactCount": summary.map {
                String($0.visibleHealingConstrainedTokenCount)
            } ?? "nil",
            "\(fieldPrefix)evidenceCount": summary.map { String($0.evidenceCount) } ?? "nil",
        ]
        #else
        return [:]
        #endif
    }

    func tokenDistributionFields(
        _ facts: InferenceTokenDistributionFacts,
        fieldPrefix: String
    ) -> [String: String] {
        #if DEBUG
        [
            "\(fieldPrefix)selectionMethod": facts.selectionMethod.rawValue,
            "\(fieldPrefix)rawValidVocabularyMeanTokenProbability": modelFactText(
                facts.rawValidVocabularyMeanTokenProbability
            ),
            "\(fieldPrefix)rawValidVocabularyMeanTokenLogProbability": modelFactText(
                facts.rawValidVocabularyMeanTokenLogProbability
            ),
            "\(fieldPrefix)rawValidVocabularyPivotTokenProbability": modelFactText(
                facts.rawValidVocabularyPivotTokenProbability
            ),
            "\(fieldPrefix)rawValidVocabularyMinimumTokenProbability": modelFactText(
                facts.rawValidVocabularyMinimumTokenProbability
            ),
            "\(fieldPrefix)rawValidVocabularyMeanEntropyNats": modelFactText(
                facts.rawValidVocabularyMeanEntropyNats
            ),
            "\(fieldPrefix)rawValidVocabularyPivotEntropyNats": modelFactText(
                facts.rawValidVocabularyPivotEntropyNats
            ),
            "\(fieldPrefix)rawValidVocabularyMaximumEntropyNats": modelFactText(
                facts.rawValidVocabularyMaximumEntropyNats
            ),
            "\(fieldPrefix)rawValidVocabularyMaximumSelectedTokenRank": facts
                .rawValidVocabularyMaximumSelectedTokenRank.map(String.init) ?? "nil",
            "\(fieldPrefix)rawValidVocabularyMeanTop1ToTop2LogitMargin": modelFactText(
                facts.rawValidVocabularyMeanTop1ToTop2LogitMargin
            ),
            "\(fieldPrefix)rawValidVocabularyPivotTop1ToTop2LogitMargin": modelFactText(
                facts.rawValidVocabularyPivotTop1ToTop2LogitMargin
            ),
            "\(fieldPrefix)healingCompatibleMeanRawProbabilityMass": modelFactText(
                facts.healingCompatibleMeanRawProbabilityMass
            ),
            "\(fieldPrefix)healingCompatiblePivotRawProbabilityMass": modelFactText(
                facts.healingCompatiblePivotRawProbabilityMass
            ),
            "\(fieldPrefix)selectionDomainMeanTokenProbability": modelFactText(
                facts.selectionDomainMeanTokenProbability
            ),
            "\(fieldPrefix)rawModelMeanNonTokenOutputProbabilityMass": modelFactText(
                facts.rawModelMeanNonTokenOutputProbabilityMass
            ),
            "\(fieldPrefix)rawModelMeanPadTokenProbability": modelFactText(
                facts.rawModelMeanPadTokenProbability
            ),
            "\(fieldPrefix)generationVocabularyMaskWasAppliedToAllSamples": bool(
                facts.generationVocabularyMaskWasAppliedToAllSamples
            ),
            "\(fieldPrefix)generationVocabularyFailureCount": String(
                facts.generationVocabularyFailureCount
            ),
            "\(fieldPrefix)modelOutputVocabularySize": facts.modelOutputVocabularySize
                .map(String.init) ?? "nil",
            "\(fieldPrefix)validGenerationVocabularySize": facts
                .validGenerationVocabularySize.map(String.init) ?? "nil",
            "\(fieldPrefix)excludedPadTokenId": facts.excludedPadTokenId
                .map(String.init) ?? "nil",
            "\(fieldPrefix)generatedTokenCount": String(facts.generatedTokenCount),
            "\(fieldPrefix)sampledTokenCount": String(facts.sampledTokenCount),
            "\(fieldPrefix)healingSkippedTokenCount": String(facts.healingSkippedTokenCount),
            "\(fieldPrefix)healingVisibleConstrainedTokenCount": String(facts.healingVisibleConstrainedTokenCount),
            "\(fieldPrefix)requestedVisibleTokenBudget": facts.requestedVisibleTokenBudget
                .map(String.init) ?? "nil",
            "\(fieldPrefix)replayHeadroomTokenLimit": String(
                facts.replayHeadroomTokenLimit
            ),
            "\(fieldPrefix)nonReplaySampledTokenCount": String(
                facts.nonReplaySampledTokenCount
            ),
            "\(fieldPrefix)returnedVisibleTokenCount": String(
                facts.returnedVisibleTokenCount
            ),
            "\(fieldPrefix)generationTermination": facts.generationTermination?.rawValue ?? "nil",
            "\(fieldPrefix)visibleTokenFactCount": String(facts.visibleTokenFacts.count),
        ]
        #else
        [:]
        #endif
    }

    func modelFactText(_ value: Float?) -> String {
        value.map { String($0) } ?? "nil"
    }

    func decision(
        _ name: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) -> AutocompleteSessionDecision {
        #if DEBUG
        AutocompleteSessionDecision(name: name, fields: fields())
        #else
        AutocompleteSessionDecision(name: name)
        #endif
    }

    func idleNonEmptyDraftFullContextFields(
        surface: SuggestionSurfaceState,
        reason: String
    ) -> [String: String] {
        idleNonEmptyDraftReadScopeFields(
            surface: surface,
            reason: reason,
            policy: "idleNonEmptyDraftNeedsFullContext"
        )
    }

    func idleNonEmptyDraftReadScopeFields(
        surface: SuggestionSurfaceState,
        reason: String,
        policy: String
    ) -> [String: String] {
        let currentProof = currentSurfaceProof
        return [
            "reason": reason,
            "policy": policy,
            "state": stateDiagnosticName,
            "surfaceID": surface.surfaceID,
            "revisionId": String(surface.revisionId),
            "draftLength": String(surface.draft.count),
            "hasCurrentSurfaceProof": bool(currentProof != nil),
            "currentSurfaceID": currentProof?.surfaceID ?? "nil",
            "currentRevisionId": currentProof.map { String($0.revisionId) } ?? "nil",
            "currentDraftLength": currentProof.map { String($0.draft.count) } ?? "nil",
        ]
    }

    var stateDiagnosticName: String {
        switch state {
        case .idle:
            return "idle"
        case .waitingInitial:
            return "waitingInitial"
        case .hiddenInitial:
            return "hiddenInitial"
        case .active:
            return "active"
        }
    }

    func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }
}
