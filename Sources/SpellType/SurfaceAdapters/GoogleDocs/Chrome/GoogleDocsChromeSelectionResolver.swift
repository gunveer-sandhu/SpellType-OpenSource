import SpellTypeAccessibility

struct GoogleDocsChromeSelectionResolver: GoogleDocsSelectionResolving {
    func resolve<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        reportedSelectedRange: GoogleDocsTextRange,
        reader: Reader
    ) -> GoogleDocsSelectionResolution {
        guard reportedSelectedRange.length == 0,
              reportedSelectedRange.location >= 0 else {
            return GoogleDocsSelectionResolution(
                reportedSelectedRange: reportedSelectedRange,
                semanticSelectedRange: reportedSelectedRange,
                rawAXDocumentText: nil,
                terminalBoundaryRead: .rejected(
                    GoogleDocsTerminalBoundaryRejection(
                        diagnosticReason: "invalidReportedSelection",
                        isRetryable: false,
                        cacheRecovery: .none
                    )
                ),
                placementDocumentContext: .unavailable
            )
        }
        guard let rawDocumentText = GoogleDocsDraftExtractor
            .directFocusedDocumentText(
                from: candidate,
                reader: reader
            ) else {
            return GoogleDocsSelectionResolution(
                reportedSelectedRange: reportedSelectedRange,
                semanticSelectedRange: reportedSelectedRange,
                rawAXDocumentText: nil,
                terminalBoundaryRead: .rejected(
                    GoogleDocsTerminalBoundaryRejection(
                        diagnosticReason: "rawDocumentTextUnavailable",
                        isRetryable: true,
                        cacheRecovery: .none
                    )
                ),
                placementDocumentContext: .unavailable
            )
        }

        switch GoogleDocsChromeTerminalDocumentEndReader.read(
            from: candidate.element,
            officeEditingFileExtensionElement:
                candidate.officeEditingFileExtensionElement,
            rawAXDocumentText: rawDocumentText,
            reportedSelectedRange: reportedSelectedRange,
            reader: reader
        ) {
        case .proven(let proof):
            let boundaryProof = GoogleDocsTerminalBoundaryProof(
                markerIdentifier: proof.markerIdentifier,
                semanticSelectedRange: proof.semanticSelectedRange,
                rawDocumentUTF16Length: proof.rawDocumentUTF16Length,
                diagnosticFields: [
                    "officeEditingFileExtension":
                        proof.officeEditingFileExtension,
                    "markerIdentifier": proof.markerIdentifier,
                    "markerLineBreakUTF16Length": String(
                        proof.markerLineBreakUTF16Length
                    ),
                    "semanticGroupUTF16Length": String(
                        proof.semanticGroupUTF16Length
                    ),
                    "semanticFragmentCount": String(
                        proof.semanticFragmentCount
                    ),
                    "semanticNonemptyFragmentCount": String(
                        proof.semanticNonemptyFragmentCount
                    ),
                    "terminalFragmentUTF16Length": String(
                        proof.terminalFragmentUTF16Length
                    ),
                ]
            )
            return resolution(
                reportedSelectedRange: reportedSelectedRange,
                semanticSelectedRange: proof.semanticSelectedRange,
                rawDocumentText: rawDocumentText,
                terminalBoundaryRead: .proven(boundaryProof)
            )

        case .rejected(let rejection):
            if rejection.reason == .trailingMarkerCandidateMissing {
                return resolution(
                    reportedSelectedRange: reportedSelectedRange,
                    semanticSelectedRange: reportedSelectedRange,
                    rawDocumentText: rawDocumentText,
                    terminalBoundaryRead: .notPresent
                )
            }
            if rejection.rawSemanticEndUTF16Location ==
                reportedSelectedRange.location {
                GoogleDocsSurfaceDiagnostics
                    .recordChromeTerminalDocumentEndProofRejected(rejection)
            }
            let reason = rejection.reason
            let cacheRecovery: GoogleDocsTerminalBoundaryCacheRecovery
            if reason == .officeEditingControlUnavailable {
                cacheRecovery = .invalidateIncompleteOfficeDiscovery
            } else if reason.invalidatesCachedOfficeEditingElement {
                cacheRecovery = .invalidateCachedOfficeEditingElement
            } else {
                cacheRecovery = .none
            }
            return resolution(
                reportedSelectedRange: reportedSelectedRange,
                semanticSelectedRange: reportedSelectedRange,
                rawDocumentText: rawDocumentText,
                terminalBoundaryRead: .rejected(
                    GoogleDocsTerminalBoundaryRejection(
                        diagnosticReason: reason.rawValue,
                        isRetryable: reason.isRetryable,
                        cacheRecovery: cacheRecovery
                    )
                )
            )
        }
    }

    private func resolution(
        reportedSelectedRange: GoogleDocsTextRange,
        semanticSelectedRange: GoogleDocsTextRange,
        rawDocumentText: String,
        terminalBoundaryRead: GoogleDocsTerminalBoundaryRead
    ) -> GoogleDocsSelectionResolution {
        GoogleDocsSelectionResolution(
            reportedSelectedRange: reportedSelectedRange,
            semanticSelectedRange: semanticSelectedRange,
            rawAXDocumentText: rawDocumentText,
            terminalBoundaryRead: terminalBoundaryRead,
            placementDocumentContext: placementDocumentContext(
                rawDocumentText: rawDocumentText,
                semanticSelectedRange: semanticSelectedRange,
                terminalBoundaryRead: terminalBoundaryRead
            )
        )
    }

    private func placementDocumentContext(
        rawDocumentText: String,
        semanticSelectedRange: GoogleDocsTextRange,
        terminalBoundaryRead: GoogleDocsTerminalBoundaryRead
    ) -> GoogleDocsPlacementDocumentContext {
        guard let rawPrefix = GoogleDocsAXTextAnchor.rawCaretPrefix(
            in: rawDocumentText,
            selectedRange: semanticSelectedRange
        ) else {
            return .unavailable
        }
        let normalizedPrefix = GoogleDocsDraftExtractor.normalizeAXDocumentText(
            rawPrefix
        )
        return .verifiedDocument(
            text: normalizedPrefix,
            selectedRange: GoogleDocsTextRange(
                location: normalizedPrefix.utf16.count,
                length: 0
            ),
            terminalMarkerIdentifier:
                terminalBoundaryRead.proof?.markerIdentifier
        )
    }
}
