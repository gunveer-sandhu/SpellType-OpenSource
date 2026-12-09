import CoreFoundation
import Foundation

/// Pure, deterministic scenario data shared by live automation and archive
/// validation. This type contains no AX reads, host mutations, or archive I/O.
enum AXCodexScenarioCatalog {
    struct ComposerScenario: Sendable {
        let id: String
        let draft: String
        let selection: @Sendable (String) throws -> CFRange
    }

    struct AnnotationAuthoringScenario: Sendable {
        let id: String
        let draft: String
        let selection: @Sendable (String) throws -> CFRange
    }

    static let codexBundleID = "com.openai.codex"
    static let unifiedSurfaceID = "openai-desktop-unified"
    static let emptyComposerScenarioID =
        "openai.codex.compose.empty"
    static let existingDraftComposerScenarioID =
        "openai.codex.compose.existing-draft"
    static let existingDraftFinalPeriodSelectionScenarioID =
        "openai.codex.compose.existing-draft-final-period-selection"
    static let autocompleteSeedComposerScenarioID =
        "openai.codex.compose.autocomplete-seed"
    static let autocompleteSeedBeforeTerminalDScenarioID =
        "openai.codex.compose.autocomplete-seed-before-terminal-d"
    static let autocompleteSeedTerminalDSelectionScenarioID =
        "openai.codex.compose.autocomplete-seed-terminal-d-selection"
    static let multilineDraftFinalPeriodSelectionScenarioID =
        "openai.codex.compose.multiline-draft-final-period-selection"
    static let multilineDraftEndCaretScenarioID =
        "openai.codex.compose.multiline-draft-end-caret"
    static let collapsedAnnotationsScenarioID =
        "openai.codex.transcript.response-annotations-collapsed"
    static let expandedAnnotationsScenarioID =
        "openai.codex.transcript.response-annotations-expanded"
    static let inlineCodeCommentsScenarioID =
        "openai.codex.transcript.inline-code-comments"
    static let markdownTableScenarioID =
        "openai.codex.transcript.markdown-table"
    static let emptyAnnotationAuthoringScenarioID =
        "openai.codex.annotation-authoring.empty"
    static let editEmptyAnnotationAuthoringScenarioID =
        "openai.codex.annotation-authoring.edit-empty"
    static let multilineAnnotationAuthoringScenarioID =
        "openai.codex.annotation-authoring.multiline-draft"
    static let codeCommentAnnotationAuthoringScenarioID =
        "openai.codex.annotation-authoring.code-comment-draft"
    static let midCaretAnnotationAuthoringScenarioID =
        "openai.codex.annotation-authoring.multiline-mid-caret"
    static let replacementAnnotationAuthoringScenarioID =
        "openai.codex.annotation-authoring.multiline-selection-replacement"
    static let absentAnnotationAuthoringScenarioID =
        "openai.codex.annotation-authoring.absent"
    static let annotationAuthoringSourceText =
        "The previous 15 MB log history was permanently removed. "
            + "The next Codex writing and comment interactions will now "
            + "have a clean diagnostic baseline."
    static let maximumControlledAnnotationCount = 5
    static let multipleAnnotationAuthoringSourceTexts = [
        "relates to the issue.",
        ", with only four fresh startup events.",
        "Codex comment suggestions are now working end to end.",
        "Replaced mismatched warm candidates with fresh inference anchored "
            + "to the live comment.",
        "The autonomous diagnosis, implementation, review, and verification "
            + "loop took about 38 minutes.",
    ]
    static let annotationAuthoringPlaceholder =
        "Add an optional comment…"
    static let annotationAuthoringEditorDescription = "Note"
    static let annotationAuthoringWrapperClass =
        "paged-annotation-editor-enter"
    static let annotationAuthoringWrapperDOMClasses =
        "[pointer-events-none, absolute, z-50, cursor-auto, "
            + "paged-annotation-editor-enter]"
    static let controlledAnnotationAuthoringDraft = """
        Clarify how the selected text affects the prompt.

        Keep the implementation focused on Codex.
        """
    static let controlledAnnotationCodeCommentDraft = """
        Clarify this code path:

        ```swift
        // Keep the selected source bound to this response.
        let isReady = true
        ```
        """
    static let controlledAnnotationTypingPrefix =
        "Clarify how the selected text"
    static let controlledAutocompleteSeedDraft =
        "Please add a focused regression test for the parser change and"
    static let controlledAutocompleteSeedBeforeTerminalDDraft =
        String(controlledAutocompleteSeedDraft.dropLast())
    static let controlledMultilineDraft = """
        Update the parser to preserve blank lines.

        Keep existing comments intact.
        Add a focused regression test.
        """

    static let composerScenarios: [ComposerScenario] = [
        ComposerScenario(
            id: existingDraftComposerScenarioID,
            draft: "Please add a focused test for the parser change.",
            selection: { draft in
                CFRange(location: draft.utf16.count, length: 0)
            }
        ),
        ComposerScenario(
            id: existingDraftFinalPeriodSelectionScenarioID,
            draft: "Please add a focused test for the parser change.",
            selection: { draft in
                CFRange(
                    location: draft.utf16.count - 1,
                    length: 1
                )
            }
        ),
        ComposerScenario(
            id: autocompleteSeedComposerScenarioID,
            draft: controlledAutocompleteSeedDraft,
            selection: { draft in
                CFRange(location: draft.utf16.count, length: 0)
            }
        ),
        ComposerScenario(
            id: autocompleteSeedBeforeTerminalDScenarioID,
            draft: controlledAutocompleteSeedBeforeTerminalDDraft,
            selection: { draft in
                CFRange(location: draft.utf16.count, length: 0)
            }
        ),
        ComposerScenario(
            id: autocompleteSeedTerminalDSelectionScenarioID,
            draft: controlledAutocompleteSeedDraft,
            selection: { draft in
                CFRange(
                    location: draft.utf16.count - 1,
                    length: 1
                )
            }
        ),
        ComposerScenario(
            id: "openai.codex.compose.multiline-draft",
            draft: controlledMultilineDraft,
            selection: { _ in
                CFRange(location: 0, length: 0)
            }
        ),
        ComposerScenario(
            id: multilineDraftFinalPeriodSelectionScenarioID,
            draft: controlledMultilineDraft,
            selection: { draft in
                CFRange(
                    location: draft.utf16.count - 1,
                    length: 1
                )
            }
        ),
        ComposerScenario(
            id: multilineDraftEndCaretScenarioID,
            draft: controlledMultilineDraft,
            selection: { draft in
                CFRange(location: draft.utf16.count, length: 0)
            }
        ),
        ComposerScenario(
            id: "openai.codex.compose.code-comment-draft",
            draft: """
                Address this review comment:

                ```swift
                // Keep the cached value when parsing fails.
                let result = parse(input)
                ```

                Then update the focused test.
                """,
            selection: { _ in
                CFRange(location: 0, length: 0)
            }
        ),
        ComposerScenario(
            id: "openai.codex.compose.mid-caret",
            draft:
                "Refactor the parser and preserve the existing behavior.",
            selection: { draft in
                let marker = " and preserve"
                let range = (draft as NSString).range(of: marker)
                guard range.location != NSNotFound else {
                    throw AXProbeToolError(
                        "mid-caret fixture marker is missing"
                    )
                }
                return CFRange(
                    location: range.location,
                    length: 0
                )
            }
        ),
        ComposerScenario(
            id: "openai.codex.compose.selection-replacement",
            draft:
                "Replace the legacy parser without changing the public API.",
            selection: { draft in
                let range = (draft as NSString).range(
                    of: "legacy parser"
                )
                guard range.location != NSNotFound else {
                    throw AXProbeToolError(
                        "selection fixture marker is missing"
                    )
                }
                return CFRange(
                    location: range.location,
                    length: range.length
                )
            }
        ),
    ]

    static let annotationAuthoringScenarios:
        [AnnotationAuthoringScenario] = [
            AnnotationAuthoringScenario(
                id: multilineAnnotationAuthoringScenarioID,
                draft: controlledAnnotationAuthoringDraft,
                selection: { draft in
                    CFRange(
                        location: draft.utf16.count,
                        length: 0
                    )
                }
            ),
            AnnotationAuthoringScenario(
                id: codeCommentAnnotationAuthoringScenarioID,
                draft: controlledAnnotationCodeCommentDraft,
                selection: { draft in
                    CFRange(
                        location: draft.utf16.count,
                        length: 0
                    )
                }
            ),
            AnnotationAuthoringScenario(
                id: midCaretAnnotationAuthoringScenarioID,
                draft: controlledAnnotationAuthoringDraft,
                selection: { draft in
                    let range = (draft as NSString).range(
                        of: " affects the prompt"
                    )
                    guard range.location != NSNotFound else {
                        throw AXProbeToolError(
                            "annotation mid-caret fixture marker is missing"
                        )
                    }
                    return CFRange(
                        location: range.location,
                        length: 0
                    )
                }
            ),
            AnnotationAuthoringScenario(
                id: replacementAnnotationAuthoringScenarioID,
                draft: controlledAnnotationAuthoringDraft,
                selection: { draft in
                    let range = (draft as NSString).range(
                        of: "selected text"
                    )
                    guard range.location != NSNotFound else {
                        throw AXProbeToolError(
                            "annotation replacement fixture marker is missing"
                        )
                    }
                    return CFRange(
                        location: range.location,
                        length: range.length
                    )
                }
            ),
        ]

    static func composerScenario(
        id: String
    ) -> ComposerScenario? {
        composerScenarios.first { $0.id == id }
    }

    static func annotationAuthoringScenario(
        id: String
    ) -> AnnotationAuthoringScenario? {
        annotationAuthoringScenarios.first { $0.id == id }
    }

    static func controlledDraftPrefixOffset(
        observedValue: String,
        expectedDraft: String
    ) -> Int? {
        let normalizedObservedValue = observedValue
            .replacingOccurrences(
                of: "\u{2028}",
                with: "\n"
            )
            .replacingOccurrences(
                of: "\u{2029}",
                with: "\n"
            )
        if normalizedObservedValue == expectedDraft {
            return 0
        }
        if normalizedObservedValue == "\n\(expectedDraft)" {
            return 1
        }
        return nil
    }

    static func axWritableDraft(_ draft: String) -> String {
        draft.replacingOccurrences(
            of: "\n",
            with: "\u{2028}"
        )
    }

    static func controlledRecoveryDraftPrefixOffset(
        observedValue: String,
        expectedDraft: String
    ) -> Int? {
        let recoveryDrafts = [
            expectedDraft,
            expectedDraft.replacingOccurrences(
                of: "\n",
                with: " "
            ),
        ]
        for recoveryDraft in recoveryDrafts {
            if let exact = controlledDraftPrefixOffset(
                observedValue: observedValue,
                expectedDraft: recoveryDraft
            ) {
                return exact
            }
        }
        return nil
    }

    static func recoveryScenario(
        value: String,
        selectedRange: CFRange
    ) -> ComposerScenario? {
        for scenario in composerScenarios {
            if controlledRecoveryDraftPrefixOffset(
                observedValue: value,
                expectedDraft: scenario.draft
            ) != nil {
                return scenario
            }
            guard let selection = try? scenario.selection(
                scenario.draft
            ) else {
                continue
            }
            if selection.length == 0,
               let prefixOffset =
               controlledInsertedWhitespacePrefixOffset(
                   observedValue: value,
                   expectedDraft: scenario.draft,
                   insertionLocation: selection.location
               ) {
                let isPostInsertionCaret =
                    selectedRange.location ==
                        selection.location + prefixOffset + 1
                    && selectedRange.length == 0
                let isStagedFullSelection = rangesEqual(
                    selectedRange,
                    CFRange(
                        location: 0,
                        length: value.utf16.count
                    )
                )
                if isPostInsertionCaret || isStagedFullSelection {
                    return scenario
                }
            }
            guard selection.length > 0 else { continue }
            let partialDraft = (scenario.draft as NSString)
                .replacingCharacters(
                    in: NSRange(
                        location: selection.location,
                        length: selection.length
                    ),
                    with: ""
                )
            guard let prefixOffset =
                controlledRecoveryDraftPrefixOffset(
                    observedValue: value,
                    expectedDraft: partialDraft
                ) else {
                continue
            }
            let isPostDeletionCaret =
                selectedRange.location ==
                    selection.location + prefixOffset
                && selectedRange.length == 0
            let isStagedFullSelection = rangesEqual(
                selectedRange,
                CFRange(location: 0, length: value.utf16.count)
            )
            guard isPostDeletionCaret || isStagedFullSelection else {
                continue
            }
            return scenario
        }
        return nil
    }

    /// Recognizes only the single whitespace character inserted by a scoped
    /// typing probe at the catalogued zero-length selection. Removing that
    /// exact character must reproduce the entire fixture.
    private static func controlledInsertedWhitespacePrefixOffset(
        observedValue: String,
        expectedDraft: String,
        insertionLocation: Int
    ) -> Int? {
        let normalizedObservedValue = observedValue
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
        let recoveryDrafts = [
            expectedDraft,
            expectedDraft.replacingOccurrences(
                of: "\n",
                with: " "
            ),
        ]
        for recoveryDraft in recoveryDrafts {
            for prefix in ["", "\n"] {
                let controlledValue = prefix + recoveryDraft
                let insertionOffset =
                    prefix.utf16.count + insertionLocation
                let observed = normalizedObservedValue as NSString
                guard observed.length == controlledValue.utf16.count + 1,
                      insertionOffset >= 0,
                      insertionOffset < observed.length else {
                    continue
                }
                let inserted = observed.substring(
                    with: NSRange(
                        location: insertionOffset,
                        length: 1
                    )
                )
                guard inserted.allSatisfy(\.isWhitespace) else {
                    continue
                }
                let restored = observed.replacingCharacters(
                    in: NSRange(
                        location: insertionOffset,
                        length: 1
                    ),
                    with: ""
                )
                if restored == controlledValue {
                    return prefix.utf16.count
                }
            }
        }
        return nil
    }

    static func adjustedSelection(
        scenario: ComposerScenario,
        prefixOffset: Int
    ) throws -> CFRange {
        let selection = try scenario.selection(scenario.draft)
        return CFRange(
            location: selection.location + prefixOffset,
            length: selection.length
        )
    }

    static func adjustedSelection(
        scenario: AnnotationAuthoringScenario,
        prefixOffset: Int
    ) throws -> CFRange {
        let selection = try scenario.selection(scenario.draft)
        return CFRange(
            location: selection.location + prefixOffset,
            length: selection.length
        )
    }

    static func isKnownEmptyComposerAXValue(
        _ value: String
    ) -> Bool {
        [
            "Do anything",
            "\nDo anything",
            "Ask Codex",
            "\nAsk Codex",
            "Ask for follow up changes",
            "\nAsk for follow up changes",
            "Ask for follow-up changes",
            "\nAsk for follow-up changes",
        ].contains(value)
    }

    static func isKnownEmptyAnnotationAuthoringAXValue(
        _ value: String
    ) -> Bool {
        value == annotationAuthoringPlaceholder ||
            value == "\n\(annotationAuthoringPlaceholder)"
    }

    static func isProvenEmptyAnnotationAuthoringEditor(
        value: String,
        selectedRange: CFRange,
        hasVisualPlaceholder: Bool
    ) -> Bool {
        hasVisualPlaceholder &&
            isKnownEmptyAnnotationAuthoringAXValue(value) &&
            selectedRange.location == 0 &&
            selectedRange.length == 0
    }

    static func annotationAuthoringRecoveryScenario(
        value: String,
        selectedRange: CFRange
    ) -> AnnotationAuthoringScenario? {
        let matches = annotationAuthoringScenarios.compactMap {
            scenario -> (AnnotationAuthoringScenario, Int)? in
            guard let prefixOffset =
                controlledRecoveryDraftPrefixOffset(
                    observedValue: value,
                    expectedDraft: scenario.draft
                ),
                selectedRange.location >= 0,
                selectedRange.length >= 0,
                selectedRange.location + selectedRange.length
                    <= value.utf16.count
            else {
                return nil
            }
            return (scenario, prefixOffset)
        }
        for (scenario, prefixOffset) in matches {
            guard let exactSelection = try? adjustedSelection(
                scenario: scenario,
                prefixOffset: prefixOffset
            ), rangesEqual(selectedRange, exactSelection) else {
                continue
            }
            return scenario
        }
        return matches.first?.0
    }

    static func isProvenEmptyComposer(
        value: String,
        selectedRange: CFRange,
        hasEmptyPlaceholderDecoration: Bool
    ) -> Bool {
        hasEmptyPlaceholderDecoration &&
            (
                value.isEmpty ||
                    isKnownEmptyComposerAXValue(value)
            ) &&
            selectedRange.location == 0 &&
            selectedRange.length == 0
    }

    static func annotationCount(
        from title: String
    ) -> Int? {
        let parts = title
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            .split(whereSeparator: \.isWhitespace)
        guard parts.count == 2,
              let count = Int(parts[0]),
              count > 0 else {
            return nil
        }
        let expectedNoun =
            count == 1 ? "annotation" : "annotations"
        guard String(parts[1]) == expectedNoun else {
            return nil
        }
        return count
    }

    static func isAnnotationCountTitle(_ title: String) -> Bool {
        annotationCount(from: title) != nil
    }

    static func rangesEqual(
        _ lhs: CFRange,
        _ rhs: CFRange
    ) -> Bool {
        lhs.location == rhs.location &&
            lhs.length == rhs.length
    }

    static func rangeDescription(
        _ range: CFRange
    ) -> String {
        "\(range.location)+\(range.length)"
    }
}
