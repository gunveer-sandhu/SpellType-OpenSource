import SpellTypeSurfaceProductContracts

/// Builds the shared Google Docs product-writing contract.
enum GoogleDocsSurfaceProductContractBuilder {
    static func build(from facts: GoogleDocsComposeFacts) -> GoogleDocsSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              !facts.userDraft.isEmpty,
              GoogleDocsComposeCurrentness.isRenderable(facts) else {
            return nil
        }

        return GoogleDocsSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            browserKind: facts.browserKind,
            pageURL: facts.pageURL,
            userDraft: facts.userDraft,
            draftSource: facts.draftSource
        )
    }
}
