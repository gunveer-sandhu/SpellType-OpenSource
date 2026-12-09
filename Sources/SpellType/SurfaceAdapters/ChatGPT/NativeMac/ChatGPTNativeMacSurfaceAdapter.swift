import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias ChatGPTNativeMacSurfaceContracts = SurfaceContracts<ChatGPTSurfaceProductContract>

public enum ChatGPTNativeMacHost: Equatable, Sendable {
    case unifiedDesktop
    case browser
}

@_spi(Validation) public struct ChatGPTNativeMacSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: ChatGPTSurfaceProductContract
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
        product: ChatGPTSurfaceProductContract,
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

@_spi(Validation) public struct ChatGPTNativeMacInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

public struct ChatGPTNativeMacSurfaceAdapter {
    public let host: ChatGPTNativeMacHost

    private let terminalNewlineRepresentation:
        ChatGPTTerminalNewlineRepresentation
    private let transcriptScope: ChatGPTTranscriptScope
    private let candidatePolicy: ChatGPTCandidatePolicy
    private let diagnosticBrowser: String?
    private let diagnosticAppBundleId: String?
    private let retainedSurfaceHandle:
        ValidatedAXSurfaceCandidateLease<
            ChatGPTNativeMacSurfaceSemanticIdentity,
            String
        >

    public init(
        host: ChatGPTNativeMacHost = .unifiedDesktop,
        diagnosticAppBundleId: String? = nil
    ) {
        switch host {
        case .unifiedDesktop:
            self.init(
                host: host,
                terminalNewlineRepresentation: .none,
                transcriptScope: .focusedUnifiedChatBoundary,
                candidatePolicy: .unifiedDesktopChat,
                diagnosticAppBundleId: diagnosticAppBundleId
            )
        case .browser:
            self.init(
                host: host,
                terminalNewlineRepresentation: .none,
                transcriptScope: .candidateRootWithFocusedAncestryFallback,
                candidatePolicy: .unrestricted,
                diagnosticAppBundleId: diagnosticAppBundleId
            )
        }
    }

    init(
        host: ChatGPTNativeMacHost = .browser,
        terminalNewlineRepresentation:
            ChatGPTTerminalNewlineRepresentation,
        fallbackTranscriptRootToFocusedAncestry: Bool = false,
        diagnosticBrowser: String? = nil,
        diagnosticAppBundleId: String? = nil
    ) {
        self.host = host
        self.terminalNewlineRepresentation =
            terminalNewlineRepresentation
        self.transcriptScope = fallbackTranscriptRootToFocusedAncestry
            ? .candidateRootWithFocusedAncestryFallback
            : .candidateRoot
        self.candidatePolicy = .unrestricted
        self.diagnosticBrowser = diagnosticBrowser
        self.diagnosticAppBundleId = diagnosticAppBundleId
        self.retainedSurfaceHandle = ValidatedAXSurfaceCandidateLease()
    }

    private init(
        host: ChatGPTNativeMacHost,
        terminalNewlineRepresentation:
            ChatGPTTerminalNewlineRepresentation,
        transcriptScope: ChatGPTTranscriptScope,
        candidatePolicy: ChatGPTCandidatePolicy,
        diagnosticBrowser: String? = nil,
        diagnosticAppBundleId: String? = nil
    ) {
        self.host = host
        self.terminalNewlineRepresentation =
            terminalNewlineRepresentation
        self.transcriptScope = transcriptScope
        self.candidatePolicy = candidatePolicy
        self.diagnosticBrowser = diagnosticBrowser
        self.diagnosticAppBundleId = diagnosticAppBundleId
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
    ) -> ChatGPTNativeMacSurfaceContracts? {
        guard let read = liveComposeRead(
            from: axRoot,
            revisionId: revisionId,
            reader: LiveAXReader()
        ) else {
            return nil
        }
        guard let contracts = contracts(from: read.facts) else {
            recordExtractionFailure(
                phase: "contractsBuildMissing",
                revisionId: revisionId,
                fields: factsDiagnosticFields(read.facts)
            )
            return nil
        }
        return contracts
    }

    public func surfaceProductContract(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> ChatGPTSurfaceProductContract? {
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
            includeTranscriptContext: false,
            useFocusedAncestryFallback: false
        ) else {
            return nil
        }
        guard let surface = ChatGPTSuggestionSurfaceStateBuilder.build(from: read.facts) else {
            recordExtractionFailure(
                phase: "suggestionSurfaceBuildMissing",
                revisionId: revisionId,
                fields: factsDiagnosticFields(read.facts)
            )
            return nil
        }
        return surface
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> ChatGPTNativeMacSurfaceContracts? {
        guard let facts = facts(from: root, revisionId: revisionId, reader: reader) else {
            return nil
        }
        guard let contracts = contracts(from: facts) else {
            recordExtractionFailure(
                phase: "contractsBuildMissing",
                revisionId: revisionId,
                fields: factsDiagnosticFields(facts)
            )
            return nil
        }
        return contracts
    }

    @_spi(Validation)
    public func surfaceValidationSnapshot<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> ChatGPTNativeMacSurfaceValidationSnapshot? {
        guard let facts = facts(from: root, revisionId: revisionId, reader: reader),
              let contracts = contracts(from: facts) else {
            return nil
        }
        return ChatGPTNativeMacSurfaceValidationSnapshot(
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
    ) -> ChatGPTSurfaceProductContract? {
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
        guard let surface = ChatGPTSuggestionSurfaceStateBuilder.build(from: facts) else {
            recordExtractionFailure(
                phase: "suggestionSurfaceBuildMissing",
                revisionId: revisionId,
                fields: factsDiagnosticFields(facts)
            )
            return nil
        }
        return surface
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> ChatGPTNativeMacInjectionTarget? {
        let reader = LiveAXReader()
        guard let read = liveComposeRead(
            from: axRoot,
            revisionId: revisionId,
            reader: reader,
            includeTranscriptContext: false,
            useFocusedAncestryFallback: false
        ),
              let surface = ChatGPTSuggestionSurfaceStateBuilder.build(from: read.facts) else {
            return nil
        }
        return ChatGPTNativeMacInjectionTarget(
            surface: surface,
            element: read.candidate.element
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        includeTranscriptContext: Bool = true
    ) -> ChatGPTComposeFacts? {
        let unifiedResolution = unifiedFocusResolution(root: root, reader: reader)
        if candidatePolicy == .unifiedDesktopChat,
           unifiedResolution == nil {
            return nil
        }
        let candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>?
        if let unifiedResolution,
           let focusedEditable = unifiedResolution.focusedEditable {
            candidate = ChatGPTFocusedEditableFinder.focusedCandidate(
                from: focusedEditable,
                transcriptRoot: unifiedResolution.chatTranscriptBoundary,
                reader: reader
            )
        } else {
            candidate = ChatGPTFocusedEditableFinder.find(in: root, reader: reader)
        }
        guard let candidate else {
            recordExtractionFailure(
                phase: "focusedEditableMissing",
                revisionId: revisionId
            )
            return nil
        }
        let transcriptRoots = transcriptRoots(
            for: candidate,
            defaultRoot: candidate.transcriptRoot ?? root,
            reader: reader,
            unifiedBoundary: unifiedResolution?.chatTranscriptBoundary
        )
        return facts(
            from: candidate,
            transcriptRoot: transcriptRoots.preferred,
            fallbackTranscriptRoot: transcriptRoots.fallback,
            revisionId: revisionId,
            reader: reader,
            includeTranscriptContext: includeTranscriptContext
        )
    }

    private func liveComposeRead(
        from root: AXUIElement?,
        revisionId: UInt64,
        reader: LiveAXReader,
        includeTranscriptContext: Bool = true,
        useFocusedAncestryFallback: Bool? = nil
    ) -> ChatGPTLiveComposeRead? {
        guard let root else {
            retainedSurfaceHandle.clear()
            return nil
        }
        let unifiedResolution = unifiedFocusResolution(root: root, reader: reader)
        if candidatePolicy == .unifiedDesktopChat,
           unifiedResolution == nil {
            retainedSurfaceHandle.clear()
            return nil
        }
        let shouldUseFocusedAncestryFallback = useFocusedAncestryFallback ??
            (transcriptScope == .candidateRootWithFocusedAncestryFallback)
        if candidatePolicy == .unrestricted,
           let retainedCandidate = retainedSurfaceHandle.candidate(
               root: root,
               reader: reader,
               traversalTimeout: ChatGPTExtractionDefaults.axTraversalTimeout,
               windowTimeout: ChatGPTExtractionDefaults.axWindowTimeout,
               renewFocusedCandidate:
                   ChatGPTNativeMacSurfaceLeasePolicy.renewFocusedCandidate,
               semanticIdentity:
                   ChatGPTNativeMacSurfaceLeasePolicy.semanticIdentity,
               semanticIdentityMatches:
                   ChatGPTNativeMacSurfaceLeasePolicy.semanticIdentityMatches
           ) {
            let transcriptRoots = transcriptRoots(
                for: retainedCandidate,
                defaultRoot: retainedCandidate.transcriptRoot ?? root,
                reader: reader,
                forceFocusedAncestryFallback: shouldUseFocusedAncestryFallback,
                unifiedBoundary: unifiedResolution?.chatTranscriptBoundary
            )
            if let retainedFacts = facts(
                from: retainedCandidate,
                transcriptRoot: transcriptRoots.preferred,
                fallbackTranscriptRoot: transcriptRoots.fallback,
                revisionId: revisionId,
                reader: reader,
                includeTranscriptContext: includeTranscriptContext
            ),
               retainedSurfaceHandle.validateAndCommit(
                   candidate: retainedCandidate,
                   root: root,
                   reader: reader,
                   traversalTimeout: ChatGPTExtractionDefaults.axTraversalTimeout,
                   windowTimeout: ChatGPTExtractionDefaults.axWindowTimeout,
                   element: { $0.element },
                   renewFocusedCandidate: postReadCandidate,
                   semanticIdentity:
                       ChatGPTNativeMacSurfaceLeasePolicy.semanticIdentity,
                   expectedSurfaceFingerprint: retainedFacts.surfaceID,
                   surfaceFingerprint: { root, candidate, reader in
                       self.postReadSurfaceFingerprint(
                           root: root,
                           candidate: candidate,
                           reader: reader,
                           forceFocusedAncestryFallback:
                               shouldUseFocusedAncestryFallback
                       )
                   },
                   semanticIdentityMatches:
                       ChatGPTNativeMacSurfaceLeasePolicy.semanticIdentityMatches
               ) {
                return ChatGPTLiveComposeRead(
                    candidate: retainedCandidate,
                    facts: retainedFacts
                )
            }
            retainedSurfaceHandle.clear()
        }

        let candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>?
        if let unifiedResolution,
           let focusedEditable = unifiedResolution.focusedEditable {
            candidate = ChatGPTFocusedEditableFinder.focusedCandidate(
                from: focusedEditable,
                transcriptRoot: unifiedResolution.chatTranscriptBoundary,
                reader: reader
            )
        } else {
            candidate = ChatGPTFocusedEditableFinder.find(in: root, reader: reader)
        }
        guard let candidate else {
            retainedSurfaceHandle.clear()
            recordExtractionFailure(
                phase: "focusedEditableMissing",
                revisionId: revisionId
            )
            return nil
        }
        let transcriptRoots = transcriptRoots(
            for: candidate,
            defaultRoot: candidate.transcriptRoot ?? root,
            reader: reader,
            forceFocusedAncestryFallback: shouldUseFocusedAncestryFallback,
            unifiedBoundary: unifiedResolution?.chatTranscriptBoundary
        )
        guard let facts = facts(
            from: candidate,
            transcriptRoot: transcriptRoots.preferred,
            fallbackTranscriptRoot: transcriptRoots.fallback,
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
            traversalTimeout: ChatGPTExtractionDefaults.axTraversalTimeout,
            windowTimeout: ChatGPTExtractionDefaults.axWindowTimeout,
            element: { $0.element },
            renewFocusedCandidate: postReadCandidate,
            semanticIdentity:
                ChatGPTNativeMacSurfaceLeasePolicy.semanticIdentity,
            expectedSurfaceFingerprint: facts.surfaceID,
            surfaceFingerprint: { root, candidate, reader in
                self.postReadSurfaceFingerprint(
                    root: root,
                    candidate: candidate,
                    reader: reader,
                    forceFocusedAncestryFallback:
                        shouldUseFocusedAncestryFallback
                )
            },
            semanticIdentityMatches:
                ChatGPTNativeMacSurfaceLeasePolicy.semanticIdentityMatches
        ) else {
            return nil
        }
        if candidatePolicy != .unrestricted {
            retainedSurfaceHandle.clear()
        }
        return ChatGPTLiveComposeRead(
            candidate: candidate,
            facts: facts
        )
    }

    private func postReadCandidate(
        root: AXUIElement,
        element: AXUIElement,
        reader: LiveAXReader
    ) -> ChatGPTFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>? {
        guard candidatePolicy == .unifiedDesktopChat else {
            return ChatGPTNativeMacSurfaceLeasePolicy.renewFocusedCandidate(
                root: root,
                element: element,
                reader: reader
            )
        }
        guard let resolution = unifiedFocusResolution(root: root, reader: reader),
              let focusedEditable = resolution.focusedEditable else {
            return nil
        }
        return ChatGPTFocusedEditableFinder.focusedCandidate(
            from: focusedEditable,
            transcriptRoot: resolution.chatTranscriptBoundary,
            reader: reader
        )
    }

    private func transcriptRoots<Reader: AXReading>(
        for candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        defaultRoot: Reader.Element?,
        reader: Reader,
        forceFocusedAncestryFallback: Bool? = nil,
        unifiedBoundary: Reader.Element? = nil
    ) -> ChatGPTTranscriptRoots<Reader.Element> {
        switch transcriptScope {
        case .candidateRoot:
            if forceFocusedAncestryFallback == true {
                return ChatGPTTranscriptRoots(
                    preferred: defaultRoot,
                    fallback: focusedAncestryTranscriptRoot(
                        from: candidate.element,
                        reader: reader
                    )
                )
            }
            return ChatGPTTranscriptRoots(preferred: defaultRoot, fallback: nil)
        case .candidateRootWithFocusedAncestryFallback:
            return ChatGPTTranscriptRoots(
                preferred: defaultRoot,
                fallback: focusedAncestryTranscriptRoot(
                    from: candidate.element,
                    reader: reader
                )
            )
        case .focusedUnifiedChatBoundary:
            return ChatGPTTranscriptRoots(
                preferred: unifiedBoundary ?? OpenAIDesktopSurfaceRouter.focusedChatTranscriptBoundary(
                    from: candidate.element,
                    reader: reader
                ),
                fallback: nil
            )
        }
    }

    private func facts<Reader: AXReading>(
        from candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        transcriptRoot: Reader.Element?,
        fallbackTranscriptRoot: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        includeTranscriptContext: Bool = true
    ) -> ChatGPTComposeFacts? {
        guard let rawDraft = reader.stringAttribute(
            kAXValueAttribute,
            from: candidate.element,
            timeout: ChatGPTExtractionDefaults.axSurfaceReadTimeout
        ) else {
            recordExtractionFailure(
                phase: "rawDraftMissing",
                revisionId: revisionId,
                fields: candidateDiagnosticFields(candidate)
            )
            return nil
        }
        guard let selectedRange = selectedTextRange(from: candidate.element, reader: reader) else {
            recordExtractionFailure(
                phase: "selectedRangeMissing",
                revisionId: revisionId,
                fields: candidateDiagnosticFields(candidate).merging([
                    "rawDraftLength": String(rawDraft.count),
                ]) { existing, _ in existing }
            )
            return nil
        }

        guard let draftRead = ChatGPTComposeDraftExtractor.read(
            rawDraft: rawDraft,
            selectedRange: selectedRange,
            candidate: candidate,
            terminalNewlineRepresentation:
                terminalNewlineRepresentation,
            reader: reader
        ) else {
            recordExtractionFailure(
                phase: "draftRepresentationUnproven",
                revisionId: revisionId,
                fields: candidateDiagnosticFields(candidate).merging([
                    "rawDraftLength": String(rawDraft.count),
                    "selectedRangeLocation":
                        String(selectedRange.location),
                    "selectedRangeLength":
                        String(selectedRange.length),
                ]) { existing, _ in existing }
            )
            return nil
        }
        let draft = draftRead.draft
        let fingerprint = surfaceFingerprint(
            candidate: candidate,
            transcriptRoot: transcriptRoot,
            reader: reader
        )
        let placementRead = ChatGPTPlacementExtractor.extract(
            from: candidate,
            draft: draft,
            selectedRange: selectedRange,
            revisionId: revisionId,
            diagnosticBrowser: diagnosticBrowser,
            diagnosticAppBundleId: diagnosticAppBundleId,
            reader: reader
        )
        let transcriptEvidence = self.transcriptEvidence(
            preferredRoot: transcriptRoot,
            fallbackRoot: fallbackTranscriptRoot,
            composer: candidate.element,
            reader: reader,
            includeTranscriptContext: includeTranscriptContext
        )
        return ChatGPTComposeFacts(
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
            placement: placementRead.placement,
            caretBoundaryProof:
                placementRead.caretBoundaryProof,
            transcriptEvidence: transcriptEvidence
        )
    }

    private func surfaceFingerprint<Reader: AXReading>(
        candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        transcriptRoot: Reader.Element?,
        reader: Reader
    ) -> ChatGPTComposeSurfaceFingerprint {
        let windowTitle = windowTitle(for: candidate.element, reader: reader) ?? ""
        return ChatGPTComposeSurfaceFingerprint(
            surfaceID: ChatGPTSurfaceIdentity.surfaceID(
                role: candidate.role,
                subrole: candidate.subrole,
                description: candidate.description,
                title: candidate.title,
                placeholder: candidate.placeholder,
                identifier: candidate.identifier,
                help: candidate.help,
                windowTitle: windowTitle,
                domClasses: candidate.domClasses,
                instanceDiscriminator: surfaceInstanceDiscriminator(
                    candidate: candidate,
                    transcriptRoot: transcriptRoot,
                    reader: reader
                )
            ),
            windowTitle: windowTitle
        )
    }

    private func postReadSurfaceFingerprint(
        root: AXUIElement,
        candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>,
        reader: LiveAXReader,
        forceFocusedAncestryFallback: Bool
    ) -> String? {
        let unifiedResolution = unifiedFocusResolution(root: root, reader: reader)
        if candidatePolicy == .unifiedDesktopChat,
           unifiedResolution == nil {
            return nil
        }
        let roots = transcriptRoots(
            for: candidate,
            defaultRoot: candidate.transcriptRoot ?? root,
            reader: reader,
            forceFocusedAncestryFallback: forceFocusedAncestryFallback,
            unifiedBoundary: unifiedResolution?.chatTranscriptBoundary
        )
        return surfaceFingerprint(
            candidate: candidate,
            transcriptRoot: roots.preferred,
            reader: reader
        ).surfaceID
    }

    private func unifiedFocusResolution<Reader: AXReading>(
        root: Reader.Element?,
        reader: Reader
    ) -> OpenAIDesktopSurfaceResolution<Reader.Element>? {
        guard candidatePolicy == .unifiedDesktopChat else { return nil }
        let resolution = OpenAIDesktopSurfaceRouter.resolution(in: root, reader: reader)
        return resolution.route == .chatGPT ? resolution : nil
    }

    private func surfaceInstanceDiscriminator<Reader: AXReading>(
        candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        transcriptRoot: Reader.Element?,
        reader: Reader
    ) -> String {
        guard candidatePolicy == .unifiedDesktopChat else { return "" }
        let boundarySubrole = transcriptRoot.flatMap { boundary in
            reader.stringAttribute(
                kAXSubroleAttribute,
                from: boundary,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            )
        } ?? "unresolved-boundary"
        let boundaryIdentity = transcriptRoot.flatMap {
            reader.stableIdentity(of: $0)
        } ?? "unresolved-boundary"
        let windowIdentity = reader.elementAttribute(
            kAXWindowAttribute,
            from: candidate.element,
            timeout: ChatGPTExtractionDefaults.axWindowTimeout
        ).flatMap {
            reader.stableIdentity(of: $0)
        } ?? "unresolved-window"
        return [boundarySubrole, boundaryIdentity, windowIdentity].joined(separator: "|")
    }

    private func transcriptEvidence<Reader: AXReading>(
        preferredRoot: Reader.Element?,
        fallbackRoot: Reader.Element?,
        composer: Reader.Element,
        reader: Reader,
        includeTranscriptContext: Bool
    ) -> SurfaceContextEvidence<[AgentTranscriptMessageEvidence]> {
        guard includeTranscriptContext else {
            // A persistent AX boundary can outlive a ChatGPT conversation.
            // Until the host exposes a verified conversation identifier,
            // skipped reads must fail closed.
            return .notRead(continuityProof: nil)
        }

        let preferredEvidence = transcriptEvidence(
            from: ChatGPTTranscriptExtractor.read(
                in: preferredRoot,
                composer: composer,
                reader: reader
            )
        )
        switch preferredEvidence {
        case .proven, .partial, .provenEmpty:
            return preferredEvidence
        case .notRead:
            return preferredEvidence
        case .unavailable:
            break
        }

        guard fallbackRoot != nil else {
            return preferredEvidence
        }
        let fallbackEvidence = transcriptEvidence(
            from: ChatGPTTranscriptExtractor.read(
                in: fallbackRoot,
                composer: composer,
                reader: reader
            )
        )
        switch fallbackEvidence {
        case .proven, .partial, .provenEmpty:
            return fallbackEvidence
        case .notRead:
            return preferredEvidence
        case .unavailable:
            guard case .unavailable(let preferredUnavailability) =
                    preferredEvidence else {
                return fallbackEvidence
            }
            // A completed search that found no source is weaker than a
            // concrete failure while reading a candidate source. Preserve the
            // stronger failure so diagnostics do not misclassify it as
            // ordinary absence.
            return preferredUnavailability.reason == .sourceMissing
                ? fallbackEvidence
                : preferredEvidence
        }
    }

    private func transcriptEvidence(
        from read: ChatGPTTranscriptRead
    ) -> SurfaceContextEvidence<[AgentTranscriptMessageEvidence]> {
        let proof = SurfaceContextReadProof(
            continuityProof: nil
        )
        switch read {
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

    private func focusedAncestryTranscriptRoot<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var current = reader.elementAttribute(
            kAXParentAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTraversalTimeout
        )
        var nearestWebArea: Reader.Element?
        var depth = 0
        while let ancestor = current,
              depth <= ChatGPTExtractionDefaults.focusPathMaxDepth {
            let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: ancestor,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) ?? ""
            let subrole = reader.stringAttribute(
                kAXSubroleAttribute,
                from: ancestor,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ) ?? ""
            if role == kAXGroupRole as String,
               subrole == "AXLandmarkMain" {
                return ancestor
            }
            if role == "AXWebArea" {
                nearestWebArea = ancestor
            }
            current = reader.elementAttribute(
                kAXParentAttribute,
                from: ancestor,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            )
            depth += 1
        }
        return nearestWebArea
    }

    private func contracts(from facts: ChatGPTComposeFacts) -> ChatGPTNativeMacSurfaceContracts? {
        guard let product = ChatGPTSurfaceProductContractBuilder.build(from: facts) else {
            return nil
        }
        guard let suggestionSurface = ChatGPTSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return ChatGPTNativeMacSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> ChatGPTTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return ChatGPTTextRange(
            location: range.location,
            length: range.length
        )
    }

    private func recordExtractionFailure(
        phase: String,
        revisionId: UInt64?,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        ChatGPTSurfaceDiagnostics.recordExtractionFailure(
            browser: diagnosticBrowser,
            appBundleIdOverride: diagnosticAppBundleId,
            source: "nativeMac",
            phase: phase,
            revisionId: revisionId,
            fields: fields()
        )
    }

    private func windowTitle<Reader: AXReading>(
        for element: Reader.Element,
        reader: Reader
    ) -> String? {
        guard let window = reader.elementAttribute(
            kAXWindowAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axWindowTimeout
        ) else {
            return nil
        }
        return reader.stringAttribute(
            kAXTitleAttribute,
            from: window,
            timeout: ChatGPTExtractionDefaults.axWindowTimeout
        )
    }

    private func candidateDiagnosticFields<Element>(
        _ candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Element>
    ) -> [String: String] {
        [
            "role": candidate.role,
            "subrole": candidate.subrole,
            "description": candidate.description,
            "title": candidate.title,
            "placeholder": candidate.placeholder,
            "identifier": candidate.identifier,
            "domIdentifier": candidate.domIdentifier,
            "help": candidate.help,
            "domClasses": candidate.domClasses.joined(separator: " "),
            "frame": rectDescription(candidate.frame),
        ]
    }

    private func factsDiagnosticFields(_ facts: ChatGPTComposeFacts) -> [String: String] {
        [
            "surfaceID": facts.surfaceID,
            "role": facts.role,
            "subrole": facts.subrole,
            "description": facts.description,
            "title": facts.title,
            "placeholder": facts.placeholder,
            "identifier": facts.identifier,
            "help": facts.help,
            "windowTitle": facts.windowTitle,
            "domClasses": facts.domClasses.joined(separator: " "),
            "rawDraftLength": String(facts.rawDraft.count),
            "draftLength": String(facts.draft.count),
            "draftRepresentation":
                facts.draftRepresentation.rawValue,
            "selectedRangeLocation": String(facts.selectedRange.location),
            "selectedRangeLength": String(facts.selectedRange.length),
            "isCollapsedComposerSelection": String(ChatGPTComposeCurrentness.isCollapsedComposerSelection(facts)),
            "caretBoundaryProof":
                facts.caretBoundaryProof?.rawValue ?? "unproven",
            "hasPlacement": String(facts.placement != nil),
        ]
    }

    private func rectDescription(_ rect: CGRect) -> String {
        [
            rect.origin.x,
            rect.origin.y,
            rect.size.width,
            rect.size.height,
        ].map { String(format: "%.1f", $0) }.joined(separator: ",")
    }
}

private enum ChatGPTTranscriptScope {
    case candidateRoot
    case candidateRootWithFocusedAncestryFallback
    case focusedUnifiedChatBoundary
}

private enum ChatGPTCandidatePolicy: Equatable {
    case unrestricted
    case unifiedDesktopChat
}

private struct ChatGPTTranscriptRoots<Element> {
    let preferred: Element?
    let fallback: Element?
}

private struct ChatGPTLiveComposeRead {
    let candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>
    let facts: ChatGPTComposeFacts
}

private struct ChatGPTComposeSurfaceFingerprint: Equatable {
    let surfaceID: String
    let windowTitle: String
}

private struct ChatGPTNativeMacSurfaceSemanticIdentity: Equatable {
    let role: String
    let subrole: String
    let description: String
    let title: String
    let placeholder: String
    let identifier: String
    let domIdentifier: String
    let help: String
    let domClasses: [String]
}

private enum ChatGPTNativeMacSurfaceLeasePolicy {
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
    ) -> ChatGPTFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>? {
        ChatGPTFocusedEditableFinder.retainedCandidate(
            in: root,
            element: element,
            transcriptRoot: reader.elementAttribute(
                kAXFocusedWindowAttribute,
                from: root,
                timeout: ChatGPTExtractionDefaults.axTraversalTimeout
            ),
            reader: reader
        )
    }

    static func semanticIdentity(
        _ candidate: ChatGPTFocusedEditableFinder
            .FocusedEditableCandidate<AXUIElement>
    ) -> ChatGPTNativeMacSurfaceSemanticIdentity? {
        ChatGPTNativeMacSurfaceSemanticIdentity(
            role: candidate.role,
            subrole: candidate.subrole,
            description: candidate.description,
            title: candidate.title,
            placeholder: candidate.placeholder,
            identifier: candidate.identifier,
            domIdentifier: candidate.domIdentifier,
            help: candidate.help,
            domClasses: candidate.domClasses
        )
    }

    static func semanticIdentityMatches(
        current: ChatGPTNativeMacSurfaceSemanticIdentity,
        retained: ChatGPTNativeMacSurfaceSemanticIdentity
    ) -> Bool {
        guard current.role == retained.role,
              current.subrole == retained.subrole else {
            return false
        }
        if !retained.domIdentifier.isEmpty {
            return current.domIdentifier == retained.domIdentifier
        }
        if !retained.identifier.isEmpty {
            return current.identifier == retained.identifier
        }
        if retained.domClasses.contains("ProseMirror"),
           !current.domClasses.contains("ProseMirror"),
           !current.domClasses.contains("ProseMirror-focused") {
            return false
        }
        if !retained.description.isEmpty,
           current.description != retained.description {
            return false
        }
        if !retained.title.isEmpty,
           current.title != retained.title {
            return false
        }
        if !retained.placeholder.isEmpty,
           current.placeholder != retained.placeholder {
            return false
        }
        if !retained.help.isEmpty,
           current.help != retained.help {
            return false
        }
        return true
    }
}

@_spi(Validation)
public enum ChatGPTSurfaceIdentity {
    public static func surfaceID(
        role: String,
        subrole: String,
        description: String,
        title: String,
        placeholder: String,
        identifier: String,
        help: String,
        windowTitle: String,
        domClasses: [String],
        instanceDiscriminator: String = ""
    ) -> String {
        // Chromium adds this focus-state class after the same composer has
        // already been acquired. Keep it as raw focus evidence, but never let
        // that transient state manufacture a different writing surface.
        let identityDOMClasses = domClasses.filter {
            $0 != "ProseMirror-focused"
        }
        var components = [
            role,
            subrole,
            description,
            title,
            placeholder,
            identifier,
            help,
            windowTitle,
            identityDOMClasses.sorted().joined(separator: " "),
        ]
        if !instanceDiscriminator.isEmpty {
            components.append(instanceDiscriminator)
        }
        return "chatgpt:\(stableHash(components.joined(separator: "\u{1f}")))"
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
