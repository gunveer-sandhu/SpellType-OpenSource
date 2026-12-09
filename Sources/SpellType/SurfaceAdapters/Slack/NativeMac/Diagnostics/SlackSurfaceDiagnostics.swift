import CoreGraphics
import Foundation
import SpellTypeDiagnostics
import SpellTypeSuggestionHandoff

struct SlackInjectionSkippedReport: Equatable {
    let requestedText: String
    let surfaceProof: SuggestionSurfaceState
    let renderedSurfaceProof: SuggestionSurfaceState
    let reason: String
}

struct SlackRenderPlacementReport: Equatable {
    let context: SlackGhostTextRenderContext?
    let requestedText: String
    let placement: SuggestionPlacement
    let outcome: String
    let failureReason: String?
    let measuredSize: CGSize?
    let labelFrame: CGRect?
    let panelFrame: CGRect?
    let appKitTopLeftPoint: CGPoint?
    let renderedFontName: String?
    let renderedFontSize: CGFloat?
    let baseFontName: String?
    let baseFontSize: CGFloat?
    let baseDefaultLineHeight: CGFloat?
    let fontAdjustmentRatio: CGFloat?
    let usedLineHeightFontAdjustment: Bool?
    let fontAscender: CGFloat?
    let fontDescender: CGFloat?
    let fontLeading: CGFloat?
    let fontCapHeight: CGFloat?
    let fontXHeight: CGFloat?
    let fontBoundingHeight: CGFloat?
    let defaultLineHeight: CGFloat?
    let cellDrawingRect: CGRect?
    let textDrawingRect: CGRect?
    let baselineOffsetFromTop: CGFloat?
    let screenScale: CGFloat?
    let panelIsVisible: Bool?
    let panelIsOnActiveSpace: Bool?
    let panelOcclusionVisible: Bool?
    let panelLevel: Int?
    let panelScreenFrame: CGRect?
    let panelScreenVisibleFrame: CGRect?
    let panelIntersectsScreen: Bool?
    let frontmostBundleIdentifier: String?
}

struct SlackRenderRejectedReport: Equatable {
    let displayPlan: SuggestionDisplayPlan
    let surfaceProof: SuggestionSurfaceState
    let currentSurface: SuggestionSurfaceState?
    let reason: String
}

struct SlackPlacementExtractionAttemptReport: Equatable {
    let source: String
    let inputRange: SlackComposeTextRange
    let rect: CGRect?
    let rejectionReason: String?
}

struct SlackPlacementExtractionReport: Equatable {
    let selectedRange: SlackComposeTextRange
    let composeFrame: CGRect
    let outcome: String
    let source: String?
    let placement: SuggestionPlacement?
    let textStyle: SlackTextStyleResolutionReport?
    let lineHeight: SlackLineHeightResolution?
    let attempts: [SlackPlacementExtractionAttemptReport]
}

struct SlackTextStyleResolutionReport: Equatable {
    let extractionSource: String
    let rawFontName: String?
    let rawFontSize: CGFloat?
    let resolvedFontName: String?
    let resolvedFontSize: CGFloat?
    let fontNameSource: String
    let fontSizeSource: String
}

enum SlackSurfaceDiagnostics {
    private static let subsystem = "surface.slack.nativeMac"
    private static let appBundleId = "com.tinyspeck.slackmacgap"
    static var isEnabled: Bool {
        #if DEBUG
        DevelopmentDiagnostics.shared.isRecordingEnabled()
        #else
        false
        #endif
    }

    static func renderRejectedFields(for report: SlackRenderRejectedReport) -> [String: String] {
        fields(for: report)
    }

    static func recordInjectionSkipped(_ report: SlackInjectionSkippedReport) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "slack.surface.injection.skipped",
            subsystem: subsystem,
            appBundleId: appBundleId,
            fields: fields(for: report)
        ))
        #else
        _ = report
        #endif
    }

    static func recordRenderPlacement(_ report: SlackRenderPlacementReport) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "slack.surface.render.placement",
            subsystem: subsystem,
            appBundleId: appBundleId,
            fields: fields(for: report)
        ))
        #else
        _ = report
        #endif
    }

    static func recordRenderRejected(_ report: SlackRenderRejectedReport) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "slack.surface.render.rejected",
            subsystem: subsystem,
            appBundleId: appBundleId,
            fields: fields(for: report)
        ))
        #else
        _ = report
        #endif
    }

    static func recordPlacementExtraction(_ report: SlackPlacementExtractionReport) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "slack.surface.placement.extracted",
            subsystem: subsystem,
            appBundleId: appBundleId,
            fields: fields(for: report)
        ))
        #else
        _ = report
        #endif
    }

    private static func fields(for report: SlackInjectionSkippedReport) -> [String: String] {
        var fields = surfaceFields(report.surfaceProof, prefix: "surface")
        fields.merge(surfaceFields(report.renderedSurfaceProof, prefix: "renderedSurface")) { existing, _ in existing }
        fields["requestedText"] = report.requestedText
        fields["requestedTextLength"] = String(report.requestedText.count)
        fields["reason"] = report.reason
        return fields
    }

    private static func fields(for report: SlackRenderPlacementReport) -> [String: String] {
        var fields: [String: String] = [
            "requestedText": report.requestedText,
            "requestedTextLength": String(report.requestedText.count),
            "outcome": report.outcome,
            "failureReason": report.failureReason ?? "nil",
            "renderedFontName": report.renderedFontName ?? "nil",
            "renderedFontSize": report.renderedFontSize.map(format) ?? "nil",
            "baseFontName": report.baseFontName ?? "nil",
            "baseFontSize": report.baseFontSize.map(format) ?? "nil",
            "baseDefaultLineHeight": report.baseDefaultLineHeight.map(format) ?? "nil",
            "fontAdjustmentRatio": report.fontAdjustmentRatio.map(format) ?? "nil",
            "usedLineHeightFontAdjustment": report.usedLineHeightFontAdjustment.map(bool) ?? "nil",
            "fontAscender": report.fontAscender.map(format) ?? "nil",
            "fontDescender": report.fontDescender.map(format) ?? "nil",
            "fontLeading": report.fontLeading.map(format) ?? "nil",
            "fontCapHeight": report.fontCapHeight.map(format) ?? "nil",
            "fontXHeight": report.fontXHeight.map(format) ?? "nil",
            "fontBoundingHeight": report.fontBoundingHeight.map(format) ?? "nil",
            "defaultLineHeight": report.defaultLineHeight.map(format) ?? "nil",
            "baselineOffsetFromTop": report.baselineOffsetFromTop.map(format) ?? "nil",
            "screenScale": report.screenScale.map(format) ?? "nil",
            "panelIsVisible": report.panelIsVisible.map(bool) ?? "nil",
            "panelIsOnActiveSpace": report.panelIsOnActiveSpace.map(bool) ?? "nil",
            "panelOcclusionVisible": report.panelOcclusionVisible.map(bool) ?? "nil",
            "panelLevel": report.panelLevel.map(String.init) ?? "nil",
            "panelIntersectsScreen": report.panelIntersectsScreen.map(bool) ?? "nil",
            "frontmostBundleIdentifier": report.frontmostBundleIdentifier ?? "nil",
        ]
        if let context = report.context {
            fields["displayID"] = String(context.displayID)
            fields["surfaceID"] = context.surfaceID
            fields["revisionId"] = String(context.revisionId)
            fields["expectedDraft"] = context.expectedDraft
            fields["surfaceDraft"] = context.surfaceDraft
            fields["suggestionText"] = context.suggestionText
            fields["acceptanceUnits"] = context.acceptanceUnits.joined(separator: "\u{1f}")
        }
        fields.merge(placementFields(report.placement, prefix: "placement")) { existing, _ in existing }
        if let measuredSize = report.measuredSize {
            fields.merge(sizeFields(measuredSize, prefix: "measuredSize")) { existing, _ in existing }
        }
        if let labelFrame = report.labelFrame {
            fields.merge(rectFields(labelFrame, prefix: "labelFrame")) { existing, _ in existing }
        }
        if let panelFrame = report.panelFrame {
            fields.merge(rectFields(panelFrame, prefix: "panelFrame")) { existing, _ in existing }
        }
        if let cellDrawingRect = report.cellDrawingRect {
            fields.merge(rectFields(cellDrawingRect, prefix: "cellDrawingRect")) { existing, _ in existing }
        }
        if let textDrawingRect = report.textDrawingRect {
            fields.merge(rectFields(textDrawingRect, prefix: "textDrawingRect")) { existing, _ in existing }
        }
        if let appKitTopLeftPoint = report.appKitTopLeftPoint {
            fields.merge(pointFields(appKitTopLeftPoint, prefix: "appKitTopLeft")) { existing, _ in existing }
        }
        if let panelScreenFrame = report.panelScreenFrame {
            fields.merge(rectFields(panelScreenFrame, prefix: "panelScreenFrame")) { existing, _ in existing }
        }
        if let panelScreenVisibleFrame = report.panelScreenVisibleFrame {
            fields.merge(rectFields(panelScreenVisibleFrame, prefix: "panelScreenVisibleFrame")) { existing, _ in existing }
        }
        return fields
    }

    private static func fields(for report: SlackRenderRejectedReport) -> [String: String] {
        var fields = surfaceFields(report.surfaceProof, prefix: "surface")
        if let currentSurface = report.currentSurface {
            fields.merge(surfaceFields(currentSurface, prefix: "currentSurface")) { existing, _ in existing }
        }
        fields["reason"] = report.reason
        fields["displayID"] = String(report.displayPlan.displayID)
        fields["display.surfaceID"] = report.displayPlan.surfaceID
        fields["display.revisionId"] = String(report.displayPlan.revisionId)
        fields["display.expectedDraft"] = report.displayPlan.expectedDraft
        fields["display.suggestionText"] = report.displayPlan.suggestionText
        fields["display.acceptanceUnits"] = report.displayPlan.acceptanceUnits.joined(separator: "\u{1f}")
        fields["surfaceIDMatches"] = bool(report.displayPlan.surfaceID == report.surfaceProof.surfaceID)
        fields["revisionIdMatches"] = bool(report.displayPlan.revisionId == report.surfaceProof.revisionId)
        fields["expectedDraftMatches"] = bool(
            SuggestionTextBytes.equals(
                report.displayPlan.expectedDraft,
                report.surfaceProof.draft
            )
        )
        fields["expectedDraftExtendsSurfaceDraft"] = bool(
            SuggestionTextBytes.hasPrefix(
                report.displayPlan.expectedDraft,
                report.surfaceProof.draft
            )
        )
        fields["hasCurrentSurface"] = bool(report.currentSurface != nil)
        fields["expectedDraftMatchesCurrentSurface"] = report.currentSurface
            .map {
                bool(SuggestionTextBytes.equals(
                    report.displayPlan.expectedDraft,
                    $0.draft
                ))
            } ?? "nil"
        fields["expectedDraftExtendsCurrentSurfaceDraft"] = report.currentSurface
            .map {
                bool(SuggestionTextBytes.hasPrefix(
                    report.displayPlan.expectedDraft,
                    $0.draft
                ))
            } ?? "nil"
        fields["currentSurfaceDraftExtendsExpectedDraft"] = report.currentSurface
            .map {
                bool(SuggestionTextBytes.hasPrefix(
                    $0.draft,
                    report.displayPlan.expectedDraft
                ))
            } ?? "nil"
        return fields
    }

    private static func fields(for report: SlackPlacementExtractionReport) -> [String: String] {
        var fields = rectFields(report.composeFrame, prefix: "composeFrame")
        fields["selectedRange.location"] = String(report.selectedRange.location)
        fields["selectedRange.length"] = String(report.selectedRange.length)
        fields["outcome"] = report.outcome
        fields["source"] = report.source ?? "nil"
        fields["attemptCount"] = String(report.attempts.count)
        if let placement = report.placement {
            fields.merge(placementFields(placement, prefix: "placement")) { existing, _ in existing }
        }
        if let textStyle = report.textStyle {
            fields.merge(textStyleFields(textStyle, prefix: "textStyle")) { existing, _ in existing }
        }
        if let lineHeight = report.lineHeight {
            fields.merge(lineHeightFields(lineHeight, prefix: "lineHeight")) { existing, _ in existing }
        }
        for (index, attempt) in report.attempts.enumerated() {
            let prefix = "attempt\(index)"
            fields["\(prefix).source"] = attempt.source
            fields["\(prefix).inputRange.location"] = String(attempt.inputRange.location)
            fields["\(prefix).inputRange.length"] = String(attempt.inputRange.length)
            fields["\(prefix).rejectionReason"] = attempt.rejectionReason ?? "nil"
            if let rect = attempt.rect {
                fields.merge(rectFields(rect, prefix: "\(prefix).rect")) { existing, _ in existing }
            }
        }
        return fields
    }

    private static func surfaceFields(_ surface: SuggestionSurfaceState, prefix: String) -> [String: String] {
        var fields: [String: String] = [
            "\(prefix).surfaceID": surface.surfaceID,
            "\(prefix).revisionId": String(surface.revisionId),
            "\(prefix).draft": surface.draft,
            "\(prefix).draftLength": String(surface.draft.count),
            "\(prefix).canInject": bool(surface.canInject),
            "\(prefix).hasPlacement": bool(surface.placement != nil),
            "\(prefix).proofKind": surface.proofKind.rawValue,
        ]
        if let projectionBaseDraft = surface.projectionBaseDraft {
            fields["\(prefix).projectionBaseDraft"] = projectionBaseDraft
            fields["\(prefix).projectionBaseDraftLength"] = String(projectionBaseDraft.count)
        }
        if let placement = surface.placement {
            fields.merge(placementFields(placement, prefix: "\(prefix).placement")) { existing, _ in existing }
        }
        return fields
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

    private static func textStyleFields(_ report: SlackTextStyleResolutionReport, prefix: String) -> [String: String] {
        [
            "\(prefix).extractionSource": report.extractionSource,
            "\(prefix).rawFontName": report.rawFontName ?? "nil",
            "\(prefix).rawFontSize": report.rawFontSize.map(format) ?? "nil",
            "\(prefix).resolvedFontName": report.resolvedFontName ?? "nil",
            "\(prefix).resolvedFontSize": report.resolvedFontSize.map(format) ?? "nil",
            "\(prefix).fontNameSource": report.fontNameSource,
            "\(prefix).fontSizeSource": report.fontSizeSource,
        ]
    }

    private static func lineHeightFields(_ report: SlackLineHeightResolution, prefix: String) -> [String: String] {
        [
            "\(prefix).caretRectHeight": format(report.caretRectHeight),
            "\(prefix).fontSize": report.fontSize.map(format) ?? "nil",
            "\(prefix).resolvedLineHeight": report.resolvedLineHeight.map(format) ?? "nil",
            "\(prefix).source": report.source,
            "\(prefix).cap": report.cap.map(format) ?? "nil",
            "\(prefix).wasCapped": bool(report.wasCapped),
        ]
    }

    private static func rectFields(_ rect: CGRect, prefix: String) -> [String: String] {
        [
            "\(prefix).minX": format(rect.minX),
            "\(prefix).minY": format(rect.minY),
            "\(prefix).maxX": format(rect.maxX),
            "\(prefix).maxY": format(rect.maxY),
            "\(prefix).width": format(rect.width),
            "\(prefix).height": format(rect.height),
        ]
    }

    private static func pointFields(_ point: CGPoint, prefix: String) -> [String: String] {
        [
            "\(prefix).x": format(point.x),
            "\(prefix).y": format(point.y),
        ]
    }

    private static func sizeFields(_ size: CGSize, prefix: String) -> [String: String] {
        [
            "\(prefix).width": format(size.width),
            "\(prefix).height": format(size.height),
        ]
    }

    private static func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }

    private static func format(_ value: CGFloat) -> String {
        String(format: "%.3f", Double(value))
    }
}

@_spi(Validation) public enum SlackSurfaceDiagnosticsValidation {
    public static func renderRejectedFields(
        displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        currentSurface: SuggestionSurfaceState?,
        reason: String
    ) -> [String: String] {
        SlackSurfaceDiagnostics.renderRejectedFields(for: SlackRenderRejectedReport(
            displayPlan: displayPlan,
            surfaceProof: surfaceProof,
            currentSurface: currentSurface,
            reason: reason
        ))
    }
}
