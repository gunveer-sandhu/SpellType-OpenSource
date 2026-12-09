import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias WhatsAppNativeMacSurfaceContracts = SurfaceContracts<WhatsAppSurfaceProductContract>

private enum WhatsAppContextReadScope {
    case fullContext
    case surfaceOnly
}

@_spi(Validation) public struct WhatsAppNativeMacSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: WhatsAppSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState
    public let contextText: [WhatsAppNativeMacContextTextBlockEvidence]

    public init(
        product: WhatsAppSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState,
        contextText: [WhatsAppNativeMacContextTextBlockEvidence]
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
        self.contextText = contextText
    }
}

@_spi(Validation) public struct WhatsAppNativeMacContextTextBlockEvidence: Equatable, Sendable {
    public let rawText: String
    public let frame: CGRect?
    public let proximityRank: Int

    public init(
        rawText: String,
        frame: CGRect?,
        proximityRank: Int
    ) {
        self.rawText = rawText
        self.frame = frame
        self.proximityRank = proximityRank
    }
}

@_spi(Validation) public struct WhatsAppNativeMacInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

public struct WhatsAppNativeMacSurfaceAdapter {
    public init() {}

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> WhatsAppNativeMacSurfaceContracts? {
        surfaceContracts(
            from: axRoot,
            revisionId: revisionId,
            reader: LiveAXReader()
        )
    }

    public func surfaceProductContract(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> WhatsAppSurfaceProductContract? {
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
    ) -> WhatsAppNativeMacSurfaceContracts? {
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
    ) -> WhatsAppNativeMacSurfaceValidationSnapshot? {
        guard let facts = facts(from: root, revisionId: revisionId, reader: reader),
              let contracts = contracts(from: facts) else {
            return nil
        }
        return WhatsAppNativeMacSurfaceValidationSnapshot(
            product: contracts.product,
            suggestionSurface: contracts.suggestionSurface,
            contextText: (facts.contextEvidence.provenValue ?? []).map {
                block in
                WhatsAppNativeMacContextTextBlockEvidence(
                    rawText: block.rawText,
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
    ) -> WhatsAppSurfaceProductContract? {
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
            contextReadScope: .surfaceOnly
        ) else {
            return nil
        }
        return WhatsAppSuggestionSurfaceStateBuilder.build(from: facts)
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> WhatsAppNativeMacInjectionTarget? {
        let reader = LiveAXReader()
        guard let axRoot,
              let candidate = WhatsAppFocusedEditableFinder.find(in: axRoot, reader: reader),
              let facts = facts(
                  from: candidate,
                  root: axRoot,
                  revisionId: revisionId,
                  reader: reader,
                  contextReadScope: .surfaceOnly
              ),
              let surface = WhatsAppSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return WhatsAppNativeMacInjectionTarget(
            surface: surface,
            element: candidate.element
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        contextReadScope: WhatsAppContextReadScope = .fullContext,
        contextEvidenceOverride:
            SurfaceContextEvidence<[WhatsAppContextTextBlock]>? = nil
    ) -> WhatsAppComposeFacts? {
        guard let candidate = WhatsAppFocusedEditableFinder.find(in: root, reader: reader) else {
            return nil
        }
        return facts(
            from: candidate,
            root: root,
            revisionId: revisionId,
            reader: reader,
            contextReadScope: contextReadScope,
            contextEvidenceOverride: contextEvidenceOverride
        )
    }

    private func facts<Reader: AXReading>(
        from candidate: WhatsAppFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        contextReadScope: WhatsAppContextReadScope = .fullContext,
        contextEvidenceOverride:
            SurfaceContextEvidence<[WhatsAppContextTextBlock]>? = nil
    ) -> WhatsAppComposeFacts? {
        guard let selectedRange = selectedTextRange(from: candidate.element, reader: reader) else {
            return nil
        }

        let rawDraft = reader.stringAttribute(
            kAXValueAttribute,
            from: candidate.element,
            timeout: WhatsAppExtractionDefaults.axSurfaceReadTimeout
        ) ?? ""
        let windowTitle = windowTitle(for: candidate.element, reader: reader) ?? ""
        guard let context =
                WhatsAppContextTextExtractor.surfaceIdentityContext(
                    nearCompose: candidate.element,
                    reader: reader
                ) else {
            return nil
        }
        let contextEvidence:
            SurfaceContextEvidence<[WhatsAppContextTextBlock]>
        if let contextEvidenceOverride {
            contextEvidence = contextEvidenceOverride
        } else {
            switch contextReadScope {
            case .fullContext:
                contextEvidence = WhatsAppContextTextExtractor.extract(
                    from: root,
                    identityEvidence:
                        context.identityEvidence,
                    reader: reader
                )
            case .surfaceOnly:
                contextEvidence = .notRead(continuityProof: nil)
            }
        }
        return WhatsAppComposeFacts(
            surfaceID: WhatsAppSurfaceIdentity.surfaceID(
                role: candidate.role,
                description: candidate.description,
                identifier: candidate.identifier,
                transcriptDescription:
                    context.identityEvidence.rawDescription,
                windowTitle: windowTitle
            ),
            revisionId: revisionId,
            role: candidate.role,
            description: candidate.description,
            identifier: candidate.identifier,
            windowTitle: windowTitle,
            rawDraft: rawDraft,
            selectedRange: selectedRange,
            transcriptIdentityEvidence:
                context.identityEvidence,
            placement: WhatsAppPlacementExtractor.extract(
                from: candidate,
                selectedRange: selectedRange,
                rawDraft: rawDraft,
                reader: reader
            ),
            contextEvidence: contextEvidence
        )
    }

    private func contracts(from facts: WhatsAppComposeFacts) -> WhatsAppNativeMacSurfaceContracts? {
        guard let product = WhatsAppSurfaceProductContractBuilder.build(from: facts),
              let suggestionSurface = WhatsAppSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return WhatsAppNativeMacSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> WhatsAppTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: WhatsAppExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return WhatsAppTextRange(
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
            timeout: WhatsAppExtractionDefaults.axWindowTimeout
        ) else {
            return nil
        }
        return reader.stringAttribute(
            kAXTitleAttribute,
            from: window,
            timeout: WhatsAppExtractionDefaults.axWindowTimeout
        )
    }
}

@_spi(Validation)
public enum WhatsAppSurfaceIdentity {
    public static func surfaceID(
        role: String,
        description: String,
        identifier: String,
        transcriptDescription: String,
        windowTitle: String
    ) -> String {
        let components = [
            role,
            description,
            identifier,
            transcriptDescription,
            windowTitle,
        ]
        return "whatsapp:\(stableHash(components.joined(separator: "\u{1f}")))"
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
