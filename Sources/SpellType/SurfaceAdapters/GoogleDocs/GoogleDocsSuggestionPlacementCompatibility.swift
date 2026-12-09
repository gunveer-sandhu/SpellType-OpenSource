import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff

enum GoogleDocsSuggestionPlacementCompatibility {
    static func isCompatible(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement
    ) -> Bool {
        guard hasCompatiblePositionAndStyle(current, rendered) else {
            return false
        }
        let scale = styleAwareCompatibilityScale(current, rendered)
        let widthTolerance = max(12, scale)
        return abs(current.remainingInlineWidth - rendered.remainingInlineWidth) <= widthTolerance
    }

    static func isInjectionCompatible(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement
    ) -> Bool {
        // Font metrics protect reuse of already-rendered glyphs, but Tab posts
        // only pre-authorized text. A transient Docs font-size read must not
        // swallow that acceptance when route, draft, and caret geometry still
        // prove the same insertion point.
        guard hasCompatibleCaretGeometry(current, rendered) else { return false }
        // Injection deliberately ignores font/style drift, so those ignored
        // metrics must not widen its capacity tolerance either.
        let scale = caretGeometryScale(current, rendered)
        let widthTolerance = max(12, scale)
        return current.remainingInlineWidth + widthTolerance >= rendered.remainingInlineWidth
    }

    static func hasCompatiblePositionAndStyle(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement
    ) -> Bool {
        guard fontNamesAreCompatible(current.fontName, rendered.fontName),
              fontSizesAreCompatible(current.fontSize, rendered.fontSize),
              lineHeightsAreCompatible(current.lineHeight, rendered.lineHeight) else {
            return false
        }
        return hasCompatibleCaretGeometry(current, rendered)
    }

    private static func hasCompatibleCaretGeometry(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement
    ) -> Bool {
        // Keep this tolerance derived exclusively from the geometry being
        // compared. Font size and line height are ignored for injection and
        // therefore cannot make a displaced caret look compatible.
        let scale = caretGeometryScale(current, rendered)
        let positionTolerance = max(6, scale * 0.35)
        let sizeTolerance = max(6, scale * 0.5)
        return abs(current.caretRect.minX - rendered.caretRect.minX) <= positionTolerance &&
            abs(current.caretRect.minY - rendered.caretRect.minY) <= positionTolerance &&
            abs(current.caretRect.width - rendered.caretRect.width) <= sizeTolerance &&
            abs(current.caretRect.height - rendered.caretRect.height) <= sizeTolerance
    }

    private static func styleAwareCompatibilityScale(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement
    ) -> CGFloat {
        max(
            current.lineHeight ?? 0,
            rendered.lineHeight ?? 0,
            current.fontSize ?? 0,
            rendered.fontSize ?? 0,
            current.caretRect.height,
            rendered.caretRect.height,
            12
        )
    }

    private static func caretGeometryScale(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement
    ) -> CGFloat {
        max(
            current.caretRect.height,
            rendered.caretRect.height,
            12
        )
    }

    private static func fontNamesAreCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (nil, _), (_, nil):
            return false
        case let (lhs?, rhs?):
            return lhs.caseInsensitiveCompare(rhs) == .orderedSame
        }
    }

    private static func fontSizesAreCompatible(_ lhs: CGFloat?, _ rhs: CGFloat?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (nil, _), (_, nil):
            return false
        case let (lhs?, rhs?):
            // A multi-point change is a real Docs style change, not placement
            // jitter. Reusing the rendered proof across it makes the ghost's
            // glyph metrics stale even when the caret happens to stay nearby.
            let tolerance = max(0.25, min(lhs, rhs) * 0.01)
            return abs(lhs - rhs) <= tolerance
        }
    }

    private static func lineHeightsAreCompatible(_ lhs: CGFloat?, _ rhs: CGFloat?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (nil, _), (_, nil):
            return false
        case let (lhs?, rhs?):
            let tolerance = max(0.5, min(lhs, rhs) * 0.02)
            return abs(lhs - rhs) <= tolerance
        }
    }
}
