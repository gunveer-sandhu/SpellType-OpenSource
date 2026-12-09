import SpellTypeSuggestionHandoff

public enum AutocompleteRenderRejectionRecovery: String, Equatable, Sendable {
    case surfaceSettling
    case requiresRefit
    case definitiveContradiction
}

/// Common candidate-lifetime policy for renderer-reported facts.
///
/// SuggestionHandoff and SurfaceAdapters report typed proof failures only.
/// AutoComplete decides whether those facts retain, refit, or retire the
/// current candidate.
public enum AutocompleteRenderRejectionPolicy {
    public static func recovery(
        for reason: SuggestionRenderRejectionReason
    ) -> AutocompleteRenderRejectionRecovery {
        switch reason {
        case .missingPlacement,
             .cannotInject,
             .surfaceReadMissing,
             .supersededRenderClearedPriorDisplay,
             .inputReplayRequiredClear:
            return .surfaceSettling

        case .renderProof(let rejection):
            return recovery(for: rejection)

        case .surfaceIDMismatch,
             .revisionMismatch,
             .expectedDraftMismatch,
             .renderRejected,
             .renderProofRejected,
             .overlayRejected,
             .invalidRenderedSurfaceProof:
            return .definitiveContradiction
        }
    }

    public static func recovery(
        for rejection: SuggestionRenderProofRejection
    ) -> AutocompleteRenderRejectionRecovery {
        switch rejection {
        case .currentSurfaceMissing,
             .surfaceCannotRender,
             .surfacePlacementMissing,
             .currentSurfaceDraftLaggingExpected:
            return .surfaceSettling

        case .placementChangedRequiresRefit:
            return .requiresRefit

        case .wrongSurface,
             .expectedDraftMismatch,
             .projectedDraftMismatch,
             .projectedSurfaceProofMissing,
             .currentSurfaceDraftDiverged,
             .surroundingContextChanged:
            return .definitiveContradiction
        }
    }
}
