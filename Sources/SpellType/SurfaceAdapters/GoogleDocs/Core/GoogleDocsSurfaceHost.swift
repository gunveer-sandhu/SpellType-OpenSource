import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum GoogleDocsStructuralDiscoveryStatus {
    case unavailable
    case required
    case satisfied
}

enum GoogleDocsCandidateReadPurpose {
    case placement
    case facts(GoogleDocsScopedInputBuffer)
    case suggestion(GoogleDocsScopedInputBuffer)
    case injection(GoogleDocsScopedInputBuffer)
}

enum GoogleDocsCandidateReadPath {
    case cachedOnly
    case cachedThenStructural
    case structural
}

enum GoogleDocsCandidateCacheMode: Equatable {
    case disabled
    case reusable
}

enum GoogleDocsCachedCandidateValidation:
    Equatable,
    Sendable {
    /// Validates the retained editor, caret, page, and formatting controls by
    /// their stable Docs DOM identities.
    case domIdentifiedEditorStructure
    /// Validates a retained focused `Document content` text area inside the
    /// route-owned web area.
    case focusedDocumentTextAreaStructure
}

protocol GoogleDocsCandidateAccessPlanning {
    var discoveryPolicy: GoogleDocsFocusedEditableDiscoveryPolicy { get }
    var cacheMode: GoogleDocsCandidateCacheMode { get }
    var cachedCandidateValidation:
        GoogleDocsCachedCandidateValidation { get }

    func readPath(
        for purpose: GoogleDocsCandidateReadPurpose
    ) -> GoogleDocsCandidateReadPath
}

enum GoogleDocsProjectionReadMode {
    case projected
    case authoritative
}

enum GoogleDocsInputTrackingValidation {
    case exactProjectedBoundary
    case placementAndDocumentEnd
}

/// Browser-neutral truth strategies. A concrete host selects a complete mode
/// instead of satisfying several independent policy methods with no-ops.
enum GoogleDocsSurfaceTruthMode: Equatable {
    case authoritativeReconciliation
    case selectionAnchoredProjection

    func projectionReadMode(
        for inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsProjectionReadMode {
        switch self {
        case .authoritativeReconciliation:
            return .authoritative
        case .selectionAnchoredProjection:
            return inputBuffer.projectedSelectionProof == nil
                ? .authoritative
                : .projected
        }
    }

    var draftExtractionPolicy: GoogleDocsDraftExtractionPolicy {
        switch self {
        case .authoritativeReconciliation:
            return .equivalentHostTextReconciliation
        case .selectionAnchoredProjection:
            return .exactHostProjection
        }
    }

    var inputTrackingValidation: GoogleDocsInputTrackingValidation {
        switch self {
        case .authoritativeReconciliation:
            return .placementAndDocumentEnd
        case .selectionAnchoredProjection:
            return .exactProjectedBoundary
        }
    }

    func makeSelectionProjectionAnchor(
        reportedSelectedRange: GoogleDocsTextRange,
        rawSemanticSelectedRange: GoogleDocsTextRange,
        userDraft: String,
        draftSource: GoogleDocsDraftSource,
        boundaryKind: GoogleDocsComposeBoundaryKind,
        placement: SuggestionPlacement?,
        terminalMarkerIdentifier: String?
    ) -> GoogleDocsSelectionProjectionAnchor? {
        guard self == .selectionAnchoredProjection,
              draftSource == .verifiedAXDocumentText,
              reportedSelectedRange.length == 0,
              rawSemanticSelectedRange.length == 0,
              boundaryKind.isSupported,
              placement != nil else {
            return nil
        }
        return GoogleDocsSelectionProjectionAnchor(
            semanticEndUTF16Location: userDraft.utf16.count,
            rawAXSemanticEndUTF16Location:
                rawSemanticSelectedRange.location,
            reportedSelectionUTF16Location: reportedSelectedRange.location,
            terminalMarkerIdentifier: terminalMarkerIdentifier
        )
    }
}

enum GoogleDocsInjectionMode: Equatable {
    case unsupported
    case exactHostProjection
}

/// Distinguishes an unattempted host terminal-boundary read from an attempted
/// read that authoritatively found no marker.
enum GoogleDocsTerminalBoundaryAuthorization {
    case unresolved
    case resolved(String?)

    var markerIdentifier: String? {
        guard case .resolved(let identifier) = self else { return nil }
        return identifier
    }

    var isResolved: Bool {
        if case .resolved = self { return true }
        return false
    }
}

struct GoogleDocsTerminalBoundaryProof: Equatable, Sendable {
    let markerIdentifier: String
    let semanticSelectedRange: GoogleDocsTextRange
    let rawDocumentUTF16Length: Int
    let diagnosticFields: [String: String]
}

enum GoogleDocsTerminalBoundaryCacheRecovery: Equatable, Sendable {
    case none
    case invalidateIncompleteOfficeDiscovery
    case invalidateCachedOfficeEditingElement
}

struct GoogleDocsTerminalBoundaryRejection: Equatable, Sendable {
    let diagnosticReason: String
    let isRetryable: Bool
    let cacheRecovery: GoogleDocsTerminalBoundaryCacheRecovery
}

enum GoogleDocsTerminalBoundaryRead: Equatable, Sendable {
    case notPresent
    case proven(GoogleDocsTerminalBoundaryProof)
    case rejected(GoogleDocsTerminalBoundaryRejection)

    var proof: GoogleDocsTerminalBoundaryProof? {
        guard case .proven(let proof) = self else { return nil }
        return proof
    }

    var rejection: GoogleDocsTerminalBoundaryRejection? {
        guard case .rejected(let rejection) = self else { return nil }
        return rejection
    }
}

enum GoogleDocsPlacementDocumentContext {
    case hostDefault
    case verifiedDocument(
        text: String,
        selectedRange: GoogleDocsTextRange,
        terminalMarkerIdentifier: String?
    )
    case unavailable
}

struct GoogleDocsSelectionResolution {
    let reportedSelectedRange: GoogleDocsTextRange
    let semanticSelectedRange: GoogleDocsTextRange
    let rawAXDocumentText: String?
    let terminalBoundaryRead: GoogleDocsTerminalBoundaryRead
    let placementDocumentContext: GoogleDocsPlacementDocumentContext

    var terminalBoundaryProof: GoogleDocsTerminalBoundaryProof? {
        terminalBoundaryRead.proof
    }

    var terminalBoundaryRejection: GoogleDocsTerminalBoundaryRejection? {
        terminalBoundaryRead.rejection
    }
}

protocol GoogleDocsSelectionResolving {
    func resolve<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        reportedSelectedRange: GoogleDocsTextRange,
        reader: Reader
    ) -> GoogleDocsSelectionResolution
}

protocol GoogleDocsBoundaryResolving {
    func resolvesWhitespaceTailAsDocumentEnd(
        rawDocumentText: String,
        selectedRange: GoogleDocsTextRange
    ) -> Bool

    func resolveBoundary(
        textBoundary: GoogleDocsComposeBoundaryKind,
        visualProof: GoogleDocsVisualBoundaryProof?
    ) -> GoogleDocsBoundaryResolution

    func visualBoundaryProof<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        rawAXDocumentText: String,
        placement: SuggestionPlacement?,
        reader: Reader
    ) -> GoogleDocsVisualBoundaryProof?
}

protocol GoogleDocsPlacementReading: AnyObject {
    func read<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        documentText: String?,
        documentSelectedRange: GoogleDocsTextRange?,
        terminalBoundaryAuthorization:
            GoogleDocsTerminalBoundaryAuthorization,
        surfaceID: String,
        reader: Reader
    ) -> GoogleDocsPlacementRead
}

/// Assembly root consumed by the browser-neutral coordinator. Required
/// behaviors are expressed as focused capabilities; optional injection is an
/// explicit mode rather than stub methods on every browser.
protocol GoogleDocsSurfaceHost: AnyObject {
    associatedtype CandidateAccess: GoogleDocsCandidateAccessPlanning
    associatedtype SelectionResolver: GoogleDocsSelectionResolving
    associatedtype BoundaryResolver: GoogleDocsBoundaryResolving
    associatedtype PlacementReader: GoogleDocsPlacementReading

    var browserKind: GoogleDocsBrowserKind { get }
    var candidateAccess: CandidateAccess { get }
    var truthMode: GoogleDocsSurfaceTruthMode { get }
    var selectionResolver: SelectionResolver { get }
    var boundaryResolver: BoundaryResolver { get }
    var placementReader: PlacementReader { get }
    var injectionMode: GoogleDocsInjectionMode { get }
}
