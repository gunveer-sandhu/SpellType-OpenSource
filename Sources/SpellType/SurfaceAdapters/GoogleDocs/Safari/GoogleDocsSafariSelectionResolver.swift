import SpellTypeAccessibility

struct GoogleDocsSafariSelectionResolver: GoogleDocsSelectionResolving {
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
                placementDocumentContext: .hostDefault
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
                placementDocumentContext: .hostDefault
            )
        }
        guard let markerCandidate = GoogleDocsTerminalMarkerParser.parse(
            rawDocumentText
        ) else {
            return GoogleDocsSelectionResolution(
                reportedSelectedRange: reportedSelectedRange,
                semanticSelectedRange: reportedSelectedRange,
                rawAXDocumentText: rawDocumentText,
                terminalBoundaryRead: .notPresent,
                placementDocumentContext: .hostDefault
            )
        }

        switch GoogleDocsSafariTerminalDocumentEndReader.read(
            from: candidate,
            rawAXDocumentText: rawDocumentText,
            markerCandidate: markerCandidate,
            reportedSelectedRange: reportedSelectedRange,
            reader: reader
        ) {
        case .proven(let proof):
            let boundaryProof = GoogleDocsTerminalBoundaryProof(
                markerIdentifier: proof.markerIdentifier,
                semanticSelectedRange: proof.semanticSelectedRange,
                rawDocumentUTF16Length: proof.rawDocumentUTF16Length,
                diagnosticFields: [
                    "officeEditingShape": "flatButton",
                    "markerIdentifier": proof.markerIdentifier,
                    "markerSeparatorUTF16Length": String(
                        proof.markerSeparatorUTF16Length
                    ),
                    "documentDirectChildCount": String(
                        proof.documentDirectChildCount
                    ),
                    "semanticFragmentCount": String(
                        proof.semanticFragmentCount
                    ),
                    "semanticGroupUTF16Length": String(
                        proof.semanticGroupUTF16Length
                    ),
                ]
            )
            return GoogleDocsSelectionResolution(
                reportedSelectedRange: reportedSelectedRange,
                semanticSelectedRange: proof.semanticSelectedRange,
                rawAXDocumentText: rawDocumentText,
                terminalBoundaryRead: .proven(boundaryProof),
                placementDocumentContext: .hostDefault
            )

        case .rejected(let rejection):
            let cacheRecovery: GoogleDocsTerminalBoundaryCacheRecovery =
                rejection.reason == .officeEditingControlUnavailable
                    ? .invalidateIncompleteOfficeDiscovery
                    : .none
            return GoogleDocsSelectionResolution(
                reportedSelectedRange: reportedSelectedRange,
                semanticSelectedRange: reportedSelectedRange,
                rawAXDocumentText: rawDocumentText,
                terminalBoundaryRead: .rejected(
                    GoogleDocsTerminalBoundaryRejection(
                        diagnosticReason: rejection.reason.rawValue,
                        isRetryable: rejection.reason.isRetryable,
                        cacheRecovery: cacheRecovery
                    )
                ),
                placementDocumentContext: .hostDefault
            )
        }
    }
}
