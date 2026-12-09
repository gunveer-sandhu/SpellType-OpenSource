import AppKit
import SpellTypeSuggestionHandoff

enum AppKitGhostTextVerticalAlignment: Equatable {
    case centeredIntegral
    case centeredFractional
    case bottomIntegral
}

struct AppKitGhostTextDrawingMetrics: Equatable {
    let measuredSize: CGSize
    let drawRect: CGRect
    let baselineOffsetFromPanelTop: CGFloat
}

struct AppKitGhostTextBackingAlignment: Equatable {
    let requestedTextTopLeft: CGPoint
    let backingAlignedTextTopLeft: CGPoint
    let panelTopLeft: CGPoint
    let textOriginOffset: CGPoint
    let backingScale: CGFloat
}

@MainActor
final class AppKitGhostTextPanelLifecycle<Panel: AnyObject> {
    private(set) var activePanel: Panel?

    func commit(
        _ panel: Panel,
        show: (Panel) -> Void,
        hide: (Panel) -> Void
    ) {
        let previousPanel = activePanel
        show(panel)
        if let previousPanel {
            hide(previousPanel)
        }
        activePanel = panel
    }

    func prepareHide(
        hide: @escaping @MainActor (Panel) -> Void
    ) -> @MainActor () -> Void {
        guard let panelToHide = activePanel else {
            return {}
        }
        return { [weak self] in
            guard let self,
                  self.activePanel === panelToHide else { return }
            hide(panelToHide)
            self.activePanel = nil
        }
    }
}

enum AppKitGhostTextOverlayLayout {
    static let transparentPanelMargin: CGFloat = 1

    static func backingScale(forAppKitPoint point: CGPoint) -> CGFloat {
        screen(containing: point)?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
    }

    static func backingAlignment(
        requestedTextTopLeft: CGPoint,
        backingScale: CGFloat
    ) -> AppKitGhostTextBackingAlignment {
        let scale = max(1, backingScale)
        let target = CGPoint(
            x: (requestedTextTopLeft.x * scale).rounded() / scale,
            y: (requestedTextTopLeft.y * scale).rounded() / scale
        )
        let panelTopLeft = CGPoint(
            x: floor(target.x),
            y: ceil(target.y)
        )
        return AppKitGhostTextBackingAlignment(
            requestedTextTopLeft: requestedTextTopLeft,
            backingAlignedTextTopLeft: target,
            panelTopLeft: panelTopLeft,
            textOriginOffset: CGPoint(
                x: target.x - panelTopLeft.x,
                y: panelTopLeft.y - target.y
            ),
            backingScale: scale
        )
    }

    static func textOriginOffset(
        backingAlignedTextTopLeft: CGPoint,
        panelFrame: CGRect
    ) -> CGPoint? {
        let offset = CGPoint(
            x: backingAlignedTextTopLeft.x - panelFrame.minX,
            y: panelFrame.maxY - backingAlignedTextTopLeft.y
        )
        guard offset.x >= 0,
              offset.y >= 0,
              offset.x <= transparentPanelMargin,
              offset.y <= transparentPanelMargin else {
            return nil
        }
        return offset
    }

    static func drawingMetrics(
        measuredSize: CGSize,
        font: NSFont,
        lineBounds: CGRect,
        verticalAlignment: AppKitGhostTextVerticalAlignment
    ) -> AppKitGhostTextDrawingMetrics {
        let drawWidth = min(max(1, measuredSize.width), max(1, lineBounds.width))
        let drawHeight = min(max(1, measuredSize.height), max(1, lineBounds.height))
        let localOriginY: CGFloat
        switch verticalAlignment {
        case .centeredIntegral:
            localOriginY = max(0, floor((lineBounds.height - drawHeight) / 2))
        case .centeredFractional:
            localOriginY = max(0, (lineBounds.height - drawHeight) / 2)
        case .bottomIntegral:
            localOriginY = max(0, floor(lineBounds.height - drawHeight))
        }
        let drawRect = CGRect(
            x: lineBounds.minX,
            y: lineBounds.minY + localOriginY,
            width: drawWidth,
            height: drawHeight
        )
        return AppKitGhostTextDrawingMetrics(
            measuredSize: measuredSize,
            drawRect: drawRect,
            baselineOffsetFromPanelTop: drawRect.minY + font.ascender
        )
    }

    static func effectiveInlineWidth(
        authorizedWidth: CGFloat,
        backingAlignment: AppKitGhostTextBackingAlignment
    ) -> CGFloat {
        let rightwardAlignmentDelta = max(
            0,
            backingAlignment.backingAlignedTextTopLeft.x -
                backingAlignment.requestedTextTopLeft.x
        )
        return max(0, authorizedWidth - rightwardAlignmentDelta)
    }

    private static func screen(containing point: CGPoint) -> NSScreen? {
        if let containing = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
            return containing
        }
        return NSScreen.screens.min { lhs, rhs in
            squaredDistance(from: point, to: lhs.frame) < squaredDistance(from: point, to: rhs.frame)
        }
    }

    private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(max(rect.minX - point.x, 0), point.x - rect.maxX)
        let dy = max(max(rect.minY - point.y, 0), point.y - rect.maxY)
        return (dx * dx) + (dy * dy)
    }
}

@MainActor
private final class AppKitGhostTextView: NSView {
    private var text = ""
    private var textFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private var textColor = NSColor.placeholderTextColor
    private(set) var drawingMetrics: AppKitGhostTextDrawingMetrics?

    override var isFlipped: Bool {
        true
    }

    func configure(
        text: String,
        font: NSFont,
        color: NSColor,
        drawingMetrics: AppKitGhostTextDrawingMetrics
    ) {
        self.text = text
        self.textFont = font
        self.textColor = color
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
final class AppKitGhostTextOverlayRenderer {
    struct Configuration {
        let diagnosticScope: GhostTextRenderDiagnostics.Scope
        let textColor: NSColor
        let verticalAlignment: AppKitGhostTextVerticalAlignment
    }

    private let configuration: Configuration
    private let panelLifecycle = AppKitGhostTextPanelLifecycle<NSPanel>()

    private var activePanel: NSPanel? {
        panelLifecycle.activePanel
    }

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)? {
        #if DEBUG
        let preparationStarted: TimeInterval? = ProcessInfo.processInfo.systemUptime
        #else
        let preparationStarted: TimeInterval? = nil
        #endif
        guard !text.isEmpty else {
            recordHidden(
                reason: "emptyText",
                text: text,
                placement: placement,
                fontResolution: nil,
                measuredSize: nil
            )
            return nil
        }
        guard let fontResolution = AppKitSuggestionFontResolver.resolve(placement: placement) else {
            recordHidden(
                reason: "fontUnavailable",
                text: text,
                placement: placement,
                fontResolution: nil,
                measuredSize: nil
            )
            return nil
        }
        guard placement.remainingInlineWidth > 0 else {
            recordHidden(
                reason: "noRemainingInlineWidth",
                text: text,
                placement: placement,
                fontResolution: fontResolution,
                measuredSize: nil
            )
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
            recordHidden(
                reason: "textExceedsBackingAlignedInlineWidth",
                text: text,
                placement: placement,
                fontResolution: fontResolution,
                measuredSize: measuredSize
            )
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
        let label = AppKitGhostTextView(frame: CGRect(origin: .zero, size: panelSize))
        let panel = makePanel(label: label)
        panel.setContentSize(panelSize)
        panel.setFrameTopLeftPoint(backingAlignment.panelTopLeft)

        guard let actualTextOriginOffset = AppKitGhostTextOverlayLayout.textOriginOffset(
            backingAlignedTextTopLeft: backingAlignment.backingAlignedTextTopLeft,
            panelFrame: panel.frame
        ) else {
            #if DEBUG
            GhostTextRenderDiagnostics.record(
                scope: configuration.diagnosticScope,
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
        let drawingMetrics = AppKitGhostTextOverlayLayout.drawingMetrics(
            measuredSize: measuredSize,
            font: font,
            lineBounds: lineBounds,
            verticalAlignment: configuration.verticalAlignment
        )
        label.configure(
            text: text,
            font: font,
            color: configuration.textColor,
            drawingMetrics: drawingMetrics
        )
        #if DEBUG
        let geometry = GhostTextRenderGeometry(
            backingAlignment: backingAlignment,
            actualTextTopLeft: CGPoint(
                x: panel.frame.minX + actualTextOriginOffset.x,
                y: panel.frame.maxY - actualTextOriginOffset.y
            ),
            drawingMetrics: label.drawingMetrics,
            screen: panel.screen,
            panel: panel,
            preparationDurationMs: preparationDurationMs(since: preparationStarted)
        )
        GhostTextRenderDiagnostics.record(
            scope: configuration.diagnosticScope,
            outcome: "prepared",
            failureReason: nil,
            requestedText: text,
            placement: placement,
            fontResolution: fontResolution,
            measuredSize: measuredSize,
            labelFrame: label.frame,
            panelFrame: panel.frame,
            renderGeometry: geometry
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
                scope: self.configuration.diagnosticScope,
                outcome: "committed",
                failureReason: nil,
                requestedText: text,
                placement: placement,
                fontResolution: fontResolution,
                measuredSize: measuredSize,
                labelFrame: label.frame,
                panelFrame: panel.frame,
                renderGeometry: geometry.updating(panel: panel)
            )
            #endif
            return true
        }
    }

    func prepareHide() -> @MainActor () -> Void {
        panelLifecycle.prepareHide { $0.orderOut(nil) }
    }

    func show(_ text: String, placement: SuggestionPlacement) -> Bool {
        guard let commit = prepareShow(text, placement: placement) else {
            return false
        }
        return commit()
    }

    func hide() {
        prepareHide()()
    }

    private func recordHidden(
        reason: String,
        text: String,
        placement: SuggestionPlacement,
        fontResolution: AppKitSuggestionFontResolution?,
        measuredSize: CGSize?
    ) {
        #if DEBUG
        GhostTextRenderDiagnostics.record(
            scope: configuration.diagnosticScope,
            outcome: "hidden",
            failureReason: reason,
            requestedText: text,
            placement: placement,
            fontResolution: fontResolution,
            measuredSize: measuredSize,
            labelFrame: nil,
            panelFrame: activePanel?.frame
        )
        #else
        _ = (reason, text, placement, fontResolution, measuredSize)
        #endif
    }

    private func makePanel(label: NSView) -> NSPanel {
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

    private func preparationDurationMs(since started: TimeInterval?) -> Double? {
        #if DEBUG
        guard let started else { return nil }
        return max(0, (ProcessInfo.processInfo.systemUptime - started) * 1_000)
        #else
        _ = started
        return nil
        #endif
    }
}
