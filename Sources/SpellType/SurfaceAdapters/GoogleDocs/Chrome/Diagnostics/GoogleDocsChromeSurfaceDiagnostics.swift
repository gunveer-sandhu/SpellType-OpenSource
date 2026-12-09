import AppKit
import CoreGraphics
import Foundation
import SpellTypeDiagnostics
import SpellTypeSurfaceProductContracts
import SpellTypeSuggestionHandoff

extension GoogleDocsSurfaceDiagnostics {
    static func recordChromeTerminalDocumentEndProofRejected(
        _ rejection: GoogleDocsChromeTerminalDocumentEndRejection,
        appBundleId: String? = nil
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.chrome.surface.terminalDocumentEndProofRejectedAtReportedEnd",
            subsystem: "surface.googleDocs.chrome",
            appBundleId: appBundleId ?? defaultAppBundleId(for: .chrome),
            fields: [
                "reason": rejection.reason.rawValue,
                "isRetryable": bool(rejection.reason.isRetryable),
                "reportedSelectionMatchesRawSemanticEnd": bool(
                    rejection.rawSemanticEndUTF16Location ==
                        rejection.reportedSelectedRange.location
                ),
                "reportedSelectedRangeLocation": String(
                    rejection.reportedSelectedRange.location
                ),
                "reportedSelectedRangeLength": String(
                    rejection.reportedSelectedRange.length
                ),
                "rawDocumentUTF16Length": String(
                    rejection.rawDocumentUTF16Length
                ),
                "rawSemanticEndUTF16Location": rejection
                    .rawSemanticEndUTF16Location.map(String.init) ?? "nil",
                "observedParentSelectedRangeLocation": rejection
                    .observedParentSelectedRange.map {
                        String($0.location)
                    } ?? "nil",
                "observedParentSelectedRangeLength": rejection
                    .observedParentSelectedRange.map {
                        String($0.length)
                    } ?? "nil",
                "documentDirectChildCount": rejection
                    .documentDirectChildCount.map(String.init) ?? "nil",
                "markerChildCount": rejection
                    .markerChildCount.map(String.init) ?? "nil",
                "markerGroupSelectedRangeLocation": rejection
                    .markerGroupSelectedRange.map {
                        String($0.location)
                    } ?? "nil",
                "markerGroupSelectedRangeLength": rejection
                    .markerGroupSelectedRange.map {
                        String($0.length)
                    } ?? "nil",
                "markerLeafSelectedRangeLocation": rejection
                    .markerLeafSelectedRange.map {
                        String($0.location)
                    } ?? "nil",
                "markerLeafSelectedRangeLength": rejection
                    .markerLeafSelectedRange.map {
                        String($0.length)
                    } ?? "nil",
                "semanticFragmentCount": rejection
                    .semanticFragmentCount.map(String.init) ?? "nil",
                "semanticNonemptyFragmentCount": rejection
                    .semanticNonemptyFragmentCount.map(String.init) ?? "nil",
                "semanticGroupUTF16Length": rejection
                    .semanticGroupUTF16Length.map(String.init) ?? "nil",
                "semanticGroupSelectedRangeLocation": rejection
                    .semanticGroupSelectedRange.map {
                        String($0.location)
                    } ?? "nil",
                "semanticGroupSelectedRangeLength": rejection
                    .semanticGroupSelectedRange.map {
                        String($0.length)
                    } ?? "nil",
                "terminalFragmentUTF16Length": rejection
                    .terminalFragmentUTF16Length.map(String.init) ?? "nil",
                "terminalFragmentSelectedRangeLocation": rejection
                    .terminalFragmentSelectedRange.map {
                        String($0.location)
                    } ?? "nil",
                "terminalFragmentSelectedRangeLength": rejection
                    .terminalFragmentSelectedRange.map {
                        String($0.length)
                    } ?? "nil",
            ]
        ))
        #else
        _ = rejection
        _ = appBundleId
        #endif
    }

    static func recordChromePlacementResolutionRejected(
        browserKind: GoogleDocsBrowserKind,
        surfaceID: String,
        placementRejection: GoogleDocsChromePlacementRejection?,
        toolbarStyleRead: GoogleDocsChromeToolbarTextStyleRead?,
        appBundleId: String? = nil
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let style = toolbarStyleRead?.style
        let visualFontSize = style.map {
            $0.documentPointSize *
                GoogleDocsExtractionDefaults.cssPixelsPerPoint *
                $0.docsZoomScale
        }
        let appKitFont = style.flatMap {
            NSFont(name: $0.fontName, size: visualFontSize ?? 0)
        }
        let defaultLineHeight = appKitFont.map {
            NSLayoutManager().defaultLineHeight(for: $0)
        }
        var fields: [String: String] = [
            "surfaceID": surfaceID,
            "placementRejection": placementRejection?.reason.rawValue ?? "nil",
            "toolbarStyleRejection": toolbarStyleRead?.rejectionReason?.rawValue ?? "nil",
            "toolbarFontName": toolbarStyleRead?.fontName ?? "nil",
            "toolbarDocumentPointSize": toolbarStyleRead?.documentPointSize.map {
                String(format: "%.2f", $0)
            } ?? "nil",
            "toolbarDocsZoomPercent": toolbarStyleRead?.docsZoomPercent.map {
                String(format: "%.2f", $0)
            } ?? "nil",
            "visualFontSize": visualFontSize.map {
                String(format: "%.2f", $0)
            } ?? "nil",
            "appKitFontAvailable": bool(appKitFont != nil),
            "appKitDefaultLineHeight": defaultLineHeight.map {
                String(format: "%.2f", $0)
            } ?? "nil",
            "caretLineHeight": placementRejection?.caretLineHeight.map {
                String(format: "%.2f", $0)
            } ?? "nil",
            "hiddenInlineWidth": placementRejection?.hiddenInlineWidth.map {
                String(format: "%.2f", $0)
            } ?? "nil",
            "currentLineWidth": placementRejection?.currentLineWidth.map {
                String(format: "%.2f", $0)
            } ?? "nil",
            "caretRect": placementRejection?.caretRect.map(rectField) ?? "nil",
            "pageFrame": placementRejection?.pageFrame.map(rectField) ?? "nil",
            "inferredLineLeft": placementRejection?.inferredLineLeft.map {
                String(format: "%.3f", $0)
            } ?? "nil",
            "standardLineLeft": placementRejection?.standardLineLeft.map {
                String(format: "%.3f", $0)
            } ?? "nil",
            "lineLeftError": placementRejection?.lineLeftError.map {
                String(format: "%.3f", $0)
            } ?? "nil",
            "physicalProfile": placementRejection?.physicalProfile ?? "nil",
            "toolbarBold": style.map { bool($0.isBold) } ?? "nil",
            "toolbarItalic": style.map { bool($0.isItalic) } ?? "nil",
            "toolbarUnderlined": style.map { bool($0.isUnderlined) } ?? "nil",
        ]
        if let proof = placementRejection?.paragraphColumnProofRejection {
            fields["paragraphProofRejection"] = proof.reason.rawValue
            fields["paragraphChildCount"] = proof.paragraphChildCount
                .map(String.init) ?? "nil"
            fields["expectedParagraphSelectionLocation"] = String(
                proof.expectedParagraphSelectionLocation
            )
            fields["observedParagraphSelectionLocation"] = proof
                .observedParagraphSelectionLocation.map(String.init) ?? "nil"
            fields["observedParagraphColumnWidth"] = proof
                .observedParagraphColumnWidth.map {
                    String(format: "%.2f", $0)
                } ?? "nil"
            fields["lineFragmentCount"] = proof.lineFragmentCount
                .map(String.init) ?? "nil"
            fields["expectedCurrentLineSelectionLocation"] = String(
                proof.expectedCurrentLineSelectionLocation
            )
            fields["observedCurrentLineSelectionLocation"] = proof
                .observedCurrentLineSelectionLocation.map(String.init) ?? "nil"
            fields["expectedParagraphCurrentLineWidth"] = String(
                format: "%.2f",
                proof.expectedCurrentLineWidth
            )
            fields["observedParagraphCurrentLineWidth"] = proof
                .observedCurrentLineWidth.map {
                    String(format: "%.2f", $0)
                } ?? "nil"
            fields["paragraphPriorLineRightEdgeError"] = proof
                .priorLineRightEdgeError.map {
                    String(format: "%.2f", $0)
                } ?? "nil"
        }
        if let proof = placementRejection?.terminalParagraphProofRejection {
            fields["terminalParagraphProofRejection"] =
                proof.reason.rawValue
            fields["terminalRendererFontName"] =
                proof.resolvedRendererFontName ??
                proof.requestedRendererFontName
            fields["terminalRendererFontSize"] = String(
                format: "%.3f",
                proof.resolvedRendererFontSize ??
                    proof.requestedRendererFontSize
            )
            fields["terminalRendererDefaultLineHeight"] = proof
                .rendererDefaultLineHeight.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["terminalRendererCaretLineHeightError"] = proof
                .rendererCaretLineHeightError.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["terminalHostAttributedFontSize"] = proof
                .hostAttributedFontSize.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["terminalHostAttributedFontSizeError"] = proof
                .hostAttributedFontSizeError.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["terminalCurrentHostWidth"] = proof.currentHostWidth.map {
                String(format: "%.3f", $0)
            } ?? "nil"
            fields["terminalCurrentRendererWidth"] = proof
                .currentRendererWidth.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["terminalCurrentWidthError"] = proof.currentWidthError.map {
                String(format: "%.3f", $0)
            } ?? "nil"
            fields["terminalCurrentHiddenOriginX"] = proof
                .currentFragmentFrame.map {
                    String(format: "%.3f", $0.minX)
                } ?? "nil"
            fields["terminalHiddenToVisibleX"] = proof.hiddenToVisibleX.map {
                String(format: "%.3f", $0)
            } ?? "nil"
            fields["terminalPriorCandidateFragmentCount"] = proof
                .priorLongFragmentCount.map(String.init) ?? "nil"
            fields["terminalPriorValidatedFragmentCount"] = proof
                .priorValidatedFragmentCount.map(String.init) ?? "nil"
            fields["terminalExcludedPriorOriginMismatchCount"] = proof
                .excludedPriorOriginMismatchCount.map(String.init) ?? "nil"
            fields["terminalMaximumPriorOriginDelta"] = proof
                .maximumPriorOriginDelta.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["terminalMaximumPriorWidthError"] = proof
                .maximumPriorWidthError.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["terminalRemainingInlineWidth"] = proof
                .remainingInlineWidth.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["terminalMaximumFinalVisibleGeometryDelta"] = proof
                .maximumFinalVisibleGeometryDelta.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
        }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind.rawValue).surface.placementResolutionRejected",
            subsystem: "surface.googleDocs.\(browserKind.rawValue)",
            appBundleId: appBundleId ?? defaultAppBundleId(for: browserKind),
            fields: fields
        ))
        #else
        _ = browserKind
        _ = surfaceID
        _ = placementRejection
        _ = toolbarStyleRead
        _ = appBundleId
        #endif
    }


    static func recordChromeRenderHostSettlement(
        browserKind: String,
        appBundleId: String,
        outcome: String,
        displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        deferral: GoogleDocsChromeHostSettlementRenderDeferral
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind).surface.renderHostSettlement",
            subsystem: "surface.googleDocs.\(browserKind)",
            appBundleId: appBundleId,
            fields: [
                "outcome": outcome,
                "displayID": String(displayPlan.displayID),
                "displayRevisionId": String(displayPlan.revisionId),
                "surfaceID": surfaceProof.surfaceID,
                "surfaceRevisionId": String(surfaceProof.revisionId),
                "processIdentifier": String(deferral.processIdentifier),
                "mutationFence": String(deferral.mutationFence),
                "hostSettledMutationFence": deferral
                    .hostSettledMutationFence.map(String.init) ?? "nil",
                "capturedGeneration": deferral.capturedGeneration
                    .map(String.init) ?? "nil",
                "hostDeliveryGeneration": deferral.hostDeliveryGeneration
                    .map(String.init) ?? "nil",
                "runtimeResolutionGeneration": deferral
                    .runtimeResolutionGeneration.map(String.init) ?? "nil",
            ]
        ))
        #else
        _ = browserKind
        _ = appBundleId
        _ = outcome
        _ = displayPlan
        _ = surfaceProof
        _ = deferral
        #endif
    }

}
