import AppKit
import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff

public typealias SurfaceAdapterContextualAdvanceMeasurer =
    @Sendable (
        _ currentLinePrefix: String,
        _ changedText: String,
        _ placement: SuggestionPlacement
    ) -> CGFloat?

/// Surface-owned projection for exact append/backspace mutations whose caret
/// remains on the current inline line.
///
/// AutoComplete owns candidate and display policy. It must not manufacture
/// host geometry from a font approximation. Runtime asks this SurfaceAdapters
/// boundary for an explicitly projected surface instead, and falls back to a
/// non-renderable projected proof whenever wrapping or line movement cannot be
/// proven locally.
public enum SurfaceAdapterSuggestionSurfaceProjector {
    public static func projectKeystroke(
        from surface: SuggestionSurfaceState,
        toRevisionId: UInt64,
        insertedText: String?,
        deletedCount: Int,
        displayReadiness:
            SuggestionKeystrokeProjectionDisplayReadiness,
        contextualAdvanceMeasurer:
            SurfaceAdapterContextualAdvanceMeasurer? = nil
    ) -> SuggestionSurfaceState? {
        if let insertedText,
           !insertedText.isEmpty,
           deletedCount == 0 {
            return projectedSurface(
                from: surface,
                toRevisionId: toRevisionId,
                draft: surface.draft + insertedText,
                mutation: .appended(insertedText),
                displayReadiness: displayReadiness,
                contextualAdvanceMeasurer:
                    contextualAdvanceMeasurer
            )
        }

        if insertedText == nil,
           deletedCount > 0,
           surface.draft.count >= deletedCount {
            let deletedText = String(
                surface.draft.suffix(deletedCount)
            )
            return projectedSurface(
                from: surface,
                toRevisionId: toRevisionId,
                draft: String(
                    surface.draft.dropLast(deletedCount)
                ),
                mutation: .deletedBackward(deletedText),
                displayReadiness: displayReadiness,
                contextualAdvanceMeasurer:
                    contextualAdvanceMeasurer
            )
        }

        return nil
    }

    /// Projects the exact post-injection draft from the live proof that
    /// authorized the host mutation. The revision remains unchanged because
    /// only a later host read may mint a new live revision.
    public static func projectAcceptedText(
        _ text: String,
        from surface: SuggestionSurfaceState,
        contextualAdvanceMeasurer:
            SurfaceAdapterContextualAdvanceMeasurer? = nil
    ) -> SuggestionSurfaceState {
        projectedSurface(
            from: surface,
            toRevisionId: surface.revisionId,
            draft: surface.draft + text,
            mutation: .appended(text),
            displayReadiness: .preserveCurrent,
            contextualAdvanceMeasurer:
                contextualAdvanceMeasurer
        )
    }

    /// A successful host post always proves the exact next draft even when its
    /// next-line geometry cannot be projected. Keep candidate state alive but
    /// suspend rendering and injection until the SurfaceAdapter publishes live
    /// placement proof.
    public static func nonRenderableAcceptedSurface(
        _ text: String,
        from surface: SuggestionSurfaceState
    ) -> SuggestionSurfaceState {
        makeSurface(
            from: surface,
            revisionId: surface.revisionId,
            draft: surface.draft + text,
            placement: nil
        )
    }

    private enum Mutation {
        case appended(String)
        case deletedBackward(String)
    }

    private static func projectedSurface(
        from surface: SuggestionSurfaceState,
        toRevisionId: UInt64,
        draft: String,
        mutation: Mutation,
        displayReadiness:
            SuggestionKeystrokeProjectionDisplayReadiness,
        contextualAdvanceMeasurer:
            SurfaceAdapterContextualAdvanceMeasurer?
    ) -> SuggestionSurfaceState {
        guard displayReadiness == .preserveCurrent,
              let placement = surface.placement,
              let projectedPlacement = projectedPlacement(
                  placement,
                  beforeDraft: surface.draft,
                  afterDraft: draft,
                  mutation: mutation,
                  contextualAdvanceMeasurer:
                      contextualAdvanceMeasurer
              ) else {
            return makeSurface(
                from: surface,
                revisionId: toRevisionId,
                draft: draft,
                placement: nil
            )
        }
        return makeSurface(
            from: surface,
            revisionId: toRevisionId,
            draft: draft,
            placement: projectedPlacement
        )
    }

    private static func makeSurface(
        from surface: SuggestionSurfaceState,
        revisionId: UInt64,
        draft: String,
        placement: SuggestionPlacement?
    ) -> SuggestionSurfaceState {
        let inheritedProjectionBase = surface.proofKind == .projected
            ? surface.projectionBaseDraft ?? surface.draft
            : surface.draft
        // Exact backward deletion may cross the live base from which an
        // earlier append was projected. Such a base can no longer be a prefix
        // of the new draft, so this exact edit becomes the new causal base.
        let projectionBaseDraft = SuggestionTextBytes.hasPrefix(
            draft,
            inheritedProjectionBase
        ) ? inheritedProjectionBase : draft
        return SuggestionSurfaceState(
            surfaceID: surface.surfaceID,
            revisionId: revisionId,
            surroundingContextObservationRevision:
                surface.surroundingContextObservationRevision,
            draft: draft,
            placementReadiness: placement.map {
                .ready($0)
            } ?? .retryableUnavailable,
            canInject: placement != nil && surface.canInject,
            proofKind: .projected,
            projectionBaseDraft: projectionBaseDraft
        )
    }

    private static func projectedPlacement(
        _ placement: SuggestionPlacement,
        beforeDraft: String,
        afterDraft: String,
        mutation: Mutation,
        contextualAdvanceMeasurer:
            SurfaceAdapterContextualAdvanceMeasurer?
    ) -> SuggestionPlacement? {
        let contextualPrefix: String
        let changedText: String
        let direction: CGFloat
        switch mutation {
        case .appended(let text):
            contextualPrefix = currentLineTail(beforeDraft)
            changedText = text
            direction = 1
        case .deletedBackward(let text):
            contextualPrefix = currentLineTail(afterDraft)
            changedText = text
            direction = -1
        }

        guard !changedText.contains(where: \Character.isNewline),
              let advance = contextualAdvance(
                  prefix: contextualPrefix,
                  text: changedText,
                  placement: placement,
                  measurer: contextualAdvanceMeasurer
              ) else {
            return nil
        }

        let remainingWidth = placement.remainingInlineWidth
        if direction > 0,
           advance > remainingWidth + 0.25 {
            // Surface wrapping and next-line placement are host facts. A dumb
            // width estimate cannot authorize geometry across that boundary.
            return nil
        }

        var caretRect = placement.caretRect
        caretRect.origin.x += direction * advance
        guard caretRect.minX.isFinite,
              caretRect.minX >= placement.composeFrame.minX - 0.25,
              caretRect.maxX <= placement.composeFrame.maxX + 0.25 else {
            return nil
        }

        let projectedRemainingWidth: CGFloat
        if direction > 0 {
            projectedRemainingWidth = max(0, remainingWidth - advance)
        } else {
            projectedRemainingWidth = max(0, remainingWidth + advance)
        }

        #if DEBUG
        return SuggestionPlacement(
            composeFrame: placement.composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: projectedRemainingWidth,
            lineHeight: placement.lineHeight,
            fontName: placement.fontName,
            fontSize: placement.fontSize,
            diagnosticFields: placement.diagnosticFields
        )
        #else
        return SuggestionPlacement(
            composeFrame: placement.composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: projectedRemainingWidth,
            lineHeight: placement.lineHeight,
            fontName: placement.fontName,
            fontSize: placement.fontSize
        )
        #endif
    }

    private static func contextualAdvance(
        prefix: String,
        text: String,
        placement: SuggestionPlacement,
        measurer: SurfaceAdapterContextualAdvanceMeasurer?
    ) -> CGFloat? {
        guard !text.isEmpty else { return 0 }
        if let measurer {
            let advance = measurer(prefix, text, placement)
            guard let advance,
                  advance.isFinite,
                  advance >= 0 else {
                return nil
            }
            return advance
        }
        let fontSize = placement.fontSize ??
            placement.lineHeight.flatMap {
                AppKitSuggestionFontResolver
                    .pointSizeFittingDefaultLineHeight(
                        fontName: placement.fontName,
                        lineHeight: $0
                    )
            } ?? NSFont.systemFontSize
        let font = placement.fontName.flatMap {
            NSFont(name: $0, size: fontSize)
        } ?? NSFont.systemFont(ofSize: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
        ]
        let prefixWidth = (prefix as NSString).size(
            withAttributes: attributes
        ).width
        let combinedWidth = ((prefix + text) as NSString).size(
            withAttributes: attributes
        ).width
        let contextualAdvance = combinedWidth - prefixWidth
        guard prefixWidth.isFinite,
              combinedWidth.isFinite,
              contextualAdvance.isFinite,
              contextualAdvance >= 0 else {
            return nil
        }
        return contextualAdvance
    }

    private static func currentLineTail(_ draft: String) -> String {
        let currentLine = draft.split(
            omittingEmptySubsequences: false,
            whereSeparator: \Character.isNewline
        ).last.map(String.init) ?? ""
        return String(currentLine.suffix(64))
    }
}
