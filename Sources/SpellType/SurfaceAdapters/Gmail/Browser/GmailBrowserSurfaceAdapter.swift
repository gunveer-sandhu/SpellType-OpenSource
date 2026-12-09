import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias GmailBrowserSurfaceContracts = SurfaceContracts<GmailSurfaceProductContract>

@_spi(Validation) public struct GmailBrowserSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: GmailSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState

    public init(
        product: GmailSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
    }
}

@_spi(Validation) public struct GmailBrowserInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

private enum GmailBodyReadScope {
    case fullContext
    case surfaceOnly

    var diagnosticName: String {
        switch self {
        case .fullContext:
            return "fullContext"
        case .surfaceOnly:
            return "surfaceOnly"
        }
    }
}

private struct GmailBodyReadResult {
    let rawBody: String
    let userDraft: String
    let rawPostCaretContext: String
    let postCaretBoundaryRead: GmailPostCaretBoundaryRead
    let source: String
}

private enum GmailPostCaretBoundaryRead {
    case bodyEnd
    case safariTrailingAXWhitespaceArtifact
    case content
    case unresolved

    var requiresChromeDirectChildEvidence: Bool {
        switch self {
        case .bodyEnd:
            return false
        case .safariTrailingAXWhitespaceArtifact,
             .content,
             .unresolved:
            return true
        }
    }
}

private struct GmailBodyReadRejection {
    let reason: String
    let fields: [String: String]

    init(reason: String, fields: [String: String] = [:]) {
        self.reason = reason
        self.fields = fields
    }
}

private enum GmailBodyReadAttempt {
    case success(GmailBodyReadResult)
    case rejected(GmailBodyReadRejection)
}

/// Converts host-owned conversation-boundary proof into a process-local,
/// monotonically advancing revision. Only the revision crosses the surface
/// boundary; the URL-derived proof stays private to the adapter.
private final class GmailSurroundingContextObservationRevisionTracker:
    @unchecked Sendable
{
    private let lock = NSLock()
    private var retainedProof: SurfaceContextContinuityProof?
    private var retainedRevision: UInt64 = 0

    func revision(
        for proof: SurfaceContextContinuityProof?
    ) -> UInt64? {
        guard let proof else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if retainedProof == proof,
           retainedRevision != 0 {
            return retainedRevision
        }
        retainedRevision &+= 1
        if retainedRevision == 0 {
            retainedRevision = 1
        }
        retainedProof = proof
        return retainedRevision
    }
}

private struct GmailRangeTextSample {
    let text: String
    let requestedLength: Int
}

public struct GmailBrowserSurfaceAdapter {
    public let browserKind: GmailBrowserKind
    private let retainedSurfaceHandle:
        ValidatedAXSurfaceCandidateLease<
            GmailBrowserSurfaceSemanticIdentity,
            String
        >
    private let surroundingContextObservationRevisionTracker:
        GmailSurroundingContextObservationRevisionTracker

    public init(browserKind: GmailBrowserKind) {
        self.browserKind = browserKind
        self.retainedSurfaceHandle = ValidatedAXSurfaceCandidateLease()
        self.surroundingContextObservationRevisionTracker =
            GmailSurroundingContextObservationRevisionTracker()
    }

    @_spi(Validation)
    public func retainedSurfaceCandidateLeaseSnapshot()
        -> SurfaceCandidateLeaseValidationSnapshot {
        retainedSurfaceHandle.validationSnapshot
    }

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64
    ) -> GmailBrowserSurfaceContracts? {
        guard let read = liveComposeRead(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            reader: LiveAXReader(),
            bodyReadScope: .fullContext
        ) else {
            return nil
        }
        return contracts(from: read.facts)
    }

    public func surfaceProductContract(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64
    ) -> GmailSurfaceProductContract? {
        surfaceContracts(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId
        )?.product
    }

    public func suggestionSurfaceState(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64
    ) -> SuggestionSurfaceState? {
        guard let read = liveComposeRead(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            reader: LiveAXReader(),
            bodyReadScope: .surfaceOnly
        ) else {
            return nil
        }
        return GmailSuggestionSurfaceStateBuilder.build(from: read.facts)
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        pageURL: String?,
        revisionId: UInt64,
        reader: Reader
    ) -> GmailBrowserSurfaceContracts? {
        guard let facts = facts(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: .fullContext
        ) else {
            return nil
        }
        return contracts(from: facts)
    }

    @_spi(Validation)
    public func surfaceValidationSnapshot<Reader: AXReading>(
        from root: Reader.Element?,
        pageURL: String?,
        revisionId: UInt64,
        reader: Reader
    ) -> GmailBrowserSurfaceValidationSnapshot? {
        guard let facts = facts(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: .fullContext
        ),
            let contracts = contracts(from: facts) else {
            return nil
        }
        return GmailBrowserSurfaceValidationSnapshot(
            product: contracts.product,
            suggestionSurface: contracts.suggestionSurface
        )
    }

    @_spi(Validation)
    public func suggestionSurfaceState<Reader: AXReading>(
        from root: Reader.Element?,
        pageURL: String?,
        revisionId: UInt64,
        reader: Reader
    ) -> SuggestionSurfaceState? {
        guard let facts = facts(
            from: root,
            pageURL: pageURL,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: .surfaceOnly
        ) else {
            return nil
        }
        return GmailSuggestionSurfaceStateBuilder.build(from: facts)
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64
    ) -> GmailBrowserInjectionTarget? {
        let reader = LiveAXReader()
        guard let read = liveComposeRead(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: .surfaceOnly
        ),
              let surface = GmailSuggestionSurfaceStateBuilder.build(
                  from: read.facts
              ) else {
            return nil
        }
        return GmailBrowserInjectionTarget(
            surface: surface,
            element: read.candidate.element
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        pageURL: String?,
        revisionId: UInt64,
        reader: Reader,
        bodyReadScope: GmailBodyReadScope
    ) -> GmailComposeFacts? {
        guard let candidate = GmailFocusedEditableFinder.find(
            in: root,
            browserKind: browserKind,
            pageURL: pageURL,
            reader: reader
        ) else {
            GmailSurfaceDiagnostics.recordExtractionCompleted(
                browser: browserKind.rawValue,
                outcome: "candidateMissing"
            )
            return nil
        }
        return facts(
            from: candidate,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: bodyReadScope
        )
    }

    private func liveComposeRead(
        from root: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        reader: LiveAXReader,
        bodyReadScope: GmailBodyReadScope
    ) -> GmailLiveComposeRead? {
        guard let root else {
            retainedSurfaceHandle.clear()
            GmailSurfaceDiagnostics.recordExtractionCompleted(
                browser: browserKind.rawValue,
                outcome: "candidateMissing"
            )
            return nil
        }
        guard let pageURL =
                BrowserHostURLExtractor
                    .normalizedURLString(
                        pageURL
                    ),
              GmailBrowserURLExtractor
                .isGmailURL(pageURL) else {
            retainedSurfaceHandle.clear()
            GmailSurfaceDiagnostics
                .recordExtractionCompleted(
                    browser:
                        browserKind.rawValue,
                    outcome: "routeProofMissing"
                )
            return nil
        }

        if let retainedCandidate = retainedSurfaceHandle.candidate(
            root: root,
            reader: reader,
            traversalTimeout: GmailExtractionDefaults.axTraversalTimeout,
            windowTimeout: GmailExtractionDefaults.axWindowTimeout,
            focusMatches: GmailBrowserSurfaceLeasePolicy.focusMatches,
            renewCandidate: { element, reader in
                GmailFocusedEditableFinder.candidateFromRetainedElement(
                    element,
                    root: root,
                    pageURL: pageURL,
                    reader: reader
                )
            },
            semanticIdentity: { candidate in
                GmailBrowserSurfaceLeasePolicy.semanticIdentity(
                    candidate,
                    browserKind: browserKind
                )
            }
        ) {
            if let retainedFacts = facts(
                from: retainedCandidate,
                revisionId: revisionId,
                reader: reader,
                bodyReadScope: bodyReadScope
            ),
               retainedSurfaceHandle.validateAndCommit(
                   candidate: retainedCandidate,
                   root: root,
                   reader: reader,
                   traversalTimeout: GmailExtractionDefaults.axTraversalTimeout,
                   windowTimeout: GmailExtractionDefaults.axWindowTimeout,
                   element: { $0.element },
                   focusMatches: GmailBrowserSurfaceLeasePolicy.focusMatches,
                   renewCandidate: { element, reader in
                       GmailFocusedEditableFinder.candidateFromRetainedElement(
                           element,
                           root: root,
                           pageURL: pageURL,
                           reader: reader
                       )
                   },
                   semanticIdentity: { candidate in
                       GmailBrowserSurfaceLeasePolicy.semanticIdentity(
                           candidate,
                           browserKind: browserKind
                       )
                   },
                   expectedSurfaceFingerprint: retainedFacts.surfaceID,
                   surfaceFingerprint: { _, candidate, _ in
                       self.surfaceFingerprint(from: candidate)
                   }
               ) {
                return GmailLiveComposeRead(
                    candidate: retainedCandidate,
                    facts: retainedFacts
                )
            }
            retainedSurfaceHandle.clear()
        }

        guard let candidate = GmailFocusedEditableFinder.find(
            in: root,
            browserKind: browserKind,
            pageURL: pageURL,
            reader: reader
        ) else {
            retainedSurfaceHandle.clear()
            GmailSurfaceDiagnostics.recordExtractionCompleted(
                browser: browserKind.rawValue,
                outcome: "candidateMissing"
            )
            return nil
        }
        guard let facts = facts(
            from: candidate,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: bodyReadScope
        ) else {
            retainedSurfaceHandle.clear()
            return nil
        }
        guard retainedSurfaceHandle.validateAndCommit(
            candidate: candidate,
            root: root,
            reader: reader,
            traversalTimeout: GmailExtractionDefaults.axTraversalTimeout,
            windowTimeout: GmailExtractionDefaults.axWindowTimeout,
            element: { $0.element },
            focusMatches: GmailBrowserSurfaceLeasePolicy.focusMatches,
            renewCandidate: { element, reader in
                GmailFocusedEditableFinder.candidateFromRetainedElement(
                    element,
                    root: root,
                    pageURL: pageURL,
                    reader: reader
                )
            },
            semanticIdentity: { candidate in
                GmailBrowserSurfaceLeasePolicy.semanticIdentity(
                    candidate,
                    browserKind: browserKind
                )
            },
            expectedSurfaceFingerprint: facts.surfaceID,
            surfaceFingerprint: { _, candidate, _ in
                self.surfaceFingerprint(from: candidate)
            }
        ) else {
            return nil
        }
        return GmailLiveComposeRead(
            candidate: candidate,
            facts: facts
        )
    }

    private func facts<Reader: AXReading>(
        from candidate: GmailFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        reader: Reader,
        bodyReadScope: GmailBodyReadScope
    ) -> GmailComposeFacts? {
        guard let selectedRange = selectedTextRange(from: candidate.element, reader: reader),
              selectedRange.length == 0 else {
            GmailSurfaceDiagnostics.recordExtractionCompleted(
                browser: browserKind.rawValue,
                outcome: "selectedRangeMissingOrNonCollapsed"
            )
            return nil
        }

        let bodyRead: GmailBodyReadResult
        switch bodyReadAttempt(
            from: candidate.element,
            selectedRange: selectedRange,
            scope: bodyReadScope,
            reader: reader
        ) {
        case .success(let result):
            bodyRead = result
        case .rejected(let rejection):
            if GmailSurfaceDiagnostics.isEnabled {
                var fields = [
                    "bodyReadScope": bodyReadScope.diagnosticName,
                    "bodyReadRejectionReason": rejection.reason,
                ]
                fields.merge(rejection.fields) { existing, _ in existing }
                GmailSurfaceDiagnostics.recordExtractionCompleted(
                    browser: browserKind.rawValue,
                    outcome: "bodyReadRejected",
                    fields: fields
                )
            }
            return nil
        }

        var chromeDirectChildren:
            GmailComposeStructureExtractor
                .ChromeDirectChildrenRead<
                    Reader.Element
                >?
        var chromeAuthoredStructure:
            GmailComposeStructureExtractor
                .ChromeAuthoredStructureRead<
                    Reader.Element
                >?
        if browserKind == .chrome,
           bodyRead.postCaretBoundaryRead
            .requiresChromeDirectChildEvidence {
            chromeDirectChildren =
                GmailComposeStructureExtractor
                    .chromeDirectChildren(
                        from: candidate.element,
                        reader: reader
                    )
        }
        let structureRead = GmailComposeStructureExtractor.read(
            from: candidate.element,
            browserKind: browserKind,
            selectedRange: selectedRange,
            userDraft: bodyRead.userDraft,
            rawPostCaretContext:
                bodyRead.rawPostCaretContext,
            chromeDirectChildren:
                chromeDirectChildren,
            chromeAuthoredStructure:
                &chromeAuthoredStructure,
            reader: reader
        )
        let draftBoundaryProof = draftBoundaryProof(
            bodyRead: bodyRead,
            structureRead: structureRead
        )
        let placementExtraction = GmailPlacementExtractor.extract(
            from: candidate,
            browserKind: browserKind,
            selectedRange: selectedRange,
            userDraft: bodyRead.userDraft,
            chromeDirectChildren:
                &chromeDirectChildren,
            chromeAuthoredStructure:
                &chromeAuthoredStructure,
            reader: reader
        )
        let placement = placementExtraction?.placement
        let composerPresentation = GmailComposerPresentationResolver.presentation(
            composerDOMClasses: candidate.composerDOMClasses
        )
        let composerStructureRead =
            bodyReadScope == .fullContext
                ? GmailComposerStructureExtractor.read(
                    from: candidate.element,
                    webArea: candidate.webArea,
                    composerPresentation:
                        composerPresentation,
                    reader: reader
                )
                : .unavailable
        let responseModeProof:
            GmailResponseModeProof =
            composerStructureRead.responseModeProof ==
                .forward ||
                structureRead.responseModeProof ==
                .forward
                ? .forward
                : .unknown
        let composerOwnershipProof:
            GmailComposerOwnershipProof =
            composerStructureRead
                .composerOwnershipProof ==
                .unknown &&
                responseModeProof == .forward
                ? .response
                : composerStructureRead
                    .composerOwnershipProof
        let priorContextRead = bodyReadScope == .fullContext
            ? GmailPriorMessageContextExtractor.extract(
                from: candidate,
                browserKind: browserKind,
                composerOwnershipProof:
                    composerOwnershipProof,
                responseModeProof: responseModeProof,
                chromeDirectChildren:
                    chromeDirectChildren,
                reader: reader
            )
            : GmailPriorMessageContextExtractor.Read.notRead(
                continuityProof:
                    GmailPriorMessageContextExtractor.continuityProof(
                        from: candidate
                    )
            )
        let subject = composerStructureRead.subject(
            for: composerOwnershipProof
        )
        let surroundingContextObservationRevision =
            surroundingContextObservationRevisionTracker.revision(
                for: priorContextRead.contextEvidence
                    .readState.continuityProof
            )

        let facts = GmailComposeFacts(
            surfaceID: surfaceFingerprint(from: candidate),
            revisionId: revisionId,
            surroundingContextObservationRevision:
                surroundingContextObservationRevision,
            browserKind: browserKind,
            pageURL: candidate.pageURL,
            role: candidate.role,
            bodyDescription: candidate.bodyDescription,
            windowTitle: candidate.windowTitle,
            webAreaTitle: candidate.webAreaTitle,
            subject: subject,
            rawBody: bodyRead.rawBody,
            userDraft: bodyRead.userDraft,
            rawPostCaretContext: bodyRead.rawPostCaretContext,
            priorMessageContextEvidence:
                priorContextRead.contextEvidence,
            responseModeProof: responseModeProof,
            composerPresentation: composerPresentation,
            composerOwnershipProof:
                composerOwnershipProof,
            composerPresentationProof: GmailComposerPresentationResolver.proofSource(
                composerDOMClasses: candidate.composerDOMClasses
            ),
            selectedRange: selectedRange,
            draftBoundaryProof: draftBoundaryProof,
            placement: placement
        )
        GmailSurfaceDiagnostics.recordExtractionCompleted(
            browser: browserKind.rawValue,
            outcome: "success",
            fields: [
                "bodyReadScope": bodyReadScope.diagnosticName,
                "surfaceID": facts.surfaceID,
                "pageURLLength": String(facts.pageURL.count),
                "subjectLength": String(facts.subject.count),
                "rawBodyLength": String(facts.rawBody.count),
                "userDraftLength": String(facts.userDraft.count),
                "rawPostCaretContextLength": String(facts.rawPostCaretContext.count),
                "priorMessageContextReadState":
                    priorMessageContextReadStateName(
                        facts.priorMessageContextEvidence
                    ),
                "priorMessageEvidenceCount": String(
                    facts.priorMessageContextEvidence.provenValue?.count ?? 0
                ),
                "rawPriorMessageEvidenceLength": String(
                    facts.priorMessageContextEvidence.provenValue?
                        .reduce(0) {
                            $0 + $1.text.count
                        } ?? 0
                ),
                "responseModeProof":
                    facts.responseModeProof.rawValue,
                "draftBoundaryProof":
                    facts.draftBoundaryProof?.rawValue ?? "nil",
                "composerPresentation": facts.composerPresentation.rawValue,
                "composerOwnershipProof":
                    facts.composerOwnershipProof.rawValue,
                "composerPresentationProof": facts.composerPresentationProof,
                "hasPlacement": placement == nil ? "false" : "true",
                "placementSource": placementExtraction?.source ?? "nil",
                "finderStrategy": candidate.finderStrategy,
                "bodyReadSource": bodyRead.source,
                "hasDOMIdentifier": candidate.domIdentifier.isEmpty
                    ? "false"
                    : "true",
            ]
        )
        return facts
    }

    private func draftBoundaryProof(
        bodyRead: GmailBodyReadResult,
        structureRead: GmailComposeStructureExtractor.Read
    ) -> GmailDraftBoundaryProof? {
        if structureRead.provesEmptyDraft {
            return .structurallyEmpty
        }
        if structureRead.selectionMatchesAuthoredBoundary {
            return .chromeDirectChildrenBoundary
        }
        switch bodyRead.postCaretBoundaryRead {
        case .bodyEnd:
            return .bodyValueEnd
        case .safariTrailingAXWhitespaceArtifact:
            return .safariTrailingAXWhitespaceArtifact
        case .content, .unresolved:
            return nil
        }
    }

    private func priorMessageContextReadStateName<
        Value: Equatable & Sendable
    >(
        _ evidence: SurfaceContextEvidence<Value>
    ) -> String {
        switch evidence.readState {
        case .notRead:
            return "notRead"
        case .provenEmpty:
            return "provenEmpty"
        case .proven:
            return "proven"
        case .partial:
            return "partial"
        case .unavailable(let unavailability):
            switch unavailability.reason {
            case .sourceMissing:
                return "unavailable.sourceMissing"
            case .readFailed:
                return "unavailable.readFailed"
            case .unsupportedStructure:
                return "unavailable.unsupportedStructure"
            }
        }
    }

    private func surfaceFingerprint<Element>(
        from candidate: GmailFocusedEditableFinder.FocusedEditableCandidate<Element>
    ) -> String {
        GmailSurfaceIdentity.surfaceID(
            browserKind: browserKind,
            role: candidate.role,
            pageURL: candidate.pageURL,
            windowTitle: candidate.windowTitle,
            windowFrame: candidate.windowFrame,
            composeFrame: candidate.frame,
            domIdentifier: candidate.domIdentifier,
            composerAXIdentity: candidate.composerAXIdentity,
            webAreaAXIdentity: candidate.webAreaAXIdentity,
            windowAXIdentity: candidate.windowAXIdentity
        )
    }

    private func bodyReadAttempt<Reader: AXReading>(
        from element: Reader.Element,
        selectedRange: GmailTextRange,
        scope: GmailBodyReadScope,
        reader: Reader
    ) -> GmailBodyReadAttempt {
        switch scope {
        case .fullContext:
            return fullBodyReadAttempt(
                from: element,
                selectedRange: selectedRange,
                reader: reader,
                source: "fullBody"
            )
        case .surfaceOnly:
            return surfaceOnlyBodyReadAttempt(
                from: element,
                selectedRange: selectedRange,
                reader: reader
            )
        }
    }

    private func fullBodyReadAttempt<Reader: AXReading>(
        from element: Reader.Element,
        selectedRange: GmailTextRange,
        reader: Reader,
        source: String
    ) -> GmailBodyReadAttempt {
        guard let rawBody = reader.stringAttribute(
            kAXValueAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return .rejected(GmailBodyReadRejection(reason: "fullBodyValueMissing"))
        }
        guard let split = GmailComposeBodySplitter.split(
            rawBody: rawBody,
            selectedRange: selectedRange
        ) else {
            return .rejected(GmailBodyReadRejection(
                reason: "fullBodySplitRejected",
                fields: [
                    "rawBodyUTF16Length": String(rawBody.utf16.count),
                    "selectedLocation": String(selectedRange.location),
                ]
            ))
        }
        let postCaretBoundaryRead: GmailPostCaretBoundaryRead
        if split.rawPostCaretContext.isEmpty {
            postCaretBoundaryRead = .bodyEnd
        } else if browserKind == .safari,
                  split.rawPostCaretContext.utf16.count <=
                    GmailExtractionDefaults
                        .trailingAXWhitespaceArtifactMaxLength,
                  GmailAXTextEquivalence.isTrailingAXWhitespaceOnly(
                      split.rawPostCaretContext
                  ) {
            postCaretBoundaryRead =
                .safariTrailingAXWhitespaceArtifact
        } else {
            postCaretBoundaryRead = .content
        }
        return .success(GmailBodyReadResult(
            rawBody: rawBody,
            userDraft: split.userDraft,
            rawPostCaretContext: split.rawPostCaretContext,
            postCaretBoundaryRead: postCaretBoundaryRead,
            source: source
        ))
    }

    private func surfaceOnlyBodyReadAttempt<Reader: AXReading>(
        from element: Reader.Element,
        selectedRange: GmailTextRange,
        reader: Reader
    ) -> GmailBodyReadAttempt {
        guard let rawUserDraft = rangeText(
            from: element,
            range: GmailTextRange(location: 0, length: selectedRange.location),
            reader: reader
        ) else {
            return .rejected(GmailBodyReadRejection(
                reason: "surfacePrefixReadMissing",
                fields: ["selectedLocation": String(selectedRange.location)]
            ))
        }

        let postCaretSample: GmailPostCaretSample
        switch postCaretBoundarySample(
            from: element,
            location: selectedRange.location,
            reader: reader
        ) {
        case .success(let sample):
            postCaretSample = sample
        case .rejected(let rejection):
            return .rejected(rejection)
        }

        switch postCaretSample {
        case .sample(let rawPostCaretContext):
            return .success(GmailBodyReadResult(
                rawBody: "",
                userDraft: rawUserDraft,
                rawPostCaretContext: rawPostCaretContext,
                postCaretBoundaryRead: .content,
                source: "surfacePrefixAndBoundarySample"
            ))
        case .bodyEnd(let source):
            return .success(GmailBodyReadResult(
                rawBody: "",
                userDraft: rawUserDraft,
                rawPostCaretContext: "",
                postCaretBoundaryRead: .bodyEnd,
                source: source
            ))
        case .safariTrailingAXWhitespaceArtifact(let source):
            return .success(GmailBodyReadResult(
                rawBody: "",
                userDraft: rawUserDraft,
                rawPostCaretContext: "",
                postCaretBoundaryRead:
                    .safariTrailingAXWhitespaceArtifact,
                source: source
            ))
        case .unresolvedEmptySample(let source):
            return .success(GmailBodyReadResult(
                rawBody: "",
                userDraft: rawUserDraft,
                rawPostCaretContext: "",
                postCaretBoundaryRead: .unresolved,
                source: source
            ))
        }
    }

    private enum GmailPostCaretSample {
        case sample(String)
        case bodyEnd(source: String)
        case safariTrailingAXWhitespaceArtifact(source: String)
        case unresolvedEmptySample(source: String)
    }

    private enum GmailPostCaretSampleAttempt {
        case success(GmailPostCaretSample)
        case rejected(GmailBodyReadRejection)
    }

    private func postCaretBoundarySample<Reader: AXReading>(
        from element: Reader.Element,
        location: Int,
        reader: Reader
    ) -> GmailPostCaretSampleAttempt {
        guard let textLength = reader.intAttribute(
            kAXNumberOfCharactersAttribute as String,
            from: element,
            timeout: GmailExtractionDefaults.axSurfaceReadTimeout
        ) else {
            guard let sample = largestAvailableText(
                from: element,
                location: location,
                maximumLength: GmailExtractionDefaults.surfaceOnlyPostCaretBoundarySampleMaxLength,
                reader: reader
            ) else {
                return .rejected(GmailBodyReadRejection(
                    reason: "postCaretSampleMissingWithoutTextLength",
                    fields: ["selectedLocation": String(location)]
                ))
            }
            return .success(sample.text.isEmpty
                ? .unresolvedEmptySample(
                    source: "surfacePrefixAtUnknownBodyEnd"
                )
                : .sample(sample.text))
        }
        guard location <= textLength else {
            return .rejected(GmailBodyReadRejection(
                reason: "selectedLocationBeyondTextLength",
                fields: [
                    "selectedLocation": String(location),
                    "textLength": String(textLength),
                ]
            ))
        }
        let remainingLength = textLength - location
        guard remainingLength > 0 else {
            return .success(
                .bodyEnd(source: "surfacePrefixAtBodyEnd")
            )
        }
        guard let sample = largestAvailableText(
            from: element,
            location: location,
            maximumLength: min(
                remainingLength,
                GmailExtractionDefaults.surfaceOnlyPostCaretBoundarySampleMaxLength
            ),
            reader: reader
        ) else {
            if let fallback = trailingAXWhitespaceFallback(
                from: element,
                location: location,
                textLength: textLength,
                remainingLength: remainingLength,
                reader: reader
            ) {
                return .success(fallback)
            }
            return .rejected(GmailBodyReadRejection(
                reason: "postCaretSampleMissing",
                fields: [
                    "remainingLength": String(remainingLength),
                    "selectedLocation": String(location),
                    "textLength": String(textLength),
                ]
            ))
        }
        if sample.text.isEmpty {
            if let fallback = trailingAXWhitespaceFallback(
                from: element,
                location: location,
                textLength: textLength,
                remainingLength: remainingLength,
                reader: reader
            ) {
                return .success(fallback)
            }
            return .rejected(GmailBodyReadRejection(
                reason: "postCaretSampleEmpty",
                fields: [
                    "remainingLength": String(remainingLength),
                    "requestedLength": String(sample.requestedLength),
                ]
            ))
        }
        if sample.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           sample.requestedLength < remainingLength {
            if let fallback = trailingAXWhitespaceFallback(
                from: element,
                location: location,
                textLength: textLength,
                remainingLength: remainingLength,
                reader: reader
            ) {
                return .success(fallback)
            }
            return .rejected(GmailBodyReadRejection(
                reason: "postCaretWhitespaceSamplePartial",
                fields: [
                    "remainingLength": String(remainingLength),
                    "requestedLength": String(sample.requestedLength),
                ]
            ))
        }
        return .success(.sample(sample.text))
    }

    private func trailingAXWhitespaceFallback<Reader: AXReading>(
        from element: Reader.Element,
        location: Int,
        textLength: Int,
        remainingLength: Int,
        reader: Reader
    ) -> GmailPostCaretSample? {
        guard browserKind == .safari,
              remainingLength <= GmailExtractionDefaults.trailingAXWhitespaceArtifactMaxLength,
              let rawBody = reader.stringAttribute(
                  kAXValueAttribute,
                  from: element,
                  timeout: GmailExtractionDefaults.axSurfaceReadTimeout
              ) else {
            return nil
        }
        let nsBody = rawBody as NSString
        guard nsBody.length == textLength,
              location >= 0,
              location <= nsBody.length,
              remainingLength <= nsBody.length - location else {
            return nil
        }
        let suffix = nsBody.substring(with: NSRange(location: location, length: remainingLength))
        guard GmailAXTextEquivalence.isTrailingAXWhitespaceOnly(suffix) else {
            return nil
        }
        return .safariTrailingAXWhitespaceArtifact(
            source:
                "surfacePrefixAtSafariTrailingAXWhitespaceArtifact"
        )
    }

    private func largestAvailableText<Reader: AXReading>(
        from element: Reader.Element,
        location: Int,
        maximumLength: Int,
        reader: Reader
    ) -> GmailRangeTextSample? {
        guard maximumLength > 0 else {
            return GmailRangeTextSample(text: "", requestedLength: 0)
        }
        let candidateLengths = postCaretSampleLengths(upTo: maximumLength)
        for length in candidateLengths {
            if let sample = rangeText(
                from: element,
                range: GmailTextRange(location: location, length: length),
                reader: reader
            ) {
                return GmailRangeTextSample(
                    text: sample,
                    requestedLength: length
                )
            }
        }
        return nil
    }

    private func postCaretSampleLengths(upTo maximumLength: Int) -> [Int] {
        let preferred = [
            maximumLength,
            96,
            64,
            48,
            32,
        ]
        var seen = Set<Int>()
        let denseShortFallback = Array(stride(from: min(maximumLength, 32), through: 1, by: -1))
        return (preferred + denseShortFallback).compactMap { length in
            guard length > 0,
                  length <= maximumLength,
                  seen.insert(length).inserted else {
                return nil
            }
            return length
        }
    }

    private func rangeText<Reader: AXReading>(
        from element: Reader.Element,
        range: GmailTextRange,
        reader: Reader
    ) -> String? {
        guard range.location >= 0,
              range.length >= 0 else {
            return nil
        }
        guard range.length > 0 else { return "" }
        return reader.stringForTextRange(
            CFRange(location: range.location, length: range.length),
            from: element,
            timeout: GmailExtractionDefaults.axSurfaceReadTimeout
        )
    }

    private func contracts(from facts: GmailComposeFacts) -> GmailBrowserSurfaceContracts? {
        guard let product = GmailSurfaceProductContractBuilder.build(from: facts),
              let suggestionSurface = GmailSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return GmailBrowserSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> GmailTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return GmailTextRange(
            location: range.location,
            length: range.length
        )
    }
}

private struct GmailLiveComposeRead {
    let candidate: GmailFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>
    let facts: GmailComposeFacts
}

private struct GmailBrowserSurfaceSemanticIdentity: Equatable {
    enum StableKey: Equatable {
        case dom(
            identifier: String,
            composerAXIdentity: String,
            webAreaAXIdentity: String,
            windowAXIdentity: String
        )
        case ax(
            composerAXIdentity: String,
            webAreaAXIdentity: String,
            windowAXIdentity: String
        )
    }

    let browserKind: GmailBrowserKind
    let role: String
    let pageURL: String
    let stableKey: StableKey
}

private enum GmailBrowserSurfaceLeasePolicy {
    static func focusMatches(
        root _: AXUIElement,
        element: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) == true
    }

    static func semanticIdentity(
        _ candidate: GmailFocusedEditableFinder
            .FocusedEditableCandidate<AXUIElement>,
        browserKind: GmailBrowserKind
    ) -> GmailBrowserSurfaceSemanticIdentity? {
        let role = normalized(candidate.role)
        let pageURL = normalizedURL(candidate.pageURL)
        guard !role.isEmpty,
              GmailBrowserURLExtractor.isGmailURL(pageURL) else {
            return nil
        }

        let domIdentifier = normalized(candidate.domIdentifier)
        let composerAXIdentity = normalized(candidate.composerAXIdentity)
        let webAreaAXIdentity = normalized(candidate.webAreaAXIdentity)
        let windowAXIdentity = normalized(candidate.windowAXIdentity)
        let stableKey: GmailBrowserSurfaceSemanticIdentity.StableKey
        if !domIdentifier.isEmpty,
           domIdentifier != "undefined" {
            stableKey = .dom(
                identifier: domIdentifier,
                composerAXIdentity: composerAXIdentity,
                webAreaAXIdentity: webAreaAXIdentity,
                windowAXIdentity: windowAXIdentity
            )
        } else if !composerAXIdentity.isEmpty ||
                    !webAreaAXIdentity.isEmpty ||
                    !windowAXIdentity.isEmpty {
            stableKey = .ax(
                composerAXIdentity: composerAXIdentity,
                webAreaAXIdentity: webAreaAXIdentity,
                windowAXIdentity: windowAXIdentity
            )
        } else {
            return nil
        }

        return GmailBrowserSurfaceSemanticIdentity(
            browserKind: browserKind,
            role: role,
            pageURL: pageURL,
            stableKey: stableKey
        )
    }

    private static func normalizedURL(_ value: String) -> String {
        normalized(value).components(separatedBy: "?compose=").first ?? ""
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@_spi(Validation)
public enum GmailSurfaceIdentity {
    public static func surfaceID(
        browserKind: GmailBrowserKind,
        role: String,
        pageURL: String,
        windowTitle: String,
        windowFrame: CGRect?,
        composeFrame: CGRect,
        domIdentifier: String = "",
        composerAXIdentity: String = "",
        webAreaAXIdentity: String = "",
        windowAXIdentity: String = ""
    ) -> String {
        let normalizedDOMIdentifier = domIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stableAXIdentities = [
            composerAXIdentity,
            webAreaAXIdentity,
            windowAXIdentity,
        ].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let components: [String]
        if !normalizedDOMIdentifier.isEmpty,
           normalizedDOMIdentifier != "undefined" {
            // Encyclopedia captures prove Gmail's body DOM identifier remains
            // stable while one composer grows, wraps, and moves, and differs
            // across distinct compose/reply/forward surfaces.
            components = [
                "dom",
                browserKind.rawValue,
                role,
                normalizedURLComponent(pageURL),
                normalizedDOMIdentifier,
                stableAXIdentities[0],
                stableAXIdentities[1],
                stableAXIdentities[2],
            ]
        } else if stableAXIdentities.contains(where: { !$0.isEmpty }) {
            // The selected composer, its owning web area, and its window are
            // stable host identities. Unlike draft text and compose geometry,
            // they do not churn as the body grows or wraps.
            components = [
                "ax",
                browserKind.rawValue,
                role,
                normalizedURLComponent(pageURL),
                stableAXIdentities[0],
                stableAXIdentities[1],
                stableAXIdentities[2],
            ]
        } else {
            // Geometry is volatile placement truth. Retain only coarse buckets
            // as the last-resort discriminator when the host omits DOM identity.
            components = [
                "coarseGeometryFallback",
                browserKind.rawValue,
                role,
                normalizedURLComponent(pageURL),
                windowFrameComponent(windowFrame),
                composeFrameComponent(composeFrame),
            ]
        }
        _ = windowTitle
        return "gmail:\(stableHash(components.joined(separator: "\u{1f}")))"
    }

    private static func normalizedURLComponent(_ url: String) -> String {
        url.components(separatedBy: "?compose=").first ?? url
    }

    private static func windowFrameComponent(_ frame: CGRect?) -> String {
        guard let frame else { return "" }
        return [
            frame.origin.x,
            frame.origin.y,
            frame.size.width,
        ]
        .map(coarseGeometryComponent)
        .joined(separator: ",")
    }

    private static func composeFrameComponent(_ frame: CGRect) -> String {
        [
            frame.origin.x,
            frame.origin.y,
            frame.size.width,
        ]
        .map(coarseGeometryComponent)
        .joined(separator: ",")
    }

    private static func coarseGeometryComponent(_ value: CGFloat) -> String {
        String(Int((value / 96).rounded()))
    }

    private static func stableHash(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
