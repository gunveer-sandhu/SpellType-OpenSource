import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

struct SurfaceAdapterTextStyle: Equatable {
    let fontName: String?
    let fontSize: CGFloat?

    #if DEBUG
    let diagnostics: SurfaceAdapterVisualTextStyleDiagnostics
    #endif

    init(fontName: String?, fontSize: CGFloat?) {
        self.fontName = fontName
        self.fontSize = fontSize
        #if DEBUG
        self.diagnostics = SurfaceAdapterVisualTextStyleDiagnostics(
            decision: "direct",
            baseFontName: nil,
            baseFontSize: nil,
            sampleFontSize: nil,
            lineHeightFontSize: nil,
            lineHeight: nil,
            sampleOverridePolicy: nil,
            basePlausible: nil,
            samplePlausible: nil,
            sampleCompatibleWithBase: nil
        )
        #endif
    }

    #if DEBUG
    init(
        fontName: String?,
        fontSize: CGFloat?,
        diagnostics: SurfaceAdapterVisualTextStyleDiagnostics
    ) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.diagnostics = diagnostics
    }

    func diagnosticFields(prefix: String) -> [String: String] {
        diagnostics.fields(prefix: prefix)
    }
    #endif
}

#if DEBUG
struct SurfaceAdapterVisualTextStyleDiagnostics: Equatable {
    let decision: String
    let baseFontName: String?
    let baseFontSize: CGFloat?
    let sampleFontSize: CGFloat?
    let lineHeightFontSize: CGFloat?
    let lineHeight: CGFloat?
    let sampleOverridePolicy: String?
    let basePlausible: Bool?
    let samplePlausible: Bool?
    let sampleCompatibleWithBase: Bool?

    func fields(prefix: String) -> [String: String] {
        [
            "\(prefix).decision": decision,
            "\(prefix).baseFontName": baseFontName ?? "nil",
            "\(prefix).baseFontSize": baseFontSize.map(format) ?? "nil",
            "\(prefix).sampleFontSize": sampleFontSize.map(format) ?? "nil",
            "\(prefix).lineHeightFontSize": lineHeightFontSize.map(format) ?? "nil",
            "\(prefix).lineHeight": lineHeight.map(format) ?? "nil",
            "\(prefix).sampleOverridePolicy": sampleOverridePolicy ?? "nil",
            "\(prefix).basePlausible": basePlausible.map(bool) ?? "nil",
            "\(prefix).samplePlausible": samplePlausible.map(bool) ?? "nil",
            "\(prefix).sampleCompatibleWithBase": sampleCompatibleWithBase.map(bool) ?? "nil",
        ]
    }

    private func format(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }

    private func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }
}
#endif

enum SurfaceAdapterVisibleTextSampleOverridePolicy: String {
    case baseCompatibleOnly
    case lineHeightConfirmed
}

enum SurfaceAdapterVisualTextStyleResolver {
    private static let minimumPlausibleFontSize: CGFloat = 8
    private static let maximumPlausibleFontSize: CGFloat = 36
    private static let minimumDefaultLineHeightRatio: CGFloat = 0.5
    private static let maximumDefaultLineHeightRatio: CGFloat = 1.25

    static func resolvedTextStyle(_ textStyle: SurfaceAdapterTextStyle?) -> SurfaceAdapterTextStyle {
        let fontSize = textStyle?.fontSize
        let fontName = textStyle?.fontName ?? fontSize.map { NSFont.systemFont(ofSize: $0).fontName }
        return SurfaceAdapterTextStyle(fontName: fontName, fontSize: fontSize)
    }

    static func resolvedFont(
        from textStyle: SurfaceAdapterTextStyle,
        lineHeight: CGFloat
    ) -> NSFont {
        let resolvedFontSize = textStyle.fontSize ??
            AppKitSuggestionFontResolver.pointSizeFittingDefaultLineHeight(
                fontName: textStyle.fontName,
                lineHeight: lineHeight
            ) ??
            NSFont.systemFontSize
        if let fontName = textStyle.fontName,
           let font = NSFont(name: fontName, size: resolvedFontSize) {
            return font
        }
        return NSFont.systemFont(ofSize: resolvedFontSize)
    }

    static func visualTextStyle<Reader: AXReading>(
        base: SurfaceAdapterTextStyle,
        currentLine: String,
        element: Reader.Element,
        lineRect: CGRect,
        reader: Reader,
        timeout: Float,
        maxDepth: Int,
        childrenLimit: Int,
        sampleOverridePolicy: SurfaceAdapterVisibleTextSampleOverridePolicy = .baseCompatibleOnly
    ) -> SurfaceAdapterTextStyle {
        let sampleFontSize = visibleTextSampleFontSize(
            currentLine: currentLine,
            element: element,
            lineRect: lineRect,
            base: base,
            reader: reader,
            timeout: timeout,
            maxDepth: maxDepth,
            childrenLimit: childrenLimit
        )
        let lineHeightFontSize = AppKitSuggestionFontResolver.pointSizeFittingDefaultLineHeight(
            fontName: base.fontName,
            lineHeight: lineRect.height
        )
        let basePlausible = base.fontSize.map {
            isPlausibleFontSize($0, fontName: base.fontName, lineHeight: lineRect.height)
        }
        let samplePlausible = sampleFontSize.map {
            isPlausibleFontSize($0, fontName: base.fontName, lineHeight: lineRect.height)
        }
        let sampleCompatibleWithBase = sampleFontSize.flatMap { sampleFontSize in
            base.fontSize.map { baseFontSize in
                isCompatibleSampleFontSize(sampleFontSize, baseFontSize: baseFontSize)
            }
        }
        if let baseFontSize = base.fontSize,
           basePlausible == true {
            // AX attributed/font facts are direct host style proof. Visible
            // text width is an estimate affected by neighboring glyphs,
            // clipping, and rounding; it may fill a missing style but must not
            // replace a stable, plausible explicit size on every refresh.
            return textStyle(
                fontName: base.fontName,
                fontSize: baseFontSize,
                decision: "explicitBase",
                base: base,
                sampleFontSize: sampleFontSize,
                lineHeightFontSize: lineHeightFontSize,
                lineHeight: lineRect.height,
                sampleOverridePolicy: sampleOverridePolicy,
                basePlausible: basePlausible,
                samplePlausible: samplePlausible,
                sampleCompatibleWithBase: sampleCompatibleWithBase
            )
        }
        if let sampleFontSize,
           samplePlausible == true {
            return textStyle(
                fontName: base.fontName,
                fontSize: sampleFontSize,
                decision: "visibleSample",
                base: base,
                sampleFontSize: sampleFontSize,
                lineHeightFontSize: lineHeightFontSize,
                lineHeight: lineRect.height,
                sampleOverridePolicy: sampleOverridePolicy,
                basePlausible: basePlausible,
                samplePlausible: samplePlausible,
                sampleCompatibleWithBase: sampleCompatibleWithBase
            )
        }
        if let lineHeightFontSize = lineHeightFallbackFontSize(
            lineHeightFontSize,
            over: base,
            lineHeight: lineRect.height
        ) {
            return textStyle(
                fontName: base.fontName,
                fontSize: lineHeightFontSize,
                decision: "lineHeightOverBase",
                base: base,
                sampleFontSize: sampleFontSize,
                lineHeightFontSize: lineHeightFontSize,
                lineHeight: lineRect.height,
                sampleOverridePolicy: sampleOverridePolicy,
                basePlausible: basePlausible,
                samplePlausible: samplePlausible,
                sampleCompatibleWithBase: sampleCompatibleWithBase
            )
        }
        if let lineHeightFontSize = standaloneLineHeightFallbackFontSize(
            lineHeightFontSize,
            fontName: base.fontName,
            lineHeight: lineRect.height
        ) {
            return textStyle(
                fontName: base.fontName,
                fontSize: lineHeightFontSize,
                decision: "lineHeightStandalone",
                base: base,
                sampleFontSize: sampleFontSize,
                lineHeightFontSize: lineHeightFontSize,
                lineHeight: lineRect.height,
                sampleOverridePolicy: sampleOverridePolicy,
                basePlausible: basePlausible,
                samplePlausible: samplePlausible,
                sampleCompatibleWithBase: sampleCompatibleWithBase
            )
        }
        return textStyle(
            fontName: base.fontName,
            fontSize: nil,
            decision: "unresolved",
            base: base,
            sampleFontSize: sampleFontSize,
            lineHeightFontSize: lineHeightFontSize,
            lineHeight: lineRect.height,
            sampleOverridePolicy: sampleOverridePolicy,
            basePlausible: basePlausible,
            samplePlausible: samplePlausible,
            sampleCompatibleWithBase: sampleCompatibleWithBase
        )
    }

    private static func lineHeightFallbackFontSize(
        _ lineHeightFontSize: CGFloat?,
        over base: SurfaceAdapterTextStyle,
        lineHeight: CGFloat
    ) -> CGFloat? {
        let minimumVisibleDelta: CGFloat = 1.5
        let minimumLineHeightRatio: CGFloat = 1.08
        let lineHeightLeadingCompensation: CGFloat = 0.95
        guard let baseFontSize = base.fontSize,
              let lineHeightFontSize,
              baseFontSize.isFinite,
              baseFontSize > 0,
              lineHeightFontSize.isFinite,
              lineHeightFontSize > baseFontSize + minimumVisibleDelta,
              let baseDefaultLineHeight = defaultLineHeight(
                  fontName: base.fontName,
                  pointSize: baseFontSize
              ),
              baseDefaultLineHeight.isFinite,
              baseDefaultLineHeight > 0,
              lineHeight >= baseDefaultLineHeight * minimumLineHeightRatio else {
            return nil
        }
        let fallbackFontSize = lineHeightFontSize * lineHeightLeadingCompensation
        guard fallbackFontSize.isFinite,
              fallbackFontSize > baseFontSize + minimumVisibleDelta,
              isPlausibleFontSize(
                  fallbackFontSize,
                  fontName: base.fontName,
                  lineHeight: lineHeight
              ) else {
            return nil
        }
        return fallbackFontSize
    }

    private static func standaloneLineHeightFallbackFontSize(
        _ lineHeightFontSize: CGFloat?,
        fontName: String?,
        lineHeight: CGFloat
    ) -> CGFloat? {
        let lineHeightLeadingCompensation: CGFloat = 0.95
        guard let lineHeightFontSize,
              lineHeightFontSize.isFinite,
              lineHeightFontSize > 0 else {
            return nil
        }
        let fallbackFontSize = lineHeightFontSize * lineHeightLeadingCompensation
        guard isPlausibleFontSize(
            fallbackFontSize,
            fontName: fontName,
            lineHeight: lineHeight
        ) else {
            return nil
        }
        return fallbackFontSize
    }

    private static func isPlausibleFontSize(
        _ fontSize: CGFloat,
        fontName: String?,
        lineHeight: CGFloat
    ) -> Bool {
        guard fontSize.isFinite,
              fontSize >= minimumPlausibleFontSize,
              fontSize <= maximumPlausibleFontSize else {
            return false
        }
        guard lineHeight.isFinite,
              lineHeight > 0,
              let defaultLineHeight = defaultLineHeight(fontName: fontName, pointSize: fontSize),
              defaultLineHeight.isFinite,
              defaultLineHeight > 0 else {
            return true
        }
        let ratio = defaultLineHeight / lineHeight
        return ratio >= minimumDefaultLineHeightRatio &&
            ratio <= maximumDefaultLineHeightRatio
    }

    private static func isCompatibleSampleFontSize(
        _ sampleFontSize: CGFloat,
        baseFontSize: CGFloat
    ) -> Bool {
        guard sampleFontSize.isFinite,
              baseFontSize.isFinite,
              sampleFontSize > 0,
              baseFontSize > 0 else {
            return false
        }
        let tolerance = max(CGFloat(0.5), min(sampleFontSize, baseFontSize) * 0.05)
        return abs(sampleFontSize - baseFontSize) <= tolerance
    }

    private static func isLineHeightConfirmedSampleFontSize(
        _ sampleFontSize: CGFloat,
        lineHeightFontSize: CGFloat?
    ) -> Bool {
        guard sampleFontSize.isFinite,
              sampleFontSize > 0,
              let lineHeightFontSize,
              lineHeightFontSize.isFinite,
              lineHeightFontSize > 0 else {
            return false
        }
        let tolerance = max(CGFloat(1.25), min(sampleFontSize, lineHeightFontSize) * 0.08)
        return abs(sampleFontSize - lineHeightFontSize) <= tolerance
    }

    private static func textStyle(
        fontName: String?,
        fontSize: CGFloat?,
        decision: String,
        base: SurfaceAdapterTextStyle,
        sampleFontSize: CGFloat?,
        lineHeightFontSize: CGFloat?,
        lineHeight: CGFloat?,
        sampleOverridePolicy: SurfaceAdapterVisibleTextSampleOverridePolicy,
        basePlausible: Bool?,
        samplePlausible: Bool?,
        sampleCompatibleWithBase: Bool?
    ) -> SurfaceAdapterTextStyle {
        #if DEBUG
        return SurfaceAdapterTextStyle(
            fontName: fontName,
            fontSize: fontSize,
            diagnostics: SurfaceAdapterVisualTextStyleDiagnostics(
                decision: decision,
                baseFontName: base.fontName,
                baseFontSize: base.fontSize,
                sampleFontSize: sampleFontSize,
                lineHeightFontSize: lineHeightFontSize,
                lineHeight: lineHeight,
                sampleOverridePolicy: sampleOverridePolicy.rawValue,
                basePlausible: basePlausible,
                samplePlausible: samplePlausible,
                sampleCompatibleWithBase: sampleCompatibleWithBase
            )
        )
        #else
        _ = decision
        _ = base
        _ = sampleFontSize
        _ = lineHeightFontSize
        _ = lineHeight
        _ = sampleOverridePolicy
        _ = basePlausible
        _ = samplePlausible
        _ = sampleCompatibleWithBase
        return SurfaceAdapterTextStyle(fontName: fontName, fontSize: fontSize)
        #endif
    }

    private static func defaultLineHeight(
        fontName: String?,
        pointSize: CGFloat
    ) -> CGFloat? {
        let font: NSFont
        if let fontName,
           let namedFont = NSFont(name: fontName, size: pointSize) {
            font = namedFont
        } else {
            font = NSFont.systemFont(ofSize: pointSize)
        }
        return NSLayoutManager().defaultLineHeight(for: font)
    }

    private struct VisibleTextSample {
        let text: String
        let frame: CGRect
        let score: Int
    }

    private static func visibleTextSampleFontSize<Reader: AXReading>(
        currentLine: String,
        element: Reader.Element,
        lineRect: CGRect,
        base: SurfaceAdapterTextStyle,
        reader: Reader,
        timeout: Float,
        maxDepth: Int,
        childrenLimit: Int
    ) -> CGFloat? {
        guard !currentLine.isEmpty,
              let sample = bestVisibleTextSample(
                  in: element,
                  currentLine: currentLine,
                  lineRect: lineRect,
                  reader: reader,
                  timeout: timeout,
                  maxDepth: maxDepth,
                  childrenLimit: childrenLimit,
                  depth: 0
              ) else {
            return nil
        }
        return fontSizeMatching(
            text: sample.text,
            targetWidth: sample.frame.width,
            base: base
        )
    }

    private static func bestVisibleTextSample<Reader: AXReading>(
        in element: Reader.Element,
        currentLine: String,
        lineRect: CGRect,
        reader: Reader,
        timeout: Float,
        maxDepth: Int,
        childrenLimit: Int,
        depth: Int
    ) -> VisibleTextSample? {
        guard depth <= maxDepth else {
            return nil
        }

        var bestSample = staticTextSample(
            in: element,
            currentLine: currentLine,
            lineRect: lineRect,
            reader: reader,
            timeout: timeout
        )

        guard let children = reader.children(
            of: element,
            timeout: timeout
        ) else {
            return bestSample
        }

        for child in children.prefix(childrenLimit) {
            guard let sample = bestVisibleTextSample(
                in: child,
                currentLine: currentLine,
                lineRect: lineRect,
                reader: reader,
                timeout: timeout,
                maxDepth: maxDepth,
                childrenLimit: childrenLimit,
                depth: depth + 1
            ) else {
                continue
            }
            if isBetterVisibleTextSample(sample, than: bestSample) {
                bestSample = sample
            }
        }
        return bestSample
    }

    private static func staticTextSample<Reader: AXReading>(
        in element: Reader.Element,
        currentLine: String,
        lineRect: CGRect,
        reader: Reader,
        timeout: Float
    ) -> VisibleTextSample? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: timeout
        ) ?? ""
        guard role == "AXStaticText",
              let frame = reader.frame(of: element, timeout: timeout),
              frame.isFiniteNonEmptyVisualTextSample,
              isUsableSingleLineSample(frame: frame, lineRect: lineRect) else {
            return nil
        }

        let text = visibleText(in: element, reader: reader, timeout: timeout)
        guard !text.isEmpty,
              let score = visibleTextMatchScore(text: text, currentLine: currentLine) else {
            return nil
        }
        return VisibleTextSample(text: text, frame: frame, score: score)
    }

    private static func isUsableSingleLineSample(frame: CGRect, lineRect: CGRect) -> Bool {
        guard lineRect.isFiniteWithPositiveHeightVisualTextSample,
              frame.height <= lineRect.height + lineRect.height else {
            return false
        }
        let verticalTolerance = lineRect.height
        return frame.minY <= lineRect.maxY + verticalTolerance &&
            frame.maxY >= lineRect.minY - verticalTolerance
    }

    private static func visibleText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        timeout: Float
    ) -> String {
        reader.stringAttribute(
            kAXValueAttribute,
            from: element,
            timeout: timeout
        ) ?? reader.stringAttribute(
            kAXTitleAttribute,
            from: element,
            timeout: timeout
        ) ?? reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: timeout
        ) ?? ""
    }

    private static func visibleTextMatchScore(text: String, currentLine: String) -> Int? {
        if text == currentLine { return 4 }
        if currentLine.hasSuffix(text) { return 3 }
        if text.hasSuffix(currentLine) { return 2 }
        if currentLine.contains(text) { return 1 }
        return nil
    }

    private static func isBetterVisibleTextSample(
        _ candidate: VisibleTextSample,
        than current: VisibleTextSample?
    ) -> Bool {
        guard let current else { return true }
        if candidate.score != current.score {
            return candidate.score > current.score
        }
        return candidate.text.count > current.text.count
    }

    private static func fontSizeMatching(
        text: String,
        targetWidth: CGFloat,
        base: SurfaceAdapterTextStyle
    ) -> CGFloat? {
        guard !text.isEmpty,
              targetWidth.isFinite,
              targetWidth > 0 else {
            return nil
        }

        var low: CGFloat = 0
        var high: CGFloat = targetWidth
        let highWidth = measuredWidth(text: text, fontName: base.fontName, fontSize: high)
        guard highWidth.isFinite,
              highWidth > 0 else {
            return nil
        }
        guard highWidth >= targetWidth else {
            return high
        }
        for _ in 0..<12 {
            let mid = (low + high) / 2
            let width = measuredWidth(text: text, fontName: base.fontName, fontSize: mid)
            guard width.isFinite, width > 0 else {
                return nil
            }
            if width < targetWidth {
                low = mid
            } else {
                high = mid
            }
        }
        return (low + high) / 2
    }

    private static func measuredWidth(
        text: String,
        fontName: String?,
        fontSize: CGFloat
    ) -> CGFloat {
        let font: NSFont
        if let fontName,
           let namedFont = NSFont(name: fontName, size: fontSize) {
            font = namedFont
        } else {
            font = NSFont.systemFont(ofSize: fontSize)
        }
        return (text as NSString).size(withAttributes: [.font: font]).width
    }
}

private extension CGRect {
    var isFiniteWithPositiveHeightVisualTextSample: Bool {
        !isNull &&
            !isInfinite &&
            origin.x.isFinite &&
            origin.y.isFinite &&
            size.width.isFinite &&
            size.height.isFinite &&
            width >= 0 &&
            height > 0
    }

    var isFiniteNonEmptyVisualTextSample: Bool {
        isFiniteWithPositiveHeightVisualTextSample &&
            width > 0 &&
            height > 0
    }
}
