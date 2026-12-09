import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct GoogleDocsChromeTerminalDocumentEndProof: Equatable {
    let officeEditingControlIdentity: String?
    let officeEditingGroupIdentity: String?
    let officeEditingLeafIdentity: String?
    let officeEditingFileExtension: String
    let reportedSelectedRange: GoogleDocsTextRange
    let semanticSelectedRange: GoogleDocsTextRange
    let rawDocumentUTF16Length: Int
    let markerLineBreakUTF16Length: Int

    let markerIdentifier: String
    let markerGroupIdentity: String?
    let markerLeafIdentity: String?
    let markerGroupSelectedRange: GoogleDocsTextRange
    let markerLeafSelectedRange: GoogleDocsTextRange

    let documentDirectChildCount: Int
    let semanticGroupIdentity: String?
    let semanticFragmentCount: Int
    let semanticNonemptyFragmentCount: Int
    let semanticGroupUTF16Length: Int
    let semanticGroupSelectedRange: GoogleDocsTextRange
    let terminalFragmentIdentity: String?
    let terminalFragmentUTF16Length: Int
    let terminalFragmentSelectedRange: GoogleDocsTextRange

    /// Geometry is supplementary evidence for placement only. It never
    /// participates in terminal-boundary authorization.
    let terminalFragmentObservedWidth: CGFloat?
}

enum GoogleDocsChromeTerminalDocumentEndRejectionReason: String, Equatable {
    case invalidReportedSelection
    case trailingMarkerCandidateMissing
    case reportedSelectionAfterSemanticEnd
    case officeEditingControlUnavailable
    case officeEditingControlRoleUnavailable
    case unsupportedOfficeEditingControlRole
    case officeEditingControlIdentifierUnavailable
    case officeEditingControlIdentifierMismatch
    case officeEditingControlDescriptionUnavailable
    case unsupportedOfficeEditingControlDescription
    case officeEditingControlChildrenReadFailed
    case officeEditingControlChildrenUnavailable
    case officeEditingControlChildCountUnsupported
    case officeEditingGroupRoleUnavailable
    case unsupportedOfficeEditingGroupRole
    case officeEditingGroupChildrenReadFailed
    case officeEditingGroupChildrenUnavailable
    case officeEditingGroupChildCountUnsupported
    case officeEditingLeafRoleUnavailable
    case unsupportedOfficeEditingLeafRole
    case officeEditingFileExtensionUnavailable
    case unsupportedOfficeEditingFileExtension
    case initialParentSelectionUnavailable
    case initialParentSelectionMismatch
    case documentChildrenReadFailed
    case documentChildrenUnavailable
    case terminalDirectChildrenUnavailable
    case markerGroupRoleUnavailable
    case unsupportedMarkerGroupRole
    case markerGroupSelectionUnavailable
    case markerGroupSelectionUnsupported
    case markerChildrenReadFailed
    case markerChildrenUnavailable
    case markerChildCountUnsupported
    case markerLeafRoleUnavailable
    case unsupportedMarkerLeafRole
    case markerLeafValueUnavailable
    case markerLeafValueMismatch
    case markerLeafSelectionUnavailable
    case markerLeafSelectionUnsupported
    case semanticGroupRoleUnavailable
    case unsupportedSemanticGroupRole
    case semanticFragmentsReadFailed
    case semanticFragmentsUnavailable
    case semanticFragmentCountUnsupported
    case semanticFragmentRoleUnavailable
    case unsupportedSemanticFragmentRole
    case semanticFragmentValueUnavailable
    case semanticFragmentLengthOverflow
    case semanticFragmentTextEmpty
    case semanticTextDoesNotMatchRawSuffix
    case semanticGroupSelectionUnavailable
    case semanticGroupSelectionLagging
    case terminalFragmentSelectionUnavailable
    case terminalFragmentSelectionLagging
    case documentChildrenRereadFailed
    case documentChildrenRereadUnavailable
    case terminalStructureChanged
    case markerChildrenRereadFailed
    case markerChildrenRereadUnavailable
    case markerStructureChanged
    case markerLeafValueChanged
    case markerSelectionChanged
    case semanticFragmentsRereadFailed
    case semanticFragmentsRereadUnavailable
    case semanticFragmentStructureChanged
    case semanticFragmentValueChanged
    case semanticSelectionChanged
    case terminalFragmentSelectionChanged
    case officeEditingControlRereadUnavailable
    case officeEditingStructureChanged
    case officeEditingFileExtensionChanged
    case parentSelectionRereadUnavailable
    case parentSelectionChanged
}

extension GoogleDocsChromeTerminalDocumentEndRejectionReason {
    /// A retry is bounded by the runtime. AX read failures and facts that can
    /// change while Docs settles get one fresh read; structural contradictions
    /// remain definitive so unsupported surfaces do not churn.
    var isRetryable: Bool {
        switch self {
        case .officeEditingControlUnavailable,
             .officeEditingControlRoleUnavailable,
             .officeEditingControlIdentifierUnavailable,
             .officeEditingControlIdentifierMismatch,
             .officeEditingControlDescriptionUnavailable,
             .officeEditingControlChildrenReadFailed,
             .officeEditingControlChildrenUnavailable,
             .officeEditingGroupRoleUnavailable,
             .officeEditingGroupChildrenReadFailed,
             .officeEditingGroupChildrenUnavailable,
             .officeEditingLeafRoleUnavailable,
             .officeEditingFileExtensionUnavailable,
             .initialParentSelectionUnavailable,
             .initialParentSelectionMismatch,
             .documentChildrenReadFailed,
             .documentChildrenUnavailable,
             .terminalDirectChildrenUnavailable,
             .markerGroupRoleUnavailable,
             .markerGroupSelectionUnavailable,
             .markerChildrenReadFailed,
             .markerChildrenUnavailable,
             .markerLeafRoleUnavailable,
             .markerLeafValueUnavailable,
             .markerLeafSelectionUnavailable,
             .semanticGroupRoleUnavailable,
             .semanticFragmentsReadFailed,
             .semanticFragmentsUnavailable,
             .semanticFragmentRoleUnavailable,
             .semanticFragmentValueUnavailable,
             .semanticTextDoesNotMatchRawSuffix,
             .semanticGroupSelectionUnavailable,
             .semanticGroupSelectionLagging,
             .terminalFragmentSelectionUnavailable,
             .terminalFragmentSelectionLagging,
             .documentChildrenRereadFailed,
             .documentChildrenRereadUnavailable,
             .terminalStructureChanged,
             .markerChildrenRereadFailed,
             .markerChildrenRereadUnavailable,
             .markerStructureChanged,
             .markerLeafValueChanged,
             .markerSelectionChanged,
             .semanticFragmentsRereadFailed,
             .semanticFragmentsRereadUnavailable,
             .semanticFragmentStructureChanged,
             .semanticFragmentValueChanged,
             .semanticSelectionChanged,
             .terminalFragmentSelectionChanged,
             .officeEditingControlRereadUnavailable,
             .officeEditingStructureChanged,
             .officeEditingFileExtensionChanged,
             .parentSelectionRereadUnavailable,
             .parentSelectionChanged:
            return true

        case .invalidReportedSelection,
             .trailingMarkerCandidateMissing,
             .reportedSelectionAfterSemanticEnd,
             .unsupportedOfficeEditingControlRole,
             .unsupportedOfficeEditingControlDescription,
             .officeEditingControlChildCountUnsupported,
             .unsupportedOfficeEditingGroupRole,
             .officeEditingGroupChildCountUnsupported,
             .unsupportedOfficeEditingLeafRole,
             .unsupportedOfficeEditingFileExtension,
             .unsupportedMarkerGroupRole,
             .markerGroupSelectionUnsupported,
             .markerChildCountUnsupported,
             .unsupportedMarkerLeafRole,
             .markerLeafValueMismatch,
             .markerLeafSelectionUnsupported,
             .unsupportedSemanticGroupRole,
             .semanticFragmentCountUnsupported,
             .unsupportedSemanticFragmentRole,
             .semanticFragmentLengthOverflow,
             .semanticFragmentTextEmpty:
            return false
        }
    }

    /// These failures can mean the cached Office toolbar subtree was replaced
    /// while the focused editor and route stayed valid. Evict only when the
    /// candidate actually carried an Office element; a native Docs surface
    /// with no such control must not rediscover endlessly because its user
    /// text happens to end in a UUID.
    var invalidatesCachedOfficeEditingElement: Bool {
        switch self {
        case .officeEditingControlRoleUnavailable,
             .officeEditingControlIdentifierUnavailable,
             .officeEditingControlIdentifierMismatch,
             .officeEditingControlDescriptionUnavailable,
             .officeEditingControlChildrenReadFailed,
             .officeEditingControlChildrenUnavailable,
             .officeEditingGroupRoleUnavailable,
             .officeEditingGroupChildrenReadFailed,
             .officeEditingGroupChildrenUnavailable,
             .officeEditingLeafRoleUnavailable,
             .officeEditingFileExtensionUnavailable,
             .officeEditingControlRereadUnavailable,
             .officeEditingStructureChanged,
             .officeEditingFileExtensionChanged:
            return true

        case .invalidReportedSelection,
             .trailingMarkerCandidateMissing,
             .reportedSelectionAfterSemanticEnd,
             .officeEditingControlUnavailable,
             .unsupportedOfficeEditingControlRole,
             .unsupportedOfficeEditingControlDescription,
             .officeEditingControlChildCountUnsupported,
             .unsupportedOfficeEditingGroupRole,
             .officeEditingGroupChildCountUnsupported,
             .unsupportedOfficeEditingLeafRole,
             .unsupportedOfficeEditingFileExtension,
             .initialParentSelectionUnavailable,
             .initialParentSelectionMismatch,
             .documentChildrenReadFailed,
             .documentChildrenUnavailable,
             .terminalDirectChildrenUnavailable,
             .markerGroupRoleUnavailable,
             .unsupportedMarkerGroupRole,
             .markerGroupSelectionUnavailable,
             .markerGroupSelectionUnsupported,
             .markerChildrenReadFailed,
             .markerChildrenUnavailable,
             .markerChildCountUnsupported,
             .markerLeafRoleUnavailable,
             .unsupportedMarkerLeafRole,
             .markerLeafValueUnavailable,
             .markerLeafValueMismatch,
             .markerLeafSelectionUnavailable,
             .markerLeafSelectionUnsupported,
             .semanticGroupRoleUnavailable,
             .unsupportedSemanticGroupRole,
             .semanticFragmentsReadFailed,
             .semanticFragmentsUnavailable,
             .semanticFragmentCountUnsupported,
             .semanticFragmentRoleUnavailable,
             .unsupportedSemanticFragmentRole,
             .semanticFragmentValueUnavailable,
             .semanticFragmentLengthOverflow,
             .semanticFragmentTextEmpty,
             .semanticTextDoesNotMatchRawSuffix,
             .semanticGroupSelectionUnavailable,
             .semanticGroupSelectionLagging,
             .terminalFragmentSelectionUnavailable,
             .terminalFragmentSelectionLagging,
             .documentChildrenRereadFailed,
             .documentChildrenRereadUnavailable,
             .terminalStructureChanged,
             .markerChildrenRereadFailed,
             .markerChildrenRereadUnavailable,
             .markerStructureChanged,
             .markerLeafValueChanged,
             .markerSelectionChanged,
             .semanticFragmentsRereadFailed,
             .semanticFragmentsRereadUnavailable,
             .semanticFragmentStructureChanged,
             .semanticFragmentValueChanged,
             .semanticSelectionChanged,
             .terminalFragmentSelectionChanged,
             .parentSelectionRereadUnavailable,
             .parentSelectionChanged:
            return false
        }
    }
}

struct GoogleDocsChromeTerminalDocumentEndRejection: Equatable {
    let reason: GoogleDocsChromeTerminalDocumentEndRejectionReason
    let reportedSelectedRange: GoogleDocsTextRange
    let rawDocumentUTF16Length: Int
    let rawSemanticEndUTF16Location: Int?
    let observedParentSelectedRange: GoogleDocsTextRange?
    let documentDirectChildCount: Int?
    let markerChildCount: Int?
    let markerGroupSelectedRange: GoogleDocsTextRange?
    let markerLeafSelectedRange: GoogleDocsTextRange?
    let semanticFragmentCount: Int?
    let semanticNonemptyFragmentCount: Int?
    let semanticGroupUTF16Length: Int?
    let semanticGroupSelectedRange: GoogleDocsTextRange?
    let terminalFragmentUTF16Length: Int?
    let terminalFragmentSelectedRange: GoogleDocsTextRange?
}

enum GoogleDocsChromeTerminalDocumentEndRead: Equatable {
    case proven(GoogleDocsChromeTerminalDocumentEndProof)
    case rejected(GoogleDocsChromeTerminalDocumentEndRejection)
}

/// Resolves Chrome Docs' logical selection to the raw AX document boundary
/// only when the terminal host marker and the selected semantic paragraph are
/// independently proven by the focused text area's direct AX structure.
///
/// The traversal is intentionally bounded: it reads the final two direct
/// document children, the marker's sole leaf, and at most the configured
/// number of direct fragments in the terminal semantic group. Any missing,
/// changing, oversized, or contradictory AX fact rejects the proof.
enum GoogleDocsChromeTerminalDocumentEndReader {
    private struct Observation {
        var rawSemanticEndUTF16Location: Int?
        var observedParentSelectedRange: GoogleDocsTextRange?
        var documentDirectChildCount: Int?
        var markerChildCount: Int?
        var markerGroupSelectedRange: GoogleDocsTextRange?
        var markerLeafSelectedRange: GoogleDocsTextRange?
        var semanticFragmentCount: Int?
        var semanticNonemptyFragmentCount: Int?
        var semanticGroupUTF16Length: Int?
        var semanticGroupSelectedRange: GoogleDocsTextRange?
        var terminalFragmentUTF16Length: Int?
        var terminalFragmentSelectedRange: GoogleDocsTextRange?
    }

    // Terminal paragraphs normally expose one fragment per wrapped line. A
    // larger group is rejected instead of turning a boundary read into an
    // unbounded series of synchronous cross-process AX calls.
    private static let semanticFragmentLimit = 64
    private static let officeEditingDocumentDescription =
        "Microsoft Word format"
    private static let officeEditingDocumentExtension = ".DOCX"

    static func read<Reader: AXReading>(
        from focusedDocumentElement: Reader.Element,
        officeEditingFileExtensionElement: Reader.Element?,
        rawAXDocumentText: String,
        reportedSelectedRange: GoogleDocsTextRange,
        reader: Reader
    ) -> GoogleDocsChromeTerminalDocumentEndRead {
        let rawDocumentUTF16Length = rawAXDocumentText.utf16.count
        var observation = Observation()

        func reject(
            _ reason: GoogleDocsChromeTerminalDocumentEndRejectionReason
        ) -> GoogleDocsChromeTerminalDocumentEndRead {
            .rejected(GoogleDocsChromeTerminalDocumentEndRejection(
                reason: reason,
                reportedSelectedRange: reportedSelectedRange,
                rawDocumentUTF16Length: rawDocumentUTF16Length,
                rawSemanticEndUTF16Location:
                    observation.rawSemanticEndUTF16Location,
                observedParentSelectedRange:
                    observation.observedParentSelectedRange,
                documentDirectChildCount:
                    observation.documentDirectChildCount,
                markerChildCount: observation.markerChildCount,
                markerGroupSelectedRange:
                    observation.markerGroupSelectedRange,
                markerLeafSelectedRange:
                    observation.markerLeafSelectedRange,
                semanticFragmentCount:
                    observation.semanticFragmentCount,
                semanticNonemptyFragmentCount:
                    observation.semanticNonemptyFragmentCount,
                semanticGroupUTF16Length:
                    observation.semanticGroupUTF16Length,
                semanticGroupSelectedRange:
                    observation.semanticGroupSelectedRange,
                terminalFragmentUTF16Length:
                    observation.terminalFragmentUTF16Length,
                terminalFragmentSelectedRange:
                    observation.terminalFragmentSelectedRange
            ))
        }

        guard reportedSelectedRange.location >= 0,
              reportedSelectedRange.length == 0 else {
            return reject(.invalidReportedSelection)
        }

        guard let markerCandidate = GoogleDocsTerminalMarkerParser.parse(
            rawAXDocumentText
        ) else {
            return reject(.trailingMarkerCandidateMissing)
        }
        observation.rawSemanticEndUTF16Location =
            markerCandidate.semanticEndUTF16Location
        guard reportedSelectedRange.location <=
                markerCandidate.semanticEndUTF16Location else {
            return reject(.reportedSelectionAfterSemanticEnd)
        }

        // Chrome exposes the UUID leaf with exactly the same public AX shape
        // as ordinary user text. Only the host-owned Office-mode control makes
        // the observed DOCX sentinel contract distinguishable from a native
        // Google Doc whose final user paragraph happens to be a UUID.
        guard let officeEditingControl =
                officeEditingFileExtensionElement else {
            return reject(.officeEditingControlUnavailable)
        }
        guard let officeEditingControlRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingControlRoleUnavailable)
        }
        guard officeEditingControlRole == kAXButtonRole as String else {
            return reject(.unsupportedOfficeEditingControlRole)
        }
        guard let officeEditingControlIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingControlIdentifierUnavailable)
        }
        guard officeEditingControlIdentifier ==
                GoogleDocsExtractionDefaults
                    .officeEditingFileExtensionId else {
            return reject(.officeEditingControlIdentifierMismatch)
        }
        guard let officeEditingControlDescription = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingControlDescriptionUnavailable)
        }
        guard officeEditingControlDescription ==
                officeEditingDocumentDescription else {
            return reject(.unsupportedOfficeEditingControlDescription)
        }

        let officeEditingControlChildren: [Reader.Element]
        switch reader.childrenResult(
            of: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            officeEditingControlChildren = children
        case .failure:
            return reject(.officeEditingControlChildrenReadFailed)
        case .noValue:
            return reject(.officeEditingControlChildrenUnavailable)
        }
        guard officeEditingControlChildren.count == 1,
              let officeEditingGroup = officeEditingControlChildren.first else {
            return reject(.officeEditingControlChildCountUnsupported)
        }
        guard let officeEditingGroupRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: officeEditingGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingGroupRoleUnavailable)
        }
        guard officeEditingGroupRole == kAXGroupRole as String else {
            return reject(.unsupportedOfficeEditingGroupRole)
        }

        let officeEditingGroupChildren: [Reader.Element]
        switch reader.childrenResult(
            of: officeEditingGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            officeEditingGroupChildren = children
        case .failure:
            return reject(.officeEditingGroupChildrenReadFailed)
        case .noValue:
            return reject(.officeEditingGroupChildrenUnavailable)
        }
        guard officeEditingGroupChildren.count == 1,
              let officeEditingLeaf = officeEditingGroupChildren.first else {
            return reject(.officeEditingGroupChildCountUnsupported)
        }
        guard let officeEditingLeafRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: officeEditingLeaf,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingLeafRoleUnavailable)
        }
        guard officeEditingLeafRole == kAXStaticTextRole as String else {
            return reject(.unsupportedOfficeEditingLeafRole)
        }
        guard let officeEditingFileExtension = reader.stringAttribute(
            kAXValueAttribute,
            from: officeEditingLeaf,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.officeEditingFileExtensionUnavailable)
        }
        guard officeEditingFileExtension ==
                officeEditingDocumentExtension else {
            return reject(.unsupportedOfficeEditingFileExtension)
        }

        guard let initialParentSelection = selectedRange(
            of: focusedDocumentElement,
            reader: reader
        ) else {
            return reject(.initialParentSelectionUnavailable)
        }
        observation.observedParentSelectedRange = initialParentSelection
        guard initialParentSelection == reportedSelectedRange else {
            return reject(.initialParentSelectionMismatch)
        }

        let documentChildren: [Reader.Element]
        switch reader.childrenResult(
            of: focusedDocumentElement,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            documentChildren = children
            observation.documentDirectChildCount = children.count
        case .failure:
            return reject(.documentChildrenReadFailed)
        case .noValue:
            return reject(.documentChildrenUnavailable)
        }

        guard documentChildren.count >= 2 else {
            return reject(.terminalDirectChildrenUnavailable)
        }
        let semanticGroup = documentChildren[documentChildren.index(
            documentChildren.endIndex,
            offsetBy: -2
        )]
        let markerGroup = documentChildren[documentChildren.index(
            before: documentChildren.endIndex
        )]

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
        guard let markerGroupSelection = selectedRange(
            of: markerGroup,
            reader: reader
        ) else {
            return reject(.markerGroupSelectionUnavailable)
        }
        observation.markerGroupSelectedRange = markerGroupSelection
        guard markerGroupSelection == GoogleDocsTextRange(
            location: 0,
            length: 0
        ) else {
            return reject(.markerGroupSelectionUnsupported)
        }

        let markerChildren: [Reader.Element]
        switch reader.childrenResult(
            of: markerGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            markerChildren = children
            observation.markerChildCount = children.count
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
        guard let markerLeafSelection = selectedRange(
            of: markerLeaf,
            reader: reader
        ) else {
            return reject(.markerLeafSelectionUnavailable)
        }
        observation.markerLeafSelectedRange = markerLeafSelection
        guard markerLeafSelection == GoogleDocsTextRange(
            location: 0,
            length: 0
        ) else {
            return reject(.markerLeafSelectionUnsupported)
        }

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
            observation.semanticFragmentCount = children.count
        case .failure:
            return reject(.semanticFragmentsReadFailed)
        case .noValue:
            return reject(.semanticFragmentsUnavailable)
        }
        guard !semanticFragments.isEmpty,
              semanticFragments.count <= semanticFragmentLimit else {
            return reject(.semanticFragmentCountUnsupported)
        }

        // Reject the common nonterminal case before reading every wrapped-line
        // fragment. In Office mode the terminal subtree remains present while
        // the user edits anywhere in the document. Its last fragment selection
        // is therefore the cheapest authoritative negative gate available.
        guard let initialSemanticGroupSelection = selectedRange(
            of: semanticGroup,
            reader: reader
        ) else {
            return reject(.semanticGroupSelectionUnavailable)
        }
        observation.semanticGroupSelectedRange =
            initialSemanticGroupSelection
        guard initialSemanticGroupSelection.length == 0 else {
            return reject(.semanticGroupSelectionLagging)
        }

        let lastSemanticFragmentIndex = semanticFragments.index(
            before: semanticFragments.endIndex
        )
        let lastSemanticFragment = semanticFragments[
            lastSemanticFragmentIndex
        ]
        guard let lastSemanticFragmentRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: lastSemanticFragment,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.semanticFragmentRoleUnavailable)
        }
        guard lastSemanticFragmentRole == kAXStaticTextRole as String else {
            return reject(.unsupportedSemanticFragmentRole)
        }
        guard let lastSemanticFragmentValue = reader.stringAttribute(
            kAXValueAttribute,
            from: lastSemanticFragment,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.semanticFragmentValueUnavailable)
        }
        guard let lastSemanticFragmentSelection = selectedRange(
            of: lastSemanticFragment,
            reader: reader
        ) else {
            return reject(.terminalFragmentSelectionUnavailable)
        }
        let lastSemanticFragmentUTF16Length =
            lastSemanticFragmentValue.utf16.count
        if !lastSemanticFragmentValue.isEmpty {
            observation.terminalFragmentUTF16Length =
                lastSemanticFragmentUTF16Length
            observation.terminalFragmentSelectedRange =
                lastSemanticFragmentSelection
            let lastFragmentSelectionIsTerminal =
                lastSemanticFragmentSelection == GoogleDocsTextRange(
                    location: lastSemanticFragmentUTF16Length,
                    length: 0
                )
            // A lagging terminal fragment is the ordinary cheap negative when
            // the reported cursor is earlier in the document. When the parent
            // reports the semantic end—the failed startup shape under
            // investigation—continue the bounded scan so the rejection also
            // captures group length/selection and raw-suffix corroboration.
            if !lastFragmentSelectionIsTerminal,
               reportedSelectedRange.location <
                markerCandidate.semanticEndUTF16Location {
                return reject(.terminalFragmentSelectionLagging)
            }
        }

        var semanticText = ""
        var semanticFragmentValues: [String] = []
        semanticFragmentValues.reserveCapacity(semanticFragments.count)
        var semanticUTF16Length = 0
        var nonemptyFragmentCount = 0
        var terminalFragment: (
            element: Reader.Element,
            utf16Length: Int,
            index: Int
        )?
        for (fragmentIndex, fragment) in semanticFragments.enumerated() {
            let role: String
            let value: String
            if fragmentIndex == lastSemanticFragmentIndex {
                role = lastSemanticFragmentRole
                value = lastSemanticFragmentValue
            } else {
                guard let readRole = reader.stringAttribute(
                    kAXRoleAttribute,
                    from: fragment,
                    timeout: GoogleDocsExtractionDefaults
                        .axTraversalTimeout
                ) else {
                    return reject(.semanticFragmentRoleUnavailable)
                }
                role = readRole
                guard let readValue = reader.stringAttribute(
                    kAXValueAttribute,
                    from: fragment,
                    timeout: GoogleDocsExtractionDefaults
                        .axTraversalTimeout
                ) else {
                    return reject(.semanticFragmentValueUnavailable)
                }
                value = readValue
            }
            guard role == kAXStaticTextRole as String else {
                return reject(.unsupportedSemanticFragmentRole)
            }
            let fragmentUTF16Length = value.utf16.count
            let (nextLength, overflow) = semanticUTF16Length
                .addingReportingOverflow(fragmentUTF16Length)
            guard !overflow,
                  nextLength <= markerCandidate.semanticEndUTF16Location else {
                return reject(.semanticFragmentLengthOverflow)
            }
            semanticUTF16Length = nextLength
            semanticText.append(value)
            semanticFragmentValues.append(value)
            if !value.isEmpty {
                nonemptyFragmentCount += 1
                terminalFragment = (
                    fragment,
                    fragmentUTF16Length,
                    fragmentIndex
                )
            }
        }
        observation.semanticNonemptyFragmentCount = nonemptyFragmentCount
        observation.semanticGroupUTF16Length = semanticUTF16Length

        guard semanticUTF16Length > 0,
              let terminalFragment else {
            return reject(.semanticFragmentTextEmpty)
        }
        let rawSemanticPrefix = rawAXDocumentText.utf16.prefix(
            markerCandidate.semanticEndUTF16Location
        )
        guard rawSemanticPrefix.count >= semanticUTF16Length,
              rawSemanticPrefix.suffix(semanticUTF16Length)
                .elementsEqual(semanticText.utf16) else {
            return reject(.semanticTextDoesNotMatchRawSuffix)
        }

        let semanticGroupSelection = initialSemanticGroupSelection
        observation.semanticGroupSelectedRange = semanticGroupSelection
        guard semanticGroupSelection == GoogleDocsTextRange(
            location: semanticUTF16Length,
            length: 0
        ) else {
            return reject(.semanticGroupSelectionLagging)
        }

        let terminalFragmentSelection: GoogleDocsTextRange
        if terminalFragment.index == lastSemanticFragmentIndex,
           !lastSemanticFragmentValue.isEmpty {
            terminalFragmentSelection = lastSemanticFragmentSelection
        } else {
            guard let readTerminalFragmentSelection = selectedRange(
                of: terminalFragment.element,
                reader: reader
            ) else {
                return reject(.terminalFragmentSelectionUnavailable)
            }
            terminalFragmentSelection = readTerminalFragmentSelection
        }
        observation.terminalFragmentUTF16Length =
            terminalFragment.utf16Length
        observation.terminalFragmentSelectedRange =
            terminalFragmentSelection
        guard terminalFragmentSelection == GoogleDocsTextRange(
            location: terminalFragment.utf16Length,
            length: 0
        ) else {
            return reject(.terminalFragmentSelectionLagging)
        }

        var terminalFragmentObservedWidth: CGFloat?
        if let frame = reader.frame(
            of: terminalFragment.element,
            timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
        ), frame.width.isFinite, frame.width > 0 {
            terminalFragmentObservedWidth = frame.width
        }

        let finalDocumentChildren: [Reader.Element]
        switch reader.childrenResult(
            of: focusedDocumentElement,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalDocumentChildren = children
        case .failure:
            return reject(.documentChildrenRereadFailed)
        case .noValue:
            return reject(.documentChildrenRereadUnavailable)
        }
        guard finalDocumentChildren.count == documentChildren.count,
              let finalSemanticGroup = finalDocumentChildren.dropLast().last,
              let finalMarkerGroup = finalDocumentChildren.last,
              reader.elementsEqual(finalSemanticGroup, semanticGroup),
              reader.elementsEqual(finalMarkerGroup, markerGroup),
              reader.stringAttribute(
                kAXRoleAttribute,
                from: finalSemanticGroup,
                timeout: GoogleDocsExtractionDefaults
                    .axTraversalTimeout
              ) == semanticGroupRole,
              reader.stringAttribute(
                kAXRoleAttribute,
                from: finalMarkerGroup,
                timeout: GoogleDocsExtractionDefaults
                    .axTraversalTimeout
              ) == markerGroupRole else {
            return reject(.terminalStructureChanged)
        }

        let finalMarkerChildren: [Reader.Element]
        switch reader.childrenResult(
            of: finalMarkerGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalMarkerChildren = children
        case .failure:
            return reject(.markerChildrenRereadFailed)
        case .noValue:
            return reject(.markerChildrenRereadUnavailable)
        }
        guard finalMarkerChildren.count == 1,
              let finalMarkerLeaf = finalMarkerChildren.first,
              reader.elementsEqual(finalMarkerLeaf, markerLeaf),
              reader.stringAttribute(
                kAXRoleAttribute,
                from: finalMarkerLeaf,
                timeout: GoogleDocsExtractionDefaults
                    .axTraversalTimeout
              ) == markerLeafRole else {
            return reject(.markerStructureChanged)
        }
        guard reader.stringAttribute(
            kAXValueAttribute,
            from: finalMarkerLeaf,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) == markerCandidate.identifier else {
            return reject(.markerLeafValueChanged)
        }
        guard selectedRange(of: finalMarkerGroup, reader: reader) ==
                markerGroupSelection,
              selectedRange(of: finalMarkerLeaf, reader: reader) ==
                markerLeafSelection else {
            return reject(.markerSelectionChanged)
        }

        let finalSemanticFragments: [Reader.Element]
        switch reader.childrenResult(
            of: finalSemanticGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalSemanticFragments = children
        case .failure:
            return reject(.semanticFragmentsRereadFailed)
        case .noValue:
            return reject(.semanticFragmentsRereadUnavailable)
        }
        guard finalSemanticFragments.count == semanticFragments.count else {
            return reject(.semanticFragmentStructureChanged)
        }
        for ((initialFragment, finalFragment), initialValue) in zip(
            zip(semanticFragments, finalSemanticFragments),
            semanticFragmentValues
        ) {
            guard reader.elementsEqual(initialFragment, finalFragment),
                  reader.stringAttribute(
                    kAXRoleAttribute,
                    from: finalFragment,
                    timeout: GoogleDocsExtractionDefaults
                        .axTraversalTimeout
                  ) == kAXStaticTextRole as String else {
                return reject(.semanticFragmentStructureChanged)
            }
            guard SuggestionTextBytes.equals(
                reader.stringAttribute(
                    kAXValueAttribute,
                    from: finalFragment,
                    timeout: GoogleDocsExtractionDefaults
                        .axTraversalTimeout
                ),
                Optional(initialValue)
            ) else {
                return reject(.semanticFragmentValueChanged)
            }
        }
        guard selectedRange(of: finalSemanticGroup, reader: reader) ==
                semanticGroupSelection else {
            return reject(.semanticSelectionChanged)
        }
        guard finalSemanticFragments.indices.contains(
            terminalFragment.index
        ) else {
            return reject(.terminalFragmentSelectionChanged)
        }
        let finalTerminalFragment = finalSemanticFragments[
            terminalFragment.index
        ]
        guard reader.elementsEqual(
                finalTerminalFragment,
                terminalFragment.element
              ),
              selectedRange(of: finalTerminalFragment, reader: reader) ==
                terminalFragmentSelection else {
            return reject(.terminalFragmentSelectionChanged)
        }

        guard reader.stringAttribute(
                kAXRoleAttribute,
                from: officeEditingControl,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeEditingControlRole,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: officeEditingControl,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeEditingControlIdentifier,
              reader.stringAttribute(
                kAXDescriptionAttribute,
                from: officeEditingControl,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeEditingControlDescription else {
            return reject(.officeEditingStructureChanged)
        }

        let finalOfficeEditingControlChildren: [Reader.Element]
        switch reader.childrenResult(
            of: officeEditingControl,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalOfficeEditingControlChildren = children
        case .failure, .noValue:
            return reject(.officeEditingControlRereadUnavailable)
        }
        guard finalOfficeEditingControlChildren.count == 1,
              let finalOfficeEditingGroup =
                finalOfficeEditingControlChildren.first,
              reader.elementsEqual(
                finalOfficeEditingGroup,
                officeEditingGroup
              ),
              reader.stringAttribute(
                kAXRoleAttribute,
                from: finalOfficeEditingGroup,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeEditingGroupRole else {
            return reject(.officeEditingStructureChanged)
        }

        let finalOfficeEditingGroupChildren: [Reader.Element]
        switch reader.childrenResult(
            of: finalOfficeEditingGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalOfficeEditingGroupChildren = children
        case .failure, .noValue:
            return reject(.officeEditingControlRereadUnavailable)
        }
        guard finalOfficeEditingGroupChildren.count == 1,
              let finalOfficeEditingLeaf = finalOfficeEditingGroupChildren.first,
              reader.elementsEqual(finalOfficeEditingLeaf, officeEditingLeaf),
              reader.stringAttribute(
                kAXRoleAttribute,
                from: finalOfficeEditingLeaf,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == officeEditingLeafRole else {
            return reject(.officeEditingStructureChanged)
        }
        guard reader.stringAttribute(
            kAXValueAttribute,
            from: finalOfficeEditingLeaf,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) == officeEditingFileExtension else {
            return reject(.officeEditingFileExtensionChanged)
        }

        guard let finalParentSelection = selectedRange(
            of: focusedDocumentElement,
            reader: reader
        ) else {
            return reject(.parentSelectionRereadUnavailable)
        }
        observation.observedParentSelectedRange = finalParentSelection
        guard finalParentSelection == reportedSelectedRange else {
            return reject(.parentSelectionChanged)
        }

        return .proven(GoogleDocsChromeTerminalDocumentEndProof(
            officeEditingControlIdentity:
                reader.stableIdentity(of: officeEditingControl),
            officeEditingGroupIdentity:
                reader.stableIdentity(of: officeEditingGroup),
            officeEditingLeafIdentity:
                reader.stableIdentity(of: officeEditingLeaf),
            officeEditingFileExtension: officeEditingFileExtension,
            reportedSelectedRange: reportedSelectedRange,
            semanticSelectedRange: GoogleDocsTextRange(
                location: markerCandidate.semanticEndUTF16Location,
                length: 0
            ),
            rawDocumentUTF16Length: rawDocumentUTF16Length,
            markerLineBreakUTF16Length:
                markerCandidate.separatorUTF16Length,
            markerIdentifier: markerCandidate.identifier,
            markerGroupIdentity: reader.stableIdentity(of: markerGroup),
            markerLeafIdentity: reader.stableIdentity(of: markerLeaf),
            markerGroupSelectedRange: markerGroupSelection,
            markerLeafSelectedRange: markerLeafSelection,
            documentDirectChildCount: documentChildren.count,
            semanticGroupIdentity: reader.stableIdentity(of: semanticGroup),
            semanticFragmentCount: semanticFragments.count,
            semanticNonemptyFragmentCount: nonemptyFragmentCount,
            semanticGroupUTF16Length: semanticUTF16Length,
            semanticGroupSelectedRange: semanticGroupSelection,
            terminalFragmentIdentity:
                reader.stableIdentity(of: terminalFragment.element),
            terminalFragmentUTF16Length: terminalFragment.utf16Length,
            terminalFragmentSelectedRange: terminalFragmentSelection,
            terminalFragmentObservedWidth: terminalFragmentObservedWidth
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

}
