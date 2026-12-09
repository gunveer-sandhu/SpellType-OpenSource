import CoreGraphics
import Foundation
import SpellTypeAutoComplete
import SpellTypeDiagnostics
import SpellTypeInferenceContracts
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

enum RuntimePipelineDiagnostics {
    static let subsystem = "runtimePipeline"

    static var isEnabled: Bool {
        #if DEBUG
        DevelopmentDiagnostics.shared.isRecordingEnabled()
        #else
        false
        #endif
    }

    static func record(
        _ name: String,
        appBundleId: String? = nil,
        traceId: String? = nil,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: name,
            subsystem: subsystem,
            traceId: traceId,
            appBundleId: appBundleId,
            fields: fields()
        ))
        #else
        _ = name
        _ = appBundleId
        _ = traceId
        #endif
    }

    static var currentTraceId: String? {
        #if DEBUG
        DevelopmentDiagnosticTrace.currentTraceId
        #else
        nil
        #endif
    }

    static func nextTraceId(prefix: String) -> String? {
        #if DEBUG
        guard isEnabled else { return nil }
        return DevelopmentDiagnostics.shared.nextTraceId(prefix: prefix)
        #else
        _ = prefix
        return nil
        #endif
    }

    @MainActor
    static func withCurrentTrace<T>(
        _ traceId: String?,
        operation: () async -> T
    ) async -> T {
        #if DEBUG
        guard let traceId else { return await operation() }
        return await DevelopmentDiagnosticTrace.$currentTraceId.withValue(traceId) {
            await operation()
        }
        #else
        _ = traceId
        return await operation()
        #endif
    }

    static func beginSpan(
        _ name: String,
        appBundleId: String? = nil,
        traceId: String? = nil,
        budgetMs: Double? = nil,
        fields: @autoclosure () -> [String: String] = [:]
    ) -> DevelopmentDiagnosticSpan {
        #if DEBUG
        guard isEnabled else {
            return DevelopmentDiagnostics.shared.beginSpan(name, subsystem: subsystem)
        }
        return DevelopmentDiagnostics.shared.beginSpan(
            name,
            subsystem: subsystem,
            traceId: traceId,
            appBundleId: appBundleId,
            budgetMs: budgetMs,
            fields: fields()
        )
        #else
        _ = name
        _ = appBundleId
        _ = traceId
        _ = budgetMs
        return DevelopmentDiagnostics.shared.beginSpan(name, subsystem: subsystem)
        #endif
    }

    static func eventFields(_ event: KeystrokeEvent) -> [String: String] {
        var fields: [String: String] = [
            "eventType": eventType(event),
            "affectsTextEntry": bool(event.affectsTextEntry),
            "isAutorepeat": bool(event.isAutorepeat),
            "keyCode": String(event.keyCode),
            "modifiersRawValue": String(event.modifiers.rawValue),
        ]
        if let characters = event.characters {
            fields["characters"] = text(characters)
        }
        if let targetProcessIdentifier = event.targetProcessIdentifier {
            fields["targetPid"] = String(targetProcessIdentifier)
        }
        return fields
    }

    static func surfaceFields(_ surface: SuggestionSurfaceState) -> [String: String] {
        var fields: [String: String] = [
            "surfaceID": surface.surfaceID,
            "revisionId": String(surface.revisionId),
            "draftLength": String(surface.draft.count),
            "hasPlacement": bool(surface.placement != nil),
            "placementReadiness": surface.placementReadiness.diagnosticDescription,
            "canInject": bool(surface.canInject),
            "proofKind": surface.proofKind.rawValue,
        ]
        if let projectionBaseDraft = surface.projectionBaseDraft {
            fields["projectionBaseDraftLength"] = String(projectionBaseDraft.count)
        }
        if let placement = surface.placement {
            fields["remainingInlineWidth"] = format(placement.remainingInlineWidth)
            fields["lineHeight"] = placement.lineHeight.map(format) ?? "nil"
            fields["fontName"] = placement.fontName ?? "nil"
            fields["fontSize"] = placement.fontSize.map(format) ?? "nil"
            fields["composeFrame"] = rectDescription(placement.composeFrame)
            fields["caretRect"] = rectDescription(placement.caretRect)
        }
        return fields
    }

    static func writingFields(_ contract: WritingAutocompleteContract) -> [String: String] {
        [
            "surfaceID": contract.surfaceID,
            "revisionId": String(contract.revisionId),
            "promptLength": String(contract.prompt.count),
            "promptContextFrameID": contract.promptContextFrameID ?? "nil",
            "promptUserDraftLength": String(contract.promptUserDraft.count),
            "userDraftLength": String(contract.userDraft.count),
        ]
    }

    static func modelRequestFields(_ request: AutocompleteModelRequest) -> [String: String] {
        [
            "requestID": String(request.id),
            "surfaceID": request.surfaceID,
            "revisionId": String(request.revisionId),
            "promptLength": String(request.prompt.count),
            "maxTokens": String(request.maxTokens),
            "decodingStrategy": request.generationPolicy.decodingStrategy.rawValue,
        ]
    }

    #if DEBUG
    static func authoritativeModelExecutionFields(
        _ request: AutocompleteModelRequest
    ) -> [String: String] {
        modelRequestFields(request)
            .merging([
                "prompt": text(request.prompt),
                "promptSource": "executorInput",
            ]) { existing, _ in existing }
    }
    #endif

    static func tokenDistributionFields(_ facts: InferenceTokenDistributionFacts?) -> [String: String] {
        [
            "selectionMethod": facts?.selectionMethod.rawValue ?? "nil",
            "rawValidVocabularyMeanTokenProbability": facts?
                .rawValidVocabularyMeanTokenProbability.map { String($0) } ?? "nil",
            "rawValidVocabularyMeanTokenLogProbability": facts?
                .rawValidVocabularyMeanTokenLogProbability.map { String($0) } ?? "nil",
            "rawValidVocabularyPivotTokenProbability": facts?
                .rawValidVocabularyPivotTokenProbability.map { String($0) } ?? "nil",
            "rawValidVocabularyMinimumTokenProbability": facts?
                .rawValidVocabularyMinimumTokenProbability.map { String($0) } ?? "nil",
            "rawValidVocabularyMeanEntropyNats": facts?
                .rawValidVocabularyMeanEntropyNats.map { String($0) } ?? "nil",
            "rawValidVocabularyPivotEntropyNats": facts?
                .rawValidVocabularyPivotEntropyNats.map { String($0) } ?? "nil",
            "rawValidVocabularyMaximumEntropyNats": facts?
                .rawValidVocabularyMaximumEntropyNats.map { String($0) } ?? "nil",
            "rawValidVocabularyMaximumSelectedTokenRank": facts?
                .rawValidVocabularyMaximumSelectedTokenRank.map { String($0) } ?? "nil",
            "rawValidVocabularyMeanTop1ToTop2LogitMargin": facts?
                .rawValidVocabularyMeanTop1ToTop2LogitMargin.map { String($0) } ?? "nil",
            "rawValidVocabularyPivotTop1ToTop2LogitMargin": facts?
                .rawValidVocabularyPivotTop1ToTop2LogitMargin.map { String($0) } ?? "nil",
            "healingCompatibleMeanRawProbabilityMass": facts?
                .healingCompatibleMeanRawProbabilityMass.map { String($0) } ?? "nil",
            "healingCompatiblePivotRawProbabilityMass": facts?
                .healingCompatiblePivotRawProbabilityMass.map { String($0) } ?? "nil",
            "selectionDomainMeanTokenProbability": facts?
                .selectionDomainMeanTokenProbability.map { String($0) } ?? "nil",
            "rawModelMeanNonTokenOutputProbabilityMass": facts?
                .rawModelMeanNonTokenOutputProbabilityMass.map { String($0) } ?? "nil",
            "rawModelMeanPadTokenProbability": facts?
                .rawModelMeanPadTokenProbability.map { String($0) } ?? "nil",
            "generationVocabularyMaskWasAppliedToAllSamples": facts.map {
                bool($0.generationVocabularyMaskWasAppliedToAllSamples)
            } ?? "nil",
            "generationVocabularyFailureCount": facts.map {
                String($0.generationVocabularyFailureCount)
            } ?? "nil",
            "modelOutputVocabularySize": facts?.modelOutputVocabularySize
                .map(String.init) ?? "nil",
            "validGenerationVocabularySize": facts?.validGenerationVocabularySize
                .map(String.init) ?? "nil",
            "excludedPadTokenId": facts?.excludedPadTokenId.map(String.init) ?? "nil",
            "generatedTokenCount": facts.map { String($0.generatedTokenCount) } ?? "nil",
            "sampledTokenCount": facts.map { String($0.sampledTokenCount) } ?? "nil",
            "healingSkippedTokenCount": facts.map { String($0.healingSkippedTokenCount) } ?? "nil",
            "healingVisibleConstrainedTokenCount": facts.map {
                String($0.healingVisibleConstrainedTokenCount)
            } ?? "nil",
            "requestedVisibleTokenBudget": facts?.requestedVisibleTokenBudget.map(String.init) ?? "nil",
            "replayHeadroomTokenLimit": facts.map { String($0.replayHeadroomTokenLimit) } ?? "nil",
            "nonReplaySampledTokenCount": facts.map {
                String($0.nonReplaySampledTokenCount)
            } ?? "nil",
            "returnedVisibleTokenCount": facts.map { String($0.returnedVisibleTokenCount) } ?? "nil",
            "generationTermination": facts?.generationTermination?.rawValue ?? "nil",
            "visibleTokenFactCount": facts.map { String($0.visibleTokenFacts.count) } ?? "nil",
        ]
    }

    static func displayPlanFields(_ displayPlan: SuggestionDisplayPlan) -> [String: String] {
        [
            "displayID": String(displayPlan.displayID),
            "surfaceID": displayPlan.surfaceID,
            "revisionId": String(displayPlan.revisionId),
            "expectedDraftLength": String(displayPlan.expectedDraft.count),
            "suggestionLength": String(displayPlan.suggestionText.count),
            "suggestionText": text(displayPlan.suggestionText),
            "acceptanceUnitCount": String(displayPlan.acceptanceUnits.count),
            "requiredInlineWidth": format(displayPlan.requiredInlineWidth),
            "firstAcceptanceUnit": text(displayPlan.acceptanceUnits.first ?? ""),
            "acceptanceUnits": textCollection(displayPlan.acceptanceUnits),
        ]
    }

    static func prefixed(_ fields: [String: String], prefix: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: fields.map { entry in
            ("\(prefix).\(entry.key)", entry.value)
        })
    }

    static func writingSurfaceHandoffFields(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        prefixed(writingFields(writing), prefix: "writing")
            .merging(prefixed(surfaceFields(surface), prefix: "surface")) { existing, _ in existing }
            .merging([
                "handoff.surfaceIDMatches": bool(writing.surfaceID == surface.surfaceID),
                "handoff.revisionIdMatches": bool(writing.revisionId == surface.revisionId),
                "handoff.userDraftMatchesSurface": bool(
                    SuggestionTextBytes.equals(
                        writing.userDraft,
                        surface.draft
                    )
                ),
                "handoff.hasPlacement": bool(surface.placement != nil),
                "handoff.canInject": bool(surface.canInject),
                "handoff.readyForAutocomplete": bool(
                    writing.surfaceID == surface.surfaceID &&
                    writing.revisionId == surface.revisionId &&
                    SuggestionTextBytes.equals(
                        writing.userDraft,
                        surface.draft
                    ) &&
                    surface.placement != nil &&
                    surface.canInject
                ),
            ]) { existing, _ in existing }
    }

    static func displaySurfaceHandoffFields(
        displayPlan: SuggestionDisplayPlan,
        surface: SuggestionSurfaceState,
        renderPreflight: SuggestionRenderPreflight? = nil
    ) -> [String: String] {
        return prefixed(displayPlanFields(displayPlan), prefix: "display")
            .merging(prefixed(surfaceFields(surface), prefix: "surface")) { existing, _ in existing }
            .merging([
                "handoff.surfaceIDMatches": bool(displayPlan.surfaceID == surface.surfaceID),
                "handoff.revisionIdMatches": bool(displayPlan.revisionId == surface.revisionId),
                "handoff.expectedDraftMatches": bool(
                    SuggestionTextBytes.equals(
                        displayPlan.expectedDraft,
                        surface.draft
                    )
                ),
                "handoff.hasPlacement": bool(surface.placement != nil),
                "handoff.canInject": bool(surface.canInject),
                "handoff.renderPreflightEvaluated": bool(renderPreflight != nil),
                "handoff.renderPreflightReady": renderPreflight.map { bool($0 == .ready) } ?? "notEvaluated",
                "handoff.renderPreflightReason": renderPreflightReason(renderPreflight),
            ]) { existing, _ in existing }
    }

    static func renderPreflightReason(_ preflight: SuggestionRenderPreflight?) -> String {
        guard let preflight else { return "notEvaluated" }
        switch preflight {
        case .ready:
            return "ready"
        case .rejected(let reason):
            return reason.rawValue
        }
    }

    #if DEBUG
    static func revealKind(hasVisibleRenderedDisplay: Bool) -> String {
        hasVisibleRenderedDisplay ? "continuationUpdate" : "initialReveal"
    }

    static func revealCause(
        decisions: [AutocompleteSessionDecision]
    ) -> String {
        if decisions.contains(where: { $0.name == "display.visiblePrefixExtended" }) {
            return "evidenceAppend"
        }
        return decisions.contains { decision in
            decision.name == "display.revealProvenance" &&
                decision.fields["revealCause"] == "tabContinuation"
        } ? "tabContinuation" : "requestTrace"
    }

    static func displayDecisionFields(
        decisions: [AutocompleteSessionDecision]
    ) -> [String: String] {
        var fields: [String: String] = [
            "behavior.generationPolicy": AutocompleteBehaviorSchema.generationPolicy,
            "behavior.evidenceSchema": InferenceEvidenceSchema.currentVersion,
            "behavior.authorizationPolicy": AutocompleteBehaviorSchema.authorization,
            "behavior.visiblePolicy": AutocompleteBehaviorSchema.visiblePolicy,
        ]
        for decision in decisions {
            if let opportunityID = decision.fields["candidate.opportunityID"] {
                fields["lifecycle.opportunityID"] = opportunityID
            }
            for key in [
                "candidate.originatingRequestID",
                "authorization.unitCount",
                "authorization.fullyConsumedUnitCount",
                "authorization.remainingTextLength",
                "authorization.ledger",
            ] {
                if let value = decision.fields[key] {
                    fields[key] = value
                }
            }
            if decision.name == "candidate.opportunityStarted" {
                fields["lifecycle.opportunityEvent"] = "started"
            }
            switch decision.name {
            case "display.fitted":
                for key in [
                    "fitStopReason",
                    "acceptanceUnitCount",
                ] {
                    if let value = decision.fields[key] {
                        fields["autocomplete.\(key)"] = value
                    }
                }

            case "display.visiblePrefixExtended":
                fields["autocomplete.visiblePrefixExtended"] = "true"
                for key in [
                    "priorAcceptanceUnitCount",
                    "newAcceptanceUnitCount",
                    "appendedAcceptanceUnitCount",
                    "prefixPreserved",
                ] {
                    if let value = decision.fields[key] {
                        fields["autocomplete.extension.\(key)"] = value
                    }
                }

            default:
                continue
            }
        }
        return fields
    }
    #else
    static func displayDecisionFields(
        decisions: [AutocompleteSessionDecision]
    ) -> [String: String] {
        _ = decisions
        return [:]
    }
    #endif

    static func displayUpdateDescription(_ display: AutocompleteDisplayUpdate) -> String {
        switch display {
        case .unchanged:
            return "unchanged"
        case .clear:
            return "clear"
        case .show:
            return "show"
        }
    }

    static func modelOutcomeDescription(_ outcome: AutocompleteModelExecutionOutcome) -> String {
        switch outcome {
        case .chunk:
            return "chunk"
        case .failed(let reason):
            return "failed:\(reason)"
        case .cancelled:
            return "cancelled"
        }
    }

    static func sessionDecisionFields(_ decisions: [AutocompleteSessionDecision]) -> [String: String] {
        var fields: [String: String] = [
            "decisionCount": String(decisions.count),
            "behavior.generationPolicy": AutocompleteBehaviorSchema.generationPolicy,
            "behavior.evidenceSchema": InferenceEvidenceSchema.currentVersion,
            "behavior.authorizationPolicy": AutocompleteBehaviorSchema.authorization,
            "behavior.visiblePolicy": AutocompleteBehaviorSchema.visiblePolicy,
        ]
        for (index, decision) in decisions.enumerated() {
            let prefix = "decision\(index)"
            fields["\(prefix).name"] = decision.name
            for (key, value) in decision.fields {
                fields["\(prefix).\(key)"] = diagnosticValue(key: key, value: value)
            }
        }
        if let blocker = primaryBlocker(in: decisions) {
            fields["primaryBlocker.layer"] = blocker.layer
            fields["primaryBlocker.reason"] = blocker.reason
            fields["primaryBlocker.decisionName"] = blocker.decisionName
            fields["primaryBlocker.decisionIndex"] = String(blocker.decisionIndex)
        }
        return fields
    }

    private struct PrimaryBlocker {
        let layer: String
        let reason: String
        let decisionName: String
        let decisionIndex: Int
    }

    private static func primaryBlocker(
        in decisions: [AutocompleteSessionDecision]
    ) -> PrimaryBlocker? {
        for (index, decision) in Array(decisions.enumerated()).reversed()
            where decision.name == "display.inlineUnavailable" {
            if let blocker = policyBlocker(in: decision, index: index) {
                return blocker
            }
        }
        for (index, decision) in Array(decisions.enumerated()).reversed() {
            if let blocker = policyBlocker(in: decision, index: index) {
                return blocker
            }
        }
        for (index, decision) in Array(decisions.enumerated()).reversed() {
            guard let reason = sanitizedBlockerReason(decision.fields["reason"]),
                  isGenericBlockerDecision(decision.name, reason: reason)
            else {
                continue
            }
            return PrimaryBlocker(
                layer: genericBlockerLayer(for: decision.name),
                reason: reason,
                decisionName: decision.name,
                decisionIndex: index
            )
        }
        return nil
    }

    private static func policyBlocker(
        in decision: AutocompleteSessionDecision,
        index: Int
    ) -> PrimaryBlocker? {
        if let reason = sanitizedBlockerReason(decision.fields["candidateQuality.reason"]),
           isBlockingAction(decision.fields["candidateQuality.action"], acceptedActions: ["accept"]),
           reason != "accepted" {
            return PrimaryBlocker(
                layer: "candidateQuality",
                reason: reason,
                decisionName: decision.name,
                decisionIndex: index
            )
        }
        if let reason = sanitizedBlockerReason(decision.fields["inlineAvailability.reason"]),
           isBlockingAction(decision.fields["inlineAvailability.action"], acceptedActions: ["show"]) {
            return PrimaryBlocker(
                layer: "inlineAvailability",
                reason: reason,
                decisionName: decision.name,
                decisionIndex: index
            )
        }
        return nil
    }

    private static func isGenericBlockerDecision(_ name: String, reason: String) -> Bool {
        if name == "candidate.dropped" {
            return reason == "hiddenInitialDivergedOnSurfaceRefresh"
        }
        return name == "display.renderRejected" ||
            name == "display.cleared" ||
            name == "session.surfaceProofUnavailable" ||
            name == "session.invalidWritingContract" ||
            name == "session.unsupportedKeystrokeProjection" ||
            name == "writingContract.invalid" ||
            name == "model.initialRequestRejected" ||
            name == "model.initialRequestSuppressed" ||
            name == "model.initialRequestCancelled" ||
            name == "model.initialChunkDropped" ||
            name == "model.topUpDropped" ||
            name == "surface.waitingInitialDropped" ||
            name == "surface.hiddenInitialDropped"
    }

    private static func genericBlockerLayer(for decisionName: String) -> String {
        if decisionName.hasPrefix("display.") {
            return "display"
        }
        if decisionName.hasPrefix("candidate.") {
            return "candidate"
        }
        if decisionName.hasPrefix("surface.") {
            return "surface"
        }
        if decisionName.hasPrefix("writingContract.") {
            return "writingContract"
        }
        if decisionName.hasPrefix("model.") {
            return "model"
        }
        return "session"
    }

    private static func sanitizedBlockerReason(_ reason: String?) -> String? {
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reason.isEmpty,
              reason != "nil"
        else {
            return nil
        }
        return reason
    }

    private static func isBlockingAction(
        _ action: String?,
        acceptedActions: Set<String>
    ) -> Bool {
        guard let action = sanitizedBlockerReason(action) else { return true }
        return !acceptedActions.contains(action)
    }

    static func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }

    static func text(_ text: String) -> String {
        text
    }

    static func textCollection(_ values: [String]) -> String {
        return text(values.joined(separator: "\u{1f}"))
    }

    static func diagnosticValue(key: String, value: String) -> String {
        let normalizedKey = key.lowercased()
        if isCompactFactKey(normalizedKey) {
            return value
        }
        if isUserSourceTextKey(normalizedKey) {
            return textLengthSummary(value)
        }
        return text(value)
    }

    private static func isUserSourceTextKey(_ key: String) -> Bool {
        let component = lastKeyComponent(key)
        return component == "prompt" ||
            component.hasSuffix("prompt") ||
            component == "draft" ||
            component.hasSuffix("draft") ||
            component == "usercontext" ||
            component.hasSuffix("usercontext") ||
            component == "rawtext" ||
            component.hasSuffix("rawtext")
    }

    private static func textLengthSummary(_ value: String) -> String {
        "[text length=\(value.count) redacted=true]"
    }

    private static func isCompactFactKey(_ key: String) -> Bool {
        let component = lastKeyComponent(key)
        if isCompactEnumFactComponent(component) {
            return true
        }
        if isCompactTextValueKey(key) {
            return false
        }
        return isIdentifierFactKey(key) ||
            key.contains("count") ||
            key.contains("length") ||
            key.contains("duration") ||
            key.contains("latency") ||
            key.contains("budget") ||
            key.contains("probability") ||
            key.contains("logit") ||
            key.contains("vocabulary") ||
            key.contains("entropy") ||
            key.contains("rank") ||
            key.contains("margin") ||
            key.contains("token") ||
            key.contains("cache")
    }

    private static func isCompactEnumFactComponent(_ component: String) -> Bool {
        component == "reason" ||
            component.hasSuffix("reason") ||
            component == "action" ||
            component.hasSuffix("action") ||
            component == "status" ||
            component.hasSuffix("status") ||
            component == "outcome" ||
            component.hasSuffix("outcome") ||
            component == "mode" ||
            component.hasSuffix("mode") ||
            component == "policy" ||
            component.hasSuffix("policy") ||
            component == "kind" ||
            component.hasSuffix("kind") ||
            component == "source" ||
            component.hasSuffix("source") ||
            component == "state" ||
            component.hasSuffix("state")
    }

    private static func isCompactTextValueKey(_ key: String) -> Bool {
        let component = lastKeyComponent(key)
        return component.hasSuffix("text") ||
            component.hasSuffix("prefix") ||
            component.hasSuffix("draft") ||
            component == "context" ||
            component.hasSuffix("context")
    }

    private static func isIdentifierFactKey(_ key: String) -> Bool {
        let component = lastKeyComponent(key)
        return key == "id" ||
            component == "id" ||
            component.hasSuffix("id") ||
            component.hasSuffix("identifier")
    }

    private static func lastKeyComponent(_ key: String) -> String {
        key.split(separator: ".").last.map(String.init) ?? key
    }

    static func format(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }

    static func rectDescription(_ rect: CGRect) -> String {
        [
            format(rect.origin.x),
            format(rect.origin.y),
            format(rect.size.width),
            format(rect.size.height),
        ].joined(separator: ",")
    }

    private static func eventType(_ event: KeystrokeEvent) -> String {
        switch event.type {
        case .character:
            return "character"
        case .backspace:
            return "backspace"
        case .enter:
            return "enter"
        case .tab:
            return "tab"
        case .escape:
            return "escape"
        case .navigation:
            return "navigation"
        case .modifier:
            return "modifier"
        case .systemKey:
            return "systemKey"
        }
    }

    static func displayRenderLifecycleOutcome(
        _ reason: SuggestionRenderRejectionReason
    ) -> String {
        switch AutocompleteRenderRejectionPolicy.recovery(for: reason) {
        case .surfaceSettling:
            return "surfaceSettling"
        case .requiresRefit:
            return "refitRequired"
        case .definitiveContradiction:
            break
        }
        switch reason {
        case .expectedDraftMismatch:
            return "contradiction"
        case .surfaceIDMismatch,
             .revisionMismatch,
             .supersededRenderClearedPriorDisplay,
             .inputReplayRequiredClear:
            return "superseded"
        case .missingPlacement,
             .cannotInject,
             .surfaceReadMissing,
             .renderProofRejected,
             .invalidRenderedSurfaceProof:
            return "proofFailure"
        case .renderRejected, .overlayRejected:
            return "rendererFailure"
        case .renderProof:
            return "contradiction"
        }
    }

    static func interactionDescription(_ interaction: SuggestionInteraction?) -> String {
        guard let interaction else { return "none" }
        switch interaction {
        case .displayRendered:
            return "displayRendered"
        case .displayRenderRejected:
            return "displayRenderRejected"
        case .displayPlacementChanged:
            return "displayPlacementChanged"
        case .acceptedRenderedPrefix:
            return "acceptedRenderedPrefix"
        case .surfaceTextChanged:
            return "surfaceTextChanged"
        case .dismiss:
            return "dismiss"
        case .keystroke:
            return "keystroke"
        }
    }

    static func tabCaptureDescription(_ tabCapture: AutocompleteTabCaptureUpdate) -> String {
        switch tabCapture {
        case .unchanged:
            return "unchanged"
        case .available:
            return "available"
        case .settleExactPhysicalAcceptance:
            return "settleExactPhysicalAcceptance"
        case .swallowUntilNextState:
            return "swallowUntilNextState"
        case .revokeAndSwallowUntilNextState:
            return "revokeAndSwallowUntilNextState"
        case .prepareReplacementAndSwallowUntilNextState:
            return "prepareReplacementAndSwallowUntilNextState"
        case .unavailable:
            return "unavailable"
        }
    }

    static func exactPhysicalAcceptanceSettlementDescription(
        _ settlement: AutocompleteExactPhysicalAcceptanceSettlement
    ) -> String {
        switch settlement {
        case .unchanged:
            return "unchanged"
        case .ready:
            return "ready"
        }
    }

    static func modelSchedulingPolicyDescription(
        _ policy: AutocompleteModelSchedulingPolicy
    ) -> String {
        switch policy {
        case .preserveActiveRequest:
            return "preserveActiveRequest"
        case .cancelActiveRequest:
            return "cancelActiveRequest"
        case .replaceActiveRequest:
            return "replaceActiveRequest"
        }
    }
}
