import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct MessagesComposeFacts: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let role: String
    let description: String
    let placeholder: String
    let identifier: String
    let help: String
    let windowTitle: String
    let rawDraft: String
    let selectedRange: MessagesTextRange
    let placement: SuggestionPlacement?
    let transcriptEvidence:
        SurfaceContextEvidence<MessagesTranscriptContext>
}

struct MessagesTextRange: Equatable {
    let location: Int
    let length: Int
}

struct MessagesContextTextBlock: Equatable, Sendable {
    let kind: MessagesTranscriptBlockKind
    let rawDescription: String
    let frame: CGRect?
    let proximityRank: Int
}
