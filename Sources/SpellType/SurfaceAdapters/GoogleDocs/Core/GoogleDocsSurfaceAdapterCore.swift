import ApplicationServices
import CoreGraphics
import Dispatch
import Foundation
import SpellTypeAccessibility
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

private enum GoogleDocsComposeFactsReadAttempt {
    case available(GoogleDocsComposeFacts)
    case retryableUnavailable(reason: String)
    case definitiveUnavailable(reason: String)

    var facts: GoogleDocsComposeFacts? {
        guard case .available(let facts) = self else { return nil }
        return facts
    }
}

private struct GoogleDocsSurfaceRead {
    let reportedSelectedRange: GoogleDocsTextRange
    let selectedRange: GoogleDocsTextRange
    let terminalBoundaryProof: GoogleDocsTerminalBoundaryProof?
    let terminalBoundaryRejection:
        GoogleDocsTerminalBoundaryRejection?
    let draftRead: GoogleDocsDraftRead
    let placementRead: GoogleDocsPlacementRead
    let boundaryResolution: GoogleDocsBoundaryResolution

    var placementExtraction: GoogleDocsPlacementExtraction? {
        placementRead.extraction
    }

    var invalidatesStructuralCandidate: Bool {
        placementRead.invalidatesStructuralCandidate
    }
}

private struct GoogleDocsUncheckedAXRoot: @unchecked Sendable {
    let element: AXUIElement
}

/// Browser-neutral coordinator for Google Docs surface discovery, draft reads,
/// placement proof, and host-specific output authorization.
struct GoogleDocsSurfaceAdapterCore<Host: GoogleDocsSurfaceHost> {
    private let host: Host
    private let liveCandidateCache: GoogleDocsLiveCandidateCache

    private var browserKind: GoogleDocsBrowserKind {
        host.browserKind
    }

    private func structuralDiscoveryStatus()
        -> GoogleDocsStructuralDiscoveryStatus {
        guard host.candidateAccess.cacheMode == .reusable else {
            return .unavailable
        }
        // This gate is intentionally cache-only. The foreground live read
        // validates the bound root and evicts a candidate from another root
        // before Runtime asks again after that read. Requiring a validated
        // host root merely to inspect this in-memory state would add a second
        // browser-route fence to every ordinary character.
        return liveCandidateCache.snapshot() == nil
            ? .required
            : .satisfied
    }

    init(host: Host) {
        self.host = host
        self.liveCandidateCache = GoogleDocsLiveCandidateCache()
    }

    public func invalidateRetainedSurfaceObservation() {
        liveCandidateCache.clear()
    }

    /// This is deliberately a cache-only check. The foreground surface read
    /// remains the authoritative AX validation; prewarming runs only when that
    /// read has no reusable structural candidate or invalidates a stale one.
    @MainActor
    public func requiresStructuralDiscovery() -> Bool {
        if case .required = structuralDiscoveryStatus() {
            return true
        }
        return false
    }

    /// Performs failure-only structural discovery away from the MainActor and
    /// records only reusable surface structure. Draft publication remains
    /// owned by the fenced foreground read.
    @MainActor
    public func prepareStructuralDiscovery(
        from axRoot: AXUIElement?,
        pageURL: String?
    ) async {
        if case .unavailable = structuralDiscoveryStatus() {
            return
        }
        guard let axRoot else { return }
        await prepareStructuralDiscoveryForSupportedHost(
            from: axRoot,
            pageURL: pageURL
        )
    }

    @MainActor
    private func prepareStructuralDiscoveryForSupportedHost(
        from axRoot: AXUIElement,
        pageURL: String?
    ) async {
        #if DEBUG
        var processIdentifier: pid_t = 0
        let pidResult = AXUIElementGetPid(axRoot, &processIdentifier)
        let diagnosticProcessIdentifier = pidResult == .success && processIdentifier > 0
            ? processIdentifier
            : nil
        let startedAt = DispatchTime.now().uptimeNanoseconds
        GoogleDocsSurfaceDiagnostics.recordStructuralDiscovery(
            browserKind: browserKind,
            stage: "started",
            outcome: "pending",
            processIdentifier: diagnosticProcessIdentifier,
            durationMilliseconds: nil
        )
        #endif
        if let cached = liveCandidateCache.snapshot(matching: axRoot) {
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordStructuralDiscovery(
                browserKind: browserKind,
                stage: "completed",
                outcome: "cachePresent",
                processIdentifier: diagnosticProcessIdentifier,
                durationMilliseconds: elapsedMilliseconds(since: startedAt),
                documentID: cached.documentID,
                documentTabID: cached.documentTabID,
                surfaceID: cached.surfaceID
            )
            #endif
            return
        }
        let root = GoogleDocsUncheckedAXRoot(element: axRoot)
        let browserKind = browserKind
        let discoveryPolicy = host.candidateAccess.discoveryPolicy
        let cachedCandidateValidation =
            host.candidateAccess
                .cachedCandidateValidation
        let discoveryTask = Task.detached(priority: .userInitiated) {
            let reader = LiveAXReader()
            guard let candidate = GoogleDocsFocusedEditableFinder.find(
                in: root.element,
                pageURL: pageURL,
                reader: reader,
                browserKind: browserKind,
                discoveryPolicy: discoveryPolicy
            ),
                  GoogleDocsStructuralNodeValidator.hasValidStructuralNodes(
                    in: candidate,
                    validation:
                        cachedCandidateValidation,
                    reader: reader
                  ),
                  let documentID = GoogleDocsBrowserURLPolicy.documentID(
                    from: candidate.pageURL
                  ),
                  let documentTabID = GoogleDocsBrowserURLPolicy.documentTabID(
                    from: candidate.pageURL
                  ) else {
                return nil as GoogleDocsLiveCandidateCache.Entry?
            }
            let surfaceID = GoogleDocsSurfaceIdentity.surfaceID(
                browserKind: browserKind,
                pageURL: candidate.pageURL,
                webAreaTitle: candidate.webAreaTitle,
                composeFrame: candidate.composeFrame
            )
            return GoogleDocsLiveCandidateCache.Entry(
                root: root.element,
                candidate: candidate,
                documentID: documentID,
                documentTabID: documentTabID,
                surfaceID: surfaceID
            )
        }
        let entry = await withTaskCancellationHandler {
            await discoveryTask.value
        } onCancel: {
            discoveryTask.cancel()
        }
        guard !Task.isCancelled else {
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordStructuralDiscovery(
                browserKind: browserKind,
                stage: "completed",
                outcome: "cancelled",
                processIdentifier: diagnosticProcessIdentifier,
                durationMilliseconds: elapsedMilliseconds(since: startedAt)
            )
            #endif
            return
        }
        guard let entry else {
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordStructuralDiscovery(
                browserKind: browserKind,
                stage: "completed",
                outcome: "notFound",
                processIdentifier: diagnosticProcessIdentifier,
                durationMilliseconds: elapsedMilliseconds(since: startedAt)
            )
            #endif
            return
        }
        guard liveCandidateCache.recordIfEmpty(entry) else {
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordStructuralDiscovery(
                browserKind: browserKind,
                stage: "completed",
                outcome: "superseded",
                processIdentifier: diagnosticProcessIdentifier,
                durationMilliseconds: elapsedMilliseconds(since: startedAt),
                documentID: entry.documentID,
                documentTabID: entry.documentTabID,
                surfaceID: entry.surfaceID
            )
            #endif
            return
        }
        #if DEBUG
        GoogleDocsSurfaceDiagnostics.recordStructuralDiscovery(
            browserKind: browserKind,
            stage: "completed",
            outcome: "cached",
            processIdentifier: diagnosticProcessIdentifier,
            durationMilliseconds: elapsedMilliseconds(since: startedAt),
            documentID: entry.documentID,
            documentTabID: entry.documentTabID,
            surfaceID: entry.surfaceID
        )
        #endif
    }

    private func elapsedMilliseconds(since startedAt: UInt64) -> Double {
        let finishedAt = DispatchTime.now().uptimeNanoseconds
        guard finishedAt >= startedAt else { return 0 }
        return Double(finishedAt - startedAt) / 1_000_000
    }

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSurfaceContracts? {
        surfaceContractsRead(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: inputBuffer
        )?.contracts
    }

    public func surfaceContractsRead(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSurfaceContractsRead? {
        surfaceContractsReadAttempt(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: inputBuffer
        ).read
    }

    public func surfaceContractsReadAttempt(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSurfaceContractsReadAttempt {
        let reader = LiveAXReader()
        let facts: GoogleDocsComposeFacts
        switch liveFactsReadAttempt(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: reader
        ) {
        case .available(let availableFacts):
            facts = availableFacts
        case .retryableUnavailable(let reason):
            return .retryableUnavailable(reason: reason)
        case .definitiveUnavailable(let reason):
            return .definitiveUnavailable(reason: reason)
        }
        if facts.isAuthoritativelyEmptyDocument {
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordContractsReadUnavailable(
                facts: facts,
                disposition: "definitive",
                reason: "authoritativeEmptyDocument"
            )
            #endif
            return .definitiveUnavailable(reason: "authoritativeEmptyDocument")
        }
        switch facts.boundaryKind {
        case .midLine, .visualLineEnd, .invalidSelection:
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordContractsReadUnavailable(
                facts: facts,
                disposition: "definitive",
                reason: "unsupportedBoundary:\(facts.boundaryKind.rawValue)"
            )
            #endif
            return .definitiveUnavailable(
                reason: "unsupportedBoundary:\(facts.boundaryKind.rawValue)"
            )
        case .unreadableDocumentText:
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordContractsReadUnavailable(
                facts: facts,
                disposition: "retryable",
                reason: "unreadableDocumentText"
            )
            #endif
            return .retryableUnavailable(reason: "unreadableDocumentText")
        case .hardTextEnd, .inputBufferFallback:
            break
        }
        guard !facts.userDraft.isEmpty else {
            return .retryableUnavailable(reason: "draftUnavailable")
        }
        guard let contracts = contracts(from: facts) else {
            return .retryableUnavailable(reason: "contractBuildUnavailable")
        }
        return .available(
            GoogleDocsSurfaceContractsRead(
                contracts: contracts,
                observation: draftObservation(from: facts)
            )
        )
    }

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: String = "",
        inputBufferSurfaceID: String? = nil,
        inputBufferBaseDraft: String? = nil,
        inputBufferIsAppendOnlySinceBaseDraft: Bool = false
    ) -> GoogleDocsSurfaceContracts? {
        surfaceContracts(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: GoogleDocsScopedInputBuffer(
                text: inputBuffer,
                surfaceID: inputBufferSurfaceID,
                baseDraft: inputBufferBaseDraft,
                isAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft
            )
        )
    }

    public func surfaceProductContract(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: String = "",
        inputBufferSurfaceID: String? = nil,
        inputBufferBaseDraft: String? = nil,
        inputBufferIsAppendOnlySinceBaseDraft: Bool = false
    ) -> GoogleDocsSurfaceProductContract? {
        surfaceContracts(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            inputBufferSurfaceID: inputBufferSurfaceID,
            inputBufferBaseDraft: inputBufferBaseDraft,
            inputBufferIsAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft
        )?.product
    }

    public func suggestionSurfaceState(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: String = "",
        inputBufferSurfaceID: String? = nil,
        inputBufferBaseDraft: String? = nil,
        inputBufferIsAppendOnlySinceBaseDraft: Bool = false
    ) -> SuggestionSurfaceState? {
        suggestionSurfaceRead(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            inputBufferSurfaceID: inputBufferSurfaceID,
            inputBufferBaseDraft: inputBufferBaseDraft,
            inputBufferIsAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft
        )?.surface
    }

    public func suggestionSurfaceRead(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSuggestionSurfaceRead? {
        liveSuggestionSurfaceRead(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: LiveAXReader()
        )
    }

    public func suggestionSurfaceRead(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: String = "",
        inputBufferSurfaceID: String? = nil,
        inputBufferBaseDraft: String? = nil,
        inputBufferIsAppendOnlySinceBaseDraft: Bool = false
    ) -> GoogleDocsSuggestionSurfaceRead? {
        suggestionSurfaceRead(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: GoogleDocsScopedInputBuffer(
                text: inputBuffer,
                surfaceID: inputBufferSurfaceID,
                baseDraft: inputBufferBaseDraft,
                isAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft
            )
        )
    }

    public func canTrackInputBuffer(
        from axRoot: AXUIElement?,
        pageURL: String?
    ) -> Bool {
        inputBufferTrackingProof(
            from: axRoot,
            pageURL: pageURL
        ) != nil
    }

    public func inputBufferTrackingProof(
        from axRoot: AXUIElement?,
        pageURL: String?
    ) -> GoogleDocsInputBufferTrackingProof? {
        let reader = LiveAXReader()
        return liveCandidateResult(
            from: axRoot,
            pageURL: pageURL,
            reader: reader
        ) { candidate, _ in
            inputBufferTrackingProof(from: candidate, reader: reader)
        }
    }

    public func placementProof(
        from axRoot: AXUIElement?,
        pageURL: String?
    ) -> GoogleDocsPlacementProof? {
        let reader = LiveAXReader()
        switch host.candidateAccess.readPath(for: .placement) {
        case .cachedOnly:
            guard let candidateRead = fastLiveCandidateRead(
                from: axRoot,
                expectedPageURL: pageURL,
                expectedDocumentID: nil,
                expectedSurfaceID: nil,
                reader: reader
            ) else {
                return nil
            }
            return placementProof(from: candidateRead.candidate, reader: reader)
        case .cachedThenStructural:
            if let candidateRead = fastLiveCandidateRead(
                from: axRoot,
                expectedPageURL: pageURL,
                expectedDocumentID: nil,
                expectedSurfaceID: nil,
                reader: reader
            ) {
                return placementProof(
                    from: candidateRead.candidate,
                    reader: reader
                )
            }
        case .structural:
            break
        }
        return liveCandidateResult(
            from: axRoot,
            pageURL: pageURL,
            reader: reader
        ) { candidate, _ in
            placementProof(from: candidate, reader: reader)
        }
    }

    public func injectionSurfaceState(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        inputBuffer: GoogleDocsScopedInputBuffer = .empty
    ) -> SuggestionSurfaceState? {
        let reader = LiveAXReader()
        switch host.candidateAccess.readPath(for: .injection(inputBuffer)) {
        case .cachedOnly:
            guard let candidateRead = fastLiveCandidateRead(
                from: axRoot,
                expectedPageURL: pageURL,
                expectedDocumentID: inputBuffer.expectedDocumentID,
                expectedDocumentTabID: inputBuffer.expectedDocumentTabID,
                expectedSurfaceID: inputBuffer.surfaceID,
                reader: reader
            ) else {
                return nil
            }
            return injectionSurfaceState(
                from: candidateRead.candidate,
                revisionId: revisionId,
                currentProof: currentProof,
                renderedProof: renderedProof,
                inputBuffer: inputBuffer,
                reader: reader
            )
        case .cachedThenStructural:
            if let candidateRead = fastLiveCandidateRead(
                from: axRoot,
                expectedPageURL: pageURL,
                expectedDocumentID: inputBuffer.expectedDocumentID,
                expectedDocumentTabID: inputBuffer.expectedDocumentTabID,
                expectedSurfaceID: inputBuffer.surfaceID,
                reader: reader
            ) {
                return injectionSurfaceState(
                    from: candidateRead.candidate,
                    revisionId: revisionId,
                    currentProof: currentProof,
                    renderedProof: renderedProof,
                    inputBuffer: inputBuffer,
                    reader: reader
                )
            }
        case .structural:
            break
        }
        return liveCandidateResult(
            from: axRoot,
            pageURL: pageURL,
            reader: reader
        ) { candidate, _ in
            injectionSurfaceState(
                from: candidate,
                revisionId: revisionId,
                currentProof: currentProof,
                renderedProof: renderedProof,
                inputBuffer: inputBuffer,
                reader: reader
            )
        }
    }

    func projectedProofRenewalAttempt(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsProjectedProofRenewalAttempt {
        guard currentProof.proofKind == .projected,
              currentProof.surfaceID == renderedProof.surfaceID,
              SuggestionTextBytes.equals(
                currentProof.draft,
                renderedProof.draft
              ),
              let processIdentifier = inputBuffer.processIdentifier,
              let projectedSelectionProof =
                inputBuffer.projectedSelectionProof,
              inputBuffer.surfaceID == currentProof.surfaceID,
              projectedSelectionProof.surfaceID ==
                currentProof.surfaceID,
              projectedSelectionProof
                .expectedSemanticEndUTF16Location ==
                currentProof.draft.utf16.count,
              let projectedDraft = projectedDraft(from: inputBuffer),
              SuggestionTextBytes.equals(
                projectedDraft,
                currentProof.draft
              ) else {
            return .notApplicable
        }

        let textMutationSnapshot = HostTextMutationCaptureFence.Snapshot(
            capturedGeneration:
                inputBuffer.hostTextMutationGenerationAtReadStart,
            hostDeliveryGeneration:
                inputBuffer.hostDeliveryGenerationAtReadStart,
            runtimeResolutionGeneration:
                inputBuffer.runtimeResolutionGenerationAtReadStart
        )
        guard textMutationSnapshot.capturedGeneration ==
                textMutationSnapshot.hostDeliveryGeneration,
              textMutationSnapshot.capturedGeneration ==
                textMutationSnapshot.runtimeResolutionGeneration,
              textMutationSnapshot.capturedGeneration ==
                inputBuffer.journaledHostTextMutationGeneration,
              HostTextMutationCaptureFence.snapshot(
                for: processIdentifier
              ) == textMutationSnapshot else {
            return .notApplicable
        }
        let physicalInputSnapshot = HostPhysicalInputCaptureFence.snapshot(
            for: processIdentifier
        )
        guard physicalInputSnapshot.isSettled else {
            return .notApplicable
        }

        let reader = LiveAXReader()
        guard let candidateRead = fastLiveCandidateRead(
            from: axRoot,
            expectedPageURL: pageURL,
            expectedDocumentID: inputBuffer.expectedDocumentID,
            expectedDocumentTabID: inputBuffer.expectedDocumentTabID,
            expectedSurfaceID: currentProof.surfaceID,
            reader: reader
        ) else {
            return .notApplicable
        }
        let attempt = projectedProofRenewalAttempt(
            from: candidateRead.candidate,
            revisionId: revisionId,
            currentProof: currentProof,
            renderedProof: renderedProof,
            projectedSelectionProof: projectedSelectionProof,
            reader: reader
        )
        let stableAttempt = HostPhysicalInputCaptureFence.withStableSnapshot(
            physicalInputSnapshot,
            for: processIdentifier
        ) {
            HostTextMutationCaptureFence.withStableSnapshot(
                textMutationSnapshot,
                for: processIdentifier
            ) {
                attempt
            }
        }
        guard let textStableAttempt = stableAttempt else {
            guard let evidence = attempt.evidence else {
                return .notApplicable
            }
            return .cancelled(
                evidence,
                reason: .physicalInputFenceAdvanced
            )
        }
        guard let stableAttempt = textStableAttempt else {
            guard let evidence = attempt.evidence else {
                return .notApplicable
            }
            return .cancelled(
                evidence,
                reason: .textMutationFenceAdvanced
            )
        }
        return stableAttempt
    }

    public func accessibilityReadiness(
        from axRoot: AXUIElement?,
        pageURL: String?
    ) -> GoogleDocsAccessibilityReadiness {
        let reader = LiveAXReader()
        guard let candidateRead = liveCandidateRead(
            from: axRoot,
            pageURL: pageURL,
            reader: reader
        ) else {
            return .missingFocusedBody
        }
        return accessibilityReadiness(
            from: candidateRead.candidate,
            reader: reader
        )
    }

    private func liveCandidateRead(
        from axRoot: AXUIElement?,
        pageURL: String?,
        reader: LiveAXReader
    ) -> GoogleDocsLiveCandidateRead? {
        guard let root = axRoot else {
            return nil
        }
        guard let candidate = focusedLiveCandidate(
            from: root,
            pageURL: pageURL,
            reader: reader
        ) else {
            return nil
        }
        let cachedEntry = recordLiveCandidate(
            root: root,
            candidate: candidate
        )
        return GoogleDocsLiveCandidateRead(
            root: root,
            candidate: candidate,
            cacheIdentity: cachedEntry?.cacheIdentity
        )
    }

    private func fastLiveCandidateRead(
        from axRoot: AXUIElement?,
        expectedPageURL: String? = nil,
        expectedDocumentID: String?,
        expectedDocumentTabID: String? = nil,
        expectedSurfaceID: String?,
        reader: LiveAXReader
    ) -> GoogleDocsLiveCandidateRead? {
        guard let root = axRoot,
              let cached = liveCandidateCache.snapshot() else {
            return nil
        }
        guard CFEqual(root, cached.root) else {
            liveCandidateCache.clear(ifMatching: cached)
            return nil
        }
        guard let observedPageURL = GoogleDocsBrowserURLPolicy
                .normalizedURLString(
                    reader.stringAttribute(
                        "AXURL",
                        from: cached.candidate.webArea,
                        timeout: GoogleDocsExtractionDefaults
                            .axTraversalTimeout
                    )
                ) else {
            liveCandidateCache.clear(
                ifMatching: cached
            )
            return nil
        }
        let pageURL =
            GoogleDocsBrowserURLPolicy
                .normalizedURLString(
                    expectedPageURL
                ) ??
                observedPageURL
        guard GoogleDocsBrowserURLPolicy
                .identifiesSameDocumentRoute(
                    observedPageURL,
                    as: pageURL
                ),
              let documentID = GoogleDocsBrowserURLPolicy.documentID(
                from: pageURL
              ),
              let documentTabID = GoogleDocsBrowserURLPolicy.documentTabID(
                from: pageURL
              ),
              documentID == cached.documentID,
              documentTabID == cached.documentTabID,
              let focusedElement = reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: root,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ),
              focusChain(
                from: focusedElement,
                contains: cached.candidate.element,
                reader: reader
              ),
              let composeFrame = reader.frame(
                of: cached.candidate.editorElement,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
              ),
              composeFrame.googleDocsIsFiniteNonEmpty else {
            liveCandidateCache.clear(ifMatching: cached)
            return nil
        }

        guard GoogleDocsStructuralNodeValidator.hasValidStructuralNodes(
                in: cached.candidate,
                validation:
                    host.candidateAccess
                        .cachedCandidateValidation,
                validatesInlineStyleControlIdentity: false,
                reader: reader
              ) else {
            liveCandidateCache.clear(ifMatching: cached)
            return nil
        }
        if host.candidateAccess.cachedCandidateValidation ==
                .domIdentifiedEditorStructure {
            guard let caretElement =
                    cached.candidate.caretElement,
                  focusChain(
                    from: caretElement,
                    contains:
                        cached.candidate.editorElement,
                    reader: reader
                  ) else {
                liveCandidateCache.clear(
                    ifMatching: cached
                )
                return nil
            }
        }

        let candidate = GoogleDocsFocusedCandidate(
            element: cached.candidate.element,
            webArea: cached.candidate.webArea,
            editorElement: cached.candidate.editorElement,
            caretElement: cached.candidate.caretElement,
            pageContentElement: cached.candidate.pageContentElement,
            fontFamilyElement: cached.candidate.fontFamilyElement,
            fontSizeElement: cached.candidate.fontSizeElement,
            zoomElement: cached.candidate.zoomElement,
            boldElement: cached.candidate.boldElement,
            italicElement: cached.candidate.italicElement,
            underlineElement: cached.candidate.underlineElement,
            officeEditingFileExtensionElement:
                cached.candidate.officeEditingFileExtensionElement,
            officeEditingOwnershipDiscoveryWasConclusive:
                cached.candidate
                    .officeEditingOwnershipDiscoveryWasConclusive,
            pageURL: pageURL,
            role: cached.candidate.role,
            domIdentifier: cached.candidate.domIdentifier,
            description: cached.candidate.description,
            windowTitle: cached.candidate.windowTitle,
            webAreaTitle: reader.stringAttribute(
                kAXTitleAttribute,
                from: cached.candidate.webArea,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) ?? cached.candidate.webAreaTitle,
            composeFrame: composeFrame,
            accessibilityProof: cached.candidate.accessibilityProof
        )
        let currentSurfaceID = surfaceID(for: candidate)
        guard currentSurfaceID == cached.surfaceID else {
            liveCandidateCache.clear(ifMatching: cached)
            return nil
        }
        // Only after proving that the cache still represents the live route
        // may a caller's older authorization fail without evicting it.
        guard expectedDocumentID.map({ $0 == documentID }) ?? true,
              expectedDocumentTabID.map({ $0 == documentTabID }) ?? true,
              expectedSurfaceID.map({ $0 == currentSurfaceID }) ?? true else {
            return nil
        }
        return GoogleDocsLiveCandidateRead(
            root: root,
            candidate: candidate,
            cacheIdentity: cached.cacheIdentity
        )
    }

    private func focusChain(
        from focusedElement: AXUIElement,
        contains expectedElement: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        var element: AXUIElement? = focusedElement
        var depth = 0
        while let current = element,
              depth < GoogleDocsExtractionDefaults.focusPathMaxDepth {
            if CFEqual(current, expectedElement) {
                return true
            }
            element = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            )
            depth += 1
        }
        return false
    }

    private func recordLiveCandidate(
        root: AXUIElement,
        candidate: GoogleDocsFocusedCandidate
    ) -> GoogleDocsLiveCandidateCache.Entry? {
        guard host.candidateAccess.cacheMode == .reusable,
              let documentID = GoogleDocsBrowserURLPolicy.documentID(
                from: candidate.pageURL
              ),
              let documentTabID = GoogleDocsBrowserURLPolicy.documentTabID(
                from: candidate.pageURL
              ) else {
            return nil
        }
        let entry = GoogleDocsLiveCandidateCache.Entry(
            root: root,
            candidate: candidate,
            documentID: documentID,
            documentTabID: documentTabID,
            surfaceID: surfaceID(for: candidate),
        )
        liveCandidateCache.record(entry)
        return entry
    }

    private func focusedLiveCandidate(
        from root: AXUIElement,
        pageURL: String?,
        reader: LiveAXReader
    ) -> GoogleDocsFocusedCandidate? {
        guard let candidate = GoogleDocsFocusedEditableFinder.find(
            in: root,
            pageURL: pageURL,
            reader: reader,
            browserKind: browserKind,
            discoveryPolicy: host.candidateAccess.discoveryPolicy
        ) else {
            return nil
        }
        return candidate
    }

    private func liveCandidateResult<Result>(
        from axRoot: AXUIElement?,
        pageURL: String?,
        reader: LiveAXReader,
        read: (GoogleDocsFocusedCandidate, AXUIElement) -> Result?
    ) -> Result? {
        guard let candidateRead = liveCandidateRead(
            from: axRoot,
            pageURL: pageURL,
            reader: reader
        ) else {
            return nil
        }
        return read(candidateRead.candidate, candidateRead.root)
    }

    private func liveFacts(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: LiveAXReader
    ) -> GoogleDocsComposeFacts? {
        liveFactsReadAttempt(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: reader
        ).facts
    }

    private func liveFactsReadAttempt(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: LiveAXReader
    ) -> GoogleDocsComposeFactsReadAttempt {
        let resolvedCandidateRead: GoogleDocsLiveCandidateRead
        switch host.candidateAccess.readPath(for: .facts(inputBuffer)) {
        case .cachedOnly:
            guard let candidateRead = fastLiveCandidateRead(
                from: axRoot,
                expectedPageURL: pageURL,
                expectedDocumentID: inputBuffer.expectedDocumentID,
                expectedDocumentTabID: inputBuffer.expectedDocumentTabID,
                expectedSurfaceID: inputBuffer.surfaceID,
                reader: reader
            ) else {
                return .retryableUnavailable(
                    reason: "cachedFocusedEditableUnavailable"
                )
            }
            resolvedCandidateRead = candidateRead
        case .cachedThenStructural:
            guard let candidateRead = fastLiveCandidateRead(
                from: axRoot,
                expectedPageURL: pageURL,
                expectedDocumentID: inputBuffer.expectedDocumentID,
                expectedDocumentTabID: inputBuffer.expectedDocumentTabID,
                expectedSurfaceID: inputBuffer.surfaceID,
                reader: reader
            ) ?? liveCandidateRead(
                from: axRoot,
                pageURL: pageURL,
                reader: reader
            ) else {
                return .retryableUnavailable(reason: "focusedEditableUnavailable")
            }
            resolvedCandidateRead = candidateRead
        case .structural:
            guard let candidateRead = liveCandidateRead(
                from: axRoot,
                pageURL: pageURL,
                reader: reader
            ) else {
                return .retryableUnavailable(reason: "focusedEditableUnavailable")
            }
            resolvedCandidateRead = candidateRead
        }
        let candidate = resolvedCandidateRead.candidate
        guard validateExpectedDocumentRoute(
            for: candidate,
            revisionId: revisionId,
            inputBuffer: inputBuffer
        ) else {
            return .retryableUnavailable(reason: "documentRouteMismatch")
        }
        guard let selectedRange = selectedTextRange(
            from: candidate.element,
            reader: reader
        ) else {
            return .retryableUnavailable(reason: "selectedRangeUnavailable")
        }
        guard isValidCollapsedSelection(selectedRange) else {
            #if DEBUG
            GoogleDocsSurfaceDiagnostics.recordContractsReadInvalidSelection(
                browserKind: browserKind,
                revisionId: revisionId,
                selectedRange: selectedRange,
                role: candidate.role,
                description: candidate.description
            )
            #endif
            return .definitiveUnavailable(reason: "invalidSelection")
        }
        guard let facts = facts(
            from: candidate,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            prevalidatedSelectedRange: selectedRange,
            expectedDocumentRouteIsValidated: true,
            reader: reader
        ) else {
            return .retryableUnavailable(reason: "factsUnavailable")
        }
        if facts.invalidatesStructuralCandidate {
            liveCandidateCache.clear(
                ifMatchingCacheIdentity: resolvedCandidateRead.cacheIdentity
            )
        }
        if let clearedIncompleteDiscovery = terminalProofRetry(
            rejection: facts.terminalBoundaryRejection,
            boundaryIsSupported: facts.boundaryKind.isSupported,
            candidate: candidate,
            cacheIdentity: resolvedCandidateRead.cacheIdentity
        ),
           let rejectionReason = facts.terminalBoundaryRejection {
            return .retryableUnavailable(
                reason: clearedIncompleteDiscovery
                    ? "terminalDocumentEndProof:\(rejectionReason.diagnosticReason):discoveryEvicted"
                    : "terminalDocumentEndProof:\(rejectionReason.diagnosticReason)"
            )
        }
        return .available(facts)
    }

    /// Applies the retry directive carried by the neutral rejection contract.
    /// Cache recovery is meaningful only for reusable candidates; an uncached
    /// browser still receives one fresh runtime read for transient AX facts.
    private func terminalProofRetry(
        rejection: GoogleDocsTerminalBoundaryRejection?,
        boundaryIsSupported: Bool,
        candidate: GoogleDocsFocusedCandidate,
        cacheIdentity: UUID?
    ) -> Bool? {
        guard let rejection else { return nil }
        let cleared = liveCandidateCache.clearOfficeEditingDiscovery(
            ifNeededFor: rejection,
            cacheIdentity: cacheIdentity,
            candidate: candidate
        )
        guard rejection.isRetryable,
              !boundaryIsSupported,
              !(
                rejection.cacheRecovery ==
                    .invalidateIncompleteOfficeDiscovery &&
                    candidate.officeEditingFileExtensionElement == nil &&
                    candidate.officeEditingOwnershipDiscoveryWasConclusive
              ) else {
            return nil
        }
        return cleared
    }

    private func liveSuggestionSurfaceRead(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: LiveAXReader
    ) -> GoogleDocsSuggestionSurfaceRead? {
        let candidateRead: GoogleDocsLiveCandidateRead
        switch host.candidateAccess.readPath(for: .suggestion(inputBuffer)) {
        case .cachedOnly:
            guard let cachedCandidateRead = fastLiveCandidateRead(
                from: axRoot,
                expectedPageURL: pageURL,
                expectedDocumentID: inputBuffer.expectedDocumentID,
                expectedDocumentTabID: inputBuffer.expectedDocumentTabID,
                expectedSurfaceID: inputBuffer.surfaceID,
                reader: reader
              ) else {
                return nil
            }
            candidateRead = cachedCandidateRead
        case .cachedThenStructural:
            guard let resolvedCandidateRead = fastLiveCandidateRead(
                from: axRoot,
                expectedPageURL: pageURL,
                expectedDocumentID: inputBuffer.expectedDocumentID,
                expectedDocumentTabID: inputBuffer.expectedDocumentTabID,
                expectedSurfaceID: inputBuffer.surfaceID,
                reader: reader
            ) ?? liveCandidateRead(
                from: axRoot,
                pageURL: pageURL,
                reader: reader
            ) else {
                return nil
            }
            candidateRead = resolvedCandidateRead
        case .structural:
            guard let discoveredCandidateRead = liveCandidateRead(
                from: axRoot,
                pageURL: pageURL,
                reader: reader
            ) else {
                return nil
            }
            candidateRead = discoveredCandidateRead
        }
        let attempt = suggestionSurfaceReadAttempt(
            from: candidateRead.candidate,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: reader
        )
        return GoogleDocsLiveSuggestionSurfaceReadCoordinator.finalize(
            attempt,
            cache: liveCandidateCache,
            cacheIdentity: candidateRead.cacheIdentity,
            candidate: candidateRead.candidate
        )
    }

    @_spi(Validation)
    public func canTrackInputBuffer<Reader: AXReading>(
        from root: Reader.Element?,
        reader: Reader
    ) -> Bool {
        inputBufferTrackingProof(from: root, reader: reader) != nil
    }

    @_spi(Validation)
    public func inputBufferTrackingProof<Reader: AXReading>(
        from root: Reader.Element?,
        reader: Reader
    ) -> GoogleDocsInputBufferTrackingProof? {
        guard let candidate = GoogleDocsFocusedEditableFinder.find(
            in: root,
              reader: reader,
              browserKind: browserKind,
              discoveryPolicy: host.candidateAccess.discoveryPolicy
        ) else {
            return nil
        }
        return inputBufferTrackingProof(from: candidate, reader: reader)
    }

    private func inputBufferTrackingProof<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> GoogleDocsInputBufferTrackingProof? {
        guard let selectedRange = selectedTextRange(from: candidate.element, reader: reader),
              isValidCollapsedSelection(selectedRange) else {
            return nil
        }
        let surfaceID = surfaceID(for: candidate)
        switch host.truthMode.inputTrackingValidation {
        case .placementAndDocumentEnd:
            guard placementExtraction(
                    from: candidate,
                    selectedRange: selectedRange,
                    surfaceID: surfaceID,
                    reader: reader
                  ) != nil,
                  canTrackInputBufferAtSupportedDocumentEnd(
                from: candidate,
                selectedRange: selectedRange,
                reader: reader
            ) else {
                return nil
            }
        case .exactProjectedBoundary:
            guard canTrackInputBufferAtExactProjectedBoundary(
                from: candidate,
                selectedRange: selectedRange,
                reader: reader
            ) else {
                return nil
            }
        }
        guard hasRequiredAccessibilitySupport(candidate) else {
            return nil
        }
        return GoogleDocsInputBufferTrackingProof(
            surfaceID: surfaceID
        )
    }

    @_spi(Validation)
    public func placementProof<Reader: AXReading>(
        from root: Reader.Element?,
        reader: Reader
    ) -> GoogleDocsPlacementProof? {
        guard let candidate = GoogleDocsFocusedEditableFinder.find(
            in: root,
            reader: reader,
              browserKind: browserKind,
              discoveryPolicy: host.candidateAccess.discoveryPolicy
        ) else {
            return nil
        }
        return placementProof(from: candidate, reader: reader)
    }

    private func placementProof<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> GoogleDocsPlacementProof? {
        guard hasRequiredAccessibilitySupport(candidate),
              let selectedRange = selectedTextRange(from: candidate.element, reader: reader),
              isValidCollapsedSelection(selectedRange) else {
            return nil
        }
        let surfaceID = surfaceID(for: candidate)
        guard let placement = placementExtraction(
                from: candidate,
                selectedRange: selectedRange,
                surfaceID: surfaceID,
                reader: reader
              )?.placement else {
            return nil
        }
        return GoogleDocsPlacementProof(
            surfaceID: surfaceID,
            placement: placement
        )
    }

    @_spi(Validation)
    public func injectionSurfaceState<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        inputBuffer: GoogleDocsScopedInputBuffer = .empty,
        reader: Reader
    ) -> SuggestionSurfaceState? {
        guard host.injectionMode == .exactHostProjection,
              currentProof.surfaceID == renderedProof.surfaceID,
              let candidate = GoogleDocsFocusedEditableFinder.find(
                in: root,
                reader: reader,
                browserKind: browserKind,
                discoveryPolicy: host.candidateAccess.discoveryPolicy
              ) else {
            return nil
        }
        return injectionSurfaceState(
            from: candidate,
            revisionId: revisionId,
            currentProof: currentProof,
            renderedProof: renderedProof,
            inputBuffer: inputBuffer,
            reader: reader
        )
    }

    private func injectionSurfaceState<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: Reader
    ) -> SuggestionSurfaceState? {
        guard currentProof.surfaceID == renderedProof.surfaceID,
              hasRequiredAccessibilitySupport(candidate),
              let selectedRange = selectedTextRange(from: candidate.element, reader: reader),
              isValidCollapsedSelection(selectedRange) else {
            return nil
        }
        let surfaceID = surfaceID(for: candidate)
        guard surfaceID == currentProof.surfaceID else {
            return nil
        }
        if case .projected = host.truthMode.projectionReadMode(
            for: inputBuffer
        ) {
            return projectedInjectionSurfaceState(
                from: candidate,
                selectedRange: selectedRange,
                surfaceID: surfaceID,
                revisionId: revisionId,
                currentProof: currentProof,
                renderedProof: renderedProof,
                inputBuffer: inputBuffer,
                reader: reader
            )
        }
        return authoritativeInjectionSurfaceRead(
            from: candidate,
            selectedRange: selectedRange,
            surfaceID: surfaceID,
            revisionId: revisionId,
            reader: reader
        )?.surface
    }

    /// Produces a complete live Docs observation. Consumers still compare its
    /// exact draft, surface, placement, and capture fences against their own
    /// authorization before rendering or mutating the host.
    private func authoritativeInjectionSurfaceRead<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        surfaceID: String,
        revisionId: UInt64,
        reader: Reader
    ) -> GoogleDocsSuggestionSurfaceRead? {
        let selectionResolution = selectionResolution(
            from: candidate,
            reportedSelectedRange: selectedRange,
            reader: reader
        )
        guard let draft = directInjectionDraft(
            from: candidate,
            selectedRange: selectionResolution.semanticSelectedRange,
            rawAXDocumentText: selectionResolution.rawAXDocumentText,
            reader: reader
        ) else {
            return nil
        }
        guard let placement = placementExtraction(
            from: candidate,
            selectedRange: selectedRange,
            documentText: draft,
            documentSelectedRange: GoogleDocsTextRange(
                location: draft.utf16.count,
                length: 0
            ),
            terminalMarkerAuthorization: .resolved(
                terminalBoundaryMarkerIdentifier(
                    from: selectionResolution
                )
            ),
            surfaceID: surfaceID,
            reader: reader
        )?.placement else {
            return nil
        }
        let terminalMarkerIdentifier = terminalBoundaryMarkerIdentifier(
            from: selectionResolution
        )
        guard let rawAXDocumentText = selectionResolution.rawAXDocumentText ??
                GoogleDocsDraftExtractor.directFocusedDocumentText(
                    from: candidate,
                    reader: reader
                ) else {
            return nil
        }
        let boundaryResolution = composeBoundaryResolution(
            from: candidate,
            selectedRange: selectionResolution.semanticSelectedRange,
            rawAXDocumentText: rawAXDocumentText,
            documentTextSource: .documentTextArea,
            draftSource: .verifiedAXDocumentText,
            inputBuffer: "",
            placement: placement,
            terminalBoundaryProof:
                selectionResolution.terminalBoundaryProof,
            reader: reader
        )
        guard boundaryResolution.boundaryKind.isSupported,
              terminalSelectionRemainedStable(
                selectionResolution,
                candidate: candidate,
                reader: reader
              ),
              SuggestionTextBytes.equals(
                GoogleDocsDraftExtractor.directFocusedDocumentText(
                    from: candidate,
                    reader: reader
                ),
                Optional(rawAXDocumentText)
              ) else {
            return nil
        }
        let selectionProjectionAnchor = host.truthMode
            .makeSelectionProjectionAnchor(
                reportedSelectedRange: selectedRange,
                rawSemanticSelectedRange:
                    selectionResolution.semanticSelectedRange,
                userDraft: draft,
                draftSource: .verifiedAXDocumentText,
                boundaryKind: boundaryResolution.boundaryKind,
                placement: placement,
                terminalMarkerIdentifier: terminalMarkerIdentifier
            )
        return GoogleDocsSuggestionSurfaceRead(
            surface: SuggestionSurfaceState(
                surfaceID: surfaceID,
                revisionId: revisionId,
                draft: draft,
                placement: placement,
                canInject: true
            ),
            draftSource: .verifiedAXDocumentText,
            selectionProjectionAnchor: selectionProjectionAnchor
        )
    }

    private func projectedProofRenewalAttempt<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        projectedSelectionProof: GoogleDocsProjectedSelectionProof,
        reader: Reader
    ) -> GoogleDocsProjectedProofRenewalAttempt {
        guard hasRequiredAccessibilitySupport(candidate),
              let selectedRange = selectedTextRange(
                from: candidate.element,
                reader: reader
              ),
              isValidCollapsedSelection(selectedRange),
              surfaceID(for: candidate) == currentProof.surfaceID,
              selectedRange.location != projectedSelectionProof
                .expectedReportedSelectionUTF16Location else {
            return .notApplicable
        }

        func evidence(
            authoritativeReadOutcome: String,
            exactDraftMatch: Bool?
        ) -> GoogleDocsProjectedProofRenewalEvidence {
            GoogleDocsProjectedProofRenewalEvidence(
                trigger: "reportedSelectionAnchorMismatch",
                reportedSelectedRange: selectedRange,
                expectedReportedSelectionUTF16Location:
                    projectedSelectionProof
                        .expectedReportedSelectionUTF16Location,
                expectedSemanticEndUTF16Location:
                    projectedSelectionProof
                        .expectedSemanticEndUTF16Location,
                authoritativeReadOutcome: authoritativeReadOutcome,
                exactDraftMatch: exactDraftMatch
            )
        }

        guard let read = authoritativeInjectionSurfaceRead(
            from: candidate,
            selectedRange: selectedRange,
            surfaceID: currentProof.surfaceID,
            revisionId: revisionId,
            reader: reader
        ) else {
            return .rejected(evidence(
                authoritativeReadOutcome: "unavailable",
                exactDraftMatch: nil
            ))
        }
        let exactDraftMatch = SuggestionTextBytes.equals(
            read.surface.draft,
            currentProof.draft
        ) && SuggestionTextBytes.equals(
            read.surface.draft,
            renderedProof.draft
        )
        guard exactDraftMatch else {
            return .rejected(evidence(
                authoritativeReadOutcome: "verifiedAXDraftMismatch",
                exactDraftMatch: false
            ))
        }
        guard read.observation.selectionProjectionAnchor != nil else {
            return .rejected(evidence(
                authoritativeReadOutcome: "selectionProjectionAnchorMissing",
                exactDraftMatch: true
            ))
        }
        return .available(
            read,
            evidence(
                authoritativeReadOutcome: "verifiedAXObservation",
                exactDraftMatch: true
            )
        )
    }

    /// Renews the host's injection proof from the same verified physical-to-
    /// semantic selection anchor used by projected surface reads. This avoids
    /// recursively scanning the Docs accessibility tree on the synchronous Tab
    /// path while still rejecting any route, focus, caret, draft, or raw-input
    /// change.
    private func projectedInjectionSurfaceState<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        surfaceID: String,
        revisionId: UInt64,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: Reader
    ) -> SuggestionSurfaceState? {
        guard SuggestionTextBytes.equals(
                currentProof.draft,
                renderedProof.draft
              ),
              let expectedDocumentID = inputBuffer.expectedDocumentID,
              let expectedDocumentTabID = inputBuffer.expectedDocumentTabID,
              GoogleDocsBrowserURLPolicy.documentID(
                from: candidate.pageURL
              ) == expectedDocumentID,
              GoogleDocsBrowserURLPolicy.documentTabID(
                from: candidate.pageURL
              ) == expectedDocumentTabID,
              inputBuffer.surfaceID == surfaceID,
              let processIdentifier = inputBuffer.processIdentifier,
              let selectionProof = inputBuffer.projectedSelectionProof,
              selectionProof.surfaceID == surfaceID,
              selectedRange.location ==
                selectionProof.expectedReportedSelectionUTF16Location,
              let projectedDraft = projectedDraft(from: inputBuffer),
              SuggestionTextBytes.equals(
                projectedDraft,
                currentProof.draft
              ),
              projectedDraft.utf16.count ==
                selectionProof.expectedSemanticEndUTF16Location,
              let focusedAXDocumentText =
                GoogleDocsDraftExtractor.directFocusedDocumentText(
                    from: candidate,
                    reader: reader
                ),
              SuggestionTextBytes.equals(
                GoogleDocsAXTextAnchor.projectedTerminalCaretPrefix(
                    in: focusedAXDocumentText,
                    semanticSelectedRange: GoogleDocsTextRange(
                        location:
                            selectionProof
                                .expectedRawAXSemanticEndUTF16Location,
                        length: 0
                    ),
                    terminalMarkerIdentifier:
                        selectionProof.terminalMarkerIdentifier
                ).map(GoogleDocsDraftExtractor.normalizeAXDocumentText),
                Optional(projectedDraft)
              ) else {
            return nil
        }

        let captureSnapshot = HostTextMutationCaptureFence.Snapshot(
            capturedGeneration:
                inputBuffer.hostTextMutationGenerationAtReadStart,
            hostDeliveryGeneration:
                inputBuffer.hostDeliveryGenerationAtReadStart,
            runtimeResolutionGeneration:
                inputBuffer.runtimeResolutionGenerationAtReadStart
        )
        guard captureSnapshot.capturedGeneration ==
                captureSnapshot.hostDeliveryGeneration,
              captureSnapshot.capturedGeneration ==
                captureSnapshot.runtimeResolutionGeneration,
              captureSnapshot.capturedGeneration ==
                inputBuffer.journaledHostTextMutationGeneration,
              HostTextMutationCaptureFence.snapshot(
                for: processIdentifier
              ) == captureSnapshot else {
            return nil
        }

        let normalizedDraftRange = GoogleDocsTextRange(
            location: selectionProof.expectedSemanticEndUTF16Location,
            length: 0
        )
        let rawAXSemanticRange = GoogleDocsTextRange(
            location:
                selectionProof.expectedRawAXSemanticEndUTF16Location,
            length: 0
        )
        guard let placementExtraction = placementExtraction(
            from: candidate,
            selectedRange: selectedRange,
            documentText: projectedDraft,
            documentSelectedRange: normalizedDraftRange,
            terminalMarkerAuthorization: .resolved(
                selectionProof.terminalMarkerIdentifier
            ),
            surfaceID: surfaceID,
            reader: reader
        ) else {
            return nil
        }
        let boundaryResolution = composeBoundaryResolution(
            from: candidate,
            selectedRange: rawAXSemanticRange,
            rawAXDocumentText: focusedAXDocumentText,
            documentTextSource: .documentTextArea,
            draftSource: .verifiedAXDocumentText,
            inputBuffer: inputBuffer.text,
            placement: placementExtraction.placement,
            projectedTerminalMarkerIdentifier:
                selectionProof.terminalMarkerIdentifier,
            reader: reader
        )
        guard boundaryResolution.boundaryKind.isSupported else {
            return nil
        }
        guard projectedDocumentStateRemainedStable(
            candidate: candidate,
            reportedSelectedRange: selectedRange,
            rawAXDocumentText: focusedAXDocumentText,
            rawAXSemanticEndUTF16Location:
                selectionProof.expectedRawAXSemanticEndUTF16Location,
            terminalMarkerIdentifier:
                selectionProof.terminalMarkerIdentifier,
            reader: reader
        ) else {
            return nil
        }

        return HostTextMutationCaptureFence.withStableSnapshot(
            captureSnapshot,
            for: processIdentifier
        ) {
            SuggestionSurfaceState(
                surfaceID: surfaceID,
                revisionId: revisionId,
                surroundingContextObservationRevision:
                    currentProof
                        .surroundingContextObservationRevision,
                draft: projectedDraft,
                placement: placementExtraction.placement,
                canInject: true,
                proofKind: currentProof.proofKind,
                projectionBaseDraft: currentProof.projectionBaseDraft
            )
        }
    }

    private func projectedDraft(
        from inputBuffer: GoogleDocsScopedInputBuffer
    ) -> String? {
        guard let baseDraft = inputBuffer.baseDraft else { return nil }
        if inputBuffer.isAppendOnlySinceBaseDraft {
            return baseDraft + inputBuffer.text
        }
        guard inputBuffer.text.isEmpty else { return nil }
        return baseDraft
    }

    @_spi(Validation)
    public func accessibilityReadiness<Reader: AXReading>(
        from root: Reader.Element?,
        reader: Reader
    ) -> GoogleDocsAccessibilityReadiness {
        guard let candidate = GoogleDocsFocusedEditableFinder.find(
            in: root,
            reader: reader,
            requiresBrailleSupport: false,
            browserKind: browserKind,
            discoveryPolicy: host.candidateAccess.discoveryPolicy
        ) else {
            return .missingFocusedBody
        }

        return accessibilityReadiness(from: candidate, reader: reader)
    }

    private func accessibilityReadiness<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> GoogleDocsAccessibilityReadiness {

        let selectedRange = selectedTextRange(from: candidate.element, reader: reader)
        let hasCollapsedSelection = selectedRange.map(isValidCollapsedSelection)
        let selectionResolution = selectedRange.map {
            self.selectionResolution(
                from: candidate,
                reportedSelectedRange: $0,
                reader: reader
            )
        }
        let axDocumentTextRead = GoogleDocsDraftExtractor.readableAXDocumentTextRead(
            from: candidate,
            reader: reader
        )
        let rawAXDocumentText = axDocumentTextRead?.text
        let surfaceID = surfaceID(for: candidate)
        let placement: GoogleDocsPlacementExtraction? = selectedRange.flatMap { range in
            guard isValidCollapsedSelection(range) else {
                return nil
            }
            switch selectionResolution?.placementDocumentContext ??
                .hostDefault {
            case .verifiedDocument(
                let text,
                let documentSelectedRange,
                let terminalMarkerIdentifier
            ):
                return placementExtraction(
                    from: candidate,
                    selectedRange: range,
                    documentText: text,
                    documentSelectedRange: documentSelectedRange,
                    terminalMarkerAuthorization: .resolved(
                        terminalMarkerIdentifier
                    ),
                    surfaceID: surfaceID,
                    reader: reader
                )
            case .hostDefault:
                return placementExtraction(
                    from: candidate,
                    selectedRange: range,
                    surfaceID: surfaceID,
                    reader: reader
                )
            case .unavailable:
                return nil
            }
        }
        let boundaryKind: GoogleDocsComposeBoundaryKind = {
            guard let rawAXDocumentText,
                  let selectedRange,
                  isValidCollapsedSelection(selectedRange) else {
                return .invalidSelection
            }
            if selectionResolution?.terminalBoundaryProof != nil,
               !SuggestionTextBytes.equals(
                selectionResolution?.rawAXDocumentText,
                Optional(rawAXDocumentText)
               ) {
                return .midLine
            }
            let resolution = composeBoundaryResolution(
                from: candidate,
                selectedRange: selectionResolution?.semanticSelectedRange ??
                    selectedRange,
                rawAXDocumentText: rawAXDocumentText,
                documentTextSource:
                    axDocumentTextRead?.source ?? .none,
                draftSource: .verifiedAXDocumentText,
                inputBuffer: "",
                placement: placement?.placement,
                terminalBoundaryProof:
                    selectionResolution?.terminalBoundaryProof,
                reader: reader
            )
            return resolution.boundaryKind
        }()
        var missingReasons: [String] = []
        if selectedRange == nil {
            missingReasons.append("selectedTextRange")
        } else if hasCollapsedSelection != true {
            missingReasons.append("collapsedSelection")
        }
        if rawAXDocumentText == nil {
            missingReasons.append("readableDocumentText")
        }
        if placement == nil {
            missingReasons.append("caretPlacement")
        }
        let hasRequiredAccessibilitySupport = hasRequiredAccessibilitySupport(candidate)
        if !hasRequiredAccessibilitySupport {
            missingReasons.append("brailleSupport")
        }
        if !boundaryKind.isSupported {
            missingReasons.append("documentEnd")
        }

        return GoogleDocsAccessibilityReadiness(
            hasFocusedBody: true,
            hasCollapsedSelection: hasCollapsedSelection == true,
            hasReadableDocumentText: rawAXDocumentText != nil,
            hasPlacement: placement != nil,
            hasBrailleSupport: hasRequiredAccessibilitySupport,
            isAtSupportedDocumentEnd: boundaryKind.isSupported,
            surfaceID: surfaceID,
            missingReasons: missingReasons
        )
    }

    private func canTrackInputBufferAtSupportedDocumentEnd<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        reader: Reader
    ) -> Bool {
        let selectionResolution = selectionResolution(
            from: candidate,
            reportedSelectedRange: selectedRange,
            reader: reader
        )
        guard let rawAXDocumentText = GoogleDocsDraftExtractor
            .readableAXDocumentText(
                from: candidate,
                reader: reader
            ),
              selectionResolution.terminalBoundaryProof == nil ||
                SuggestionTextBytes.equals(
                    selectionResolution.rawAXDocumentText,
                    Optional(rawAXDocumentText)
                ) else {
            return false
        }
        let boundaryResolution = composeBoundaryResolution(
            from: candidate,
            selectedRange: selectionResolution.semanticSelectedRange,
            rawAXDocumentText: rawAXDocumentText,
            documentTextSource: .documentTextArea,
            draftSource: .verifiedAXDocumentText,
            inputBuffer: "",
            placement: nil,
            terminalBoundaryProof:
                selectionResolution.terminalBoundaryProof,
            reader: reader
        )
        return boundaryResolution.boundaryKind.isSupported &&
            terminalSelectionRemainedStable(
                selectionResolution,
                candidate: candidate,
                reader: reader
            )
    }

    private func canTrackInputBufferAtExactProjectedBoundary<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        reader: Reader
    ) -> Bool {
        let selectionResolution = selectionResolution(
            from: candidate,
            reportedSelectedRange: selectedRange,
            reader: reader
        )
        guard let axDocumentTextRead = GoogleDocsDraftExtractor.readableAXDocumentTextRead(
            from: candidate,
            reader: reader
        ) else {
            return GoogleDocsComposeCurrentness.textBoundaryKind(
                rawAXDocumentText: "",
                selectedRange: selectedRange,
                allowsMissingDocumentText: true
            ).isSupported
        }
        let rawAXDocumentText = axDocumentTextRead.text
        if let proofRawAXDocumentText = selectionResolution.rawAXDocumentText,
           selectionResolution.terminalBoundaryProof != nil,
           !SuggestionTextBytes.equals(
            rawAXDocumentText,
            proofRawAXDocumentText
           ) {
            return false
        }
        guard let rawPrefix = GoogleDocsAXTextAnchor.rawCaretPrefix(
            in: rawAXDocumentText,
            selectedRange: selectionResolution.semanticSelectedRange
        ) else {
            return false
        }
        let normalizedPrefix = GoogleDocsDraftExtractor
            .normalizeAXDocumentText(rawPrefix)
        let placementExtraction = placementExtraction(
            from: candidate,
            selectedRange: selectedRange,
            documentText: normalizedPrefix,
            documentSelectedRange: GoogleDocsTextRange(
                location: normalizedPrefix.utf16.count,
                length: 0
            ),
            terminalMarkerAuthorization: .resolved(
                terminalBoundaryMarkerIdentifier(
                    from: selectionResolution
                )
            ),
            surfaceID: surfaceID(for: candidate),
            reader: reader
        )
        let resolution = composeBoundaryResolution(
            from: candidate,
            selectedRange: selectionResolution.semanticSelectedRange,
            rawAXDocumentText: rawAXDocumentText,
            documentTextSource: axDocumentTextRead.source,
            draftSource: .verifiedAXDocumentText,
            inputBuffer: "",
            placement: placementExtraction?.placement,
            terminalBoundaryProof:
                selectionResolution.terminalBoundaryProof,
            reader: reader
        )
        guard resolution.boundaryKind.isSupported,
              terminalSelectionRemainedStable(
                selectionResolution,
                candidate: candidate,
                reader: reader
              ),
              selectionResolution.terminalBoundaryProof == nil ||
                SuggestionTextBytes.equals(
                    GoogleDocsDraftExtractor.directFocusedDocumentText(
                        from: candidate,
                        reader: reader
                    ),
                    Optional(rawAXDocumentText)
                ) else {
            return false
        }
        return true
    }

    private func composeBoundaryResolution<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        rawAXDocumentText: String,
        documentTextSource: GoogleDocsDocumentTextSource,
        draftSource: GoogleDocsDraftSource,
        inputBuffer: String,
        placement: SuggestionPlacement?,
        terminalBoundaryProof: GoogleDocsTerminalBoundaryProof? = nil,
        projectedTerminalMarkerIdentifier: String? = nil,
        reader: Reader
    ) -> GoogleDocsBoundaryResolution {
        if documentTextSource == .documentTextArea {
            let hasStructuralTerminalProof = terminalBoundaryProof.map {
                $0.semanticSelectedRange == selectedRange &&
                    $0.rawDocumentUTF16Length == rawAXDocumentText.utf16.count &&
                    GoogleDocsAXTextAnchor.hasAuthorizedTerminalMarker(
                        $0.markerIdentifier,
                        atSemanticEndUTF16Location:
                            $0.semanticSelectedRange.location,
                        in: rawAXDocumentText
                    )
            } == true
            let hasProjectedTerminalProof =
                projectedTerminalMarkerIdentifier.map {
                    GoogleDocsAXTextAnchor.hasAuthorizedTerminalMarker(
                        $0,
                        atSemanticEndUTF16Location: selectedRange.location,
                        in: rawAXDocumentText
                    )
                } == true
            let hasAuthorizedHostWhitespaceTail = host.boundaryResolver
                .resolvesWhitespaceTailAsDocumentEnd(
                    rawDocumentText: rawAXDocumentText,
                    selectedRange: selectedRange
                )
            if hasStructuralTerminalProof ||
                hasProjectedTerminalProof ||
                hasAuthorizedHostWhitespaceTail {
                return GoogleDocsBoundaryResolution(
                    boundaryKind: .hardTextEnd,
                    visualProof: nil
                )
            }
        }
        let textBoundary = GoogleDocsComposeCurrentness.textBoundaryKind(
            rawAXDocumentText: rawAXDocumentText,
            selectedRange: selectedRange,
            allowsMissingDocumentText: draftSource == .inputBuffer && !inputBuffer.isEmpty
        )
        return host.boundaryResolver.resolveBoundary(
            textBoundary: textBoundary,
            visualProof: host.boundaryResolver.visualBoundaryProof(
                from: candidate,
                selectedRange: selectedRange,
                rawAXDocumentText: rawAXDocumentText,
                placement: placement,
                reader: reader
            )
        )
    }

    private func composeBoundaryKind<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        rawAXDocumentText: String,
        documentTextSource: GoogleDocsDocumentTextSource = .none,
        draftSource: GoogleDocsDraftSource,
        inputBuffer: String,
        placement: SuggestionPlacement?,
        reader: Reader
    ) -> GoogleDocsComposeBoundaryKind {
        composeBoundaryResolution(
            from: candidate,
            selectedRange: selectedRange,
            rawAXDocumentText: rawAXDocumentText,
            documentTextSource: documentTextSource,
            draftSource: draftSource,
            inputBuffer: inputBuffer,
            placement: placement,
            reader: reader
        ).boundaryKind
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        inputBuffer: String = "",
        inputBufferSurfaceID: String? = nil,
        inputBufferBaseDraft: String? = nil,
        inputBufferIsAppendOnlySinceBaseDraft: Bool = false,
        reader: Reader
    ) -> GoogleDocsSurfaceContracts? {
        surfaceContracts(
            from: root,
            revisionId: revisionId,
            inputBuffer: GoogleDocsScopedInputBuffer(
                text: inputBuffer,
                surfaceID: inputBufferSurfaceID,
                baseDraft: inputBufferBaseDraft,
                isAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft
            ),
            reader: reader
        )
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: Reader
    ) -> GoogleDocsSurfaceContracts? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: reader
        ) else {
            return nil
        }
        return contracts(from: facts)
    }

    @_spi(Validation)
    public func surfaceValidationSnapshot<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        inputBuffer: String = "",
        inputBufferSurfaceID: String? = nil,
        inputBufferBaseDraft: String? = nil,
        inputBufferIsAppendOnlySinceBaseDraft: Bool = false,
        reader: Reader
    ) -> GoogleDocsSurfaceValidationSnapshot? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            inputBuffer: GoogleDocsScopedInputBuffer(
                text: inputBuffer,
                surfaceID: inputBufferSurfaceID,
                baseDraft: inputBufferBaseDraft,
                isAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft
            ),
            reader: reader
        ),
              let contracts = contracts(from: facts) else {
            return nil
        }

        return GoogleDocsSurfaceValidationSnapshot(
            product: contracts.product,
            suggestionSurface: contracts.suggestionSurface,
            role: facts.role,
            domIdentifier: facts.domIdentifier,
            description: facts.description,
            windowTitle: facts.windowTitle,
            webAreaTitle: facts.webAreaTitle,
            accessibilityProof: facts.accessibilityProof,
            rawAXDocumentText: facts.rawAXDocumentText,
            inputBuffer: facts.inputBuffer,
            placementSource: facts.placementSource,
            placementFontSizeSource: facts.placementFontSizeSource
        )
    }

    @_spi(Validation)
    public func visualBoundaryValidationSnapshot<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        inputBuffer: String = "",
        inputBufferSurfaceID: String? = nil,
        inputBufferBaseDraft: String? = nil,
        inputBufferIsAppendOnlySinceBaseDraft: Bool = false,
        reader: Reader
    ) -> GoogleDocsVisualBoundaryValidationSnapshot? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            inputBuffer: GoogleDocsScopedInputBuffer(
                text: inputBuffer,
                surfaceID: inputBufferSurfaceID,
                baseDraft: inputBufferBaseDraft,
                isAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft
            ),
            reader: reader
        ),
              let proof = facts.visualBoundaryProof else {
            return nil
        }

        return GoogleDocsVisualBoundaryValidationSnapshot(
            resolvedBoundaryKind: facts.boundaryKind.rawValue,
            boundaryKind: proof.boundaryKind?.rawValue,
            reason: proof.reason,
            nextTextBoundsSource: proof.nextTextBoundsSource,
            nextTextRect: proof.nextTextRect,
            verticalDelta: proof.verticalDelta,
            horizontalDelta: proof.horizontalDelta
        )
    }

    @_spi(Validation)
    public func suggestionSurfaceState<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        inputBuffer: String = "",
        inputBufferSurfaceID: String? = nil,
        inputBufferBaseDraft: String? = nil,
        inputBufferIsAppendOnlySinceBaseDraft: Bool = false,
        reader: Reader
    ) -> SuggestionSurfaceState? {
        suggestionSurfaceState(
            from: root,
            revisionId: revisionId,
            inputBuffer: GoogleDocsScopedInputBuffer(
                text: inputBuffer,
                surfaceID: inputBufferSurfaceID,
                baseDraft: inputBufferBaseDraft,
                isAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft
            ),
            reader: reader
        )
    }

    @_spi(Validation)
    public func suggestionSurfaceState<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: Reader
    ) -> SuggestionSurfaceState? {
        suggestionSurfaceRead(
            from: root,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: reader
        )?.surface
    }

    @_spi(Validation)
    public func suggestionSurfaceRead<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: Reader
    ) -> GoogleDocsSuggestionSurfaceRead? {
        guard let candidate = GoogleDocsFocusedEditableFinder.find(
                in: root,
                reader: reader,
                browserKind: browserKind,
                discoveryPolicy: host.candidateAccess.discoveryPolicy
              ) else {
            guard shouldAttemptProjectedSurfaceRead(inputBuffer) else {
                return nil
            }
            return rejectProjectedSurfaceRead(
                "missingFocusedEditable",
                revisionId: revisionId,
                inputBuffer: inputBuffer
            )
        }
        return suggestionSurfaceRead(
            from: candidate,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: reader
        )
    }

    private func suggestionSurfaceRead<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: Reader
    ) -> GoogleDocsSuggestionSurfaceRead? {
        suggestionSurfaceReadAttempt(
            from: candidate,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: reader
        ).read
    }

    private func suggestionSurfaceReadAttempt<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: Reader
    ) -> GoogleDocsSuggestionSurfaceReadAttempt {
        if shouldAttemptProjectedSurfaceRead(inputBuffer) {
            if let scopedSurfaceID = inputBuffer.surfaceID,
               let baseDraft = inputBuffer.baseDraft {
                if let read = projectedSuggestionSurfaceRead(
                    from: candidate,
                    revisionId: revisionId,
                    inputBuffer: inputBuffer,
                    scopedSurfaceID: scopedSurfaceID,
                    baseDraft: baseDraft,
                    reader: reader
                ) {
                    return .projected(read)
                }
            } else if inputBuffer.surfaceID == nil {
                _ = rejectProjectedSurfaceRead(
                    "missingScopedSurfaceID",
                    revisionId: revisionId,
                    inputBuffer: inputBuffer
                )
            } else {
                _ = rejectProjectedSurfaceRead(
                    "missingBaseDraft",
                    revisionId: revisionId,
                    inputBuffer: inputBuffer
                )
            }
        }

        guard let facts = facts(
            from: candidate,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: reader
        ) else {
            return .unavailable
        }
        let read = GoogleDocsSuggestionSurfaceStateBuilder.build(
            from: facts
        ).map {
            GoogleDocsSuggestionSurfaceRead(
                surface: $0,
                draftSource: facts.draftSource,
                selectionProjectionAnchor:
                    facts.selectionProjectionAnchor
            )
        }
        return .fallback(read: read, facts: facts)
    }

    private func shouldAttemptProjectedSurfaceRead(
        _ inputBuffer: GoogleDocsScopedInputBuffer
    ) -> Bool {
        if case .projected = host.truthMode.projectionReadMode(
            for: inputBuffer
        ) {
            return true
        }
        return false
    }

    private func projectedSuggestionSurfaceRead<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        scopedSurfaceID: String,
        baseDraft: String,
        reader: Reader
    ) -> GoogleDocsSuggestionSurfaceRead? {
        guard let expectedDocumentID = inputBuffer.expectedDocumentID,
              let expectedDocumentTabID = inputBuffer.expectedDocumentTabID,
              GoogleDocsBrowserURLPolicy.documentID(
                from: candidate.pageURL
              ) == expectedDocumentID,
              GoogleDocsBrowserURLPolicy.documentTabID(
                from: candidate.pageURL
              ) == expectedDocumentTabID else {
            return rejectProjectedSurfaceRead(
                "documentScopeMismatch",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID
            )
        }
        guard hasRequiredAccessibilitySupport(candidate) else {
            return rejectProjectedSurfaceRead(
                "missingRequiredAccessibilitySupport",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID
            )
        }
        guard let selectedRange = selectedTextRange(from: candidate.element, reader: reader) else {
            return rejectProjectedSurfaceRead(
                "missingSelectedRange",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                baseDraftLength: baseDraft.count
            )
        }
        guard isValidCollapsedSelection(selectedRange) else {
            return rejectProjectedSurfaceRead(
                "invalidSelectedRange",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                baseDraftLength: baseDraft.count,
                selectedRange: selectedRange
            )
        }

        let surfaceID = surfaceID(for: candidate)
        guard surfaceID == scopedSurfaceID else {
            return rejectProjectedSurfaceRead(
                "surfaceMismatch",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                focusedSurfaceID: surfaceID,
                baseDraftLength: baseDraft.count,
                selectedRange: selectedRange
            )
        }

        let projectedDraft = baseDraft + inputBuffer.text
        guard !projectedDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return rejectProjectedSurfaceRead(
                "emptyProjectedDraft",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                focusedSurfaceID: surfaceID,
                baseDraftLength: baseDraft.count,
                projectedDraftLength: projectedDraft.count,
                selectedRange: selectedRange
            )
        }
        let projectedDraftUTF16Length = projectedDraft.utf16.count
        guard let projectedSelectionProof = inputBuffer.projectedSelectionProof,
              projectedSelectionProof.surfaceID == scopedSurfaceID,
              projectedSelectionProof.expectedSemanticEndUTF16Location ==
                projectedDraftUTF16Length,
              selectedRange.location == projectedSelectionProof
                .expectedReportedSelectionUTF16Location else {
            return rejectProjectedSurfaceRead(
                "selectedRangeDoesNotMatchAnchoredProjection",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                focusedSurfaceID: surfaceID,
                baseDraftLength: baseDraft.count,
                projectedDraftLength: projectedDraft.count,
                selectedRange: selectedRange
            )
        }
        guard let focusedAXDocumentText =
                GoogleDocsDraftExtractor.directFocusedDocumentText(
                    from: candidate,
                    reader: reader
                ),
              let liveSemanticDraft = GoogleDocsAXTextAnchor
                .projectedTerminalCaretPrefix(
                in: focusedAXDocumentText,
                semanticSelectedRange: GoogleDocsTextRange(
                    location: projectedSelectionProof
                        .expectedRawAXSemanticEndUTF16Location,
                    length: 0
                ),
                terminalMarkerIdentifier:
                    projectedSelectionProof.terminalMarkerIdentifier
              ).map(GoogleDocsDraftExtractor.normalizeAXDocumentText) else {
            return rejectProjectedSurfaceRead(
                "missingExactFocusedAXDocumentText",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                focusedSurfaceID: surfaceID,
                baseDraftLength: baseDraft.count,
                projectedDraftLength: projectedDraft.count,
                selectedRange: selectedRange
            )
        }
        guard SuggestionTextBytes.equals(
            liveSemanticDraft,
            projectedDraft
        ) else {
            return rejectProjectedSurfaceRead(
                "focusedAXDocumentTextConflict",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                focusedSurfaceID: surfaceID,
                baseDraftLength: baseDraft.count,
                projectedDraftLength: projectedDraft.count,
                selectedRange: selectedRange
            )
        }

        let projectedRange = GoogleDocsTextRange(
            location: projectedDraftUTF16Length,
            length: 0
        )
        let projectedRawAXRange = GoogleDocsTextRange(
            location: projectedSelectionProof
                .expectedRawAXSemanticEndUTF16Location,
            length: 0
        )
        guard let placementExtraction = placementExtraction(
            from: candidate,
            selectedRange: selectedRange,
            documentText: projectedDraft,
            documentSelectedRange: projectedRange,
            terminalMarkerAuthorization: .resolved(
                projectedSelectionProof.terminalMarkerIdentifier
            ),
            surfaceID: surfaceID,
            reader: reader
        ) else {
            return rejectProjectedSurfaceRead(
                "missingPlacement",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                focusedSurfaceID: surfaceID,
                baseDraftLength: baseDraft.count,
                projectedDraftLength: projectedDraft.count,
                selectedRange: selectedRange
            )
        }
        let boundaryResolution = composeBoundaryResolution(
            from: candidate,
            selectedRange: projectedRawAXRange,
            rawAXDocumentText: focusedAXDocumentText,
            documentTextSource: .documentTextArea,
            draftSource: .verifiedAXDocumentText,
            inputBuffer: inputBuffer.text,
            placement: placementExtraction.placement,
            projectedTerminalMarkerIdentifier:
                projectedSelectionProof.terminalMarkerIdentifier,
            reader: reader
        )
        guard boundaryResolution.boundaryKind.isSupported else {
            return rejectProjectedSurfaceRead(
                "liveBoundaryUnsupported",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                focusedSurfaceID: surfaceID,
                baseDraftLength: baseDraft.count,
                projectedDraftLength: projectedDraft.count,
                selectedRange: selectedRange
            )
        }
        guard projectedDocumentStateRemainedStable(
            candidate: candidate,
            reportedSelectedRange: selectedRange,
            rawAXDocumentText: focusedAXDocumentText,
            rawAXSemanticEndUTF16Location:
                projectedSelectionProof
                    .expectedRawAXSemanticEndUTF16Location,
            terminalMarkerIdentifier:
                projectedSelectionProof.terminalMarkerIdentifier,
            reader: reader
        ) else {
            return rejectProjectedSurfaceRead(
                "documentStateChangedAfterPlacement",
                revisionId: revisionId,
                inputBuffer: inputBuffer,
                scopedSurfaceID: scopedSurfaceID,
                focusedSurfaceID: surfaceID,
                baseDraftLength: baseDraft.count,
                projectedDraftLength: projectedDraft.count,
                selectedRange: selectedRange
            )
        }

        let projectionBaseDraft = baseDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? projectedDraft
            : baseDraft

        #if DEBUG
        GoogleDocsSurfaceDiagnostics.recordPlacementFontSize(
            browserKind: browserKind,
            surfaceID: surfaceID,
            revisionId: revisionId,
            placementSource: placementExtraction.source,
            fontSizeSource: placementExtraction.fontSizeSource.rawValue,
            placement: placementExtraction.placement,
            metricsProof: placementExtraction.metricsProof,
            terminalParagraphEvidence:
                placementExtraction.terminalParagraphEvidence
        )
        #endif
        GoogleDocsSurfaceDiagnostics.recordProjectedSurfaceRead(
            browserKind: browserKind,
            surfaceID: surfaceID,
            revisionId: revisionId,
            baseDraftLength: baseDraft.count,
            inputBufferLength: inputBuffer.text.count,
            projectedDraftLength: projectedDraft.count,
            selectedRange: selectedRange,
            expectedSemanticEndUTF16Location:
                inputBuffer.projectedSelectionProof?
                    .expectedSemanticEndUTF16Location,
            expectedRawAXSemanticEndUTF16Location:
                inputBuffer.projectedSelectionProof?
                    .expectedRawAXSemanticEndUTF16Location,
            expectedReportedSelectionUTF16Location:
                inputBuffer.projectedSelectionProof?
                    .expectedReportedSelectionUTF16Location,
            placementSource: placementExtraction.source,
            placementFontSizeSource: placementExtraction.fontSizeSource.rawValue
        )

        return GoogleDocsSuggestionSurfaceRead(
            surface: SuggestionSurfaceState(
                surfaceID: surfaceID,
                revisionId: revisionId,
                draft: projectedDraft,
                placement: placementExtraction.placement,
                canInject: true,
                proofKind: .projected,
                projectionBaseDraft: projectionBaseDraft
            ),
            draftSource: .verifiedAXDocumentText,
            selectionProjectionAnchor: GoogleDocsSelectionProjectionAnchor(
                semanticEndUTF16Location:
                    projectedSelectionProof.expectedSemanticEndUTF16Location,
                rawAXSemanticEndUTF16Location:
                    projectedSelectionProof
                        .expectedRawAXSemanticEndUTF16Location,
                reportedSelectionUTF16Location:
                    projectedSelectionProof.expectedReportedSelectionUTF16Location,
                terminalMarkerIdentifier:
                    projectedSelectionProof.terminalMarkerIdentifier
            )
        )
    }

    private func rejectProjectedSurfaceRead(
        _ reason: String,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        scopedSurfaceID: String? = nil,
        focusedSurfaceID: String? = nil,
        baseDraftLength: Int? = nil,
        projectedDraftLength: Int? = nil,
        selectedRange: GoogleDocsTextRange? = nil
    ) -> GoogleDocsSuggestionSurfaceRead? {
        GoogleDocsSurfaceDiagnostics.recordProjectedSurfaceReadRejected(
            browserKind: browserKind,
            reason: reason,
            scopedSurfaceID: scopedSurfaceID ?? inputBuffer.surfaceID,
            focusedSurfaceID: focusedSurfaceID,
            revisionId: revisionId,
            baseDraftLength: baseDraftLength ?? inputBuffer.baseDraft?.count,
            inputBufferLength: inputBuffer.text.count,
            projectedDraftLength: projectedDraftLength,
            selectedRange: selectedRange,
            expectedSemanticEndUTF16Location:
                inputBuffer.projectedSelectionProof?
                    .expectedSemanticEndUTF16Location,
            expectedRawAXSemanticEndUTF16Location:
                inputBuffer.projectedSelectionProof?
                    .expectedRawAXSemanticEndUTF16Location,
            expectedReportedSelectionUTF16Location:
                inputBuffer.projectedSelectionProof?
                    .expectedReportedSelectionUTF16Location
        )
        return nil
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        reader: Reader
    ) -> GoogleDocsComposeFacts? {
        guard let candidate = GoogleDocsFocusedEditableFinder.find(
            in: root,
            reader: reader,
            browserKind: browserKind,
            discoveryPolicy: host.candidateAccess.discoveryPolicy
        ) else {
            return nil
        }
        return facts(
            from: candidate,
            revisionId: revisionId,
            inputBuffer: inputBuffer,
            reader: reader
        )
    }

    private func facts<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer,
        prevalidatedSelectedRange: GoogleDocsTextRange? = nil,
        expectedDocumentRouteIsValidated: Bool = false,
        reader: Reader
    ) -> GoogleDocsComposeFacts? {
        if !expectedDocumentRouteIsValidated,
           !validateExpectedDocumentRoute(
                for: candidate,
                revisionId: revisionId,
                inputBuffer: inputBuffer
           ) {
            return nil
        }
        let selectedRange: GoogleDocsTextRange
        if let prevalidatedSelectedRange {
            selectedRange = prevalidatedSelectedRange
        } else {
            guard let readSelectedRange = selectedTextRange(
                from: candidate.element,
                reader: reader
            ) else {
                return nil
            }
            selectedRange = readSelectedRange
        }
        guard isValidCollapsedSelection(selectedRange) else {
            return nil
        }
        let surfaceID = GoogleDocsSurfaceIdentity.surfaceID(
            browserKind: browserKind,
            pageURL: candidate.pageURL,
            webAreaTitle: candidate.webAreaTitle,
            composeFrame: candidate.composeFrame
        )
        let effectiveInputBuffer = inputBuffer.surfaceID.map { bufferSurfaceID in
            bufferSurfaceID == surfaceID ? inputBuffer.text : ""
        } ?? inputBuffer.text
        let effectiveInputBufferBaseDraft = inputBuffer.surfaceID.map { bufferSurfaceID in
            bufferSurfaceID == surfaceID ? inputBuffer.baseDraft : nil
        } ?? inputBuffer.baseDraft
        let effectiveInputBufferIsAppendOnlySinceBaseDraft = inputBuffer.surfaceID.map {
            bufferSurfaceID in
            bufferSurfaceID == surfaceID && inputBuffer.isAppendOnlySinceBaseDraft
        } ?? inputBuffer.isAppendOnlySinceBaseDraft
        let effectiveInputBufferIsRouteScopedProvisional =
            inputBuffer.isRouteScopedProvisional && inputBuffer.surfaceID == nil
        let effectiveInputBufferIsHostSettledProvisional =
            effectiveInputBufferIsRouteScopedProvisional &&
            inputBuffer.hostSettledMutationFence != nil &&
            inputBuffer.hostSettledMutationFence == inputBuffer.mutationFence
        let generationsAreHostAndJournalAligned =
            inputBuffer.hostTextMutationGenerationAtReadStart != nil &&
            inputBuffer.hostTextMutationGenerationAtReadStart ==
                inputBuffer.hostDeliveryGenerationAtReadStart &&
            inputBuffer.hostTextMutationGenerationAtReadStart ==
                inputBuffer.journaledHostTextMutationGeneration
        let selectionMatchesProjectedProof =
            inputBuffer.projectedSelectionProof?.surfaceID == surfaceID &&
            inputBuffer.projectedSelectionProof?
                .expectedReportedSelectionUTF16Location ==
                    selectedRange.location
        let mutationHasBoundedHostSettlement =
            inputBuffer.hostSettledMutationFence != nil &&
            inputBuffer.hostSettledMutationFence == inputBuffer.mutationFence
        let effectiveInputBufferMustRetainInjectedTextProjection =
            inputBuffer.mustRetainInjectedTextProjection &&
            inputBuffer.surfaceID == surfaceID
        let effectiveInputBufferCanRebaseVerifiedAXConflict =
            !effectiveInputBufferMustRetainInjectedTextProjection &&
            inputBuffer.truthScopeID != nil &&
            inputBuffer.surfaceID == surfaceID &&
            generationsAreHostAndJournalAligned &&
            (selectionMatchesProjectedProof || mutationHasBoundedHostSettlement)

        guard let initialRead = surfaceRead(
            from: candidate,
            selectedRange: selectedRange,
            surfaceID: surfaceID,
            inputBuffer: effectiveInputBuffer,
            inputBufferBaseDraft: effectiveInputBufferBaseDraft,
            inputBufferIsAppendOnlySinceBaseDraft:
                effectiveInputBufferIsAppendOnlySinceBaseDraft,
            inputBufferIsRouteScopedProvisional:
                effectiveInputBufferIsRouteScopedProvisional,
            inputBufferIsHostSettledProvisional:
                effectiveInputBufferIsHostSettledProvisional,
            inputBufferCanRebaseVerifiedAXConflict:
                effectiveInputBufferCanRebaseVerifiedAXConflict,
            inputBufferMustRetainInjectedTextProjection:
                effectiveInputBufferMustRetainInjectedTextProjection,
            reader: reader
        ) else {
            return nil
        }

        let read = initialRead

        if let terminalProof = read.terminalBoundaryProof,
           read.reportedSelectedRange != read.selectedRange {
            GoogleDocsSurfaceDiagnostics.recordSelectedRangeRepair(
                browserKind: browserKind,
                surfaceID: surfaceID,
                revisionId: revisionId,
                reportedSelectedRange: read.reportedSelectedRange,
                correctedSelectedRange: read.selectedRange,
                rawAXDocumentTextLength:
                    read.draftRead.rawAXDocumentText.utf16.count,
                placementSource:
                    read.placementExtraction?.source ?? "nil",
                proof: terminalProof
            )
        }

        #if DEBUG
        GoogleDocsSurfaceDiagnostics.recordPlacementFontSize(
            browserKind: browserKind,
            surfaceID: surfaceID,
            revisionId: revisionId,
            placementSource: read.placementExtraction?.source ?? "nil",
            fontSizeSource: read.placementExtraction?.fontSizeSource.rawValue ?? "nil",
            placement: read.placementExtraction?.placement,
            metricsProof: read.placementExtraction?.metricsProof,
            terminalParagraphEvidence:
                read.placementExtraction?.terminalParagraphEvidence
        )
        #endif
        if read.placementExtraction == nil,
           !read.draftRead.isAuthoritativelyEmptyDocument,
           !read.draftRead.userDraft.isEmpty {
            GoogleDocsSurfaceDiagnostics.recordPlacementMissing(
                browserKind: browserKind,
                surfaceID: surfaceID,
                revisionId: revisionId,
                selectedRange: read.selectedRange,
                role: candidate.role,
                domIdentifier: candidate.domIdentifier,
                description: candidate.description,
                composeFrame: candidate.composeFrame,
                hasCaretElement: candidate.caretElement != nil,
                documentTextSource: read.draftRead.documentTextSource,
                documentTextAreaLength: read.draftRead.documentTextAreaLength,
                staticFragmentTextLength: read.draftRead.staticFragmentTextLength,
                staticFragmentCount: read.draftRead.staticFragmentCount,
                boundaryKind: read.boundaryResolution.boundaryKind
            )
        }

        return GoogleDocsComposeFacts(
            surfaceID: surfaceID,
            revisionId: revisionId,
            browserKind: browserKind,
            pageURL: candidate.pageURL,
            role: candidate.role,
            domIdentifier: candidate.domIdentifier,
            description: candidate.description,
            windowTitle: candidate.windowTitle,
            webAreaTitle: candidate.webAreaTitle,
            composeFrame: candidate.composeFrame,
            reportedSelectedRange: read.reportedSelectedRange,
            selectedRange: read.selectedRange,
            terminalBoundaryRejection:
                read.terminalBoundaryRejection,
            selectionProjectionAnchor: selectionProjectionAnchor(
                reportedSelectedRange: read.reportedSelectedRange,
                rawAXSemanticSelectedRange: read.selectedRange,
                userDraft: read.draftRead.userDraft,
                draftSource: read.draftRead.source,
                boundaryKind: read.boundaryResolution.boundaryKind,
                placement: read.placementExtraction?.placement,
                terminalMarkerIdentifier:
                    read.terminalBoundaryProof?.markerIdentifier
            ),
            accessibilityProof: candidate.accessibilityProof,
            rawAXDocumentText: read.draftRead.rawAXDocumentText,
            isAuthoritativelyEmptyDocument:
                read.draftRead.isAuthoritativelyEmptyDocument,
            currentnessAXDocumentText: read.draftRead.rawAXDocumentText,
            documentTextSource: read.draftRead.documentTextSource,
            documentTextAreaLength: read.draftRead.documentTextAreaLength,
            staticFragmentTextLength: read.draftRead.staticFragmentTextLength,
            staticFragmentCount: read.draftRead.staticFragmentCount,
            inputBuffer: read.draftRead.inputBuffer,
            inputBufferBaseDraft: effectiveInputBufferBaseDraft,
            verifiedProjectionBaseDraft: read.draftRead.verifiedProjectionBaseDraft,
            userDraft: read.draftRead.userDraft,
            draftSource: read.draftRead.source,
            boundaryKind: read.boundaryResolution.boundaryKind,
            visualBoundaryProof: read.boundaryResolution.visualProof,
            placementReadiness: read.placementRead.readiness,
            invalidatesStructuralCandidate:
                read.invalidatesStructuralCandidate,
            placementSource: read.placementExtraction?.source ?? "nil",
            placementFontSizeSource: read.placementExtraction?.fontSizeSource.rawValue ?? "nil"
        )
    }

    private func validateExpectedDocumentRoute<Element>(
        for candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Element>,
        revisionId: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> Bool {
        guard let expectedDocumentID = inputBuffer.expectedDocumentID else {
            return true
        }
        guard GoogleDocsBrowserURLPolicy.documentID(from: candidate.pageURL) ==
                expectedDocumentID,
              let expectedDocumentTabID = inputBuffer.expectedDocumentTabID,
              GoogleDocsBrowserURLPolicy.documentTabID(
                from: candidate.pageURL
              ) == expectedDocumentTabID else {
            GoogleDocsSurfaceDiagnostics.recordDraftTruthScopeRejected(
                browserKind: browserKind,
                reason: "documentRouteMismatch",
                revisionId: revisionId,
                hasExpectedDocumentID: true,
                candidateHasDocumentID:
                    GoogleDocsBrowserURLPolicy.documentID(from: candidate.pageURL) != nil
            )
            return false
        }
        return true
    }

    private func draftObservation(
        from facts: GoogleDocsComposeFacts
    ) -> GoogleDocsDraftObservation {
        GoogleDocsDraftObservation(
            draftSource: facts.draftSource,
            selectionProjectionAnchor: facts.selectionProjectionAnchor
        )
    }

    private func selectionProjectionAnchor(
        reportedSelectedRange: GoogleDocsTextRange,
        rawAXSemanticSelectedRange: GoogleDocsTextRange,
        userDraft: String,
        draftSource: GoogleDocsDraftSource,
        boundaryKind: GoogleDocsComposeBoundaryKind,
        placement: SuggestionPlacement?,
        terminalMarkerIdentifier: String?
    ) -> GoogleDocsSelectionProjectionAnchor? {
        host.truthMode.makeSelectionProjectionAnchor(
            reportedSelectedRange: reportedSelectedRange,
            rawSemanticSelectedRange: rawAXSemanticSelectedRange,
            userDraft: userDraft,
            draftSource: draftSource,
            boundaryKind: boundaryKind,
            placement: placement,
            terminalMarkerIdentifier: terminalMarkerIdentifier
        )
    }

    private func surfaceRead<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        surfaceID: String,
        inputBuffer: String,
        inputBufferBaseDraft: String?,
        inputBufferIsAppendOnlySinceBaseDraft: Bool,
        inputBufferIsRouteScopedProvisional: Bool,
        inputBufferIsHostSettledProvisional: Bool,
        inputBufferCanRebaseVerifiedAXConflict: Bool,
        inputBufferMustRetainInjectedTextProjection: Bool,
        reader: Reader
    ) -> GoogleDocsSurfaceRead? {
        let selectionResolution = selectionResolution(
            from: candidate,
            reportedSelectedRange: selectedRange,
            reader: reader
        )
        guard let draftRead = GoogleDocsDraftExtractor.extract(
            from: candidate,
            selectedRange: selectionResolution.semanticSelectedRange,
            inputBuffer: inputBuffer,
            inputBufferBaseDraft: inputBufferBaseDraft,
            inputBufferIsAppendOnlySinceBaseDraft:
                inputBufferIsAppendOnlySinceBaseDraft,
            inputBufferIsRouteScopedProvisional:
                inputBufferIsRouteScopedProvisional,
            inputBufferIsHostSettledProvisional:
                inputBufferIsHostSettledProvisional,
            inputBufferCanRebaseVerifiedAXConflict:
                inputBufferCanRebaseVerifiedAXConflict,
            inputBufferMustRetainInjectedTextProjection:
                inputBufferMustRetainInjectedTextProjection,
            extractionPolicy: host.truthMode.draftExtractionPolicy,
            reader: reader
        ) else {
            return nil
        }
        if let proofRawAXDocumentText = selectionResolution.rawAXDocumentText,
           selectionResolution.terminalBoundaryProof != nil,
           !SuggestionTextBytes.equals(
            draftRead.rawAXDocumentText,
            proofRawAXDocumentText
           ) {
            return nil
        }

        let shouldSkipPlacement = draftRead.isAuthoritativelyEmptyDocument ||
            draftRead.userDraft.isEmpty
        let placementRead: GoogleDocsPlacementRead = shouldSkipPlacement
            ? .retryableUnavailable(invalidatesStructuralCandidate: false)
            : placementRead(
                from: candidate,
                selectedRange: selectionResolution.reportedSelectedRange,
                documentText: draftRead.userDraft,
                documentSelectedRange: GoogleDocsTextRange(
                    location: draftRead.userDraft.utf16.count,
                    length: 0
                ),
                terminalMarkerAuthorization: .resolved(
                    terminalBoundaryMarkerIdentifier(
                        from: selectionResolution
                    )
                ),
                surfaceID: surfaceID,
                reader: reader
            )
        let placementExtraction = placementRead.extraction
        let boundaryResolution = composeBoundaryResolution(
            from: candidate,
            selectedRange: selectionResolution.semanticSelectedRange,
            rawAXDocumentText: draftRead.rawAXDocumentText,
            documentTextSource: draftRead.documentTextSource,
            draftSource: draftRead.source,
            inputBuffer: draftRead.inputBuffer,
            placement: placementExtraction?.placement,
            terminalBoundaryProof:
                selectionResolution.terminalBoundaryProof,
            reader: reader
        )
        guard terminalSelectionRemainedStable(
            selectionResolution,
            candidate: candidate,
            reader: reader
        ),
        selectionResolution.terminalBoundaryProof == nil ||
            SuggestionTextBytes.equals(
                GoogleDocsDraftExtractor.directFocusedDocumentText(
                    from: candidate,
                    reader: reader
                ),
                selectionResolution.rawAXDocumentText
            ) else {
            return nil
        }
        return GoogleDocsSurfaceRead(
            reportedSelectedRange:
                selectionResolution.reportedSelectedRange,
            selectedRange: selectionResolution.semanticSelectedRange,
            terminalBoundaryProof:
                selectionResolution.terminalBoundaryProof,
            terminalBoundaryRejection:
                selectionResolution.terminalBoundaryRejection,
            draftRead: draftRead,
            placementRead: placementRead,
            boundaryResolution: boundaryResolution
        )
    }

    private func placementRead<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        documentText: String? = nil,
        documentSelectedRange: GoogleDocsTextRange? = nil,
        terminalMarkerAuthorization:
            GoogleDocsTerminalBoundaryAuthorization = .unresolved,
        surfaceID: String,
        reader: Reader
    ) -> GoogleDocsPlacementRead {
        host.placementReader.read(
            from: candidate,
            selectedRange: selectedRange,
            documentText: documentText,
            documentSelectedRange: documentSelectedRange,
            terminalBoundaryAuthorization: terminalMarkerAuthorization,
            surfaceID: surfaceID,
            reader: reader
        )
    }

    private func placementExtraction<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        documentText: String? = nil,
        documentSelectedRange: GoogleDocsTextRange? = nil,
        terminalMarkerAuthorization:
            GoogleDocsTerminalBoundaryAuthorization = .unresolved,
        surfaceID: String,
        reader: Reader
    ) -> GoogleDocsPlacementExtraction? {
        placementRead(
            from: candidate,
            selectedRange: selectedRange,
            documentText: documentText,
            documentSelectedRange: documentSelectedRange,
            terminalMarkerAuthorization: terminalMarkerAuthorization,
            surfaceID: surfaceID,
            reader: reader
        ).extraction
    }

    private func contracts(from facts: GoogleDocsComposeFacts) -> GoogleDocsSurfaceContracts? {
        let product = GoogleDocsSurfaceProductContractBuilder.build(from: facts)
        let suggestionSurface = GoogleDocsSuggestionSurfaceStateBuilder.build(from: facts)
        guard let product,
              let suggestionSurface else {
            GoogleDocsSurfaceDiagnostics.recordContractBuildRejected(
                facts: facts,
                productBuilt: product != nil,
                suggestionSurfaceBuilt: suggestionSurface != nil,
                isAtSupportedDocumentEnd: facts.boundaryKind.isSupported,
                hasRequiredAccessibilitySupport: facts.accessibilityProof.hasRequiredEditorAccessibility
            )
            return nil
        }
        GoogleDocsSurfaceDiagnostics.recordContractBuildAccepted(facts: facts)
        return GoogleDocsSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func surfaceID<Element>(
        for candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Element>
    ) -> String {
        GoogleDocsSurfaceIdentity.surfaceID(
            browserKind: browserKind,
            pageURL: candidate.pageURL,
            webAreaTitle: candidate.webAreaTitle,
            composeFrame: candidate.composeFrame
        )
    }

    private func hasRequiredAccessibilitySupport<Element>(
        _ candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Element>
    ) -> Bool {
        candidate.accessibilityProof.hasRequiredEditorAccessibility
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> GoogleDocsTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return GoogleDocsTextRange(
            location: range.location,
            length: range.length
        )
    }

    private func selectionResolution<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reportedSelectedRange: GoogleDocsTextRange,
        reader: Reader
    ) -> GoogleDocsSelectionResolution {
        host.selectionResolver.resolve(
            from: candidate,
            reportedSelectedRange: reportedSelectedRange,
            reader: reader
        )
    }

    /// Host placement may inspect terminal paragraph metrics only while
    /// carrying the exact marker identity proven by the structural boundary
    /// read. A Boolean or raw UUID shape is not sufficient authorization.
    private func terminalBoundaryMarkerIdentifier(
        from resolution: GoogleDocsSelectionResolution
    ) -> String? {
        resolution.terminalBoundaryProof?.markerIdentifier
    }

    private func terminalSelectionRemainedStable<Reader: AXReading>(
        _ resolution: GoogleDocsSelectionResolution,
        candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> Bool {
        guard resolution.terminalBoundaryProof != nil else { return true }
        return selectedTextRange(from: candidate.element, reader: reader) ==
            resolution.reportedSelectedRange
    }

    private func projectedDocumentStateRemainedStable<Reader: AXReading>(
        candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reportedSelectedRange: GoogleDocsTextRange,
        rawAXDocumentText: String,
        rawAXSemanticEndUTF16Location: Int,
        terminalMarkerIdentifier: String?,
        reader: Reader
    ) -> Bool {
        guard selectedTextRange(from: candidate.element, reader: reader) ==
                reportedSelectedRange,
              let finalRawAXDocumentText = GoogleDocsDraftExtractor
                .directFocusedDocumentText(from: candidate, reader: reader),
              SuggestionTextBytes.equals(
                finalRawAXDocumentText,
                rawAXDocumentText
              ) else {
            return false
        }
        return GoogleDocsAXTextAnchor.projectedTerminalCaretPrefix(
            in: finalRawAXDocumentText,
            semanticSelectedRange: GoogleDocsTextRange(
                location: rawAXSemanticEndUTF16Location,
                length: 0
            ),
            terminalMarkerIdentifier: terminalMarkerIdentifier
        ) != nil
    }

    private func isValidCollapsedSelection(_ range: GoogleDocsTextRange) -> Bool {
        SurfaceAdapterTextSelection.isCollapsed(length: range.length) &&
            range.location >= 0
    }

    private func directInjectionDraft<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        rawAXDocumentText: String? = nil,
        reader: Reader
    ) -> String? {
        guard let documentText = rawAXDocumentText ??
                GoogleDocsDraftExtractor.directFocusedDocumentText(
                    from: candidate,
                    reader: reader
                ) else {
            return nil
        }
        let rawPrefix = GoogleDocsAXTextAnchor.rawCaretPrefix(
            in: documentText,
            selectedRange: selectedRange
        )
        return rawPrefix.map(GoogleDocsDraftExtractor.normalizeAXDocumentText)
    }
}

private enum GoogleDocsStructuralNodeValidator {
    static func hasValidStructuralNodes<Reader: AXReading>(
        in candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        validation: GoogleDocsCachedCandidateValidation,
        validatesInlineStyleControlIdentity: Bool = true,
        reader: Reader
    ) -> Bool {
        switch validation {
        case .focusedDocumentTextAreaStructure:
            return !Task.isCancelled &&
                reader.stringAttribute(
                    kAXRoleAttribute,
                    from: candidate.element,
                    timeout:
                        GoogleDocsExtractionDefaults
                            .axTraversalTimeout
                ) == kAXTextAreaRole as String &&
                reader.stringAttribute(
                    kAXDescriptionAttribute,
                    from: candidate.element,
                    timeout:
                        GoogleDocsExtractionDefaults
                            .axTraversalTimeout
                ) ==
                    GoogleDocsExtractionDefaults
                        .hiddenDocumentContentDescription

        case .domIdentifiedEditorStructure:
            break
        }

        guard !Task.isCancelled,
              let caretElement = candidate.caretElement,
              let pageContentElement = candidate.pageContentElement,
              let fontFamilyElement = candidate.fontFamilyElement,
              let fontSizeElement = candidate.fontSizeElement,
              let zoomElement = candidate.zoomElement,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: candidate.editorElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == GoogleDocsExtractionDefaults.editorContainerId,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: caretElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == GoogleDocsExtractionDefaults.caretDomId,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: fontFamilyElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == GoogleDocsExtractionDefaults.fontFamilySelectId,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: fontSizeElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == GoogleDocsExtractionDefaults.fontSizeSelectId,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: zoomElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == GoogleDocsExtractionDefaults.zoomSelectId,
              let pageClasses = reader.stringListAttribute(
                "AXDOMClassList",
                from: pageContentElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ),
              pageClasses.contains(where: {
                $0.contains(
                    GoogleDocsExtractionDefaults.pageContentClassName
                )
              }) else {
            return false
        }
        guard validatesInlineStyleControlIdentity else { return true }
        guard let boldElement = candidate.boldElement,
              let italicElement = candidate.italicElement,
              let underlineElement = candidate.underlineElement,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: boldElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == GoogleDocsExtractionDefaults.boldButtonId,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: italicElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == GoogleDocsExtractionDefaults.italicButtonId,
              reader.stringAttribute(
                "AXDOMIdentifier",
                from: underlineElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == GoogleDocsExtractionDefaults.underlineButtonId else {
            return false
        }
        return true
    }
}

private extension CGRect {
    var googleDocsIsFiniteNonEmpty: Bool {
        !isNull &&
            !isInfinite &&
            origin.x.isFinite &&
            origin.y.isFinite &&
            size.width.isFinite &&
            size.height.isFinite &&
            width > 0 &&
            height > 0
    }
}
