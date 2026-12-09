import ApplicationServices
import SpellTypeSuggestionHandoff

/// Safari's concrete Google Docs surface boundary. Safari owns its placement
/// calibration and paste-proof feedback without instantiating Chrome adapters.
public struct GoogleDocsSafariSurfaceAdapter {
    private let host: GoogleDocsSafariSurfaceHost
    private let core: GoogleDocsSurfaceAdapterCore<GoogleDocsSafariSurfaceHost>

    public init() {
        let host = GoogleDocsSafariSurfaceHost()
        self.host = host
        core = GoogleDocsSurfaceAdapterCore(host: host)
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

    public func accessibilityReadiness(
        from root: AXUIElement?,
        pageURL: String?
    ) -> GoogleDocsAccessibilityReadiness {
        core.accessibilityReadiness(
            from: root,
            pageURL: pageURL
        )
    }

    public func recordFontSizeProof(
        surfaceID: String,
        text: String,
        beforePlacement: SuggestionPlacement,
        afterPlacement: SuggestionPlacement
    ) {
        host.placementReader.recordFontSizeProof(
            surfaceID: surfaceID,
            text: text,
            beforePlacement: beforePlacement,
            afterPlacement: afterPlacement
        )
    }
}
