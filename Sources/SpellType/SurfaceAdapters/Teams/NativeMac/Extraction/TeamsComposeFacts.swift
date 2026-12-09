import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct TeamsComposeFacts: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let role: String
    let description: String
    let title: String
    let placeholder: String
    let domIdentifier: String
    let chromeAXNodeID: String?
    let windowTitle: String
    let rawDraft: String
    let draft: String
    let selectedRange: TeamsTextRange
    let draftSelection: TeamsTextRange
    let quotedPrefixEvidence: TeamsQuotedPrefixEvidence?
    let placement: SuggestionPlacement?
    let contextEvidence:
        SurfaceContextEvidence<[TeamsContextTextBlock]>
}

struct TeamsTextRange: Equatable {
    let location: Int
    let length: Int
}

struct TeamsContextTextBlock: Equatable, Sendable {
    let kind: TeamsTranscriptMessageKind
    let rawAuthorFragments: [String]
    let rawContentFragments: [String]
    let frame: CGRect?
    let proximityRank: Int
}
