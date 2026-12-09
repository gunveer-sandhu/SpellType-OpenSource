import ApplicationServices
import Darwin
import SpellTypeAccessibility

@_spi(Validation)
public struct SurfaceCandidateLeaseValidationSnapshot: Equatable, Sendable {
    public let lifecycleGeneration: UInt64
    public let activeLeaseGeneration: UInt64?

    public init(
        lifecycleGeneration: UInt64,
        activeLeaseGeneration: UInt64?
    ) {
        self.lifecycleGeneration = lifecycleGeneration
        self.activeLeaseGeneration = activeLeaseGeneration
    }
}

@_spi(Validation)
public enum SurfaceCandidateLeaseFingerprintCommitPolicy {
    public static func isCurrent<Fingerprint: Equatable>(
        expectedFingerprint: Fingerprint,
        postReadFingerprint: Fingerprint
    ) -> Bool {
        expectedFingerprint == postReadFingerprint
    }

    public static func generation<Fingerprint: Equatable>(
        lifecycleGeneration: UInt64,
        retainedFingerprint: Fingerprint?,
        committedFingerprint: Fingerprint
    ) -> UInt64 {
        if let retainedFingerprint,
           retainedFingerprint == committedFingerprint {
            return lifecycleGeneration
        }
        return lifecycleGeneration &+ 1
    }
}

@_spi(Validation)
public enum SurfaceCandidateLeaseTerminalSnapshotPolicy {
    public static func execute<Prepared, TerminalSnapshot, Result>(
        prepare: () -> Prepared?,
        captureTerminalSnapshot: (Prepared) -> TerminalSnapshot?,
        validateAndCommit: (TerminalSnapshot) -> Bool,
        assemble: (Prepared, TerminalSnapshot) -> Result
    ) -> Result? {
        guard let prepared = prepare(),
              let terminalSnapshot = captureTerminalSnapshot(prepared),
              validateAndCommit(terminalSnapshot) else {
            return nil
        }
        return assemble(prepared, terminalSnapshot)
    }
}

/// Retains only a live AX candidate handle and the identities needed to prove
/// that the handle still belongs to the current host and product surface.
/// Draft, selection, context, and placement facts must be reread after every
/// successful reuse.
final class ValidatedAXSurfaceCandidateLease<
    SemanticIdentity: Equatable,
    SurfaceFingerprint: Equatable
> {
    private struct Lease {
        let root: AXUIElement
        let element: AXUIElement
        let processIdentifier: pid_t
        let window: AXUIElement
        let semanticIdentity: SemanticIdentity
        let surfaceFingerprint: SurfaceFingerprint
        let generation: UInt64
    }

    private var lease: Lease?
    private var lifecycleGeneration: UInt64 = 0

    var validationSnapshot: SurfaceCandidateLeaseValidationSnapshot {
        SurfaceCandidateLeaseValidationSnapshot(
            lifecycleGeneration: lifecycleGeneration,
            activeLeaseGeneration: lease?.generation
        )
    }

    func candidate<Candidate>(
        root: AXUIElement,
        reader: LiveAXReader,
        traversalTimeout: Float,
        windowTimeout: Float,
        focusMatches: (
            _ root: AXUIElement,
            _ element: AXUIElement,
            _ reader: LiveAXReader
        ) -> Bool,
        renewCandidate: (
            _ element: AXUIElement,
            _ reader: LiveAXReader
        ) -> Candidate?,
        semanticIdentity: (Candidate) -> SemanticIdentity?,
        semanticIdentityMatches: (
            _ current: SemanticIdentity,
            _ retained: SemanticIdentity
        ) -> Bool = { $0 == $1 }
    ) -> Candidate? {
        candidate(
            root: root,
            reader: reader,
            traversalTimeout: traversalTimeout,
            windowTimeout: windowTimeout,
            renewFocusedCandidate: { root, element, reader in
                guard focusMatches(root, element, reader) else {
                    return nil
                }
                return renewCandidate(element, reader)
            },
            semanticIdentity: semanticIdentity,
            semanticIdentityMatches: semanticIdentityMatches
        )
    }

    func candidate<Candidate>(
        root: AXUIElement,
        reader: LiveAXReader,
        traversalTimeout: Float,
        windowTimeout: Float,
        renewFocusedCandidate: (
            _ root: AXUIElement,
            _ element: AXUIElement,
            _ reader: LiveAXReader
        ) -> Candidate?,
        semanticIdentity: (Candidate) -> SemanticIdentity?,
        semanticIdentityMatches: (
            _ current: SemanticIdentity,
            _ retained: SemanticIdentity
        ) -> Bool = { $0 == $1 }
    ) -> Candidate? {
        guard let lease else { return nil }
        guard CFEqual(root, lease.root),
              processIdentifier(of: root) == lease.processIdentifier,
              processIdentifier(of: lease.element) == lease.processIdentifier,
              let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute,
                  from: root,
                  timeout: traversalTimeout
              ),
              let elementWindow = reader.elementAttribute(
                  kAXWindowAttribute,
                  from: lease.element,
                  timeout: windowTimeout
              ),
              CFEqual(focusedWindow, lease.window),
              CFEqual(elementWindow, lease.window),
              let candidate = renewFocusedCandidate(
                  root,
                  lease.element,
                  reader
              ),
              let currentIdentity = semanticIdentity(candidate),
              semanticIdentityMatches(
                  currentIdentity,
                  lease.semanticIdentity
              ) else {
            clear()
            return nil
        }
        return candidate
    }

    /// Runs a surface read around one terminal host snapshot. Callers perform
    /// all draft, selection, placement, and context reads in `prepare`, then
    /// capture the exact host surface once in `captureTerminalSnapshot`.
    /// Common AX ownership is revalidated immediately afterward without
    /// recomputing the host fingerprint, and `assemble` cannot perform AX reads.
    func readAndCommitTerminalSnapshot<
        Candidate,
        Prepared,
        TerminalSnapshot,
        Result
    >(
        candidate: Candidate,
        root: AXUIElement,
        reader: LiveAXReader,
        traversalTimeout: Float,
        windowTimeout: Float,
        element: (Candidate) -> AXUIElement,
        focusMatches: (
            _ root: AXUIElement,
            _ element: AXUIElement,
            _ reader: LiveAXReader
        ) -> Bool,
        semanticIdentity: (Candidate) -> SemanticIdentity?,
        postflightSemanticIdentity: (
            _ element: AXUIElement,
            _ reader: LiveAXReader
        ) -> SemanticIdentity?,
        prepare: (
            _ candidate: Candidate,
            _ window: AXUIElement,
            _ reader: LiveAXReader
        ) -> Prepared?,
        captureTerminalSnapshot: (
            _ candidate: Candidate,
            _ prepared: Prepared,
            _ window: AXUIElement,
            _ reader: LiveAXReader
        ) -> TerminalSnapshot?,
        surfaceFingerprint: (TerminalSnapshot) -> SurfaceFingerprint,
        assemble: (
            _ candidate: Candidate,
            _ prepared: Prepared,
            _ terminalSnapshot: TerminalSnapshot
        ) -> Result,
        semanticIdentityMatches: (
            _ current: SemanticIdentity,
            _ preRead: SemanticIdentity
        ) -> Bool = { $0 == $1 }
    ) -> Result? {
        let candidateElement = element(candidate)
        guard let preReadIdentity = semanticIdentity(candidate),
              let rootProcessIdentifier = processIdentifier(of: root),
              processIdentifier(of: candidateElement) == rootProcessIdentifier,
              let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute,
                  from: root,
                  timeout: traversalTimeout
              ),
              let candidateWindow = reader.elementAttribute(
                  kAXWindowAttribute,
                  from: candidateElement,
                  timeout: windowTimeout
              ),
              CFEqual(focusedWindow, candidateWindow) else {
            clear()
            return nil
        }

        if let lease {
            guard CFEqual(root, lease.root),
                  CFEqual(candidateElement, lease.element),
                  rootProcessIdentifier == lease.processIdentifier,
                  CFEqual(candidateWindow, lease.window),
                  semanticIdentityMatches(
                      preReadIdentity,
                      lease.semanticIdentity
                  ) else {
                clear()
                return nil
            }
        }

        let result = SurfaceCandidateLeaseTerminalSnapshotPolicy.execute(
            prepare: {
                prepare(candidate, candidateWindow, reader)
            },
            captureTerminalSnapshot: { prepared in
                captureTerminalSnapshot(
                    candidate,
                    prepared,
                    candidateWindow,
                    reader
                )
            },
            validateAndCommit: { terminalSnapshot in
                guard processIdentifier(of: root) == rootProcessIdentifier,
                      processIdentifier(of: candidateElement) ==
                      rootProcessIdentifier,
                      let postflightFocusedWindow = reader.elementAttribute(
                          kAXFocusedWindowAttribute,
                          from: root,
                          timeout: traversalTimeout
                      ),
                      let postflightCandidateWindow = reader.elementAttribute(
                          kAXWindowAttribute,
                          from: candidateElement,
                          timeout: windowTimeout
                      ),
                      CFEqual(postflightFocusedWindow, candidateWindow),
                      CFEqual(postflightCandidateWindow, candidateWindow),
                      focusMatches(root, candidateElement, reader),
                      let currentIdentity = postflightSemanticIdentity(
                          candidateElement,
                          reader
                      ),
                      semanticIdentityMatches(
                          currentIdentity,
                          preReadIdentity
                      ) else {
                    return false
                }

                if let lease {
                    guard CFEqual(root, lease.root),
                          CFEqual(candidateElement, lease.element),
                          rootProcessIdentifier == lease.processIdentifier,
                          CFEqual(candidateWindow, lease.window),
                          semanticIdentityMatches(
                              currentIdentity,
                              lease.semanticIdentity
                          ) else {
                        return false
                    }
                }

                let committedFingerprint = surfaceFingerprint(
                    terminalSnapshot
                )
                let committedGeneration =
                    SurfaceCandidateLeaseFingerprintCommitPolicy.generation(
                        lifecycleGeneration: lifecycleGeneration,
                        retainedFingerprint: lease?.surfaceFingerprint,
                        committedFingerprint: committedFingerprint
                    )
                lifecycleGeneration = committedGeneration
                lease = Lease(
                    root: root,
                    element: candidateElement,
                    processIdentifier: rootProcessIdentifier,
                    window: candidateWindow,
                    semanticIdentity: currentIdentity,
                    surfaceFingerprint: committedFingerprint,
                    generation: committedGeneration
                )
                return true
            },
            assemble: { prepared, terminalSnapshot in
                assemble(candidate, prepared, terminalSnapshot)
            }
        )

        if result == nil {
            clear()
        }
        return result
    }

    @discardableResult
    func validateAndCommit<Candidate>(
        candidate: Candidate,
        root: AXUIElement,
        reader: LiveAXReader,
        traversalTimeout: Float,
        windowTimeout: Float,
        element: (Candidate) -> AXUIElement,
        focusMatches: (
            _ root: AXUIElement,
            _ element: AXUIElement,
            _ reader: LiveAXReader
        ) -> Bool,
        renewCandidate: (
            _ element: AXUIElement,
            _ reader: LiveAXReader
        ) -> Candidate?,
        semanticIdentity: (Candidate) -> SemanticIdentity?,
        expectedSurfaceFingerprint: SurfaceFingerprint,
        surfaceFingerprint: (
            _ root: AXUIElement,
            _ candidate: Candidate,
            _ reader: LiveAXReader
        ) -> SurfaceFingerprint?,
        semanticIdentityMatches: (
            _ current: SemanticIdentity,
            _ preRead: SemanticIdentity
        ) -> Bool = { $0 == $1 }
    ) -> Bool {
        validateAndCommit(
            candidate: candidate,
            root: root,
            reader: reader,
            traversalTimeout: traversalTimeout,
            windowTimeout: windowTimeout,
            element: element,
            renewFocusedCandidate: { root, element, reader in
                guard focusMatches(root, element, reader) else {
                    return nil
                }
                return renewCandidate(element, reader)
            },
            semanticIdentity: semanticIdentity,
            expectedSurfaceFingerprint: expectedSurfaceFingerprint,
            surfaceFingerprint: surfaceFingerprint,
            semanticIdentityMatches: semanticIdentityMatches
        )
    }

    /// Completes a live surface read by proving that its candidate still owns
    /// the focused route after extraction. Both semantic identity and product
    /// surface fingerprint are recomputed from the renewed candidate; callers
    /// must not return extracted facts unless this commit succeeds.
    @discardableResult
    func validateAndCommit<Candidate>(
        candidate: Candidate,
        root: AXUIElement,
        reader: LiveAXReader,
        traversalTimeout: Float,
        windowTimeout: Float,
        element: (Candidate) -> AXUIElement,
        renewFocusedCandidate: (
            _ root: AXUIElement,
            _ element: AXUIElement,
            _ reader: LiveAXReader
        ) -> Candidate?,
        semanticIdentity: (Candidate) -> SemanticIdentity?,
        expectedSurfaceFingerprint: SurfaceFingerprint,
        surfaceFingerprint: (
            _ root: AXUIElement,
            _ candidate: Candidate,
            _ reader: LiveAXReader
        ) -> SurfaceFingerprint?,
        semanticIdentityMatches: (
            _ current: SemanticIdentity,
            _ preRead: SemanticIdentity
        ) -> Bool = { $0 == $1 }
    ) -> Bool {
        let candidateElement = element(candidate)
        guard let preReadIdentity = semanticIdentity(candidate),
              let rootProcessIdentifier = processIdentifier(of: root),
              processIdentifier(of: candidateElement) == rootProcessIdentifier,
              let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute,
                  from: root,
                  timeout: traversalTimeout
              ),
              let candidateWindow = reader.elementAttribute(
                  kAXWindowAttribute,
                  from: candidateElement,
                  timeout: windowTimeout
              ),
              CFEqual(focusedWindow, candidateWindow),
              let renewedCandidate = renewFocusedCandidate(
                  root,
                  candidateElement,
                  reader
              ),
              CFEqual(element(renewedCandidate), candidateElement),
              let currentIdentity = semanticIdentity(renewedCandidate),
              semanticIdentityMatches(
                  currentIdentity,
                  preReadIdentity
              ),
              let currentSurfaceFingerprint = surfaceFingerprint(
                  root,
                  renewedCandidate,
                  reader
              ),
              SurfaceCandidateLeaseFingerprintCommitPolicy.isCurrent(
                  expectedFingerprint: expectedSurfaceFingerprint,
                  postReadFingerprint: currentSurfaceFingerprint
              ) else {
            clear()
            return false
        }

        if let lease {
            guard CFEqual(root, lease.root),
                  CFEqual(candidateElement, lease.element),
                  rootProcessIdentifier == lease.processIdentifier,
                  CFEqual(candidateWindow, lease.window),
                  semanticIdentityMatches(
                      currentIdentity,
                      lease.semanticIdentity
                  ) else {
                clear()
                return false
            }
            let committedGeneration =
                SurfaceCandidateLeaseFingerprintCommitPolicy.generation(
                    lifecycleGeneration: lifecycleGeneration,
                    retainedFingerprint: lease.surfaceFingerprint,
                    committedFingerprint: currentSurfaceFingerprint
                )
            lifecycleGeneration = committedGeneration
            self.lease = Lease(
                root: root,
                element: candidateElement,
                processIdentifier: rootProcessIdentifier,
                window: candidateWindow,
                semanticIdentity: currentIdentity,
                surfaceFingerprint: currentSurfaceFingerprint,
                generation: committedGeneration
            )
            return true
        }

        lifecycleGeneration =
            SurfaceCandidateLeaseFingerprintCommitPolicy.generation(
                lifecycleGeneration: lifecycleGeneration,
                retainedFingerprint: Optional<SurfaceFingerprint>.none,
                committedFingerprint: currentSurfaceFingerprint
            )
        lease = Lease(
            root: root,
            element: candidateElement,
            processIdentifier: rootProcessIdentifier,
            window: candidateWindow,
            semanticIdentity: currentIdentity,
            surfaceFingerprint: currentSurfaceFingerprint,
            generation: lifecycleGeneration
        )
        return true
    }

    func clear() {
        guard lease != nil else { return }
        lifecycleGeneration &+= 1
        lease = nil
    }

    private func processIdentifier(of element: AXUIElement) -> pid_t? {
        var processIdentifier: pid_t = 0
        guard AXUIElementGetPid(element, &processIdentifier) == .success else {
            return nil
        }
        return processIdentifier
    }
}
