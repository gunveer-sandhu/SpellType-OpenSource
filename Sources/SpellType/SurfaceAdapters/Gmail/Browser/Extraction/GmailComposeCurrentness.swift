import Foundation

enum GmailComposeCurrentness {
    static func isRenderableAtDraftEnd(_ facts: GmailComposeFacts) -> Bool {
        facts.draftBoundaryProof != nil &&
            SurfaceAdapterTextSelection.isCollapsedAtUTF16End(
            location: facts.selectedRange.location,
            length: facts.selectedRange.length,
            text: facts.userDraft
        )
    }
}
