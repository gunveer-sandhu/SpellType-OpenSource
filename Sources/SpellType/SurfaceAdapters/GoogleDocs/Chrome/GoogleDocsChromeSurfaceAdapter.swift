import ApplicationServices
import Dispatch
import SpellTypeSuggestionHandoff

/// Chrome's concrete Google Docs surface boundary. Chrome-only discovery,
/// projection, injection, and render authorization do not leak into Safari's
/// adapter API.
public struct GoogleDocsChromeSurfaceAdapter {
    private let core: GoogleDocsSurfaceAdapterCore<GoogleDocsChromeSurfaceHost>

    public init() {
        core = GoogleDocsSurfaceAdapterCore(host: GoogleDocsChromeSurfaceHost())
    }

    public func invalidateRetainedSurfaceObservation() {
        core.invalidateRetainedSurfaceObservation()
    }

    @MainActor
    public func requiresStructuralDiscovery() -> Bool {
        core.requiresStructuralDiscovery()
    }

    @MainActor
    public func prepareStructuralDiscovery(
        from root: AXUIElement?,
        pageURL: String?
    ) async {
        await core.prepareStructuralDiscovery(
            from: root,
            pageURL: pageURL
        )
    }

    public func surfaceContractsReadAttempt(
        from root: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSurfaceContractsReadAttempt {
        core.surfaceContractsReadAttempt(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: inputBuffer
        )
    }

    public func suggestionSurfaceState(
        from root: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64
    ) -> SuggestionSurfaceState? {
        core.suggestionSurfaceState(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId
        )
    }

    public func suggestionSurfaceRead(
        from root: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSuggestionSurfaceRead? {
        core.suggestionSurfaceRead(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: inputBuffer
        )
    }

    public func canTrackInputBuffer(
        from root: AXUIElement?,
        pageURL: String?
    ) -> Bool {
        core.canTrackInputBuffer(
            from: root,
            pageURL: pageURL
        )
    }

    public func inputBufferTrackingProof(
        from root: AXUIElement?,
        pageURL: String?
    ) -> GoogleDocsInputBufferTrackingProof? {
        core.inputBufferTrackingProof(
            from: root,
            pageURL: pageURL
        )
    }

    public func placementProof(
        from root: AXUIElement?,
        pageURL: String?
    ) -> GoogleDocsPlacementProof? {
        core.placementProof(
            from: root,
            pageURL: pageURL
        )
    }

    public func injectionSurfaceState(
        from root: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        inputBuffer: GoogleDocsScopedInputBuffer = .empty
    ) -> SuggestionSurfaceState? {
        core.injectionSurfaceState(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            currentProof: currentProof,
            renderedProof: renderedProof,
            inputBuffer: inputBuffer
        )
    }

    public func renderSurfaceAuthorizationResult(
        from root: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsChromeRenderSurfaceAuthorizationResult {
        core.renderSurfaceAuthorizationResult(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            currentProof: currentProof,
            renderedProof: renderedProof,
            inputBuffer: inputBuffer
        )
    }

    /// Resolves one stale projected-selection anchor by reconciling an exact
    /// verified-AX observation into the truth session, then retries the normal
    /// fenced authorization exactly once. Other proof failures stay terminal.
    @MainActor
    public func renewingRenderSurfaceAuthorizationResult(
        from root: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        draftTruthSession: GoogleDocsDraftTruthSession
    ) -> GoogleDocsChromeRenderSurfaceAuthorizationResult {
        let inputBuffer = draftTruthSession.snapshot()
        let initialResult = core.renderSurfaceAuthorizationResult(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            currentProof: currentProof,
            renderedProof: renderedProof,
            inputBuffer: inputBuffer
        )
        guard case .definitiveRejected = initialResult else {
            return initialResult
        }

        #if DEBUG
        let renewalStartNanoseconds = DispatchTime.now().uptimeNanoseconds
        #endif
        switch core.projectedProofRenewalAttempt(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            currentProof: currentProof,
            renderedProof: renderedProof,
            inputBuffer: inputBuffer
        ) {
        case .notApplicable:
            return initialResult

        case .rejected(let evidence):
            #if DEBUG
            recordProjectedProofRenewal(
                evidence: evidence,
                surface: nil,
                reconcileOutcome: "notAttempted",
                finalAuthorizationOutcome: "definitiveRejected",
                revisionId: revisionId,
                surfaceID: currentProof.surfaceID,
                startNanoseconds: renewalStartNanoseconds
            )
            #endif
            return initialResult

        case .cancelled(let evidence, let reason):
            #if DEBUG
            recordProjectedProofRenewal(
                evidence: evidence,
                surface: nil,
                reconcileOutcome: "notAttempted",
                finalAuthorizationOutcome:
                    "renewalCancelled:\(reason.rawValue)",
                revisionId: revisionId,
                surfaceID: currentProof.surfaceID,
                startNanoseconds: renewalStartNanoseconds
            )
            #endif
            return initialResult

        case .available(let read, let evidence):
            let reconciled = draftTruthSession.reconcile(
                snapshot: inputBuffer,
                surface: read.surface,
                draftSource: read.observation.draftSource,
                selectionProjectionAnchor:
                    read.observation.selectionProjectionAnchor
            )
            guard reconciled else {
                #if DEBUG
                recordProjectedProofRenewal(
                    evidence: evidence,
                    surface: read.surface,
                    reconcileOutcome: "rejected",
                    finalAuthorizationOutcome: "definitiveRejected",
                    revisionId: revisionId,
                    surfaceID: currentProof.surfaceID,
                    startNanoseconds: renewalStartNanoseconds
                )
                #endif
                return .definitiveRejected
            }

            let finalResult = core.renderSurfaceAuthorizationResult(
                from: root,
                pageURL: pageURL,
                revisionId: revisionId,
                currentProof: currentProof,
                renderedProof: renderedProof,
                inputBuffer: draftTruthSession.snapshot()
            )
            #if DEBUG
            recordProjectedProofRenewal(
                evidence: evidence,
                surface: read.surface,
                reconcileOutcome: "committed",
                finalAuthorizationOutcome:
                    authorizationOutcome(finalResult),
                revisionId: revisionId,
                surfaceID: currentProof.surfaceID,
                startNanoseconds: renewalStartNanoseconds
            )
            #endif
            return finalResult
        }
    }

    #if DEBUG
    private func recordProjectedProofRenewal(
        evidence: GoogleDocsProjectedProofRenewalEvidence,
        surface: SuggestionSurfaceState?,
        reconcileOutcome: String,
        finalAuthorizationOutcome: String,
        revisionId: UInt64,
        surfaceID: String,
        startNanoseconds: UInt64
    ) {
        let now = DispatchTime.now().uptimeNanoseconds
        GoogleDocsSurfaceDiagnostics.recordProjectedProofRenewal(
            browserKind: .chrome,
            surfaceID: surfaceID,
            revisionId: revisionId,
            evidence: evidence,
            reconcileOutcome: reconcileOutcome,
            finalAuthorizationOutcome: finalAuthorizationOutcome,
            elapsedNanoseconds:
                now >= startNanoseconds ? now - startNanoseconds : 0,
            renewedSurface: surface
        )
    }

    private func authorizationOutcome(
        _ result: GoogleDocsChromeRenderSurfaceAuthorizationResult
    ) -> String {
        switch result {
        case .authorized:
            return "authorized"
        case .retryableHostSettlement:
            return "retryableHostSettlement"
        case .definitiveRejected:
            return "definitiveRejected"
        }
    }
    #endif

    public func accessibilityReadiness(
        from root: AXUIElement?,
        pageURL: String?
    ) -> GoogleDocsAccessibilityReadiness {
        core.accessibilityReadiness(
            from: root,
            pageURL: pageURL
        )
    }
}
