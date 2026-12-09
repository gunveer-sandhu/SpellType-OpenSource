import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias SlackNativeMacSurfaceContracts = SurfaceContracts<SlackSurfaceProductContract>

@_spi(Validation) public struct SlackNativeMacSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: SlackSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState
    public let contextText: [SlackNativeMacContextTextBlockEvidence]

    public init(
        product: SlackSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState,
        contextText: [SlackNativeMacContextTextBlockEvidence]
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
        self.contextText = contextText
    }
}

@_spi(Validation) public struct SlackNativeMacContextTextBlockEvidence: Equatable, Sendable {
    public let rawTextFragments: [String]
    public let authorEvidence: SlackContextAuthorEvidence
    public let frame: CGRect
    public let proximityRank: Int

    public init(
        rawTextFragments: [String],
        authorEvidence: SlackContextAuthorEvidence,
        frame: CGRect,
        proximityRank: Int
    ) {
        self.rawTextFragments = rawTextFragments
        self.authorEvidence = authorEvidence
        self.frame = frame
        self.proximityRank = proximityRank
    }
}

public struct SlackNativeMacSurfaceAdapter {
    private let retainedSurfaceHandle:
        ValidatedAXSurfaceCandidateLease<
            SlackNativeMacSurfaceSemanticIdentity,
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
    ) -> SlackNativeMacSurfaceContracts? {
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
    ) -> SlackSurfaceProductContract? {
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
        return SlackSuggestionSurfaceStateBuilder.build(from: read.facts)
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> SlackNativeMacInjectionTarget? {
        let reader = LiveAXReader()
        guard let read = liveComposeRead(
            from: axRoot,
            revisionId: revisionId,
            reader: reader,
            contextEvidenceOverride: .notRead(
                continuityProof: nil
            )
        ),
              let surface = SlackSuggestionSurfaceStateBuilder.build(from: read.facts) else {
            return nil
        }
        return SlackNativeMacInjectionTarget(
            surface: surface,
            element: read.candidate.element
        )
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> SlackNativeMacSurfaceContracts? {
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
    ) -> SlackNativeMacSurfaceValidationSnapshot? {
        guard let facts = facts(from: root, revisionId: revisionId, reader: reader),
              let contracts = contracts(from: facts) else {
            return nil
        }
        return SlackNativeMacSurfaceValidationSnapshot(
            product: contracts.product,
            suggestionSurface: contracts.suggestionSurface,
            contextText: validationContextBlocks(
                from: facts.contextEvidence
            ).map { block in
                SlackNativeMacContextTextBlockEvidence(
                    rawTextFragments:
                        block.rawTextFragments,
                    authorEvidence:
                        block.authorEvidence,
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
    ) -> SlackSurfaceProductContract? {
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
        return SlackSuggestionSurfaceStateBuilder.build(from: facts)
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        contextEvidenceOverride:
            SurfaceContextEvidence<[SlackContextTextBlock]>? = nil
    ) -> SlackComposeFacts? {
        guard let root,
              let candidate = SlackFocusedEditableFinder.find(
                  in: root,
                  reader: reader
              ) else {
            return nil
        }
        let currentUserIdentityRoot =
            reader.elementAttribute(
                kAXWindowAttribute,
                from: candidate.element,
                timeout:
                    SlackExtractionDefaults.axWindowTimeout
            ) ?? root

        return SlackComposeFactExtractor.extract(
            from: candidate,
            currentUserIdentityRoot:
                currentUserIdentityRoot,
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
            SurfaceContextEvidence<[SlackContextTextBlock]>? = nil
    ) -> SlackLiveComposeRead? {
        guard let root else {
            retainedSurfaceHandle.clear()
            return nil
        }
        if let retainedCandidate = retainedSurfaceHandle.candidate(
            root: root,
            reader: reader,
            traversalTimeout: SlackExtractionDefaults.axTraversalTimeout,
            windowTimeout: SlackExtractionDefaults.axWindowTimeout,
            focusMatches: SlackNativeMacSurfaceLeasePolicy.focusMatches,
            renewCandidate: { element, reader in
                SlackFocusedEditableFinder.candidate(
                    from: element,
                    reader: reader
                )
            },
            semanticIdentity: SlackNativeMacSurfaceLeasePolicy.semanticIdentity
        ) {
            if let retainedRead = committedLiveComposeRead(
                candidate: retainedCandidate,
                root: root,
                revisionId: revisionId,
                reader: reader,
                contextEvidenceOverride: contextEvidenceOverride
            ) {
                return retainedRead
            }
        }
        guard let candidate = SlackFocusedEditableFinder.find(in: root, reader: reader) else {
            retainedSurfaceHandle.clear()
            return nil
        }
        return committedLiveComposeRead(
            candidate: candidate,
            root: root,
            revisionId: revisionId,
            reader: reader,
            contextEvidenceOverride: contextEvidenceOverride
        )
    }

    private func committedLiveComposeRead(
        candidate:
            SlackFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>,
        root: AXUIElement,
        revisionId: UInt64,
        reader: LiveAXReader,
        contextEvidenceOverride:
            SurfaceContextEvidence<[SlackContextTextBlock]>?
    ) -> SlackLiveComposeRead? {
        retainedSurfaceHandle.readAndCommitTerminalSnapshot(
            candidate: candidate,
            root: root,
            reader: reader,
            traversalTimeout: SlackExtractionDefaults.axTraversalTimeout,
            windowTimeout: SlackExtractionDefaults.axWindowTimeout,
            element: { $0.element },
            focusMatches: SlackNativeMacSurfaceLeasePolicy.focusMatches,
            semanticIdentity: SlackNativeMacSurfaceLeasePolicy.semanticIdentity,
            postflightSemanticIdentity: {
                SlackNativeMacSurfaceLeasePolicy.semanticIdentity(
                    from: $0,
                    reader: $1
                )
            },
            prepare: { candidate, window, reader in
                // Route proof is independent of context extraction. Render and
                // injection reads intentionally skip context, but they still
                // must prove that Slack did not reuse this AX node for another
                // conversation while draft/selection/placement were read.
                let preReadWindowTitle =
                    SlackComposeFactExtractor.windowTitle(
                        from: window,
                        reader: reader
                    ) ?? ""
                return SlackComposeFactExtractor.prepare(
                    from: candidate,
                    currentUserIdentityRoot: window,
                    reader: reader,
                    contextEvidenceOverride: contextEvidenceOverride,
                    preReadWindowTitle: preReadWindowTitle
                )
            },
            captureTerminalSnapshot: {
                candidate,
                prepared,
                window,
                reader in
                guard let terminalCandidate =
                    SlackFocusedEditableFinder.candidate(
                        from: candidate.element,
                        reader: reader
                    ) else {
                    return nil
                }
                let windowTitle =
                    SlackComposeFactExtractor.windowTitle(
                        from: window,
                        reader: reader
                    ) ?? ""
                return SlackComposeFactExtractor.terminalSnapshot(
                    from: terminalCandidate,
                    prepared: prepared,
                    windowTitle: windowTitle,
                    reader: reader
                )
            },
            surfaceFingerprint: { $0.fingerprint.surfaceID },
            assemble: { _, prepared, terminalSnapshot in
                SlackLiveComposeRead(
                    candidate: terminalSnapshot.candidate,
                    facts: SlackComposeFactExtractor.makeFacts(
                        from: prepared,
                        terminalSnapshot: terminalSnapshot,
                        revisionId: revisionId
                    )
                )
            }
        )
    }

    private func contracts(from facts: SlackComposeFacts) -> SlackNativeMacSurfaceContracts? {
        guard let product = SlackSurfaceProductContractBuilder.build(from: facts),
              let suggestionSurface = SlackSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return SlackNativeMacSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func validationContextBlocks(
        from evidence:
            SurfaceContextEvidence<SlackContextObservation>
    ) -> [SlackContextTextBlock] {
        switch evidence {
        case .proven(let observation, _),
             .partial(let observation, _, _):
            return observation.blocks
        case .notRead, .provenEmpty, .unavailable:
            return []
        }
    }
}

private struct SlackLiveComposeRead {
    let candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>
    let facts: SlackComposeFacts
}

@_spi(Validation) public struct SlackNativeMacInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

private struct SlackNativeMacSurfaceSemanticIdentity: Equatable {
    enum StableKey: Equatable {
        case chromeAXNodeID(String)
        case description(String)
        case focusedRoleOnly
    }

    let role: String
    let description: String
    let stableKey: StableKey
}

private enum SlackNativeMacSurfaceLeasePolicy {
    static func focusMatches(
        root _: AXUIElement,
        element: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        reader.boolAttribute(
            kAXFocusedAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) == true
    }

    static func semanticIdentity(
        _ candidate: SlackFocusedEditableFinder
            .FocusedEditableCandidate<AXUIElement>
    ) -> SlackNativeMacSurfaceSemanticIdentity? {
        let role = normalized(candidate.role)
        let description = normalized(candidate.description)
        let chromeAXNodeID = normalized(candidate.chromeAXNodeID)
        guard !role.isEmpty else {
            return nil
        }
        let stableKey: SlackNativeMacSurfaceSemanticIdentity.StableKey
        if let chromeAXNodeID {
            stableKey = .chromeAXNodeID(chromeAXNodeID)
        } else if !description.isEmpty {
            stableKey = .description(description)
        } else {
            stableKey = .focusedRoleOnly
        }
        return SlackNativeMacSurfaceSemanticIdentity(
            role: role,
            description: description,
            stableKey: stableKey
        )
    }

    static func semanticIdentity(
        from element: AXUIElement,
        reader: LiveAXReader
    ) -> SlackNativeMacSurfaceSemanticIdentity? {
        let role = normalized(reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) ?? "")
        let description = normalized(reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) ?? "")
        let chromeAXNodeID = normalized(reader.stringAttribute(
            "ChromeAXNodeId",
            from: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ))
        guard !role.isEmpty else {
            return nil
        }
        let stableKey: SlackNativeMacSurfaceSemanticIdentity.StableKey
        if let chromeAXNodeID {
            stableKey = .chromeAXNodeID(chromeAXNodeID)
        } else if !description.isEmpty {
            stableKey = .description(description)
        } else {
            stableKey = .focusedRoleOnly
        }
        return SlackNativeMacSurfaceSemanticIdentity(
            role: role,
            description: description,
            stableKey: stableKey
        )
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
