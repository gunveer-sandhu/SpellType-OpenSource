import SpellTypeSurfaceProductContracts

/// Safari assembly root. Its AX evidence and placement calibration remain
/// independent from the corresponding browser implementation.
final class GoogleDocsSafariSurfaceHost: GoogleDocsSurfaceHost {
    let browserKind = GoogleDocsBrowserKind.safari
    let candidateAccess = GoogleDocsSafariCandidateAccess()
    let truthMode = GoogleDocsSurfaceTruthMode.authoritativeReconciliation
    let selectionResolver = GoogleDocsSafariSelectionResolver()
    let boundaryResolver = GoogleDocsSafariBoundaryResolver()
    let placementReader = GoogleDocsSafariPlacementReader()
    let injectionMode = GoogleDocsInjectionMode.unsupported
}
