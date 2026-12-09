import ApplicationServices
import Darwin
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

public enum CodexResponseSelectionCaptureAttemptOutcome:
    String,
    Equatable,
    Sendable
{
    case invalidRootProcess
    case focusedWindowUnavailable
    case webAreaUnavailable
    case selectedMarkerUnavailable
    case selectedExcerptInvalid
    case markerOwnersUnavailable
    case responseStartScopeInvalid
    case responseEndScopeInvalid
    case responseScopeContainerMismatch
    case responseScopeAgentHeadingMismatch
    case candidateInputInvalid
    case candidateRangeOrderInvalid
    case candidateIdentityUnavailable
    case candidateTranscriptUnavailable
    case candidateExchangeCountInvalid
    case candidateAssistantMessageUnavailable
    case candidateSelectionAnchorUnavailable
    case candidateUserTurnInvalid
    case candidateMessageTooLarge
    case selectionChangedDuringCapture
    case storeMissingGesture
    case storeSelectionIdentifierMismatch
    case storePhysicalGestureMismatch
    case storeProcessMismatch
    case storeAmbiguous
    case storeAlreadySealed
    case storeStaleObservation
    case storeStableSourceChanged
    case storeNonExtendingReplay
    case storeInvalidCandidate
    case captured
}

enum CodexResponseSelectionCaptureReader {
    private struct ResponseScope<Element> {
        let container: Element
        let projectedChildren: [Element]
        let agentHeading: Element
        let responseEndElement: Element
        let sourceIndex: Int
        let responseEndIndex: Int
    }

    /// Minimal AX state copied after an exact Codex drag event is known to have
    /// reached the host. Chromium clears its selected-marker attribute at
    /// mouse-up. Reconstruction keeps these exact marker and owner handles and
    /// fails closed if Chromium no longer resolves them. Surface does not
    /// treat the snapshot as stable until matching pointer-up proves its
    /// observation was the final drag.
    struct DeliveredDragSnapshot: @unchecked Sendable {
        let webArea: AXUIElement
        let selectedExcerpt: String
        let startMarker: AXTextMarker
        let rawEndMarker: AXTextMarker
        let startOwner: AXUIElement
        let endOwner: AXUIElement
        let processIdentifier: pid_t
        let windowIdentity: String
    }

    private static let axTimeout: Float = 0.02
    private static let traversalDepthLimit = 24
    private static let traversalNodeLimit = 3_000
    private static let childrenLimit = 240
    private static let excerptUTF16Limit = 16_384
    private static let messageUTF16Limit = 200_000

    @MainActor
    static func candidate(
        from root: AXUIElement?,
        processIdentifier expectedProcessIdentifier: pid_t
    ) -> CodexResponseSelectionCaptureCandidate? {
        captureAttempt(
            from: root,
            processIdentifier: expectedProcessIdentifier
        ).candidate
    }

    static func captureAttempt(
        from root: AXUIElement?,
        processIdentifier expectedProcessIdentifier: pid_t
    ) -> (
        outcome: CodexResponseSelectionCaptureAttemptOutcome,
        candidate: CodexResponseSelectionCaptureCandidate?
    ) {
        let snapshotAttempt = deliveredDragSnapshotAttempt(
            from: root,
            processIdentifier: expectedProcessIdentifier
        )
        guard let snapshot = snapshotAttempt.snapshot else {
            return (snapshotAttempt.outcome, nil)
        }
        return captureAttempt(
            from: snapshot,
            validatesLiveSelectionAtCompletion: true
        )
    }

    static func deliveredDragSnapshotAttempt(
        from root: AXUIElement?,
        processIdentifier expectedProcessIdentifier: pid_t,
        allowsWindowScan: Bool = true
    ) -> (
        outcome: CodexResponseSelectionCaptureAttemptOutcome,
        snapshot: DeliveredDragSnapshot?
    ) {
        guard expectedProcessIdentifier > 0,
              let root,
              processIdentifier(of: root) ==
                expectedProcessIdentifier else {
            return (.invalidRootProcess, nil)
        }
        guard let focusedWindow = elementAttribute(
            kAXFocusedWindowAttribute as String,
            from: root
        ) else {
            return (.focusedWindowUnavailable, nil)
        }
        let liveReader = LiveAXReader()
        let webArea = allowsWindowScan
            ? codexWebArea(
                in: root,
                focusedWindow: focusedWindow,
                reader: liveReader
            )
            : focusedCodexWebArea(
                in: root,
                focusedWindow: focusedWindow,
                reader: liveReader
            )
        guard let webArea else {
            return (.webAreaUnavailable, nil)
        }
        guard let markerRangeObject = attributeObject(
                  kAXSelectedTextMarkerRangeAttribute as String,
                  from: webArea
              ),
              CFGetTypeID(markerRangeObject) ==
                AXTextMarkerRangeGetTypeID() else {
            return (.selectedMarkerUnavailable, nil)
        }
        let markerRange = markerRangeObject as! AXTextMarkerRange
        guard let selectedExcerpt = string(
                  forTextMarkerRange: markerRange,
                  in: webArea
              ),
              !selectedExcerpt.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              selectedExcerpt.utf16.count <= excerptUTF16Limit else {
            return (.selectedExcerptInvalid, nil)
        }

        let startMarker = AXTextMarkerRangeCopyStartMarker(markerRange)
        let rawEndMarker = AXTextMarkerRangeCopyEndMarker(markerRange)
        let endMarker = textMarker(
            before: rawEndMarker,
            in: webArea
        ) ?? rawEndMarker
        guard let startOwner = element(
                  forTextMarker: startMarker,
                  in: webArea
              ),
              let endOwner = element(
                  forTextMarker: endMarker,
                  in: webArea
              ) else {
            return (.markerOwnersUnavailable, nil)
        }
        return (
            .captured,
            DeliveredDragSnapshot(
                webArea: webArea,
                selectedExcerpt: selectedExcerpt,
                startMarker: startMarker,
                rawEndMarker: rawEndMarker,
                startOwner: startOwner,
                endOwner: endOwner,
                processIdentifier: expectedProcessIdentifier,
                windowIdentity:
                    CodexResponseSelectionCaptureStore.windowIdentity(
                        focusedWindow
                    )
            )
        )
    }

    static func captureAttempt(
        fromDeliveredDragSnapshot snapshot: DeliveredDragSnapshot
    ) -> (
        outcome: CodexResponseSelectionCaptureAttemptOutcome,
        candidate: CodexResponseSelectionCaptureCandidate?
    ) {
        captureAttempt(
            from: snapshot,
            validatesLiveSelectionAtCompletion: false
        )
    }

    private static func captureAttempt(
        from snapshot: DeliveredDragSnapshot,
        validatesLiveSelectionAtCompletion: Bool
    ) -> (
        outcome: CodexResponseSelectionCaptureAttemptOutcome,
        candidate: CodexResponseSelectionCaptureCandidate?
    ) {
        let webArea = snapshot.webArea
        let selectedExcerpt = snapshot.selectedExcerpt
        let startMarker = snapshot.startMarker
        let rawEndMarker = snapshot.rawEndMarker
        let startOwner = snapshot.startOwner
        let endOwner = snapshot.endOwner
        let liveReader = LiveAXReader()
        guard let startScope = responseScope(
            containing: startOwner,
            reader: liveReader
        ) else {
            return (.responseStartScopeInvalid, nil)
        }
        guard let endScope = responseScope(
            containing: endOwner,
            reader: liveReader
        ) else {
            return (.responseEndScopeInvalid, nil)
        }
        guard liveReader.elementsEqual(
            startScope.container,
            endScope.container
        ) else {
            return (.responseScopeContainerMismatch, nil)
        }
        guard liveReader.elementsEqual(
            startScope.agentHeading,
            endScope.agentHeading
        ) else {
            return (.responseScopeAgentHeadingMismatch, nil)
        }
        let selectionContext = selectionContextFragments(
            in: webArea,
            after: startScope.agentHeading,
            before: startScope.responseEndElement,
            selectionStartMarker: startMarker,
            selectionEndMarker: rawEndMarker
        )

        let projection = candidateAttempt(
            selectedExcerpt: selectedExcerpt,
            assistantContextPrefix: selectionContext.prefix,
            assistantContextSuffix: selectionContext.suffix,
            startOwner: startOwner,
            endOwner: endOwner,
            processIdentifier: snapshot.processIdentifier,
            windowIdentity: snapshot.windowIdentity,
            reader: liveReader
        )
        guard let candidate = projection.candidate else {
            return (projection.outcome, nil)
        }
        if validatesLiveSelectionAtCompletion {
            guard selectionRemainsCurrent(
                in: webArea,
                expectedSelectedExcerpt: selectedExcerpt,
                expectedStartOwner: startOwner,
                expectedEndOwner: endOwner,
                reader: liveReader
            ) else {
                return (.selectionChangedDuringCapture, nil)
            }
        }
        return (
            .captured,
            CodexResponseSelectionCaptureCandidate(
                processIdentifier: candidate.processIdentifier,
                windowIdentity: candidate.windowIdentity,
                responseAnchorIdentity:
                    candidate.responseAnchorIdentity,
                selectedExcerpt: candidate.selectedExcerpt,
                selectedExcerptUTF16Range:
                    candidate.selectedExcerptUTF16Range,
                originatingUserTurn:
                    candidate.originatingUserTurn,
                originatingAssistantMessage:
                    candidate.originatingAssistantMessage,
                isSelectionCorroborated:
                    validatesLiveSelectionAtCompletion
            )
        )
    }

    static func codexWebArea<Reader: AXReading>(
        in root: Reader.Element,
        focusedWindow: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        if let focusedWebArea = focusedCodexWebArea(
            in: root,
            focusedWindow: focusedWindow,
            reader: reader
        ) {
            return focusedWebArea
        }
        return uniqueCodexWebArea(
            in: focusedWindow,
            reader: reader
        )
    }

    /// Latency-sensitive lookup that never falls back to a whole-window scan.
    static func focusedCodexWebArea<Reader: AXReading>(
        in root: Reader.Element,
        focusedWindow: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        for focusRoot in [root, focusedWindow] {
            guard let focusedElement = reader.elementAttribute(
                kAXFocusedUIElementAttribute as String,
                from: focusRoot,
                timeout: axTimeout
            ) else {
                continue
            }
            if let focusedWebArea = codexWebAreaOnWindowAncestry(
                from: focusedElement,
                focusedWindow: focusedWindow,
                reader: reader
            ) {
                return focusedWebArea
            }
        }
        return nil
    }

    private static func codexWebAreaOnWindowAncestry<
        Reader: AXReading
    >(
        from focusedElement: Reader.Element,
        focusedWindow: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var current = focusedElement
        var matchedWebArea: Reader.Element?
        for _ in 0..<traversalDepthLimit {
            if isCodexWebArea(current, reader: reader) {
                guard matchedWebArea == nil else { return nil }
                matchedWebArea = current
            }
            if reader.elementsEqual(current, focusedWindow) {
                return matchedWebArea
            }
            guard let parent = reader.elementAttribute(
                kAXParentAttribute as String,
                from: current,
                timeout: axTimeout
            ) else {
                return nil
            }
            current = parent
        }
        return nil
    }

    /// Binds an already-read WebArea selection to its exact response exchange.
    /// Live marker acquisition stays above this seam; all structural ownership
    /// and transcript reads flow through `AXReading` so captured AX fixtures can
    /// prove the same fail-closed boundary.
    static func candidate<Reader: AXReading>(
        selectedExcerpt: String,
        assistantContextPrefix: String,
        assistantContextSuffix: String,
        startOwner: Reader.Element,
        endOwner: Reader.Element,
        processIdentifier: pid_t,
        windowIdentity: String,
        reader: Reader
    ) -> CodexResponseSelectionCaptureCandidate? {
        candidateAttempt(
            selectedExcerpt: selectedExcerpt,
            assistantContextPrefix: assistantContextPrefix,
            assistantContextSuffix: assistantContextSuffix,
            startOwner: startOwner,
            endOwner: endOwner,
            processIdentifier: processIdentifier,
            windowIdentity: windowIdentity,
            reader: reader
        ).candidate
    }

    private static func candidateAttempt<Reader: AXReading>(
        selectedExcerpt: String,
        assistantContextPrefix: String,
        assistantContextSuffix: String,
        startOwner: Reader.Element,
        endOwner: Reader.Element,
        processIdentifier: pid_t,
        windowIdentity: String,
        reader: Reader
    ) -> (
        outcome: CodexResponseSelectionCaptureAttemptOutcome,
        candidate: CodexResponseSelectionCaptureCandidate?
    ) {
        guard processIdentifier > 0,
              !windowIdentity.isEmpty,
              !selectedExcerpt.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              selectedExcerpt.utf16.count <= excerptUTF16Limit else {
            return (.candidateInputInvalid, nil)
        }
        guard let startScope = responseScope(
            containing: startOwner,
            reader: reader
        ) else {
            return (.responseStartScopeInvalid, nil)
        }
        guard let endScope = responseScope(
            containing: endOwner,
            reader: reader
        ) else {
            return (.responseEndScopeInvalid, nil)
        }
        guard reader.elementsEqual(
            startScope.container,
            endScope.container
        ) else {
            return (.responseScopeContainerMismatch, nil)
        }
        guard reader.elementsEqual(
            startScope.agentHeading,
            endScope.agentHeading
        ) else {
            return (.responseScopeAgentHeadingMismatch, nil)
        }
        guard endScope.sourceIndex <= startScope.responseEndIndex else {
            return (.candidateRangeOrderInvalid, nil)
        }
        guard let containerIdentity = reader.stableIdentity(
                  of: startScope.container
              ),
              let headingIdentity = reader.stableIdentity(
                  of: startScope.agentHeading
              ) else {
            return (.candidateIdentityUnavailable, nil)
        }

        let projectedReader = ProjectedCodexTranscriptReader(
            projectedChildren: startScope.projectedChildren,
            liveReader: reader
        )
        guard let context = CodexTranscriptExtractor.context(
            in: ProjectedCodexTranscriptReader<Reader>.Element.root,
            reader: projectedReader
        ) else {
            return (.candidateTranscriptUnavailable, nil)
        }
        guard context.exchanges.count == 1,
              let exchange = context.exchanges.first else {
            return (.candidateExchangeCountInvalid, nil)
        }
        guard let originatingAssistantMessage =
                exchange.agentMessage,
              !originatingAssistantMessage.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty else {
            return (.candidateAssistantMessageUnavailable, nil)
        }
        guard let selectedExcerptUTF16Range =
                anchoredSelectionUTF16Range(
                    selectedExcerpt: selectedExcerpt,
                    markerPrefix: assistantContextPrefix,
                    markerSuffix: assistantContextSuffix,
                    in: originatingAssistantMessage
                ) else {
            return (.candidateSelectionAnchorUnavailable, nil)
        }
        guard isValid(exchange.userTurn) else {
            return (.candidateUserTurnInvalid, nil)
        }
        guard (exchange.userTurn.text?.utf16.count ?? 0) <=
                messageUTF16Limit,
              originatingAssistantMessage.utf16.count <=
                messageUTF16Limit else {
            return (.candidateMessageTooLarge, nil)
        }
        let originatingUserTurn = exchange.userTurn

        return (
            .captured,
            CodexResponseSelectionCaptureCandidate(
                processIdentifier: processIdentifier,
                windowIdentity: windowIdentity,
                responseAnchorIdentity: [
                    windowIdentity,
                    containerIdentity,
                    headingIdentity,
                ].joined(separator: ":"),
                selectedExcerpt: selectedExcerpt,
                selectedExcerptUTF16Range: selectedExcerptUTF16Range,
                originatingUserTurn: originatingUserTurn,
                originatingAssistantMessage:
                    originatingAssistantMessage
            )
        )
    }

    /// Anchors the live marker selection into the independently reconstructed,
    /// structurally proven assistant response. A unique exact occurrence is
    /// sufficient because both marker owners were already proven to belong to
    /// this response. Repeated text must be disambiguated by the marker-derived
    /// prefix/suffix or the capture fails closed.
    private static func anchoredSelectionUTF16Range(
        selectedExcerpt: String,
        markerPrefix: String,
        markerSuffix: String,
        in assistantMessage: String
    ) -> Range<Int>? {
        guard !selectedExcerpt.isEmpty else { return nil }
        let occurrences = exactRanges(
            of: selectedExcerpt,
            in: assistantMessage
        )
        guard !occurrences.isEmpty else { return nil }

        let anchoredRange: Range<String.Index>
        if occurrences.count == 1 {
            anchoredRange = occurrences[0]
        } else {
            let normalizedPrefix = normalizedAnchorText(markerPrefix)
            let normalizedSuffix = normalizedAnchorText(markerSuffix)
            let prefixSignature = String(normalizedPrefix.suffix(160))
            let suffixSignature = String(normalizedSuffix.prefix(160))
            guard !prefixSignature.isEmpty ||
                    !suffixSignature.isEmpty else {
                return nil
            }
            let corroborated = occurrences.filter { range in
                let preceding = normalizedAnchorText(
                    String(assistantMessage[..<range.lowerBound])
                )
                let following = normalizedAnchorText(
                    String(assistantMessage[range.upperBound...])
                )
                return (
                    prefixSignature.isEmpty ||
                        preceding.hasSuffix(prefixSignature)
                ) && (
                    suffixSignature.isEmpty ||
                        following.hasPrefix(suffixSignature)
                )
            }
            guard corroborated.count == 1,
                  let range = corroborated.first else {
                return nil
            }
            anchoredRange = range
        }

        let location = assistantMessage[
            ..<anchoredRange.lowerBound
        ].utf16.count
        let upperBound = location + selectedExcerpt.utf16.count
        return location..<upperBound
    }

    private static func exactRanges(
        of selectedExcerpt: String,
        in assistantMessage: String
    ) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var searchStart = assistantMessage.startIndex
        while searchStart < assistantMessage.endIndex,
              let range = assistantMessage.range(
                  of: selectedExcerpt,
                  range: searchStart..<assistantMessage.endIndex
            ) {
            ranges.append(range)
            searchStart = assistantMessage.index(
                after: range.lowerBound
            )
        }
        return ranges
    }

    private static func normalizedAnchorText(_ text: String) -> String {
        text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func responseScope<Reader: AXReading>(
        containing source: Reader.Element,
        reader: Reader
    ) -> ResponseScope<Reader.Element>? {
        var current = source
        for _ in 0..<traversalDepthLimit {
            guard let parent = reader.elementAttribute(
                      kAXParentAttribute as String,
                      from: current,
                      timeout: axTimeout
                  ),
                  let totalChildCount = reader.childCount(
                      of: parent,
                      timeout: axTimeout
                  ),
                  let absoluteSourceIndex = reader.childIndex(
                      of: current,
                      in: parent,
                      timeout: axTimeout
                  ),
                  absoluteSourceIndex < totalChildCount else {
                return nil
            }
            let preferredContextBeforeSource = 160
            var windowStart = max(
                0,
                absoluteSourceIndex -
                    preferredContextBeforeSource
            )
            let windowEnd = min(
                totalChildCount,
                windowStart + childrenLimit
            )
            windowStart = max(
                0,
                windowEnd - childrenLimit
            )
            guard let siblings = reader.children(
                      of: parent,
                      in: windowStart..<windowEnd,
                      timeout: axTimeout
                  ) else {
                return nil
            }
            let sourceIndex =
                absoluteSourceIndex - windowStart
            guard siblings.indices.contains(sourceIndex),
                  reader.elementsEqual(
                      siblings[sourceIndex],
                      current
                  ) else {
                return nil
            }

            if let agentHeadingIndex = nearestAgentHeadingIndex(
                beforeOrAt: sourceIndex,
                in: siblings,
                reader: reader
            ), let userHeadingIndex = nearestUserHeadingIndex(
                before: agentHeadingIndex,
                in: siblings,
                reader: reader
            ), let responseEndIndex = responseEndIndex(
                after: sourceIndex,
                in: siblings,
                reader: reader
            ) {
                let projectedChildren = Array(
                    siblings[userHeadingIndex...responseEndIndex]
                )
                return ResponseScope(
                    container: parent,
                    projectedChildren: projectedChildren,
                    agentHeading: siblings[agentHeadingIndex],
                    responseEndElement: siblings[responseEndIndex],
                    sourceIndex: sourceIndex,
                    responseEndIndex: responseEndIndex
                )
            }
            current = parent
        }
        return nil
    }

    private static func nearestAgentHeadingIndex<Reader: AXReading>(
        beforeOrAt index: Int,
        in elements: [Reader.Element],
        reader: Reader
    ) -> Int? {
        for candidateIndex in stride(from: index, through: 0, by: -1) {
            if speakerHeading(
                in: elements[candidateIndex],
                reader: reader
            ) == .agent {
                return candidateIndex
            }
            if speakerHeading(
                in: elements[candidateIndex],
                reader: reader
            ) == .user {
                return nil
            }
        }
        return nil
    }

    private static func nearestUserHeadingIndex<Reader: AXReading>(
        before index: Int,
        in elements: [Reader.Element],
        reader: Reader
    ) -> Int? {
        guard index > 0 else { return nil }
        for candidateIndex in stride(from: index - 1, through: 0, by: -1) {
            switch speakerHeading(
                in: elements[candidateIndex],
                reader: reader
            ) {
            case .user:
                return candidateIndex
            case .agent, nil:
                // Codex renders each assistant progress/commentary block with
                // another `ChatGPT said:` heading. Those blocks still belong
                // to the same exchange until the next user heading.
                continue
            }
        }
        return nil
    }

    private static func responseEndIndex<Reader: AXReading>(
        after sourceIndex: Int,
        in elements: [Reader.Element],
        reader: Reader
    ) -> Int? {
        guard sourceIndex < elements.count else { return nil }
        for candidateIndex in sourceIndex..<elements.count {
            if isAgentCompletionControl(
                elements[candidateIndex],
                reader: reader
            ) {
                return candidateIndex
            }
            if candidateIndex > sourceIndex,
               case .user? = speakerHeading(
                   in: elements[candidateIndex],
                   reader: reader
               ) {
                return nil
            }
        }
        return nil
    }

    private enum Speaker {
        case user
        case agent
    }

    private static func speakerHeading<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader
    ) -> Speaker? {
        guard reader.stringAttribute(
                  kAXRoleAttribute as String,
                  from: element,
                  timeout: axTimeout
              ) ==
                "AXHeading",
              let value = firstNonEmptyString(
                  attributes: [
                      kAXTitleAttribute as String,
                      kAXValueAttribute as String,
                      kAXDescriptionAttribute as String,
                  ],
                  from: element,
                  reader: reader
              ) else {
            return nil
        }
        switch normalized(value) {
        case "you said:":
            return .user
        case "chatgpt said:":
            return .agent
        default:
            return nil
        }
    }

    private static func isAgentCompletionControl<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        guard let role = reader.stringAttribute(
                  kAXRoleAttribute as String,
                  from: element,
                  timeout: axTimeout
              ),
              role == kAXButtonRole as String ||
                role == kAXCheckBoxRole as String ||
                role == kAXPopUpButtonRole as String,
              let value = firstNonEmptyString(
                  attributes: [
                      kAXDescriptionAttribute as String,
                      kAXTitleAttribute as String,
                      kAXValueAttribute as String,
                  ],
                  from: element,
                  reader: reader
              ) else {
            return false
        }
        switch normalized(value) {
        case "fork from this point",
             "continue in new task from here",
             "continue in new chat from here":
            return true
        default:
            return false
        }
    }

    private static func uniqueCodexWebArea<Reader: AXReading>(
        in window: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var stack: [(Reader.Element, Int)] = [(window, 0)]
        var visited = 0
        var match: Reader.Element?
        while let (element, depth) = stack.popLast() {
            guard visited < traversalNodeLimit else { return nil }
            visited += 1
            if isCodexWebArea(element, reader: reader) {
                guard match == nil else { return nil }
                match = element
                continue
            }
            guard depth < traversalDepthLimit,
                  let children = reader.children(
                      of: element,
                      timeout: axTimeout
                  ),
                  children.count <= childrenLimit else {
                continue
            }
            stack.append(contentsOf: children.reversed().map {
                ($0, depth + 1)
            })
        }
        return match
    }

    private static func isCodexWebArea<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        reader.stringAttribute(
            kAXRoleAttribute as String,
            from: element,
            timeout: axTimeout
        ) == "AXWebArea" &&
            normalized(
                reader.stringAttribute(
                    kAXTitleAttribute as String,
                    from: element,
                    timeout: axTimeout
                ) ?? ""
            ) == "codex"
    }

    private static func processIdentifier(
        of element: AXUIElement
    ) -> pid_t? {
        var processIdentifier = pid_t(0)
        guard AXUIElementGetPid(element, &processIdentifier) == .success,
              processIdentifier > 0 else {
            return nil
        }
        return processIdentifier
    }

    private static func elementAttribute(
        _ attribute: String,
        from element: AXUIElement
    ) -> AXUIElement? {
        guard let value = attributeObject(attribute, from: element),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func attributeObject(
        _ attribute: String,
        from element: AXUIElement
    ) -> AnyObject? {
        AXUIElementSetMessagingTimeout(element, axTimeout)
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(
                  element,
                  attribute as CFString,
                  &value
              ) == .success else {
            return nil
        }
        return value
    }

    private static func parameterizedAttribute(
        _ attribute: String,
        parameter: AnyObject,
        from element: AXUIElement
    ) -> AnyObject? {
        AXUIElementSetMessagingTimeout(element, axTimeout)
        var value: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(
                  element,
                  attribute as CFString,
                  parameter,
                  &value
              ) == .success else {
            return nil
        }
        return value
    }

    private static func selectionContextFragments(
        in webArea: AXUIElement,
        after agentHeading: AXUIElement,
        before completionControl: AXUIElement,
        selectionStartMarker: AXTextMarker,
        selectionEndMarker: AXTextMarker
    ) -> (prefix: String, suffix: String) {
        let prefix: String
        if let headingRange = textMarkerRange(
            for: agentHeading,
            in: webArea
        ) {
            let responseStartMarker =
                AXTextMarkerRangeCopyEndMarker(headingRange)
            let prefixRange = AXTextMarkerRangeCreate(
                kCFAllocatorDefault,
                responseStartMarker,
                selectionStartMarker
            )
            prefix = string(
                forTextMarkerRange: prefixRange,
                in: webArea
            ) ?? ""
        } else {
            prefix = ""
        }

        let suffix: String
        if let responseEndRange = textMarkerRange(
            for: completionControl,
            in: webArea
        ) {
            let responseEndMarker =
                AXTextMarkerRangeCopyStartMarker(responseEndRange)
            let suffixRange = AXTextMarkerRangeCreate(
                kCFAllocatorDefault,
                selectionEndMarker,
                responseEndMarker
            )
            suffix = string(
                forTextMarkerRange: suffixRange,
                in: webArea
            ) ?? ""
        } else {
            suffix = ""
        }
        return (prefix, suffix)
    }

    private static func textMarkerRange(
        for element: AXUIElement,
        in webArea: AXUIElement
    ) -> AXTextMarkerRange? {
        guard let value = parameterizedAttribute(
                  "AXTextMarkerRangeForUIElement",
                  parameter: element,
                  from: webArea
              ),
              CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXTextMarkerRange.self)
    }

    private static func string(
        forTextMarkerRange range: AXTextMarkerRange,
        in webArea: AXUIElement
    ) -> String? {
        parameterizedAttribute(
            kAXStringForTextMarkerRangeParameterizedAttribute as String,
            parameter: range,
            from: webArea
        ) as? String
    }

    private static func element(
        forTextMarker marker: AXTextMarker,
        in webArea: AXUIElement
    ) -> AXUIElement? {
        guard let value = parameterizedAttribute(
                  kAXUIElementForTextMarkerParameterizedAttribute as String,
                  parameter: marker,
                  from: webArea
              ),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func textMarker(
        before marker: AXTextMarker,
        in webArea: AXUIElement
    ) -> AXTextMarker? {
        guard let value = parameterizedAttribute(
                  kAXPreviousTextMarkerForTextMarkerParameterizedAttribute
                    as String,
                  parameter: marker,
                  from: webArea
              ),
              CFGetTypeID(value) == AXTextMarkerGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXTextMarker.self)
    }

    private static func selectionRemainsCurrent(
        in webArea: AXUIElement,
        expectedSelectedExcerpt: String,
        expectedStartOwner: AXUIElement,
        expectedEndOwner: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        guard let markerRangeObject = attributeObject(
                  kAXSelectedTextMarkerRangeAttribute as String,
                  from: webArea
              ),
              CFGetTypeID(markerRangeObject) ==
                AXTextMarkerRangeGetTypeID() else {
            return false
        }
        let markerRange =
            unsafeDowncast(
                markerRangeObject,
                to: AXTextMarkerRange.self
            )
        guard string(
                  forTextMarkerRange: markerRange,
                  in: webArea
              ) == expectedSelectedExcerpt else {
            return false
        }
        let startMarker =
            AXTextMarkerRangeCopyStartMarker(markerRange)
        let rawEndMarker =
            AXTextMarkerRangeCopyEndMarker(markerRange)
        let endMarker = textMarker(
            before: rawEndMarker,
            in: webArea
        ) ?? rawEndMarker
        guard let startOwner = element(
                  forTextMarker: startMarker,
                  in: webArea
              ),
              let endOwner = element(
                  forTextMarker: endMarker,
                  in: webArea
              ) else {
            return false
        }
        return reader.elementsEqual(
            startOwner,
            expectedStartOwner
        ) &&
            reader.elementsEqual(
                endOwner,
                expectedEndOwner
            )
    }

    private static func firstNonEmptyString<Reader: AXReading>(
        attributes: [String],
        from element: Reader.Element,
        reader: Reader
    ) -> String? {
        for attribute in attributes {
            if let value = reader.stringAttribute(
                attribute,
                from: element,
                timeout: axTimeout
            )?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func normalized(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func isValid(_ userTurn: CodexUserTurn) -> Bool {
        switch userTurn {
        case .text(let text):
            return !text.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
        case .responseAnnotations(let annotations):
            return annotations.count > 0
        }
    }
}

private struct ProjectedCodexTranscriptReader<LiveReader: AXReading>:
    AXReading {
    enum Element {
        case root
        case live(LiveReader.Element)
    }

    let projectedChildren: [LiveReader.Element]
    let liveReader: LiveReader

    func children(of element: Element, timeout: Float) -> [Element]? {
        switch element {
        case .root:
            return projectedChildren.map(Element.live)
        case .live(let element):
            return liveReader.children(of: element, timeout: timeout)?
                .map(Element.live)
        }
    }

    func childrenResult(
        of element: Element,
        timeout: Float
    ) -> AXChildrenReadResult<Element> {
        switch element {
        case .root:
            return .available(projectedChildren.map(Element.live))
        case .live(let element):
            switch liveReader.childrenResult(
                of: element,
                timeout: timeout
            ) {
            case .available(let children):
                return .available(children.map(Element.live))
            case .noValue:
                return .noValue
            case .failure:
                return .failure
            }
        }
    }

    func elementAttribute(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> Element? {
        guard case .live(let element) = element,
              let value = liveReader.elementAttribute(
                  attribute,
                  from: element,
                  timeout: timeout
              ) else {
            return nil
        }
        return .live(value)
    }

    func stringAttribute(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> String? {
        switch element {
        case .root:
            return attribute == kAXRoleAttribute as String
                ? kAXScrollAreaRole as String
                : nil
        case .live(let element):
            return liveReader.stringAttribute(
                attribute,
                from: element,
                timeout: timeout
            )
        }
    }

    func stringAttributeResult(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> AXStringReadResult {
        switch element {
        case .root:
            if attribute == kAXRoleAttribute as String {
                return .available(kAXScrollAreaRole as String)
            }
            return .noValue
        case .live(let element):
            return liveReader.stringAttributeResult(
                attribute,
                from: element,
                timeout: timeout
            )
        }
    }

    func stringListAttribute(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> [String]? {
        guard case .live(let element) = element else { return nil }
        return liveReader.stringListAttribute(
            attribute,
            from: element,
            timeout: timeout
        )
    }

    func intAttribute(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> Int? {
        guard case .live(let element) = element else { return nil }
        return liveReader.intAttribute(
            attribute,
            from: element,
            timeout: timeout
        )
    }

    func intAttributeResult(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> AXIntReadResult {
        guard case .live(let element) = element else {
            return .noValue
        }
        return liveReader.intAttributeResult(
            attribute,
            from: element,
            timeout: timeout
        )
    }

    func boolAttribute(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> Bool? {
        guard case .live(let element) = element else { return nil }
        return liveReader.boolAttribute(
            attribute,
            from: element,
            timeout: timeout
        )
    }

    func boolAttributeResult(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> AXBoolReadResult {
        guard case .live(let element) = element else {
            return .noValue
        }
        return liveReader.boolAttributeResult(
            attribute,
            from: element,
            timeout: timeout
        )
    }

    func isAttributeSettable(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> Bool? {
        guard case .live(let element) = element else { return nil }
        return liveReader.isAttributeSettable(
            attribute,
            from: element,
            timeout: timeout
        )
    }

    func stableIdentity(of element: Element) -> String? {
        switch element {
        case .root:
            return "projected-root"
        case .live(let element):
            return liveReader.stableIdentity(of: element)
        }
    }

    func elementsEqual(_ lhs: Element, _ rhs: Element) -> Bool {
        switch (lhs, rhs) {
        case (.root, .root):
            return true
        case (.live(let lhs), .live(let rhs)):
            return liveReader.elementsEqual(lhs, rhs)
        default:
            return false
        }
    }

    func frame(of element: Element, timeout: Float) -> CGRect? {
        guard case .live(let element) = element else { return nil }
        return liveReader.frame(of: element, timeout: timeout)
    }

    func textRangeAttribute(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> CFRange? {
        guard case .live(let element) = element else { return nil }
        return liveReader.textRangeAttribute(
            attribute,
            from: element,
            timeout: timeout
        )
    }

    func rangeForLine(
        _ line: Int,
        from element: Element,
        timeout: Float
    ) -> CFRange? {
        guard case .live(let element) = element else { return nil }
        return liveReader.rangeForLine(
            line,
            from: element,
            timeout: timeout
        )
    }

    func selectedTextMarkerRangeBounds(
        from element: Element,
        timeout: Float
    ) -> CGRect? {
        guard case .live(let element) = element else { return nil }
        return liveReader.selectedTextMarkerRangeBounds(
            from: element,
            timeout: timeout
        )
    }

    func boundsForTextRange(
        _ range: CFRange,
        from element: Element,
        timeout: Float
    ) -> CGRect? {
        guard case .live(let element) = element else { return nil }
        return liveReader.boundsForTextRange(
            range,
            from: element,
            timeout: timeout
        )
    }

    func attributedString(
        for range: CFRange,
        from element: Element,
        timeout: Float
    ) -> NSAttributedString? {
        guard case .live(let element) = element else { return nil }
        return liveReader.attributedString(
            for: range,
            from: element,
            timeout: timeout
        )
    }

    func fontDictionary(
        from element: Element,
        timeout: Float
    ) -> NSDictionary? {
        guard case .live(let element) = element else { return nil }
        return liveReader.fontDictionary(
            from: element,
            timeout: timeout
        )
    }
}

public extension CodexResponseSelectionCaptureStore {
    /// Reads the selected Codex WebArea marker range and its exact originating
    /// exchange. Callers may perform this synchronous AX traversal off the main
    /// actor; the lock-backed store rejects stale gesture or sequence ownership.
    /// No content leaves this store through diagnostics.
    @discardableResult
    func captureCurrentSelection(
        from root: AXUIElement?,
        processIdentifier: pid_t,
        selectionIdentifier: UInt64,
        physicalGestureIdentifier: UInt64,
        observationSequence: UInt64
    ) -> CodexResponseSelectionCaptureAttemptOutcome {
        let attempt = CodexResponseSelectionCaptureReader.captureAttempt(
            from: root,
            processIdentifier: processIdentifier
        )
        guard let candidate = attempt.candidate else {
            return attempt.outcome
        }
        return recordOutcome(
            candidate,
            selectionIdentifier: selectionIdentifier,
            physicalGestureIdentifier: physicalGestureIdentifier,
            observationSequence: observationSequence
        )
    }
}
