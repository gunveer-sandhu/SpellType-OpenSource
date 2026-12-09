import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct GmailComposeFacts: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let surroundingContextObservationRevision: UInt64?
    let browserKind: GmailBrowserKind
    let pageURL: String
    let role: String
    let bodyDescription: String
    let windowTitle: String
    let webAreaTitle: String
    let subject: String
    let rawBody: String
    let userDraft: String
    let rawPostCaretContext: String
    let priorMessageContextEvidence:
        SurfaceContextEvidence<[ContextTextBlock]>
    let responseModeProof: GmailResponseModeProof
    let composerPresentation: GmailComposerPresentation
    let composerOwnershipProof: GmailComposerOwnershipProof
    let composerPresentationProof: String
    let selectedRange: GmailTextRange
    let draftBoundaryProof: GmailDraftBoundaryProof?
    let placement: SuggestionPlacement?
}

enum GmailDraftBoundaryProof: String, Equatable {
    case structurallyEmpty
    case bodyValueEnd
    case safariTrailingAXWhitespaceArtifact
    case chromeDirectChildrenBoundary
}

enum GmailComposerPresentationResolver {
    private static let inlineResponseComposerClass = "aO9"
    private static let baselineComposerClasses: Set<String> = [
        "Am",
        "aiL",
        "Al",
        "editable",
        "LW-avf",
        "tS-tW",
    ]

    static func presentation(
        composerDOMClasses: [String]
    ) -> GmailComposerPresentation {
        let classSet = Set(composerDOMClasses)
        guard baselineComposerClasses.isSubset(of: classSet) else {
            return .unknown
        }
        return classSet.contains(inlineResponseComposerClass)
            ? .inlineResponse
            : .standalone
    }

    static func proofSource(
        composerDOMClasses: [String]
    ) -> String {
        switch presentation(composerDOMClasses: composerDOMClasses) {
        case .inlineResponse:
            return "inlineResponseComposerClass"
        case .standalone:
            return "standaloneComposerClassSet"
        case .unknown:
            return "composerClassProofMissing"
        }
    }
}

struct GmailTextRange: Equatable {
    let location: Int
    let length: Int
}
