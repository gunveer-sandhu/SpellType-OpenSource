import AppKit
import SpellTypeSuggestionHandoff

@_spi(Validation) public enum GoogleDocsGhostTextOverlayStyle {
    public static let whiteComponent: CGFloat = 0.45
    public static let alphaComponent: CGFloat = 1.0

    static var textColor: NSColor {
        NSColor(white: whiteComponent, alpha: alphaComponent)
    }
}

@_spi(Validation)
@MainActor
public protocol GoogleDocsGhostTextDisplaying: AnyObject {
    func show(
        _ text: String,
        placement: SuggestionPlacement
    ) -> Bool
    func hide()
    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)?
    func prepareHide() -> @MainActor () -> Void
}

@_spi(Validation)
public extension GoogleDocsGhostTextDisplaying {
    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)? {
        { [weak self] in
            guard let self else { return false }
            return self.show(text, placement: placement)
        }
    }

    func prepareHide() -> @MainActor () -> Void {
        { [weak self] in
            self?.hide()
        }
    }
}

@_spi(Validation)
public struct GoogleDocsGhostTextDrawingMetrics: Equatable {
    public let measuredSize: CGSize
    public let drawRect: CGRect
    public let baselineOffsetFromTop: CGFloat
}

@_spi(Validation)
public struct GoogleDocsGhostTextVerticalPlacement: Equatable {
    public let axTopLeftY: CGFloat
    public let verticalOffset: CGFloat
    public let lineHeight: CGFloat?
    public let defaultLineHeight: CGFloat?
    public let drawingBaselineOffsetFromTop: CGFloat?
    public let fontAscender: CGFloat
    public let fontDescender: CGFloat
    public let fontLeading: CGFloat
}

@_spi(Validation)
public enum GoogleDocsGhostTextOverlayLayout {
    public static func drawingMetrics(
        text: String,
        font: NSFont,
        bounds: CGRect
    ) -> GoogleDocsGhostTextDrawingMetrics {
        let measuredSize = (text as NSString).size(withAttributes: [.font: font])
        return drawingMetrics(measuredSize: measuredSize, font: font, bounds: bounds)
    }

    static func drawingMetrics(
        measuredSize: CGSize,
        font: NSFont,
        bounds: CGRect
    ) -> GoogleDocsGhostTextDrawingMetrics {
        let drawWidth = min(max(1, measuredSize.width), max(1, bounds.width))
        let drawHeight = min(max(1, measuredSize.height), max(1, bounds.height))
        let originY = max(0, (bounds.height - drawHeight) / 2)
        let drawRect = CGRect(
            x: bounds.minX,
            y: bounds.minY + originY,
            width: drawWidth,
            height: drawHeight
        )
        return GoogleDocsGhostTextDrawingMetrics(
            measuredSize: measuredSize,
            drawRect: drawRect,
            baselineOffsetFromTop: drawRect.minY + font.ascender
        )
    }

    public static func verticalPlacement(
        placement: SuggestionPlacement,
        font: NSFont,
        drawingMetrics: GoogleDocsGhostTextDrawingMetrics? = nil
    ) -> GoogleDocsGhostTextVerticalPlacement {
        let lineHeight = resolvedLineHeight(for: placement)
        let defaultLineHeight = resolvedDefaultLineHeight(for: font)
        return GoogleDocsGhostTextVerticalPlacement(
            axTopLeftY: placement.caretRect.minY,
            verticalOffset: 0,
            lineHeight: lineHeight,
            defaultLineHeight: defaultLineHeight,
            drawingBaselineOffsetFromTop: drawingMetrics?.baselineOffsetFromTop,
            fontAscender: font.ascender,
            fontDescender: font.descender,
            fontLeading: font.leading
        )
    }

    private static func resolvedLineHeight(for placement: SuggestionPlacement) -> CGFloat? {
        if let lineHeight = placement.lineHeight,
           lineHeight.isFinite,
           lineHeight > 0 {
            return lineHeight
        }
        let caretHeight = placement.caretRect.height
        guard caretHeight.isFinite, caretHeight > 0 else {
            return nil
        }
        return caretHeight
    }

    private static func resolvedDefaultLineHeight(for font: NSFont) -> CGFloat? {
        let defaultLineHeight = NSLayoutManager().defaultLineHeight(for: font)
        guard defaultLineHeight.isFinite, defaultLineHeight > 0 else {
            return nil
        }
        return defaultLineHeight
    }
}

@MainActor
private final class GoogleDocsGhostTextView: NSView {
    var text: String = "" {
        didSet { needsDisplay = true }
    }
    var textFont: NSFont = NSFont.systemFont(ofSize: NSFont.systemFontSize) {
        didSet { needsDisplay = true }
    }
    var textColor: NSColor = GoogleDocsGhostTextOverlayStyle.textColor {
        didSet { needsDisplay = true }
    }
    private(set) var drawingMetrics: GoogleDocsGhostTextDrawingMetrics?

    override var isFlipped: Bool {
        true
    }

    func configure(
        text: String,
        font: NSFont,
        color: NSColor,
        frame: CGRect,
        drawingMetrics: GoogleDocsGhostTextDrawingMetrics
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
final class GoogleDocsGhostTextOverlay: GoogleDocsGhostTextDisplaying {
    private let panelLifecycle = AppKitGhostTextPanelLifecycle<NSPanel>()
    private let requiresConcreteFontSize: Bool
    #if DEBUG
    private let diagnosticBrowserKind: String
    private let diagnosticAppBundleId: String
    private let commonDiagnosticScope: GhostTextRenderDiagnostics.Scope
    #endif

    private var activePanel: NSPanel? {
        panelLifecycle.activePanel
    }

    init(
        requiresConcreteFontSize: Bool = false,
        diagnosticBrowserKind: String,
        diagnosticAppBundleId: String
    ) {
        self.requiresConcreteFontSize = requiresConcreteFontSize
        #if DEBUG
        self.diagnosticBrowserKind = diagnosticBrowserKind
        self.diagnosticAppBundleId = diagnosticAppBundleId
        self.commonDiagnosticScope = GhostTextRenderDiagnostics.Scope(
            eventName: "googleDocs.surface.render.placement",
            subsystem: "surface.googleDocs.\(diagnosticBrowserKind)",
            appBundleId: diagnosticAppBundleId
        )
        #else
        _ = (diagnosticBrowserKind, diagnosticAppBundleId)
        #endif
    }

    func show(
        _ text: String,
        placement: SuggestionPlacement
    ) -> Bool {
        guard let commit = prepareShow(text, placement: placement) else {
            return false
        }
        return commit()
    }

    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)? {
        #if DEBUG
        let preparationStarted = ProcessInfo.processInfo.systemUptime
        #endif
        guard !requiresConcreteFontSize || placement.fontSize != nil else {
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordGhostTextRender(
                browserKind: diagnosticBrowserKind,
                appBundleId: diagnosticAppBundleId,
                result: "rejected",
                reason: "missingConcreteFontSize",
                text: text,
                placement: placement,
                fontResolution: nil,
                measuredWidth: nil,
                drawingMetrics: nil,
                verticalPlacement: nil
            )
            #endif
            return nil
        }
        guard let fontResolution = AppKitSuggestionFontResolver.resolve(placement: placement),
              placement.remainingInlineWidth > 0 else {
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordGhostTextRender(
                browserKind: diagnosticBrowserKind,
                appBundleId: diagnosticAppBundleId,
                result: "rejected",
                reason: "fontOrInlineWidthUnavailable",
                text: text,
                placement: placement,
                fontResolution: nil,
                measuredWidth: nil,
                drawingMetrics: nil,
                verticalPlacement: nil
            )
            #endif
            return nil
        }
        let font = fontResolution.renderedFont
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
            GoogleDocsSurfaceDiagnostics.recordGhostTextRender(
                browserKind: diagnosticBrowserKind,
                appBundleId: diagnosticAppBundleId,
                result: "rejected",
                reason: "doesNotFitBackingAlignedInlineWidth",
                text: text,
                placement: placement,
                fontResolution: fontResolution,
                measuredWidth: measuredSize.width,
                drawingMetrics: nil,
                verticalPlacement: nil
            )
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
        let label = GoogleDocsGhostTextView(frame: frame)
        let panel = makePanel(label: label)
        panel.setContentSize(panelSize)
        panel.setFrameTopLeftPoint(backingAlignment.panelTopLeft)
        guard let actualTextOriginOffset = AppKitGhostTextOverlayLayout.textOriginOffset(
            backingAlignedTextTopLeft: backingAlignment.backingAlignedTextTopLeft,
            panelFrame: panel.frame
        ) else {
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordGhostTextRender(
                browserKind: diagnosticBrowserKind,
                appBundleId: diagnosticAppBundleId,
                result: "rejected",
                reason: "panelOriginAlignmentFailed",
                text: text,
                placement: placement,
                fontResolution: fontResolution,
                measuredWidth: measuredSize.width,
                drawingMetrics: nil,
                verticalPlacement: nil
            )
            #endif
            return nil
        }
        let lineBounds = CGRect(origin: actualTextOriginOffset, size: lineSize)
        let drawingMetrics = GoogleDocsGhostTextOverlayLayout.drawingMetrics(
            measuredSize: measuredSize,
            font: font,
            bounds: lineBounds
        )
        label.configure(
            text: text,
            font: font,
            color: GoogleDocsGhostTextOverlayStyle.textColor,
            frame: frame,
            drawingMetrics: drawingMetrics
        )
        #if DEBUG
        let verticalPlacement = GoogleDocsGhostTextOverlayLayout.verticalPlacement(
            placement: placement,
            font: font,
            drawingMetrics: drawingMetrics
        )
        GoogleDocsSurfaceDiagnostics.recordGhostTextRender(
            browserKind: diagnosticBrowserKind,
            appBundleId: diagnosticAppBundleId,
            result: "prepared",
            reason: "shown",
            text: text,
            placement: placement,
            fontResolution: fontResolution,
            measuredWidth: measuredSize.width,
            drawingMetrics: drawingMetrics,
            verticalPlacement: verticalPlacement
        )
        let commonGeometry = GhostTextRenderGeometry(
            backingAlignment: backingAlignment,
            actualTextTopLeft: CGPoint(
                x: panel.frame.minX + actualTextOriginOffset.x,
                y: panel.frame.maxY - actualTextOriginOffset.y
            ),
            drawingMetrics: AppKitGhostTextDrawingMetrics(
                measuredSize: drawingMetrics.measuredSize,
                drawRect: drawingMetrics.drawRect,
                baselineOffsetFromPanelTop: drawingMetrics.baselineOffsetFromTop
            ),
            screen: panel.screen,
            panel: panel,
            preparationDurationMs: max(
                0,
                (ProcessInfo.processInfo.systemUptime - preparationStarted) * 1_000
            )
        )
        GhostTextRenderDiagnostics.record(
            scope: commonDiagnosticScope,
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
                scope: self.commonDiagnosticScope,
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

    private func makePanel(label: GoogleDocsGhostTextView) -> NSPanel {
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
