import SpellTypeSuggestionHandoff

typealias SuggestionOutputExecuting = SuggestionSurfaceRendering & SuggestionSurfaceInjecting

@MainActor
final class DiagnosticSuggestionOutputExecutor: SuggestionSurfaceRendering, SuggestionSurfaceInjecting {
    private enum RenderDiagnosticOutcome: String {
        case rendered
        case placementChanged
        case cancelledBeforeCommit
        case rejected
        case unresolved
    }

    private let executor: any SuggestionOutputExecuting
    private let appBundleId: String

    init(
        executor: any SuggestionOutputExecuting,
        appBundleId: String
    ) {
        self.executor = executor
        self.appBundleId = appBundleId
    }

    func render(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        commit: SuggestionRenderCommit
    ) async -> SuggestionRenderResult {
        if RuntimePipelineDiagnostics.isEnabled {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.render.requested",
                appBundleId: appBundleId,
                fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                    displayPlan: displayPlan,
                    surface: surfaceProof
                )
            )
        }
        let result = await executor.render(
            displayPlan,
            surfaceProof: surfaceProof,
            commit: commit
        )
        if RuntimePipelineDiagnostics.isEnabled {
            let renderOutcome = Self.renderDiagnosticOutcome(for: result)
            var fields = RuntimePipelineDiagnostics.displayPlanFields(displayPlan)
            fields.merge([
                "rendered": RuntimePipelineDiagnostics.bool(result.rendered),
                "renderStatus": result.rendered ? "rendered" : "notRendered",
                "renderOutcome": renderOutcome.rawValue,
                "renderRejectionReason": result.rejectionReason?.rawValue ?? "nil",
                "renderedRevisionId": result.renderedSurfaceProof.map {
                    String($0.revisionId)
                } ?? "nil",
                "hasRenderedSurfaceProof": RuntimePipelineDiagnostics.bool(result.renderedSurfaceProof != nil),
                "hasChangedPlacementSurfaceProof": RuntimePipelineDiagnostics.bool(
                    result.changedPlacementSurfaceProof != nil
                ),
                "wasCancelledBeforeCommit": RuntimePipelineDiagnostics.bool(
                    result.wasCancelledBeforeCommit
                ),
            ]) { display, _ in display }
            if let renderedSurfaceProof = result.renderedSurfaceProof {
                fields.merge(
                    RuntimePipelineDiagnostics.prefixed(
                        RuntimePipelineDiagnostics.surfaceFields(renderedSurfaceProof),
                        prefix: "renderedSurface"
                    )
                ) { display, _ in display }
            }
            // Record at the physical completion boundary. Deferring this loses
            // the current trace and can place completion after later input or
            // clear events, making the development timeline causally false.
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.render.completed",
                appBundleId: appBundleId,
                traceId: RuntimePipelineDiagnostics.currentTraceId,
                fields: fields
            )
        }
        return result
    }

    private static func renderDiagnosticOutcome(
        for result: SuggestionRenderResult
    ) -> RenderDiagnosticOutcome {
        let outcomeCount = [
            result.renderedSurfaceProof != nil,
            result.changedPlacementSurfaceProof != nil,
            result.rejectionReason != nil,
            result.wasCancelledBeforeCommit,
        ].filter { $0 }.count
        guard outcomeCount == 1 else {
            return .unresolved
        }
        if result.renderedSurfaceProof != nil {
            return .rendered
        }
        if result.changedPlacementSurfaceProof != nil {
            return .placementChanged
        }
        if result.rejectionReason != nil {
            return .rejected
        }
        return .cancelledBeforeCommit
    }

    func clear(
        _ displayPlan: SuggestionDisplayPlan,
        commit: SuggestionClearCommit
    ) async -> Bool {
        var fields: [String: String] = [:]
        if RuntimePipelineDiagnostics.isEnabled {
            fields = RuntimePipelineDiagnostics.displayPlanFields(displayPlan)
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.render.clearDisplay",
                appBundleId: appBundleId,
                fields: fields
            )
        }
        let cleared = await executor.clear(displayPlan, commit: commit)
        if RuntimePipelineDiagnostics.isEnabled {
            fields["clearCompleted"] = RuntimePipelineDiagnostics.bool(cleared)
            fields["clearStatus"] = cleared ? "committed" : "claimRejected"
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.render.clearDisplayCompleted",
                appBundleId: appBundleId,
                fields: fields
            )
        }
        return cleared
    }

    func clearSuggestion(
        surfaceID: String?,
        commit: SuggestionClearCommit
    ) async -> Bool {
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.render.clearSurface",
            appBundleId: appBundleId,
            fields: [
                "surfaceID": surfaceID ?? "nil",
            ]
        )
        let cleared = await executor.clearSuggestion(
            surfaceID: surfaceID,
            commit: commit
        )
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.render.clearSurfaceCompleted",
            appBundleId: appBundleId,
            fields: [
                "surfaceID": surfaceID ?? "nil",
                "clearCompleted": RuntimePipelineDiagnostics.bool(cleared),
                "clearStatus": cleared ? "committed" : "claimRejected",
            ]
        )
        return cleared
    }

    func inject(
        _ injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        postAuthorization: SuggestionInjectionPostAuthorization,
        shouldContinue: () -> Bool
    ) async -> SuggestionInjectionResult {
        let text = injection.textToInject
        if RuntimePipelineDiagnostics.isEnabled {
            var fields = RuntimePipelineDiagnostics.surfaceFields(surfaceProof)
            fields["textToInject"] = RuntimePipelineDiagnostics.text(text)
            fields["textToInjectLength"] = String(text.count)
            fields["displayID"] = String(injection.displayID)
            fields["acceptedUnitCount"] = String(injection.acceptedUnitCount)
            fields["renderedRevisionId"] = String(renderedSurfaceProof.revisionId)
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.inject.requested",
                appBundleId: appBundleId,
                fields: fields
            )
        }

        let result = await executor.inject(
            injection,
            surfaceProof: surfaceProof,
            renderedSurfaceProof: renderedSurfaceProof,
            postAuthorization: postAuthorization,
            shouldContinue: shouldContinue
        )

        var completedFields = [
            "surfaceID": surfaceProof.surfaceID,
            "revisionId": String(surfaceProof.revisionId),
            "displayID": String(injection.displayID),
            "injected": RuntimePipelineDiagnostics.bool(result.succeeded),
            "posted": RuntimePipelineDiagnostics.bool(result.posted),
            "attempted": RuntimePipelineDiagnostics.bool(result.attempted),
            "completionKind": result.completionKind,
            "reason": result.reason,
            "textToInjectLength": String(text.count),
        ]
        #if DEBUG
        completedFields.merge(result.diagnosticFields) { existing, _ in existing }
        #endif
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.inject.completed",
            appBundleId: appBundleId,
            fields: completedFields
        )
        #if DEBUG
        if result.diagnosticFields["proofRenewalAttempted"] == RuntimePipelineDiagnostics.bool(true) {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.inject.proofRenewalCompleted",
                appBundleId: appBundleId,
                fields: completedFields
            )
        }
        if result.diagnosticFields["fullProofFallbackAttempted"] == RuntimePipelineDiagnostics.bool(true) {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.inject.fullProofFallbackCompleted",
                appBundleId: appBundleId,
                fields: completedFields
            )
        }
        #endif
        return result
    }
}
