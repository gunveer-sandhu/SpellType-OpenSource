import AppKit
import CoreGraphics
import Foundation
import SpellTypeDiagnostics
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

@_spi(Validation) public enum GoogleDocsSurfaceDiagnostics {
    static var isEnabled: Bool {
        #if DEBUG
        DevelopmentDiagnostics.shared.isRecordingEnabled()
        #else
        false
        #endif
    }

    static func recordPlacementFontSize(
        browserKind: GoogleDocsBrowserKind,
        surfaceID: String,
        revisionId: UInt64,
        placementSource: String,
        fontSizeSource: String,
        placement: SuggestionPlacement?,
        metricsProof: GoogleDocsPlacementMetricsProof? = nil,
        terminalParagraphEvidence:
            GoogleDocsTerminalParagraphPlacementEvidence? = nil,
        appBundleId: String? = nil
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        var fields = [
            "surfaceID": surfaceID,
            "revisionId": String(revisionId),
            "placementSource": placementSource,
            "placementFontSizeSource": fontSizeSource,
            "fontSizeSource": fontSizeSource,
            "fontName": placement?.fontName ?? "nil",
            "fontSize": placement?.fontSize.map { String(format: "%.1f", $0) } ?? "nil",
            "lineHeight": placement?.lineHeight.map { String(format: "%.1f", $0) } ?? "nil",
            "caretRect": placement.map(caretRectField) ?? "nil",
        ]
        if let metricsProof {
            fields["physicalProfile"] = metricsProof.physicalProfile
            fields["hiddenInlineWidth"] = String(
                format: "%.2f",
                metricsProof.hiddenInlineWidth
            )
            fields["expectedHiddenInlineWidth"] = String(
                format: "%.2f",
                metricsProof.expectedHiddenInlineWidth
            )
            fields["currentLineWidth"] = String(
                format: "%.2f",
                metricsProof.currentLineWidth
            )
            fields["inferredLineLeft"] = String(
                format: "%.2f",
                metricsProof.inferredLineLeft
            )
            fields["inferredLineRight"] = String(
                format: "%.2f",
                metricsProof.inferredLineRight
            )
            fields["standardLineLeft"] = String(
                format: "%.2f",
                metricsProof.standardLineLeft
            )
            fields["standardLineRight"] = String(
                format: "%.2f",
                metricsProof.standardLineRight
            )
            fields["lineLeftError"] = String(
                format: "%.2f",
                metricsProof.lineLeftError
            )
            fields["paragraphColumnWidth"] = String(
                format: "%.2f",
                metricsProof.paragraphColumnWidth
            )
            fields["paragraphCurrentLineObservedWidth"] = String(
                format: "%.2f",
                metricsProof.paragraphCurrentLineObservedWidth
            )
            fields["paragraphPriorLineRightEdgeError"] = String(
                format: "%.2f",
                metricsProof.paragraphPriorLineRightEdgeError
            )
            fields["paragraphUsedPriorLineRightEdge"] = bool(
                metricsProof.paragraphUsedPriorLineRightEdge
            )
            fields["pageFrame"] = rectField(metricsProof.pageFrame)
            fields["remainingInlineWidth"] = String(
                format: "%.2f",
                metricsProof.remainingInlineWidth
            )
        }
        if let terminalParagraphEvidence {
            fields["physicalProfile"] = "hostTerminalParagraphMetric"
            fields["terminalRendererFontName"] =
                terminalParagraphEvidence.rendererFontName
            fields["terminalRendererFontSize"] = String(
                format: "%.3f",
                terminalParagraphEvidence.rendererFontSize
            )
            fields["terminalRendererDefaultLineHeight"] = String(
                format: "%.3f",
                terminalParagraphEvidence.rendererDefaultLineHeight
            )
            fields["terminalRendererCaretLineHeightError"] = String(
                format: "%.3f",
                terminalParagraphEvidence.rendererCaretLineHeightError
            )
            fields["terminalHostAttributedFontSize"] = String(
                format: "%.3f",
                terminalParagraphEvidence.hostAttributedFontSize
            )
            fields["terminalHostAttributedFontSizeError"] = String(
                format: "%.3f",
                terminalParagraphEvidence.hostAttributedFontSizeError
            )
            fields["terminalCurrentHostWidth"] = String(
                format: "%.3f",
                terminalParagraphEvidence.currentHostWidth
            )
            fields["terminalCurrentRendererWidth"] = String(
                format: "%.3f",
                terminalParagraphEvidence.currentRendererWidth
            )
            fields["terminalCurrentWidthError"] = String(
                format: "%.3f",
                terminalParagraphEvidence.currentWidthError
            )
            fields["terminalCurrentHiddenOriginX"] = String(
                format: "%.3f",
                terminalParagraphEvidence.currentHiddenOriginX
            )
            fields["terminalHiddenToVisibleX"] = String(
                format: "%.3f",
                terminalParagraphEvidence.hiddenToVisibleX
            )
            fields["terminalPriorCandidateFragmentCount"] = String(
                terminalParagraphEvidence.priorCandidateFragmentCount
            )
            fields["terminalPriorValidatedFragmentCount"] = String(
                terminalParagraphEvidence.priorValidatedFragmentCount
            )
            fields["terminalExcludedPriorOriginMismatchCount"] = String(
                terminalParagraphEvidence.excludedPriorOriginMismatchCount
            )
            fields["terminalMaximumPriorOriginDelta"] = String(
                format: "%.3f",
                terminalParagraphEvidence.maximumPriorOriginDelta
            )
            fields["terminalMaximumPriorWidthError"] = String(
                format: "%.3f",
                terminalParagraphEvidence.maximumPriorWidthError
            )
            fields["terminalPriorRightEdgeSpread"] = String(
                format: "%.3f",
                terminalParagraphEvidence.priorRightEdgeSpread
            )
            fields["terminalInferredLineRight"] = String(
                format: "%.3f",
                terminalParagraphEvidence.inferredLineRight
            )
            fields["terminalMaximumFinalVisibleGeometryDelta"] = String(
                format: "%.3f",
                terminalParagraphEvidence.maximumFinalVisibleGeometryDelta
            )
            fields["remainingInlineWidth"] = String(
                format: "%.3f",
                terminalParagraphEvidence.remainingInlineWidth
            )
        }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.placementFontSize",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: appBundleId ?? defaultAppBundleId(for: browserKind),
            fields: fields
        ))
        #else
        _ = browserKind
        _ = surfaceID
        _ = revisionId
        _ = placementSource
        _ = fontSizeSource
        _ = placement
        _ = metricsProof
        _ = terminalParagraphEvidence
        _ = appBundleId
        #endif
    }

    static func recordPlacementMissing(
        browserKind: GoogleDocsBrowserKind,
        surfaceID: String,
        revisionId: UInt64,
        selectedRange: GoogleDocsTextRange,
        role: String,
        domIdentifier: String,
        description: String,
        composeFrame: CGRect,
        hasCaretElement: Bool,
        documentTextSource: GoogleDocsDocumentTextSource,
        documentTextAreaLength: Int,
        staticFragmentTextLength: Int,
        staticFragmentCount: Int,
        boundaryKind: GoogleDocsComposeBoundaryKind,
        appBundleId: String? = nil
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.placementMissing",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: appBundleId ?? defaultAppBundleId(for: browserKind),
            fields: [
                "surfaceID": surfaceID,
                "revisionId": String(revisionId),
                "selectedRangeLocation": String(selectedRange.location),
                "selectedRangeLength": String(selectedRange.length),
                "role": role,
                "domIdentifier": domIdentifier,
                "description": description,
                "composeFrame": rectField(composeFrame),
                "hasCaretElement": String(hasCaretElement),
                "documentTextSource": documentTextSource.rawValue,
                "documentTextAreaLength": String(documentTextAreaLength),
                "staticFragmentTextLength": String(staticFragmentTextLength),
                "staticFragmentCount": String(staticFragmentCount),
                "boundaryKind": boundaryKind.rawValue,
            ]
        ))
        #else
        _ = browserKind
        _ = surfaceID
        _ = revisionId
        _ = selectedRange
        _ = role
        _ = domIdentifier
        _ = description
        _ = composeFrame
        _ = hasCaretElement
        _ = documentTextSource
        _ = documentTextAreaLength
        _ = staticFragmentTextLength
        _ = staticFragmentCount
        _ = boundaryKind
        _ = appBundleId
        #endif
    }

    static func recordStructuralDiscovery(
        browserKind: GoogleDocsBrowserKind,
        stage: String,
        outcome: String,
        processIdentifier: pid_t?,
        durationMilliseconds: Double?,
        documentID: String? = nil,
        documentTabID: String? = nil,
        surfaceID: String? = nil,
        appBundleId: String? = nil
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind.rawValue).surface.structuralDiscovery.\(stage)",
            subsystem: "surface.googleDocs.\(browserKind.rawValue)",
            appBundleId: appBundleId ?? defaultAppBundleId(for: browserKind),
            fields: [
                "outcome": outcome,
                "processIdentifier": processIdentifier.map(String.init) ?? "nil",
                "durationMs": durationMilliseconds.map {
                    String(format: "%.2f", $0)
                } ?? "nil",
                "documentID": documentID ?? "nil",
                "documentTabID": documentTabID ?? "nil",
                "surfaceID": surfaceID ?? "nil",
            ]
        ))
        #else
        _ = browserKind
        _ = stage
        _ = outcome
        _ = processIdentifier
        _ = durationMilliseconds
        _ = documentID
        _ = documentTabID
        _ = surfaceID
        _ = appBundleId
        #endif
    }

    static func recordProjectedSurfaceRead(
        browserKind: GoogleDocsBrowserKind,
        surfaceID: String,
        revisionId: UInt64,
        baseDraftLength: Int,
        inputBufferLength: Int,
        projectedDraftLength: Int,
        selectedRange: GoogleDocsTextRange,
        expectedSemanticEndUTF16Location: Int?,
        expectedRawAXSemanticEndUTF16Location: Int?,
        expectedReportedSelectionUTF16Location: Int?,
        placementSource: String,
        placementFontSizeSource: String,
        appBundleId: String? = nil
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.projectedSurfaceRead",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: appBundleId ?? defaultAppBundleId(for: browserKind),
            fields: [
                "surfaceID": surfaceID,
                "revisionId": String(revisionId),
                "baseDraftLength": String(baseDraftLength),
                "inputBufferLength": String(inputBufferLength),
                "projectedDraftLength": String(projectedDraftLength),
                "selectedRangeLocation": String(selectedRange.location),
                "selectedRangeLength": String(selectedRange.length),
                "expectedSemanticEndUTF16Location": expectedSemanticEndUTF16Location.map(String.init) ?? "nil",
                "expectedRawAXSemanticEndUTF16Location": expectedRawAXSemanticEndUTF16Location.map(String.init) ?? "nil",
                "expectedReportedSelectionUTF16Location": expectedReportedSelectionUTF16Location.map(String.init) ?? "nil",
                "placementSource": placementSource,
                "placementFontSizeSource": placementFontSizeSource,
            ]
        ))
        #else
        _ = browserKind
        _ = surfaceID
        _ = revisionId
        _ = baseDraftLength
        _ = inputBufferLength
        _ = projectedDraftLength
        _ = selectedRange
        _ = expectedSemanticEndUTF16Location
        _ = expectedRawAXSemanticEndUTF16Location
        _ = expectedReportedSelectionUTF16Location
        _ = placementSource
        _ = placementFontSizeSource
        _ = appBundleId
        #endif
    }

    static func recordProjectedSurfaceReadRejected(
        browserKind: GoogleDocsBrowserKind,
        reason: String,
        scopedSurfaceID: String?,
        focusedSurfaceID: String?,
        revisionId: UInt64,
        baseDraftLength: Int?,
        inputBufferLength: Int,
        projectedDraftLength: Int?,
        selectedRange: GoogleDocsTextRange?,
        expectedSemanticEndUTF16Location: Int?,
        expectedRawAXSemanticEndUTF16Location: Int?,
        expectedReportedSelectionUTF16Location: Int?,
        appBundleId: String? = nil
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.projectedSurfaceRead.rejected",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: appBundleId ?? defaultAppBundleId(for: browserKind),
            fields: [
                "reason": reason,
                "scopedSurfaceID": scopedSurfaceID ?? "nil",
                "focusedSurfaceID": focusedSurfaceID ?? "nil",
                "revisionId": String(revisionId),
                "baseDraftLength": baseDraftLength.map(String.init) ?? "nil",
                "inputBufferLength": String(inputBufferLength),
                "projectedDraftLength": projectedDraftLength.map(String.init) ?? "nil",
                "selectedRangeLocation": selectedRange.map { String($0.location) } ?? "nil",
                "selectedRangeLength": selectedRange.map { String($0.length) } ?? "nil",
                "expectedSemanticEndUTF16Location": expectedSemanticEndUTF16Location.map(String.init) ?? "nil",
                "expectedRawAXSemanticEndUTF16Location": expectedRawAXSemanticEndUTF16Location.map(String.init) ?? "nil",
                "expectedReportedSelectionUTF16Location": expectedReportedSelectionUTF16Location.map(String.init) ?? "nil",
            ]
        ))
        #else
        _ = browserKind
        _ = reason
        _ = scopedSurfaceID
        _ = focusedSurfaceID
        _ = revisionId
        _ = baseDraftLength
        _ = inputBufferLength
        _ = projectedDraftLength
        _ = selectedRange
        _ = expectedSemanticEndUTF16Location
        _ = expectedRawAXSemanticEndUTF16Location
        _ = expectedReportedSelectionUTF16Location
        _ = appBundleId
        #endif
    }

    static func recordDraftTruthScopeRejected(
        browserKind: GoogleDocsBrowserKind,
        reason: String,
        revisionId: UInt64,
        hasExpectedDocumentID: Bool,
        candidateHasDocumentID: Bool
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.draftTruthScope.rejected",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: defaultAppBundleId(for: browserKind),
            fields: [
                "reason": reason,
                "revisionId": String(revisionId),
                "hasExpectedDocumentID": String(hasExpectedDocumentID),
                "candidateHasDocumentID": String(candidateHasDocumentID),
            ]
        ))
        #else
        _ = browserKind
        _ = reason
        _ = revisionId
        _ = hasExpectedDocumentID
        _ = candidateHasDocumentID
        #endif
    }

    static func recordDraftTruthReconciliation(
        browserKind: GoogleDocsBrowserKind,
        accepted: Bool,
        reason: String,
        revisionId: UInt64,
        snapshotFence: UInt64?,
        pendingMutationCount: Int,
        pendingInjectedTextCount: Int,
        hostConsumedInjectedTextCount: Int,
        hasNewerMutations: Bool,
        draftSource: GoogleDocsDraftSource,
        snapshotDraftLength: Int?,
        inputBufferLength: Int,
        observedDraftLength: Int,
        scopeMatches: Bool,
        hasExpectedDocumentID: Bool,
        rawGenerationAtReadStart: UInt64?,
        journaledRawGeneration: UInt64?,
        latestRawGeneration: UInt64?
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.draftTruth.reconciled",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: defaultAppBundleId(for: browserKind),
            fields: [
                "accepted": String(accepted),
                "reason": reason,
                "revisionId": String(revisionId),
                "snapshotFence": snapshotFence.map(String.init) ?? "nil",
                "pendingMutationCount": String(pendingMutationCount),
                "pendingInjectedTextCount": String(pendingInjectedTextCount),
                "hostConsumedInjectedTextCount": String(hostConsumedInjectedTextCount),
                "hasNewerMutations": String(hasNewerMutations),
                "draftSource": draftSource.rawValue,
                "snapshotDraftLength": snapshotDraftLength.map(String.init) ?? "nil",
                "inputBufferLength": String(inputBufferLength),
                "observedDraftLength": String(observedDraftLength),
                "scopeMatches": String(scopeMatches),
                "hasExpectedDocumentID": String(hasExpectedDocumentID),
                "rawGenerationAtReadStart": rawGenerationAtReadStart.map(String.init) ?? "nil",
                "journaledRawGeneration": journaledRawGeneration.map(String.init) ?? "nil",
                "latestRawGeneration": latestRawGeneration.map(String.init) ?? "nil",
            ]
        ))
        #else
        _ = browserKind
        _ = accepted
        _ = reason
        _ = revisionId
        _ = snapshotFence
        _ = pendingMutationCount
        _ = pendingInjectedTextCount
        _ = hostConsumedInjectedTextCount
        _ = hasNewerMutations
        _ = draftSource
        _ = snapshotDraftLength
        _ = inputBufferLength
        _ = observedDraftLength
        _ = scopeMatches
        _ = hasExpectedDocumentID
        _ = rawGenerationAtReadStart
        _ = journaledRawGeneration
        _ = latestRawGeneration
        #endif
    }

    static func recordInjectedTextTransaction(
        browserKind: GoogleDocsBrowserKind,
        transition: String,
        injectedTextID: UInt64,
        mutationFence: UInt64,
        pendingInjectedTextCount: Int,
        surfaceID: String
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.injectedTextTransaction",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: defaultAppBundleId(for: browserKind),
            fields: [
                "transition": transition,
                "injectedTextID": String(injectedTextID),
                "mutationFence": String(mutationFence),
                "pendingInjectedTextCount": String(
                    pendingInjectedTextCount
                ),
                "surfaceID": surfaceID,
            ]
        ))
        #else
        _ = browserKind
        _ = transition
        _ = injectedTextID
        _ = mutationFence
        _ = pendingInjectedTextCount
        _ = surfaceID
        #endif
    }

    static func recordInjectionRejected(
        reason: String,
        injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        appBundleId: String,
        browserKind: String
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let subsystem = "surface.googleDocs.\(browserKind)"
        var fields: [String: String] = [
            "reason": reason,
            "textLength": String(injection.textToInject.count),
            "injectionSurfaceID": injection.surfaceID,
            "surfaceID": surfaceProof.surfaceID,
            "renderedSurfaceID": renderedSurfaceProof.surfaceID,
            "surfaceRevisionId": String(surfaceProof.revisionId),
            "renderedRevisionId": String(renderedSurfaceProof.revisionId),
            "surfaceCanInject": String(surfaceProof.canInject),
            "renderedCanInject": String(renderedSurfaceProof.canInject),
            "surfaceHasPlacement": String(surfaceProof.placement != nil),
            "renderedHasPlacement": String(renderedSurfaceProof.placement != nil),
        ]
        appendInjectionProofCompatibilityFields(
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof,
            liveSurface: nil,
            to: &fields
        )
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind).surface.injection.rejected",
            subsystem: subsystem,
            appBundleId: appBundleId,
            fields: fields
        ))
        #else
        _ = reason
        _ = injection
        _ = surfaceProof
        _ = renderedSurfaceProof
        _ = appBundleId
        _ = browserKind
        #endif
    }

    static func recordInjectionProofResolution(
        source: String,
        result: String,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        liveSurface: SuggestionSurfaceState?,
        appBundleId: String,
        browserKind: String,
        additionalFields: [String: String] = [:]
    ) {
        #if DEBUG
        guard isEnabled else { return }
        var fields: [String: String] = [
            "source": source,
            "result": result,
            "surfaceID": currentProof.surfaceID,
            "currentRevisionId": String(currentProof.revisionId),
            "renderedRevisionId": String(renderedProof.revisionId),
            "currentDraftLength": String(currentProof.draft.count),
            "renderedDraftLength": String(renderedProof.draft.count),
            "currentProofKind": currentProof.proofKind.rawValue,
            "renderedProofKind": renderedProof.proofKind.rawValue,
            "currentHasPlacement": String(currentProof.placement != nil),
            "renderedHasPlacement": String(renderedProof.placement != nil),
            "hasLiveSurface": String(liveSurface != nil),
        ]
        if let liveSurface {
            fields["liveSurfaceID"] = liveSurface.surfaceID
            fields["liveRevisionId"] = String(liveSurface.revisionId)
            fields["liveDraftLength"] = String(liveSurface.draft.count)
            fields["liveProofKind"] = liveSurface.proofKind.rawValue
            fields["liveHasPlacement"] = String(liveSurface.placement != nil)
            fields["liveCanInject"] = String(liveSurface.canInject)
        }
        appendInjectionProofCompatibilityFields(
            currentProof: currentProof,
            renderedProof: renderedProof,
            liveSurface: liveSurface,
            to: &fields
        )
        fields.merge(additionalFields) { _, additional in additional }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind).surface.injection.proofResolution",
            subsystem: "surface.googleDocs.\(browserKind)",
            appBundleId: appBundleId,
            fields: fields
        ))
        #else
        _ = source
        _ = result
        _ = currentProof
        _ = renderedProof
        _ = liveSurface
        _ = appBundleId
        _ = browserKind
        _ = additionalFields
        #endif
    }

    static func recordProjectedProofRenewal(
        browserKind: GoogleDocsBrowserKind,
        surfaceID: String,
        revisionId: UInt64,
        evidence: GoogleDocsProjectedProofRenewalEvidence,
        reconcileOutcome: String,
        finalAuthorizationOutcome: String,
        elapsedNanoseconds: UInt64,
        renewedSurface: SuggestionSurfaceState?
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind.rawValue).surface.projectedProofRenewal",
            subsystem: "surface.googleDocs.\(browserKind.rawValue)",
            appBundleId: defaultAppBundleId(for: browserKind),
            fields: [
                "trigger": evidence.trigger,
                "authoritativeReadOutcome":
                    evidence.authoritativeReadOutcome,
                "exactDraftMatch": evidence.exactDraftMatch.map(String.init) ??
                    "nil",
                "reconcileOutcome": reconcileOutcome,
                "finalAuthorizationOutcome": finalAuthorizationOutcome,
                "elapsedMilliseconds": String(
                    format: "%.3f",
                    Double(elapsedNanoseconds) / 1_000_000
                ),
                "surfaceID": surfaceID,
                "revisionId": String(revisionId),
                "reportedSelectionUTF16Location": String(
                    evidence.reportedSelectedRange.location
                ),
                "reportedSelectionUTF16Length": String(
                    evidence.reportedSelectedRange.length
                ),
                "expectedReportedSelectionUTF16Location":
                    String(
                        evidence
                            .expectedReportedSelectionUTF16Location
                    ),
                "expectedSemanticEndUTF16Location":
                    String(evidence.expectedSemanticEndUTF16Location),
                "renewedSurfaceID": renewedSurface?.surfaceID ?? "nil",
                "renewedDraftUTF16Length": renewedSurface.map {
                    String($0.draft.utf16.count)
                } ?? "nil",
                "renewedProofKind": renewedSurface?.proofKind.rawValue ?? "nil",
                "renewedHasPlacement": renewedSurface.map {
                    String($0.placement != nil)
                } ?? "false",
                "renewedCanInject": renewedSurface.map {
                    String($0.canInject)
                } ?? "false",
            ]
        ))
        #else
        _ = browserKind
        _ = surfaceID
        _ = revisionId
        _ = evidence
        _ = reconcileOutcome
        _ = finalAuthorizationOutcome
        _ = elapsedNanoseconds
        _ = renewedSurface
        #endif
    }

    static func recordRenderProofFallback(
        browserKind: String,
        appBundleId: String,
        source: GoogleDocsRenderProofSource,
        displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        currentSurface: SuggestionSurfaceState?,
        livePlacementProof: GoogleDocsPlacementProof?,
        renderPlacement: SuggestionPlacement,
        renderPlacementSource: GoogleDocsRenderPlacementSource
    ) {
        #if DEBUG
        guard isEnabled else { return }
        var fields: [String: String] = [
            "source": source.rawValue,
            "displayID": String(displayPlan.displayID),
            "displayRevisionId": String(displayPlan.revisionId),
            "displaySuggestionLength": String(displayPlan.suggestionText.count),
            "surfaceID": surfaceProof.surfaceID,
            "surfaceRevisionId": String(surfaceProof.revisionId),
            "surfaceDraftLength": String(surfaceProof.draft.count),
            "surfaceProofKind": surfaceProof.proofKind.rawValue,
            "surfaceHasPlacement": String(surfaceProof.placement != nil),
            "surfaceCanInject": String(surfaceProof.canInject),
            "surfaceProjectionBaseDraftLength": surfaceProof.projectionBaseDraft.map {
                String($0.count)
            } ?? "nil",
            "currentSurfaceID": currentSurface?.surfaceID ?? "nil",
            "currentRevisionId": currentSurface.map { String($0.revisionId) } ?? "nil",
            "currentDraftLength": currentSurface.map { String($0.draft.count) } ?? "nil",
            "currentProofKind": currentSurface?.proofKind.rawValue ?? "nil",
            "currentHasPlacement": currentSurface.map { String($0.placement != nil) } ?? "nil",
            "currentCanInject": currentSurface.map { String($0.canInject) } ?? "nil",
            "livePlacementSurfaceID": livePlacementProof?.surfaceID ?? "nil",
            "renderPlacementSource": renderPlacementSource.rawValue,
            "renderPlacementCaretRect": caretRectField(renderPlacement),
            "renderPlacementRemainingInlineWidth": String(
                format: "%.1f",
                renderPlacement.remainingInlineWidth
            ),
        ]
        if let placement = surfaceProof.placement {
            fields["surfaceCaretRect"] = caretRectField(placement)
            fields["surfaceRemainingInlineWidth"] =
                String(format: "%.1f", placement.remainingInlineWidth)
        }
        if let placement = currentSurface?.placement {
            fields["currentCaretRect"] = caretRectField(placement)
            fields["currentRemainingInlineWidth"] =
                String(format: "%.1f", placement.remainingInlineWidth)
        }
        if let placement = livePlacementProof?.placement {
            fields["livePlacementCaretRect"] = caretRectField(placement)
            fields["livePlacementRemainingInlineWidth"] =
                String(format: "%.1f", placement.remainingInlineWidth)
        }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind).surface.renderProofFallback",
            subsystem: "surface.googleDocs.\(browserKind)",
            appBundleId: appBundleId,
            fields: fields
        ))
        #else
        _ = browserKind
        _ = appBundleId
        _ = source
        _ = displayPlan
        _ = surfaceProof
        _ = currentSurface
        _ = livePlacementProof
        _ = renderPlacement
        _ = renderPlacementSource
        #endif
    }

    #if DEBUG
    private static func contractFactsFields(
        _ facts: GoogleDocsComposeFacts
    ) -> [String: String] {
        var fields = [
            "surfaceID": facts.surfaceID,
            "revisionId": String(facts.revisionId),
            "boundaryKind": facts.boundaryKind.rawValue,
            "reportedSelectedRangeLocation": String(
                facts.reportedSelectedRange.location
            ),
            "reportedSelectedRangeLength": String(
                facts.reportedSelectedRange.length
            ),
            "selectedRangeLocation": String(facts.selectedRange.location),
            "selectedRangeLength": String(facts.selectedRange.length),
            "draftSource": facts.draftSource.rawValue,
            "userDraftLength": String(facts.userDraft.count),
            "userDraftUTF16Length": String(facts.userDraft.utf16.count),
            "isAuthoritativelyEmptyDocument": String(
                facts.isAuthoritativelyEmptyDocument
            ),
            "documentTextSource": facts.documentTextSource.rawValue,
            "documentTextAreaLength": String(facts.documentTextAreaLength),
            "staticFragmentTextLength": String(facts.staticFragmentTextLength),
            "staticFragmentCount": String(facts.staticFragmentCount),
            "inputBufferLength": String(facts.inputBuffer.count),
            "hasInputBufferBaseDraft": String(facts.inputBufferBaseDraft != nil),
            "hasPlacement": String(facts.placement != nil),
            "placementReadiness": facts.placementReadiness.diagnosticDescription,
            "placementSource": facts.placementSource,
            "placementFontSizeSource": facts.placementFontSizeSource,
            "focusedRole": facts.role,
            "focusedDescription": facts.description,
        ]
        if let proof = facts.visualBoundaryProof {
            appendVisualBoundaryProofFields(proof, to: &fields)
        }
        return fields
    }
    #endif

    static func recordContractsReadUnavailable(
        facts: GoogleDocsComposeFacts,
        disposition: String,
        reason: String
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKind = facts.browserKind.rawValue
        var fields = contractFactsFields(facts)
        fields["disposition"] = disposition
        fields["reason"] = reason
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind).surface.contractsRead.unavailable",
            subsystem: "surface.googleDocs.\(browserKind)",
            appBundleId: defaultAppBundleId(for: facts.browserKind),
            fields: fields
        ))
        #else
        _ = facts
        _ = disposition
        _ = reason
        #endif
    }

    static func recordContractsReadInvalidSelection(
        browserKind: GoogleDocsBrowserKind,
        revisionId: UInt64,
        selectedRange: GoogleDocsTextRange,
        role: String,
        description: String
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind.rawValue).surface.contractsRead.unavailable",
            subsystem: "surface.googleDocs.\(browserKind.rawValue)",
            appBundleId: defaultAppBundleId(for: browserKind),
            fields: [
                "revisionId": String(revisionId),
                "disposition": "definitive",
                "reason": "invalidSelection",
                "selectedRangeLocation": String(selectedRange.location),
                "selectedRangeLength": String(selectedRange.length),
                "focusedRole": role,
                "focusedDescription": description,
            ]
        ))
        #else
        _ = browserKind
        _ = revisionId
        _ = selectedRange
        _ = role
        _ = description
        #endif
    }

    static func recordContractBuildRejected(
        facts: GoogleDocsComposeFacts,
        productBuilt: Bool,
        suggestionSurfaceBuilt: Bool,
        isAtSupportedDocumentEnd: Bool,
        hasRequiredAccessibilitySupport: Bool
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKind = facts.browserKind.rawValue
        var fields = contractFactsFields(facts)
        fields.merge([
            "productBuilt": String(productBuilt),
            "suggestionSurfaceBuilt": String(suggestionSurfaceBuilt),
            "hasRequiredAccessibilitySupport": String(hasRequiredAccessibilitySupport),
            "isAtSupportedDocumentEnd": String(isAtSupportedDocumentEnd),
        ], uniquingKeysWith: { _, new in new })
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind).surface.contractBuild.rejected",
            subsystem: "surface.googleDocs.\(browserKind)",
            appBundleId: defaultAppBundleId(for: facts.browserKind),
            fields: fields
        ))
        #else
        _ = facts
        _ = productBuilt
        _ = suggestionSurfaceBuilt
        _ = isAtSupportedDocumentEnd
        _ = hasRequiredAccessibilitySupport
        #endif
    }

    static func recordContractBuildAccepted(facts: GoogleDocsComposeFacts) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKind = facts.browserKind.rawValue
        let fields = contractFactsFields(facts)
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind).surface.contractBuild.accepted",
            subsystem: "surface.googleDocs.\(browserKind)",
            appBundleId: defaultAppBundleId(for: facts.browserKind),
            fields: fields
        ))
        #else
        _ = facts
        #endif
    }

    static func recordSelectedRangeRepair(
        browserKind: GoogleDocsBrowserKind,
        surfaceID: String,
        revisionId: UInt64,
        reportedSelectedRange: GoogleDocsTextRange,
        correctedSelectedRange: GoogleDocsTextRange,
        rawAXDocumentTextLength: Int,
        placementSource: String,
        proof: GoogleDocsTerminalBoundaryProof
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        var fields = [
            "surfaceID": surfaceID,
            "revisionId": String(revisionId),
            "reportedSelectedRangeLocation": String(reportedSelectedRange.location),
            "reportedSelectedRangeLength": String(reportedSelectedRange.length),
            "correctedSelectedRangeLocation": String(correctedSelectedRange.location),
            "correctedSelectedRangeLength": String(correctedSelectedRange.length),
            "rawAXDocumentTextLength": String(rawAXDocumentTextLength),
            "placementSource": placementSource,
            "markerIdentifier": proof.markerIdentifier,
        ]
        fields.merge(proof.diagnosticFields) { _, hostValue in hostValue }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.selectedRange.repaired",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: defaultAppBundleId(for: browserKind),
            fields: fields
        ))
        #else
        _ = browserKind
        _ = surfaceID
        _ = revisionId
        _ = reportedSelectedRange
        _ = correctedSelectedRange
        _ = rawAXDocumentTextLength
        _ = placementSource
        _ = proof
        #endif
    }

    static func recordDraftExtractionRejected(
        browserKind: GoogleDocsBrowserKind,
        reason: String,
        selectedRange: GoogleDocsTextRange,
        documentTextSource: GoogleDocsDocumentTextSource,
        documentTextAreaLength: Int,
        staticFragmentTextLength: Int,
        staticFragmentCount: Int,
        inputBufferLength: Int,
        inputBufferBaseDraftLength: Int?,
        focusedRole: String,
        focusedDescription: String
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.draftExtraction.rejected",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: defaultAppBundleId(for: browserKind),
            fields: [
                "reason": reason,
                "selectedRangeLocation": String(selectedRange.location),
                "selectedRangeLength": String(selectedRange.length),
                "documentTextSource": documentTextSource.rawValue,
                "documentTextAreaLength": String(documentTextAreaLength),
                "staticFragmentTextLength": String(staticFragmentTextLength),
                "staticFragmentCount": String(staticFragmentCount),
                "inputBufferLength": String(inputBufferLength),
                "inputBufferBaseDraftLength": inputBufferBaseDraftLength.map(String.init) ?? "nil",
                "focusedRole": focusedRole,
                "focusedDescription": focusedDescription,
            ]
        ))
        #else
        _ = browserKind
        _ = reason
        _ = selectedRange
        _ = documentTextSource
        _ = documentTextAreaLength
        _ = staticFragmentTextLength
        _ = staticFragmentCount
        _ = inputBufferLength
        _ = inputBufferBaseDraftLength
        _ = focusedRole
        _ = focusedDescription
        #endif
    }

    static func recordDraftExtractionInputBufferSuperseded(
        browserKind: GoogleDocsBrowserKind,
        reason: String,
        selectedRange: GoogleDocsTextRange,
        documentTextSource: GoogleDocsDocumentTextSource,
        documentTextAreaLength: Int,
        staticFragmentTextLength: Int,
        staticFragmentCount: Int,
        inputBufferLength: Int,
        inputBufferBaseDraftLength: Int?,
        verifiedDraftLength: Int,
        focusedRole: String,
        focusedDescription: String
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let browserKindValue = browserKind.rawValue
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKindValue).surface.draftExtraction.inputBufferSuperseded",
            subsystem: "surface.googleDocs.\(browserKindValue)",
            appBundleId: defaultAppBundleId(for: browserKind),
            fields: [
                "reason": reason,
                "selectedRangeLocation": String(selectedRange.location),
                "selectedRangeLength": String(selectedRange.length),
                "documentTextSource": documentTextSource.rawValue,
                "documentTextAreaLength": String(documentTextAreaLength),
                "staticFragmentTextLength": String(staticFragmentTextLength),
                "staticFragmentCount": String(staticFragmentCount),
                "inputBufferLength": String(inputBufferLength),
                "inputBufferBaseDraftLength": inputBufferBaseDraftLength.map(String.init) ?? "nil",
                "verifiedDraftLength": String(verifiedDraftLength),
                "focusedRole": focusedRole,
                "focusedDescription": focusedDescription,
            ]
        ))
        #else
        _ = browserKind
        _ = reason
        _ = selectedRange
        _ = documentTextSource
        _ = documentTextAreaLength
        _ = staticFragmentTextLength
        _ = staticFragmentCount
        _ = inputBufferLength
        _ = inputBufferBaseDraftLength
        _ = verifiedDraftLength
        _ = focusedRole
        _ = focusedDescription
        #endif
    }

    static func recordGhostTextRender(
        browserKind: String,
        appBundleId: String,
        result: String,
        reason: String,
        text: String,
        placement: SuggestionPlacement,
        fontResolution: AppKitSuggestionFontResolution?,
        measuredWidth: CGFloat?,
        drawingMetrics: GoogleDocsGhostTextDrawingMetrics?,
        verticalPlacement: GoogleDocsGhostTextVerticalPlacement?
    ) {
        #if DEBUG
        guard isEnabled else { return }
        var fields: [String: String] = [
            "result": result,
            "reason": reason,
            "text": text,
            "textLength": String(text.count),
            "caretRect": caretRectField(placement),
            "remainingInlineWidth": String(format: "%.1f", placement.remainingInlineWidth),
            "placementFontName": placement.fontName ?? "nil",
            "placementFontSize": placement.fontSize.map { String(format: "%.1f", $0) } ?? "nil",
            "placementLineHeight": placement.lineHeight.map { String(format: "%.1f", $0) } ?? "nil",
            "measuredWidth": measuredWidth.map { String(format: "%.1f", $0) } ?? "nil",
        ]
        if let fontResolution {
            fields["baseFontSize"] = String(format: "%.1f", fontResolution.baseFont.pointSize)
            fields["renderedFontSize"] = String(format: "%.1f", fontResolution.renderedFont.pointSize)
            fields["baseDefaultLineHeight"] = String(format: "%.1f", fontResolution.baseDefaultLineHeight)
            fields["adjustmentRatio"] = String(format: "%.3f", fontResolution.adjustmentRatio)
            fields["usedLineHeightAdjustment"] = String(fontResolution.usedLineHeightAdjustment)
        }
        if let drawingMetrics {
            fields["drawRect"] = rectField(drawingMetrics.drawRect)
            fields["baselineOffsetFromTop"] = String(format: "%.1f", drawingMetrics.baselineOffsetFromTop)
            fields["measuredHeight"] = String(format: "%.1f", drawingMetrics.measuredSize.height)
        }
        if let verticalPlacement {
            fields["verticalOffset"] = String(format: "%.2f", verticalPlacement.verticalOffset)
            fields["overlayTopY"] = String(format: "%.2f", verticalPlacement.axTopLeftY)
            fields["verticalLineHeight"] = verticalPlacement.lineHeight.map { String(format: "%.1f", $0) } ?? "nil"
            fields["verticalDefaultLineHeight"] = verticalPlacement.defaultLineHeight.map { String(format: "%.1f", $0) } ?? "nil"
            fields["drawingBaselineOffsetFromTop"] =
                verticalPlacement.drawingBaselineOffsetFromTop.map { String(format: "%.1f", $0) } ?? "nil"
            fields["fontAscender"] = String(format: "%.1f", verticalPlacement.fontAscender)
            fields["fontDescender"] = String(format: "%.1f", verticalPlacement.fontDescender)
            fields["fontLeading"] = String(format: "%.1f", verticalPlacement.fontLeading)
        }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.\(browserKind).surface.ghostText.render",
            subsystem: "surface.googleDocs.\(browserKind)",
            appBundleId: appBundleId,
            fields: fields
        ))
        #else
        _ = browserKind
        _ = appBundleId
        _ = result
        _ = reason
        _ = text
        _ = placement
        _ = fontResolution
        _ = measuredWidth
        _ = drawingMetrics
        _ = verticalPlacement
        #endif
    }

    static func rectField(_ rect: CGRect) -> String {
        [
            rect.minX,
            rect.minY,
            rect.width,
            rect.height,
        ]
        .map { String(format: "%.1f", $0) }
        .joined(separator: ",")
    }

    private static func appendVisualBoundaryProofFields(
        _ proof: GoogleDocsVisualBoundaryProof,
        to fields: inout [String: String]
    ) {
        fields["visualBoundaryReason"] = proof.reason
        fields["visualBoundaryKind"] = proof.boundaryKind?.rawValue ?? "nil"
        fields["visualNextRangeLocation"] = proof.nextRange.map { String($0.location) } ?? "nil"
        fields["visualNextRangeLength"] = proof.nextRange.map { String($0.length) } ?? "nil"
        fields["visualNextTextRect"] = proof.nextTextRect.map(rectField) ?? "nil"
        fields["visualNextTextBoundsSource"] = proof.nextTextBoundsSource ?? "nil"
        fields["visualCaretRect"] = proof.caretRect.map(rectField) ?? "nil"
        fields["visualVerticalDelta"] = proof.verticalDelta.map { String(format: "%.1f", $0) } ?? "nil"
        fields["visualHorizontalDelta"] = proof.horizontalDelta.map { String(format: "%.1f", $0) } ?? "nil"
    }

    static func caretRectField(_ placement: SuggestionPlacement) -> String {
        let rect = placement.caretRect
        return [
            rect.minX,
            rect.minY,
            rect.width,
            rect.height,
        ]
        .map { String(format: "%.1f", $0) }
        .joined(separator: ",")
    }

    private static func appendInjectionProofCompatibilityFields(
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        liveSurface: SuggestionSurfaceState?,
        to fields: inout [String: String]
    ) {
        fields["currentRenderedDraftMatch"] =
            bool(SuggestionTextBytes.equals(
                currentProof.draft,
                renderedProof.draft
            ))
        fields["currentDraftHasRenderedPrefix"] =
            bool(SuggestionTextBytes.hasPrefix(
                currentProof.draft,
                renderedProof.draft
            ))
        fields["renderedDraftHasCurrentPrefix"] =
            bool(SuggestionTextBytes.hasPrefix(
                renderedProof.draft,
                currentProof.draft
            ))
        fields["currentProjectionBaseDraftLength"] =
            currentProof.projectionBaseDraft.map { String($0.count) } ?? "nil"
        fields["renderedProjectionBaseDraftLength"] =
            renderedProof.projectionBaseDraft.map { String($0.count) } ?? "nil"
        appendPlacementProofFields(
            prefix: "current",
            placement: currentProof.placement,
            to: &fields
        )
        appendPlacementProofFields(
            prefix: "rendered",
            placement: renderedProof.placement,
            to: &fields
        )
        if let currentPlacement = currentProof.placement,
           let renderedPlacement = renderedProof.placement {
            fields["currentRenderedPlacementCompatible"] = bool(
                GoogleDocsSuggestionPlacementCompatibility.isCompatible(
                    currentPlacement,
                    renderedPlacement
                )
            )
            fields["currentRenderedInjectionPlacementCompatible"] = bool(
                GoogleDocsSuggestionPlacementCompatibility.isInjectionCompatible(
                    currentPlacement,
                    renderedPlacement
                )
            )
        } else {
            fields["currentRenderedPlacementCompatible"] = "false"
            fields["currentRenderedInjectionPlacementCompatible"] = "false"
        }
        guard let liveSurface else {
            return
        }
        fields["liveCurrentDraftMatch"] = bool(
            SuggestionTextBytes.equals(
                liveSurface.draft,
                currentProof.draft
            )
        )
        fields["liveRenderedDraftMatch"] = bool(
            SuggestionTextBytes.equals(
                liveSurface.draft,
                renderedProof.draft
            )
        )
        fields["liveDraftHasCurrentPrefix"] =
            bool(SuggestionTextBytes.hasPrefix(
                liveSurface.draft,
                currentProof.draft
            ))
        fields["currentDraftHasLivePrefix"] =
            bool(SuggestionTextBytes.hasPrefix(
                currentProof.draft,
                liveSurface.draft
            ))
        fields["liveProjectionBaseDraftLength"] =
            liveSurface.projectionBaseDraft.map { String($0.count) } ?? "nil"
        appendPlacementProofFields(
            prefix: "live",
            placement: liveSurface.placement,
            to: &fields
        )
        if let livePlacement = liveSurface.placement,
           let renderedPlacement = renderedProof.placement {
            fields["liveRenderedPlacementCompatible"] = bool(
                GoogleDocsSuggestionPlacementCompatibility.isCompatible(
                    livePlacement,
                    renderedPlacement
                )
            )
            fields["liveRenderedInjectionPlacementCompatible"] = bool(
                GoogleDocsSuggestionPlacementCompatibility.isInjectionCompatible(
                    livePlacement,
                    renderedPlacement
                )
            )
        } else {
            fields["liveRenderedPlacementCompatible"] = "false"
            fields["liveRenderedInjectionPlacementCompatible"] = "false"
        }
        if let livePlacement = liveSurface.placement,
           let currentPlacement = currentProof.placement {
            fields["liveCurrentPlacementCompatible"] = bool(
                GoogleDocsSuggestionPlacementCompatibility.isCompatible(
                    livePlacement,
                    currentPlacement
                )
            )
            fields["liveCurrentInjectionPlacementCompatible"] = bool(
                GoogleDocsSuggestionPlacementCompatibility.isInjectionCompatible(
                    livePlacement,
                    currentPlacement
                )
            )
        } else {
            fields["liveCurrentPlacementCompatible"] = "false"
            fields["liveCurrentInjectionPlacementCompatible"] = "false"
        }
    }

    private static func appendPlacementProofFields(
        prefix: String,
        placement: SuggestionPlacement?,
        to fields: inout [String: String]
    ) {
        guard let placement else {
            fields["\(prefix)CaretRect"] = "nil"
            fields["\(prefix)RemainingInlineWidth"] = "nil"
            fields["\(prefix)FontName"] = "nil"
            fields["\(prefix)FontSize"] = "nil"
            fields["\(prefix)LineHeight"] = "nil"
            return
        }
        fields["\(prefix)CaretRect"] = caretRectField(placement)
        fields["\(prefix)RemainingInlineWidth"] =
            String(format: "%.1f", placement.remainingInlineWidth)
        fields["\(prefix)FontName"] = placement.fontName ?? "nil"
        fields["\(prefix)FontSize"] = placement.fontSize.map {
            String(format: "%.2f", $0)
        } ?? "nil"
        fields["\(prefix)LineHeight"] = placement.lineHeight.map {
            String(format: "%.2f", $0)
        } ?? "nil"
    }

    static func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }

    static func defaultAppBundleId(for browserKind: GoogleDocsBrowserKind) -> String {
        switch browserKind {
        case .chrome:
            return "com.google.Chrome"
        case .safari:
            return "com.apple.Safari"
        }
    }
}
