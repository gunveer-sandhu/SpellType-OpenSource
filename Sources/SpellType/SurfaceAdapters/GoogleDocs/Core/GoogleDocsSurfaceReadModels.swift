import CoreGraphics
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias GoogleDocsSurfaceContracts =
    SurfaceContracts<GoogleDocsSurfaceProductContract>

public struct GoogleDocsDraftObservation: Equatable, Sendable {
    public let draftSource: GoogleDocsDraftSource
    public let selectionProjectionAnchor: GoogleDocsSelectionProjectionAnchor?

    public init(
        draftSource: GoogleDocsDraftSource,
        selectionProjectionAnchor: GoogleDocsSelectionProjectionAnchor? = nil
    ) {
        self.draftSource = draftSource
        self.selectionProjectionAnchor = selectionProjectionAnchor
    }
}

public struct GoogleDocsSurfaceContractsRead: Equatable, Sendable {
    public let contracts: GoogleDocsSurfaceContracts
    public let observation: GoogleDocsDraftObservation

    public init(
        contracts: GoogleDocsSurfaceContracts,
        observation: GoogleDocsDraftObservation
    ) {
        self.contracts = contracts
        self.observation = observation
    }
}

public enum GoogleDocsSurfaceContractsReadAttempt: Sendable {
    case available(GoogleDocsSurfaceContractsRead)
    case retryableUnavailable(reason: String)
    case definitiveUnavailable(reason: String)

    var read: GoogleDocsSurfaceContractsRead? {
        guard case .available(let read) = self else { return nil }
        return read
    }
}

public struct GoogleDocsSuggestionSurfaceRead: Equatable, Sendable {
    public let surface: SuggestionSurfaceState
    public let observation: GoogleDocsDraftObservation

    public var draftSource: GoogleDocsDraftSource {
        observation.draftSource
    }

    public init(
        surface: SuggestionSurfaceState,
        draftSource: GoogleDocsDraftSource,
        selectionProjectionAnchor: GoogleDocsSelectionProjectionAnchor? = nil
    ) {
        self.surface = surface
        self.observation = GoogleDocsDraftObservation(
            draftSource: draftSource,
            selectionProjectionAnchor: selectionProjectionAnchor
        )
    }
}

struct GoogleDocsProjectedProofRenewalEvidence: Sendable {
    let trigger: String
    let reportedSelectedRange: GoogleDocsTextRange
    let expectedReportedSelectionUTF16Location: Int
    let expectedSemanticEndUTF16Location: Int
    let authoritativeReadOutcome: String
    let exactDraftMatch: Bool?
}

enum GoogleDocsProjectedProofRenewalAttempt: Sendable {
    case notApplicable
    case rejected(GoogleDocsProjectedProofRenewalEvidence)
    case cancelled(
        GoogleDocsProjectedProofRenewalEvidence,
        reason: GoogleDocsProjectedProofRenewalCancellationReason
    )
    case available(
        GoogleDocsSuggestionSurfaceRead,
        GoogleDocsProjectedProofRenewalEvidence
    )

    var evidence: GoogleDocsProjectedProofRenewalEvidence? {
        switch self {
        case .notApplicable:
            return nil
        case .rejected(let evidence),
             .cancelled(let evidence, _),
             .available(_, let evidence):
            return evidence
        }
    }
}

enum GoogleDocsProjectedProofRenewalCancellationReason:
    String, Sendable {
    case physicalInputFenceAdvanced
    case textMutationFenceAdvanced
}

public struct GoogleDocsPlacementProof: Equatable, Sendable {
    public let surfaceID: String
    public let placement: SuggestionPlacement

    public init(
        surfaceID: String,
        placement: SuggestionPlacement
    ) {
        self.surfaceID = surfaceID
        self.placement = placement
    }
}

@_spi(Validation)
public struct GoogleDocsSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: GoogleDocsSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState
    public let role: String
    public let domIdentifier: String
    public let description: String
    public let windowTitle: String
    public let webAreaTitle: String
    public let accessibilityProof: GoogleDocsAccessibilityProof
    public let rawAXDocumentText: String
    public let inputBuffer: String
    public let placementSource: String
    public let placementFontSizeSource: String

    public init(
        product: GoogleDocsSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState,
        role: String,
        domIdentifier: String,
        description: String,
        windowTitle: String,
        webAreaTitle: String,
        accessibilityProof: GoogleDocsAccessibilityProof,
        rawAXDocumentText: String,
        inputBuffer: String,
        placementSource: String,
        placementFontSizeSource: String
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
        self.role = role
        self.domIdentifier = domIdentifier
        self.description = description
        self.windowTitle = windowTitle
        self.webAreaTitle = webAreaTitle
        self.accessibilityProof = accessibilityProof
        self.rawAXDocumentText = rawAXDocumentText
        self.inputBuffer = inputBuffer
        self.placementSource = placementSource
        self.placementFontSizeSource = placementFontSizeSource
    }
}

@_spi(Validation)
public struct GoogleDocsVisualBoundaryValidationSnapshot:
    Equatable, Sendable {
    public let resolvedBoundaryKind: String
    public let boundaryKind: String?
    public let reason: String
    public let nextTextBoundsSource: String?
    public let nextTextRect: CGRect?
    public let verticalDelta: CGFloat?
    public let horizontalDelta: CGFloat?

    public init(
        resolvedBoundaryKind: String,
        boundaryKind: String?,
        reason: String,
        nextTextBoundsSource: String?,
        nextTextRect: CGRect?,
        verticalDelta: CGFloat?,
        horizontalDelta: CGFloat?
    ) {
        self.resolvedBoundaryKind = resolvedBoundaryKind
        self.boundaryKind = boundaryKind
        self.reason = reason
        self.nextTextBoundsSource = nextTextBoundsSource
        self.nextTextRect = nextTextRect
        self.verticalDelta = verticalDelta
        self.horizontalDelta = horizontalDelta
    }
}

struct GoogleDocsBoundaryResolution {
    let boundaryKind: GoogleDocsComposeBoundaryKind
    let visualProof: GoogleDocsVisualBoundaryProof?
}

enum GoogleDocsPlacementRead {
    case ready(GoogleDocsPlacementExtraction)
    case retryableUnavailable(invalidatesStructuralCandidate: Bool)
    case definitiveUnavailable(invalidatesStructuralCandidate: Bool)

    var extraction: GoogleDocsPlacementExtraction? {
        guard case .ready(let extraction) = self else { return nil }
        return extraction
    }

    var readiness: SuggestionPlacementReadiness {
        switch self {
        case .ready(let extraction):
            return .ready(extraction.placement)
        case .retryableUnavailable:
            return .retryableUnavailable
        case .definitiveUnavailable:
            return .definitiveUnavailable
        }
    }

    var invalidatesStructuralCandidate: Bool {
        switch self {
        case .ready:
            return false
        case .retryableUnavailable(let invalidatesStructuralCandidate),
             .definitiveUnavailable(let invalidatesStructuralCandidate):
            return invalidatesStructuralCandidate
        }
    }
}
