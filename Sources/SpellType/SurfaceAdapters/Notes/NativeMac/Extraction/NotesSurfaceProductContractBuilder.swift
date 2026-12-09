import SpellTypeSurfaceProductContracts

struct NotesSurfaceProductContractBuilder {
    static func build(from facts: NotesComposeFacts) -> NotesSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              NotesComposeCurrentness.isRenderableAtDraftEnd(facts) else {
            return nil
        }

        return NotesSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            userDraft: facts.draft
        )
    }
}
