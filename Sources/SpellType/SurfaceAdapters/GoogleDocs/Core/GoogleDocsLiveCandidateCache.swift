import ApplicationServices
import Foundation

typealias GoogleDocsFocusedCandidate =
    GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>

struct GoogleDocsLiveCandidateRead {
    let root: AXUIElement
    let candidate: GoogleDocsFocusedCandidate
    let cacheIdentity: UUID?
}

struct GoogleDocsSuggestionSurfaceReadAttempt {
    let read: GoogleDocsSuggestionSurfaceRead?
    let invalidatesStructuralCandidate: Bool
    let terminalBoundaryRejection:
        GoogleDocsTerminalBoundaryRejection?

    static func projected(
        _ read: GoogleDocsSuggestionSurfaceRead
    ) -> Self {
        Self(
            read: read,
            invalidatesStructuralCandidate: false,
            terminalBoundaryRejection: nil
        )
    }

    static var unavailable: Self {
        Self(
            read: nil,
            invalidatesStructuralCandidate: false,
            terminalBoundaryRejection: nil
        )
    }

    static func fallback(
        read: GoogleDocsSuggestionSurfaceRead?,
        facts: GoogleDocsComposeFacts
    ) -> Self {
        Self(
            read: read,
            invalidatesStructuralCandidate:
                facts.invalidatesStructuralCandidate,
            terminalBoundaryRejection:
                facts.terminalBoundaryRejection
        )
    }
}

final class GoogleDocsLiveCandidateCache: @unchecked Sendable {
    struct Entry: @unchecked Sendable {
        let cacheIdentity = UUID()
        let root: AXUIElement
        let candidate: GoogleDocsFocusedCandidate
        let documentID: String
        let documentTabID: String
        let surfaceID: String
    }

    private let lock = NSLock()
    private var storedEntry: Entry?

    func snapshot() -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return storedEntry
    }

    func snapshot(matching root: AXUIElement) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        guard let storedEntry,
              CFEqual(root, storedEntry.root) else {
            return nil
        }
        return storedEntry
    }

    func record(_ entry: Entry) {
        lock.lock()
        storedEntry = entry
        lock.unlock()
    }

    func clear() {
        lock.lock()
        storedEntry = nil
        lock.unlock()
    }

    @discardableResult
    func recordIfEmpty(_ entry: Entry) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard storedEntry == nil else {
            return false
        }
        storedEntry = entry
        return true
    }

    func clear(ifMatching entry: Entry) {
        lock.lock()
        if storedEntry?.cacheIdentity == entry.cacheIdentity {
            storedEntry = nil
        }
        lock.unlock()
    }

    @discardableResult
    func clear(ifMatchingCacheIdentity cacheIdentity: UUID?) -> Bool {
        guard let cacheIdentity else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        guard storedEntry?.cacheIdentity == cacheIdentity else {
            return false
        }
        storedEntry = nil
        return true
    }

    @discardableResult
    func clearOfficeEditingDiscovery(
        ifNeededFor rejection:
            GoogleDocsTerminalBoundaryRejection,
        cacheIdentity: UUID?,
        candidate: GoogleDocsFocusedCandidate
    ) -> Bool {
        guard let cacheIdentity else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        guard let storedEntry,
              storedEntry.cacheIdentity == cacheIdentity else {
            return false
        }

        switch rejection.cacheRecovery {
        case .none:
            return false
        case .invalidateIncompleteOfficeDiscovery:
            guard candidate.officeEditingFileExtensionElement == nil,
                  !candidate.officeEditingOwnershipDiscoveryWasConclusive,
                  storedEntry.candidate.officeEditingFileExtensionElement == nil,
                  !storedEntry.candidate
                    .officeEditingOwnershipDiscoveryWasConclusive else {
                return false
            }
        case .invalidateCachedOfficeEditingElement:
            guard let officeEditingElement =
                    candidate.officeEditingFileExtensionElement,
                  let storedOfficeEditingElement = storedEntry.candidate
                    .officeEditingFileExtensionElement,
                  CFEqual(
                    storedOfficeEditingElement,
                    officeEditingElement
                  ) else {
                return false
            }
        }
        self.storedEntry = nil
        return true
    }

    @discardableResult
    func applySuggestionSurfaceRecovery(
        _ attempt: GoogleDocsSuggestionSurfaceReadAttempt,
        cacheIdentity: UUID?,
        candidate: GoogleDocsFocusedCandidate
    ) -> Bool {
        let clearedStructuralCandidate =
            attempt.invalidatesStructuralCandidate && clear(
                ifMatchingCacheIdentity: cacheIdentity
            )
        let clearedOfficeEditingDiscovery = attempt
            .terminalBoundaryRejection.map {
                clearOfficeEditingDiscovery(
                    ifNeededFor: $0,
                    cacheIdentity: cacheIdentity,
                    candidate: candidate
                )
            } ?? false
        return clearedStructuralCandidate || clearedOfficeEditingDiscovery
    }
}

enum GoogleDocsLiveSuggestionSurfaceReadCoordinator {
    static func finalize(
        _ attempt: GoogleDocsSuggestionSurfaceReadAttempt,
        cache: GoogleDocsLiveCandidateCache,
        cacheIdentity: UUID?,
        candidate: GoogleDocsFocusedCandidate
    ) -> GoogleDocsSuggestionSurfaceRead? {
        cache.applySuggestionSurfaceRecovery(
            attempt,
            cacheIdentity: cacheIdentity,
            candidate: candidate
        )
        return attempt.read
    }
}
