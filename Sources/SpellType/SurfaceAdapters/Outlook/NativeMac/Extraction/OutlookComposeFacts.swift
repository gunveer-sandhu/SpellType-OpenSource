import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum OutlookDraftBoundaryProof: String, Equatable {
    case firstDirectDraftNodeEnd
}

struct OutlookComposeProductEvidence: Equatable {
    let subjectFieldEvidence: OutlookSubjectFieldEvidence
    let composerOwnershipProof: OutlookComposerOwnershipProof
    let priorMessageContextEvidence:
        SurfaceContextEvidence<[ContextTextBlock]>
}

struct OutlookComposeFacts: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let role: String
    let domIdentifier: String
    let windowTitle: String
    let userDraft: String
    let selectedRange: OutlookTextRange
    let draftBoundaryProof: OutlookDraftBoundaryProof?
    let productEvidence: OutlookComposeProductEvidence?
    let placement: SuggestionPlacement?
}

struct OutlookTextRange: Equatable {
    let location: Int
    let length: Int
}
