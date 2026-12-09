import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct SlackComposeFacts: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let role: String
    let description: String
    let windowTitle: String
    let rawDraft: String
    let selectedRange: SlackComposeTextRange
    let ghostPlacementArea: SuggestionPlacement?
    let contextEvidence:
        SurfaceContextEvidence<SlackContextObservation>

    init(
        surfaceID: String,
        revisionId: UInt64,
        role: String,
        description: String,
        windowTitle: String,
        rawDraft: String,
        selectedRange: SlackComposeTextRange,
        ghostPlacementArea: SuggestionPlacement?,
        contextEvidence:
            SurfaceContextEvidence<SlackContextObservation>
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.role = role
        self.description = description
        self.windowTitle = windowTitle
        self.rawDraft = rawDraft
        self.selectedRange = selectedRange
        self.ghostPlacementArea = ghostPlacementArea
        self.contextEvidence = contextEvidence
    }
}

struct SlackContextObservation: Equatable, Sendable {
    let blocks: [SlackContextTextBlock]
    let currentUserIdentity:
        SlackCurrentUserIdentityEvidence
}

struct SlackContextTextBlock: Equatable, Sendable {
    let rawTextFragments: [String]
    let authorEvidence: SlackContextAuthorEvidence
    let frame: CGRect
    let proximityRank: Int

    init(
        rawTextFragments: [String],
        authorEvidence: SlackContextAuthorEvidence,
        frame: CGRect,
        proximityRank: Int
    ) {
        self.rawTextFragments = rawTextFragments
        self.authorEvidence = authorEvidence
        self.frame = frame
        self.proximityRank = proximityRank
    }
}

struct SlackComposeTextRange: Equatable {
    let location: Int
    let length: Int

    init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}
