import CoreFoundation
import Foundation

/// Validates persisted Codex encyclopedia captures. This type owns archive
/// queries and captured-tree proof only; it never reads or mutates live AX.
enum AXCodexArchiveScenarioValidator {
    private typealias ComposerScenario =
        AXCodexScenarioCatalog.ComposerScenario
    private typealias AnnotationAuthoringScenario =
        AXCodexScenarioCatalog.AnnotationAuthoringScenario

    private enum CapturedAnnotationAuthoringControlMode {
        case createEmpty
        case createDraft
        case editEmpty
    }

    private enum ChatComposerScenario: String {
        case embeddedEmpty = "openai.chat.embedded.empty"
        case embeddedExistingDraft =
            "openai.chat.embedded.existing-draft"
        case detachedExistingDraft =
            "openai.chat.detached.existing-draft"

        var allowedCaptureScopes: Set<String> {
            switch self {
            case .embeddedEmpty, .embeddedExistingDraft:
                return [
                    AXProbeCaptureScope.focusedWindow.rawValue,
                    AXProbeCaptureScope.allWindows.rawValue,
                ]
            case .detachedExistingDraft:
                return [AXProbeCaptureScope.allWindows.rawValue]
            }
        }

        var expectsEmptyComposer: Bool {
            self == .embeddedEmpty
        }

        var expectsLandmarkMainBoundary: Bool {
            self == .detachedExistingDraft
        }

    }

    private struct CapturedTranscriptSibling {
        let childIndex: Int
        let role: String
        let title: String
        let description: String
        let domClasses: Set<String>
    }

    private struct CapturedNode {
        let nodeID: String
        let role: String
        let domClasses: [String]
        let title: String
        let description: String
    }

    private static let codexBundleID =
        AXCodexScenarioCatalog.codexBundleID
    private static let unifiedSurfaceID =
        AXCodexScenarioCatalog.unifiedSurfaceID
    private static let emptyComposerScenarioID =
        AXCodexScenarioCatalog.emptyComposerScenarioID
    private static let collapsedAnnotationsScenarioID =
        AXCodexScenarioCatalog.collapsedAnnotationsScenarioID
    private static let expandedAnnotationsScenarioID =
        AXCodexScenarioCatalog.expandedAnnotationsScenarioID
    private static let inlineCodeCommentsScenarioID =
        AXCodexScenarioCatalog.inlineCodeCommentsScenarioID
    private static let markdownTableScenarioID =
        AXCodexScenarioCatalog.markdownTableScenarioID
    private static let emptyAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.emptyAnnotationAuthoringScenarioID
    private static let editEmptyAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.editEmptyAnnotationAuthoringScenarioID
    private static let multilineAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.multilineAnnotationAuthoringScenarioID
    private static let codeCommentAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.codeCommentAnnotationAuthoringScenarioID
    private static let midCaretAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.midCaretAnnotationAuthoringScenarioID
    private static let replacementAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.replacementAnnotationAuthoringScenarioID
    private static let absentAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.absentAnnotationAuthoringScenarioID
    private static let annotationAuthoringEditorDescription =
        AXCodexScenarioCatalog.annotationAuthoringEditorDescription
    private static let annotationAuthoringWrapperDOMClasses =
        AXCodexScenarioCatalog.annotationAuthoringWrapperDOMClasses
    private static let annotationAuthoringPlaceholder =
        AXCodexScenarioCatalog.annotationAuthoringPlaceholder
    private static let chatComposerDescription = "Message ChatGPT"
    private static let chatComposerPlaceholder = "Message ChatGPT"
    private static let controlledChatDraft =
        "This is a temporary SpellType probe sentence"
    private static let transcriptTableNodeLimit = 120

    private static func composerScenario(
        id: String
    ) -> ComposerScenario? {
        AXCodexScenarioCatalog.composerScenario(id: id)
    }

    private static func annotationAuthoringScenario(
        id: String
    ) -> AnnotationAuthoringScenario? {
        AXCodexScenarioCatalog.annotationAuthoringScenario(
            id: id
        )
    }

    private static func controlledDraftPrefixOffset(
        observedValue: String,
        expectedDraft: String
    ) -> Int? {
        AXCodexScenarioCatalog.controlledDraftPrefixOffset(
            observedValue: observedValue,
            expectedDraft: expectedDraft
        )
    }

    private static func adjustedSelection(
        scenario: ComposerScenario,
        prefixOffset: Int
    ) throws -> CFRange {
        try AXCodexScenarioCatalog.adjustedSelection(
            scenario: scenario,
            prefixOffset: prefixOffset
        )
    }

    private static func adjustedSelection(
        scenario: AnnotationAuthoringScenario,
        prefixOffset: Int
    ) throws -> CFRange {
        try AXCodexScenarioCatalog.adjustedSelection(
            scenario: scenario,
            prefixOffset: prefixOffset
        )
    }

    private static func isProvenEmptyAnnotationAuthoringEditor(
        value: String,
        selectedRange: CFRange,
        hasVisualPlaceholder: Bool
    ) -> Bool {
        AXCodexScenarioCatalog
            .isProvenEmptyAnnotationAuthoringEditor(
                value: value,
                selectedRange: selectedRange,
                hasVisualPlaceholder: hasVisualPlaceholder
            )
    }

    private static func isProvenEmptyComposer(
        value: String,
        selectedRange: CFRange,
        hasEmptyPlaceholderDecoration: Bool
    ) -> Bool {
        AXCodexScenarioCatalog.isProvenEmptyComposer(
            value: value,
            selectedRange: selectedRange,
            hasEmptyPlaceholderDecoration:
                hasEmptyPlaceholderDecoration
        )
    }

    private static func isAnnotationCountTitle(
        _ title: String
    ) -> Bool {
        annotationCount(from: title) != nil
    }

    private static func annotationCount(
        from title: String
    ) -> Int? {
        AXCodexScenarioCatalog.annotationCount(
            from: title
        )
    }

    private static func rangesEqual(
        _ lhs: CFRange,
        _ rhs: CFRange
    ) -> Bool {
        AXCodexScenarioCatalog.rangesEqual(lhs, rhs)
    }

    private static func requireUnifiedCodexIdentity(
        _ identity: AXProbeArchiveIdentity
    ) throws {
        guard identity.bundleId == codexBundleID,
              identity.surfaceId == unifiedSurfaceID else {
            throw AXProbeToolError(
                "Codex scenario validation requires --bundle \(codexBundleID) "
                    + "--surface \(unifiedSurfaceID)",
                exitCode: 2
            )
        }
    }

    static func validateCaptureIfCatalogued(
        archive: AXProbeArchive,
        result: LiveCaptureResult
    ) throws {
        guard archive.identity.bundleId == codexBundleID,
              archive.identity.surfaceId == unifiedSurfaceID else {
            return
        }

        if let scenario = ChatComposerScenario(
            rawValue: result.scenarioID
        ) {
            try validateCapturedChatComposerScenario(
                archive: archive,
                captureID: result.captureID,
                scenario: scenario
            )
            return
        }

        if result.scenarioID == emptyComposerScenarioID {
            let rows = try capturedComposerRows(archive: archive, captureID: result.captureID)
            let matches = rows.filter(capturedEmptyComposerRowMatches)
            try requireOneCapturedMatch(
                matches.count,
                captureID: result.captureID,
                scenarioID: result.scenarioID,
                evidence:
                    "empty/placeholder ProseMirror AXValue with selection 0+0 "
                    + "and direct placeholder decoration"
            )
            return
        }

        if let scenario = composerScenario(id: result.scenarioID) {
            let rows = try capturedComposerRows(archive: archive, captureID: result.captureID)
            let matchCount = try matchingComposerRowCount(
                scenario: scenario,
                rows: rows
            )
            try requireOneCapturedMatch(
                matchCount,
                captureID: result.captureID,
                scenarioID: result.scenarioID,
                evidence: "exact catalogued ProseMirror AXValue and selection"
            )
            return
        }

        if result.scenarioID == emptyAnnotationAuthoringScenarioID
            || result.scenarioID == editEmptyAnnotationAuthoringScenarioID
            || result.scenarioID == absentAnnotationAuthoringScenarioID
            || annotationAuthoringScenario(id: result.scenarioID) != nil {
            try validateCapturedAnnotationAuthoringScenario(
                archive: archive,
                captureID: result.captureID,
                scenarioID: result.scenarioID
            )
            return
        }

        if result.scenarioID == inlineCodeCommentsScenarioID {
            let matchCount =
                try capturedInlineCodeCommentSummaryMatchCount(
                    archive: archive,
                    captureID: result.captureID
                )
            try requireOneCapturedMatch(
                matchCount,
                captureID: result.captureID,
                scenarioID: result.scenarioID,
                evidence:
                    "exact top-level size-5 icon, counted comment "
                    + "summary, visible View rows, and optional counted "
                    + "Show more row"
            )
            return
        }

        if result.scenarioID == markdownTableScenarioID {
            let matchCount = try capturedMarkdownTableMatchCount(
                archive: archive,
                captureID: result.captureID
            )
            try requireOneCapturedMatch(
                matchCount,
                captureID: result.captureID,
                scenarioID: result.scenarioID,
                evidence:
                    "semantic row-major Markdown grid, exact coordinates and "
                    + "duplicate references inside the Codex transcript"
            )
            return
        }

        if result.scenarioID == collapsedAnnotationsScenarioID
            || result.scenarioID == expandedAnnotationsScenarioID {
            let expectedExpanded = result.scenarioID == expandedAnnotationsScenarioID
            let annotationControls = try capturedAnnotationControls(
                archive: archive,
                captureID: result.captureID
            )
            let expectedExpandedValue = expectedExpanded ? "1" : "0"
            let matches = annotationControls.filter {
                isAnnotationCountTitle($0.title)
                    && $0.expandedValue == expectedExpandedValue
            }
            guard annotationControls.filter({
                isAnnotationCountTitle($0.title)
            }).count == 1, matches.count == 1 else {
                throw AXProbeToolError(
                    "capture \(result.captureID) does not prove exactly one annotation-count "
                        + "dialog AXPopUpButton in the focused window with "
                        + "AXExpanded=\(expectedExpandedValue)"
                )
            }
            guard expectedExpanded else { return }
            let annotationControl = matches[0]
            guard let expectedAnnotationCount = annotationCount(
                from: annotationControl.title
            ) else {
                throw AXProbeToolError(
                    "capture \(result.captureID) has an invalid annotation-count title"
                )
            }
            let linkedDialogs = try capturedLinkedAnnotationDialogs(
                archive: archive,
                captureID: result.captureID,
                controlNodeID: annotationControl.nodeID
            )
            guard linkedDialogs.count == 1 else {
                throw AXProbeToolError(
                    "capture \(result.captureID) does not prove exactly one focused-window "
                        + "AXApplicationDialog linked from the expanded annotation control"
                )
            }
            let dialogNodeID = linkedDialogs[0]
            let wrapperCount = try capturedResponseAnnotationWrapperCount(
                archive: archive,
                captureID: result.captureID,
                dialogNodeID: dialogNodeID
            )
            let contentRows = try capturedResponseAnnotationContentRows(
                archive: archive,
                captureID: result.captureID,
                dialogNodeID: dialogNodeID
            )
            guard wrapperCount == expectedAnnotationCount,
                  expandedAnnotationRowsAreValid(
                      contentRows,
                      expectedCount: expectedAnnotationCount
                  ) else {
                throw AXProbeToolError(
                    "capture \(result.captureID) does not prove "
                        + "\(expectedAnnotationCount) ordered response-annotation rows "
                        + "with selected text and user comments"
                )
            }
        }
    }

    private static func validateCapturedChatComposerScenario(
        archive: AXProbeArchive,
        captureID: String,
        scenario: ChatComposerScenario
    ) throws {
        let metadataRows = try archive.database.rows(
            """
            SELECT
                bundle_id,
                surface_id,
                actual_bundle_id,
                scenario_id,
                capture_scope,
                (SELECT COUNT(*) FROM windows WHERE capture_id = captures.id),
                (SELECT COUNT(*) FROM windows
                 WHERE capture_id = captures.id AND is_focused = 1)
            FROM captures
            WHERE id = ?
            """,
            [captureID]
        )
        guard metadataRows.count == 1,
              metadataRows[0].count >= 7,
              metadataRows[0][0] == codexBundleID,
              metadataRows[0][1] == unifiedSurfaceID,
              metadataRows[0][2] == codexBundleID,
              metadataRows[0][3] == scenario.rawValue,
              let captureScope = metadataRows[0][4],
              scenario.allowedCaptureScopes.contains(captureScope),
              let windowCount = Int(metadataRows[0][5] ?? ""),
              let focusedWindowCount = Int(metadataRows[0][6] ?? ""),
              windowCount >= 1,
              focusedWindowCount == 1 else {
            throw AXProbeToolError(
                "capture \(captureID) does not prove \(scenario.rawValue): "
                    + "expected scope "
                    + scenario.allowedCaptureScopes.sorted().joined(
                        separator: " or "
                    )
                    + ", exactly one "
                    + "focused window"
            )
        }

        let rows = try capturedChatComposerRows(
            archive: archive,
            captureID: captureID
        )
        let matches = rows.filter { row in
            capturedChatComposerRowMatches(
                row,
                scenario: scenario
            )
        }
        let valueEvidence = scenario.expectsEmptyComposer
            ? "exact Message ChatGPT placeholder value, selection 0+0, and direct placeholder decoration"
            : "exact controlled Chat draft and end-caret selection"
        let boundaryEvidence = scenario.expectsLandmarkMainBoundary
            ? "detached Form-to-Main boundary"
            : "embedded Form-to-Dialog-or-Region boundary without Main ancestry"
        try requireOneCapturedMatch(
            matches.count,
            captureID: captureID,
            scenarioID: scenario.rawValue,
            evidence:
                "focused Message ChatGPT ProseMirror editor inside one form "
                    + "and \(boundaryEvidence), with \(valueEvidence)"
        )
    }

    private static func capturedChatComposerRows(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> [[String?]] {
        try archive.database.rows(
            """
            WITH RECURSIVE ancestors(
                editor_node_id,
                node_id,
                parent_node_id
            ) AS (
                SELECT node_id, node_id, parent_node_id
                FROM nodes
                WHERE capture_id = ?
                  AND role = 'AXTextArea'
                  AND description = ?
                UNION ALL
                SELECT
                    ancestors.editor_node_id,
                    parent.node_id,
                    parent.parent_node_id
                FROM ancestors
                JOIN nodes parent
                  ON parent.capture_id = ?
                 AND parent.node_id = ancestors.parent_node_id
            )
            SELECT
                editor.node_id,
                capture.focused_node_id,
                classes.value_text,
                focused.value_text,
                text.observed_text,
                text.observed_text_length,
                text.observed_text_is_truncated,
                text.value_readable,
                text.value_settable,
                text.selected_range_location,
                text.selected_range_length,
                text.number_of_characters,
                (
                    SELECT COUNT(*)
                    FROM edges direct_children
                    WHERE direct_children.capture_id = editor.capture_id
                      AND direct_children.parent_node_id = editor.node_id
                      AND direct_children.source_attribute = 'AXChildren'
                ),
                (
                    SELECT COUNT(*)
                    FROM edges direct_children
                    JOIN attributes placeholder_classes
                      ON placeholder_classes.capture_id =
                         direct_children.capture_id
                     AND placeholder_classes.node_id =
                         direct_children.child_node_id
                     AND placeholder_classes.name = 'AXDOMClassList'
                     AND placeholder_classes.status = 'available'
                     AND placeholder_classes.value_text = '[placeholder]'
                    WHERE direct_children.capture_id = editor.capture_id
                      AND direct_children.parent_node_id = editor.node_id
                      AND direct_children.source_attribute = 'AXChildren'
                ),
                (
                    SELECT COUNT(*)
                    FROM ancestors form_ancestor
                    JOIN nodes form
                      ON form.capture_id = editor.capture_id
                     AND form.node_id = form_ancestor.node_id
                    WHERE form_ancestor.editor_node_id = editor.node_id
                      AND form.role = 'AXGroup'
                      AND form.subrole = 'AXLandmarkForm'
                ),
                (
                    SELECT COUNT(*)
                    FROM ancestors boundary_ancestor
                    JOIN nodes boundary
                      ON boundary.capture_id = editor.capture_id
                     AND boundary.node_id = boundary_ancestor.node_id
                    WHERE boundary_ancestor.editor_node_id = editor.node_id
                      AND boundary.role = 'AXGroup'
                      AND boundary.subrole IN (
                          'AXApplicationDialog',
                          'AXLandmarkRegion',
                          'AXLandmarkMain'
                      )
                ),
                (
                    SELECT COUNT(*)
                    FROM ancestors main_ancestor
                    JOIN nodes main
                      ON main.capture_id = editor.capture_id
                     AND main.node_id = main_ancestor.node_id
                    WHERE main_ancestor.editor_node_id = editor.node_id
                      AND main.role = 'AXGroup'
                      AND main.subrole = 'AXLandmarkMain'
                ),
                (
                    SELECT COUNT(*)
                    FROM ancestors window_ancestor
                    JOIN windows focused_window
                      ON focused_window.capture_id = editor.capture_id
                     AND focused_window.node_id = window_ancestor.node_id
                     AND focused_window.is_focused = 1
                    WHERE window_ancestor.editor_node_id = editor.node_id
                )
            FROM captures capture
            JOIN nodes editor
              ON editor.capture_id = capture.id
             AND editor.role = 'AXTextArea'
             AND editor.description = ?
            JOIN text_surfaces text
              ON text.capture_id = editor.capture_id
             AND text.node_id = editor.node_id
            JOIN attributes classes
              ON classes.capture_id = editor.capture_id
             AND classes.node_id = editor.node_id
             AND classes.name = 'AXDOMClassList'
             AND classes.status = 'available'
            JOIN attributes focused
              ON focused.capture_id = editor.capture_id
             AND focused.node_id = editor.node_id
             AND focused.name = 'AXFocused'
             AND focused.status = 'available'
            WHERE capture.id = ?
            ORDER BY editor.node_id
            """,
            [
                captureID,
                chatComposerDescription,
                captureID,
                chatComposerDescription,
                captureID,
            ]
        )
    }

    private static func capturedChatComposerRowMatches(
        _ row: [String?],
        scenario: ChatComposerScenario
    ) -> Bool {
        guard row.count >= 18,
              let nodeID = row[0],
              nodeID == row[1],
              capturedDOMClassSet(row[2] ?? "") == [
                  "prosemirror",
                  "prosemirror-focused",
              ],
              row[3] == "1",
              let value = row[4],
              let archivedValueLength = Int(row[5] ?? ""),
              row[6] == "0",
              row[7] == "1",
              row[8] == "1",
              let selectionLocation = Int(row[9] ?? ""),
              let selectionLength = Int(row[10] ?? ""),
              let numberOfCharacters = Int(row[11] ?? ""),
              let directChildCount = Int(row[12] ?? ""),
              let placeholderChildCount = Int(row[13] ?? ""),
              let formAncestorCount = Int(row[14] ?? ""),
              let boundaryAncestorCount = Int(row[15] ?? ""),
              let mainAncestorCount = Int(row[16] ?? ""),
              let focusedWindowAncestorCount = Int(row[17] ?? ""),
              archivedValueLength == value.count,
              numberOfCharacters == value.utf16.count,
              selectionLength == 0,
              formAncestorCount == 1,
              boundaryAncestorCount >= 1,
              focusedWindowAncestorCount == 1 else {
            return false
        }
        let boundaryMatchesScenario =
            scenario.expectsLandmarkMainBoundary
                ? mainAncestorCount >= 1 &&
                    boundaryAncestorCount == mainAncestorCount
                : mainAncestorCount == 0
        guard boundaryMatchesScenario else { return false }

        if scenario.expectsEmptyComposer {
            let knownPlaceholderValues = [
                chatComposerPlaceholder,
                "\n\(chatComposerPlaceholder)",
            ]
            return knownPlaceholderValues.contains(value)
                && selectionLocation == 0
                && directChildCount == 1
                && placeholderChildCount == 1
        }

        guard placeholderChildCount == 0,
              let prefixOffset = controlledDraftPrefixOffset(
                  observedValue: value,
                  expectedDraft: controlledChatDraft
              ) else {
            return false
        }
        return selectionLocation ==
            controlledChatDraft.utf16.count + prefixOffset
    }

    private static func capturedInlineCodeCommentSummaryMatchCount(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> Int {
        let candidates = try archive.database.rows(
            """
            SELECT
                parent_node_id,
                child_index,
                value_text
            FROM nodes
            WHERE capture_id = ?
              AND role = 'AXStaticText'
              AND value_text IS NOT NULL
            ORDER BY depth, child_index
            """,
            [captureID]
        )

        var matchCount = 0
        for candidate in candidates {
            guard candidate.count >= 3,
                  let parentNodeID = candidate[0],
                  let rawChildIndex = candidate[1],
                  let childIndex = Int(rawChildIndex),
                  let summary = candidate[2],
                  let advertisedCount = inlineCodeCommentCount(
                      inSummary: summary
                  ) else {
                continue
            }
            let siblings = try capturedTranscriptSiblings(
                archive: archive,
                captureID: captureID,
                parentNodeID: parentNodeID,
                fromChildIndex: max(0, childIndex - 1),
                throughChildIndex:
                    childIndex + advertisedCount + 1
            )
            guard isCapturedInlineCodeCommentSummary(
                childIndex: childIndex,
                advertisedCount: advertisedCount,
                siblings: siblings
            ) else {
                continue
            }
            matchCount += 1
        }
        return matchCount
    }

    private static func capturedMarkdownTableMatchCount(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> Int {
        let candidates = try archive.database.rows(
            """
            SELECT DISTINCT parent.node_id
            FROM nodes AS table_node
            JOIN nodes AS parent
              ON parent.capture_id = table_node.capture_id
             AND parent.node_id = table_node.parent_node_id
            WHERE table_node.capture_id = ?
              AND table_node.role = 'AXTable'
              AND parent.role = 'AXGroup'
            ORDER BY parent.depth, parent.child_index
            """,
            [captureID]
        )

        var matchCount = 0
        for candidate in candidates {
            guard !candidate.isEmpty,
                  let wrapperNodeID = candidate[0],
                  try capturedNodeHasTranscriptAncestor(
                      archive: archive,
                      captureID: captureID,
                      nodeID: wrapperNodeID
                  ),
                  try capturedMarkdownTableIsValid(
                      archive: archive,
                      captureID: captureID,
                      wrapperNodeID: wrapperNodeID
                  ) else {
                continue
            }
            matchCount += 1
        }
        return matchCount
    }

    private static func capturedMarkdownTableIsValid(
        archive: AXProbeArchive,
        captureID: String,
        wrapperNodeID: String
    ) throws -> Bool {
        let wrapperChildren = try capturedAXChildren(
            archive: archive,
            captureID: captureID,
            parentNodeID: wrapperNodeID
        )
        guard let table = wrapperChildren.first,
              table.role == "AXTable",
              let declaredRowCount = try capturedIntAttribute(
                  "AXARIARowCount",
                  archive: archive,
                  captureID: captureID,
                  nodeID: table.nodeID
              ),
              declaredRowCount > 0,
              let declaredColumnCount = try capturedIntAttribute(
                  "AXARIAColumnCount",
                  archive: archive,
                  captureID: captureID,
                  nodeID: table.nodeID
              ),
              declaredColumnCount > 0 else {
            return false
        }

        let tableChildren = try capturedAXChildren(
            archive: archive,
            captureID: captureID,
            parentNodeID: table.nodeID
        )
        let (declaredCellAxisCount, axisOverflow) =
            declaredRowCount.addingReportingOverflow(
                declaredColumnCount
            )
        let (cellCount, cellCountOverflow) =
            declaredRowCount.multipliedReportingOverflow(
                by: declaredColumnCount
            )
        let (expectedTableChildCount, childCountOverflow) =
            declaredCellAxisCount.addingReportingOverflow(1)
        guard !cellCountOverflow,
              !axisOverflow,
              !childCountOverflow,
              cellCount <= transcriptTableNodeLimit,
              expectedTableChildCount <= transcriptTableNodeLimit,
              tableChildren.count == expectedTableChildCount else {
            return false
        }

        var rows: [CapturedNode] = []
        var columns: [CapturedNode] = []
        var headerReferenceGroup: CapturedNode?
        var reachedColumnMetadata = false
        for (index, child) in tableChildren.enumerated() {
            switch child.role {
            case "AXRow" where !reachedColumnMetadata:
                rows.append(child)
            case "AXColumn" where
                !rows.isEmpty && headerReferenceGroup == nil:
                reachedColumnMetadata = true
                columns.append(child)
            case "AXGroup" where
                !rows.isEmpty &&
                    !columns.isEmpty &&
                    headerReferenceGroup == nil &&
                    index == tableChildren.index(
                        before: tableChildren.endIndex
                    ):
                reachedColumnMetadata = true
                headerReferenceGroup = child
            default:
                return false
            }
        }
        guard rows.count == declaredRowCount,
              columns.count == declaredColumnCount,
              let headerReferenceGroup else {
            return false
        }

        var rowCells: [[CapturedNode]] = []
        for (rowIndex, row) in rows.enumerated() {
            let cells = try capturedAXChildren(
                archive: archive,
                captureID: captureID,
                parentNodeID: row.nodeID
            )
            guard cells.count == declaredColumnCount else {
                return false
            }
            for (columnIndex, cell) in cells.enumerated() {
                guard cell.role == "AXCell",
                      try capturedIntAttribute(
                          "AXARIARowIndex",
                          archive: archive,
                          captureID: captureID,
                          nodeID: cell.nodeID
                      ) == rowIndex + 1,
                      try capturedIntAttribute(
                          "AXARIAColumnIndex",
                          archive: archive,
                          captureID: captureID,
                          nodeID: cell.nodeID
                      ) == columnIndex + 1 else {
                    return false
                }
            }
            rowCells.append(cells)
        }

        for (columnIndex, column) in columns.enumerated() {
            let referencedCells = try capturedAXChildren(
                archive: archive,
                captureID: captureID,
                parentNodeID: column.nodeID
            )
            let expectedCellIDs = rowCells.map {
                $0[columnIndex].nodeID
            }
            guard referencedCells.map(\.nodeID) == expectedCellIDs else {
                return false
            }
        }

        let referencedHeaders = try capturedAXChildren(
            archive: archive,
            captureID: captureID,
            parentNodeID: headerReferenceGroup.nodeID
        )
        return referencedHeaders.map(\.nodeID) ==
            rowCells[0].map(\.nodeID)
    }

    private static func capturedNodeHasTranscriptAncestor(
        archive: AXProbeArchive,
        captureID: String,
        nodeID: String
    ) throws -> Bool {
        let rows = try archive.database.rows(
            """
            WITH RECURSIVE ancestors(node_id, parent_node_id) AS (
                SELECT node_id, parent_node_id
                FROM nodes
                WHERE capture_id = ? AND node_id = ?
                UNION ALL
                SELECT parent.node_id, parent.parent_node_id
                FROM nodes AS parent
                JOIN ancestors
                  ON parent.node_id = ancestors.parent_node_id
                WHERE parent.capture_id = ?
            )
            SELECT COUNT(*)
            FROM ancestors
            JOIN attributes
              ON attributes.capture_id = ?
             AND attributes.node_id = ancestors.node_id
             AND attributes.name = 'AXDOMClassList'
            WHERE LOWER(attributes.value_text)
                  LIKE '%thread-scroll-container%'
            """,
            [captureID, nodeID, captureID, captureID]
        )
        guard rows.count == 1,
              let rawCount = rows[0].first ?? nil,
              let count = Int(rawCount) else {
            return false
        }
        return count == 1
    }

    private static func capturedAXChildren(
        archive: AXProbeArchive,
        captureID: String,
        parentNodeID: String
    ) throws -> [CapturedNode] {
        let rows = try archive.database.rows(
            """
            SELECT
                children.node_id,
                children.role,
                COALESCE((
                    SELECT value_text
                    FROM attributes
                    WHERE attributes.capture_id = children.capture_id
                      AND attributes.node_id = children.node_id
                      AND attributes.name = 'AXDOMClassList'
                ), ''),
                COALESCE((
                    SELECT value_text
                    FROM attributes
                    WHERE attributes.capture_id = children.capture_id
                      AND attributes.node_id = children.node_id
                      AND attributes.name = 'AXTitle'
                ), children.title, ''),
                COALESCE((
                    SELECT value_text
                    FROM attributes
                    WHERE attributes.capture_id = children.capture_id
                      AND attributes.node_id = children.node_id
                      AND attributes.name = 'AXDescription'
                ), children.description, '')
            FROM edges
            JOIN nodes AS children
              ON children.capture_id = edges.capture_id
             AND children.node_id = edges.child_node_id
            WHERE edges.capture_id = ?
              AND edges.parent_node_id = ?
              AND edges.source_attribute = 'AXChildren'
            ORDER BY edges.child_index
            """,
            [captureID, parentNodeID]
        )
        return rows.compactMap { row in
            guard row.count >= 5,
                  let nodeID = row[0],
                  let role = row[1],
                  let serializedClasses = row[2],
                  let title = row[3],
                  let description = row[4] else {
                return nil
            }
            return CapturedNode(
                nodeID: nodeID,
                role: role,
                domClasses: capturedDOMClassList(
                    serializedClasses
                ),
                title: title,
                description: description
            )
        }
    }

    private static func capturedIntAttribute(
        _ name: String,
        archive: AXProbeArchive,
        captureID: String,
        nodeID: String
    ) throws -> Int? {
        let rows = try archive.database.rows(
            """
            SELECT value_text
            FROM attributes
            WHERE capture_id = ?
              AND node_id = ?
              AND name = ?
              AND status = 'available'
            """,
            [captureID, nodeID, name]
        )
        guard rows.count == 1,
              let value = rows[0].first ?? nil else {
            return nil
        }
        return Int(value)
    }

    private static func capturedTranscriptSiblings(
        archive: AXProbeArchive,
        captureID: String,
        parentNodeID: String,
        fromChildIndex: Int,
        throughChildIndex: Int
    ) throws -> [CapturedTranscriptSibling] {
        let rows = try archive.database.rows(
            """
            SELECT
                nodes.child_index,
                nodes.role,
                COALESCE((
                    SELECT value_text
                    FROM attributes
                    WHERE attributes.capture_id = nodes.capture_id
                      AND attributes.node_id = nodes.node_id
                      AND attributes.name = 'AXTitle'
                ), nodes.title, ''),
                COALESCE((
                    SELECT value_text
                    FROM attributes
                    WHERE attributes.capture_id = nodes.capture_id
                      AND attributes.node_id = nodes.node_id
                      AND attributes.name = 'AXDescription'
                ), nodes.description, ''),
                COALESCE((
                    SELECT value_text
                    FROM attributes
                    WHERE attributes.capture_id = nodes.capture_id
                      AND attributes.node_id = nodes.node_id
                      AND attributes.name = 'AXDOMClassList'
                ), '')
            FROM nodes
            WHERE nodes.capture_id = ?
              AND nodes.parent_node_id = ?
              AND nodes.child_index BETWEEN ? AND ?
            ORDER BY nodes.child_index
            """,
            [
                captureID,
                parentNodeID,
                String(fromChildIndex),
                String(throughChildIndex),
            ]
        )
        return rows.compactMap { row in
            guard row.count >= 5,
                  let rawChildIndex = row[0],
                  let childIndex = Int(rawChildIndex),
                  let role = row[1] else {
                return nil
            }
            return CapturedTranscriptSibling(
                childIndex: childIndex,
                role: role,
                title: row[2] ?? "",
                description: row[3] ?? "",
                domClasses: capturedDOMClassSet(row[4] ?? "")
            )
        }
    }

    private static func isCapturedInlineCodeCommentSummary(
        childIndex: Int,
        advertisedCount: Int,
        siblings: [CapturedTranscriptSibling]
    ) -> Bool {
        guard let summaryIndex = siblings.firstIndex(where: {
            $0.childIndex == childIndex
        }), summaryIndex > siblings.startIndex else {
            return false
        }
        let icon = siblings[summaryIndex - 1]
        guard icon.childIndex == childIndex - 1,
              icon.role == "AXImage",
              icon.domClasses == ["size-5"] else {
            return false
        }

        let viewButtonClasses: Set<String> = [
            "text-size-chat",
            "flex",
            "h-9",
            "w-full",
            "cursor-interaction",
            "items-center",
            "text-left",
            "hover:bg-token-list-hover-background/30",
            "focus-visible:ring-1",
            "focus-visible:ring-token-focus-border",
            "focus-visible:outline-none",
            "focus-visible:ring-inset",
        ]
        let moreButtonClasses: Set<String> = viewButtonClasses
            .union([
                "px-4",
                "py-2",
                "text-token-text-primary",
            ])

        var visibleCommentCount = 0
        var hiddenCommentCount = 0
        var expectedChildIndex = childIndex + 1
        for sibling in siblings[(summaryIndex + 1)...] {
            guard sibling.childIndex == expectedChildIndex,
                  sibling.role == "AXButton" else {
                break
            }
            if sibling.domClasses == viewButtonClasses,
               sibling.description.hasPrefix("View ") {
                visibleCommentCount += 1
                expectedChildIndex += 1
                continue
            }
            if sibling.domClasses == moreButtonClasses,
               let moreCount = inlineCodeCommentCount(
                   inMoreButtonTitle: sibling.title
               ) {
                hiddenCommentCount = moreCount
            }
            break
        }

        return visibleCommentCount > 0 &&
            visibleCommentCount + hiddenCommentCount ==
                advertisedCount
    }

    private static func inlineCodeCommentCount(
        inSummary text: String
    ) -> Int? {
        let parts = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
        guard parts.count == 2,
              let count = Int(parts[0]),
              count > 0 else {
            return nil
        }
        let noun = count == 1 ? "comment" : "comments"
        return parts[1] == noun ? count : nil
    }

    private static func inlineCodeCommentCount(
        inMoreButtonTitle text: String
    ) -> Int? {
        let parts = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
        guard parts.count == 4,
              parts[0] == "show",
              let count = Int(parts[1]),
              count > 0,
              parts[2] == "more" else {
            return nil
        }
        let noun = count == 1 ? "comment" : "comments"
        return parts[3] == noun ? count : nil
    }

    private static func capturedDOMClassSet(
        _ serializedClasses: String
    ) -> Set<String> {
        Set(capturedDOMClassList(serializedClasses))
    }

    private static func capturedDOMClassList(
        _ serializedClasses: String
    ) -> [String] {
        serializedClasses
            .split(separator: ",")
            .map {
                $0.trimmingCharacters(
                    in: CharacterSet(charactersIn: " []\n\t")
                )
                .lowercased()
            }
            .filter { !$0.isEmpty }
    }

    static func inspectCapturedInlineCodeCommentsScenario(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> String {
        try requireUnifiedCodexIdentity(archive.identity)
        let matchCount =
            try capturedInlineCodeCommentSummaryMatchCount(
                archive: archive,
                captureID: captureID
            )
        try requireOneCapturedMatch(
            matchCount,
            captureID: captureID,
            scenarioID: inlineCodeCommentsScenarioID,
            evidence:
                "exact top-level size-5 icon, counted comment "
                + "summary, visible View rows, and optional counted "
                + "Show more row"
        )
        return "\(inlineCodeCommentsScenarioID): exact capture proof passed"
    }

    static func inspectCapturedMarkdownTableScenario(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> String {
        try requireUnifiedCodexIdentity(archive.identity)
        let matchCount = try capturedMarkdownTableMatchCount(
            archive: archive,
            captureID: captureID
        )
        try requireOneCapturedMatch(
            matchCount,
            captureID: captureID,
            scenarioID: markdownTableScenarioID,
            evidence:
                "semantic row-major grid with exact coordinates and "
                + "duplicate references inside the Codex transcript"
        )
        return "\(markdownTableScenarioID): semantic capture proof passed"
    }

    static func inspectCapturedAnnotationAuthoringScenario(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> String {
        try requireUnifiedCodexIdentity(archive.identity)
        let rows = try archive.database.rows(
            """
            SELECT scenario_id, status
            FROM captures
            WHERE id = ?
            """,
            [captureID]
        )
        guard rows.count == 1, rows[0].count >= 2,
              let scenarioID = rows[0][0], let status = rows[0][1] else {
            throw AXProbeToolError(
                "archive has no exact capture \(captureID)",
                exitCode: 2
            )
        }
        guard scenarioID == emptyAnnotationAuthoringScenarioID
                || scenarioID == editEmptyAnnotationAuthoringScenarioID
                || scenarioID == absentAnnotationAuthoringScenarioID
                || annotationAuthoringScenario(id: scenarioID) != nil else {
            throw AXProbeToolError(
                "capture \(captureID) is not a catalogued annotation-authoring "
                    + "scenario",
                exitCode: 2
            )
        }
        guard status == "complete" else {
            throw AXProbeToolError(
                "capture \(captureID) is not complete (status=\(status))"
            )
        }
        try validateCapturedAnnotationAuthoringScenario(
            archive: archive,
            captureID: captureID,
            scenarioID: scenarioID
        )
        return "\(scenarioID): exact capture proof passed"
    }

    static func markCaptureValidationFailure(
        archive: AXProbeArchive,
        captureID: String,
        error: Error
    ) throws {
        let reason: String
        if let toolError = error as? AXProbeToolError {
            reason = "scenarioValidationFailed: \(toolError.message)"
        } else {
            reason = "scenarioValidationFailed: \(error.localizedDescription)"
        }
        try archive.database.run(
            """
            UPDATE captures
            SET status = 'incomplete', incomplete_reason = ?
            WHERE id = ?
            """,
            [reason, captureID]
        )
    }

    private static func validateCapturedAnnotationAuthoringScenario(
        archive: AXProbeArchive,
        captureID: String,
        scenarioID: String
    ) throws {
        let composerRows = try capturedComposerRows(
            archive: archive,
            captureID: captureID
        )
        try requireOneCapturedMatch(
            composerRows.filter(capturedEmptyComposerRowMatches).count,
            captureID: captureID,
            scenarioID: scenarioID,
            evidence: "exact-empty main Codex composer"
        )
        let wrappers = try capturedAnnotationAuthoringWrappers(
            archive: archive,
            captureID: captureID
        )
        let focusedNoteEditorCount = try capturedFocusedNoteEditorCount(
            archive: archive,
            captureID: captureID
        )
        let pendingAttachmentRemovalCount =
            try capturedPendingAnnotationAttachmentRemovalCount(
                archive: archive,
                captureID: captureID
            )

        if scenarioID == absentAnnotationAuthoringScenarioID {
            guard wrappers.isEmpty,
                  focusedNoteEditorCount == 0,
                  pendingAttachmentRemovalCount == 0 else {
                throw AXProbeToolError(
                    "capture \(captureID) does not prove authoring absent: "
                        + "wrapper/Note editor/pending attachment counts are "
                        + "\(wrappers.count)/\(focusedNoteEditorCount)/"
                        + "\(pendingAttachmentRemovalCount)"
                )
            }
            return
        }

        guard wrappers.count == 1, let wrapper = wrappers.first else {
            throw AXProbeToolError(
                "capture \(captureID) does not prove exactly one authoring "
                    + "legacy wrapper or semantic landmark form"
            )
        }
        guard pendingAttachmentRemovalCount == 1 else {
            throw AXProbeToolError(
                "capture \(captureID) does not prove exactly one pending "
                    + "annotation attachment removal control"
            )
        }
        let formNodeIDs = try capturedLandmarkFormNodeIDs(
            archive: archive,
            captureID: captureID,
            rootNodeID: wrapper.nodeID
        )
        let controlsRootNodeID: String
        if wrapper.controlsRootIsWrapper {
            guard formNodeIDs == [wrapper.nodeID] else {
                throw AXProbeToolError(
                    "capture \(captureID) does not prove the semantic authoring "
                        + "form as the exact controls root"
                )
            }
            controlsRootNodeID = wrapper.nodeID
        } else {
            guard formNodeIDs.count == 1,
                  let formNodeID = formNodeIDs.first else {
                throw AXProbeToolError(
                    "capture \(captureID) does not prove exactly one "
                        + "AXLandmarkForm inside the legacy annotation wrapper"
                )
            }
            controlsRootNodeID = formNodeID
        }
        let controls = try capturedAuthoringControls(
            archive: archive,
            captureID: captureID,
            formNodeID: controlsRootNodeID
        )
        let controlMode: CapturedAnnotationAuthoringControlMode
        if scenarioID == editEmptyAnnotationAuthoringScenarioID {
            controlMode = .editEmpty
        } else if annotationAuthoringScenario(id: scenarioID) != nil {
            controlMode = .createDraft
        } else {
            controlMode = .createEmpty
        }
        guard capturedAuthoringControlsAreValid(
            controls,
            mode: controlMode
        ) else {
            throw AXProbeToolError(
                "capture \(captureID) does not prove the exact catalogued "
                    + "authoring control mode"
            )
        }
        let editorRows = try capturedAnnotationAuthoringEditorRows(
            archive: archive,
            captureID: captureID,
            wrapperNodeID: wrapper.nodeID
        )
        let scenario = annotationAuthoringScenario(id: scenarioID)
        let matchingEditors = editorRows.filter {
            capturedAnnotationAuthoringEditorRowMatches(
                $0,
                scenario: scenario
            )
        }
        try requireOneCapturedMatch(
            matchingEditors.count,
            captureID: captureID,
            scenarioID: scenarioID,
            evidence:
                scenario == nil
                    ? "focused Note editor with exact visual placeholder"
                    : "focused Note editor with exact catalogued multiline "
                        + "AXValue and selection"
        )
        let geometryRows = try capturedAnnotationAuthoringGeometryRows(
            archive: archive,
            captureID: captureID
        )
        try requireOneCapturedMatch(
            geometryRows.filter {
                capturedAnnotationAuthoringGeometryRowMatches(
                    $0,
                    scenarioID: scenarioID
                )
            }.count,
            captureID: captureID,
            scenarioID: scenarioID,
            evidence: "focused Note editor frame plus exact "
                + "AXBoundsForTextMarkerRange geometry"
        )
    }

    private static func capturedAnnotationAuthoringWrappers(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> [(
        nodeID: String,
        parentNodeID: String,
        controlsRootIsWrapper: Bool
    )] {
        let rows = try archive.database.rows(
            """
            WITH RECURSIVE focused_window_subtree(node_id) AS (
                SELECT node_id
                FROM windows
                WHERE capture_id = ? AND is_focused = 1
                UNION
                SELECT child.node_id
                FROM nodes child
                JOIN focused_window_subtree
                  ON child.parent_node_id = focused_window_subtree.node_id
                WHERE child.capture_id = ?
            )
            SELECT
                wrapper.node_id,
                wrapper.parent_node_id,
                classes.value_text,
                wrapper.subrole
            FROM focused_window_subtree
            JOIN nodes wrapper
              ON wrapper.capture_id = ?
             AND wrapper.node_id = focused_window_subtree.node_id
            LEFT JOIN attributes classes
              ON classes.capture_id = wrapper.capture_id
             AND classes.node_id = wrapper.node_id
             AND classes.name = 'AXDOMClassList'
            WHERE wrapper.role = 'AXGroup'
              AND (
                wrapper.subrole = 'AXLandmarkForm'
                OR classes.value_text = ?
              )
            ORDER BY wrapper.node_id
            """,
            [
                captureID,
                captureID,
                captureID,
                annotationAuthoringWrapperDOMClasses,
            ]
        )
        return rows.compactMap { row in
            guard row.count >= 4, let nodeID = row[0],
                  let parentNodeID = row[1] else {
                return nil
            }
            let subrole = row[3] ?? ""
            if subrole == "AXLandmarkForm" {
                return (nodeID, parentNodeID, true)
            }
            return (nodeID, parentNodeID, false)
        }
    }

    private static func capturedFocusedNoteEditorCount(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> Int {
        try capturedScalarCount(
            archive: archive,
            sql: """
                WITH RECURSIVE focused_window_subtree(node_id) AS (
                    SELECT node_id
                    FROM windows
                    WHERE capture_id = ? AND is_focused = 1
                    UNION
                    SELECT child.node_id
                    FROM nodes child
                    JOIN focused_window_subtree
                      ON child.parent_node_id = focused_window_subtree.node_id
                    WHERE child.capture_id = ?
                )
                SELECT COUNT(*)
                FROM focused_window_subtree
                JOIN nodes editor
                  ON editor.capture_id = ?
                 AND editor.node_id = focused_window_subtree.node_id
                JOIN attributes classes
                  ON classes.capture_id = editor.capture_id
                 AND classes.node_id = editor.node_id
                 AND classes.name = 'AXDOMClassList'
                WHERE editor.role = 'AXTextArea'
                  AND editor.description = ?
                  AND classes.value_text LIKE '%ProseMirror%'
                """,
            arguments: [
                captureID,
                captureID,
                captureID,
                annotationAuthoringEditorDescription,
            ]
        )
    }

    private static func capturedPendingAnnotationAttachmentRemovalCount(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> Int {
        try capturedScalarCount(
            archive: archive,
            sql: """
                SELECT COUNT(*)
                FROM nodes removal
                JOIN attributes enabled
                  ON enabled.capture_id = removal.capture_id
                 AND enabled.node_id = removal.node_id
                 AND enabled.name = 'AXEnabled'
                 AND enabled.value_text = '1'
                JOIN nodes attachment
                  ON attachment.capture_id = removal.capture_id
                 AND attachment.node_id = removal.parent_node_id
                 AND attachment.role = 'AXPopUpButton'
                WHERE removal.capture_id = ?
                  AND removal.role = 'AXButton'
                  AND removal.description = 'Remove annotations attachment'
                  AND (
                    attachment.title GLOB '[1-9]* annotation Remove annotations attachment'
                    OR attachment.title GLOB '[1-9]* annotations Remove annotations attachment'
                  )
                  AND EXISTS (
                    SELECT 1
                    FROM actions
                    WHERE capture_id = removal.capture_id
                      AND node_id = removal.node_id
                      AND name = 'AXPress'
                  )
                """,
            arguments: [captureID]
        )
    }

    private static func capturedLandmarkFormNodeIDs(
        archive: AXProbeArchive,
        captureID: String,
        rootNodeID: String
    ) throws -> [String] {
        let rows = try archive.database.rows(
            """
            WITH RECURSIVE subtree(node_id) AS (
                VALUES (?)
                UNION
                SELECT child.node_id
                FROM nodes child
                JOIN subtree ON child.parent_node_id = subtree.node_id
                WHERE child.capture_id = ?
            )
            SELECT form.node_id
            FROM subtree
            JOIN nodes form
              ON form.capture_id = ?
             AND form.node_id = subtree.node_id
            WHERE form.role = 'AXGroup'
              AND form.subrole = 'AXLandmarkForm'
            ORDER BY form.node_id
            """,
            [rootNodeID, captureID, captureID]
        )
        return rows.compactMap { $0.first ?? nil }
    }

    private static func capturedAuthoringControls(
        archive: AXProbeArchive,
        captureID: String,
        formNodeID: String
    ) throws -> [[String?]] {
        try archive.database.rows(
            """
            WITH RECURSIVE subtree(node_id) AS (
                VALUES (?)
                UNION
                SELECT child.node_id
                FROM nodes child
                JOIN subtree ON child.parent_node_id = subtree.node_id
                WHERE child.capture_id = ?
            )
            SELECT
                control.title,
                control.description,
                enabled.value_text,
                CASE WHEN EXISTS (
                    SELECT 1
                    FROM actions
                    WHERE capture_id = control.capture_id
                      AND node_id = control.node_id
                      AND name = 'AXPress'
                ) THEN '1' ELSE '0' END
            FROM subtree
            JOIN nodes control
              ON control.capture_id = ?
             AND control.node_id = subtree.node_id
            LEFT JOIN attributes enabled
              ON enabled.capture_id = control.capture_id
             AND enabled.node_id = control.node_id
             AND enabled.name = 'AXEnabled'
            WHERE control.role = 'AXButton'
            ORDER BY control.child_index, control.node_id
            """,
            [formNodeID, captureID, captureID]
        )
    }

    private static func capturedAuthoringControlsAreValid(
        _ rows: [[String?]],
        mode: CapturedAnnotationAuthoringControlMode
    ) -> Bool {
        let facts = rows.compactMap { row -> String? in
            guard row.count >= 4, let title = row[0],
                  let description = row[1], let enabled = row[2],
                  row[3] == "1" else {
                return nil
            }
            return "\(title)|\(description)|\(enabled)"
        }
        guard facts.count == rows.count,
              Set(facts).count == facts.count else {
            return false
        }
        let expected: Set<String>
        switch mode {
        case .createEmpty:
            expected = Set(["|Dictate|1"])
        case .createDraft:
            let observed = Set(facts)
            return observed == Set(["|Comment|1"])
                || observed == Set([
                    "|Dictate|1",
                    "|Comment|1",
                ])
        case .editEmpty:
            expected = Set([
                "|Delete|1",
                "|Dictate|1",
                "Cancel||1",
                "Save||0",
            ])
        }
        return Set(facts) == expected
    }

    private static func capturedAnnotationAuthoringEditorRows(
        archive: AXProbeArchive,
        captureID: String,
        wrapperNodeID: String
    ) throws -> [[String?]] {
        try archive.database.rows(
            """
            WITH RECURSIVE
            wrapper_subtree(node_id) AS (
                VALUES (?)
                UNION
                SELECT child.node_id
                FROM nodes child
                JOIN wrapper_subtree
                  ON child.parent_node_id = wrapper_subtree.node_id
                WHERE child.capture_id = ?
            ),
            editor_subtree(editor_node_id, node_id) AS (
                SELECT editor.node_id, editor.node_id
                FROM wrapper_subtree
                JOIN nodes editor
                  ON editor.capture_id = ?
                 AND editor.node_id = wrapper_subtree.node_id
                WHERE editor.role = 'AXTextArea'
                  AND editor.description = ?
                UNION
                SELECT editor_subtree.editor_node_id, child.node_id
                FROM nodes child
                JOIN editor_subtree
                  ON child.parent_node_id = editor_subtree.node_id
                WHERE child.capture_id = ?
            )
            SELECT
                text.observed_text,
                text.selected_range_location,
                text.selected_range_length,
                classes.value_text,
                (
                    SELECT COUNT(*)
                    FROM edges direct_child
                    JOIN attributes child_classes
                      ON child_classes.capture_id = direct_child.capture_id
                     AND child_classes.node_id = direct_child.child_node_id
                     AND child_classes.name = 'AXDOMClassList'
                    WHERE direct_child.capture_id = editor.capture_id
                      AND direct_child.parent_node_id = editor.node_id
                      AND direct_child.source_attribute = 'AXChildren'
                      AND child_classes.value_text = '[placeholder]'
                ),
                (
                    SELECT COUNT(*)
                    FROM editor_subtree placeholder_subtree
                    JOIN nodes placeholder_text
                      ON placeholder_text.capture_id = editor.capture_id
                     AND placeholder_text.node_id = placeholder_subtree.node_id
                    WHERE placeholder_subtree.editor_node_id = editor.node_id
                      AND placeholder_text.role = 'AXStaticText'
                      AND placeholder_text.value_text = ?
                ),
                CASE WHEN capture.focused_node_id = editor.node_id
                    AND focused.value_text = '1'
                    THEN '1' ELSE '0' END
            FROM wrapper_subtree
            JOIN nodes editor
              ON editor.capture_id = ?
             AND editor.node_id = wrapper_subtree.node_id
            JOIN text_surfaces text
              ON text.capture_id = editor.capture_id
             AND text.node_id = editor.node_id
            JOIN attributes classes
              ON classes.capture_id = editor.capture_id
             AND classes.node_id = editor.node_id
             AND classes.name = 'AXDOMClassList'
            JOIN attributes focused
              ON focused.capture_id = editor.capture_id
             AND focused.node_id = editor.node_id
             AND focused.name = 'AXFocused'
            JOIN captures capture
              ON capture.id = editor.capture_id
            WHERE editor.role = 'AXTextArea'
              AND editor.description = ?
            """,
            [
                wrapperNodeID,
                captureID,
                captureID,
                annotationAuthoringEditorDescription,
                captureID,
                annotationAuthoringPlaceholder,
                captureID,
                annotationAuthoringEditorDescription,
            ]
        )
    }

    private static func capturedAnnotationAuthoringEditorRowMatches(
        _ row: [String?],
        scenario: AnnotationAuthoringScenario?
    ) -> Bool {
        guard row.count >= 7, let value = row[0],
              let location = Int(row[1] ?? ""),
              let length = Int(row[2] ?? ""),
              row[3] == "[ProseMirror, ProseMirror-focused]",
              let placeholderRootCount = Int(row[4] ?? ""),
              let placeholderTextCount = Int(row[5] ?? ""),
              row[6] == "1" else {
            return false
        }
        let selectedRange = CFRange(location: location, length: length)
        guard let scenario else {
            return isProvenEmptyAnnotationAuthoringEditor(
                value: value,
                selectedRange: selectedRange,
                hasVisualPlaceholder:
                    placeholderRootCount == 1
                        && placeholderTextCount == 1
            )
        }
        guard placeholderRootCount == 0, placeholderTextCount == 0,
              let prefixOffset = controlledDraftPrefixOffset(
                observedValue: value,
                expectedDraft: scenario.draft
              ), let expectedSelection = try? adjustedSelection(
                scenario: scenario,
                prefixOffset: prefixOffset
              ) else {
            return false
        }
        return rangesEqual(selectedRange, expectedSelection)
    }

    private static func capturedAnnotationAuthoringGeometryRows(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> [[String?]] {
        try archive.database.rows(
            """
            SELECT
                editor.frame_x,
                editor.frame_y,
                editor.frame_width,
                editor.frame_height,
                text.selected_range_location,
                text.selected_range_length,
                geometry.range_location,
                geometry.range_length,
                geometry.marker_index,
                geometry.x,
                geometry.y,
                geometry.width,
                geometry.height,
                geometry.status
            FROM captures capture
            JOIN nodes editor
              ON editor.capture_id = capture.id
             AND editor.node_id = capture.focused_node_id
            JOIN text_surfaces text
              ON text.capture_id = editor.capture_id
             AND text.node_id = editor.node_id
            JOIN caret_geometry geometry
              ON geometry.capture_id = editor.capture_id
             AND geometry.node_id = editor.node_id
             AND geometry.source = 'AXBoundsForTextMarkerRange'
            WHERE capture.id = ?
              AND editor.role = 'AXTextArea'
              AND editor.description = ?
            """,
            [captureID, annotationAuthoringEditorDescription]
        )
    }

    private static func capturedAnnotationAuthoringGeometryRowMatches(
        _ row: [String?],
        scenarioID: String
    ) -> Bool {
        guard row.count >= 14,
              let frameX = Double(row[0] ?? ""),
              let frameY = Double(row[1] ?? ""),
              let frameWidth = Double(row[2] ?? ""),
              let frameHeight = Double(row[3] ?? ""),
              let selectedLocation = Int(row[4] ?? ""),
              let selectedLength = Int(row[5] ?? ""),
              let geometryLocation = Int(row[6] ?? ""),
              let geometryLength = Int(row[7] ?? ""),
              let markerIndex = Int(row[8] ?? ""),
              let geometryX = Double(row[9] ?? ""),
              let geometryY = Double(row[10] ?? ""),
              let geometryWidth = Double(row[11] ?? ""),
              let geometryHeight = Double(row[12] ?? ""),
              row[13] == "available" else {
            return false
        }
        let scalars = [
            frameX, frameY, frameWidth, frameHeight,
            geometryX, geometryY, geometryWidth, geometryHeight,
        ]
        guard scalars.allSatisfy(\.isFinite),
              frameWidth > 0,
              frameHeight > 0,
              geometryWidth >= 0,
              geometryHeight > 0,
              selectedLocation >= 0,
              selectedLength >= 0,
              geometryLocation == selectedLocation,
              geometryLength == selectedLength,
              markerIndex == selectedLocation else {
            return false
        }

        let frame = CGRect(
            x: frameX,
            y: frameY,
            width: frameWidth,
            height: frameHeight
        )
        let geometry = CGRect(
            x: geometryX,
            y: geometryY,
            width: geometryWidth,
            height: geometryHeight
        )
        let tolerance = min(frame.height, geometry.height * 2)
        let expandedFrame = frame.insetBy(dx: -tolerance, dy: -tolerance)
        let overlapsVertically = geometry.maxY >= expandedFrame.minY
            && geometry.minY <= expandedFrame.maxY
        let liesHorizontally = geometry.minX >= expandedFrame.minX
            && geometry.maxX <= expandedFrame.maxX
        guard overlapsVertically, liesHorizontally else {
            return false
        }

        switch scenarioID {
        case emptyAnnotationAuthoringScenarioID,
             editEmptyAnnotationAuthoringScenarioID:
            let equalityTolerance = 0.5
            return selectedLocation == 0
                && selectedLength == 0
                && abs(geometry.minX - frame.minX) <= equalityTolerance
                && abs(geometry.minY - frame.minY) <= equalityTolerance
                && abs(geometry.width - frame.width) <= equalityTolerance
                && abs(geometry.height - frame.height) <= equalityTolerance
        case multilineAnnotationAuthoringScenarioID,
             codeCommentAnnotationAuthoringScenarioID,
             midCaretAnnotationAuthoringScenarioID:
            return selectedLength == 0
                && geometry.width == 0
                && geometry.minX < frame.maxX
        case replacementAnnotationAuthoringScenarioID:
            return selectedLength > 0
                && geometry.width > 0
        default:
            return false
        }
    }

    private static func capturedScalarCount(
        archive: AXProbeArchive,
        sql: String,
        arguments: [String]
    ) throws -> Int {
        let rows = try archive.database.rows(sql, arguments)
        guard let row = rows.first, let value = row.first ?? nil else {
            return 0
        }
        return Int(value) ?? 0
    }

    private static func capturedComposerRows(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> [[String?]] {
        try archive.database.rows(
            """
            SELECT
                t.observed_text,
                t.selected_range_location,
                t.selected_range_length,
                (
                    SELECT COUNT(*)
                    FROM edges direct_children
                    WHERE direct_children.capture_id = t.capture_id
                      AND direct_children.parent_node_id = t.node_id
                      AND direct_children.source_attribute = 'AXChildren'
                ),
                (
                    SELECT COUNT(*)
                    FROM edges e
                    JOIN attributes placeholder_classes
                      ON placeholder_classes.capture_id = e.capture_id
                     AND placeholder_classes.node_id = e.child_node_id
                     AND placeholder_classes.name = 'AXDOMClassList'
                    WHERE e.capture_id = t.capture_id
                      AND e.parent_node_id = t.node_id
                      AND e.source_attribute = 'AXChildren'
                      AND placeholder_classes.value_text = '[placeholder]'
                )
            FROM text_surfaces t
            JOIN nodes n
              ON n.capture_id = t.capture_id
             AND n.node_id = t.node_id
            JOIN attributes a
              ON a.capture_id = n.capture_id
             AND a.node_id = n.node_id
             AND a.name = 'AXDOMClassList'
            WHERE t.capture_id = ?
              AND n.role = 'AXTextArea'
              AND a.value_text LIKE '%ProseMirror%'
            """,
            [captureID]
        )
    }

    private static func capturedAnnotationControls(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> [(nodeID: String, title: String, expandedValue: String)] {
        let rows = try archive.database.rows(
            """
            WITH RECURSIVE
            requested_capture(capture_id) AS (VALUES (?)),
            focused_window_subtree(node_id) AS (
                SELECT windows.node_id
                FROM windows
                JOIN requested_capture
                  ON requested_capture.capture_id = windows.capture_id
                WHERE windows.is_focused = 1
                UNION
                SELECT child.node_id
                FROM nodes child
                JOIN focused_window_subtree
                  ON focused_window_subtree.node_id = child.parent_node_id
                JOIN requested_capture
                  ON requested_capture.capture_id = child.capture_id
            )
            SELECT control.node_id, control.title, expanded.value_text
            FROM focused_window_subtree
            JOIN nodes control
              ON control.node_id = focused_window_subtree.node_id
            JOIN requested_capture
              ON requested_capture.capture_id = control.capture_id
            JOIN attributes expanded
              ON expanded.capture_id = control.capture_id
             AND expanded.node_id = control.node_id
             AND expanded.name = 'AXExpanded'
            JOIN attributes has_popup
              ON has_popup.capture_id = control.capture_id
             AND has_popup.node_id = control.node_id
             AND has_popup.name = 'AXHasPopup'
             AND has_popup.value_text = '1'
            JOIN attributes popup_value
              ON popup_value.capture_id = control.capture_id
             AND popup_value.node_id = control.node_id
             AND popup_value.name = 'AXPopupValue'
             AND popup_value.value_text = 'dialog'
            WHERE control.role = 'AXPopUpButton'
              AND (
                SELECT COUNT(*)
                FROM windows focused_windows
                JOIN requested_capture focused_capture
                  ON focused_capture.capture_id = focused_windows.capture_id
                WHERE focused_windows.is_focused = 1
              ) = 1
            """,
            [captureID]
        )
        return rows.compactMap { row in
            guard row.count >= 3,
                  let nodeID = row[0],
                  let title = row[1],
                  let expandedValue = row[2] else {
                return nil
            }
            return (nodeID, title, expandedValue)
        }
    }

    private static func capturedLinkedAnnotationDialogs(
        archive: AXProbeArchive,
        captureID: String,
        controlNodeID: String
    ) throws -> [String] {
        let rows = try archive.database.rows(
            """
            WITH RECURSIVE
            requested_capture(capture_id) AS (VALUES (?)),
            focused_window_subtree(node_id) AS (
                SELECT windows.node_id
                FROM windows
                JOIN requested_capture
                  ON requested_capture.capture_id = windows.capture_id
                WHERE windows.is_focused = 1
                UNION
                SELECT child.node_id
                FROM nodes child
                JOIN focused_window_subtree
                  ON focused_window_subtree.node_id = child.parent_node_id
                JOIN requested_capture
                  ON requested_capture.capture_id = child.capture_id
            )
            SELECT dialog.node_id
            FROM edges linked
            JOIN requested_capture
              ON requested_capture.capture_id = linked.capture_id
            JOIN focused_window_subtree
              ON focused_window_subtree.node_id = linked.child_node_id
            JOIN nodes dialog
              ON dialog.capture_id = linked.capture_id
             AND dialog.node_id = linked.child_node_id
             AND dialog.role = 'AXGroup'
             AND dialog.subrole = 'AXApplicationDialog'
            WHERE linked.parent_node_id = ?
              AND linked.source_attribute = 'AXLinkedUIElements'
            ORDER BY dialog.node_id
            """,
            [captureID, controlNodeID]
        )
        return rows.compactMap { $0.first ?? nil }
    }

    private static func capturedResponseAnnotationWrapperCount(
        archive: AXProbeArchive,
        captureID: String,
        dialogNodeID: String
    ) throws -> Int {
        let rows = try archive.database.rows(
            """
            WITH RECURSIVE dialog_subtree(node_id) AS (
                VALUES (?)
                UNION
                SELECT child.node_id
                FROM nodes child
                JOIN dialog_subtree
                  ON dialog_subtree.node_id = child.parent_node_id
                WHERE child.capture_id = ?
            )
            SELECT COUNT(*)
            FROM dialog_subtree
            JOIN nodes wrapper
              ON wrapper.capture_id = ?
             AND wrapper.node_id = dialog_subtree.node_id
            JOIN attributes wrapper_classes
              ON wrapper_classes.capture_id = wrapper.capture_id
             AND wrapper_classes.node_id = wrapper.node_id
             AND wrapper_classes.name = 'AXDOMClassList'
            WHERE wrapper.role = 'AXGroup'
              AND (
                wrapper_classes.value_text = '[group/response-annotation]'
                OR wrapper_classes.value_text LIKE '[group/response-annotation, %'
                OR wrapper_classes.value_text LIKE '%, group/response-annotation, %'
                OR wrapper_classes.value_text LIKE '%, group/response-annotation]'
              )
            """,
            [dialogNodeID, captureID, captureID]
        )
        guard let row = rows.first,
              !row.isEmpty,
              let countText = row[0] else {
            return 0
        }
        return Int(countText) ?? 0
    }

    private static func capturedResponseAnnotationContentRows(
        archive: AXProbeArchive,
        captureID: String,
        dialogNodeID: String
    ) throws -> [[String?]] {
        try archive.database.rows(
            """
            WITH RECURSIVE dialog_subtree(node_id) AS (
                VALUES (?)
                UNION
                SELECT child.node_id
                FROM nodes child
                JOIN dialog_subtree
                  ON dialog_subtree.node_id = child.parent_node_id
                WHERE child.capture_id = ?
            )
            SELECT
                wrapper.child_index,
                marker.value_text,
                selected_label.value_text,
                selected_text.value_text,
                comment_label.value_text,
                comment_text.value_text
            FROM dialog_subtree
            JOIN nodes wrapper
              ON wrapper.capture_id = ?
             AND wrapper.node_id = dialog_subtree.node_id
            JOIN attributes wrapper_classes
              ON wrapper_classes.capture_id = wrapper.capture_id
             AND wrapper_classes.node_id = wrapper.node_id
             AND wrapper_classes.name = 'AXDOMClassList'
            JOIN nodes list
              ON list.capture_id = wrapper.capture_id
             AND list.node_id = wrapper.parent_node_id
             AND list.role = 'AXList'
            JOIN edges marker_edge
              ON marker_edge.capture_id = wrapper.capture_id
             AND marker_edge.parent_node_id = wrapper.node_id
             AND marker_edge.child_index = 0
             AND marker_edge.source_attribute = 'AXChildren'
            JOIN nodes marker
              ON marker.capture_id = wrapper.capture_id
             AND marker.node_id = marker_edge.child_node_id
             AND marker.role = 'AXStaticText'
            JOIN edges selected_label_container_edge
              ON selected_label_container_edge.capture_id = wrapper.capture_id
             AND selected_label_container_edge.parent_node_id = wrapper.node_id
             AND selected_label_container_edge.child_index = 1
             AND selected_label_container_edge.source_attribute = 'AXChildren'
            JOIN nodes selected_label_container
              ON selected_label_container.capture_id = wrapper.capture_id
             AND selected_label_container.node_id =
                    selected_label_container_edge.child_node_id
             AND selected_label_container.role = 'AXGroup'
            JOIN edges selected_label_edge
              ON selected_label_edge.capture_id = wrapper.capture_id
             AND selected_label_edge.parent_node_id =
                    selected_label_container.node_id
             AND selected_label_edge.child_index = 0
             AND selected_label_edge.source_attribute = 'AXChildren'
            JOIN nodes selected_label
              ON selected_label.capture_id = wrapper.capture_id
             AND selected_label.node_id = selected_label_edge.child_node_id
             AND selected_label.role = 'AXStaticText'
            JOIN edges selected_text_container_edge
              ON selected_text_container_edge.capture_id = wrapper.capture_id
             AND selected_text_container_edge.parent_node_id = wrapper.node_id
             AND selected_text_container_edge.child_index = 2
             AND selected_text_container_edge.source_attribute = 'AXChildren'
            JOIN nodes selected_text_container
              ON selected_text_container.capture_id = wrapper.capture_id
             AND selected_text_container.node_id =
                    selected_text_container_edge.child_node_id
             AND selected_text_container.role = 'AXGroup'
            JOIN edges selected_text_edge
              ON selected_text_edge.capture_id = wrapper.capture_id
             AND selected_text_edge.parent_node_id =
                    selected_text_container.node_id
             AND selected_text_edge.child_index = 0
             AND selected_text_edge.source_attribute = 'AXChildren'
            JOIN nodes selected_text
              ON selected_text.capture_id = wrapper.capture_id
             AND selected_text.node_id = selected_text_edge.child_node_id
             AND selected_text.role = 'AXStaticText'
            JOIN edges comment_label_container_edge
              ON comment_label_container_edge.capture_id = wrapper.capture_id
             AND comment_label_container_edge.parent_node_id = wrapper.node_id
             AND comment_label_container_edge.child_index = 3
             AND comment_label_container_edge.source_attribute = 'AXChildren'
            JOIN nodes comment_label_container
              ON comment_label_container.capture_id = wrapper.capture_id
             AND comment_label_container.node_id =
                    comment_label_container_edge.child_node_id
             AND comment_label_container.role = 'AXGroup'
            JOIN edges comment_label_edge
              ON comment_label_edge.capture_id = wrapper.capture_id
             AND comment_label_edge.parent_node_id =
                    comment_label_container.node_id
             AND comment_label_edge.child_index = 0
             AND comment_label_edge.source_attribute = 'AXChildren'
            JOIN nodes comment_label
              ON comment_label.capture_id = wrapper.capture_id
             AND comment_label.node_id = comment_label_edge.child_node_id
             AND comment_label.role = 'AXStaticText'
            JOIN edges comment_text_container_edge
              ON comment_text_container_edge.capture_id = wrapper.capture_id
             AND comment_text_container_edge.parent_node_id = wrapper.node_id
             AND comment_text_container_edge.child_index = 4
             AND comment_text_container_edge.source_attribute = 'AXChildren'
            JOIN nodes comment_text_container
              ON comment_text_container.capture_id = wrapper.capture_id
             AND comment_text_container.node_id =
                    comment_text_container_edge.child_node_id
             AND comment_text_container.role = 'AXGroup'
            JOIN edges comment_text_edge
              ON comment_text_edge.capture_id = wrapper.capture_id
             AND comment_text_edge.parent_node_id =
                    comment_text_container.node_id
             AND comment_text_edge.child_index = 0
             AND comment_text_edge.source_attribute = 'AXChildren'
            JOIN nodes comment_text
              ON comment_text.capture_id = wrapper.capture_id
             AND comment_text.node_id = comment_text_edge.child_node_id
             AND comment_text.role = 'AXStaticText'
            WHERE wrapper.capture_id = ?
              AND wrapper.role = 'AXGroup'
              AND (
                wrapper_classes.value_text = '[group/response-annotation]'
                OR wrapper_classes.value_text LIKE '[group/response-annotation, %'
                OR wrapper_classes.value_text LIKE '%, group/response-annotation, %'
                OR wrapper_classes.value_text LIKE '%, group/response-annotation]'
              )
              AND (
                SELECT COUNT(*)
                FROM edges direct_children
                WHERE direct_children.capture_id = wrapper.capture_id
                  AND direct_children.parent_node_id = wrapper.node_id
                  AND direct_children.source_attribute = 'AXChildren'
              ) = 5
              AND (
                SELECT COUNT(*)
                FROM edges field_children
                WHERE field_children.capture_id = wrapper.capture_id
                  AND field_children.parent_node_id IN (
                    selected_label_container.node_id,
                    selected_text_container.node_id,
                    comment_label_container.node_id,
                    comment_text_container.node_id
                  )
                  AND field_children.source_attribute = 'AXChildren'
              ) = 4
            ORDER BY wrapper.child_index
            """,
            [dialogNodeID, captureID, captureID, captureID]
        )
    }

    private static func expandedAnnotationRowsAreValid(
        _ rows: [[String?]],
        expectedCount: Int
    ) -> Bool {
        guard expectedCount > 0, rows.count == expectedCount else {
            return false
        }
        for (index, row) in rows.enumerated() {
            guard row.count >= 6,
                  Int(row[0] ?? "") == index,
                  row[1] == "\(index + 1).",
                  row[2] == "Selected text:",
                  let selectedText = row[3]?.trimmingCharacters(
                      in: .whitespacesAndNewlines
                  ), !selectedText.isEmpty,
                  row[4] == "User comment:",
                  let commentText = row[5]?.trimmingCharacters(
                      in: .whitespacesAndNewlines
                  ), !commentText.isEmpty else {
                return false
            }
        }
        return true
    }

    private static func matchingComposerRowCount(
        scenario: ComposerScenario,
        rows: [[String?]]
    ) throws -> Int {
        let expectedSelection = try scenario.selection(scenario.draft)
        return rows.filter { row in
            guard row.count >= 3,
                  let value = row[0],
                  let prefixOffset = controlledDraftPrefixOffset(
                    observedValue: value,
                    expectedDraft: scenario.draft
                  ),
                  let location = Int(row[1] ?? ""),
                  let length = Int(row[2] ?? "") else {
                return false
            }
            return location == expectedSelection.location + prefixOffset
                && length == expectedSelection.length
        }.count
    }

    private static func capturedEmptyComposerRowMatches(
        _ row: [String?]
    ) -> Bool {
        guard row.count >= 5,
              let value = row[0],
              let location = Int(row[1] ?? ""),
              let length = Int(row[2] ?? ""),
              let directChildCount = Int(row[3] ?? ""),
              let placeholderChildCount = Int(row[4] ?? "") else {
            return false
        }
        return isProvenEmptyComposer(
            value: value,
            selectedRange: CFRange(
                location: location,
                length: length
            ),
            hasEmptyPlaceholderDecoration:
                directChildCount == 1
                    && placeholderChildCount == 1
        )
    }

    private static func requireOneCapturedMatch(
        _ matchCount: Int,
        captureID: String,
        scenarioID: String,
        evidence: String
    ) throws {
        guard matchCount == 1 else {
            throw AXProbeToolError(
                "capture \(captureID) does not prove \(scenarioID): expected exactly one "
                    + "\(evidence), found \(matchCount)"
            )
        }
    }

}
