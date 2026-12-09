import AppKit
import CoreGraphics
import Foundation
import SpellTypeDiagnostics
import SpellTypeSuggestionHandoff

@MainActor
struct GhostTextRenderGeometry {
    let requestedTextTopLeft: CGPoint
    let backingAlignedTextTopLeft: CGPoint
    let actualTextTopLeft: CGPoint
    let textOriginOffset: CGPoint
    let backingScale: CGFloat
    let drawingRect: CGRect?
    let baselineOffsetFromPanelTop: CGFloat?
    let appKitScreenNumber: UInt32?
    let screenFrame: CGRect?
    let screenVisibleFrame: CGRect?
    let panelIsVisible: Bool
    let panelIsOnActiveSpace: Bool
    let panelOcclusionVisible: Bool
    let preparationDurationMs: Double?

    init(
        backingAlignment: AppKitGhostTextBackingAlignment,
        actualTextTopLeft: CGPoint,
        drawingMetrics: AppKitGhostTextDrawingMetrics?,
        screen: NSScreen?,
        panel: NSPanel,
        preparationDurationMs: Double?
    ) {
        requestedTextTopLeft = backingAlignment.requestedTextTopLeft
        backingAlignedTextTopLeft = backingAlignment.backingAlignedTextTopLeft
        self.actualTextTopLeft = actualTextTopLeft
        textOriginOffset = backingAlignment.textOriginOffset
        backingScale = backingAlignment.backingScale
        drawingRect = drawingMetrics?.drawRect
        baselineOffsetFromPanelTop = drawingMetrics?.baselineOffsetFromPanelTop
        appKitScreenNumber =
            (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value
        screenFrame = screen?.frame
        screenVisibleFrame = screen?.visibleFrame
        panelIsVisible = panel.isVisible
        panelIsOnActiveSpace = panel.isOnActiveSpace
        panelOcclusionVisible = panel.occlusionState.contains(.visible)
        self.preparationDurationMs = preparationDurationMs
    }

    func updating(panel: NSPanel) -> GhostTextRenderGeometry {
        GhostTextRenderGeometry(
            requestedTextTopLeft: requestedTextTopLeft,
            backingAlignedTextTopLeft: backingAlignedTextTopLeft,
            actualTextTopLeft: actualTextTopLeft,
            textOriginOffset: textOriginOffset,
            backingScale: backingScale,
            drawingRect: drawingRect,
            baselineOffsetFromPanelTop: baselineOffsetFromPanelTop,
            appKitScreenNumber: appKitScreenNumber,
            screenFrame: panel.screen?.frame ?? screenFrame,
            screenVisibleFrame: panel.screen?.visibleFrame ?? screenVisibleFrame,
            panelIsVisible: panel.isVisible,
            panelIsOnActiveSpace: panel.isOnActiveSpace,
            panelOcclusionVisible: panel.occlusionState.contains(.visible),
            preparationDurationMs: preparationDurationMs
        )
    }

    private init(
        requestedTextTopLeft: CGPoint,
        backingAlignedTextTopLeft: CGPoint,
        actualTextTopLeft: CGPoint,
        textOriginOffset: CGPoint,
        backingScale: CGFloat,
        drawingRect: CGRect?,
        baselineOffsetFromPanelTop: CGFloat?,
        appKitScreenNumber: UInt32?,
        screenFrame: CGRect?,
        screenVisibleFrame: CGRect?,
        panelIsVisible: Bool,
        panelIsOnActiveSpace: Bool,
        panelOcclusionVisible: Bool,
        preparationDurationMs: Double?
    ) {
        self.requestedTextTopLeft = requestedTextTopLeft
        self.backingAlignedTextTopLeft = backingAlignedTextTopLeft
        self.actualTextTopLeft = actualTextTopLeft
        self.textOriginOffset = textOriginOffset
        self.backingScale = backingScale
        self.drawingRect = drawingRect
        self.baselineOffsetFromPanelTop = baselineOffsetFromPanelTop
        self.appKitScreenNumber = appKitScreenNumber
        self.screenFrame = screenFrame
        self.screenVisibleFrame = screenVisibleFrame
        self.panelIsVisible = panelIsVisible
        self.panelIsOnActiveSpace = panelIsOnActiveSpace
        self.panelOcclusionVisible = panelOcclusionVisible
        self.preparationDurationMs = preparationDurationMs
    }
}

enum GhostTextRenderDiagnostics {
    static func record(
        scope: Scope,
        outcome: String,
        failureReason: String?,
        requestedText: String,
        placement: SuggestionPlacement,
        fontResolution: AppKitSuggestionFontResolution?,
        measuredSize: CGSize?,
        labelFrame: CGRect?,
        panelFrame: CGRect?,
        renderGeometry: GhostTextRenderGeometry? = nil
    ) {
        #if DEBUG
        guard DevelopmentDiagnostics.shared.isRecordingEnabled() else { return }
        var fields: [String: String] = [
            "requestedText": requestedText,
            "requestedTextLength": String(requestedText.count),
            "outcome": outcome,
            "failureReason": failureReason ?? "nil",
            "renderedFontName": fontResolution?.renderedFont.fontName ?? "nil",
            "renderedFontSize": fontResolution.map { format($0.renderedFont.pointSize) } ?? "nil",
            "baseFontName": fontResolution?.baseFont.fontName ?? "nil",
            "baseFontSize": fontResolution.map { format($0.baseFont.pointSize) } ?? "nil",
            "baseDefaultLineHeight": fontResolution.map { format($0.baseDefaultLineHeight) } ?? "nil",
            "fontAdjustmentRatio": fontResolution.map { format($0.adjustmentRatio) } ?? "nil",
            "usedLineHeightFontAdjustment": fontResolution.map { bool($0.usedLineHeightAdjustment) } ?? "nil",
        ]
        fields.merge(placementFields(placement, prefix: "placement")) { existing, _ in existing }
        #if DEBUG
        fields.merge(placement.diagnosticFields) { existing, _ in existing }
        #endif
        if let measuredSize {
            fields.merge(sizeFields(measuredSize, prefix: "measuredSize")) { existing, _ in existing }
        }
        if let labelFrame {
            fields.merge(rectFields(labelFrame, prefix: "labelFrame")) { existing, _ in existing }
        }
        if let panelFrame {
            fields.merge(rectFields(panelFrame, prefix: "panelFrame")) { existing, _ in existing }
        }
        if let renderGeometry {
            fields.merge(pointFields(
                renderGeometry.requestedTextTopLeft,
                prefix: "requestedTextTopLeft"
            )) { existing, _ in existing }
            fields.merge(pointFields(
                renderGeometry.backingAlignedTextTopLeft,
                prefix: "backingAlignedTextTopLeft"
            )) { existing, _ in existing }
            fields.merge(pointFields(
                renderGeometry.actualTextTopLeft,
                prefix: "actualTextTopLeft"
            )) { existing, _ in existing }
            fields.merge(pointFields(
                renderGeometry.textOriginOffset,
                prefix: "textOriginOffset"
            )) { existing, _ in existing }
            fields["backingScale"] = format(renderGeometry.backingScale)
            fields["appKitScreenNumber"] =
                renderGeometry.appKitScreenNumber.map(String.init) ?? "nil"
            fields["panelIsVisible"] = bool(renderGeometry.panelIsVisible)
            fields["panelIsOnActiveSpace"] = bool(renderGeometry.panelIsOnActiveSpace)
            fields["panelOcclusionVisible"] = bool(renderGeometry.panelOcclusionVisible)
            fields["preparationDurationMs"] = renderGeometry.preparationDurationMs.map {
                String(format: "%.3f", $0)
            } ?? "nil"
            if let drawingRect = renderGeometry.drawingRect {
                fields.merge(rectFields(drawingRect, prefix: "textDrawingRect")) { existing, _ in existing }
            }
            if let baselineOffset = renderGeometry.baselineOffsetFromPanelTop {
                fields["baselineOffsetFromPanelTop"] = format(baselineOffset)
            }
            if let screenFrame = renderGeometry.screenFrame {
                fields.merge(rectFields(screenFrame, prefix: "screenFrame")) { existing, _ in existing }
            }
            if let screenVisibleFrame = renderGeometry.screenVisibleFrame {
                fields.merge(rectFields(screenVisibleFrame, prefix: "screenVisibleFrame")) {
                    existing, _ in existing
                }
            }
            fields["requestedToActualDeltaX"] = format(
                renderGeometry.actualTextTopLeft.x - renderGeometry.requestedTextTopLeft.x
            )
            fields["requestedToActualDeltaY"] = format(
                renderGeometry.actualTextTopLeft.y - renderGeometry.requestedTextTopLeft.y
            )
            fields["backingAlignedToActualDeltaX"] = format(
                renderGeometry.actualTextTopLeft.x - renderGeometry.backingAlignedTextTopLeft.x
            )
            fields["backingAlignedToActualDeltaY"] = format(
                renderGeometry.actualTextTopLeft.y - renderGeometry.backingAlignedTextTopLeft.y
            )
        }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: scope.eventName,
            subsystem: scope.subsystem,
            appBundleId: scope.appBundleId,
            fields: fields
        ))
        #else
        _ = scope
        _ = outcome
        _ = failureReason
        _ = requestedText
        _ = placement
        _ = fontResolution
        _ = measuredSize
        _ = labelFrame
        _ = panelFrame
        _ = renderGeometry
        #endif
    }

    struct Scope: Equatable {
        let eventName: String
        let subsystem: String
        let appBundleId: String
    }

    private static func placementFields(_ placement: SuggestionPlacement, prefix: String) -> [String: String] {
        var fields = rectFields(placement.composeFrame, prefix: "\(prefix).composeFrame")
        fields.merge(rectFields(placement.caretRect, prefix: "\(prefix).caretRect")) { existing, _ in existing }
        fields["\(prefix).remainingInlineWidth"] = format(placement.remainingInlineWidth)
        fields["\(prefix).lineHeight"] = placement.lineHeight.map(format) ?? "nil"
        fields["\(prefix).fontName"] = placement.fontName ?? "nil"
        fields["\(prefix).fontSize"] = placement.fontSize.map(format) ?? "nil"
        return fields
    }

    private static func rectFields(_ rect: CGRect, prefix: String) -> [String: String] {
        [
            "\(prefix).x": format(rect.origin.x),
            "\(prefix).y": format(rect.origin.y),
            "\(prefix).width": format(rect.size.width),
            "\(prefix).height": format(rect.size.height),
        ]
    }

    private static func sizeFields(_ size: CGSize, prefix: String) -> [String: String] {
        [
            "\(prefix).width": format(size.width),
            "\(prefix).height": format(size.height),
        ]
    }

    private static func pointFields(_ point: CGPoint, prefix: String) -> [String: String] {
        [
            "\(prefix).x": format(point.x),
            "\(prefix).y": format(point.y),
        ]
    }

    private static func format(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }

    private static func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }
}
