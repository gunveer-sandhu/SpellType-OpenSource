import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias CodexNativeMacSurfaceContracts = SurfaceContracts<CodexSurfaceProductContract>

private struct CodexSurfaceContractsAXRoot: @unchecked Sendable {
    let element: AXUIElement?
}

/// Serializes the expensive transcript traversal away from MainActor. AX reads
/// are synchronous, so merely wrapping them in an async API would still block
/// physical-input semantics unless the work is owned by a separate executor.
/// Serialization also prevents superseded reads from piling concurrent AX
/// pressure onto the host while cancellation drains at traversal boundaries.
private actor CodexSurfaceContractsReadExecutor {
    func read(
        adapter: CodexNativeMacSurfaceAdapter,
        root: CodexSurfaceContractsAXRoot,
        revisionId: UInt64
    ) -> CodexNativeMacSurfaceContracts? {
        guard !Task.isCancelled else { return nil }
        let contracts = adapter.surfaceContracts(
            from: root.element,
            revisionId: revisionId
        )
        return Task.isCancelled ? nil : contracts
    }
}

@_spi(Validation) public struct CodexNativeMacSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: CodexSurfaceProductContract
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
        SurfaceContextEvidence<[CodexTranscriptExchange]>

    public init(
        product: CodexSurfaceProductContract,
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
            SurfaceContextEvidence<[CodexTranscriptExchange]>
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

@_spi(Validation) public struct CodexNativeMacInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

public struct CodexNativeMacSurfaceAdapter: Sendable {
    private static let surfaceContractsReadExecutor =
        CodexSurfaceContractsReadExecutor()

    private let responseSelectionStore:
        CodexResponseSelectionCaptureStore

    public init(
        responseSelectionStore:
            CodexResponseSelectionCaptureStore =
                CodexResponseSelectionCaptureStore()
    ) {
        self.responseSelectionStore = responseSelectionStore
    }

    /// Returns the same stateless adapter behavior bound to the capture store
    /// owned by the surrounding Codex surface session.
    public func withResponseSelectionStore(
        _ responseSelectionStore:
            CodexResponseSelectionCaptureStore
    ) -> CodexNativeMacSurfaceAdapter {
        CodexNativeMacSurfaceAdapter(
            responseSelectionStore: responseSelectionStore
        )
    }

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> CodexNativeMacSurfaceContracts? {
        guard let read = liveComposeRead(
            from: axRoot,
            revisionId: revisionId,
            reader: LiveAXReader()
        ) else {
            return nil
        }
        return contracts(from: read.facts)
    }

    /// Reads full product context on a serial non-main executor. The returned
    /// contracts remain subject to Application's capture-to-commit mutation
    /// fence, so a host change during this work is discarded rather than
    /// publishing stale context.
    @MainActor
    public func surfaceContractsOffMain(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) async -> CodexNativeMacSurfaceContracts? {
        await Self.surfaceContractsReadExecutor.read(
            adapter: self,
            root: CodexSurfaceContractsAXRoot(
                element: axRoot
            ),
            revisionId: revisionId
        )
    }

    public func surfaceProductContract(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> CodexSurfaceProductContract? {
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
        return CodexSuggestionSurfaceStateBuilder.build(from: read.facts)
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        responseAnnotationContext:
            CodexResponseAnnotationCommentContext? = nil
    ) -> CodexNativeMacSurfaceContracts? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            reader: reader,
            responseAnnotationContext: responseAnnotationContext
        ) else {
            return nil
        }
        return contracts(from: facts)
    }

    @_spi(Validation)
    public func surfaceValidationSnapshot<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        responseAnnotationContext:
            CodexResponseAnnotationCommentContext? = nil
    ) -> CodexNativeMacSurfaceValidationSnapshot? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            reader: reader,
            responseAnnotationContext: responseAnnotationContext
        ),
              let contracts = contracts(from: facts) else {
            return nil
        }
        return CodexNativeMacSurfaceValidationSnapshot(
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
        reader: Reader,
        responseAnnotationContext:
            CodexResponseAnnotationCommentContext? = nil
    ) -> CodexSurfaceProductContract? {
        surfaceContracts(
            from: root,
            revisionId: revisionId,
            reader: reader,
            responseAnnotationContext: responseAnnotationContext
        )?.product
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
        return CodexSuggestionSurfaceStateBuilder.build(from: facts)
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> CodexNativeMacInjectionTarget? {
        let reader = LiveAXReader()
        guard let read = liveComposeRead(
            from: axRoot,
            revisionId: revisionId,
            reader: reader,
            includeTranscriptContext: false
        ),
              let surface = CodexSuggestionSurfaceStateBuilder.build(from: read.facts) else {
            return nil
        }
        return CodexNativeMacInjectionTarget(
            surface: surface,
            element: read.candidate.element
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        includeTranscriptContext: Bool = true,
        responseAnnotationContext:
            CodexResponseAnnotationCommentContext? = nil
    ) -> CodexComposeFacts? {
        guard let candidate = CodexFocusedEditableFinder.find(
            in: root,
            reader: reader,
            includeTaskTranscriptScope: includeTranscriptContext
        ) else {
            return nil
        }
        return facts(
            from: candidate,
            transcriptRoot: candidate.transcriptRoot,
            revisionId: revisionId,
            reader: reader,
            includeTranscriptContext: includeTranscriptContext,
            responseAnnotationContext: responseAnnotationContext
        )
    }

    private func liveComposeRead(
        from root: AXUIElement?,
        revisionId: UInt64,
        reader: LiveAXReader,
        includeTranscriptContext: Bool = true
    ) -> CodexLiveComposeRead? {
        guard let root else { return nil }
        guard let candidate = CodexFocusedEditableFinder.find(
            in: root,
            reader: reader,
            includeTaskTranscriptScope: includeTranscriptContext
        ) else {
            return nil
        }
        let responseAnnotationContext =
            liveResponseAnnotationContext(
                for: candidate,
                reader: reader
            )
        guard let facts = facts(
            from: candidate,
            transcriptRoot: candidate.transcriptRoot,
            revisionId: revisionId,
            reader: reader,
            includeTranscriptContext: includeTranscriptContext,
            responseAnnotationContext: responseAnnotationContext
        ) else {
            return nil
        }
        return CodexLiveComposeRead(
            candidate: candidate,
            facts: facts
        )
    }

    private func liveResponseAnnotationContext(
        for candidate: CodexFocusedEditableFinder
            .FocusedEditableCandidate<AXUIElement>,
        reader: LiveAXReader
    ) -> CodexResponseAnnotationCommentContext? {
        guard candidate.writingTarget ==
                .responseAnnotationComment,
              let annotationIdentity =
                candidate.responseAnnotationIdentity else {
            return nil
        }
        var processIdentifier: pid_t = 0
        guard AXUIElementGetPid(
            candidate.element,
            &processIdentifier
        ) == .success,
        let focusedWindow = reader.elementAttribute(
            kAXWindowAttribute,
            from: candidate.element,
            timeout: CodexExtractionDefaults.axWindowTimeout
        ),
        !Task.isCancelled,
        let capture = responseSelectionStore
            .currentSelection(
                processIdentifier: processIdentifier,
                focusedWindow: focusedWindow,
                annotationEditor: candidate.element,
                annotationIdentity: annotationIdentity
            ) else {
            return nil
        }
        return CodexResponseAnnotationCommentContext(
            annotationIdentity: annotationIdentity,
            selectedExcerpt: capture.selectedExcerpt,
            selectedExcerptUTF16Range:
                capture.selectedExcerptUTF16Range,
            originatingUserTurn:
                capture.originatingUserTurn,
            originatingAssistantMessage:
                capture.originatingAssistantMessage,
            sourceSelectionIdentity:
                capture.sourceSelectionIdentity
        )
    }

    private func facts<Reader: AXReading>(
        from candidate: CodexFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        transcriptRoot: Reader.Element?,
        revisionId: UInt64,
        reader: Reader,
        includeTranscriptContext: Bool = true,
        responseAnnotationContext:
            CodexResponseAnnotationCommentContext? = nil
    ) -> CodexComposeFacts? {
        guard let writingTarget = writingTarget(
            for: candidate,
            responseAnnotationContext: responseAnnotationContext
        ) else {
            return nil
        }
        guard let rawDraft = reader.stringAttribute(
                  kAXValueAttribute,
                  from: candidate.element,
                  timeout: CodexExtractionDefaults.axSurfaceReadTimeout
              ),
              let selectedRange = selectedTextRange(from: candidate.element, reader: reader) else {
            return nil
        }

        let emptyPlaceholderDecoration =
            CodexDraftNormalizer.emptyPlaceholderDecorationIfNeeded(
                rawDraft: rawDraft,
                selectedRange: selectedRange,
                placeholder: candidate.placeholder
            ) {
                hasEmptyPlaceholderDecoration(
                    in: candidate.element,
                    reader: reader,
                    expectedPlaceholderText:
                        candidate.writingTarget ==
                            .responseAnnotationComment
                            ? "Add an optional comment…"
                            : nil
                )
            }
        let draft = CodexDraftNormalizer.normalize(
            rawDraft: rawDraft,
            selectedRange: selectedRange,
            placeholder: candidate.placeholder,
            hasEmptyPlaceholderDecoration:
                emptyPlaceholderDecoration
        )
        let windowTitle = windowTitle(for: candidate.element, reader: reader) ?? ""
        // A response-annotation editor is already bound to an exact captured
        // user turn, assistant response, and selected range. Rewalking the
        // task transcript cannot strengthen that proof, and doing so on every
        // live-draft refresh makes stable context churn with the draft. Keep
        // transcript traversal exclusive to the task composer.
        let shouldReadTranscriptContext =
            includeTranscriptContext &&
                candidate.writingTarget == .taskComposer
        let transcriptEvidence = transcriptEvidence(
            in: transcriptRoot,
            reader: reader,
            includeTranscriptContext: shouldReadTranscriptContext,
            taskTranscriptIsProvenEmpty:
                candidate.taskTranscriptIsProvenEmpty
        )
        return CodexComposeFacts(
            surfaceID: CodexSurfaceIdentity.surfaceID(
                role: candidate.role,
                subrole: candidate.subrole,
                description: candidate.description,
                title: candidate.title,
                placeholder: candidate.placeholder,
                identifier: candidate.identifier,
                help: candidate.help,
                windowTitle: windowTitle,
                domClasses: candidate.domClasses,
                writingTarget: writingTarget
            ),
            revisionId: revisionId,
            role: candidate.role,
            subrole: candidate.subrole,
            description: candidate.description,
            title: candidate.title,
            placeholder: candidate.placeholder,
            identifier: candidate.identifier,
            help: candidate.help,
            windowTitle: windowTitle,
            domClasses: candidate.domClasses,
            rawDraft: rawDraft,
            draft: draft,
            selectedRange: selectedRange,
            placement: CodexPlacementExtractor.extract(
                from: candidate,
                draft: draft,
                selectedRange: selectedRange,
                reader: reader
            ),
            writingTarget: writingTarget,
            transcriptEvidence: transcriptEvidence
        )
    }

    private func transcriptEvidence<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader,
        includeTranscriptContext: Bool,
        taskTranscriptIsProvenEmpty: Bool
    ) -> SurfaceContextEvidence<[CodexTranscriptExchange]> {
        guard includeTranscriptContext else {
            // The current AX tree has no proven task/thread identifier.
            // Element identity is not sufficient because the transcript
            // container may survive navigation between tasks.
            return .notRead(continuityProof: nil)
        }
        let readProof = SurfaceContextReadProof(
            continuityProof: nil
        )
        if taskTranscriptIsProvenEmpty {
            return .provenEmpty(proof: readProof)
        }
        switch CodexTranscriptExtractor.read(
            in: root,
            reader: reader
        ) {
        case .provenEmpty:
            return .provenEmpty(proof: readProof)
        case .proven(let context):
            return .proven(
                context.exchanges,
                proof: readProof
            )
        case .partial(let context, let omission):
            return .partial(
                context.exchanges,
                proof: readProof,
                omission: omission
            )
        case .unavailable(let reason):
            return .unavailable(SurfaceContextUnavailability(
                reason: reason,
                continuityProof: nil
            ))
        }
    }

    private func contracts(from facts: CodexComposeFacts) -> CodexNativeMacSurfaceContracts? {
        guard let product = CodexSurfaceProductContractBuilder.build(from: facts),
              let suggestionSurface = CodexSuggestionSurfaceStateBuilder.build(from: facts) else {
            return nil
        }
        return CodexNativeMacSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> CodexTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return CodexTextRange(
            location: range.location,
            length: range.length
        )
    }

    private func hasEmptyPlaceholderDecoration<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        expectedPlaceholderText: String?
    ) -> Bool {
        guard let children = reader.children(
            of: element,
            timeout: CodexExtractionDefaults.axSurfaceReadTimeout
        ), children.count == 1, let child = children.first else {
            return false
        }
        let classes: [String]
        if let classList = reader.stringListAttribute(
            "AXDOMClassList",
            from: child,
            timeout: CodexExtractionDefaults.axSurfaceReadTimeout
        ) {
            classes = classList.flatMap {
                $0.split(whereSeparator: \.isWhitespace).map(String.init)
            }
        } else if let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: child,
            timeout: CodexExtractionDefaults.axSurfaceReadTimeout
        ) {
            classes = classString
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
        } else {
            return false
        }
        let normalizedClasses = classes.map { $0.lowercased() }
        guard let expectedPlaceholderText else {
            return normalizedClasses.contains("placeholder")
        }
        guard normalizedClasses == ["placeholder"] else {
            return false
        }
        return exactSoleStaticText(
            in: child,
            reader: reader,
            remainingWrapperDepth: 2
        ) == expectedPlaceholderText
    }

    private func exactSoleStaticText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        remainingWrapperDepth: Int
    ) -> String? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axSurfaceReadTimeout
        ) ?? ""
        if role == kAXStaticTextRole as String {
            return reader.stringAttribute(
                kAXValueAttribute,
                from: element,
                timeout: CodexExtractionDefaults.axSurfaceReadTimeout
            )
        }
        guard remainingWrapperDepth >= 0,
              let children = reader.children(
                  of: element,
                  timeout: CodexExtractionDefaults.axSurfaceReadTimeout
              ),
              children.count == 1,
              let child = children.first else {
            return nil
        }
        return exactSoleStaticText(
            in: child,
            reader: reader,
            remainingWrapperDepth: remainingWrapperDepth - 1
        )
    }

    private func writingTarget<Element>(
        for candidate: CodexFocusedEditableFinder
            .FocusedEditableCandidate<Element>,
        responseAnnotationContext:
            CodexResponseAnnotationCommentContext?
    ) -> CodexWritingTarget? {
        switch candidate.writingTarget {
        case .taskComposer:
            guard responseAnnotationContext == nil else { return nil }
            return .taskComposer
        case .responseAnnotationComment:
            guard let annotationIdentity =
                    candidate.responseAnnotationIdentity,
                  let context = responseAnnotationContext,
                  SuggestionTextBytes.equals(
                      context.annotationIdentity,
                      annotationIdentity
                  ),
                  !context.selectedExcerpt
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty,
                  hasMeaningfulOriginatingUserTurn(
                      context.originatingUserTurn
                  ),
                  !context.originatingAssistantMessage
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty,
                  !context.sourceSelectionIdentity
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty,
                  SuggestionTextBytes.equals(
                      exactUTF16Slice(
                          context.selectedExcerptUTF16Range,
                          in: context.originatingAssistantMessage
                      ),
                      Optional(context.selectedExcerpt)
                  ) else {
                return nil
            }
            return .responseAnnotationComment(context)
        }
    }

    private func exactUTF16Slice(
        _ range: Range<Int>,
        in text: String
    ) -> String? {
        guard range.lowerBound >= 0,
              range.lowerBound < range.upperBound,
              range.upperBound <= text.utf16.count else {
            return nil
        }
        let utf16 = text.utf16
        let lowerUTF16 = utf16.index(
            utf16.startIndex,
            offsetBy: range.lowerBound
        )
        let upperUTF16 = utf16.index(
            utf16.startIndex,
            offsetBy: range.upperBound
        )
        guard let lowerBound = String.Index(
                  lowerUTF16,
                  within: text
              ),
              let upperBound = String.Index(
                  upperUTF16,
                  within: text
              ) else {
            return nil
        }
        return String(text[lowerBound..<upperBound])
    }

    private func hasMeaningfulOriginatingUserTurn(
        _ turn: CodexUserTurn
    ) -> Bool {
        switch turn {
        case .text(let text):
            return !text.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
        case .responseAnnotations(let annotations):
            return annotations.count > 0
        }
    }

    private func windowTitle<Reader: AXReading>(
        for element: Reader.Element,
        reader: Reader
    ) -> String? {
        guard let window = reader.elementAttribute(
            kAXWindowAttribute,
            from: element,
            timeout: CodexExtractionDefaults.axWindowTimeout
        ) else {
            return nil
        }
        return reader.stringAttribute(
            kAXTitleAttribute,
            from: window,
            timeout: CodexExtractionDefaults.axWindowTimeout
        )
    }
}

private struct CodexLiveComposeRead {
    let candidate: CodexFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>
    let facts: CodexComposeFacts
}

@_spi(Validation)
public enum CodexSurfaceIdentity {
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
        writingTarget: CodexWritingTarget = .taskComposer
    ) -> String {
        // Chromium publishes this focus-state class after the same composer
        // can already be acquired during an app switch. It remains useful as
        // live focus evidence, but it cannot be part of persistent surface
        // identity or render revalidation will reject the unchanged composer.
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
        let prefix: String
        switch writingTarget {
        case .taskComposer:
            prefix = "codex:task-composer"
        case .responseAnnotationComment(let context):
            prefix = "codex:response-annotation-comment"
            components.append(context.annotationIdentity)
            components.append(context.sourceSelectionIdentity)
        }
        return "\(prefix):\(stableHash(components.joined(separator: "\u{1f}")))"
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
