import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct SlackComposeFactExtractor {
    static func extract<Reader: AXReading>(
        from candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        currentUserIdentityRoot: Reader.Element,
        revisionId: UInt64,
        reader: Reader,
        contextEvidenceOverride:
            SurfaceContextEvidence<[SlackContextTextBlock]>? = nil
    ) -> SlackComposeFacts? {
        let preReadWindowTitle =
            windowTitle(for: candidate.element, reader: reader) ?? ""
        guard let prepared = prepare(
            from: candidate,
            currentUserIdentityRoot:
                currentUserIdentityRoot,
            reader: reader,
            contextEvidenceOverride: contextEvidenceOverride,
            preReadWindowTitle: preReadWindowTitle
        ),
              let terminalCandidate = SlackFocusedEditableFinder.candidate(
                  from: candidate.element,
                  reader: reader
              ) else {
            return nil
        }
        let terminalWindowTitle =
            windowTitle(for: terminalCandidate.element, reader: reader) ?? ""
        guard let terminalSnapshot = terminalSnapshot(
            from: terminalCandidate,
            prepared: prepared,
            windowTitle: terminalWindowTitle,
            reader: reader
        ) else {
            return nil
        }
        return makeFacts(
            from: prepared,
            terminalSnapshot: terminalSnapshot,
            revisionId: revisionId
        )
    }

    static func prepare<Reader: AXReading>(
        from candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        currentUserIdentityRoot: Reader.Element,
        reader: Reader,
        contextEvidenceOverride:
            SurfaceContextEvidence<[SlackContextTextBlock]>? = nil,
        preReadWindowTitle: String
    ) -> SlackComposePreparedFacts? {
        guard let rawDraft = reader.stringAttribute(
            kAXValueAttribute,
            from: candidate.element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        ),
              let selectedRange = selectedTextRange(from: candidate.element, reader: reader) else {
            return nil
        }

        let contextBlocksEvidence:
            SurfaceContextEvidence<[SlackContextTextBlock]>
        if let contextEvidenceOverride {
            contextBlocksEvidence = contextEvidenceOverride
        } else {
            contextBlocksEvidence =
                SlackContextTextExtractor.extract(
                from: candidate,
                reader: reader
            )
        }
        let currentUserIdentityEvidence:
            SlackCurrentUserIdentityEvidence =
                contextEvidenceOverride == nil
                    ? SlackCurrentUserIdentityExtractor.extract(
                        from: currentUserIdentityRoot,
                        reader: reader
                    )
                    : .unresolved
        let contextEvidence:
            SurfaceContextEvidence<SlackContextObservation>
        switch contextBlocksEvidence {
        case .provenEmpty(let proof):
            // The message read is empty, but the same completed observation
            // still carries the structurally read current-user evidence.
            contextEvidence = .proven(
                SlackContextObservation(
                    blocks: [],
                    currentUserIdentity:
                        currentUserIdentityEvidence
                ),
                proof: proof
            )
        default:
            contextEvidence = contextBlocksEvidence.map { blocks in
                SlackContextObservation(
                    blocks: blocks,
                    currentUserIdentity:
                        currentUserIdentityEvidence
                )
            }
        }

        return SlackComposePreparedFacts(
            rawDraft: rawDraft,
            selectedRange: selectedRange,
            ghostPlacementArea: SlackGhostPlacementExtractor.extract(
                from: candidate,
                selectedRange: selectedRange,
                reader: reader
            ),
            contextEvidence: contextEvidence,
            preReadRouteProof: SlackComposeRouteProof(
                surfaceID: makeSurfaceID(
                    chromeAXNodeID: candidate.chromeAXNodeID,
                    role: candidate.role,
                    description: candidate.description,
                    windowTitle: preReadWindowTitle
                )
            )
        )
    }

    static func terminalSnapshot<Reader: AXReading>(
        from terminalCandidate:
            SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        prepared: SlackComposePreparedFacts,
        windowTitle: String,
        reader: Reader
    ) -> SlackComposeTerminalSnapshot<Reader.Element>? {
        guard let fingerprint = surfaceFingerprint(
            from: terminalCandidate,
            windowTitle: windowTitle,
            reader: reader
        ) else {
            return nil
        }
        guard SlackComposeTerminalSnapshotPolicy.routeIsStable(
            prepared: prepared,
            terminalFingerprint: fingerprint
        ) else {
            return nil
        }
        return SlackComposeTerminalSnapshot(
            candidate: terminalCandidate,
            fingerprint: fingerprint
        )
    }

    static func makeFacts<Element>(
        from prepared: SlackComposePreparedFacts,
        terminalSnapshot: SlackComposeTerminalSnapshot<Element>,
        revisionId: UInt64
    ) -> SlackComposeFacts {
        SlackComposeFacts(
            surfaceID: terminalSnapshot.fingerprint.surfaceID,
            revisionId: revisionId,
            role: terminalSnapshot.candidate.role,
            description: terminalSnapshot.candidate.description,
            windowTitle: terminalSnapshot.fingerprint.windowTitle,
            rawDraft: prepared.rawDraft,
            selectedRange: prepared.selectedRange,
            ghostPlacementArea: prepared.ghostPlacementArea,
            contextEvidence: prepared.contextEvidence
        )
    }

    static func surfaceFingerprint<Reader: AXReading>(
        from candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> SlackComposeSurfaceFingerprint? {
        let windowTitle = windowTitle(for: candidate.element, reader: reader) ?? ""
        return surfaceFingerprint(
            from: candidate,
            windowTitle: windowTitle,
            reader: reader
        )
    }

    static func surfaceFingerprint<Reader: AXReading>(
        from candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        windowTitle: String,
        reader: Reader
    ) -> SlackComposeSurfaceFingerprint? {
        return SlackComposeSurfaceFingerprint(
            surfaceID: makeSurfaceID(
                chromeAXNodeID: candidate.chromeAXNodeID,
                role: candidate.role,
                description: candidate.description,
                windowTitle: windowTitle
            ),
            windowTitle: windowTitle,
            role: candidate.role,
            description: candidate.description
        )
    }

    static func makeSurfaceID(
        chromeAXNodeID: String?,
        role: String,
        description: String,
        windowTitle: String
    ) -> String {
        SlackSurfaceIdentity.surfaceID(
            chromeAXNodeID: chromeAXNodeID,
            role: role,
            description: description,
            windowTitle: windowTitle
        )
    }

    static func windowTitle<Reader: AXReading>(
        from window: Reader.Element,
        reader: Reader
    ) -> String? {
        reader.stringAttribute(
            kAXTitleAttribute,
            from: window,
            timeout: SlackExtractionDefaults.axWindowTimeout
        )
    }

    private static func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> SlackComposeTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return SlackComposeTextRange(
            location: range.location,
            length: range.length
        )
    }

    private static func windowTitle<Reader: AXReading>(
        for element: Reader.Element,
        reader: Reader
    ) -> String? {
        guard let window = reader.elementAttribute(
            kAXWindowAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axWindowTimeout
        ) else {
            return nil
        }
        return reader.stringAttribute(
            kAXTitleAttribute,
            from: window,
            timeout: SlackExtractionDefaults.axWindowTimeout
        )
    }
}

struct SlackComposePreparedFacts {
    let rawDraft: String
    let selectedRange: SlackComposeTextRange
    let ghostPlacementArea: SuggestionPlacement?
    let contextEvidence:
        SurfaceContextEvidence<SlackContextObservation>
    let preReadRouteProof: SlackComposeRouteProof
}

struct SlackComposeTerminalSnapshot<Element> {
    let candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Element>
    let fingerprint: SlackComposeSurfaceFingerprint
}

struct SlackComposeRouteProof {
    let surfaceID: String
}

struct SlackComposeSurfaceFingerprint: Equatable {
    let surfaceID: String
    let windowTitle: String
    let role: String
    let description: String
}

@_spi(Validation)
public enum SlackComposeTerminalSnapshotPolicy {
    static func routeIsStable(
        prepared: SlackComposePreparedFacts,
        terminalFingerprint: SlackComposeSurfaceFingerprint
    ) -> Bool {
        routeIsStable(
            preReadSurfaceID:
                prepared.preReadRouteProof.surfaceID,
            terminalSurfaceID:
                terminalFingerprint.surfaceID
        )
    }

    public static func routeIsStable(
        preReadSurfaceID: String,
        terminalSurfaceID: String
    ) -> Bool {
        preReadSurfaceID == terminalSurfaceID
    }
}

@_spi(Validation)
public enum SlackSurfaceIdentity {
    public static func surfaceID(
        chromeAXNodeID: String?,
        role: String,
        description: String,
        windowTitle: String
    ) -> String {
        let components = [
            chromeAXNodeID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            role,
            description,
            windowTitle,
        ]
        return "slack:\(stableHash(components.joined(separator: "\u{1f}")))"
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
