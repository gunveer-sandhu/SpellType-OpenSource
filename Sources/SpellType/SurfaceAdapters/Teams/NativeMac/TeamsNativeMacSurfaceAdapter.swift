import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias TeamsNativeMacSurfaceContracts = SurfaceContracts<TeamsSurfaceProductContract>

@_spi(Validation) public struct TeamsNativeMacSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: TeamsSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState
    public let contextText: [TeamsNativeMacContextTextBlockEvidence]

    public init(
        product: TeamsSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState,
        contextText: [TeamsNativeMacContextTextBlockEvidence]
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
        self.contextText = contextText
    }
}

@_spi(Validation) public struct TeamsNativeMacContextTextBlockEvidence: Equatable, Sendable {
    public let kind: TeamsTranscriptMessageKind
    public let rawAuthorFragments: [String]
    public let rawContentFragments: [String]
    public let frame: CGRect?
    public let proximityRank: Int

    public init(
        kind: TeamsTranscriptMessageKind,
        rawAuthorFragments: [String],
        rawContentFragments: [String],
        frame: CGRect?,
        proximityRank: Int
    ) {
        self.kind = kind
        self.rawAuthorFragments = rawAuthorFragments
        self.rawContentFragments = rawContentFragments
        self.frame = frame
        self.proximityRank = proximityRank
    }
}

@_spi(Validation) public struct TeamsNativeMacInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

public struct TeamsNativeMacSurfaceAdapter {
    private let retainedSurfaceHandle:
        ValidatedAXSurfaceCandidateLease<
            TeamsNativeMacSurfaceSemanticIdentity,
            String
        >

    public init() {
        self.retainedSurfaceHandle = ValidatedAXSurfaceCandidateLease()
    }

    @_spi(Validation)
    public func retainedSurfaceCandidateLeaseSnapshot()
        -> SurfaceCandidateLeaseValidationSnapshot {
        retainedSurfaceHandle.validationSnapshot
    }

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> TeamsNativeMacSurfaceContracts? {
        guard let read = liveComposeRead(
            from: axRoot,
            revisionId: revisionId,
            reader: LiveAXReader()
        ) else {
            return nil
        }
        return contracts(from: read.facts)
    }

    public func surfaceProductContract(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> TeamsSurfaceProductContract? {
        surfaceContracts(from: axRoot, revisionId: revisionId)?.product
    }

    public func suggestionSurfaceState(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> SuggestionSurfaceState? {
        guard let read = liveComposeRead(
            from: axRoot,
            revisionId: revisionId,
            reader: LiveAXReader(),
            contextEvidenceOverride: .notRead(
                continuityProof: nil
            )
        ) else {
            return nil
        }
        return TeamsSuggestionSurfaceStateBuilder.build(from: read.facts)
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> TeamsNativeMacSurfaceContracts? {
        guard let facts = facts(from: root, revisionId: revisionId, reader: reader) else {
            return nil
        }
        return contracts(from: facts)
    }

    @_spi(Validation)
    public func surfaceValidationSnapshot<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> TeamsNativeMacSurfaceValidationSnapshot? {
        guard let facts = facts(from: root, revisionId: revisionId, reader: reader),
              let contracts = contracts(from: facts) else {
            return nil
        }
        return TeamsNativeMacSurfaceValidationSnapshot(
            product: contracts.product,
            suggestionSurface: contracts.suggestionSurface,
            contextText: (facts.contextEvidence.provenValue ?? []).map { block in
                TeamsNativeMacContextTextBlockEvidence(
                    kind: block.kind,
                    rawAuthorFragments:
                        block.rawAuthorFragments,
                    rawContentFragments:
                        block.rawContentFragments,
                    frame: block.frame,
                    proximityRank: block.proximityRank
                )
            }
        )
    }

    @_spi(Validation)
    public func surfaceProductContract<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> TeamsSurfaceProductContract? {
        surfaceContracts(from: root, revisionId: revisionId, reader: reader)?.product
    }

    @_spi(Validation)
    public func suggestionSurfaceState<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> SuggestionSurfaceState? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            reader: reader,
            contextEvidenceOverride: .notRead(
                continuityProof: nil
            )
        ) else {
            return nil
        }
        return TeamsSuggestionSurfaceStateBuilder.build(from: facts)
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> TeamsNativeMacInjectionTarget? {
        let reader = LiveAXReader()
        guard let read = liveComposeRead(
            from: axRoot,
            revisionId: revisionId,
            reader: reader,
            contextEvidenceOverride: .notRead(
                continuityProof: nil
            )
        ),
              let surface = TeamsSuggestionSurfaceStateBuilder.build(from: read.facts) else {
            return nil
        }
        return TeamsNativeMacInjectionTarget(
            surface: surface,
            element: read.candidate.element
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        contextEvidenceOverride:
            SurfaceContextEvidence<[TeamsContextTextBlock]>? = nil
    ) -> TeamsComposeFacts? {
        guard let candidate = TeamsFocusedEditableFinder.find(in: root, reader: reader) else {
            return nil
        }
        return facts(
            from: candidate,
            root: root,
            revisionId: revisionId,
            reader: reader,
            contextEvidenceOverride: contextEvidenceOverride
        )
    }

    private func liveComposeRead(
        from root: AXUIElement?,
        revisionId: UInt64,
        reader: LiveAXReader,
        contextEvidenceOverride:
            SurfaceContextEvidence<[TeamsContextTextBlock]>? = nil
    ) -> TeamsLiveComposeRead? {
        guard let root else {
            retainedSurfaceHandle.clear()
            return nil
        }
        if let retainedCandidate = retainedSurfaceHandle.candidate(
            root: root,
            reader: reader,
            traversalTimeout: TeamsExtractionDefaults.axTraversalTimeout,
            windowTimeout: TeamsExtractionDefaults.axWindowTimeout,
            renewFocusedCandidate:
                TeamsNativeMacSurfaceLeasePolicy.renewFocusedCandidate,
            semanticIdentity: TeamsNativeMacSurfaceLeasePolicy.semanticIdentity
        ) {
            if let retainedFacts = facts(
                from: retainedCandidate,
                root: root,
                revisionId: revisionId,
                reader: reader,
                contextEvidenceOverride: contextEvidenceOverride
            ),
               retainedSurfaceHandle.validateAndCommit(
                   candidate: retainedCandidate,
                   root: root,
                   reader: reader,
                   traversalTimeout: TeamsExtractionDefaults.axTraversalTimeout,
                   windowTimeout: TeamsExtractionDefaults.axWindowTimeout,
                   element: { $0.element },
                   renewFocusedCandidate:
                       TeamsNativeMacSurfaceLeasePolicy.renewFocusedCandidate,
                   semanticIdentity:
                       TeamsNativeMacSurfaceLeasePolicy.semanticIdentity,
                   expectedSurfaceFingerprint: retainedFacts.surfaceID,
                   surfaceFingerprint: { _, candidate, reader in
                       self.surfaceFingerprint(
                           from: candidate,
                           reader: reader
                       )?.surfaceID
                   }
               ) {
                return TeamsLiveComposeRead(
                    candidate: retainedCandidate,
                    facts: retainedFacts
                )
            }
            retainedSurfaceHandle.clear()
        }
        guard let candidate = TeamsFocusedEditableFinder.find(in: root, reader: reader) else {
            retainedSurfaceHandle.clear()
            return nil
        }
        guard let facts = facts(
            from: candidate,
            root: root,
            revisionId: revisionId,
            reader: reader,
            contextEvidenceOverride: contextEvidenceOverride
        ) else {
            retainedSurfaceHandle.clear()
            return nil
        }
        guard retainedSurfaceHandle.validateAndCommit(
            candidate: candidate,
            root: root,
            reader: reader,
            traversalTimeout: TeamsExtractionDefaults.axTraversalTimeout,
            windowTimeout: TeamsExtractionDefaults.axWindowTimeout,
            element: { $0.element },
            renewFocusedCandidate:
                TeamsNativeMacSurfaceLeasePolicy.renewFocusedCandidate,
            semanticIdentity: TeamsNativeMacSurfaceLeasePolicy.semanticIdentity,
            expectedSurfaceFingerprint: facts.surfaceID,
            surfaceFingerprint: { _, candidate, reader in
                self.surfaceFingerprint(
                    from: candidate,
                    reader: reader
                )?.surfaceID
            }
        ) else {
            return nil
        }
        return TeamsLiveComposeRead(
            candidate: candidate,
            facts: facts
        )
    }

    private func facts<Reader: AXReading>(
        from candidate: TeamsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        contextEvidenceOverride:
            SurfaceContextEvidence<[TeamsContextTextBlock]>? = nil
    ) -> TeamsComposeFacts? {
        guard let fingerprint = surfaceFingerprint(
            from: candidate,
            reader: reader
        ) else {
            return nil
        }

        let contextEvidence =
            contextEvidenceOverride ?? TeamsContextTextExtractor.extract(
            from: root,
            reader: reader
        )

        return TeamsComposeFacts(
            surfaceID: fingerprint.surfaceID,
            revisionId: revisionId,
            role: candidate.role,
            description: candidate.description,
            title: candidate.title,
            placeholder: candidate.placeholder,
            domIdentifier: candidate.domIdentifier,
            chromeAXNodeID: candidate.chromeAXNodeID,
            windowTitle: fingerprint.windowTitle,
            rawDraft: fingerprint.rawDraft,
            draft: fingerprint.draftObservation.draft,
            selectedRange: fingerprint.selectedRange,
            draftSelection:
                fingerprint.draftObservation.draftSelection,
            quotedPrefixEvidence:
                fingerprint.draftObservation
                    .quotedPrefixEvidence,
            placement: TeamsPlacementExtractor.extract(
                from: candidate,
                selectedRange: fingerprint.selectedRange,
                reader: reader
            ),
            contextEvidence: contextEvidence
        )
    }

    private func surfaceFingerprint<Reader: AXReading>(
        from candidate: TeamsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> TeamsComposeSurfaceFingerprint? {
        guard let rawDraft = reader.stringAttribute(
                  kAXValueAttribute,
                  from: candidate.element,
                  timeout: TeamsExtractionDefaults.axSurfaceReadTimeout
              ),
              let selectedRange = selectedTextRange(
                  from: candidate.element,
                  reader: reader
              ),
              let draftObservation =
                TeamsComposeDraftExtractor.extract(
                  rawDraft: rawDraft,
                  selectedRange: selectedRange,
                  from: candidate.element,
                  reader: reader
              ) else {
            return nil
        }

        let windowTitle = windowTitle(for: candidate.element, reader: reader) ?? ""
        return TeamsComposeSurfaceFingerprint(
            surfaceID: TeamsSurfaceIdentity.surfaceID(
                chromeAXNodeID: candidate.chromeAXNodeID,
                role: candidate.role,
                description: candidate.description,
                domIdentifier: candidate.domIdentifier,
                windowTitle: windowTitle
            ),
            rawDraft: rawDraft,
            selectedRange: selectedRange,
            draftObservation: draftObservation,
            windowTitle: windowTitle
        )
    }

    private func contracts(from facts: TeamsComposeFacts) -> TeamsNativeMacSurfaceContracts? {
        guard let product = TeamsSurfaceProductContractBuilder.build(from: facts),
              let suggestionSurface = TeamsSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return TeamsNativeMacSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> TeamsTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return TeamsTextRange(
            location: range.location,
            length: range.length
        )
    }

    private func windowTitle<Reader: AXReading>(
        for element: Reader.Element,
        reader: Reader
    ) -> String? {
        guard let window = reader.elementAttribute(
            kAXWindowAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axWindowTimeout
        ) else {
            return nil
        }
        return reader.stringAttribute(
            kAXTitleAttribute,
            from: window,
            timeout: TeamsExtractionDefaults.axWindowTimeout
        )
    }
}

private struct TeamsLiveComposeRead {
    let candidate: TeamsFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>
    let facts: TeamsComposeFacts
}

private struct TeamsComposeSurfaceFingerprint: Equatable {
    let surfaceID: String
    let rawDraft: String
    let selectedRange: TeamsTextRange
    let draftObservation: TeamsComposeDraftObservation
    let windowTitle: String
}

private struct TeamsNativeMacSurfaceSemanticIdentity: Equatable {
    enum StableKey: Equatable {
        case chromeAXNodeID(String)
        case domIdentifier(String)
        case placeholder(String)
        case focusedRoleOnly
    }

    let role: String
    let stableKey: StableKey
}

private enum TeamsNativeMacSurfaceLeasePolicy {
    static func focusMatches(
        root: AXUIElement,
        element: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        renewFocusedCandidate(
            root: root,
            element: element,
            reader: reader
        ) != nil
    }

    static func renewFocusedCandidate(
        root: AXUIElement,
        element: AXUIElement,
        reader: LiveAXReader
    ) -> TeamsFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>? {
        TeamsFocusedEditableFinder.candidate(
            from: element,
            reader: reader,
            focusConfirmed: focusedRouteConfirms(
                root: root,
                target: element,
                reader: reader
            )
        )
    }

    static func semanticIdentity(
        _ candidate: TeamsFocusedEditableFinder
            .FocusedEditableCandidate<AXUIElement>
    ) -> TeamsNativeMacSurfaceSemanticIdentity? {
        let role = normalized(candidate.role)
        let placeholder = normalized(candidate.placeholder)
        let domIdentifier = normalized(candidate.domIdentifier)
        let chromeAXNodeID = normalized(candidate.chromeAXNodeID)
        guard !role.isEmpty else {
            return nil
        }
        let stableKey: TeamsNativeMacSurfaceSemanticIdentity.StableKey
        if let chromeAXNodeID {
            stableKey = .chromeAXNodeID(chromeAXNodeID)
        } else if !domIdentifier.isEmpty {
            stableKey = .domIdentifier(domIdentifier)
        } else if !placeholder.isEmpty {
            stableKey = .placeholder(placeholder)
        } else {
            stableKey = .focusedRoleOnly
        }
        return TeamsNativeMacSurfaceSemanticIdentity(
            role: role,
            stableKey: stableKey
        )
    }

    private static func focusedRouteConfirms(
        root: AXUIElement,
        target: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        if let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ),
           focusedRoute(from: focusedElement, target: target, reader: reader) {
            return true
        }
        guard let focusedWindow = reader.elementAttribute(
            kAXFocusedWindowAttribute,
            from: root,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ),
              let windowFocusedElement = reader.elementAttribute(
                  kAXFocusedUIElementAttribute,
                  from: focusedWindow,
                  timeout: TeamsExtractionDefaults.axTraversalTimeout
              ) else {
            return false
        }
        return focusedRoute(from: windowFocusedElement, target: target, reader: reader)
    }

    private static func focusedRoute(
        from start: AXUIElement,
        target: AXUIElement,
        reader: LiveAXReader,
        depth: Int = 0
    ) -> Bool {
        guard depth <= TeamsExtractionDefaults.focusPathMaxDepth else {
            return false
        }
        var current: AXUIElement? = start
        for routeDepth in depth...TeamsExtractionDefaults.focusPathMaxDepth {
            guard let routeElement = current else {
                return false
            }
            if elementsShareFocusRoute(routeElement, target, reader: reader) {
                return true
            }
            if focusedChildRouteConfirms(
                in: routeElement,
                target: target,
                reader: reader,
                depth: routeDepth + 1
            ) {
                return true
            }
            current = reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: routeElement,
                timeout: TeamsExtractionDefaults.axTraversalTimeout
            )
        }
        return false
    }

    private static func focusedChildRouteConfirms(
        in element: AXUIElement,
        target: AXUIElement,
        reader: LiveAXReader,
        depth: Int
    ) -> Bool {
        guard depth <= TeamsExtractionDefaults.focusPathMaxDepth else {
            return false
        }
        guard let children = reader.children(
            of: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) else {
            return false
        }
        for child in children.prefix(TeamsExtractionDefaults.focusChildrenLimit) where reader.boolAttribute(
            kAXFocusedAttribute,
            from: child,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) == true {
            if focusedRoute(from: child, target: target, reader: reader, depth: depth) {
                return true
            }
        }
        return false
    }

    private static func elementsShareFocusRoute(
        _ first: AXUIElement,
        _ second: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        CFEqual(first, second) ||
            isAncestor(first, of: second, reader: reader) ||
            isAncestor(second, of: first, reader: reader)
    }

    private static func isAncestor(
        _ ancestor: AXUIElement,
        of element: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        var current = element
        for _ in 0..<TeamsExtractionDefaults.focusPathMaxDepth {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: TeamsExtractionDefaults.axTraversalTimeout
            ) else {
                return false
            }
            if CFEqual(parent, ancestor) {
                return true
            }
            current = parent
        }
        return false
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalizedValue = normalized(value)
        return normalizedValue.isEmpty ? nil : normalizedValue
    }
}

@_spi(Validation)
public enum TeamsSurfaceIdentity {
    public static func surfaceID(
        chromeAXNodeID: String?,
        role: String,
        description: String,
        domIdentifier: String,
        windowTitle: String
    ) -> String {
        let components = [
            chromeAXNodeID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            role,
            description,
            domIdentifier,
            windowTitle,
        ]
        return "teams:\(stableHash(components.joined(separator: "\u{1f}")))"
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
