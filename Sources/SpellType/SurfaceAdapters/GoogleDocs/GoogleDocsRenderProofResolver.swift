import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff

enum GoogleDocsRenderProofSource: String {
    case liveSurface
    case authorizedProofWithLaggingLiveDraft
    case authorizedProofWithLiveDraftReadAhead
    case authorizedProofWithMissingLiveSurface
    case authorizedProjectedProof
}

enum GoogleDocsRenderPlacementSource: String {
    case livePlacementProof
    case currentSurface
    case exactLocalProjection
}

struct GoogleDocsRenderProofResolution {
    let surface: SuggestionSurfaceState
    let renderPlacement: SuggestionPlacement
    let source: GoogleDocsRenderProofSource
    let renderPlacementSource: GoogleDocsRenderPlacementSource
    let currentSurface: SuggestionSurfaceState?
    let livePlacementProof: GoogleDocsPlacementProof?

    var usedFallback: Bool {
        switch source {
        case .liveSurface:
            return false
        case .authorizedProofWithLaggingLiveDraft,
             .authorizedProofWithLiveDraftReadAhead,
             .authorizedProofWithMissingLiveSurface,
             .authorizedProjectedProof:
            return true
        }
    }
}

enum GoogleDocsRenderProofAttempt {
    case ready(GoogleDocsRenderProofResolution)
    case placementChanged(SuggestionSurfaceState)
    case rejected(SuggestionRenderProofRejection)
}

enum GoogleDocsRenderProofResolver {
    static func resolveAttempt(
        surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState?,
        livePlacementProof: GoogleDocsPlacementProof?,
        requiredInlineWidth: CGFloat
    ) -> GoogleDocsRenderProofAttempt {
        guard let resolution = resolveWithoutFinalFitValidation(
            surfaceProof: surfaceProof,
            expectedDraft: expectedDraft,
            currentSurface: currentSurface,
            livePlacementProof: livePlacementProof,
            requiredInlineWidth: requiredInlineWidth
        ) else {
            return .rejected(rejectionFact(
                surfaceProof: surfaceProof,
                expectedDraft: expectedDraft,
                currentSurface: currentSurface,
                requiredInlineWidth: requiredInlineWidth
            ))
        }
        if let fittedPlacement = surfaceProof.placement,
           SuggestionRenderPlacementCompatibility.isCompatible(
               resolution.renderPlacement,
               fittedPlacement,
               requiredInlineWidth: requiredInlineWidth
           ) {
            return .ready(resolution)
        }
        if SuggestionTextBytes.equals(
            resolution.surface.draft,
            expectedDraft
        ),
           resolution.surface.canInject {
            return .placementChanged(SuggestionSurfaceState(
                surfaceID: resolution.surface.surfaceID,
                revisionId: resolution.surface.revisionId,
                surroundingContextObservationRevision:
                    resolution.surface
                        .surroundingContextObservationRevision,
                draft: resolution.surface.draft,
                placement: resolution.renderPlacement,
                canInject: true,
                proofKind: resolution.surface.proofKind,
                projectionBaseDraft: resolution.surface.projectionBaseDraft
            ))
        }
        return .rejected(rejectionFact(
            surfaceProof: surfaceProof,
            expectedDraft: expectedDraft,
            currentSurface: currentSurface,
            requiredInlineWidth: requiredInlineWidth
        ))
    }

    static func resolve(
        surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState?,
        livePlacementProof: GoogleDocsPlacementProof?,
        requiredInlineWidth: CGFloat
    ) -> GoogleDocsRenderProofResolution? {
        guard let resolution = resolveWithoutFinalFitValidation(
            surfaceProof: surfaceProof,
            expectedDraft: expectedDraft,
            currentSurface: currentSurface,
            livePlacementProof: livePlacementProof,
            requiredInlineWidth: requiredInlineWidth
        ),
              let fittedPlacement = surfaceProof.placement,
              SuggestionRenderPlacementCompatibility.isCompatible(
                  resolution.renderPlacement,
                  fittedPlacement,
                  requiredInlineWidth: requiredInlineWidth
              ) else {
            return nil
        }
        return resolution
    }

    private static func rejectionFact(
        surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState?,
        requiredInlineWidth: CGFloat
    ) -> SuggestionRenderProofRejection {
        guard surfaceProof.canInject else {
            return .surfaceCannotRender
        }
        guard surfaceProof.placement != nil else {
            return .surfacePlacementMissing
        }
        guard SuggestionTextBytes.equals(
            surfaceProof.draft,
            expectedDraft
        ) else {
            return surfaceProof.proofKind == .projected
                ? .projectedDraftMismatch
                : .expectedDraftMismatch
        }
        guard let currentSurface else {
            return .currentSurfaceMissing
        }
        switch SuggestionRenderProofResolver.resolve(
            surfaceProof: surfaceProof,
            expectedDraft: expectedDraft,
            currentSurface: currentSurface,
            requiredInlineWidth: requiredInlineWidth
        ) {
        case .ready:
            // Google Docs additionally validates its fresh DOM/AX placement
            // proof and font metrics. If those cannot preserve the fitted
            // contract, AutoComplete must refit from the next live proof.
            return .placementChangedRequiresRefit
        case .placementChanged:
            return .placementChangedRequiresRefit
        case .rejected(let rejection):
            return rejection
        }
    }

    private static func resolveWithoutFinalFitValidation(
        surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState?,
        livePlacementProof: GoogleDocsPlacementProof?,
        requiredInlineWidth: CGFloat
    ) -> GoogleDocsRenderProofResolution? {
        guard canRenderAuthorizedSurfaceProof(surfaceProof, expectedDraft: expectedDraft),
              let surfacePlacement = surfaceProof.placement else {
            return nil
        }

        if let currentSurface {
            switch SuggestionRenderProofResolver.resolve(
                surfaceProof: surfaceProof,
                expectedDraft: expectedDraft,
                currentSurface: currentSurface,
                requiredInlineWidth: requiredInlineWidth
            ) {
            case .ready(let resolvedSurface):
                if SuggestionTextBytes.equals(
                    currentSurface.draft,
                    expectedDraft
                ) {
                    return resolutionUsingFreshLivePlacement(
                        surface: currentSurface,
                        source: .liveSurface,
                        currentSurface: currentSurface,
                        livePlacementProof: livePlacementProof,
                        referencePlacement: currentSurface.placement
                    )
                }
                if resolvedSurface == surfaceProof {
                    if canUseAuthorizedProofWhenRenderReadLags(
                        surfaceProof,
                        expectedDraft: expectedDraft,
                        currentSurface: currentSurface
                    ) {
                        return laggingDraftResolution(
                            surface: surfaceProof,
                            renderPlacement: surfacePlacement,
                            source: .authorizedProofWithLaggingLiveDraft,
                            currentSurface: currentSurface,
                            livePlacementProof: livePlacementProof
                        )
                    }
                    if canUseAuthorizedProofWhenLiveDraftReadsAhead(
                        surfaceProof,
                        expectedDraft: expectedDraft,
                        currentSurface: currentSurface,
                        livePlacementProof: livePlacementProof
                    ) {
                        return resolutionUsingFreshLivePlacement(
                            surface: surfaceProof,
                            source: .authorizedProofWithLiveDraftReadAhead,
                            currentSurface: currentSurface,
                            livePlacementProof: livePlacementProof,
                            referencePlacement: surfacePlacement
                        )
                    }
                    guard canUseAuthorizedProjectedProof(
                        surfaceProof,
                        expectedDraft: expectedDraft,
                        currentSurface: currentSurface,
                        livePlacementProof: livePlacementProof
                    ) else {
                        return nil
                    }
                    return authorizedProjectedResolution(
                        surface: surfaceProof,
                        renderPlacement: surfacePlacement,
                        source: .authorizedProjectedProof,
                        currentSurface: currentSurface,
                        livePlacementProof: livePlacementProof
                    )
                }
                return resolutionUsingFreshLivePlacement(
                    surface: resolvedSurface,
                    source: .liveSurface,
                    currentSurface: currentSurface,
                    livePlacementProof: livePlacementProof,
                    referencePlacement: resolvedSurface.placement
                )
            case .placementChanged(let resolvedSurface):
                return resolutionUsingFreshLivePlacement(
                    surface: resolvedSurface,
                    source: .liveSurface,
                    currentSurface: currentSurface,
                    livePlacementProof: livePlacementProof,
                    referencePlacement: resolvedSurface.placement
                )
            case .rejected:
                if canUseAuthorizedProofWhenRenderReadLags(
                    surfaceProof,
                    expectedDraft: expectedDraft,
                    currentSurface: currentSurface
                ) {
                    return laggingDraftResolution(
                        surface: surfaceProof,
                        renderPlacement: surfacePlacement,
                        source: .authorizedProofWithLaggingLiveDraft,
                        currentSurface: currentSurface,
                        livePlacementProof: livePlacementProof
                    )
                }
                if canUseAuthorizedProofWhenLiveDraftReadsAhead(
                    surfaceProof,
                    expectedDraft: expectedDraft,
                    currentSurface: currentSurface,
                    livePlacementProof: livePlacementProof
                ) {
                    return resolutionUsingFreshLivePlacement(
                        surface: surfaceProof,
                        source: .authorizedProofWithLiveDraftReadAhead,
                        currentSurface: currentSurface,
                        livePlacementProof: livePlacementProof,
                        referencePlacement: surfacePlacement
                    )
                }
                guard canUseAuthorizedProjectedProof(
                    surfaceProof,
                    expectedDraft: expectedDraft,
                    currentSurface: currentSurface,
                    livePlacementProof: livePlacementProof
                ) else {
                    return nil
                }
                return authorizedProjectedResolution(
                    surface: surfaceProof,
                    renderPlacement: surfacePlacement,
                    source: .authorizedProjectedProof,
                    currentSurface: currentSurface,
                    livePlacementProof: livePlacementProof
                )
            }
        }

        if canUseAuthorizedProofWhenLiveSurfaceIsMissing(
            surfaceProof,
            livePlacementProof: livePlacementProof
        ) {
            return resolutionUsingFreshLivePlacement(
                surface: surfaceProof,
                source: .authorizedProofWithMissingLiveSurface,
                currentSurface: nil,
                livePlacementProof: livePlacementProof,
                referencePlacement: surfacePlacement
            )
        }
        return nil
    }

    private static func authorizedProjectedResolution(
        surface: SuggestionSurfaceState,
        renderPlacement: SuggestionPlacement,
        source: GoogleDocsRenderProofSource,
        currentSurface: SuggestionSurfaceState?,
        livePlacementProof: GoogleDocsPlacementProof?
    ) -> GoogleDocsRenderProofResolution? {
        return resolutionUsingFreshLivePlacement(
            surface: surface,
            source: source,
            currentSurface: currentSurface,
            livePlacementProof: livePlacementProof,
            referencePlacement: renderPlacement
        )
    }

    private static func laggingDraftResolution(
        surface: SuggestionSurfaceState,
        renderPlacement: SuggestionPlacement,
        source: GoogleDocsRenderProofSource,
        currentSurface: SuggestionSurfaceState,
        livePlacementProof: GoogleDocsPlacementProof?
    ) -> GoogleDocsRenderProofResolution? {
        let freshestReadPlacement: SuggestionPlacement?
        if let livePlacementProof {
            guard livePlacementProof.surfaceID == surface.surfaceID,
                  GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
                      livePlacementProof.placement,
                      renderPlacement
                  ) else {
                return nil
            }
            freshestReadPlacement = livePlacementProof.placement
        } else {
            freshestReadPlacement = currentSurface.placement
        }

        if let freshestReadPlacement,
           isValidatedForwardInlineProjection(
               renderPlacement,
               from: freshestReadPlacement
           ) {
            return exactLocalProjectionResolution(
                surface: surface,
                renderPlacement: renderPlacement,
                source: source,
                currentSurface: currentSurface,
                livePlacementProof: livePlacementProof
            )
        }

        return resolutionUsingFreshLivePlacement(
            surface: surface,
            source: source,
            currentSurface: currentSurface,
            livePlacementProof: livePlacementProof,
            referencePlacement: renderPlacement
        )
    }

    /// A projected proof may preserve old geometry while only advancing its
    /// draft. Treat it as a physical projection only when its inline movement
    /// is internally consistent with the freshest placement read.
    private static func isValidatedForwardInlineProjection(
        _ projected: SuggestionPlacement,
        from live: SuggestionPlacement
    ) -> Bool {
        let coordinateTolerance: CGFloat = 0.75
        let widthTolerance: CGFloat = 1
        guard abs(projected.composeFrame.minX - live.composeFrame.minX) <= coordinateTolerance,
              abs(projected.composeFrame.minY - live.composeFrame.minY) <= coordinateTolerance,
              abs(projected.composeFrame.width - live.composeFrame.width) <= coordinateTolerance,
              abs(projected.composeFrame.height - live.composeFrame.height) <= coordinateTolerance,
              abs(projected.caretRect.minY - live.caretRect.minY) <= coordinateTolerance,
              abs(projected.caretRect.width - live.caretRect.width) <= coordinateTolerance,
              abs(projected.caretRect.height - live.caretRect.height) <= coordinateTolerance else {
            return false
        }

        let caretAdvance = projected.caretRect.minX - live.caretRect.minX
        let remainingWidthReduction = live.remainingInlineWidth - projected.remainingInlineWidth
        return caretAdvance > coordinateTolerance &&
            remainingWidthReduction > 0 &&
            abs(caretAdvance - remainingWidthReduction) <= widthTolerance
    }

    private static func resolutionUsingFreshLivePlacement(
        surface: SuggestionSurfaceState,
        source: GoogleDocsRenderProofSource,
        currentSurface: SuggestionSurfaceState?,
        livePlacementProof: GoogleDocsPlacementProof?,
        referencePlacement: SuggestionPlacement?
    ) -> GoogleDocsRenderProofResolution? {
        guard let referencePlacement else { return nil }
        if let livePlacementProof,
           livePlacementProof.surfaceID == surface.surfaceID,
           GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
               livePlacementProof.placement,
               referencePlacement
            ) {
            let renderPlacement = placementRefreshingGeometry(
                livePlacementProof.placement,
                preservingStyleFrom: referencePlacement
            )
            return GoogleDocsRenderProofResolution(
                surface: surfaceProof(
                    surface,
                    replacingPlacementWith: renderPlacement
                ),
                renderPlacement: renderPlacement,
                source: source,
                renderPlacementSource: .livePlacementProof,
                currentSurface: currentSurface,
                livePlacementProof: livePlacementProof
            )
        }
        if let currentSurface,
           currentSurface.surfaceID == surface.surfaceID,
           let currentPlacement = currentSurface.placement,
           GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
               currentPlacement,
               referencePlacement
            ) {
            let renderPlacement = placementRefreshingGeometry(
                currentPlacement,
                preservingStyleFrom: referencePlacement
            )
            return GoogleDocsRenderProofResolution(
                surface: surfaceProof(surface, replacingPlacementWith: renderPlacement),
                renderPlacement: renderPlacement,
                source: source,
                renderPlacementSource: .currentSurface,
                currentSurface: currentSurface,
                livePlacementProof: livePlacementProof
            )
        }
        return nil
    }

    private static func placementRefreshingGeometry(
        _ fresh: SuggestionPlacement,
        preservingStyleFrom reference: SuggestionPlacement
    ) -> SuggestionPlacement {
        SuggestionPlacement(
            composeFrame: fresh.composeFrame,
            caretRect: fresh.caretRect,
            remainingInlineWidth: fresh.remainingInlineWidth,
            lineHeight: fresh.lineHeight ?? reference.lineHeight,
            fontName: fresh.fontName ?? reference.fontName,
            fontSize: fresh.fontSize ?? reference.fontSize
        )
    }

    private static func exactLocalProjectionResolution(
        surface: SuggestionSurfaceState,
        renderPlacement: SuggestionPlacement,
        source: GoogleDocsRenderProofSource,
        currentSurface: SuggestionSurfaceState?,
        livePlacementProof: GoogleDocsPlacementProof?
    ) -> GoogleDocsRenderProofResolution {
        GoogleDocsRenderProofResolution(
            surface: surfaceProof(surface, replacingPlacementWith: renderPlacement),
            renderPlacement: renderPlacement,
            source: source,
            renderPlacementSource: .exactLocalProjection,
            currentSurface: currentSurface,
            livePlacementProof: livePlacementProof
        )
    }

    private static func surfaceProof(
        _ surface: SuggestionSurfaceState,
        replacingPlacementWith placement: SuggestionPlacement
    ) -> SuggestionSurfaceState {
        SuggestionSurfaceState(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            surroundingContextObservationRevision:
                surface.surroundingContextObservationRevision,
            draft: surface.draft,
            placement: placement,
            canInject: surface.canInject,
            proofKind: surface.proofKind,
            projectionBaseDraft: surface.projectionBaseDraft
        )
    }

    private static func canRenderAuthorizedSurfaceProof(
        _ surfaceProof: SuggestionSurfaceState,
        expectedDraft: String
    ) -> Bool {
        SuggestionTextBytes.equals(
            surfaceProof.draft,
            expectedDraft
        ) &&
            surfaceProof.canInject &&
            surfaceProof.placement != nil
    }

    private static func canUseAuthorizedProofWhenLiveSurfaceIsMissing(
        _ surfaceProof: SuggestionSurfaceState,
        livePlacementProof: GoogleDocsPlacementProof?
    ) -> Bool {
        guard let surfacePlacement = surfaceProof.placement,
              let livePlacementProof,
              livePlacementProof.surfaceID == surfaceProof.surfaceID else {
            return false
        }
        return GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
            livePlacementProof.placement,
            surfacePlacement
        )
    }

    private static func canUseAuthorizedProofWhenRenderReadLags(
        _ surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState
    ) -> Bool {
        guard surfaceProof.proofKind == .projected,
              surfaceProof.surfaceID == currentSurface.surfaceID,
              surfaceProof.canInject,
              currentSurface.canInject,
              let surfacePlacement = surfaceProof.placement,
              let currentPlacement = currentSurface.placement,
              GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
                currentPlacement,
                surfacePlacement
              ),
              let projectionBaseDraft = surfaceProof.projectionBaseDraft,
              !projectionBaseDraft.isEmpty,
              SuggestionTextBytes.hasPrefix(
                  expectedDraft,
                  projectionBaseDraft
              ),
              SuggestionTextBytes.count(currentSurface.draft) >=
                  SuggestionTextBytes.count(projectionBaseDraft),
              SuggestionTextBytes.hasPrefix(
                  currentSurface.draft,
                  projectionBaseDraft
              ),
              SuggestionTextBytes.hasPrefix(
                  expectedDraft,
                  currentSurface.draft
              ),
              SuggestionTextBytes.count(currentSurface.draft) <
                  SuggestionTextBytes.count(expectedDraft) else {
            return false
        }
        return true
    }

    private static func canUseAuthorizedProofWhenLiveDraftReadsAhead(
        _ surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState,
        livePlacementProof: GoogleDocsPlacementProof?
    ) -> Bool {
        guard surfaceProof.proofKind == .projected,
              surfaceProof.surfaceID == currentSurface.surfaceID,
              surfaceProof.canInject,
              currentSurface.canInject,
              let surfacePlacement = surfaceProof.placement,
              let projectionBaseDraft = surfaceProof.projectionBaseDraft,
              !projectionBaseDraft.isEmpty,
              SuggestionTextBytes.hasPrefix(
                  expectedDraft,
                  projectionBaseDraft
              ),
              GoogleDocsDraftProofCompatibility.hasIgnorableLiveDraftReadAhead(
                currentSurface.draft,
                expectedDraft: expectedDraft
              ) else {
            return false
        }
        if let currentPlacement = currentSurface.placement {
            return GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
                currentPlacement,
                surfacePlacement
            )
        }
        guard let livePlacementProof,
              livePlacementProof.surfaceID == surfaceProof.surfaceID else {
            return false
        }
        return GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
            livePlacementProof.placement,
            surfacePlacement
        )
    }

    private static func canUseAuthorizedProjectedProof(
        _ surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState?,
        livePlacementProof: GoogleDocsPlacementProof?
    ) -> Bool {
        guard surfaceProof.proofKind == .projected,
              SuggestionTextBytes.equals(
                  surfaceProof.draft,
                  expectedDraft
              ),
              surfaceProof.canInject,
              let surfacePlacement = surfaceProof.placement,
              let projectionBaseDraft = surfaceProof.projectionBaseDraft,
              !projectionBaseDraft.isEmpty,
              SuggestionTextBytes.hasPrefix(
                  expectedDraft,
                  projectionBaseDraft
              ) else {
            return false
        }

        if let currentSurface {
            guard currentSurface.surfaceID == surfaceProof.surfaceID,
                  currentSurface.canInject,
                  currentDraftIsCompatibleWithProjectedProof(
                    currentSurface.draft,
                    expectedDraft: expectedDraft,
                    projectionBaseDraft: projectionBaseDraft
                  ) else {
                return false
            }
            if let currentPlacement = currentSurface.placement {
                return GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
                    currentPlacement,
                    surfacePlacement
                )
            }
            guard let livePlacementProof else { return false }
            guard livePlacementProof.surfaceID == surfaceProof.surfaceID else {
                return false
            }
            return GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
                livePlacementProof.placement,
                surfacePlacement
            )
        }

        guard let livePlacementProof,
              livePlacementProof.surfaceID == surfaceProof.surfaceID else {
            return false
        }
        return GoogleDocsSuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
            livePlacementProof.placement,
            surfacePlacement
        )
    }

    private static func currentDraftIsCompatibleWithProjectedProof(
        _ currentDraft: String,
        expectedDraft: String,
        projectionBaseDraft: String
    ) -> Bool {
        if SuggestionTextBytes.equals(currentDraft, expectedDraft) {
            return true
        }
        return SuggestionTextBytes.hasPrefix(expectedDraft, currentDraft) &&
            SuggestionTextBytes.count(currentDraft) >=
                SuggestionTextBytes.count(projectionBaseDraft) &&
            SuggestionTextBytes.hasPrefix(
                currentDraft,
                projectionBaseDraft
            ) &&
            SuggestionTextBytes.count(currentDraft) <
                SuggestionTextBytes.count(expectedDraft)
    }

}
