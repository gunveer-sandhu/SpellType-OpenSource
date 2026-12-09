import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias OutlookNativeMacSurfaceContracts = SurfaceContracts<OutlookSurfaceProductContract>

@_spi(Validation) public struct OutlookNativeMacSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: OutlookSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState

    public init(
        product: OutlookSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
    }
}

@_spi(Validation) public struct OutlookNativeMacInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

private enum OutlookBodyReadScope: Equatable {
    case fullContext
    case surfaceOnly

    var diagnosticName: String {
        switch self {
        case .fullContext:
            return "fullContext"
        case .surfaceOnly:
            return "surfaceOnly"
        }
    }
}

private struct OutlookBodyReadResult {
    let userDraft: String
    let source: String
}

public struct OutlookNativeMacSurfaceAdapter {
    public init() {}

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> OutlookNativeMacSurfaceContracts? {
        surfaceContracts(
            from: axRoot,
            revisionId: revisionId,
            reader: LiveAXReader()
        )
    }

    public func surfaceProductContract(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> OutlookSurfaceProductContract? {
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
    ) -> OutlookNativeMacSurfaceContracts? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: .fullContext
        ) else {
            return nil
        }
        return contracts(from: facts)
    }

    @_spi(Validation)
    public func surfaceValidationSnapshot<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> OutlookNativeMacSurfaceValidationSnapshot? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: .fullContext
        ),
            let contracts = contracts(from: facts) else {
            return nil
        }
        return OutlookNativeMacSurfaceValidationSnapshot(
            product: contracts.product,
            suggestionSurface: contracts.suggestionSurface
        )
    }

    @_spi(Validation)
    public func surfaceProductContract<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> OutlookSurfaceProductContract? {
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
            bodyReadScope: .surfaceOnly
        ) else {
            return nil
        }
        return OutlookSuggestionSurfaceStateBuilder.build(from: facts)
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> OutlookNativeMacInjectionTarget? {
        let reader = LiveAXReader()
        guard let axRoot,
              let candidate = OutlookFocusedEditableFinder.find(in: axRoot, reader: reader),
              let facts = facts(
                  from: candidate,
                  revisionId: revisionId,
                  reader: reader,
                  bodyReadScope: .surfaceOnly
              ),
              let surface = OutlookSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return OutlookNativeMacInjectionTarget(
            surface: surface,
            element: candidate.element
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        bodyReadScope: OutlookBodyReadScope
    ) -> OutlookComposeFacts? {
        var trace = OutlookExtractionTrace(
            revisionId: revisionId,
            source: "root"
        )
        guard let candidate = OutlookFocusedEditableFinder.find(in: root, reader: reader) else {
            trace.mark("finder", outcome: "missing")
            trace.complete("candidateMissing")
            return nil
        }
        trace.mark(
            "finder",
            outcome: "found",
            fields: candidateDiagnosticFields(candidate)
        )
        return facts(
            from: candidate,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: bodyReadScope,
            trace: &trace
        )
    }

    private func facts<Reader: AXReading>(
        from candidate: OutlookFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        reader: Reader,
        bodyReadScope: OutlookBodyReadScope
    ) -> OutlookComposeFacts? {
        var trace = OutlookExtractionTrace(
            revisionId: revisionId,
            source: "candidate"
        )
        trace.mark(
            "finder",
            outcome: "preResolved",
            fields: candidateDiagnosticFields(candidate)
        )
        return facts(
            from: candidate,
            revisionId: revisionId,
            reader: reader,
            bodyReadScope: bodyReadScope,
            trace: &trace
        )
    }

    private func facts<Reader: AXReading>(
        from candidate: OutlookFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        reader: Reader,
        bodyReadScope: OutlookBodyReadScope,
        trace: inout OutlookExtractionTrace
    ) -> OutlookComposeFacts? {
        guard let selectedRange = selectedTextRange(from: candidate.element, reader: reader) else {
            trace.mark("selectedRange", outcome: "missing")
            trace.complete("selectedRangeMissing")
            return nil
        }
        trace.mark(
            "selectedRange",
            outcome: "read",
            fields: [
                "selectedRangeLocation": String(selectedRange.location),
                "selectedRangeLength": String(selectedRange.length),
            ]
        )
        guard selectedRange.length == 0 else {
            trace.complete("selectedRangeNonCollapsed")
            return nil
        }

        guard let bodyRead = bodyReadResult(
            from: candidate.element,
            selectedRange: selectedRange,
            scope: bodyReadScope,
            reader: reader,
            trace: &trace
        ) else {
            trace.complete("bodyReadRejected")
            return nil
        }
        trace.mark(
            "bodyRead",
            outcome: bodyRead.source,
            fields: [
                "bodyReadScope": bodyReadScope.diagnosticName,
                "userDraftLength": String(bodyRead.userDraft.count),
            ]
        )

        guard let structureRead =
            OutlookComposeStructureExtractor.read(
                from: candidate.element,
                exactUserDraft: bodyRead.userDraft,
                includeProductEvidence:
                    bodyReadScope == .fullContext,
                reader: reader
            ) else {
            trace.mark(
                "composeStructure",
                outcome: "unsupported"
            )
            trace.complete("composeStructureUnsupported")
            return nil
        }
        trace.mark(
            "composeStructure",
            outcome:
                structureRead
                    .draftBoundaryProof.rawValue,
            fields: [
                "composerOwnershipProof":
                    structureRead
                        .composerOwnershipProof?
                        .rawValue ?? "notRead",
                "priorMessageBlockCount":
                    structureRead.priorMessageBlocks
                    .map { String($0.count) } ?? "notRead",
            ]
        )

        let productEvidence:
            OutlookComposeProductEvidence?
        switch bodyReadScope {
        case .fullContext:
            guard let value = makeProductEvidence(
                from: structureRead,
                editor: candidate.element,
                reader: reader
            ) else {
                trace.mark(
                    "productEvidence",
                    outcome: "unsupported"
                )
                trace.complete(
                    "productEvidenceUnsupported"
                )
                return nil
            }
            productEvidence = value
            trace.mark(
                "productEvidence",
                outcome: "proven",
                fields: [
                    "subjectLength":
                        String(
                            value
                                .subjectFieldEvidence
                                .text.count
                        ),
                    "composerOwnershipProof":
                        value
                            .composerOwnershipProof
                            .rawValue,
                ]
            )
        case .surfaceOnly:
            productEvidence = nil
        }

        let placementExtraction = OutlookPlacementExtractor.extract(
            from: candidate,
            selectedRange: selectedRange,
            reader: reader
        )
        let placement = placementExtraction.placement
        trace.mark(
            "placement",
            outcome: placement == nil ? "missing" : "read",
            fields: placementDiagnosticFields(placementExtraction)
        )

        let facts = OutlookComposeFacts(
            surfaceID: OutlookSurfaceIdentity.surfaceID(
                role: candidate.role,
                domIdentifier: candidate.domIdentifier,
                windowTitle: candidate.windowTitle,
                windowFrame: candidate.windowFrame,
                composeFrame: candidate.frame
            ),
            revisionId: revisionId,
            role: candidate.role,
            domIdentifier: candidate.domIdentifier,
            windowTitle: candidate.windowTitle,
            userDraft: bodyRead.userDraft,
            selectedRange: selectedRange,
            draftBoundaryProof:
                structureRead.draftBoundaryProof,
            productEvidence: productEvidence,
            placement: placement
        )
        trace.complete(
            "success",
            fields: [
                "surfaceID": facts.surfaceID,
                "userDraftLength": String(facts.userDraft.count),
                "hasProductEvidence":
                    facts.productEvidence == nil
                    ? "false"
                    : "true",
                "hasPlacement": placement == nil ? "false" : "true",
            ]
        )
        return facts
    }

    private func bodyReadResult<Reader: AXReading>(
        from element: Reader.Element,
        selectedRange: OutlookTextRange,
        scope: OutlookBodyReadScope,
        reader: Reader,
        trace: inout OutlookExtractionTrace
    ) -> OutlookBodyReadResult? {
        guard selectedRange.location >= 0,
              selectedRange.length >= 0 else {
            trace.mark("bodyRead", outcome: "invalidSelectedRange")
            return nil
        }

        switch scope {
        case .fullContext:
            return fullBodyReadResult(
                from: element,
                selectedRange: selectedRange,
                reader: reader,
                source: "fullBody"
            )
        case .surfaceOnly:
            return surfaceOnlyBodyReadResult(
                from: element,
                selectedRange: selectedRange,
                reader: reader,
                trace: &trace
            )
        }
    }

    private func fullBodyReadResult<Reader: AXReading>(
        from element: Reader.Element,
        selectedRange: OutlookTextRange,
        reader: Reader,
        source: String
    ) -> OutlookBodyReadResult? {
        guard let rawBody = reader.stringAttribute(
            kAXValueAttribute,
            from: element,
            timeout: OutlookExtractionDefaults.axSurfaceReadTimeout
        ),
            let userDraft = rawBody.utf16Prefix(
                length: selectedRange.location
            ) else {
            return nil
        }
        return OutlookBodyReadResult(
            userDraft: userDraft,
            source: source
        )
    }

    private func surfaceOnlyBodyReadResult<Reader: AXReading>(
        from element: Reader.Element,
        selectedRange: OutlookTextRange,
        reader: Reader,
        trace: inout OutlookExtractionTrace
    ) -> OutlookBodyReadResult? {
        guard let rawUserDraft = attributedText(
            from: element,
            range: OutlookTextRange(location: 0, length: selectedRange.location),
            reader: reader
        ) else {
            trace.mark("surfaceBodyPrefix", outcome: "attributedPrefixMissing")
            return nil
        }

        return OutlookBodyReadResult(
            userDraft: rawUserDraft,
            source: "surfacePrefix"
        )
    }

    private func attributedText<Reader: AXReading>(
        from element: Reader.Element,
        range: OutlookTextRange,
        reader: Reader
    ) -> String? {
        guard range.location >= 0,
              range.length >= 0 else {
            return nil
        }
        guard range.length > 0 else { return "" }
        return reader.attributedString(
            for: CFRange(location: range.location, length: range.length),
            from: element,
            timeout: OutlookExtractionDefaults.axSurfaceReadTimeout
        )?.string
    }

    private func makeProductEvidence<Reader: AXReading>(
        from structureRead:
            OutlookComposeBodyStructureRead,
        editor: Reader.Element,
        reader: Reader
    ) -> OutlookComposeProductEvidence? {
        guard let composerOwnershipProof =
            structureRead.composerOwnershipProof,
            let priorMessageBlocks =
                structureRead.priorMessageBlocks,
            let subjectFieldEvidence =
                OutlookSubjectFieldExtractor.evidence(
                    for: editor,
                    reader: reader
                ) else {
            return nil
        }

        let continuityProof =
            SurfaceContextContinuityProof(
                opaqueIdentity:
                    OutlookContextContinuityIdentity
                        .identity(
                            subject:
                                subjectFieldEvidence.text,
                            ownership:
                                composerOwnershipProof,
                            blocks: priorMessageBlocks
                        )
            )
        let readProof = SurfaceContextReadProof(
            continuityProof: continuityProof
        )
        let priorMessageContextEvidence:
            SurfaceContextEvidence<
                [ContextTextBlock]
            >
        if priorMessageBlocks.isEmpty {
            priorMessageContextEvidence =
                .provenEmpty(proof: readProof)
        } else {
            priorMessageContextEvidence = .proven(
                priorMessageBlocks,
                proof: readProof
            )
        }

        return OutlookComposeProductEvidence(
            subjectFieldEvidence:
                subjectFieldEvidence,
            composerOwnershipProof:
                composerOwnershipProof,
            priorMessageContextEvidence:
                priorMessageContextEvidence
        )
    }

    private func contracts(from facts: OutlookComposeFacts) -> OutlookNativeMacSurfaceContracts? {
        guard let product = OutlookSurfaceProductContractBuilder.build(from: facts),
              let suggestionSurface = OutlookSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return OutlookNativeMacSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> OutlookTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: OutlookExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return OutlookTextRange(
            location: range.location,
            length: range.length
        )
    }

    private func candidateDiagnosticFields<Element>(
        _ candidate: OutlookFocusedEditableFinder.FocusedEditableCandidate<Element>
    ) -> [String: String] {
        var fields: [String: String] = [
            "candidateRole": candidate.role,
            "candidateDOMIdentifier": candidate.domIdentifier,
            "candidateFrame": frameDescription(candidate.frame),
            "finderStrategy": candidate.finderStrategy,
            "windowTitleLength": String(candidate.windowTitle.count),
        ]
        if let windowFrame = candidate.windowFrame {
            fields["windowFrame"] = frameDescription(windowFrame)
        }
        return fields
    }

    private func placementDiagnosticFields(
        _ extraction: OutlookPlacementExtraction
    ) -> [String: String] {
        let placement = extraction.placement
        guard let placement else {
            return [
                "hasPlacement": "false",
                "placementOutcome": extraction.outcome.rawValue,
            ]
        }
        var fields: [String: String] = [
            "hasPlacement": "true",
            "placementOutcome": extraction.outcome.rawValue,
            "remainingInlineWidth": format(placement.remainingInlineWidth),
            "lineHeight": placement.lineHeight.map(format) ?? "nil",
            "fontName": placement.fontName ?? "nil",
            "fontSize": placement.fontSize.map(format) ?? "nil",
        ]
        fields["composeFrame"] = frameDescription(placement.composeFrame)
        fields["caretRect"] = frameDescription(placement.caretRect)
        return fields
    }

    private func frameDescription(_ frame: CGRect) -> String {
        [
            frame.origin.x,
            frame.origin.y,
            frame.size.width,
            frame.size.height,
        ]
        .map { format($0) }
        .joined(separator: ",")
    }

    private func format(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }
}

private enum OutlookContextContinuityIdentity {
    static func identity(
        subject: String,
        ownership: OutlookComposerOwnershipProof,
        blocks: [ContextTextBlock]
    ) -> String {
        let values = [
            ownership.rawValue,
            subject,
            blocks.map(\.text).joined(
                separator: "\u{1e}"
            ),
        ]
        var hash: UInt64 =
            14_695_981_039_346_656_037
        for byte in values
            .joined(separator: "\u{1f}")
            .utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "outlook-compose:\(String(hash, radix: 16))"
    }
}

private extension String {
    func utf16Prefix(length: Int) -> String? {
        guard length >= 0,
              length <= utf16.count else {
            return nil
        }
        let utf16Index = utf16.index(
            utf16.startIndex,
            offsetBy: length
        )
        guard let index = String.Index(
            utf16Index,
            within: self
        ) else {
            return nil
        }
        return String(self[..<index])
    }
}

#if DEBUG
private struct OutlookExtractionTrace {
    private let revisionId: UInt64
    private let source: String
    private let startedAt: CFAbsoluteTime
    private var previousAt: CFAbsoluteTime

    init(revisionId: UInt64, source: String) {
        let now = CFAbsoluteTimeGetCurrent()
        self.revisionId = revisionId
        self.source = source
        self.startedAt = now
        self.previousAt = now
    }

    mutating func mark(
        _ phase: String,
        outcome: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        OutlookSurfaceDiagnostics.recordExtractionPhase(
            source: source,
            revisionId: revisionId,
            phase: phase,
            outcome: outcome,
            durationMs: (now - previousAt) * 1_000,
            fields: fields()
        )
        previousAt = now
    }

    func complete(
        _ outcome: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        OutlookSurfaceDiagnostics.recordExtractionCompleted(
            source: source,
            revisionId: revisionId,
            outcome: outcome,
            durationMs: (CFAbsoluteTimeGetCurrent() - startedAt) * 1_000,
            fields: fields()
        )
    }
}
#else
private struct OutlookExtractionTrace {
    init(revisionId: UInt64, source: String) {
        _ = revisionId
        _ = source
    }

    mutating func mark(
        _ phase: String,
        outcome: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        _ = phase
        _ = outcome
        _ = fields
    }

    func complete(
        _ outcome: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        _ = outcome
        _ = fields
    }
}
#endif

@_spi(Validation)
public enum OutlookSurfaceIdentity {
    public static func surfaceID(
        role: String,
        domIdentifier: String,
        windowTitle: String,
        windowFrame: CGRect?,
        composeFrame: CGRect
    ) -> String {
        let components = [
            role,
            domIdentifier,
            windowTitle,
            windowFrameComponent(windowFrame),
            composeFrameComponent(composeFrame),
        ]
        return "outlook:\(stableHash(components.joined(separator: "\u{1f}")))"
    }

    private static func windowFrameComponent(_ frame: CGRect?) -> String {
        guard let frame else { return "" }
        return [
            frame.origin.x,
            frame.origin.y,
            frame.size.width,
        ]
        .map { String(Int($0.rounded())) }
        .joined(separator: ",")
    }

    private static func composeFrameComponent(_ frame: CGRect) -> String {
        [
            frame.origin.x,
            frame.origin.y,
            frame.size.width,
        ]
        .map { String(Int($0.rounded())) }
        .joined(separator: ",")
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
