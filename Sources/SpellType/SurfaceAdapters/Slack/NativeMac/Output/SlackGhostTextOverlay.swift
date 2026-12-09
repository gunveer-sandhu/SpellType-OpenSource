import AppKit
import SpellTypeSuggestionHandoff

public struct SlackGhostTextRenderContext: Equatable, Sendable {
    public let displayID: UInt64
    public let surfaceID: String
    public let revisionId: UInt64
    public let expectedDraft: String
    public let surfaceDraft: String
    public let suggestionText: String
    public let acceptanceUnits: [String]

    public init(displayPlan: SuggestionDisplayPlan, surfaceProof: SuggestionSurfaceState) {
        self.displayID = displayPlan.displayID
        self.surfaceID = displayPlan.surfaceID
        self.revisionId = displayPlan.revisionId
        self.expectedDraft = displayPlan.expectedDraft
        self.surfaceDraft = surfaceProof.draft
        self.suggestionText = displayPlan.suggestionText
        self.acceptanceUnits = displayPlan.acceptanceUnits
    }
}

@MainActor
public protocol SlackGhostTextDisplaying: AnyObject {
    func show(
        _ text: String,
        placement: SuggestionPlacement,
        context: SlackGhostTextRenderContext?
    ) -> Bool
    func hide()
    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement,
        context: SlackGhostTextRenderContext?
    ) -> (@MainActor () -> Bool)?
    func prepareHide() -> @MainActor () -> Void
}

public extension SlackGhostTextDisplaying {
    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement,
        context: SlackGhostTextRenderContext?
    ) -> (@MainActor () -> Bool)? {
        { [weak self] in
            guard let self else { return false }
            return self.show(text, placement: placement, context: context)
        }
    }

    func prepareHide() -> @MainActor () -> Void {
        { [weak self] in
            self?.hide()
        }
    }
}

@_spi(Validation)
public struct SlackGhostTextDrawingMetrics: Equatable {
    public let measuredSize: CGSize
    public let drawRect: CGRect
    public let baselineOffsetFromTop: CGFloat
}

@_spi(Validation)
public enum SlackGhostTextOverlayLayout {
    public static func metrics(
        text: String,
        font: NSFont,
        bounds: CGRect
    ) -> SlackGhostTextDrawingMetrics {
        let measuredSize = (text as NSString).size(withAttributes: [.font: font])
        return metrics(measuredSize: measuredSize, font: font, bounds: bounds)
    }

    static func metrics(
        measuredSize: CGSize,
        font: NSFont,
        bounds: CGRect
    ) -> SlackGhostTextDrawingMetrics {
        let drawWidth = min(max(1, measuredSize.width), max(1, bounds.width))
        let drawHeight = min(max(1, measuredSize.height), max(1, bounds.height))
        let originY = max(0, floor((bounds.height - drawHeight) / 2))
        let drawRect = CGRect(
            x: bounds.minX,
            y: bounds.minY + originY,
            width: drawWidth,
            height: drawHeight
        )
        return SlackGhostTextDrawingMetrics(
            measuredSize: measuredSize,
            drawRect: drawRect,
            baselineOffsetFromTop: drawRect.minY + font.ascender
        )
    }
}

@MainActor
private final class SlackGhostTextView: NSView {
    var text: String = "" {
        didSet { needsDisplay = true }
    }
    var textFont: NSFont = NSFont.systemFont(ofSize: NSFont.systemFontSize) {
        didSet { needsDisplay = true }
    }
    var textColor: NSColor = .placeholderTextColor {
        didSet { needsDisplay = true }
    }
    private(set) var drawingMetrics: SlackGhostTextDrawingMetrics?

    override var isFlipped: Bool {
        true
    }

    func configure(
        text: String,
        font: NSFont,
        color: NSColor,
        frame: CGRect,
        drawingMetrics: SlackGhostTextDrawingMetrics
    ) {
        self.text = text
        self.textFont = font
        self.textColor = color
        self.frame = frame
        self.drawingMetrics = drawingMetrics
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !text.isEmpty,
              let metrics = drawingMetrics else { return }
        (text as NSString).draw(
            in: metrics.drawRect,
            withAttributes: [
                .font: textFont,
                .foregroundColor: textColor,
            ]
        )
    }

}

@MainActor
final class SlackGhostTextOverlay: SlackGhostTextDisplaying {
    private static let commonDiagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "slack.surface.render.placement",
        subsystem: "surface.slack.nativeMac",
        appBundleId: "com.tinyspeck.slackmacgap"
    )

    private let panelLifecycle = AppKitGhostTextPanelLifecycle<NSPanel>()

    private var activePanel: NSPanel? {
        panelLifecycle.activePanel
    }

    func show(
        _ text: String,
        placement: SuggestionPlacement,
        context: SlackGhostTextRenderContext?
    ) -> Bool {
        guard let commit = prepareShow(text, placement: placement, context: context) else {
            return false
        }
        return commit()
    }

    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement,
        context: SlackGhostTextRenderContext?
    ) -> (@MainActor () -> Bool)? {
        #if DEBUG
        let preparationStarted = ProcessInfo.processInfo.systemUptime
        #endif
        guard let fontResolution = AppKitSuggestionFontResolver.resolve(placement: placement) else {
            #if DEBUG
            SlackSurfaceDiagnostics.recordRenderPlacement(SlackRenderPlacementReport(
                context: context,
                requestedText: text,
                placement: placement,
                outcome: "hidden",
                failureReason: "fontUnavailable",
                measuredSize: nil,
                labelFrame: nil,
                panelFrame: nil,
                appKitTopLeftPoint: nil,
                renderedFontName: nil,
                renderedFontSize: nil,
                baseFontName: nil,
                baseFontSize: nil,
                baseDefaultLineHeight: nil,
                fontAdjustmentRatio: nil,
                usedLineHeightFontAdjustment: nil,
                fontAscender: nil,
                fontDescender: nil,
                fontLeading: nil,
                fontCapHeight: nil,
                fontXHeight: nil,
                fontBoundingHeight: nil,
                defaultLineHeight: nil,
                cellDrawingRect: nil,
                textDrawingRect: nil,
                baselineOffsetFromTop: nil,
                screenScale: nil,
                panelIsVisible: activePanel?.isVisible,
                panelIsOnActiveSpace: activePanel?.isOnActiveSpace,
                panelOcclusionVisible: activePanel?.occlusionState.contains(.visible),
                panelLevel: activePanel.map { Int($0.level.rawValue) },
                panelScreenFrame: activePanel?.screen?.frame,
                panelScreenVisibleFrame: activePanel?.screen?.visibleFrame,
                panelIntersectsScreen: activePanel.flatMap { panel in
                    panel.screen.map { panel.frame.intersects($0.frame) }
                },
                frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            ))
            #endif
            return nil
        }
        let font = fontResolution.renderedFont

        guard placement.remainingInlineWidth > 0 else {
            #if DEBUG
            SlackSurfaceDiagnostics.recordRenderPlacement(SlackRenderPlacementReport(
                context: context,
                requestedText: text,
                placement: placement,
                outcome: "hidden",
                failureReason: "noRemainingInlineWidth",
                measuredSize: nil,
                labelFrame: nil,
                panelFrame: nil,
                appKitTopLeftPoint: nil,
                renderedFontName: font.fontName,
                renderedFontSize: font.pointSize,
                baseFontName: fontResolution.baseFont.fontName,
                baseFontSize: fontResolution.baseFont.pointSize,
                baseDefaultLineHeight: fontResolution.baseDefaultLineHeight,
                fontAdjustmentRatio: fontResolution.adjustmentRatio,
                usedLineHeightFontAdjustment: fontResolution.usedLineHeightAdjustment,
                fontAscender: font.ascender,
                fontDescender: font.descender,
                fontLeading: font.leading,
                fontCapHeight: font.capHeight,
                fontXHeight: font.xHeight,
                fontBoundingHeight: font.boundingRectForFont.height,
                defaultLineHeight: NSLayoutManager().defaultLineHeight(for: font),
                cellDrawingRect: nil,
                textDrawingRect: nil,
                baselineOffsetFromTop: nil,
                screenScale: nil,
                panelIsVisible: activePanel?.isVisible,
                panelIsOnActiveSpace: activePanel?.isOnActiveSpace,
                panelOcclusionVisible: activePanel?.occlusionState.contains(.visible),
                panelLevel: activePanel.map { Int($0.level.rawValue) },
                panelScreenFrame: activePanel?.screen?.frame,
                panelScreenVisibleFrame: activePanel?.screen?.visibleFrame,
                panelIntersectsScreen: activePanel.flatMap { panel in
                    panel.screen.map { panel.frame.intersects($0.frame) }
                },
                frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            ))
            #endif
            return nil
        }

        let measuredSize = (text as NSString).size(withAttributes: [.font: font])
        let requestedTextTopLeft = AXScreenCoordinateConverter.appKitTopLeftPoint(
            fromAXTopLeft: CGPoint(
                x: placement.caretRect.maxX,
                y: placement.caretRect.minY
            )
        )
        let backingAlignment = AppKitGhostTextOverlayLayout.backingAlignment(
            requestedTextTopLeft: requestedTextTopLeft,
            backingScale: AppKitGhostTextOverlayLayout.backingScale(
                forAppKitPoint: requestedTextTopLeft
            )
        )
        let effectiveInlineWidth = AppKitGhostTextOverlayLayout.effectiveInlineWidth(
            authorizedWidth: placement.remainingInlineWidth,
            backingAlignment: backingAlignment
        )
        guard measuredSize.width <= effectiveInlineWidth else {
            #if DEBUG
            SlackSurfaceDiagnostics.recordRenderPlacement(SlackRenderPlacementReport(
                context: context,
                requestedText: text,
                placement: placement,
                outcome: "hidden",
                failureReason: "textExceedsBackingAlignedInlineWidth",
                measuredSize: measuredSize,
                labelFrame: nil,
                panelFrame: nil,
                appKitTopLeftPoint: nil,
                renderedFontName: font.fontName,
                renderedFontSize: font.pointSize,
                baseFontName: fontResolution.baseFont.fontName,
                baseFontSize: fontResolution.baseFont.pointSize,
                baseDefaultLineHeight: fontResolution.baseDefaultLineHeight,
                fontAdjustmentRatio: fontResolution.adjustmentRatio,
                usedLineHeightFontAdjustment: fontResolution.usedLineHeightAdjustment,
                fontAscender: font.ascender,
                fontDescender: font.descender,
                fontLeading: font.leading,
                fontCapHeight: font.capHeight,
                fontXHeight: font.xHeight,
                fontBoundingHeight: font.boundingRectForFont.height,
                defaultLineHeight: NSLayoutManager().defaultLineHeight(for: font),
                cellDrawingRect: nil,
                textDrawingRect: nil,
                baselineOffsetFromTop: nil,
                screenScale: nil,
                panelIsVisible: activePanel?.isVisible,
                panelIsOnActiveSpace: activePanel?.isOnActiveSpace,
                panelOcclusionVisible: activePanel?.occlusionState.contains(.visible),
                panelLevel: activePanel.map { Int($0.level.rawValue) },
                panelScreenFrame: activePanel?.screen?.frame,
                panelScreenVisibleFrame: activePanel?.screen?.visibleFrame,
                panelIntersectsScreen: activePanel.flatMap { panel in
                    panel.screen.map { panel.frame.intersects($0.frame) }
                },
                frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            ))
            #endif
            return nil
        }
        let lineSize = CGSize(
            width: max(1, measuredSize.width),
            height: max(
                ceil(measuredSize.height),
                placement.lineHeight ?? ceil(measuredSize.height)
            )
        )
        let panelSize = CGSize(
            width: lineSize.width + AppKitGhostTextOverlayLayout.transparentPanelMargin,
            height: lineSize.height + AppKitGhostTextOverlayLayout.transparentPanelMargin
        )
        let frame = CGRect(origin: .zero, size: panelSize)
        let label = SlackGhostTextView(frame: frame)
        let panel = makePanel(label: label)
        panel.setContentSize(panelSize)
        panel.setFrameTopLeftPoint(backingAlignment.panelTopLeft)
        guard let actualTextOriginOffset = AppKitGhostTextOverlayLayout.textOriginOffset(
            backingAlignedTextTopLeft: backingAlignment.backingAlignedTextTopLeft,
            panelFrame: panel.frame
        ) else {
            #if DEBUG
            GhostTextRenderDiagnostics.record(
                scope: Self.commonDiagnosticScope,
                outcome: "hidden",
                failureReason: "panelOriginAlignmentFailed",
                requestedText: text,
                placement: placement,
                fontResolution: fontResolution,
                measuredSize: measuredSize,
                labelFrame: label.frame,
                panelFrame: panel.frame
            )
            #endif
            return nil
        }
        let lineBounds = CGRect(origin: actualTextOriginOffset, size: lineSize)
        let drawingMetrics = SlackGhostTextOverlayLayout.metrics(
            measuredSize: measuredSize,
            font: font,
            bounds: lineBounds
        )
        label.configure(
            text: text,
            font: font,
            color: .placeholderTextColor,
            frame: frame,
            drawingMetrics: drawingMetrics
        )
        let topLeft = backingAlignment.backingAlignedTextTopLeft

        #if DEBUG
        let screen = panel.screen
        SlackSurfaceDiagnostics.recordRenderPlacement(SlackRenderPlacementReport(
            context: context,
            requestedText: text,
            placement: placement,
            outcome: "prepared",
            failureReason: nil,
            measuredSize: measuredSize,
            labelFrame: label.frame,
            panelFrame: panel.frame,
            appKitTopLeftPoint: topLeft,
            renderedFontName: font.fontName,
            renderedFontSize: font.pointSize,
            baseFontName: fontResolution.baseFont.fontName,
            baseFontSize: fontResolution.baseFont.pointSize,
            baseDefaultLineHeight: fontResolution.baseDefaultLineHeight,
            fontAdjustmentRatio: fontResolution.adjustmentRatio,
            usedLineHeightFontAdjustment: fontResolution.usedLineHeightAdjustment,
            fontAscender: font.ascender,
            fontDescender: font.descender,
            fontLeading: font.leading,
            fontCapHeight: font.capHeight,
            fontXHeight: font.xHeight,
            fontBoundingHeight: font.boundingRectForFont.height,
            defaultLineHeight: NSLayoutManager().defaultLineHeight(for: font),
            cellDrawingRect: nil,
            textDrawingRect: label.drawingMetrics?.drawRect,
            baselineOffsetFromTop: label.drawingMetrics?.baselineOffsetFromTop,
            screenScale: screen?.backingScaleFactor,
            panelIsVisible: panel.isVisible,
            panelIsOnActiveSpace: panel.isOnActiveSpace,
            panelOcclusionVisible: panel.occlusionState.contains(.visible),
            panelLevel: Int(panel.level.rawValue),
            panelScreenFrame: screen?.frame,
            panelScreenVisibleFrame: screen?.visibleFrame,
            panelIntersectsScreen: screen.map { panel.frame.intersects($0.frame) },
            frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        ))
        let commonDrawingMetrics = label.drawingMetrics.map {
            AppKitGhostTextDrawingMetrics(
                measuredSize: $0.measuredSize,
                drawRect: $0.drawRect,
                baselineOffsetFromPanelTop: $0.baselineOffsetFromTop
            )
        }
        let commonGeometry = GhostTextRenderGeometry(
            backingAlignment: backingAlignment,
            actualTextTopLeft: CGPoint(
                x: panel.frame.minX + actualTextOriginOffset.x,
                y: panel.frame.maxY - actualTextOriginOffset.y
            ),
            drawingMetrics: commonDrawingMetrics,
            screen: panel.screen,
            panel: panel,
            preparationDurationMs: max(
                0,
                (ProcessInfo.processInfo.systemUptime - preparationStarted) * 1_000
            )
        )
        GhostTextRenderDiagnostics.record(
            scope: Self.commonDiagnosticScope,
            outcome: "prepared",
            failureReason: nil,
            requestedText: text,
            placement: placement,
            fontResolution: fontResolution,
            measuredSize: measuredSize,
            labelFrame: label.frame,
            panelFrame: panel.frame,
            renderGeometry: commonGeometry
        )
        #endif
        return { [weak self] in
            guard let self else { return false }
            self.panelLifecycle.commit(
                panel,
                show: { $0.orderFrontRegardless() },
                hide: { $0.orderOut(nil) }
            )
            #if DEBUG
            GhostTextRenderDiagnostics.record(
                scope: Self.commonDiagnosticScope,
                outcome: "committed",
                failureReason: nil,
                requestedText: text,
                placement: placement,
                fontResolution: fontResolution,
                measuredSize: measuredSize,
                labelFrame: label.frame,
                panelFrame: panel.frame,
                renderGeometry: commonGeometry.updating(panel: panel)
            )
            #endif
            return true
        }
    }

    func hide() {
        prepareHide()()
    }

    func prepareHide() -> @MainActor () -> Void {
        panelLifecycle.prepareHide { $0.orderOut(nil) }
    }

    private func makePanel(label: SlackGhostTextView) -> NSPanel {
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = label
        return panel
    }

}
