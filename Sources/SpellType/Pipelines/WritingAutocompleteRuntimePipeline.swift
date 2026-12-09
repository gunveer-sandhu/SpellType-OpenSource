import SpellTypeAutoComplete
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeWritingAutocompleteContracts

@MainActor
class WritingAutocompleteRuntimePipeline<SurfaceProduct: Equatable & Sendable>: RuntimeAutocompletePipeline {
    typealias ProductContract = SurfaceProduct

    private let autocomplete: AutocompletePipeline
    private let defaultAppBundleId: String?
    private var diagnosticAppBundleIdOverride: String?
    private let diagnosticNamespace: String
    typealias UpdateDiagnostic = (suffix: String, fields: [String: String])
    private let makeWritingContract: (
        SurfaceContracts<SurfaceProduct>,
        SuggestionInteraction?
    ) -> WritingAutocompleteContract
    private let updateDiagnostic: (
        SurfaceContracts<SurfaceProduct>,
        WritingAutocompleteContract,
        SuggestionInteraction?
    ) -> UpdateDiagnostic?

    var preferredReadScope: AutocompleteReadScope {
        autocomplete.preferredReadScope
    }

    var fullContextReadRequestGeneration: UInt64 {
        autocomplete.fullContextReadRequestGeneration
    }

    var fullContextRecoveryObligation:
        AutocompleteFullContextRecoveryObligation? {
        autocomplete.fullContextRecoveryObligation
    }

    var currentSurfaceProof: SuggestionSurfaceState? {
        autocomplete.currentSurfaceProof
    }

    var hasPendingSurfaceTextMutationRead: Bool {
        autocomplete.hasPendingSurfaceTextMutationRead
    }

    var hasVisibleRenderedDisplay: Bool {
        autocomplete.hasVisibleRenderedDisplay
    }

    @discardableResult
    func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement {
        await autocomplete.clearPhysicalSuggestionDisplay()
    }

    func noteSuggestionOpportunity(
        _ opportunity: SuggestionOpportunity
    ) {
        autocomplete.noteSuggestionOpportunity(opportunity)
    }

    func setWritingProjectionLeaseExpirationHandler(
        _ handler: @escaping @MainActor (
            WritingProjectionLeaseRevalidationRequirement
        ) -> Void
    ) {
        autocomplete.setWritingProjectionLeaseExpirationHandler(handler)
    }

    func writingProjectionLeaseRevalidationIsRequired(
        _ requirement: WritingProjectionLeaseRevalidationRequirement
    ) -> Bool {
        autocomplete.writingProjectionLeaseRevalidationIsRequired(
            requirement
        )
    }

    func writingProjectionLeaseAllowsAcceptance(
        surfaceID: String
    ) -> Bool {
        autocomplete.writingProjectionLeaseAllowsAcceptance(
            surfaceID: surfaceID
        )
    }

    init(
        autocomplete: AutocompletePipeline,
        appBundleId: String?,
        diagnosticNamespace: String,
        makeWritingContract: @escaping (SurfaceProduct) -> WritingAutocompleteContract,
        recordUpdateDiagnostics: @escaping (
            SurfaceContracts<SurfaceProduct>,
            WritingAutocompleteContract,
            SuggestionInteraction?
        ) -> Void = { _, _, _ in }
    ) {
        self.autocomplete = autocomplete
        self.defaultAppBundleId = appBundleId
        self.diagnosticAppBundleIdOverride = nil
        self.diagnosticNamespace = diagnosticNamespace
        self.makeWritingContract = { contracts, _ in
            makeWritingContract(contracts.product)
        }
        self.updateDiagnostic = { contracts, writing, interaction in
            recordUpdateDiagnostics(contracts, writing, interaction)
            return nil
        }
    }

    init(
        autocomplete: AutocompletePipeline,
        appBundleId: String?,
        diagnosticNamespace: String,
        makeWritingContract: @escaping (
            SurfaceContracts<SurfaceProduct>,
            SuggestionInteraction?
        ) -> WritingAutocompleteContract,
        updateDiagnostic: @escaping (
            SurfaceContracts<SurfaceProduct>,
            WritingAutocompleteContract,
            SuggestionInteraction?
        ) -> UpdateDiagnostic? = { _, _, _ in nil }
    ) {
        self.autocomplete = autocomplete
        self.defaultAppBundleId = appBundleId
        self.diagnosticAppBundleIdOverride = nil
        self.diagnosticNamespace = diagnosticNamespace
        self.makeWritingContract = makeWritingContract
        self.updateDiagnostic = updateDiagnostic
    }

    func setDiagnosticAppBundleId(_ appBundleId: String?) {
        diagnosticAppBundleIdOverride = appBundleId
        autocomplete.setDiagnosticAppBundleId(appBundleId)
    }

    func addTabCaptureUpdateObserver(
        _ observer: @escaping @MainActor (AutocompleteTabCaptureUpdate) -> Void
    ) {
        autocomplete.addTabCaptureUpdateObserver(observer)
    }

    func refresh(_ contracts: SurfaceContracts<SurfaceProduct>) async {
        _ = await update(
            contracts,
            interaction: nil,
            commitFence: nil,
            shouldApply: { true }
        )
    }

    func update(
        _ contracts: SurfaceContracts<SurfaceProduct>,
        interaction: SuggestionInteraction?,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> RuntimeAutocompletePipelineMutationResult {
        let writing = makeWritingContract(contracts, interaction)
        if let diagnostic = updateDiagnostic(contracts, writing, interaction) {
            record(
                diagnostic.suffix,
                fields: diagnostic.fields
            )
        }
        return await autocomplete.update(
            writing: writing,
            surface: contracts.suggestionSurface,
            interaction: interaction,
            commitFence: commitFence,
            shouldApply: shouldApply
        )
    }

    func refreshSurface(
        _ surface: SuggestionSurfaceState,
        stableWritingProjectionPolicy:
            StableWritingProjectionRefreshPolicy,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> RuntimeAutocompletePipelineMutationResult {
        record(
            "surfaceRefresh",
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                .merging([
                    "allowsStableWritingProjection": RuntimePipelineDiagnostics.bool(
                        stableWritingProjectionPolicy.allowsImmediateUse
                    ),
                    "stableWritingProjectionPolicy":
                        stableWritingProjectionPolicy.rawValue,
                ]) { surface, _ in surface }
        )
        return await autocomplete.refreshSurface(
            surface,
            stableWritingProjectionPolicy:
                stableWritingProjectionPolicy,
            commitFence: commitFence,
            shouldApply: shouldApply
        )
    }

    func noteProvenSupportedSurfaceFocus(
        token: AutocompleteIdleModelPreparationToken
    ) {
        autocomplete.noteProvenSupportedSurfaceFocus(token: token)
    }

    func shouldDeferSurfaceProofRefreshForPendingTextMutation() -> Bool {
        autocomplete.shouldDeferSurfaceProofRefreshForPendingTextMutation()
    }

    @discardableResult
    func retryDeferredDisplayCommit() async -> Bool {
        await autocomplete.retryDeferredDisplayCommit()
    }

    func beginSurfaceProofRefresh(
        shouldApply: @escaping @MainActor () -> Bool
    ) async {
        await autocomplete.beginSurfaceProofRefresh(
            shouldApply: shouldApply
        )
    }

    func textMutationSurfaceReadDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String? = nil,
        reason: String = "textMutationSurfaceRead",
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) async -> AutocompleteSurfaceRefreshCommand? {
        await autocomplete.textMutationSurfaceReadDecision(
            for: surface,
            clearSurfaceID: clearSurfaceID,
            reason: reason,
            commitFence: commitFence,
            shouldApply: shouldApply
        )
    }

    func surfaceReadMissingDecision(
        clearSurfaceID: String? = nil,
        reason: String = "surfaceReadMissing",
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) async -> AutocompleteSurfaceRefreshCommand? {
        await autocomplete.surfaceReadMissingDecision(
            clearSurfaceID: clearSurfaceID,
            reason: reason,
            commitFence: commitFence,
            shouldApply: shouldApply
        )
    }

    func placementReadinessDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String? = nil,
        reason: String = "placementReadiness",
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) async -> AutocompleteSurfaceRefreshCommand? {
        await autocomplete.placementReadinessDecision(
            for: surface,
            clearSurfaceID: clearSurfaceID,
            reason: reason,
            commitFence: commitFence,
            shouldApply: shouldApply
        )
    }

    func geometryStabilityDecision(
        previous: SuggestionSurfaceState?,
        current: SuggestionSurfaceState,
        clearSurfaceID: String? = nil,
        reason: String = "geometryStability",
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) async -> AutocompleteSurfaceRefreshCommand? {
        await autocomplete.geometryStabilityDecision(
            previous: previous,
            current: current,
            clearSurfaceID: clearSurfaceID,
            reason: reason,
            commitFence: commitFence,
            shouldApply: shouldApply
        )
    }

    @discardableResult
    func handleSurfaceInteraction(
        _ interaction: SuggestionInteraction,
        surfaceProof: SuggestionSurfaceState
    ) async -> SuggestionSurfaceState? {
        record(
            "surfaceInteraction",
            fields: RuntimePipelineDiagnostics.surfaceFields(surfaceProof)
                .merging([
                    "interactionKind": interactionDescription(interaction),
                ]) { surface, _ in surface }
        )
        return await autocomplete.handleSurfaceInteraction(
            interaction,
            surfaceProof: surfaceProof
        )
    }

    @discardableResult
    func handleKeystroke(
        surfaceID: String,
        fromRevisionId: UInt64,
        toRevisionId: UInt64,
        insertedText: String?,
        deletedCount: Int,
        capturedUptimeNanoseconds: UInt64? = nil,
        modifiers: SuggestionKeystrokeModifiers,
        projectedSurfaceProof: SuggestionSurfaceState? = nil,
        projectedDisplayReadiness: SuggestionKeystrokeProjectionDisplayReadiness = .preserveCurrent,
        unsupportedProjectionBehavior: SuggestionKeystrokeUnsupportedProjectionBehavior = .preserveSurface,
        surfaceProof: SuggestionSurfaceState? = nil
    ) async -> SuggestionSurfaceState? {
        let interaction = SuggestionInteraction.keystroke(
            surfaceID: surfaceID,
            fromRevisionId: fromRevisionId,
            toRevisionId: toRevisionId,
            insertedText: insertedText,
            deletedCount: deletedCount,
            capturedUptimeNanoseconds: capturedUptimeNanoseconds,
            modifiers: modifiers,
            projectedSurfaceProof:
                projectedSurfaceProof,
            projectedDisplayReadiness: projectedDisplayReadiness,
            unsupportedProjectionBehavior: unsupportedProjectionBehavior
        )
        record(
            "surfaceInteraction",
            fields: (surfaceProof.map { RuntimePipelineDiagnostics.surfaceFields($0) } ?? [:])
                .merging([
                    "surfaceID": surfaceID,
                    "fromRevisionId": String(fromRevisionId),
                    "toRevisionId": String(toRevisionId),
                    "interactionKind": "keystroke",
                    "hasProjectedSurfaceProof": RuntimePipelineDiagnostics.bool(surfaceProof != nil),
                    "projectedDisplayReadiness": String(describing: projectedDisplayReadiness),
                    "unsupportedProjectionBehavior": String(describing: unsupportedProjectionBehavior),
                ]) { surface, _ in surface }
        )
        return await autocomplete.handleSurfaceInteraction(
            interaction,
            surfaceProof: surfaceProof
        )
    }

    @discardableResult
    func acceptNext(
        suggestionSurface: SuggestionSurfaceState,
        expectedToken: SuggestionAcceptanceToken,
        postAuthorization: SuggestionInjectionPostAuthorization,
        acceptanceStartLease: AutocompleteAcceptanceStartLease? = nil,
        currentnessInvalidation:
            SuggestionAcceptanceCurrentnessInvalidation? = nil,
        shouldContinue: @escaping () -> Bool = { true }
    ) async -> AutocompleteAcceptanceResult {
        let result = await autocomplete.acceptNext(
            surface: suggestionSurface,
            expectedToken: expectedToken,
            postAuthorization: postAuthorization,
            acceptanceStartLease: acceptanceStartLease,
            currentnessInvalidation: currentnessInvalidation,
            shouldContinue: shouldContinue
        )
        record(
            "acceptNextCompleted",
            fields: RuntimePipelineDiagnostics.surfaceFields(suggestionSurface)
                .merging([
                    "result": acceptanceResultDescription(result),
                ]) { surface, _ in surface }
        )
        return result
    }

    func canAcceptNext(
        suggestionSurface: SuggestionSurfaceState,
        expectedToken: SuggestionAcceptanceToken
    ) -> Bool {
        autocomplete.canAcceptNext(
            surface: suggestionSurface,
            expectedToken: expectedToken
        )
    }

    func waitUntilAcceptanceCanStart(
        expectedSurfaceID: String,
        currentnessInvalidation:
            SuggestionAcceptanceCurrentnessInvalidation? = nil,
        shouldContinue: @escaping () -> Bool
    ) async -> AutocompleteAcceptanceStartLease? {
        await autocomplete.waitUntilAcceptanceCanStart(
            expectedSurfaceID: expectedSurfaceID,
            currentnessInvalidation: currentnessInvalidation,
            shouldContinue: shouldContinue
        )
    }

    func cancelAcceptanceStartReservation(
        _ lease: AutocompleteAcceptanceStartLease
    ) {
        autocomplete.cancelAcceptanceStartReservation(lease)
    }

    @discardableResult
    func reset(
        surfaceID: String? = nil,
        reason: String = "resetRequested",
        shouldContinue: @escaping @MainActor () -> Bool = { true }
    ) async -> Bool {
        let reset = await autocomplete.reset(
            surfaceID: surfaceID,
            reason: reason,
            shouldContinue: shouldContinue
        )
        record(
            "reset",
            fields: [
                "surfaceID": surfaceID ?? "nil",
                "reason": reason,
                "reset": RuntimePipelineDiagnostics.bool(reset),
            ]
        )
        return reset
    }

    @discardableResult
    func resetForWritingContextBoundary(
        surfaceID: String? = nil,
        reason: String,
        shouldContinue: @escaping @MainActor () -> Bool = { true }
    ) async -> Bool {
        let reset = await autocomplete.reset(
            surfaceID: surfaceID,
            reason: reason,
            shouldContinue: shouldContinue,
            cancellationCachePolicyOverride: .invalidateCache
        )
        record(
            "writingContextBoundaryReset",
            fields: [
                "surfaceID": surfaceID ?? "nil",
                "reason": reason,
                "reset": RuntimePipelineDiagnostics.bool(reset),
                "cachePolicy":
                    AutocompleteCancellationCachePolicy.invalidateCache
                        .rawValue,
            ]
        )
        return reset
    }

    @discardableResult
    func handleProductWritingContractUnavailable(
        surfaceID: String,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> RuntimeAutocompletePipelineMutationResult {
        await autocomplete.handleProductWritingContractUnavailable(
            surfaceID: surfaceID,
            reason: reason,
            commitFence: commitFence,
            shouldApply: shouldApply
        )
    }

    @discardableResult
    func handleSurfaceProofUnavailable(
        surfaceID: String? = nil,
        reason: String = "surfaceProofUnavailable",
        isTextMutation: Bool = false,
        acceptanceStartLease: AutocompleteAcceptanceStartLease? = nil,
        retainAcceptanceStartLeaseDuringRecovery: Bool = false
    ) async -> Bool {
        let handled = await autocomplete.handleSurfaceProofUnavailable(
            surfaceID: surfaceID,
            reason: reason,
            isTextMutation: isTextMutation,
            acceptanceStartLease: acceptanceStartLease,
            retainAcceptanceStartLeaseDuringRecovery:
                retainAcceptanceStartLeaseDuringRecovery
        )
        record(
            "surfaceProofUnavailable",
            fields: [
                "surfaceID": surfaceID ?? "nil",
                "reason": reason,
                "handled": RuntimePipelineDiagnostics.bool(handled),
            ]
        )
        return handled
    }

    func waitForModelIdle() async {
        await autocomplete.waitForModelIdle()
    }

    func record(
        _ suffix: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace)Pipeline.\(suffix)",
            appBundleId: defaultAppBundleId ?? diagnosticAppBundleIdOverride,
            fields: fields()
        )
    }

    private func acceptanceResultDescription(_ result: AutocompleteAcceptanceResult) -> String {
        switch result {
        case .accepted:
            return "accepted"
        case .rejected(let rejection):
            return "rejected:\(rejection.reason)"
        }
    }

    private func interactionDescription(_ interaction: SuggestionInteraction) -> String {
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
}
