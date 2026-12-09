import AppKit
import ApplicationServices
import CoreText
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum GoogleDocsChromePlacementRejectionReason: String, Equatable {
    case invalidSelection
    case missingCaretGeometry
    case caretOutsideComposeFrame
    case toolbarStyleUnavailable
    case toolbarStyleDoesNotMatchCaretMetrics
    case missingVisualFontSize
    case terminalParagraphMetricAliasUnauthorized
    case unsupportedChromePlacementProfile
    case unsupportedChromeInlineStyle
    case missingPageContentFrame
    case missingHiddenDocumentFrame
    case invalidHiddenDocumentInlineWidth
    case unprovenChromePhysicalScale
    case unsupportedChromePageGeometry
    case missingNormalizedDocumentPrefix
    case currentLineReflowFailed
    case paragraphColumnProofRejected
    case terminalParagraphPlacementProofRejected
    case insufficientLineWidthForColumnProof
    case lineStartDoesNotMatchPhysicalProfile
    case textColumnOutsidePage
    case currentLineExceedsInlineWidth
    case caretOutsideVisibleCanvas
}

struct GoogleDocsChromePlacementRejection {
    let reason: GoogleDocsChromePlacementRejectionReason
    let caretLineHeight: CGFloat?
    let hiddenInlineWidth: CGFloat?
    let currentLineWidth: CGFloat?
    let caretRect: CGRect?
    let pageFrame: CGRect?
    let inferredLineLeft: CGFloat?
    let standardLineLeft: CGFloat?
    let lineLeftError: CGFloat?
    let physicalProfile: String?
    let paragraphColumnProofRejection:
        GoogleDocsChromeParagraphColumnProofRejection?
    let terminalParagraphProofRejection:
        GoogleDocsChromeTerminalParagraphPlacementRejection?

    init(
        reason: GoogleDocsChromePlacementRejectionReason,
        caretLineHeight: CGFloat?,
        hiddenInlineWidth: CGFloat?,
        currentLineWidth: CGFloat?,
        caretRect: CGRect?,
        pageFrame: CGRect?,
        inferredLineLeft: CGFloat?,
        standardLineLeft: CGFloat?,
        lineLeftError: CGFloat?,
        physicalProfile: String?,
        paragraphColumnProofRejection:
            GoogleDocsChromeParagraphColumnProofRejection? = nil,
        terminalParagraphProofRejection:
            GoogleDocsChromeTerminalParagraphPlacementRejection? = nil
    ) {
        self.reason = reason
        self.caretLineHeight = caretLineHeight
        self.hiddenInlineWidth = hiddenInlineWidth
        self.currentLineWidth = currentLineWidth
        self.caretRect = caretRect
        self.pageFrame = pageFrame
        self.inferredLineLeft = inferredLineLeft
        self.standardLineLeft = standardLineLeft
        self.lineLeftError = lineLeftError
        self.physicalProfile = physicalProfile
        self.paragraphColumnProofRejection =
            paragraphColumnProofRejection
        self.terminalParagraphProofRejection =
            terminalParagraphProofRejection
    }
}

private struct GoogleDocsCurrentVisualLineMetrics {
    let width: CGFloat
    let utf16Length: Int
    let paragraphPrefixUTF16Length: Int
}

/// Produces Chrome's placement contract from its proven AX geometry.
enum GoogleDocsChromePlacementExtractor {
    private struct PhysicalPlacementProfile {
        let diagnosticName: String
        let pageWidth: CGFloat
        let textColumnInset: CGFloat
        let minimumLineWidthForColumnProof: CGFloat
    }

    // A live full-page capture proves the native 816 pt Docs page, 625 pt
    // hidden text area, and a 96 pt physical left margin. Chrome exposes the
    // caret and line fragments on whole/part-point AX boundaries while
    // CoreText reflows at fractional widths. Live captures therefore produce
    // up to 1.25 pt of line-start rounding. This is not the only column gate:
    // the focused paragraph proof below independently verifies its 625 pt
    // width, unindented origin, current fragment, and prior right edge.
    private static let fullPageProfile = PhysicalPlacementProfile(
        diagnosticName: "fullPage816",
        pageWidth: 816,
        textColumnInset: 96,
        minimumLineWidthForColumnProof: 0
    )
    // Older encyclopedia captures expose the same page clipped to 801 pt and
    // independently prove a 99.19/99.23 pt inset for long regular lines. Keep
    // that evidence isolated instead of applying either inset to every window.
    private static let clippedPageProfile = PhysicalPlacementProfile(
        diagnosticName: "clippedPage801",
        pageWidth: 801,
        textColumnInset: 99.2109375,
        minimumLineWidthForColumnProof: 250
    )
    private static let provenDocsZoomScale: CGFloat = 1
    private static let provenHiddenInlineWidth: CGFloat = 625
    private static let provenFontName = "Arial"
    private static let provenDocumentPointSize: CGFloat = 10
    private static let terminalMetricAliasHostFontName = "Calibri"
    private static let terminalMetricAliasDocumentPointSize: CGFloat = 11
    private static let terminalMetricAliasRendererFontName = "Arial"
    private static let docsZoomTolerance: CGFloat = 0.001
    private static let fontSizeTolerance: CGFloat = 0.001
    private static let hiddenInlineWidthTolerance: CGFloat = 0.25
    private static let pageWidthTolerance: CGFloat = 0.25
    private static let lineStartTolerance: CGFloat = 1.25
    private static let pageContainmentTolerance: CGFloat = 0.25
    private static let conservativeRightEdgeInset: CGFloat = 0.5

    static func extract<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        documentText: String? = nil,
        documentSelectedRange: GoogleDocsTextRange? = nil,
        toolbarTextStyle: GoogleDocsChromeToolbarTextStyle?,
        authorizedTerminalMarkerIdentifier: String?,
        rejection: inout GoogleDocsChromePlacementRejection?,
        reader: Reader
    ) -> GoogleDocsPlacementExtraction? {
        guard selectedRange.length == 0,
              selectedRange.location >= 0 else {
            rejection = GoogleDocsChromePlacementRejection(
                reason: .invalidSelection,
                caretLineHeight: nil,
                hiddenInlineWidth: nil,
                currentLineWidth: nil,
                caretRect: nil,
                pageFrame: nil,
                inferredLineLeft: nil,
                standardLineLeft: nil,
                lineLeftError: nil,
                physicalProfile: nil
            )
            return nil
        }

        if let caretElement = candidate.caretElement,
           let caretFrame = reader.frame(
                of: caretElement,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
           ),
           let caretRect = acceptedCaretRect(caretFrame, composeFrame: candidate.composeFrame) {
            return buildExtraction(
                caretRect: caretRect,
                candidate: candidate,
                selectedRange: documentSelectedRange ?? selectedRange,
                documentText: documentText,
                toolbarTextStyle: toolbarTextStyle,
                authorizedTerminalMarkerIdentifier:
                    authorizedTerminalMarkerIdentifier,
                rejection: &rejection,
                reader: reader,
                rereadCaretRect: {
                    guard let finalFrame = reader.frame(
                        of: caretElement,
                        timeout: GoogleDocsExtractionDefaults
                            .axGeometryTimeout
                    ) else {
                        return nil
                    }
                    return acceptedCaretRect(
                        finalFrame,
                        composeFrame: candidate.composeFrame
                    )
                },
                source: "kixCurrentUserCursorCaret"
            )
        }

        if let markerRect = reader.selectedTextMarkerRangeBounds(
            from: candidate.element,
            timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
        ),
           let caretRect = acceptedCaretRect(markerRect, composeFrame: candidate.composeFrame) {
            return buildExtraction(
                caretRect: caretRect,
                candidate: candidate,
                selectedRange: documentSelectedRange ?? selectedRange,
                documentText: documentText,
                toolbarTextStyle: toolbarTextStyle,
                authorizedTerminalMarkerIdentifier:
                    authorizedTerminalMarkerIdentifier,
                rejection: &rejection,
                reader: reader,
                rereadCaretRect: {
                    guard let finalMarkerRect = reader
                        .selectedTextMarkerRangeBounds(
                            from: candidate.element,
                            timeout: GoogleDocsExtractionDefaults
                                .axGeometryTimeout
                        ) else {
                        return nil
                    }
                    return acceptedCaretRect(
                        finalMarkerRect,
                        composeFrame: candidate.composeFrame
                    )
                },
                source: "selectedTextMarkerRange"
            )
        }

        rejection = GoogleDocsChromePlacementRejection(
            reason: .missingCaretGeometry,
            caretLineHeight: nil,
            hiddenInlineWidth: nil,
            currentLineWidth: nil,
            caretRect: nil,
            pageFrame: nil,
            inferredLineLeft: nil,
            standardLineLeft: nil,
            lineLeftError: nil,
            physicalProfile: nil
        )
        return nil
    }

    private static func buildExtraction<Reader: AXReading>(
        caretRect: CGRect,
        candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        documentText: String?,
        toolbarTextStyle: GoogleDocsChromeToolbarTextStyle?,
        authorizedTerminalMarkerIdentifier: String?,
        rejection: inout GoogleDocsChromePlacementRejection?,
        reader: Reader,
        rereadCaretRect: () -> CGRect?,
        source: String
    ) -> GoogleDocsPlacementExtraction? {
        func reject(
            _ reason: GoogleDocsChromePlacementRejectionReason,
            hiddenInlineWidth: CGFloat? = nil,
            currentLineWidth: CGFloat? = nil,
            pageFrame: CGRect? = nil,
            inferredLineLeft: CGFloat? = nil,
            standardLineLeft: CGFloat? = nil,
            lineLeftError: CGFloat? = nil,
            physicalProfile: String? = nil,
            paragraphColumnProofRejection:
                GoogleDocsChromeParagraphColumnProofRejection? = nil,
            terminalParagraphProofRejection:
                GoogleDocsChromeTerminalParagraphPlacementRejection? = nil
        ) {
            rejection = GoogleDocsChromePlacementRejection(
                reason: reason,
                caretLineHeight: caretRect.height,
                hiddenInlineWidth: hiddenInlineWidth,
                currentLineWidth: currentLineWidth,
                caretRect: caretRect,
                pageFrame: pageFrame,
                inferredLineLeft: inferredLineLeft,
                standardLineLeft: standardLineLeft,
                lineLeftError: lineLeftError,
                physicalProfile: physicalProfile,
                paragraphColumnProofRejection:
                    paragraphColumnProofRejection,
                terminalParagraphProofRejection:
                    terminalParagraphProofRejection
            )
        }

        guard candidate.composeFrame.maxX > caretRect.maxX else {
            reject(.caretOutsideComposeFrame)
            return nil
        }

        let pageFrame = pageContentFrame(candidate: candidate, reader: reader)
        let lineHeight = caretRect.height
        let fontName: String
        let fontSize: CGFloat?
        let fontSizeSource: GoogleDocsPlacementFontSizeSource
        var resolvedSource = source
        var terminalParagraphProof:
            GoogleDocsChromeTerminalParagraphPlacementProof? = nil
        guard let toolbarTextStyle else {
            reject(.toolbarStyleUnavailable)
            return nil
        }
        let matchesTerminalMetricAlias =
            toolbarTextStyle.fontName.caseInsensitiveCompare(
                terminalMetricAliasHostFontName
            ) == .orderedSame &&
            abs(
                toolbarTextStyle.documentPointSize -
                    terminalMetricAliasDocumentPointSize
            ) <= fontSizeTolerance &&
            abs(
                toolbarTextStyle.docsZoomScale - provenDocsZoomScale
            ) <= docsZoomTolerance &&
            toolbarTextStyle.isPlainInlineStyle
        if matchesTerminalMetricAlias {
            guard let authorizedTerminalMarkerIdentifier else {
                reject(.terminalParagraphMetricAliasUnauthorized)
                return nil
            }
            guard let pageFrame,
                  let nominalVisualFontSize =
                    toolbarTextStyle.nominalVisualFontSize else {
                reject(.missingPageContentFrame)
                return nil
            }
            switch GoogleDocsChromeTerminalParagraphPlacementReader.read(
                from: candidate.element,
                caretRect: caretRect,
                pageFrame: pageFrame,
                authorizedMarkerIdentifier:
                    authorizedTerminalMarkerIdentifier,
                rendererFontName:
                    terminalMetricAliasRendererFontName,
                rendererFontSize: nominalVisualFontSize,
                rereadCaretRect: rereadCaretRect,
                rereadPageFrame: {
                    pageContentFrame(
                        candidate: candidate,
                        reader: reader
                    )
                },
                reader: reader
            ) {
            case .proven(let proof):
                terminalParagraphProof = proof
                fontName = proof.rendererFontName
                fontSize = proof.rendererFontSize
                fontSizeSource = .hostTerminalParagraphMetric
                resolvedSource += "+terminalParagraphMetricAlias"
            case .rejected(let proofRejection):
                reject(
                    .terminalParagraphPlacementProofRejected,
                    pageFrame: pageFrame,
                    physicalProfile: "terminalParagraphMetricAlias",
                    terminalParagraphProofRejection: proofRejection
                )
                return nil
            }
        } else if let visualFontSize = toolbarTextStyle.visualFontSize(
            matchingCaretLineHeight: lineHeight
        ) {
            fontName = toolbarTextStyle.fontName
            fontSize = visualFontSize
            fontSizeSource = .toolbarStyle
        } else {
            reject(.toolbarStyleDoesNotMatchCaretMetrics)
            return nil
        }

        let remainingInlineWidth: CGFloat
        #if DEBUG
        var metricsProof: GoogleDocsPlacementMetricsProof? = nil
        #endif
        guard let fontSize else {
            reject(.missingVisualFontSize)
            return nil
        }
        if let terminalParagraphProof {
            remainingInlineWidth =
                terminalParagraphProof.remainingInlineWidth
            #if DEBUG
            metricsProof = nil
            #endif
        } else {
            guard toolbarTextStyle.fontName == provenFontName,
                  abs(
                    toolbarTextStyle.documentPointSize -
                        provenDocumentPointSize
                  ) <= fontSizeTolerance,
                  abs(
                    toolbarTextStyle.docsZoomScale - provenDocsZoomScale
                  ) <= docsZoomTolerance else {
                reject(.unsupportedChromePlacementProfile)
                return nil
            }
            guard toolbarTextStyle.isPlainInlineStyle else {
                reject(.unsupportedChromeInlineStyle)
                return nil
            }
            guard let pageFrame else {
                reject(.missingPageContentFrame)
                return nil
            }
            guard let hiddenDocumentFrame = reader.frame(
                    of: candidate.element,
                    timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
                  ) else {
                reject(.missingHiddenDocumentFrame)
                return nil
            }
            guard hiddenDocumentFrame.width.isFinite,
                  hiddenDocumentFrame.width > caretRect.width,
                  hiddenDocumentFrame.width < pageFrame.width else {
                reject(
                    .invalidHiddenDocumentInlineWidth,
                    hiddenInlineWidth: hiddenDocumentFrame.width
                )
                return nil
            }
            let expectedHiddenInlineWidth = provenHiddenInlineWidth
            guard abs(
                hiddenDocumentFrame.width - expectedHiddenInlineWidth
            ) <= hiddenInlineWidthTolerance else {
                reject(
                    .unprovenChromePhysicalScale,
                    hiddenInlineWidth: hiddenDocumentFrame.width
                )
                return nil
            }
            guard let physicalProfile = physicalPlacementProfile(
                matchingPageWidth: pageFrame.width
            ) else {
                reject(
                    .unsupportedChromePageGeometry,
                    hiddenInlineWidth: hiddenDocumentFrame.width,
                    pageFrame: pageFrame
                )
                return nil
            }
            guard let documentText else {
                reject(
                    .missingNormalizedDocumentPrefix,
                    hiddenInlineWidth: hiddenDocumentFrame.width,
                    pageFrame: pageFrame,
                    physicalProfile: physicalProfile.diagnosticName
                )
                return nil
            }
            guard let currentLineMetrics = currentVisualLineMetrics(
                    documentText: documentText,
                    selectedRange: selectedRange,
                    inlineWidth: hiddenDocumentFrame.width,
                    fontName: fontName,
                    fontSize: fontSize
                  ) else {
                reject(
                    .currentLineReflowFailed,
                    hiddenInlineWidth: hiddenDocumentFrame.width,
                    pageFrame: pageFrame,
                    physicalProfile: physicalProfile.diagnosticName
                )
                return nil
            }
            let currentLineWidth = currentLineMetrics.width
            let inferredLineLeft = caretRect.minX - currentLineWidth
            let standardLineLeft = pageFrame.minX + physicalProfile.textColumnInset
            let lineLeftError = abs(inferredLineLeft - standardLineLeft)
            guard currentLineWidth >= physicalProfile.minimumLineWidthForColumnProof else {
                reject(
                    .insufficientLineWidthForColumnProof,
                    hiddenInlineWidth: hiddenDocumentFrame.width,
                    currentLineWidth: currentLineWidth,
                    pageFrame: pageFrame,
                    inferredLineLeft: inferredLineLeft,
                    standardLineLeft: standardLineLeft,
                    lineLeftError: lineLeftError,
                    physicalProfile: physicalProfile.diagnosticName
                )
                return nil
            }
            guard lineLeftError <= lineStartTolerance else {
                reject(
                    .lineStartDoesNotMatchPhysicalProfile,
                    hiddenInlineWidth: hiddenDocumentFrame.width,
                    currentLineWidth: currentLineWidth,
                    pageFrame: pageFrame,
                    inferredLineLeft: inferredLineLeft,
                    standardLineLeft: standardLineLeft,
                    lineLeftError: lineLeftError,
                    physicalProfile: physicalProfile.diagnosticName
                )
                return nil
            }
            let paragraphColumnProof: GoogleDocsChromeParagraphColumnProof
            switch GoogleDocsChromeParagraphColumnProofReader.read(
                from: candidate.element,
                expectedInlineWidth: hiddenDocumentFrame.width,
                expectedParagraphCaretUTF16Location:
                    currentLineMetrics.paragraphPrefixUTF16Length,
                expectedCurrentLineUTF16Length: currentLineMetrics.utf16Length,
                expectedCurrentLineWidth: currentLineWidth,
                reader: reader
            ) {
            case .proven(let proof):
                paragraphColumnProof = proof
            case .rejected(let proofRejection):
                reject(
                    .paragraphColumnProofRejected,
                    hiddenInlineWidth: hiddenDocumentFrame.width,
                    currentLineWidth: currentLineWidth,
                    pageFrame: pageFrame,
                    inferredLineLeft: inferredLineLeft,
                    standardLineLeft: standardLineLeft,
                    lineLeftError: lineLeftError,
                    physicalProfile: physicalProfile.diagnosticName,
                    paragraphColumnProofRejection: proofRejection
                )
                return nil
            }
            let inferredLineRight = inferredLineLeft +
                paragraphColumnProof.inlineWidth
            let standardLineRight = standardLineLeft +
                paragraphColumnProof.inlineWidth - conservativeRightEdgeInset
            guard standardLineLeft >= pageFrame.minX - pageContainmentTolerance,
                  standardLineRight <= pageFrame.maxX + pageContainmentTolerance else {
                reject(
                    .textColumnOutsidePage,
                    hiddenInlineWidth: hiddenDocumentFrame.width,
                    currentLineWidth: currentLineWidth,
                    pageFrame: pageFrame,
                    inferredLineLeft: inferredLineLeft,
                    standardLineLeft: standardLineLeft,
                    lineLeftError: lineLeftError,
                    physicalProfile: physicalProfile.diagnosticName
                )
                return nil
            }
            guard currentLineWidth <= hiddenDocumentFrame.width +
                    pageContainmentTolerance else {
                reject(
                    .currentLineExceedsInlineWidth,
                    hiddenInlineWidth: hiddenDocumentFrame.width,
                    currentLineWidth: currentLineWidth,
                    pageFrame: pageFrame,
                    inferredLineLeft: inferredLineLeft,
                    standardLineLeft: standardLineLeft,
                    lineLeftError: lineLeftError,
                    physicalProfile: physicalProfile.diagnosticName
                )
                return nil
            }
            remainingInlineWidth = max(
                0,
                standardLineRight - caretRect.maxX
            )
            #if DEBUG
            metricsProof = GoogleDocsPlacementMetricsProof(
                physicalProfile: physicalProfile.diagnosticName,
                hiddenInlineWidth: hiddenDocumentFrame.width,
                expectedHiddenInlineWidth: expectedHiddenInlineWidth,
                currentLineWidth: currentLineWidth,
                inferredLineLeft: inferredLineLeft,
                inferredLineRight: inferredLineRight,
                standardLineLeft: standardLineLeft,
                standardLineRight: standardLineRight,
                lineLeftError: lineLeftError,
                paragraphColumnWidth: paragraphColumnProof.inlineWidth,
                paragraphCurrentLineObservedWidth:
                    paragraphColumnProof.currentLineObservedWidth,
                paragraphPriorLineRightEdgeError:
                    paragraphColumnProof.priorLineRightEdgeError,
                paragraphUsedPriorLineRightEdge:
                    paragraphColumnProof.usedPriorLineRightEdge,
                pageFrame: pageFrame,
                remainingInlineWidth: remainingInlineWidth
            )
            #endif
        }
        let placement = SuggestionPlacement(
            composeFrame: candidate.composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: remainingInlineWidth,
            lineHeight: lineHeight,
            fontName: fontName,
            fontSize: fontSize
        )
        #if DEBUG
        return GoogleDocsPlacementExtraction(
            placement: placement,
            source: resolvedSource,
            fontSizeSource: fontSizeSource,
            metricsProof: metricsProof,
            terminalParagraphEvidence: terminalParagraphProof.map {
                GoogleDocsTerminalParagraphPlacementEvidence(proof: $0)
            }
        )
        #else
        return GoogleDocsPlacementExtraction(
            placement: placement,
            source: resolvedSource,
            fontSizeSource: fontSizeSource
        )
        #endif
    }

    private static func physicalPlacementProfile(
        matchingPageWidth pageWidth: CGFloat
    ) -> PhysicalPlacementProfile? {
        [fullPageProfile, clippedPageProfile].first {
            abs(pageWidth - $0.pageWidth) <= pageWidthTolerance
        }
    }

    /// Chrome Docs exposes the hidden document text area at the exact visual
    /// inline width. Saved captures show a 625 px textarea, 623 px full line,
    /// and 2 px caret while the surrounding page canvas is 801 px. Reflow the
    /// normalized paragraph with the geometry-validated toolbar font to map
    /// that host width onto the live caret; no page-margin ratio is inferred.
    private static func currentVisualLineMetrics(
        documentText: String,
        selectedRange: GoogleDocsTextRange,
        inlineWidth: CGFloat,
        fontName: String,
        fontSize: CGFloat
    ) -> GoogleDocsCurrentVisualLineMetrics? {
        guard selectedRange.length == 0,
              selectedRange.location >= 0,
              selectedRange.location <= documentText.utf16.count,
              inlineWidth.isFinite,
              inlineWidth > 0,
              let font = NSFont(name: fontName, size: fontSize) else {
            return nil
        }
        let caretIndex = String.Index(
            utf16Offset: selectedRange.location,
            in: documentText
        )
        let prefix = documentText[..<caretIndex]
        let paragraphStart = prefix.lastIndex(where: { $0.isNewline }).map {
            prefix.index(after: $0)
        } ?? prefix.startIndex
        let paragraphPrefix = String(prefix[paragraphStart...])
        guard !paragraphPrefix.isEmpty else {
            return GoogleDocsCurrentVisualLineMetrics(
                width: 0,
                utf16Length: 0,
                paragraphPrefixUTF16Length: 0
            )
        }

        let attributed = NSAttributedString(
            string: paragraphPrefix,
            attributes: [.font: font]
        )
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let length = attributed.length
        var location = 0
        while location < length {
            let lineLength = CTTypesetterSuggestLineBreak(
                typesetter,
                location,
                Double(inlineWidth)
            )
            guard lineLength > 0 else { return nil }
            if location + lineLength >= length {
                let line = CTTypesetterCreateLine(
                    typesetter,
                    CFRange(location: location, length: length - location)
                )
                let width = CGFloat(
                    CTLineGetTypographicBounds(line, nil, nil, nil)
                )
                guard width.isFinite, width >= 0 else { return nil }
                return GoogleDocsCurrentVisualLineMetrics(
                    width: width,
                    utf16Length: length - location,
                    paragraphPrefixUTF16Length: length
                )
            }
            location += lineLength
        }
        return GoogleDocsCurrentVisualLineMetrics(
            width: 0,
            utf16Length: 0,
            paragraphPrefixUTF16Length: length
        )
    }

    private static func pageContentFrame<Reader: AXReading>(
        candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> CGRect? {
        guard let pageContentElement = candidate.pageContentElement,
              let pageFrame = reader.frame(
                of: pageContentElement,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
              ),
              pageFrame.isFiniteNonEmpty else {
            return nil
        }
        return pageFrame
    }

    private static func acceptedCaretRect(_ rect: CGRect, composeFrame: CGRect) -> CGRect? {
        guard caretRectRejectionReason(
            rect,
            composeFrame: composeFrame
        ) == nil else {
            return nil
        }
        return CGRect(
            x: rect.minX,
            y: rect.minY,
            width: 0,
            height: rect.height
        )
    }

    private static func caretRectRejectionReason(_ rect: CGRect, composeFrame: CGRect) -> String? {
        guard !rect.isNull,
              !rect.isInfinite,
              rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              rect.size.width.isFinite,
              rect.size.height.isFinite,
              rect.height > 0,
              rect.width >= 0 else {
            return "invalidRect"
        }
        guard rect.minY >= composeFrame.minY - rect.height,
              rect.maxY <= composeFrame.maxY + rect.height else {
            return "outsideVerticalBounds"
        }
        guard rect.minX >= composeFrame.minX - rect.height,
              rect.minX <= composeFrame.maxX + rect.height else {
            return "outsideHorizontalBounds"
        }
        // Saved Chrome Docs captures prove a 2 px kix caret. A collapsed text
        // marker may be zero-width; anything wider than the one-pixel capture
        // tolerance is a fragment/selection rectangle, not a caret.
        guard rect.width <= 3 else {
            return "notCollapsedCaret"
        }
        return nil
    }
}

private extension GoogleDocsTerminalParagraphPlacementEvidence {
    init(proof: GoogleDocsChromeTerminalParagraphPlacementProof) {
        self.init(
            rendererFontName: proof.rendererFontName,
            rendererFontSize: proof.rendererFontSize,
            rendererDefaultLineHeight: proof.rendererDefaultLineHeight,
            rendererCaretLineHeightError:
                proof.rendererCaretLineHeightError,
            hostAttributedFontSize: proof.hostAttributedFontSize,
            hostAttributedFontSizeError: proof.hostAttributedFontSizeError,
            currentHostWidth: proof.currentFragmentMetrics.hostFrame.width,
            currentRendererWidth: proof.currentFragmentMetrics.rendererWidth,
            currentWidthError: proof.currentFragmentMetrics.widthError,
            currentHiddenOriginX:
                proof.currentFragmentMetrics.hostFrame.minX,
            hiddenToVisibleX: proof.hiddenToVisibleX,
            priorCandidateFragmentCount:
                proof.priorCandidateFragmentCount,
            priorValidatedFragmentCount:
                proof.priorLongFragmentMetrics.count,
            excludedPriorOriginMismatchCount:
                proof.excludedPriorOriginMismatchCount,
            maximumPriorOriginDelta: proof.maximumPriorOriginDelta,
            maximumPriorWidthError: proof.maximumPriorWidthError,
            priorRightEdgeSpread: proof.priorRightEdgeSpread,
            inferredLineRight: proof.inferredLineRight,
            maximumFinalVisibleGeometryDelta:
                proof.maximumFinalVisibleGeometryDelta,
            remainingInlineWidth: proof.remainingInlineWidth
        )
    }
}

private extension CGRect {
    var isFiniteNonEmpty: Bool {
        !isNull &&
            !isInfinite &&
            origin.x.isFinite &&
            origin.y.isFinite &&
            size.width.isFinite &&
            size.height.isFinite &&
            width > 0 &&
            height > 0
    }
}
