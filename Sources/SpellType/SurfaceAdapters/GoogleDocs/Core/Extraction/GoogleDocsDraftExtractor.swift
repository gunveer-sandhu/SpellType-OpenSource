import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum GoogleDocsDraftExtractionPolicy: Equatable {
    case exactHostProjection
    case equivalentHostTextReconciliation
}

struct GoogleDocsDraftRead {
    let rawAXDocumentText: String
    let isAuthoritativelyEmptyDocument: Bool
    let documentTextSource: GoogleDocsDocumentTextSource
    let documentTextAreaLength: Int
    let staticFragmentTextLength: Int
    let staticFragmentCount: Int
    let inputBuffer: String
    let verifiedProjectionBaseDraft: String?
    let userDraft: String
    let source: GoogleDocsDraftSource
}

struct GoogleDocsAXDocumentTextRead {
    let text: String
    let source: GoogleDocsDocumentTextSource
}

enum GoogleDocsDocumentTextSource: String, Equatable {
    case documentTextArea
    case staticFragments
    case none
}

private struct GoogleDocsReadableDocumentText {
    let text: String
    let isAuthoritativelyEmpty: Bool
    let source: GoogleDocsDocumentTextSource
    let documentTextAreaLength: Int
    let staticFragmentTextLength: Int
    let staticFragmentCount: Int
}

private enum GoogleDocsFocusedDocumentTextRead {
    case available(String)
    case authoritativeEmpty(rawText: String)
    case unavailable
}

/// Reconciles host document text with the shared mutation journal.
enum GoogleDocsDraftExtractor {
    static func directFocusedDocumentText<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> String? {
        guard case .available(let text) = directFocusedDocumentTextRead(
            from: candidate,
            reader: reader
        ) else {
            return nil
        }
        return text
    }

    private static func directFocusedDocumentTextRead<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> GoogleDocsFocusedDocumentTextRead {
        guard let value = reader.stringAttribute(
            kAXValueAttribute,
            from: candidate.element,
            timeout: GoogleDocsExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return .unavailable
        }
        let normalized = normalizeAXDocumentText(value)
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .authoritativeEmpty(rawText: value)
        }
        return .available(value)
    }

    static func readableAXDocumentText<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> String? {
        readableAXDocumentTextRead(from: candidate, reader: reader)?.text
    }

    static func readableAXDocumentTextRead<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> GoogleDocsAXDocumentTextRead? {
        guard let textRead = prioritizedReadableDocumentTextRead(
            from: candidate,
            reader: reader
        ) else {
            return nil
        }
        let normalized = normalizeAXDocumentText(textRead.text)
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return GoogleDocsAXDocumentTextRead(
            // Document-textarea reads retain raw UTF-16 host offsets. Static
            // fragment fallbacks are already normalized while joining.
            text: textRead.text,
            source: textRead.source
        )
    }

    static func extract<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        inputBuffer: String,
        inputBufferBaseDraft: String? = nil,
        inputBufferIsAppendOnlySinceBaseDraft: Bool = false,
        inputBufferIsRouteScopedProvisional: Bool = false,
        inputBufferIsHostSettledProvisional: Bool = false,
        inputBufferCanRebaseVerifiedAXConflict: Bool = false,
        inputBufferMustRetainInjectedTextProjection: Bool = false,
        extractionPolicy: GoogleDocsDraftExtractionPolicy,
        reader: Reader
    ) -> GoogleDocsDraftRead? {
        let normalizedBuffer = normalizeInputBuffer(inputBuffer)
        let documentTextRead = prioritizedReadableDocumentTextRead(
            from: candidate,
            reader: reader
        )
        let rawAXDocumentText = documentTextRead?.text ?? ""
        let rawCaretPrefix: CaretAXDocumentPrefix? = {
            if extractionPolicy == .exactHostProjection,
               documentTextRead?.source == .documentTextArea {
                return GoogleDocsAXTextAnchor.rawCaretPrefix(
                    in: rawAXDocumentText,
                    selectedRange: selectedRange
                ).map {
                    CaretAXDocumentPrefix(
                        text: $0,
                        hasExactCaretOffset: true
                    )
                }
            }
            return caretPrefix(
                in: rawAXDocumentText,
                selectedRange: selectedRange
            )
        }()
        let caretAXDocumentPrefix = rawCaretPrefix.map { prefix in
            CaretAXDocumentPrefix(
                text: normalizeAXDocumentText(prefix.text),
                hasExactCaretOffset: prefix.hasExactCaretOffset
            )
        }
        func draftRead(
            userDraft: String,
            verifiedProjectionBaseDraft: String? = nil,
            source: GoogleDocsDraftSource
        ) -> GoogleDocsDraftRead {
            GoogleDocsDraftRead(
                rawAXDocumentText: rawAXDocumentText,
                isAuthoritativelyEmptyDocument:
                    documentTextRead?.isAuthoritativelyEmpty ?? false,
                documentTextSource: documentTextRead?.source ?? .none,
                documentTextAreaLength: documentTextRead?.documentTextAreaLength ?? 0,
                staticFragmentTextLength: documentTextRead?.staticFragmentTextLength ?? 0,
                staticFragmentCount: documentTextRead?.staticFragmentCount ?? 0,
                inputBuffer: normalizedBuffer,
                verifiedProjectionBaseDraft: verifiedProjectionBaseDraft,
                userDraft: userDraft,
                source: source
            )
        }

        if inputBufferIsRouteScopedProvisional,
           !normalizedBuffer.isEmpty {
            let provisionalAXDraft = caretAXDocumentPrefix?.text
            guard inputBufferIsHostSettledProvisional,
                  let provisionalAXDraft else {
                GoogleDocsSurfaceDiagnostics.recordDraftExtractionRejected(
                    browserKind: candidate.accessibilityProof.browserKind,
                    reason: "unanchoredRouteScopedInputBuffer",
                    selectedRange: selectedRange,
                    documentTextSource: documentTextRead?.source ?? .none,
                    documentTextAreaLength: documentTextRead?.documentTextAreaLength ?? 0,
                    staticFragmentTextLength: documentTextRead?.staticFragmentTextLength ?? 0,
                    staticFragmentCount: documentTextRead?.staticFragmentCount ?? 0,
                    inputBufferLength: normalizedBuffer.count,
                    inputBufferBaseDraftLength: nil,
                    focusedRole: candidate.role,
                    focusedDescription: candidate.description
                )
                return nil
            }
            // The bounded host-settlement fence authorizes an authoritative
            // read; it does not prove that the pending local suffix was
            // applied. Publish the exact verified AX draft and let the
            // draft-truth session atomically discard/rebase that pending
            // journal prefix during reconciliation.
            return draftRead(
                userDraft: provisionalAXDraft,
                source: .verifiedAXDocumentText
            )
        }

        if normalizedBuffer.isEmpty,
           let inputBufferBaseDraft,
           !inputBufferIsAppendOnlySinceBaseDraft,
           !verifiedAXDocumentTextMatchesDestructiveProjection(
                verifiedDraft: caretAXDocumentPrefix?.text,
                liveBuffer: normalizedBuffer,
                inputBufferBaseDraft: inputBufferBaseDraft
           ) {
            if inputBufferMustRetainInjectedTextProjection {
                return draftRead(
                    userDraft: inputBufferBaseDraft,
                    source: .inputBuffer
                )
            }
            if inputBufferCanRebaseVerifiedAXConflict,
               let verifiedDraft = caretAXDocumentPrefix?.text {
                GoogleDocsSurfaceDiagnostics.recordDraftExtractionInputBufferSuperseded(
                    browserKind: candidate.accessibilityProof.browserKind,
                    reason: "verifiedAXDocumentTextRebasedDestructiveConflict",
                    selectedRange: selectedRange,
                    documentTextSource: documentTextRead?.source ?? .none,
                    documentTextAreaLength: documentTextRead?.documentTextAreaLength ?? 0,
                    staticFragmentTextLength: documentTextRead?.staticFragmentTextLength ?? 0,
                    staticFragmentCount: documentTextRead?.staticFragmentCount ?? 0,
                    inputBufferLength: 0,
                    inputBufferBaseDraftLength: inputBufferBaseDraft.count,
                    verifiedDraftLength: verifiedDraft.count,
                    focusedRole: candidate.role,
                    focusedDescription: candidate.description
                )
                return draftRead(
                    userDraft: verifiedDraft,
                    source: .verifiedAXDocumentText
                )
            }
            GoogleDocsSurfaceDiagnostics.recordDraftExtractionRejected(
                browserKind: candidate.accessibilityProof.browserKind,
                reason: "verifiedAXDocumentTextConflictsWithDestructiveProjection",
                selectedRange: selectedRange,
                documentTextSource: documentTextRead?.source ?? .none,
                documentTextAreaLength: documentTextRead?.documentTextAreaLength ?? 0,
                staticFragmentTextLength: documentTextRead?.staticFragmentTextLength ?? 0,
                staticFragmentCount: documentTextRead?.staticFragmentCount ?? 0,
                inputBufferLength: 0,
                inputBufferBaseDraftLength: inputBufferBaseDraft.count,
                focusedRole: candidate.role,
                focusedDescription: candidate.description
            )
            return nil
        }

        if !normalizedBuffer.isEmpty {
            if let caretAXDocumentPrefix {
                switch liveBufferRepresentation(
                    normalizedBuffer,
                    in: caretAXDocumentPrefix,
                    baseDraft: inputBufferBaseDraft,
                    documentTextSource: documentTextRead?.source ?? .none,
                    extractionPolicy: extractionPolicy
                ) {
                case .verifiedAXDocumentText:
                    return draftRead(
                        userDraft: caretAXDocumentPrefix.text,
                        source: .verifiedAXDocumentText
                    )
                case .verifiedAXDocumentTextRetainingInputBuffer:
                    return draftRead(
                        userDraft: caretAXDocumentPrefix.text,
                        source: .verifiedAXDocumentTextRetainingInputBuffer
                    )
                case .verifiedAXDocumentTextPlusInputBufferSuffix(let suffix):
                    return draftRead(
                        userDraft: caretAXDocumentPrefix.text + suffix,
                        verifiedProjectionBaseDraft: extractionPolicy == .exactHostProjection ? caretAXDocumentPrefix.text : nil,
                        source: .verifiedAXDocumentTextPlusInputBuffer
                    )
                case .inputBufferProjection:
                    return draftRead(
                        userDraft: projectedInputBufferDraft(
                            normalizedBuffer,
                            baseDraft: inputBufferBaseDraft
                        ),
                        source: .inputBuffer
                    )
                case .inputBufferProjectionRetainingInputBuffer:
                    return draftRead(
                        userDraft: projectedInputBufferDraft(
                            normalizedBuffer,
                            baseDraft: inputBufferBaseDraft
                        ),
                        source: .verifiedAXDocumentTextRetainingInputBuffer
                    )
                case .incompatibleInputBufferProjection:
                    if inputBufferMustRetainInjectedTextProjection {
                        return draftRead(
                            userDraft: projectedInputBufferDraft(
                                normalizedBuffer,
                                baseDraft: inputBufferBaseDraft
                            ),
                            source: .inputBuffer
                        )
                    }
                    if inputBufferCanRebaseVerifiedAXConflict ||
                        canUseVerifiedAXDocumentTextAfterInputBufferConflict(
                        caretAXDocumentPrefix,
                        liveBuffer: normalizedBuffer,
                        inputBufferBaseDraft: inputBufferBaseDraft,
                        inputBufferIsAppendOnlySinceBaseDraft:
                            inputBufferIsAppendOnlySinceBaseDraft,
                        documentTextSource: documentTextRead?.source ?? .none
                    ) {
                        GoogleDocsSurfaceDiagnostics.recordDraftExtractionInputBufferSuperseded(
                            browserKind: candidate.accessibilityProof.browserKind,
                            reason: "verifiedAXDocumentTextSupersededInputBuffer",
                            selectedRange: selectedRange,
                            documentTextSource: documentTextRead?.source ?? .none,
                            documentTextAreaLength: documentTextRead?.documentTextAreaLength ?? 0,
                            staticFragmentTextLength: documentTextRead?.staticFragmentTextLength ?? 0,
                            staticFragmentCount: documentTextRead?.staticFragmentCount ?? 0,
                            inputBufferLength: normalizedBuffer.count,
                            inputBufferBaseDraftLength: inputBufferBaseDraft?.count,
                            verifiedDraftLength: caretAXDocumentPrefix.text.count,
                            focusedRole: candidate.role,
                            focusedDescription: candidate.description
                        )
                        return draftRead(
                            userDraft: caretAXDocumentPrefix.text,
                            source: .verifiedAXDocumentText
                        )
                    }
                    GoogleDocsSurfaceDiagnostics.recordDraftExtractionRejected(
                        browserKind: candidate.accessibilityProof.browserKind,
                        reason: "incompatibleInputBufferProjection",
                        selectedRange: selectedRange,
                        documentTextSource: documentTextRead?.source ?? .none,
                        documentTextAreaLength: documentTextRead?.documentTextAreaLength ?? 0,
                        staticFragmentTextLength: documentTextRead?.staticFragmentTextLength ?? 0,
                        staticFragmentCount: documentTextRead?.staticFragmentCount ?? 0,
                        inputBufferLength: normalizedBuffer.count,
                        inputBufferBaseDraftLength: inputBufferBaseDraft?.count,
                        focusedRole: candidate.role,
                        focusedDescription: candidate.description
                    )
                    return nil
                case .notRepresented:
                    if inputBufferBaseDraft != nil {
                        return draftRead(
                            userDraft: projectedInputBufferDraft(
                                normalizedBuffer,
                                baseDraft: inputBufferBaseDraft
                            ),
                            source: .inputBuffer
                        )
                    }
                }
                let mergedDraft = mergeAXDocumentText(
                    caretAXDocumentPrefix.text,
                    withLiveBuffer: normalizedBuffer
                )
                return draftRead(
                    userDraft: mergedDraft,
                    source: .verifiedAXDocumentTextPlusInputBuffer
                )
            }
            return draftRead(
                userDraft: projectedInputBufferDraft(
                    normalizedBuffer,
                    baseDraft: inputBufferBaseDraft
                ),
                source: .inputBuffer
            )
        }

        guard let caretAXDocumentPrefix else {
            return nil
        }
        if caretAXDocumentPrefix.text.isEmpty {
            guard documentTextRead?.source == .documentTextArea,
                  selectedRange.location == 0,
                  selectedRange.length == 0 else {
                return nil
            }
            return draftRead(
                userDraft: "",
                source: .verifiedAXDocumentText
            )
        }
        return draftRead(
            userDraft: caretAXDocumentPrefix.text,
            source: .verifiedAXDocumentText
        )
    }

    private static func prioritizedReadableDocumentTextRead<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> GoogleDocsReadableDocumentText? {
        if candidate.role == kAXTextAreaRole as String,
           candidate.description ==
            GoogleDocsExtractionDefaults.hiddenDocumentContentDescription {
            switch directFocusedDocumentTextRead(
                from: candidate,
                reader: reader
            ) {
            case .available(let directText):
                return GoogleDocsReadableDocumentText(
                    text: directText,
                    isAuthoritativelyEmpty: false,
                    source: .documentTextArea,
                    documentTextAreaLength: directText.utf16.count,
                    staticFragmentTextLength: 0,
                    staticFragmentCount: 0
                )
            case .authoritativeEmpty(let rawText):
                return GoogleDocsReadableDocumentText(
                    text: rawText,
                    isAuthoritativelyEmpty: true,
                    source: .documentTextArea,
                    documentTextAreaLength: rawText.utf16.count,
                    staticFragmentTextLength: 0,
                    staticFragmentCount: 0
                )
            case .unavailable:
                break
            }
        }

        // A failed focused-textarea read does not authorize arbitrary text
        // elsewhere in the web area. The page-content node is discovered from
        // Docs' structural class proof and excludes menus, announcements,
        // toolbars, URLs, and unrelated browser content by ownership.
        guard let pageContentElement =
                candidate.pageContentElement else {
            return nil
        }
        return readableDocumentText(
            in: pageContentElement,
            reader: reader
        )
    }

    private static func readableDocumentText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader
    ) -> GoogleDocsReadableDocumentText? {
        var bestWholeValue = ""
        var fragments: [String] = []
        var visitedNodeCount = 0
        collectReadableDocumentText(
            in: element,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            bestWholeValue: &bestWholeValue,
            fragments: &fragments
        )
        let joinedFragments = joinedDocumentFragments(fragments)
        if !bestWholeValue.isEmpty {
            return GoogleDocsReadableDocumentText(
                text: bestWholeValue,
                isAuthoritativelyEmpty: false,
                source: .documentTextArea,
                documentTextAreaLength: bestWholeValue.utf16.count,
                staticFragmentTextLength: joinedFragments.utf16.count,
                staticFragmentCount: fragments.count
            )
        }
        guard !joinedFragments.isEmpty else {
            return nil
        }
        return GoogleDocsReadableDocumentText(
            text: joinedFragments,
            isAuthoritativelyEmpty: false,
            source: .staticFragments,
            documentTextAreaLength: 0,
            staticFragmentTextLength: joinedFragments.utf16.count,
            staticFragmentCount: fragments.count
        )
    }

    private static func collectReadableDocumentText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        bestWholeValue: inout String,
        fragments: inout [String]
    ) {
        guard depth <= GoogleDocsExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount < GoogleDocsExtractionDefaults.fallbackNodeBudget else {
            return
        }
        visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axSurfaceReadTimeout
        ) ?? ""
        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axSurfaceReadTimeout
        ) ?? ""
        let isDocumentTextArea =
            role == kAXTextAreaRole as String &&
            description == GoogleDocsExtractionDefaults.hiddenDocumentContentDescription
        if role == "AXStaticText" || isDocumentTextArea,
           let value = readableDocumentValue(
                from: element,
                role: role,
                isDocumentTextArea: isDocumentTextArea,
                reader: reader
           ) {
            if isDocumentTextArea {
                if value.count > bestWholeValue.count {
                    bestWholeValue = value
                }
            } else {
                fragments.append(value)
            }
        }

        guard let children = reader.children(
            of: element,
            timeout: GoogleDocsExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return
        }
        for child in children.prefix(GoogleDocsExtractionDefaults.fallbackChildrenLimit) {
            collectReadableDocumentText(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                bestWholeValue: &bestWholeValue,
                fragments: &fragments
            )
        }
    }

    private static func readableDocumentValue<Reader: AXReading>(
        from element: Reader.Element,
        role: String,
        isDocumentTextArea: Bool,
        reader: Reader
    ) -> String? {
        guard let value = reader.stringAttribute(
            kAXValueAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        guard isStructurallyOwnedDocumentText(value) else {
            return nil
        }
        if isDocumentTextArea {
            // Preserve host UTF-16 offsets until the selected raw prefix has
            // been sliced. Removing zero-width scalars before applying the AX
            // selection can move the caret into text that is physically after
            // it.
            return value
        }
        if role == "AXStaticText" {
            return normalizeAXDocumentText(value)
        }
        return nil
    }

    private static func joinedDocumentFragments(_ fragments: [String]) -> String {
        fragments.reduce(into: "") { result, fragment in
            guard !fragment.isEmpty else { return }
            if result.isEmpty {
                result = fragment
            } else if shouldAppendWithoutSpace(previous: result, next: fragment) {
                result += fragment
            } else {
                result += " " + fragment
            }
        }
    }

    private static func shouldAppendWithoutSpace(previous: String, next: String) -> Bool {
        guard let last = previous.last,
              let first = next.first else {
            return false
        }
        if first.isPunctuation || first == ")" || first == "]" || first == "}" {
            return true
        }
        if last == "(" || last == "[" || last == "{" {
            return true
        }
        return false
    }

    private static func isStructurallyOwnedDocumentText(
        _ text: String
    ) -> Bool {
        let normalized = normalizeAXDocumentText(text)
        return !normalized.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty
    }

    private static func normalizeInputBuffer(_ inputBuffer: String) -> String {
        inputBuffer.replacingOccurrences(of: "\u{0000}", with: "")
    }

    private static func projectedInputBufferDraft(
        _ normalizedBuffer: String,
        baseDraft: String?
    ) -> String {
        guard let baseDraft else {
            return normalizedBuffer
        }
        let normalizedBaseDraft = normalizeAXDocumentText(baseDraft)
        guard !normalizedBaseDraft.isEmpty else {
            return normalizedBuffer
        }
        return normalizedBaseDraft + normalizedBuffer
    }

    static func normalizeAXDocumentText(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
    }

    private static func caretPrefix(
        in axText: String,
        selectedRange: GoogleDocsTextRange
    ) -> CaretAXDocumentPrefix? {
        guard selectedRange.length == 0,
              selectedRange.location >= 0 else {
            return nil
        }
        let utf16Count = axText.utf16.count
        if selectedRange.location <= utf16Count {
            let index = String.Index(utf16Offset: selectedRange.location, in: axText)
            return CaretAXDocumentPrefix(
                text: String(axText[..<index]),
                hasExactCaretOffset: true
            )
        }
        let overflow = selectedRange.location - utf16Count
        return overflow <= GoogleDocsExtractionDefaults.caretTextOffsetTolerance
            ? CaretAXDocumentPrefix(text: axText, hasExactCaretOffset: false)
            : nil
    }

    private static func liveBufferRepresentation(
        _ liveBuffer: String,
        in caretAXDocumentPrefix: CaretAXDocumentPrefix,
        baseDraft: String?,
        documentTextSource: GoogleDocsDocumentTextSource,
        extractionPolicy: GoogleDocsDraftExtractionPolicy
    ) -> LiveBufferRepresentation {
        if let baseDraft {
            return basedLiveBufferRepresentation(
                liveBuffer,
                in: caretAXDocumentPrefix.text,
                hasExactCaretOffset: caretAXDocumentPrefix.hasExactCaretOffset,
                baseDraft: baseDraft,
                documentTextSource: documentTextSource,
                extractionPolicy: extractionPolicy
            )
        }
        guard caretAXDocumentPrefix.hasExactCaretOffset else {
            return .notRepresented
        }
        let representedLength = longestRepresentedLiveBufferPrefixLength(
            in: caretAXDocumentPrefix.text,
            liveBuffer: liveBuffer
        )
        guard representedLength > 0 else { return .notRepresented }
        guard representedLength < liveBuffer.count else {
            return .verifiedAXDocumentTextRetainingInputBuffer
        }
        return .verifiedAXDocumentTextPlusInputBufferSuffix(
            String(liveBuffer.dropFirst(representedLength))
        )
    }

    private static func basedLiveBufferRepresentation(
        _ liveBuffer: String,
        in caretAXDocumentPrefix: String,
        hasExactCaretOffset: Bool,
        baseDraft: String,
        documentTextSource: GoogleDocsDocumentTextSource,
        extractionPolicy: GoogleDocsDraftExtractionPolicy
    ) -> LiveBufferRepresentation {
        guard !SuggestionTextBytes.equals(
            baseDraft,
            caretAXDocumentPrefix
        ) else {
            return .notRepresented
        }
        if let representedTail = SuggestionTextBytes.droppingPrefix(
            baseDraft,
            from: caretAXDocumentPrefix
        ) {
            guard !representedTail.isEmpty else {
                return .notRepresented
            }
            guard isPlausibleBasedInputBufferDivergence(
                representedTail: representedTail,
                liveBuffer: liveBuffer
            ) else {
                return .incompatibleInputBufferProjection
            }
            if SuggestionTextBytes.equals(representedTail, liveBuffer) {
                return documentTextSource == .documentTextArea
                    ? .verifiedAXDocumentText
                    : .verifiedAXDocumentTextRetainingInputBuffer
            }
            if let unrepresentedSuffix = SuggestionTextBytes.droppingPrefix(
                representedTail,
                from: liveBuffer
            ) {
                return .verifiedAXDocumentTextPlusInputBufferSuffix(
                    unrepresentedSuffix
                )
            }
            if extractionPolicy == .exactHostProjection,
               documentTextSource == .documentTextArea,
               let trailingAXSuffix = SuggestionTextBytes.droppingPrefix(
                liveBuffer,
                from: representedTail
               ) {
                if GoogleDocsWhitespace.isCollapsibleSpaceOnly(trailingAXSuffix) {
                    return .inputBufferProjectionRetainingInputBuffer
                }
            }
            if extractionPolicy == .exactHostProjection,
               documentTextSource == .documentTextArea,
               collapsedSpaceDocumentTextTailMatchesLiveBuffer(
                representedTail: representedTail,
                liveBuffer: liveBuffer
               ) {
                return .inputBufferProjectionRetainingInputBuffer
            }
            if canUseEquivalentProjectedInputBufferDraft(
                liveBuffer,
                baseDraft: baseDraft,
                caretAXDocumentPrefix: caretAXDocumentPrefix,
                hasExactCaretOffset: hasExactCaretOffset,
                documentTextSource: documentTextSource,
                extractionPolicy: extractionPolicy
            ) {
                return .verifiedAXDocumentTextRetainingInputBuffer
            }
            return .incompatibleInputBufferProjection
        }
        if canUseEquivalentProjectedInputBufferDraft(
            liveBuffer,
            baseDraft: baseDraft,
            caretAXDocumentPrefix: caretAXDocumentPrefix,
            hasExactCaretOffset: hasExactCaretOffset,
            documentTextSource: documentTextSource,
            extractionPolicy: extractionPolicy
        ) {
            return .verifiedAXDocumentTextRetainingInputBuffer
        }
        return .incompatibleInputBufferProjection
    }

    private static func canUseVerifiedAXDocumentTextAfterInputBufferConflict(
        _ caretAXDocumentPrefix: CaretAXDocumentPrefix,
        liveBuffer: String,
        inputBufferBaseDraft: String?,
        inputBufferIsAppendOnlySinceBaseDraft: Bool,
        documentTextSource: GoogleDocsDocumentTextSource
    ) -> Bool {
        verifiedAXDocumentTextSupersedesInputBuffer(
            verifiedDraft: caretAXDocumentPrefix.text,
            hasExactCaretOffset: caretAXDocumentPrefix.hasExactCaretOffset,
            liveBuffer: liveBuffer,
            inputBufferBaseDraft: inputBufferBaseDraft,
            inputBufferIsAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft,
            documentTextSource: documentTextSource
        )
    }

    fileprivate static func verifiedAXDocumentTextSupersedesInputBuffer(
        verifiedDraft: String,
        hasExactCaretOffset: Bool,
        liveBuffer: String,
        inputBufferBaseDraft: String?,
        inputBufferIsAppendOnlySinceBaseDraft: Bool,
        documentTextSource: GoogleDocsDocumentTextSource
    ) -> Bool {
        guard documentTextSource == .documentTextArea,
              hasExactCaretOffset,
              inputBufferIsAppendOnlySinceBaseDraft,
              !liveBuffer.isEmpty,
              let inputBufferBaseDraft,
              !inputBufferBaseDraft.isEmpty else {
            return false
        }
        guard !verifiedDraft.isEmpty,
              !SuggestionTextBytes.equals(
                verifiedDraft,
                inputBufferBaseDraft
              ),
              let representedTail = SuggestionTextBytes.droppingPrefix(
                inputBufferBaseDraft,
                from: verifiedDraft
              ) else {
            return false
        }
        return !representedTail.isEmpty &&
            SuggestionTextBytes.hasPrefix(representedTail, liveBuffer)
    }

    fileprivate static func verifiedAXDocumentTextMatchesDestructiveProjection(
        verifiedDraft: String?,
        liveBuffer: String,
        inputBufferBaseDraft: String
    ) -> Bool {
        guard let verifiedDraft else {
            return false
        }
        return SuggestionTextBytes.equals(
            normalizeAXDocumentText(verifiedDraft),
            projectedInputBufferDraft(
                normalizeInputBuffer(liveBuffer),
                baseDraft: inputBufferBaseDraft
            )
        )
    }

    private static func collapsedSpaceDocumentTextTailMatchesLiveBuffer(
        representedTail: String,
        liveBuffer: String
    ) -> Bool {
        SuggestionTextBytes.equals(
            GoogleDocsWhitespace.collapsingCollapsibleSpaceRuns(
                in: representedTail
            ),
            GoogleDocsWhitespace.collapsingCollapsibleSpaceRuns(
                in: liveBuffer
            )
        )
    }

    private static func canUseEquivalentProjectedInputBufferDraft(
        _ liveBuffer: String,
        baseDraft: String,
        caretAXDocumentPrefix: String,
        hasExactCaretOffset: Bool,
        documentTextSource: GoogleDocsDocumentTextSource,
        extractionPolicy: GoogleDocsDraftExtractionPolicy
    ) -> Bool {
        guard extractionPolicy == .equivalentHostTextReconciliation,
              documentTextSource == .documentTextArea,
              hasExactCaretOffset,
              !liveBuffer.isEmpty,
              !baseDraft.isEmpty else {
            return false
        }
        let projectedDraft = projectedInputBufferDraft(liveBuffer, baseDraft: baseDraft)
        guard projectedDraft.utf16.count == caretAXDocumentPrefix.utf16.count,
              !SuggestionTextBytes.equals(projectedDraft, baseDraft) else {
            return false
        }
        return SuggestionTextBytes.equals(
            equivalentProjectionComparableText(projectedDraft),
            equivalentProjectionComparableText(caretAXDocumentPrefix)
        )
    }

    private static func equivalentProjectionComparableText(_ text: String) -> String {
        GoogleDocsWhitespace.collapsingCollapsibleSpaceRuns(
            in: normalizeAXDocumentText(text)
        )
    }

    private static func isPlausibleBasedInputBufferDivergence(
        representedTail: String,
        liveBuffer: String
    ) -> Bool {
        guard !liveBuffer.isEmpty else {
            return false
        }
        let maxDivergentTailLength = max(16, liveBuffer.utf16.count * 3)
        return representedTail.utf16.count <= maxDivergentTailLength
    }

    private static func fullLiveBufferIsRepresented(
        _ liveBuffer: String,
        in caretAXDocumentPrefix: String
    ) -> Bool {
        guard let trailingText = trailingTextAfterLastExactOccurrence(
            of: liveBuffer,
            in: caretAXDocumentPrefix
        ) else {
            return false
        }
        return hasOnlyGoogleDocsAXCatchupTrailingScalars(trailingText)
    }

    private static func longestRepresentedLiveBufferPrefixLength(
        in caretAXDocumentPrefix: String,
        liveBuffer: String
    ) -> Int {
        let maxLength = min(caretAXDocumentPrefix.count, liveBuffer.count)
        guard maxLength > 0 else { return 0 }
        for length in stride(from: maxLength, through: 1, by: -1) {
            let prefix = liveBuffer.prefix(length)
            guard hasGoogleDocsUnbasedRepresentationShape(prefix),
                  let trailingText = trailingTextAfterLastExactOccurrence(
                    of: String(prefix),
                    in: caretAXDocumentPrefix
                  ),
                  hasOnlyGoogleDocsAXCatchupTrailingScalars(trailingText) else {
                continue
            }
            return length
        }
        return 0
    }

    private static func hasGoogleDocsUnbasedRepresentationShape(_ text: Substring) -> Bool {
        var hasWhitespace = false
        var hasNonWhitespace = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                hasWhitespace = true
            } else {
                hasNonWhitespace = true
            }
            if hasWhitespace && hasNonWhitespace {
                return true
            }
        }
        return false
    }

    private static func hasOnlyGoogleDocsAXCatchupTrailingScalars(
        _ trailingText: String
    ) -> Bool {
        trailingText.unicodeScalars.allSatisfy {
            isGoogleDocsAXCatchupTrailingScalar($0)
        }
    }

    private static func trailingTextAfterLastExactOccurrence(
        of candidate: String,
        in text: String
    ) -> String? {
        let textBytes = Array(text.utf8)
        let candidateBytes = Array(candidate.utf8)
        guard !candidateBytes.isEmpty,
              candidateBytes.count <= textBytes.count else {
            return nil
        }
        let lastStart = textBytes.count - candidateBytes.count
        for start in stride(from: lastStart, through: 0, by: -1) {
            let end = start + candidateBytes.count
            guard textBytes[start..<end].elementsEqual(candidateBytes) else {
                continue
            }
            guard let trailingText = String(
                bytes: textBytes[end...],
                encoding: .utf8
            ) else {
                continue
            }
            return trailingText
        }
        return nil
    }

    private static func isGoogleDocsAXCatchupTrailingScalar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace { return true }
        switch scalar.properties.generalCategory {
        case .dashPunctuation,
             .openPunctuation,
             .closePunctuation,
             .initialPunctuation,
             .finalPunctuation,
             .connectorPunctuation,
             .otherPunctuation:
            return true
        default:
            return false
        }
    }

    private static func mergeAXDocumentText(
        _ axText: String,
        withLiveBuffer liveBuffer: String
    ) -> String {
        let overlap = longestSuffixPrefixOverlap(axText, liveBuffer)
        return axText + liveBuffer.dropFirst(overlap)
    }

    private static func longestSuffixPrefixOverlap(_ left: String, _ right: String) -> Int {
        let maxLength = min(left.count, right.count)
        guard maxLength > 0 else { return 0 }
        for length in stride(from: maxLength, through: 1, by: -1) {
            guard SuggestionTextBytes.equals(
                String(left.suffix(length)),
                String(right.prefix(length))
            ) else { continue }
            return length
        }
        return 0
    }
}

private struct CaretAXDocumentPrefix {
    let text: String
    let hasExactCaretOffset: Bool
}

private enum LiveBufferRepresentation {
    case verifiedAXDocumentText
    case verifiedAXDocumentTextRetainingInputBuffer
    case verifiedAXDocumentTextPlusInputBufferSuffix(String)
    case inputBufferProjection
    case inputBufferProjectionRetainingInputBuffer
    case incompatibleInputBufferProjection
    case notRepresented
}

@_spi(Validation) public enum GoogleDocsDraftProjectionValidation {
    public static func verifiedAXSupersedesInputBuffer(
        verifiedDraft: String,
        hasExactCaretOffset: Bool,
        liveBuffer: String,
        inputBufferBaseDraft: String?,
        inputBufferIsAppendOnlySinceBaseDraft: Bool
    ) -> Bool {
        GoogleDocsDraftExtractor.verifiedAXDocumentTextSupersedesInputBuffer(
            verifiedDraft: verifiedDraft,
            hasExactCaretOffset: hasExactCaretOffset,
            liveBuffer: liveBuffer,
            inputBufferBaseDraft: inputBufferBaseDraft,
            inputBufferIsAppendOnlySinceBaseDraft: inputBufferIsAppendOnlySinceBaseDraft,
            documentTextSource: .documentTextArea
        )
    }

    public static func verifiedAXMatchesDestructiveProjection(
        verifiedDraft: String?,
        liveBuffer: String,
        inputBufferBaseDraft: String
    ) -> Bool {
        GoogleDocsDraftExtractor.verifiedAXDocumentTextMatchesDestructiveProjection(
            verifiedDraft: verifiedDraft,
            liveBuffer: liveBuffer,
            inputBufferBaseDraft: inputBufferBaseDraft
        )
    }
}
