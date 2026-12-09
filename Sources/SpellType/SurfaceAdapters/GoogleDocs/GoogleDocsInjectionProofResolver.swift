import Foundation
import SpellTypeSuggestionHandoff

enum GoogleDocsInjectionProofRequirement: Equatable {
    case standard
    case exactAuthoritativeDraft(String)
}

struct GoogleDocsInjectionProofResolution {
    enum AcceptedPath: String {
        case standard
        case retainedProjected
        case ignorableLiveDraftReadAhead
    }

    let acceptedPath: AcceptedPath?
    let standardProofAccepted: Bool
    let retainedProjectedProofAccepted: Bool
    let ignorableLiveDraftReadAheadAccepted: Bool
    let exactAuthoritativeDraftRequired: Bool
    let exactAuthoritativeDraftConfirmed: Bool
    let rejectionReason: String

    var acceptsInjection: Bool { acceptedPath != nil }

    var diagnosticFields: [String: String] {
        [
            "acceptedProofPath": acceptedPath?.rawValue ?? "none",
            "standardProofAccepted": String(standardProofAccepted),
            "retainedProjectedProofAccepted": String(
                retainedProjectedProofAccepted
            ),
            "ignorableLiveDraftReadAheadAccepted": String(
                ignorableLiveDraftReadAheadAccepted
            ),
            "exactAuthoritativeDraftRequired": String(
                exactAuthoritativeDraftRequired
            ),
            "exactAuthoritativeDraftConfirmed": String(
                exactAuthoritativeDraftConfirmed
            ),
            "proofRejectionPredicate": rejectionReason,
        ]
    }
}

enum GoogleDocsInjectionProofResolver {
    static func canInject(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState
    ) -> Bool {
        resolve(
            liveSurface: liveSurface,
            currentProof: currentProof,
            renderedProof: renderedProof
        ).acceptsInjection
    }

    static func resolve(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        requirement: GoogleDocsInjectionProofRequirement = .standard
    ) -> GoogleDocsInjectionProofResolution {
        let exactAuthoritativeDraftRequired: Bool
        let exactAuthoritativeDraftConfirmed: Bool
        switch requirement {
        case .standard:
            exactAuthoritativeDraftRequired = false
            exactAuthoritativeDraftConfirmed = true
        case .exactAuthoritativeDraft(let expectedDraft):
            exactAuthoritativeDraftRequired = true
            exactAuthoritativeDraftConfirmed =
                liveSurface.proofKind == .live &&
                SuggestionTextBytes.equals(
                    liveSurface.draft,
                    expectedDraft
                ) &&
                SuggestionTextBytes.equals(
                    currentProof.draft,
                    expectedDraft
                )
        }
        let standardProofAccepted = exactAuthoritativeDraftConfirmed &&
            SuggestionInjectionProofResolver.canInject(
                liveSurface: liveSurface,
                currentProof: currentProof,
                renderedProof: renderedProof,
                placementCompatibility: GoogleDocsSuggestionPlacementCompatibility.isInjectionCompatible
            )
        let retainedProjectedProofAccepted =
            !exactAuthoritativeDraftRequired &&
            !standardProofAccepted &&
            canInjectRetainedProjectedProof(
                liveSurface: liveSurface,
                currentProof: currentProof,
                renderedProof: renderedProof
            )
        let ignorableLiveDraftReadAheadAccepted =
            !exactAuthoritativeDraftRequired &&
            !standardProofAccepted &&
            !retainedProjectedProofAccepted &&
            canInjectWithIgnorableLiveDraftReadAhead(
                liveSurface: liveSurface,
                currentProof: currentProof,
                renderedProof: renderedProof
            )
        let acceptedPath: GoogleDocsInjectionProofResolution.AcceptedPath?
        if standardProofAccepted {
            acceptedPath = .standard
        } else if retainedProjectedProofAccepted {
            acceptedPath = .retainedProjected
        } else if ignorableLiveDraftReadAheadAccepted {
            acceptedPath = .ignorableLiveDraftReadAhead
        } else {
            acceptedPath = nil
        }
        return GoogleDocsInjectionProofResolution(
            acceptedPath: acceptedPath,
            standardProofAccepted: standardProofAccepted,
            retainedProjectedProofAccepted:
                retainedProjectedProofAccepted,
            ignorableLiveDraftReadAheadAccepted:
                ignorableLiveDraftReadAheadAccepted,
            exactAuthoritativeDraftRequired:
                exactAuthoritativeDraftRequired,
            exactAuthoritativeDraftConfirmed:
                exactAuthoritativeDraftConfirmed,
            rejectionReason: acceptedPath == nil
                ? (exactAuthoritativeDraftRequired &&
                    !exactAuthoritativeDraftConfirmed
                    ? "exactAuthoritativePriorDraftUnconfirmed"
                    : rejectionReason(
                        liveSurface: liveSurface,
                        currentProof: currentProof,
                        renderedProof: renderedProof
                    ))
                : "none"
        )
    }

    private static func rejectionReason(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState
    ) -> String {
        if liveSurface.surfaceID != currentProof.surfaceID {
            return "liveSurfaceIDMismatch"
        }
        if renderedProof.surfaceID != currentProof.surfaceID {
            return "renderedSurfaceIDMismatch"
        }
        if !currentProof.canInject { return "currentProofCannotInject" }
        if !renderedProof.canInject { return "renderedProofCannotInject" }
        if !liveSurface.canInject { return "liveSurfaceCannotInject" }
        guard let currentPlacement = currentProof.placement else {
            return "currentPlacementMissing"
        }
        guard let renderedPlacement = renderedProof.placement else {
            return "renderedPlacementMissing"
        }
        if !GoogleDocsSuggestionPlacementCompatibility.isInjectionCompatible(
            currentPlacement,
            renderedPlacement
        ) {
            return "currentRenderedCaretOrCapacityIncompatible"
        }
        if currentProof.proofKind == .live {
            if !SuggestionTextBytes.equals(
                liveSurface.draft,
                currentProof.draft
            ) {
                return "liveCurrentDraftMismatch"
            }
            guard let livePlacement = liveSurface.placement else {
                return "livePlacementMissing"
            }
            if !GoogleDocsSuggestionPlacementCompatibility.isInjectionCompatible(
                livePlacement,
                renderedPlacement
            ) {
                return "liveRenderedCaretOrCapacityIncompatible"
            }
            return "standardLiveProofRejected"
        }
        guard let projectionBaseDraft = currentProof.projectionBaseDraft,
              !projectionBaseDraft.isEmpty else {
            return "projectionBaseDraftMissing"
        }
        if !SuggestionTextBytes.hasPrefix(
            currentProof.draft,
            projectionBaseDraft
        ) {
            return "currentDraftMissingProjectionBasePrefix"
        }
        return "projectedDraftProofPathsRejected"
    }

    private static func canInjectRetainedProjectedProof(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState
    ) -> Bool {
        guard currentProof.proofKind == .projected,
              renderedProof.proofKind == .projected,
              liveSurface.surfaceID == currentProof.surfaceID,
              renderedProof.surfaceID == currentProof.surfaceID,
              currentProof.revisionId >= renderedProof.revisionId,
              currentProof.canInject,
              renderedProof.canInject,
              liveSurface.canInject,
              SuggestionTextBytes.equals(
                  currentProof.draft,
                  renderedProof.draft
              ),
              let projectionBaseDraft = currentProof.projectionBaseDraft,
              !projectionBaseDraft.isEmpty,
              SuggestionTextBytes.hasPrefix(
                  currentProof.draft,
                  projectionBaseDraft
              ),
              let currentPlacement = currentProof.placement,
              let renderedPlacement = renderedProof.placement,
              GoogleDocsSuggestionPlacementCompatibility.isInjectionCompatible(
                currentPlacement,
                renderedPlacement
              ),
              liveDraftIsCompatibleWithRetainedProjectedProof(
                liveSurface.draft,
                currentProof: currentProof,
                projectionBaseDraft: projectionBaseDraft
              ) else {
            return false
        }
        return true
    }

    private static func liveDraftIsCompatibleWithRetainedProjectedProof(
        _ liveDraft: String,
        currentProof: SuggestionSurfaceState,
        projectionBaseDraft: String
    ) -> Bool {
        if SuggestionTextBytes.equals(
            liveDraft,
            currentProof.draft
        ) {
            return true
        }
        if SuggestionTextBytes.hasPrefix(
            currentProof.draft,
            liveDraft
        ),
           SuggestionTextBytes.count(liveDraft) >=
            SuggestionTextBytes.count(projectionBaseDraft),
           SuggestionTextBytes.hasPrefix(
               liveDraft,
               projectionBaseDraft
           ) {
            return true
        }
        return GoogleDocsDraftProofCompatibility.hasIgnorableLiveDraftReadAhead(
            liveDraft,
            expectedDraft: currentProof.draft
        )
    }

    private static func canInjectWithIgnorableLiveDraftReadAhead(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState
    ) -> Bool {
        guard currentProof.proofKind == .projected,
              liveSurface.surfaceID == currentProof.surfaceID,
              renderedProof.surfaceID == currentProof.surfaceID,
              currentProof.canInject,
              renderedProof.canInject,
              liveSurface.canInject,
              SuggestionTextBytes.equals(
                  currentProof.draft,
                  renderedProof.draft
              ),
              let projectionBaseDraft = currentProof.projectionBaseDraft,
              !projectionBaseDraft.isEmpty,
              SuggestionTextBytes.hasPrefix(
                  currentProof.draft,
                  projectionBaseDraft
              ),
              let currentPlacement = currentProof.placement,
              let renderedPlacement = renderedProof.placement,
              let livePlacement = liveSurface.placement,
              GoogleDocsSuggestionPlacementCompatibility.isInjectionCompatible(
                currentPlacement,
                renderedPlacement
              ),
              GoogleDocsSuggestionPlacementCompatibility.isInjectionCompatible(
                livePlacement,
                renderedPlacement
              ),
              GoogleDocsDraftProofCompatibility.hasIgnorableLiveDraftReadAhead(
                liveSurface.draft,
                expectedDraft: currentProof.draft
              ) else {
            return false
        }
        return true
    }
}

enum GoogleDocsDraftProofCompatibility {
    static func hasIgnorableLiveDraftReadAhead(
        _ liveDraft: String,
        expectedDraft: String
    ) -> Bool {
        guard let suffix = SuggestionTextBytes.droppingPrefix(
            expectedDraft,
            from: liveDraft
        ),
              !suffix.isEmpty else {
            return false
        }
        guard suffix.utf16.count <= 2 else {
            return false
        }
        return suffix.unicodeScalars.allSatisfy(isIgnorableReadAheadScalar)
    }

    private static func isIgnorableReadAheadScalar(
        _ scalar: Unicode.Scalar
    ) -> Bool {
        if CharacterSet.whitespacesAndNewlines.contains(scalar) {
            return true
        }
        return scalar.value == 0x200B || scalar.value == 0xFEFF
    }
}
