struct GoogleDocsSafariCandidateAccess: GoogleDocsCandidateAccessPlanning {
    let discoveryPolicy = GoogleDocsFocusedEditableDiscoveryPolicy
        .focusedWindow
    let cacheMode = GoogleDocsCandidateCacheMode.reusable
    let cachedCandidateValidation =
        GoogleDocsCachedCandidateValidation
            .focusedDocumentTextAreaStructure

    func readPath(
        for purpose: GoogleDocsCandidateReadPurpose
    ) -> GoogleDocsCandidateReadPath {
        switch purpose {
        case .facts, .suggestion:
            return .cachedThenStructural
        case .placement, .injection:
            return .cachedOnly
        }
    }
}
