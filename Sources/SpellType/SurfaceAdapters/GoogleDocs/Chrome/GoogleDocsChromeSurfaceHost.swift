import SpellTypeSurfaceProductContracts

/// Chrome assembly root. Behavior lives in focused capabilities so adding a
/// browser cannot satisfy unrelated requirements with identity implementations.
final class GoogleDocsChromeSurfaceHost: GoogleDocsSurfaceHost {
    let browserKind = GoogleDocsBrowserKind.chrome
    let candidateAccess = GoogleDocsChromeCandidateAccess()
    let truthMode = GoogleDocsSurfaceTruthMode.selectionAnchoredProjection
    let selectionResolver: GoogleDocsChromeSelectionResolver
    let boundaryResolver = GoogleDocsChromeBoundaryResolver()
    let placementReader: GoogleDocsChromePlacementReader
    let injectionMode = GoogleDocsInjectionMode.exactHostProjection

    init() {
        let selectionResolver = GoogleDocsChromeSelectionResolver()
        self.selectionResolver = selectionResolver
        self.placementReader = GoogleDocsChromePlacementReader(
            selectionResolver: selectionResolver
        )
    }
}
