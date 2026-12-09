import ApplicationServices
import Darwin
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff

public struct GoogleDocsChromeRenderSurfaceAuthorization: Sendable {
    public let surface: SuggestionSurfaceState
    public let processIdentifier: pid_t
    public let textMutationSnapshot: HostTextMutationCaptureFence.Snapshot
    public let physicalInputSnapshot: HostPhysicalInputCaptureFence.Snapshot

    public init(
        surface: SuggestionSurfaceState,
        processIdentifier: pid_t,
        textMutationSnapshot: HostTextMutationCaptureFence.Snapshot,
        physicalInputSnapshot: HostPhysicalInputCaptureFence.Snapshot
    ) {
        self.surface = surface
        self.processIdentifier = processIdentifier
        self.textMutationSnapshot = textMutationSnapshot
        self.physicalInputSnapshot = physicalInputSnapshot
    }
}

public struct GoogleDocsChromeHostSettlementRenderDeferral: Equatable, Sendable {
    public let processIdentifier: pid_t
    public let mutationFence: UInt64
    public let hostSettledMutationFence: UInt64?
    public let capturedGeneration: UInt64?
    public let hostDeliveryGeneration: UInt64?
    public let runtimeResolutionGeneration: UInt64?

    public init(
        processIdentifier: pid_t,
        mutationFence: UInt64,
        hostSettledMutationFence: UInt64?,
        capturedGeneration: UInt64?,
        hostDeliveryGeneration: UInt64?,
        runtimeResolutionGeneration: UInt64?
    ) {
        self.processIdentifier = processIdentifier
        self.mutationFence = mutationFence
        self.hostSettledMutationFence = hostSettledMutationFence
        self.capturedGeneration = capturedGeneration
        self.hostDeliveryGeneration = hostDeliveryGeneration
        self.runtimeResolutionGeneration = runtimeResolutionGeneration
    }
}

public enum GoogleDocsChromeRenderSurfaceAuthorizationResult: Sendable {
    case authorized(GoogleDocsChromeRenderSurfaceAuthorization)
    case retryableHostSettlement(
        GoogleDocsChromeHostSettlementRenderDeferral
    )
    case definitiveRejected
}

extension GoogleDocsSurfaceAdapterCore
where Host == GoogleDocsChromeSurfaceHost {
    /// Renews the exact Chrome render surface and carries both capture-time
    /// fences to the final physical panel swap.
    func renderSurfaceAuthorization(
        from root: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsChromeRenderSurfaceAuthorization? {
        guard case .authorized(let authorization) =
                renderSurfaceAuthorizationResult(
                    from: root,
                    pageURL: pageURL,
                    revisionId: revisionId,
                    currentProof: currentProof,
                    renderedProof: renderedProof,
                    inputBuffer: inputBuffer
                ) else {
            return nil
        }
        return authorization
    }

    func renderSurfaceAuthorizationResult(
        from root: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsChromeRenderSurfaceAuthorizationResult {
        let hostSettlementDeferral = inputBuffer.mutationFence.flatMap {
            mutationFence -> GoogleDocsChromeHostSettlementRenderDeferral? in
            guard mutationFence > 0,
                  inputBuffer.hostSettledMutationFence != mutationFence,
                  let processIdentifier = inputBuffer.processIdentifier else {
                return nil
            }
            return GoogleDocsChromeHostSettlementRenderDeferral(
                processIdentifier: processIdentifier,
                mutationFence: mutationFence,
                hostSettledMutationFence:
                    inputBuffer.hostSettledMutationFence,
                capturedGeneration:
                    inputBuffer.hostTextMutationGenerationAtReadStart,
                hostDeliveryGeneration:
                    inputBuffer.hostDeliveryGenerationAtReadStart,
                runtimeResolutionGeneration:
                    inputBuffer.runtimeResolutionGenerationAtReadStart
            )
        }
        func rejected() -> GoogleDocsChromeRenderSurfaceAuthorizationResult {
            if let hostSettlementDeferral {
                return .retryableHostSettlement(hostSettlementDeferral)
            }
            return .definitiveRejected
        }
        guard let processIdentifier = inputBuffer.processIdentifier else {
            return .definitiveRejected
        }
        let textMutationSnapshot = HostTextMutationCaptureFence.Snapshot(
            capturedGeneration:
                inputBuffer.hostTextMutationGenerationAtReadStart,
            hostDeliveryGeneration:
                inputBuffer.hostDeliveryGenerationAtReadStart,
            runtimeResolutionGeneration:
                inputBuffer.runtimeResolutionGenerationAtReadStart
        )
        guard textMutationSnapshot.capturedGeneration ==
                textMutationSnapshot.hostDeliveryGeneration,
              textMutationSnapshot.capturedGeneration ==
                textMutationSnapshot.runtimeResolutionGeneration,
              textMutationSnapshot.capturedGeneration ==
                inputBuffer.journaledHostTextMutationGeneration,
              HostTextMutationCaptureFence.snapshot(for: processIdentifier) ==
                textMutationSnapshot else {
            return rejected()
        }
        let physicalInputSnapshot = HostPhysicalInputCaptureFence.snapshot(
            for: processIdentifier
        )
        guard physicalInputSnapshot.isSettled else { return rejected() }
        guard let surface = injectionSurfaceState(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            currentProof: currentProof,
            renderedProof: renderedProof,
            inputBuffer: inputBuffer
        ) else {
            return rejected()
        }
        let authorization = HostPhysicalInputCaptureFence.withStableSnapshot(
            physicalInputSnapshot,
            for: processIdentifier
        ) {
            HostTextMutationCaptureFence.withStableSnapshot(
                textMutationSnapshot,
                for: processIdentifier
            ) {
                GoogleDocsChromeRenderSurfaceAuthorization(
                    surface: surface,
                    processIdentifier: processIdentifier,
                    textMutationSnapshot: textMutationSnapshot,
                    physicalInputSnapshot: physicalInputSnapshot
                )
            }
        }
        guard let stableAuthorization = authorization,
              let authorization = stableAuthorization else {
            return rejected()
        }
        return .authorized(authorization)
    }
}
