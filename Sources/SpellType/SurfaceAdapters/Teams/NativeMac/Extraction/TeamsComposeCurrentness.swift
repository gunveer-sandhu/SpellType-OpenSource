enum TeamsComposeCurrentness {
    static func isRenderableAtDraftEnd(_ facts: TeamsComposeFacts) -> Bool {
        guard SurfaceAdapterTextSelection.isCollapsed(length: facts.draftSelection.length) else {
            return false
        }
        let draftEnd = facts.draft.utf16.count
        if SurfaceAdapterTextSelection.isAtUTF16End(
            location: facts.draftSelection.location,
            text: facts.draft
        ) {
            return true
        }
        guard facts.quotedPrefixEvidence != nil else {
            return false
        }
        return abs(facts.draftSelection.location - draftEnd) <= TeamsExtractionDefaults.quoteReplyCaretToleranceUTF16
    }
}
