import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias ClaudeNativeMacSurfaceContracts = SurfaceContracts<ClaudeSurfaceProductContract>

@_spi(Validation) public struct ClaudeNativeMacSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: ClaudeSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState
    public let role: String
    public let subrole: String
    public let description: String
    public let title: String
    public let placeholder: String
    public let identifier: String
    public let help: String
    public let windowTitle: String
    public let domClasses: [String]
    public let transcriptEvidence:
        SurfaceContextEvidence<[AgentTranscriptMessageEvidence]>

    public init(
        product: ClaudeSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState,
        role: String,
        subrole: String,
        description: String,
        title: String,
        placeholder: String,
        identifier: String,
        help: String,
        windowTitle: String,
        domClasses: [String],
        transcriptEvidence:
            SurfaceContextEvidence<[AgentTranscriptMessageEvidence]>
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
        self.role = role
        self.subrole = subrole
        self.description = description
        self.title = title
        self.placeholder = placeholder
        self.identifier = identifier
        self.help = help
        self.windowTitle = windowTitle
        self.domClasses = domClasses
        self.transcriptEvidence = transcriptEvidence
    }
}

@_spi(Validation) public struct ClaudeNativeMacInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

public struct ClaudeNativeMacSurfaceAdapter {
    private let retainedSurfaceHandle:
        ValidatedAXSurfaceCandidateLease<
            ClaudeNativeMacSurfaceSemanticIdentity,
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
    ) -> ClaudeNativeMacSurfaceContracts? {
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
    ) -> ClaudeSurfaceProductContract? {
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
            includeTranscriptContext: false
        ) else {
            return nil
        }
        return ClaudeSuggestionSurfaceStateBuilder.build(from: read.facts)
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> ClaudeNativeMacSurfaceContracts? {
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
    ) -> ClaudeNativeMacSurfaceValidationSnapshot? {
        guard let facts = facts(from: root, revisionId: revisionId, reader: reader),
              let contracts = contracts(from: facts) else {
            return nil
        }
        return ClaudeNativeMacSurfaceValidationSnapshot(
            product: contracts.product,
            suggestionSurface: contracts.suggestionSurface,
            role: facts.role,
            subrole: facts.subrole,
            description: facts.description,
            title: facts.title,
            placeholder: facts.placeholder,
            identifier: facts.identifier,
            help: facts.help,
            windowTitle: facts.windowTitle,
            domClasses: facts.domClasses,
            transcriptEvidence: facts.transcriptEvidence
        )
    }

    @_spi(Validation)
    public func surfaceProductContract<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> ClaudeSurfaceProductContract? {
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
            includeTranscriptContext: false
        ) else {
            return nil
        }
        return ClaudeSuggestionSurfaceStateBuilder.build(from: facts)
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> ClaudeNativeMacInjectionTarget? {
        let reader = LiveAXReader()
        guard let read = liveComposeRead(
            from: axRoot,
            revisionId: revisionId,
            reader: reader,
            includeTranscriptContext: false
        ),
              let surface = ClaudeSuggestionSurfaceStateBuilder.build(from: read.facts) else {
            return nil
        }
        return ClaudeNativeMacInjectionTarget(
            surface: surface,
            element: read.candidate.element
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        includeTranscriptContext: Bool = true
    ) -> ClaudeComposeFacts? {
        guard let candidate = ClaudeFocusedEditableFinder.find(in: root, reader: reader) else {
            return nil
        }
        return facts(
            from: candidate,
            transcriptRoot: candidate.transcriptRoot ?? root,
            revisionId: revisionId,
            reader: reader,
            includeTranscriptContext: includeTranscriptContext
        )
    }

    private func liveComposeRead(
        from root: AXUIElement?,
        revisionId: UInt64,
        reader: LiveAXReader,
        includeTranscriptContext: Bool = true
    ) -> ClaudeLiveComposeRead? {
        guard let root else {
            retainedSurfaceHandle.clear()
            return nil
        }
        if let retainedCandidate = retainedSurfaceHandle.candidate(
            root: root,
            reader: reader,
            traversalTimeout: ClaudeExtractionDefaults.axTraversalTimeout,
            windowTimeout: ClaudeExtractionDefaults.axWindowTimeout,
            renewFocusedCandidate:
                ClaudeNativeMacSurfaceLeasePolicy.renewFocusedCandidate,
            semanticIdentity: ClaudeNativeMacSurfaceLeasePolicy.semanticIdentity,
            semanticIdentityMatches:
                ClaudeNativeMacSurfaceLeasePolicy.semanticIdentityMatches
        ) {
            if let retainedFacts = facts(
                from: retainedCandidate,
                transcriptRoot: retainedCandidate.transcriptRoot ?? root,
                revisionId: revisionId,
                reader: reader,
                includeTranscriptContext: includeTranscriptContext
            ),
               retainedSurfaceHandle.validateAndCommit(
                   candidate: retainedCandidate,
                   root: root,
                   reader: reader,
                   traversalTimeout: ClaudeExtractionDefaults.axTraversalTimeout,
                   windowTimeout: ClaudeExtractionDefaults.axWindowTimeout,
                   element: { $0.element },
                   renewFocusedCandidate:
                       ClaudeNativeMacSurfaceLeasePolicy.renewFocusedCandidate,
                   semanticIdentity:
                       ClaudeNativeMacSurfaceLeasePolicy.semanticIdentity,
                   expectedSurfaceFingerprint: retainedFacts.surfaceID,
                   surfaceFingerprint: { _, candidate, reader in
                       self.surfaceFingerprint(
                           from: candidate,
                           reader: reader
                       ).surfaceID
                   },
                   semanticIdentityMatches:
                       ClaudeNativeMacSurfaceLeasePolicy.semanticIdentityMatches
               ) {
                return ClaudeLiveComposeRead(
                    candidate: retainedCandidate,
                    facts: retainedFacts
                )
            }
            retainedSurfaceHandle.clear()
        }

        guard let candidate = ClaudeFocusedEditableFinder.find(in: root, reader: reader) else {
            retainedSurfaceHandle.clear()
            return nil
        }
        guard let facts = facts(
            from: candidate,
            transcriptRoot: candidate.transcriptRoot ?? root,
            revisionId: revisionId,
            reader: reader,
            includeTranscriptContext: includeTranscriptContext
        ) else {
            retainedSurfaceHandle.clear()
            return nil
        }
        guard retainedSurfaceHandle.validateAndCommit(
            candidate: candidate,
            root: root,
            reader: reader,
            traversalTimeout: ClaudeExtractionDefaults.axTraversalTimeout,
            windowTimeout: ClaudeExtractionDefaults.axWindowTimeout,
            element: { $0.element },
            renewFocusedCandidate:
                ClaudeNativeMacSurfaceLeasePolicy.renewFocusedCandidate,
            semanticIdentity: ClaudeNativeMacSurfaceLeasePolicy.semanticIdentity,
            expectedSurfaceFingerprint: facts.surfaceID,
            surfaceFingerprint: { _, candidate, reader in
                self.surfaceFingerprint(
                    from: candidate,
                    reader: reader
                ).surfaceID
            },
            semanticIdentityMatches:
                ClaudeNativeMacSurfaceLeasePolicy.semanticIdentityMatches
        ) else {
            return nil
        }
        return ClaudeLiveComposeRead(
            candidate: candidate,
            facts: facts
        )
    }

    private func facts<Reader: AXReading>(
        from candidate: ClaudeFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        transcriptRoot: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        includeTranscriptContext: Bool = true
    ) -> ClaudeComposeFacts? {
        guard let rawDraft = reader.stringAttribute(
                  kAXValueAttribute,
                  from: candidate.element,
                  timeout: ClaudeExtractionDefaults.axSurfaceReadTimeout
              ),
              let selectedRange = selectedTextRange(from: candidate.element, reader: reader) else {
            return nil
        }

        guard let draftRead = ClaudeComposeDraftExtractor.read(
            rawDraft: rawDraft,
            selectedRange: selectedRange,
            candidate: candidate,
            reader: reader
        ) else {
            return nil
        }
        let draft = draftRead.draft
        let fingerprint = surfaceFingerprint(from: candidate, reader: reader)
        let transcriptEvidence = self.transcriptEvidence(
            in: transcriptRoot,
            composer: candidate.element,
            reader: reader,
            includeTranscriptContext: includeTranscriptContext
        )
        return ClaudeComposeFacts(
            surfaceID: fingerprint.surfaceID,
            revisionId: revisionId,
            role: candidate.role,
            subrole: candidate.subrole,
            description: candidate.description,
            title: candidate.title,
            placeholder: candidate.placeholder,
            identifier: candidate.identifier,
            help: candidate.help,
            windowTitle: fingerprint.windowTitle,
            domClasses: candidate.domClasses,
            rawDraft: rawDraft,
            draft: draft,
            draftRepresentation: draftRead.representation,
            selectedRange: selectedRange,
            placement: ClaudePlacementExtractor.extract(
                from: candidate,
                draft: draft,
                selectedRange: selectedRange,
                reader: reader
            ),
            transcriptEvidence: transcriptEvidence
        )
    }

    private func transcriptEvidence<Reader: AXReading>(
        in root: Reader.Element?,
        composer: Reader.Element,
        reader: Reader,
        includeTranscriptContext: Bool
    ) -> SurfaceContextEvidence<[AgentTranscriptMessageEvidence]> {
        guard includeTranscriptContext else {
            // AX element identity does not prove that Claude stayed on the
            // same conversation, so skipped reads cannot authorize reuse.
            return .notRead(continuityProof: nil)
        }
        let proof = SurfaceContextReadProof(
            continuityProof: nil
        )
        switch ClaudeTranscriptExtractor.read(
            in: root,
            composer: composer,
            reader: reader
        ) {
        case .provenEmpty:
            return .provenEmpty(proof: proof)
        case .proven(let messages):
            return .proven(messages, proof: proof)
        case .unavailable(let reason):
            return .unavailable(SurfaceContextUnavailability(
                reason: reason,
                continuityProof: nil
            ))
        }
    }

    private func surfaceFingerprint<Reader: AXReading>(
        from candidate: ClaudeFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> ClaudeComposeSurfaceFingerprint {
        let windowTitle = windowTitle(for: candidate.element, reader: reader) ?? ""
        return ClaudeComposeSurfaceFingerprint(
            surfaceID: ClaudeSurfaceIdentity.surfaceID(
                role: candidate.role,
                subrole: candidate.subrole,
                description: candidate.description,
                title: candidate.title,
                placeholder: candidate.placeholder,
                identifier: candidate.identifier,
                help: candidate.help,
                windowTitle: windowTitle,
                domClasses: candidate.domClasses
            ),
            windowTitle: windowTitle
        )
    }

    private func contracts(from facts: ClaudeComposeFacts) -> ClaudeNativeMacSurfaceContracts? {
        guard let product = ClaudeSurfaceProductContractBuilder.build(from: facts),
              let suggestionSurface = ClaudeSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return ClaudeNativeMacSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> ClaudeTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return ClaudeTextRange(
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
            timeout: ClaudeExtractionDefaults.axWindowTimeout
        ) else {
            return nil
        }
        return reader.stringAttribute(
            kAXTitleAttribute,
            from: window,
            timeout: ClaudeExtractionDefaults.axWindowTimeout
        )
    }
}

private struct ClaudeLiveComposeRead {
    let candidate: ClaudeFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>
    let facts: ClaudeComposeFacts
}

private struct ClaudeComposeSurfaceFingerprint: Equatable {
    let surfaceID: String
    let windowTitle: String
}

private struct ClaudeNativeMacSurfaceSemanticIdentity: Equatable {
    let role: String
    let subrole: String
    let description: String
    let title: String
    let placeholder: String
    let identifier: String
    let help: String
    let domClasses: [String]
}

private enum ClaudeNativeMacSurfaceLeasePolicy {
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
    ) -> ClaudeFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>? {
        ClaudeFocusedEditableFinder.candidate(
            from: element,
            reader: reader,
            focusConfirmed: focusedRouteConfirms(
                root: root,
                target: element,
                reader: reader
            ),
            transcriptRoot: reader.elementAttribute(
                kAXWindowAttribute,
                from: element,
                timeout: ClaudeExtractionDefaults.axWindowTimeout
            )
        )
    }

    static func semanticIdentity(
        _ candidate: ClaudeFocusedEditableFinder
            .FocusedEditableCandidate<AXUIElement>
    ) -> ClaudeNativeMacSurfaceSemanticIdentity? {
        ClaudeNativeMacSurfaceSemanticIdentity(
            role: candidate.role,
            subrole: candidate.subrole,
            description: candidate.description,
            title: candidate.title,
            placeholder: candidate.placeholder,
            identifier: candidate.identifier,
            help: candidate.help,
            domClasses: candidate.domClasses
        )
    }

    static func semanticIdentityMatches(
        current: ClaudeNativeMacSurfaceSemanticIdentity,
        retained: ClaudeNativeMacSurfaceSemanticIdentity
    ) -> Bool {
        guard current.role == retained.role,
              current.subrole == retained.subrole,
              current.description == "Write your prompt to Claude",
              current.domClasses.contains("ProseMirror"),
              current.domClasses.contains("tiptap") else {
            return false
        }
        if !retained.identifier.isEmpty,
           !current.identifier.isEmpty {
            return current.identifier == retained.identifier
        }
        if !retained.description.isEmpty,
           !current.description.isEmpty,
           current.description != retained.description {
            return false
        }
        if !retained.title.isEmpty,
           !current.title.isEmpty,
           current.title != retained.title {
            return false
        }
        if !retained.placeholder.isEmpty,
           !current.placeholder.isEmpty,
           current.placeholder != retained.placeholder {
            return false
        }
        if !retained.help.isEmpty,
           !current.help.isEmpty,
           current.help != retained.help {
            return false
        }
        return true
    }

    private static func focusedRouteConfirms(
        root: AXUIElement,
        target: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        if let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ),
           focusedRoute(from: focusedElement, target: target, reader: reader) {
            return true
        }
        guard let focusedWindow = reader.elementAttribute(
            kAXFocusedWindowAttribute,
            from: root,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ),
              let windowFocusedElement = reader.elementAttribute(
                  kAXFocusedUIElementAttribute,
                  from: focusedWindow,
                  timeout: ClaudeExtractionDefaults.axTraversalTimeout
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
        guard depth <= ClaudeExtractionDefaults.focusPathMaxDepth else {
            return false
        }
        var current: AXUIElement? = start
        for routeDepth in depth...ClaudeExtractionDefaults.focusPathMaxDepth {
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
                timeout: ClaudeExtractionDefaults.axTraversalTimeout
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
        guard depth <= ClaudeExtractionDefaults.focusPathMaxDepth else {
            return false
        }
        guard let children = reader.children(
            of: element,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
        ) else {
            return false
        }
        for child in children.prefix(ClaudeExtractionDefaults.focusChildrenLimit) where reader.boolAttribute(
            kAXFocusedAttribute,
            from: child,
            timeout: ClaudeExtractionDefaults.axTraversalTimeout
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
        for _ in 0..<ClaudeExtractionDefaults.focusPathMaxDepth {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: ClaudeExtractionDefaults.axTraversalTimeout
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

}

@_spi(Validation)
public enum ClaudeSurfaceIdentity {
    public static func surfaceID(
        role: String,
        subrole: String,
        description: String,
        title: String,
        placeholder: String,
        identifier: String,
        help: String,
        windowTitle: String,
        domClasses: [String]
    ) -> String {
        let components = [
            role,
            subrole,
            description,
            title,
            placeholder,
            identifier,
            help,
            windowTitle,
            domClasses.sorted().joined(separator: " "),
        ]
        return "claude:\(stableHash(components.joined(separator: "\u{1f}")))"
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
