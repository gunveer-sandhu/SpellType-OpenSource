import AppKit
import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff

final class GoogleDocsSafariFontSizeCalibrator {
    private struct CachedFontSize {
        let fontName: String
        let lineHeight: CGFloat
        let fontSize: CGFloat
        let sampleWidth: CGFloat
    }

    private var cachedFontSizes: [String: CachedFontSize] = [:]

    func resolve(
        _ extraction: GoogleDocsPlacementExtraction,
        surfaceID: String,
        toolbarFontSize: CGFloat?
    ) -> GoogleDocsPlacementExtraction {
        if let cached = cachedFontSizes[surfaceID],
           isSameTextStyle(cached, as: extraction.placement) {
            return GoogleDocsPlacementExtraction(
                placement: extraction.placement.withFontSize(cached.fontSize),
                source: extraction.source,
                fontSizeSource: .pasteProofCache
            )
        }

        if extraction.fontSizeSource == .widthCalibration,
           extraction.placement.fontSize != nil {
            return extraction
        }

        if let provisionalFontSize = provisionalVisualFontSize(
            for: extraction.placement,
            toolbarFontSize: toolbarFontSize
        ) {
            return GoogleDocsPlacementExtraction(
                placement: extraction.placement.withFontSize(provisionalFontSize),
                source: extraction.source,
                fontSizeSource: .provisionalVisualSize
            )
        }

        return extraction
    }

    func recordPasteProof(
        surfaceID: String,
        text: String,
        beforePlacement: SuggestionPlacement,
        afterPlacement: SuggestionPlacement
    ) -> GoogleDocsSafariFontSizeProofOutcome {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .ignored(reason: "emptyText")
        }
        guard text.rangeOfCharacter(from: .newlines) == nil else {
            return .ignored(reason: "multilineText")
        }

        let caretDeltaX = afterPlacement.caretRect.minX - beforePlacement.caretRect.minX
        guard caretDeltaX.isFinite,
              caretDeltaX > 0 else {
            return .ignored(reason: "invalidCaretDelta")
        }
        guard isSameLine(beforePlacement, afterPlacement) else {
            return .ignored(reason: "differentLine")
        }
        guard let lineHeight = beforePlacement.lineHeight ?? positiveHeight(beforePlacement.caretRect) else {
            return .ignored(reason: "missingLineHeight")
        }
        guard let fontName = beforePlacement.fontName ?? afterPlacement.fontName else {
            return .ignored(reason: "missingFontName")
        }

        guard let fontSize = fontSizeMatchingWidth(
            text,
            targetWidth: caretDeltaX,
            fontName: fontName,
            maximumLineHeight: lineHeight
        ) else {
            return .ignored(reason: "widthFitUnavailable")
        }

        let cached = CachedFontSize(
            fontName: fontName,
            lineHeight: lineHeight,
            fontSize: fontSize,
            sampleWidth: caretDeltaX
        )
        if let existing = cachedFontSizes[surfaceID],
           existing.sampleWidth > caretDeltaX,
           isSameTextStyle(existing, fontName: fontName, lineHeight: lineHeight) {
            return .accepted(GoogleDocsSafariFontSizeProof(
                text: text,
                caretDeltaX: caretDeltaX,
                fontName: existing.fontName,
                lineHeight: existing.lineHeight,
                fontSize: existing.fontSize,
                sampleWidth: existing.sampleWidth,
                stored: false
            ))
        }

        cachedFontSizes[surfaceID] = cached
        return .accepted(GoogleDocsSafariFontSizeProof(
            text: text,
            caretDeltaX: caretDeltaX,
            fontName: cached.fontName,
            lineHeight: cached.lineHeight,
            fontSize: cached.fontSize,
            sampleWidth: cached.sampleWidth,
            stored: true
        ))
    }

    private func isSameTextStyle(
        _ cached: CachedFontSize,
        as placement: SuggestionPlacement
    ) -> Bool {
        isSameTextStyle(
            cached,
            fontName: placement.fontName,
            lineHeight: placement.lineHeight
        )
    }

    private func isSameTextStyle(
        _ cached: CachedFontSize,
        fontName: String?,
        lineHeight: CGFloat?
    ) -> Bool {
        guard cached.fontName == fontName,
              let lineHeight,
              lineHeight.isFinite,
              lineHeight > 0 else {
            return false
        }
        let tolerance = max(cached.lineHeight.ulp, lineHeight.ulp) * 32
        return abs(cached.lineHeight - lineHeight) <= tolerance
    }

    private func isSameLine(
        _ beforePlacement: SuggestionPlacement,
        _ afterPlacement: SuggestionPlacement
    ) -> Bool {
        guard let beforeRange = verticalRange(for: beforePlacement),
              let afterRange = verticalRange(for: afterPlacement) else {
            return false
        }
        return max(beforeRange.lowerBound, afterRange.lowerBound) <
            min(beforeRange.upperBound, afterRange.upperBound)
    }

    private func verticalRange(for placement: SuggestionPlacement) -> Range<CGFloat>? {
        let top = placement.caretRect.minY
        let height = placement.lineHeight ?? positiveHeight(placement.caretRect)
        guard top.isFinite,
              let height,
              height.isFinite,
              height > 0 else {
            return nil
        }
        let bottom = top + height
        guard bottom.isFinite,
              bottom > top else {
            return nil
        }
        return top..<bottom
    }

    private func positiveHeight(_ rect: CGRect) -> CGFloat? {
        rect.height.isFinite && rect.height > 0 ? rect.height : nil
    }

    private func provisionalVisualFontSize(
        for placement: SuggestionPlacement,
        toolbarFontSize: CGFloat?
    ) -> CGFloat? {
        guard let fontName = placement.fontName,
              let lineHeight = placement.lineHeight ?? positiveHeight(placement.caretRect),
              lineHeight.isFinite,
              lineHeight > 0,
              let lineHeightBound = fontSizeMatchingDefaultLineHeight(
                fontName: fontName,
                targetLineHeight: lineHeight
              ) else {
            return nil
        }

        guard let toolbarFontSize,
              toolbarFontSize.isFinite,
              toolbarFontSize > 0 else {
            return lineHeightBound
        }

        guard lineHeightBound > toolbarFontSize else {
            return lineHeightBound
        }

        let provisional = sqrt(toolbarFontSize * lineHeightBound)
        return provisional.isFinite && provisional > 0 ? provisional : nil
    }

    private func fontSizeMatchingWidth(
        _ text: String,
        targetWidth: CGFloat,
        fontName: String,
        maximumLineHeight: CGFloat
    ) -> CGFloat? {
        guard targetWidth.isFinite,
              targetWidth > 0,
              maximumLineHeight.isFinite,
              maximumLineHeight > 0 else {
            return nil
        }

        var low: CGFloat = 1
        var high = max(maximumLineHeight, low)
        var expansionCount = 0
        while measuredWidth(text, fontName: fontName, fontSize: high) < targetWidth,
              expansionCount < GoogleDocsExtractionDefaults.fontCalibrationExpansionLimit {
            low = high
            high *= 2
            expansionCount += 1
        }

        guard measuredWidth(text, fontName: fontName, fontSize: high) >= targetWidth else {
            return nil
        }

        for _ in 0..<GoogleDocsExtractionDefaults.fontCalibrationBinarySearchIterations {
            let mid = (low + high) / 2
            if measuredWidth(text, fontName: fontName, fontSize: mid) < targetWidth {
                low = mid
            } else {
                high = mid
            }
        }

        guard high.isFinite,
              high > 0,
              let font = NSFont(name: fontName, size: high) else {
            return nil
        }
        let defaultLineHeight = NSLayoutManager().defaultLineHeight(for: font)
        guard defaultLineHeight.isFinite,
              defaultLineHeight > 0,
              defaultLineHeight <= maximumLineHeight + max(defaultLineHeight.ulp, maximumLineHeight.ulp) * 32 else {
            return nil
        }
        return high
    }

    private func fontSizeMatchingDefaultLineHeight(
        fontName: String,
        targetLineHeight: CGFloat
    ) -> CGFloat? {
        guard targetLineHeight.isFinite,
              targetLineHeight > 0 else {
            return nil
        }

        var low: CGFloat = 1
        var high = max(targetLineHeight, low)
        var expansionCount = 0
        while defaultLineHeight(fontName: fontName, fontSize: high) < targetLineHeight,
              expansionCount < GoogleDocsExtractionDefaults.fontCalibrationExpansionLimit {
            low = high
            high *= 2
            expansionCount += 1
        }

        guard defaultLineHeight(fontName: fontName, fontSize: high) >= targetLineHeight else {
            return nil
        }

        for _ in 0..<GoogleDocsExtractionDefaults.fontCalibrationBinarySearchIterations {
            let mid = (low + high) / 2
            if defaultLineHeight(fontName: fontName, fontSize: mid) < targetLineHeight {
                low = mid
            } else {
                high = mid
            }
        }

        return high.isFinite && high > 0 ? high : nil
    }

    private func defaultLineHeight(
        fontName: String,
        fontSize: CGFloat
    ) -> CGFloat {
        guard fontSize.isFinite,
              fontSize > 0 else {
            return .infinity
        }
        let font = NSFont(name: fontName, size: fontSize) ?? NSFont.systemFont(ofSize: fontSize)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        return lineHeight.isFinite && lineHeight > 0 ? lineHeight : .infinity
    }

    private func measuredWidth(
        _ text: String,
        fontName: String,
        fontSize: CGFloat
    ) -> CGFloat {
        guard fontSize.isFinite,
              fontSize > 0 else {
            return .infinity
        }
        let font = NSFont(name: fontName, size: fontSize) ?? NSFont.systemFont(ofSize: fontSize)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }
}

struct GoogleDocsSafariFontSizeProofOutcome: Equatable {
    let proof: GoogleDocsSafariFontSizeProof?
    let ignoredReason: String?

    static func accepted(_ proof: GoogleDocsSafariFontSizeProof) -> GoogleDocsSafariFontSizeProofOutcome {
        GoogleDocsSafariFontSizeProofOutcome(
            proof: proof,
            ignoredReason: nil
        )
    }

    static func ignored(reason: String) -> GoogleDocsSafariFontSizeProofOutcome {
        GoogleDocsSafariFontSizeProofOutcome(
            proof: nil,
            ignoredReason: reason
        )
    }
}

struct GoogleDocsSafariFontSizeProof: Equatable {
    let text: String
    let caretDeltaX: CGFloat
    let fontName: String
    let lineHeight: CGFloat
    let fontSize: CGFloat
    let sampleWidth: CGFloat
    let stored: Bool
}

private extension SuggestionPlacement {
    func withFontSize(_ fontSize: CGFloat?) -> SuggestionPlacement {
        SuggestionPlacement(
            composeFrame: composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: remainingInlineWidth,
            lineHeight: lineHeight,
            fontName: fontName,
            fontSize: fontSize
        )
    }
}
