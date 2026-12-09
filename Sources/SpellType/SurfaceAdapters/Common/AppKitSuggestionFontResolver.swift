import AppKit
import CoreGraphics
import SpellTypeSuggestionHandoff

public struct AppKitSuggestionFontResolution {
    public let baseFont: NSFont
    public let renderedFont: NSFont
    public let baseDefaultLineHeight: CGFloat
    public let adjustmentRatio: CGFloat
    public let usedLineHeightAdjustment: Bool
}

public enum AppKitSuggestionFontResolver {
    public static func pointSizeFittingDefaultLineHeight(
        fontName: String?,
        lineHeight: CGFloat
    ) -> CGFloat? {
        guard lineHeight.isFinite,
              lineHeight > 0 else {
            return nil
        }

        var low: CGFloat = 0
        var high: CGFloat = lineHeight
        for _ in 0..<16 {
            let mid = (low + high) / 2
            let defaultLineHeight = defaultLineHeight(fontName: fontName, pointSize: mid)
            guard defaultLineHeight.isFinite,
                  defaultLineHeight > 0 else {
                return nil
            }
            if defaultLineHeight <= lineHeight {
                low = mid
            } else {
                high = mid
            }
        }
        return low > 0 ? low : nil
    }

    public static func resolve(
        placement: SuggestionPlacement
    ) -> AppKitSuggestionFontResolution? {
        resolve(
            fontName: placement.fontName,
            fontSize: placement.fontSize,
            lineHeight: placement.lineHeight
        )
    }

    public static func resolve(
        fontName: String?,
        fontSize: CGFloat?,
        lineHeight: CGFloat?
    ) -> AppKitSuggestionFontResolution? {
        let explicitFontSize = fontSize.flatMap { size -> CGFloat? in
            guard size.isFinite, size > 0 else { return nil }
            return size
        }
        let requestedFontSize = explicitFontSize ??
            lineHeight.flatMap { lineHeight -> CGFloat? in
                lineHeight.isFinite && lineHeight > 0 ? lineHeight : nil
            } ??
            NSFont.systemFontSize
        let baseFont: NSFont?
        if let fontName,
           let namedFont = NSFont(name: fontName, size: requestedFontSize) {
            baseFont = namedFont
        } else {
            baseFont = NSFont.systemFont(ofSize: requestedFontSize)
        }
        guard let baseFont else { return nil }

        let defaultLineHeight = NSLayoutManager().defaultLineHeight(for: baseFont)
        if explicitFontSize != nil {
            return AppKitSuggestionFontResolution(
                baseFont: baseFont,
                renderedFont: baseFont,
                baseDefaultLineHeight: defaultLineHeight,
                adjustmentRatio: 1,
                usedLineHeightAdjustment: false
            )
        }
        guard let lineHeight,
              lineHeight.isFinite,
              lineHeight > 0,
              defaultLineHeight.isFinite,
              defaultLineHeight > 0 else {
            return AppKitSuggestionFontResolution(
                baseFont: baseFont,
                renderedFont: baseFont,
                baseDefaultLineHeight: defaultLineHeight,
                adjustmentRatio: 1,
                usedLineHeightAdjustment: false
            )
        }

        let adjustedPointSize = min(
            baseFont.pointSize,
            baseFont.pointSize * (lineHeight / defaultLineHeight)
        )
        guard adjustedPointSize.isFinite,
              adjustedPointSize > 0,
              abs(adjustedPointSize - baseFont.pointSize) > 0.25 else {
            return AppKitSuggestionFontResolution(
                baseFont: baseFont,
                renderedFont: baseFont,
                baseDefaultLineHeight: defaultLineHeight,
                adjustmentRatio: 1,
                usedLineHeightAdjustment: false
            )
        }

        let renderedFont: NSFont
        if let fontName,
           let adjustedFont = NSFont(name: fontName, size: adjustedPointSize) {
            renderedFont = adjustedFont
        } else {
            renderedFont = NSFont.systemFont(ofSize: adjustedPointSize)
        }

        return AppKitSuggestionFontResolution(
            baseFont: baseFont,
            renderedFont: renderedFont,
            baseDefaultLineHeight: defaultLineHeight,
            adjustmentRatio: renderedFont.pointSize / baseFont.pointSize,
            usedLineHeightAdjustment: true
        )
    }

    private static func defaultLineHeight(
        fontName: String?,
        pointSize: CGFloat
    ) -> CGFloat {
        let font: NSFont
        if let fontName,
           let namedFont = NSFont(name: fontName, size: pointSize) {
            font = namedFont
        } else {
            font = NSFont.systemFont(ofSize: pointSize)
        }
        return NSLayoutManager().defaultLineHeight(for: font)
    }
}
