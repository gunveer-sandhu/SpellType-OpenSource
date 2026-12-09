import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct CodexComposeFacts: Equatable {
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
    let selectedRange: CodexTextRange
    let placement: SuggestionPlacement?
    let writingTarget: CodexWritingTarget
    let transcriptEvidence:
        SurfaceContextEvidence<[CodexTranscriptExchange]>
}

struct CodexTextRange: Equatable {
    let location: Int
    let length: Int
}
