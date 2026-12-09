import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias MessagesNativeMacSurfaceContracts = SurfaceContracts<MessagesSurfaceProductContract>

@_spi(Validation) public struct MessagesNativeMacSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: MessagesSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState
    public let contextText: [MessagesNativeMacContextTextBlockEvidence]

    public init(
        product: MessagesSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState,
        contextText: [MessagesNativeMacContextTextBlockEvidence]
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
        self.contextText = contextText
    }
}

@_spi(Validation) public struct MessagesNativeMacContextTextBlockEvidence: Equatable, Sendable {
    public let kind: MessagesTranscriptBlockKind
    public let rawDescription: String
    public let frame: CGRect?
    public let proximityRank: Int

    public init(
        kind: MessagesTranscriptBlockKind,
        rawDescription: String,
        frame: CGRect?,
        proximityRank: Int
    ) {
        self.kind = kind
        self.rawDescription = rawDescription
        self.frame = frame
        self.proximityRank = proximityRank
    }
}

@_spi(Validation) public struct MessagesNativeMacInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

public struct MessagesNativeMacSurfaceAdapter {
    public init() {}

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> MessagesNativeMacSurfaceContracts? {
        surfaceContracts(
            from: axRoot,
            revisionId: revisionId,
            reader: LiveAXReader()
        )
    }

    public func surfaceProductContract(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> MessagesSurfaceProductContract? {
        surfaceContracts(from: axRoot, revisionId: revisionId)?.product
    }

    public func suggestionSurfaceState(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> SuggestionSurfaceState? {
        suggestionSurfaceState(
            from: axRoot,
            revisionId: revisionId,
            reader: LiveAXReader()
        )
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> MessagesNativeMacSurfaceContracts? {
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
    ) -> MessagesNativeMacSurfaceValidationSnapshot? {
        guard let facts = facts(from: root, revisionId: revisionId, reader: reader),
              let contracts = contracts(from: facts) else {
            return nil
        }
        return MessagesNativeMacSurfaceValidationSnapshot(
            product: contracts.product,
            suggestionSurface: contracts.suggestionSurface,
            contextText:
                (facts.transcriptEvidence.provenValue?.blocks ?? []).map { block in
                MessagesNativeMacContextTextBlockEvidence(
                    kind: block.kind,
                    rawDescription: block.rawDescription,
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
    ) -> MessagesSurfaceProductContract? {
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
            contextOverride: .notRead(continuityProof: nil)
        ) else {
            return nil
        }
        return MessagesSuggestionSurfaceStateBuilder.build(from: facts)
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> MessagesNativeMacInjectionTarget? {
        let reader = LiveAXReader()
        guard let axRoot,
              let candidate = MessagesFocusedEditableFinder.find(in: axRoot, reader: reader),
              let facts = facts(
                  from: candidate,
                  root: axRoot,
                  revisionId: revisionId,
                  reader: reader,
                  contextOverride: .notRead(continuityProof: nil)
              ),
              let surface = MessagesSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return MessagesNativeMacInjectionTarget(
            surface: surface,
            element: candidate.element
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        contextOverride:
            SurfaceContextEvidence<MessagesTranscriptContext>? = nil
    ) -> MessagesComposeFacts? {
        guard let candidate = MessagesFocusedEditableFinder.find(in: root, reader: reader) else {
            return nil
        }
        return facts(
            from: candidate,
            root: root,
            revisionId: revisionId,
            reader: reader,
            contextOverride: contextOverride
        )
    }

    private func facts<Reader: AXReading>(
        from candidate: MessagesFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        contextOverride:
            SurfaceContextEvidence<MessagesTranscriptContext>? = nil
    ) -> MessagesComposeFacts? {
        guard let selectedRange = selectedTextRange(from: candidate.element, reader: reader) else {
            return nil
        }

        let rawDraft = reader.stringAttribute(
            kAXValueAttribute,
            from: candidate.element,
            timeout: MessagesExtractionDefaults.axSurfaceReadTimeout
        ) ?? ""
        let windowTitle = windowTitle(for: candidate.element, reader: reader) ?? ""
        let transcriptEvidence =
            contextOverride ?? MessagesContextTextExtractor.extract(
            from: root,
            reader: reader
        )

        return MessagesComposeFacts(
            surfaceID: MessagesSurfaceIdentity.surfaceID(
                role: candidate.role,
                description: candidate.description,
                identifier: candidate.identifier,
                help: candidate.help,
                windowTitle: windowTitle
            ),
            revisionId: revisionId,
            role: candidate.role,
            description: candidate.description,
            placeholder: candidate.placeholder,
            identifier: candidate.identifier,
            help: candidate.help,
            windowTitle: windowTitle,
            rawDraft: rawDraft,
            selectedRange: selectedRange,
            placement: MessagesPlacementExtractor.extract(
                from: candidate,
                selectedRange: selectedRange,
                reader: reader
            ),
            transcriptEvidence: transcriptEvidence
        )
    }

    private func contracts(from facts: MessagesComposeFacts) -> MessagesNativeMacSurfaceContracts? {
        guard let product = MessagesSurfaceProductContractBuilder.build(from: facts),
              let suggestionSurface = MessagesSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return MessagesNativeMacSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> MessagesTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: MessagesExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return MessagesTextRange(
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
            timeout: MessagesExtractionDefaults.axWindowTimeout
        ) else {
            return nil
        }
        return reader.stringAttribute(
            kAXTitleAttribute,
            from: window,
            timeout: MessagesExtractionDefaults.axWindowTimeout
        )
    }
}

@_spi(Validation)
public enum MessagesSurfaceIdentity {
    public static func surfaceID(
        role: String,
        description: String,
        identifier: String,
        help: String,
        windowTitle: String
    ) -> String {
        let components = [
            role,
            description,
            identifier,
            help,
            windowTitle,
        ]
        return "messages:\(stableHash(components.joined(separator: "\u{1f}")))"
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
