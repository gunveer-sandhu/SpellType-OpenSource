import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct ChatGPTComposeFacts: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let role: String
    let subrole: String
    let description: String
    let title: String
    let placeholder: String
    let identifier: String
    let help: String
    let windowTitle: String
    let domClasses: [String]
    let rawDraft: String
    let draft: String
    let draftRepresentation: ChatGPTComposeDraftRepresentation
    let selectedRange: ChatGPTTextRange
    let placement: SuggestionPlacement?
    let caretBoundaryProof: ChatGPTCaretBoundaryProof?
    let transcriptEvidence:
        SurfaceContextEvidence<[AgentTranscriptMessageEvidence]>
}

enum ChatGPTCaretBoundaryProof: String, Equatable {
    case selectedRangeAtDraftEnd
    case selectedTextMarkerMatchesDraftEnd
}

struct ChatGPTTextRange: Equatable {
    let location: Int
    let length: Int
}
