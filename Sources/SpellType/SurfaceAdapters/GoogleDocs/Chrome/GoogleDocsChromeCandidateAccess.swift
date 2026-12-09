struct GoogleDocsChromeCandidateAccess: GoogleDocsCandidateAccessPlanning {
    let discoveryPolicy = GoogleDocsFocusedEditableDiscoveryPolicy
        .boundedFocusedAncestryWithTerminalOwnership
    let cacheMode = GoogleDocsCandidateCacheMode.reusable
    let cachedCandidateValidation =
        GoogleDocsCachedCandidateValidation
            .domIdentifiedEditorStructure

    func readPath(
        for purpose: GoogleDocsCandidateReadPurpose
    ) -> GoogleDocsCandidateReadPath {
        switch purpose {
        case .placement:
            return .cachedOnly
        case .facts(let inputBuffer):
            if inputBuffer.truthScopeID != nil,
               inputBuffer.surfaceReadIntent == .cachedStructureOnly {
                return .cachedOnly
            }
            return .cachedThenStructural
        case .suggestion(let inputBuffer):
            let isScoped = inputBuffer.surfaceID != nil ||
                inputBuffer.baseDraft != nil ||
                !inputBuffer.text.isEmpty ||
                (
                    inputBuffer.truthScopeID != nil &&
                    inputBuffer.surfaceReadIntent == .cachedStructureOnly
                )
            return isScoped ? .cachedOnly : .structural
        case .injection(let inputBuffer):
            return inputBuffer.projectedSelectionProof == nil
                ? .structural
                : .cachedOnly
        }
    }
}
