import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct WhatsAppComposeFacts: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let role: String
    let description: String
    let identifier: String
    let windowTitle: String
    let rawDraft: String
    let selectedRange: WhatsAppTextRange
    let transcriptIdentityEvidence:
        WhatsAppTranscriptIdentityEvidence
    let placement: SuggestionPlacement?
    let contextEvidence:
        SurfaceContextEvidence<[WhatsAppContextTextBlock]>
}

struct WhatsAppTextRange: Equatable {
    let location: Int
    let length: Int
}

struct WhatsAppContextTextBlock: Equatable, Sendable {
    let rawText: String
    let frame: CGRect?
    let proximityRank: Int
}
