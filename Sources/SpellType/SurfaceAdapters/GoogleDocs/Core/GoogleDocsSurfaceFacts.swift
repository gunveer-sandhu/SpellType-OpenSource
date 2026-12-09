import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

/// Browser-neutral facts assembled from one verified Google Docs surface read.
struct GoogleDocsComposeFacts: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let browserKind: GoogleDocsBrowserKind
    let pageURL: String
    let role: String
    let domIdentifier: String
    let description: String
    let windowTitle: String
    let webAreaTitle: String
    let composeFrame: CGRect
    let reportedSelectedRange: GoogleDocsTextRange
    let selectedRange: GoogleDocsTextRange
    let terminalBoundaryRejection:
        GoogleDocsTerminalBoundaryRejection?
    let selectionProjectionAnchor: GoogleDocsSelectionProjectionAnchor?
    let accessibilityProof: GoogleDocsAccessibilityProof
    let rawAXDocumentText: String
    let isAuthoritativelyEmptyDocument: Bool
    let currentnessAXDocumentText: String
    let documentTextSource: GoogleDocsDocumentTextSource
    let documentTextAreaLength: Int
    let staticFragmentTextLength: Int
    let staticFragmentCount: Int
    let inputBuffer: String
    let inputBufferBaseDraft: String?
    let verifiedProjectionBaseDraft: String?
    let userDraft: String
    let draftSource: GoogleDocsDraftSource
    let boundaryKind: GoogleDocsComposeBoundaryKind
    let visualBoundaryProof: GoogleDocsVisualBoundaryProof?
    let placementReadiness: SuggestionPlacementReadiness
    let invalidatesStructuralCandidate: Bool
    let placementSource: String
    let placementFontSizeSource: String

    var placement: SuggestionPlacement? {
        placementReadiness.placement
    }
}

enum GoogleDocsComposeBoundaryKind: String, Equatable, Sendable {
    case hardTextEnd
    case visualLineEnd
    case inputBufferFallback
    case invalidSelection
    case unreadableDocumentText
    case midLine

    var isSupported: Bool {
        switch self {
        case .hardTextEnd, .inputBufferFallback:
            return true
        case .visualLineEnd, .invalidSelection, .unreadableDocumentText, .midLine:
            return false
        }
    }
}

struct GoogleDocsVisualBoundaryProof: Equatable {
    let boundaryKind: GoogleDocsComposeBoundaryKind?
    let reason: String
    let nextRange: GoogleDocsTextRange?
    let nextTextRect: CGRect?
    let nextTextBoundsSource: String?
    let caretRect: CGRect?
    let verticalDelta: CGFloat?
    let horizontalDelta: CGFloat?
}

struct GoogleDocsTextRange: Equatable, Sendable {
    let location: Int
    let length: Int
}

public struct GoogleDocsInputBufferTrackingProof: Equatable, Sendable {
    public let surfaceID: String

    public init(surfaceID: String) {
        self.surfaceID = surfaceID
    }
}

/// Controls whether one authoritative read may perform structural AX
/// discovery or must remain on the already-proved cached structure.
public enum GoogleDocsSurfaceReadIntent: Equatable, Sendable {
    case cachedStructureOnly
    case allowStructuralDiscovery
}

public struct GoogleDocsScopedInputBuffer: Equatable, Sendable {
    public static let empty = GoogleDocsScopedInputBuffer(text: "", surfaceID: nil)

    public let text: String
    public let surfaceID: String?
    public let baseDraft: String?
    public let isAppendOnlySinceBaseDraft: Bool
    public let truthScopeID: String?
    public let mutationFence: UInt64?
    public let expectedDocumentID: String?
    public let expectedDocumentTabID: String?
    public let processIdentifier: pid_t?
    public let hostTextMutationGenerationAtReadStart: UInt64?
    public let hostDeliveryGenerationAtReadStart: UInt64?
    public let runtimeResolutionGenerationAtReadStart: UInt64?
    public let journaledHostTextMutationGeneration: UInt64?
    public let baselineCaptureGenerationFence: UInt64?
    public let baselineRuntimeResolutionFence: UInt64?
    public let hostSettledMutationFence: UInt64?
    public let projectedSelectionProof: GoogleDocsProjectedSelectionProof?
    /// Accepted text posted through a browser-specific injection path remains
    /// locally authoritative until AX represents the exact projection or the
    /// output path explicitly reports that the injection failed.
    public let pendingInjectedTextCount: Int
    /// A host-consumption proof can establish that the posted command was
    /// consumed without proving that AX has caught up. These segments still
    /// protect the local projection.
    public let hostConsumedInjectedTextCount: Int
    public let surfaceReadIntent: GoogleDocsSurfaceReadIntent

    public init(
        text: String,
        surfaceID: String? = nil,
        baseDraft: String? = nil,
        isAppendOnlySinceBaseDraft: Bool = false,
        truthScopeID: String? = nil,
        mutationFence: UInt64? = nil,
        expectedDocumentID: String? = nil,
        expectedDocumentTabID: String? = nil,
        processIdentifier: pid_t? = nil,
        hostTextMutationGenerationAtReadStart: UInt64? = nil,
        hostDeliveryGenerationAtReadStart: UInt64? = nil,
        runtimeResolutionGenerationAtReadStart: UInt64? = nil,
        journaledHostTextMutationGeneration: UInt64? = nil,
        baselineCaptureGenerationFence: UInt64? = nil,
        baselineRuntimeResolutionFence: UInt64? = nil,
        hostSettledMutationFence: UInt64? = nil,
        projectedSelectionProof: GoogleDocsProjectedSelectionProof? = nil,
        pendingInjectedTextCount: Int = 0,
        hostConsumedInjectedTextCount: Int = 0,
        surfaceReadIntent: GoogleDocsSurfaceReadIntent = .cachedStructureOnly
    ) {
        self.text = text
        self.surfaceID = surfaceID
        self.baseDraft = baseDraft
        self.isAppendOnlySinceBaseDraft = isAppendOnlySinceBaseDraft
        self.truthScopeID = truthScopeID
        self.mutationFence = mutationFence
        self.expectedDocumentID = expectedDocumentID
        self.expectedDocumentTabID = expectedDocumentTabID
        self.processIdentifier = processIdentifier
        self.hostTextMutationGenerationAtReadStart = hostTextMutationGenerationAtReadStart
        self.hostDeliveryGenerationAtReadStart =
            hostDeliveryGenerationAtReadStart
        self.runtimeResolutionGenerationAtReadStart =
            runtimeResolutionGenerationAtReadStart
        self.journaledHostTextMutationGeneration = journaledHostTextMutationGeneration
        self.baselineCaptureGenerationFence =
            baselineCaptureGenerationFence
        self.baselineRuntimeResolutionFence =
            baselineRuntimeResolutionFence
        self.hostSettledMutationFence = hostSettledMutationFence
        self.projectedSelectionProof = projectedSelectionProof
        self.pendingInjectedTextCount = max(0, pendingInjectedTextCount)
        self.hostConsumedInjectedTextCount = max(
            0,
            min(hostConsumedInjectedTextCount, self.pendingInjectedTextCount)
        )
        self.surfaceReadIntent = surfaceReadIntent
    }

    public var isRouteScopedProvisional: Bool {
        truthScopeID != nil && surfaceID == nil
    }

    public var mustRetainInjectedTextProjection: Bool {
        pendingInjectedTextCount > 0
    }
}

/// Exact relationship observed by one verified AX read between Google Docs'
/// raw host selection and the normalized draft end used by SpellType. Local
/// projection advances both positions by the same UTF-16 delta without
/// replacing this proof with a tolerance.
public struct GoogleDocsSelectionProjectionAnchor: Equatable, Sendable {
    /// Normalized SpellType draft end used to project local typing deltas.
    public let semanticEndUTF16Location: Int
    /// Raw host AX boundary used to revalidate the terminal marker. This can
    /// differ from the normalized draft end when Docs exposes U+200B/U+FEFF.
    public let rawAXSemanticEndUTF16Location: Int
    public let reportedSelectionUTF16Location: Int
    /// The terminal Docs marker is host-owned and may authorize a raw semantic
    /// end only after a structural baseline read proved its separate AX group.
    /// Projected reads carry that exact identity instead of re-authorizing an
    /// arbitrary trailing UUID from raw text alone.
    public let terminalMarkerIdentifier: String?

    public init?(
        semanticEndUTF16Location: Int,
        rawAXSemanticEndUTF16Location: Int? = nil,
        reportedSelectionUTF16Location: Int
    ) {
        self.init(
            semanticEndUTF16Location: semanticEndUTF16Location,
            rawAXSemanticEndUTF16Location: rawAXSemanticEndUTF16Location,
            reportedSelectionUTF16Location: reportedSelectionUTF16Location,
            terminalMarkerIdentifier: nil
        )
    }

    /// Marker-bearing anchors are created only inside SurfaceAdapters after the
    /// structural terminal read has proved host ownership. External callers may
    /// project literal raw ends, but cannot mint marker authorization from a
    /// UUID-shaped user string.
    init?(
        semanticEndUTF16Location: Int,
        rawAXSemanticEndUTF16Location: Int? = nil,
        reportedSelectionUTF16Location: Int,
        terminalMarkerIdentifier: String?
    ) {
        let rawAXSemanticEndUTF16Location =
            rawAXSemanticEndUTF16Location ?? semanticEndUTF16Location
        guard semanticEndUTF16Location >= 0,
              rawAXSemanticEndUTF16Location >=
                semanticEndUTF16Location,
              reportedSelectionUTF16Location >= 0,
              terminalMarkerIdentifier.map({
                UUID(uuidString: $0) != nil
              }) ?? true else {
            return nil
        }
        self.semanticEndUTF16Location = semanticEndUTF16Location
        self.rawAXSemanticEndUTF16Location =
            rawAXSemanticEndUTF16Location
        self.reportedSelectionUTF16Location = reportedSelectionUTF16Location
        self.terminalMarkerIdentifier = terminalMarkerIdentifier
    }

    public func expectedReportedSelectionLocation(
        forSemanticEndUTF16Location semanticEnd: Int
    ) -> Int? {
        guard semanticEnd >= 0 else { return nil }
        let (delta, deltaOverflow) = semanticEnd.subtractingReportingOverflow(
            semanticEndUTF16Location
        )
        guard !deltaOverflow else { return nil }
        let (expected, expectedOverflow) = reportedSelectionUTF16Location
            .addingReportingOverflow(delta)
        guard !expectedOverflow, expected >= 0 else { return nil }
        return expected
    }

    public func expectedRawAXSemanticEndLocation(
        forSemanticEndUTF16Location semanticEnd: Int
    ) -> Int? {
        guard semanticEnd >= 0 else { return nil }
        let (delta, deltaOverflow) = semanticEnd.subtractingReportingOverflow(
            semanticEndUTF16Location
        )
        guard !deltaOverflow else { return nil }
        let (expected, expectedOverflow) = rawAXSemanticEndUTF16Location
            .addingReportingOverflow(delta)
        guard !expectedOverflow, expected >= 0 else { return nil }
        return expected
    }
}

/// Snapshot-level expectation projected through the exact mutation fence. The
/// fast path compares both raw-host and normalized-draft positions exactly.
public struct GoogleDocsProjectedSelectionProof: Equatable, Sendable {
    public let surfaceID: String
    public let expectedSemanticEndUTF16Location: Int
    public let expectedRawAXSemanticEndUTF16Location: Int
    public let expectedReportedSelectionUTF16Location: Int
    public let terminalMarkerIdentifier: String?

    public init?(
        surfaceID: String,
        expectedSemanticEndUTF16Location: Int,
        expectedRawAXSemanticEndUTF16Location: Int? = nil,
        expectedReportedSelectionUTF16Location: Int
    ) {
        self.init(
            surfaceID: surfaceID,
            expectedSemanticEndUTF16Location:
                expectedSemanticEndUTF16Location,
            expectedRawAXSemanticEndUTF16Location:
                expectedRawAXSemanticEndUTF16Location,
            expectedReportedSelectionUTF16Location:
                expectedReportedSelectionUTF16Location,
            terminalMarkerIdentifier: nil
        )
    }

    /// As with the baseline anchor, a marker-bearing projected proof is an
    /// internal capability derived from the verified draft-truth session.
    init?(
        surfaceID: String,
        expectedSemanticEndUTF16Location: Int,
        expectedRawAXSemanticEndUTF16Location: Int? = nil,
        expectedReportedSelectionUTF16Location: Int,
        terminalMarkerIdentifier: String?
    ) {
        let expectedRawAXSemanticEndUTF16Location =
            expectedRawAXSemanticEndUTF16Location ??
            expectedSemanticEndUTF16Location
        guard !surfaceID.isEmpty,
              expectedSemanticEndUTF16Location >= 0,
              expectedRawAXSemanticEndUTF16Location >=
                expectedSemanticEndUTF16Location,
              expectedReportedSelectionUTF16Location >= 0,
              terminalMarkerIdentifier.map({
                UUID(uuidString: $0) != nil
              }) ?? true else {
            return nil
        }
        self.surfaceID = surfaceID
        self.expectedSemanticEndUTF16Location = expectedSemanticEndUTF16Location
        self.expectedRawAXSemanticEndUTF16Location =
            expectedRawAXSemanticEndUTF16Location
        self.expectedReportedSelectionUTF16Location = expectedReportedSelectionUTF16Location
        self.terminalMarkerIdentifier = terminalMarkerIdentifier
    }
}

@_spi(Validation) public struct GoogleDocsAccessibilityProof: Equatable, Sendable {
    public let browserKind: GoogleDocsBrowserKind
    public let hasBrailleOffsetCalculator: Bool
    public let hasAriaSpeakable: Bool
    public let hasRequiredEditorAccessibility: Bool

    public init(
        browserKind: GoogleDocsBrowserKind,
        hasBrailleOffsetCalculator: Bool,
        hasAriaSpeakable: Bool,
        hasRequiredEditorAccessibility: Bool
    ) {
        self.browserKind = browserKind
        self.hasBrailleOffsetCalculator = hasBrailleOffsetCalculator
        self.hasAriaSpeakable = hasAriaSpeakable
        self.hasRequiredEditorAccessibility =
            hasRequiredEditorAccessibility
    }
}

public struct GoogleDocsAccessibilityReadiness: Equatable, Sendable {
    public let hasFocusedBody: Bool
    public let hasCollapsedSelection: Bool
    public let hasReadableDocumentText: Bool
    public let hasPlacement: Bool
    public let hasBrailleSupport: Bool
    public let isAtSupportedDocumentEnd: Bool
    public let surfaceID: String?
    public let missingReasons: [String]

    public init(
        hasFocusedBody: Bool,
        hasCollapsedSelection: Bool,
        hasReadableDocumentText: Bool,
        hasPlacement: Bool,
        hasBrailleSupport: Bool,
        isAtSupportedDocumentEnd: Bool,
        surfaceID: String?,
        missingReasons: [String]
    ) {
        self.hasFocusedBody = hasFocusedBody
        self.hasCollapsedSelection = hasCollapsedSelection
        self.hasReadableDocumentText = hasReadableDocumentText
        self.hasPlacement = hasPlacement
        self.hasBrailleSupport = hasBrailleSupport
        self.isAtSupportedDocumentEnd = isAtSupportedDocumentEnd
        self.surfaceID = surfaceID
        self.missingReasons = missingReasons
    }

    public var isReadyForContracts: Bool {
        hasFocusedBody &&
            hasCollapsedSelection &&
            hasReadableDocumentText &&
            hasPlacement &&
            hasBrailleSupport &&
            isAtSupportedDocumentEnd
    }

    public var hasRequiredAccessibilitySupport: Bool {
        hasFocusedBody &&
            hasBrailleSupport
    }

    public var shouldAttemptScreenReaderEnablement: Bool {
        hasFocusedBody &&
            hasCollapsedSelection &&
            !hasReadableDocumentText &&
            !hasBrailleSupport
    }

    public var shouldAttemptBrailleEnablement: Bool {
        hasFocusedBody &&
            hasCollapsedSelection &&
            hasReadableDocumentText &&
            hasPlacement &&
            !hasBrailleSupport
    }

    public static let missingFocusedBody = GoogleDocsAccessibilityReadiness(
        hasFocusedBody: false,
        hasCollapsedSelection: false,
        hasReadableDocumentText: false,
        hasPlacement: false,
        hasBrailleSupport: false,
        isAtSupportedDocumentEnd: false,
        surfaceID: nil,
        missingReasons: ["focusedDocsBody"]
    )
}
