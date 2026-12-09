import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct GoogleDocsSafariTerminalDocumentEndProof: Equatable {
    let markerIdentifier: String
    let reportedSelectedRange: GoogleDocsTextRange
    let semanticSelectedRange: GoogleDocsTextRange
    let rawDocumentUTF16Length: Int
    let markerSeparatorUTF16Length: Int
    let documentDirectChildCount: Int
    let semanticFragmentCount: Int
    let semanticGroupUTF16Length: Int
    let officeEditingControlIdentity: String?
    let markerGroupIdentity: String?
    let markerLeafIdentity: String?
}

enum GoogleDocsSafariTerminalDocumentEndRejectionReason:
    String, Equatable {
    case invalidReportedSelection
    case reportedSelectionNotAtSemanticEnd
    case focusedRoleUnavailable
    case unsupportedFocusedRole
    case focusedDescriptionUnavailable
    case unsupportedFocusedDescription
    case focusedDocumentTextChanged
    case parentSelectionUnavailable
    case parentSelectionChanged
    case officeEditingControlUnavailable
    case officeEditingControlRoleUnavailable
    case unsupportedOfficeEditingControlRole
    case officeEditingControlIdentifierUnavailable
    case officeEditingControlIdentifierMismatch
    case officeEditingControlTitleUnavailable
    case unsupportedOfficeEditingControlTitle
    case officeEditingControlDescriptionUnavailable
    case unsupportedOfficeEditingControlDescription
    case officeEditingControlClassesUnavailable
    case unsupportedOfficeEditingControlClasses
    case unsupportedOfficeEditingWindowTitle
    case officeEditingControlOutsideDocumentWebArea
    case documentChildrenReadFailed
    case documentChildrenUnavailable
    case terminalDirectChildrenUnavailable
    case semanticGroupRoleUnavailable
    case unsupportedSemanticGroupRole
    case semanticFragmentsReadFailed
    case semanticFragmentsUnavailable
    case semanticFragmentCountUnsupported
    case semanticFragmentRoleUnavailable
    case unsupportedSemanticFragmentRole
    case semanticFragmentValueUnavailable
    case semanticFragmentTextEmpty
    case semanticTextDoesNotMatchRawSuffix
    case markerGroupRoleUnavailable
    case unsupportedMarkerGroupRole
    case markerChildrenReadFailed
    case markerChildrenUnavailable
    case markerChildCountUnsupported
    case markerLeafRoleUnavailable
    case unsupportedMarkerLeafRole
    case markerLeafValueUnavailable
    case markerLeafValueMismatch
    case markerEditableAncestorUnavailable
    case markerEditableAncestorMismatch
    case markerFocusableAncestorUnavailable
    case markerFocusableAncestorMismatch
    case documentStateChanged
    case terminalStructureChanged
    case officeEditingStructureChanged
}

extension GoogleDocsSafariTerminalDocumentEndRejectionReason {
    var isRetryable: Bool {
        switch self {
        case .focusedRoleUnavailable,
             .focusedDescriptionUnavailable,
             .focusedDocumentTextChanged,
             .parentSelectionUnavailable,
             .parentSelectionChanged,
             .officeEditingControlUnavailable,
             .officeEditingControlRoleUnavailable,
             .officeEditingControlIdentifierUnavailable,
             .officeEditingControlTitleUnavailable,
             .officeEditingControlDescriptionUnavailable,
             .officeEditingControlClassesUnavailable,
             .officeEditingControlOutsideDocumentWebArea,
             .documentChildrenReadFailed,
             .documentChildrenUnavailable,
             .terminalDirectChildrenUnavailable,
             .semanticGroupRoleUnavailable,
             .semanticFragmentsReadFailed,
             .semanticFragmentsUnavailable,
             .semanticFragmentRoleUnavailable,
             .semanticFragmentValueUnavailable,
             .semanticTextDoesNotMatchRawSuffix,
             .markerGroupRoleUnavailable,
             .markerChildrenReadFailed,
             .markerChildrenUnavailable,
             .markerLeafRoleUnavailable,
             .markerLeafValueUnavailable,
             .markerLeafValueMismatch,
             .markerEditableAncestorUnavailable,
             .markerEditableAncestorMismatch,
             .markerFocusableAncestorUnavailable,
             .markerFocusableAncestorMismatch,
             .documentStateChanged,
             .terminalStructureChanged,
             .officeEditingStructureChanged:
            return true

        case .invalidReportedSelection,
             .reportedSelectionNotAtSemanticEnd,
             .unsupportedFocusedRole,
             .unsupportedFocusedDescription,
             .unsupportedOfficeEditingControlRole,
             .officeEditingControlIdentifierMismatch,
             .unsupportedOfficeEditingControlTitle,
             .unsupportedOfficeEditingControlDescription,
             .unsupportedOfficeEditingControlClasses,
             .unsupportedOfficeEditingWindowTitle,
             .unsupportedSemanticGroupRole,
             .semanticFragmentCountUnsupported,
             .unsupportedSemanticFragmentRole,
             .semanticFragmentTextEmpty,
             .unsupportedMarkerGroupRole,
             .markerChildCountUnsupported,
             .unsupportedMarkerLeafRole:
            return false
        }
    }
}

struct GoogleDocsSafariTerminalDocumentEndRejection: Equatable {
    let reason: GoogleDocsSafariTerminalDocumentEndRejectionReason
    let reportedSelectedRange: GoogleDocsTextRange
    let rawDocumentUTF16Length: Int
    let semanticEndUTF16Location: Int
}

enum GoogleDocsSafariTerminalDocumentEndRead: Equatable {
    case proven(GoogleDocsSafariTerminalDocumentEndProof)
    case rejected(GoogleDocsSafariTerminalDocumentEndRejection)
}

/// Proves Safari's flat Office-mode terminal marker contract. Safari exposes
/// no useful selection ranges on paragraph or marker children, so authority
/// comes from the exact parent selection plus stable route-owned structure.
enum GoogleDocsSafariTerminalDocumentEndReader {
    private static let semanticFragmentLimit = 64
    private static let officeEditingDocumentDescription =
        "Microsoft Word format"
    private static let requiredOfficeEditingClasses: Set<String> = [
        "office-editing-file-extension",
        "interactive-office-editing-file-extension",
    ]

    static func read<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        rawAXDocumentText: String,
        markerCandidate: GoogleDocsTrailingMarkerCandidate,
        reportedSelectedRange: GoogleDocsTextRange,
        reader: Reader
    ) -> GoogleDocsSafariTerminalDocumentEndRead {
        func reject(
            _ reason: GoogleDocsSafariTerminalDocumentEndRejectionReason
        ) -> GoogleDocsSafariTerminalDocumentEndRead {
            .rejected(GoogleDocsSafariTerminalDocumentEndRejection(
                reason: reason,
                reportedSelectedRange: reportedSelectedRange,
                rawDocumentUTF16Length:
                    markerCandidate.rawDocumentUTF16Length,
                semanticEndUTF16Location:
                    markerCandidate.semanticEndUTF16Location
            ))
        }

        guard reportedSelectedRange.length == 0,
              reportedSelectedRange.location >= 0 else {
            return reject(.invalidReportedSelection)
        }
        guard reportedSelectedRange.location ==
                markerCandidate.semanticEndUTF16Location else {
            return reject(.reportedSelectionNotAtSemanticEnd)
        }

        guard let focusedRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: candidate.element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.focusedRoleUnavailable)
        }
        guard focusedRole == kAXTextAreaRole as String else {
            return reject(.unsupportedFocusedRole)
        }
        guard let focusedDescription = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: candidate.element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.focusedDescriptionUnavailable)
        }
        guard focusedDescription ==
                GoogleDocsExtractionDefaults
                    .hiddenDocumentContentDescription else {
            return reject(.unsupportedFocusedDescription)
        }
        guard SuggestionTextBytes.equals(
            GoogleDocsDraftExtractor.directFocusedDocumentText(
                from: candidate,
                reader: reader
            ),
            Optional(rawAXDocumentText)
        ) else {
            return reject(.focusedDocumentTextChanged)
        }
        guard let parentSelection = selectedRange(
            of: candidate.element,
            reader: reader
        ) else {
            return reject(.parentSelectionUnavailable)
        }
        guard parentSelection == reportedSelectedRange else {
            return reject(.parentSelectionChanged)
        }

        guard let officeEditingControl =
                candidate.officeEditingFileExtensionElement else {
            return reject(.officeEditingControlUnavailable)
        }
        guard let officeRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingControlRoleUnavailable)
        }
        guard officeRole == kAXButtonRole as String else {
            return reject(.unsupportedOfficeEditingControlRole)
        }
        guard let officeIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingControlIdentifierUnavailable)
        }
        guard officeIdentifier ==
                GoogleDocsExtractionDefaults
                    .officeEditingFileExtensionId else {
            return reject(.officeEditingControlIdentifierMismatch)
        }
        guard let officeTitle = reader.stringAttribute(
            kAXTitleAttribute,
            from: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingControlTitleUnavailable)
        }
        guard officeTitle == officeEditingDocumentDescription else {
            return reject(.unsupportedOfficeEditingControlTitle)
        }
        guard let officeDescription = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingControlDescriptionUnavailable)
        }
        guard officeDescription == officeEditingDocumentDescription else {
            return reject(.unsupportedOfficeEditingControlDescription)
        }
        guard let officeClasses = reader.stringListAttribute(
            "AXDOMClassList",
            from: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingControlClassesUnavailable)
        }
        guard requiredOfficeEditingClasses.isSubset(
            of: Set(officeClasses)
        ) else {
            return reject(.unsupportedOfficeEditingControlClasses)
        }
        guard candidate.windowTitle.lowercased().contains(".docx") else {
            return reject(.unsupportedOfficeEditingWindowTitle)
        }
        guard isDescendant(
            officeEditingControl,
            of: candidate.webArea,
            reader: reader
        ) else {
            return reject(.officeEditingControlOutsideDocumentWebArea)
        }

        let documentChildren: [Reader.Element]
        switch reader.childrenResult(
            of: candidate.element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            documentChildren = children
        case .failure:
            return reject(.documentChildrenReadFailed)
        case .noValue:
            return reject(.documentChildrenUnavailable)
        }
        guard documentChildren.count >= 2 else {
            return reject(.terminalDirectChildrenUnavailable)
        }
        let semanticGroup = documentChildren[
            documentChildren.index(documentChildren.endIndex, offsetBy: -2)
        ]
        let markerGroup = documentChildren[
            documentChildren.index(before: documentChildren.endIndex)
        ]

        guard let semanticGroupRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: semanticGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.semanticGroupRoleUnavailable)
        }
        guard semanticGroupRole == kAXGroupRole as String else {
            return reject(.unsupportedSemanticGroupRole)
        }
        let semanticFragments: [Reader.Element]
        switch reader.childrenResult(
            of: semanticGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            semanticFragments = children
        case .failure:
            return reject(.semanticFragmentsReadFailed)
        case .noValue:
            return reject(.semanticFragmentsUnavailable)
        }
        guard !semanticFragments.isEmpty,
              semanticFragments.count <= semanticFragmentLimit else {
            return reject(.semanticFragmentCountUnsupported)
        }

        var semanticFragmentValues: [String] = []
        semanticFragmentValues.reserveCapacity(semanticFragments.count)
        for fragment in semanticFragments {
            guard let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: fragment,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return reject(.semanticFragmentRoleUnavailable)
            }
            guard role == kAXStaticTextRole as String else {
                return reject(.unsupportedSemanticFragmentRole)
            }
            guard let value = reader.stringAttribute(
                kAXValueAttribute,
                from: fragment,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return reject(.semanticFragmentValueUnavailable)
            }
            guard !value.isEmpty else {
                return reject(.semanticFragmentTextEmpty)
            }
            semanticFragmentValues.append(value)
        }
        let semanticGroupText = semanticFragmentValues.joined(
            separator: " \n"
        )
        let semanticGroupUTF16Length = semanticGroupText.utf16.count
        let rawSemanticPrefix = rawAXDocumentText.utf16.prefix(
            markerCandidate.semanticEndUTF16Location
        )
        guard rawSemanticPrefix.count >= semanticGroupUTF16Length,
              rawSemanticPrefix.suffix(semanticGroupUTF16Length)
                .elementsEqual(semanticGroupText.utf16) else {
            return reject(.semanticTextDoesNotMatchRawSuffix)
        }

        guard let markerGroupRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: markerGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.markerGroupRoleUnavailable)
        }
        guard markerGroupRole == kAXGroupRole as String else {
            return reject(.unsupportedMarkerGroupRole)
        }
        let markerChildren: [Reader.Element]
        switch reader.childrenResult(
            of: markerGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            markerChildren = children
        case .failure:
            return reject(.markerChildrenReadFailed)
        case .noValue:
            return reject(.markerChildrenUnavailable)
        }
        guard markerChildren.count == 1,
              let markerLeaf = markerChildren.first else {
            return reject(.markerChildCountUnsupported)
        }
        guard let markerLeafRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: markerLeaf,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.markerLeafRoleUnavailable)
        }
        guard markerLeafRole == kAXStaticTextRole as String else {
            return reject(.unsupportedMarkerLeafRole)
        }
        guard let markerLeafValue = reader.stringAttribute(
            kAXValueAttribute,
            from: markerLeaf,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.markerLeafValueUnavailable)
        }
        guard markerLeafValue == markerCandidate.identifier else {
            return reject(.markerLeafValueMismatch)
        }

        for element in [markerGroup, markerLeaf] {
            guard let editableAncestor = reader.elementAttribute(
                "AXEditableAncestor",
                from: element,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return reject(.markerEditableAncestorUnavailable)
            }
            guard reader.elementsEqual(
                editableAncestor,
                candidate.element
            ) else {
                return reject(.markerEditableAncestorMismatch)
            }
            guard let focusableAncestor = reader.elementAttribute(
                "AXFocusableAncestor",
                from: element,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return reject(.markerFocusableAncestorUnavailable)
            }
            guard reader.elementsEqual(
                focusableAncestor,
                candidate.element
            ) else {
                return reject(.markerFocusableAncestorMismatch)
            }
        }

        guard SuggestionTextBytes.equals(
                GoogleDocsDraftExtractor.directFocusedDocumentText(
                    from: candidate,
                    reader: reader
                ),
                Optional(rawAXDocumentText)
              ),
              selectedRange(of: candidate.element, reader: reader) ==
                reportedSelectedRange else {
            return reject(.documentStateChanged)
        }

        let finalDocumentChildren: [Reader.Element]
        switch reader.childrenResult(
            of: candidate.element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalDocumentChildren = children
        case .failure, .noValue:
            return reject(.terminalStructureChanged)
        }
        guard finalDocumentChildren.count == documentChildren.count,
              let finalSemanticGroup = finalDocumentChildren.dropLast().last,
              let finalMarkerGroup = finalDocumentChildren.last,
              reader.elementsEqual(finalSemanticGroup, semanticGroup),
              reader.elementsEqual(finalMarkerGroup, markerGroup) else {
            return reject(.terminalStructureChanged)
        }
        let finalMarkerChildren: [Reader.Element]
        switch reader.childrenResult(
            of: finalMarkerGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalMarkerChildren = children
        case .failure, .noValue:
            return reject(.terminalStructureChanged)
        }
        guard finalMarkerChildren.count == 1,
              let finalMarkerLeaf = finalMarkerChildren.first,
              reader.elementsEqual(finalMarkerLeaf, markerLeaf),
              reader.stringAttribute(
                kAXRoleAttribute,
                from: finalMarkerLeaf,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == markerLeafRole,
              reader.stringAttribute(
                kAXValueAttribute,
                from: finalMarkerLeaf,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == markerLeafValue else {
            return reject(.terminalStructureChanged)
        }

        let finalSemanticFragments: [Reader.Element]
        switch reader.childrenResult(
            of: finalSemanticGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalSemanticFragments = children
        case .failure, .noValue:
            return reject(.terminalStructureChanged)
        }
        guard finalSemanticFragments.count == semanticFragments.count else {
            return reject(.terminalStructureChanged)
        }
        for ((initial, final), value) in zip(
            zip(semanticFragments, finalSemanticFragments),
            semanticFragmentValues
        ) {
            guard reader.elementsEqual(initial, final),
                  reader.stringAttribute(
                    kAXRoleAttribute,
                    from: final,
                    timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
                  ) == kAXStaticTextRole as String,
                  SuggestionTextBytes.equals(
                    reader.stringAttribute(
                        kAXValueAttribute,
                        from: final,
                        timeout: GoogleDocsExtractionDefaults
                            .axTraversalTimeout
                    ),
                    Optional(value)
                  ) else {
                return reject(.terminalStructureChanged)
            }
        }

        guard reader.stringAttribute(
                kAXRoleAttribute,
                from: officeEditingControl,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeRole,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: officeEditingControl,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeIdentifier,
              reader.stringAttribute(
                kAXTitleAttribute,
                from: officeEditingControl,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeTitle,
              reader.stringAttribute(
                kAXDescriptionAttribute,
                from: officeEditingControl,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeDescription,
              reader.stringListAttribute(
                "AXDOMClassList",
                from: officeEditingControl,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeClasses else {
            return reject(.officeEditingStructureChanged)
        }

        return .proven(GoogleDocsSafariTerminalDocumentEndProof(
            markerIdentifier: markerCandidate.identifier,
            reportedSelectedRange: reportedSelectedRange,
            semanticSelectedRange: GoogleDocsTextRange(
                location: markerCandidate.semanticEndUTF16Location,
                length: 0
            ),
            rawDocumentUTF16Length:
                markerCandidate.rawDocumentUTF16Length,
            markerSeparatorUTF16Length:
                markerCandidate.separatorUTF16Length,
            documentDirectChildCount: documentChildren.count,
            semanticFragmentCount: semanticFragments.count,
            semanticGroupUTF16Length: semanticGroupUTF16Length,
            officeEditingControlIdentity:
                reader.stableIdentity(of: officeEditingControl),
            markerGroupIdentity: reader.stableIdentity(of: markerGroup),
            markerLeafIdentity: reader.stableIdentity(of: markerLeaf)
        ))
    }

    private static func selectedRange<Reader: AXReading>(
        of element: Reader.Element,
        reader: Reader
    ) -> GoogleDocsTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ), range.location >= 0, range.length >= 0 else {
            return nil
        }
        return GoogleDocsTextRange(
            location: range.location,
            length: range.length
        )
    }

    private static func isDescendant<Reader: AXReading>(
        _ element: Reader.Element,
        of ancestor: Reader.Element,
        reader: Reader
    ) -> Bool {
        var current: Reader.Element? = element
        var depth = 0
        while let node = current, depth < 48 {
            if reader.elementsEqual(node, ancestor) {
                return true
            }
            current = reader.elementAttribute(
                kAXParentAttribute,
                from: node,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            )
            depth += 1
        }
        return false
    }
}
