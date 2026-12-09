import Darwin
import Foundation

enum AXProbeSelfTest {
    static func run() throws {
        let originalHome = getenv("SPELLTYPE_AX_PROBE_HOME").map { String(cString: $0) }
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("spelltype-axprobe-self-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("SPELLTYPE_AX_PROBE_HOME", root.path, 1)
        defer {
            if let originalHome {
                setenv("SPELLTYPE_AX_PROBE_HOME", originalHome, 1)
            } else {
                unsetenv("SPELLTYPE_AX_PROBE_HOME")
            }
            try? FileManager.default.removeItem(at: root)
        }

        let identity = AXProbeFixture.slack.identityDefaults
        let archive = try AXProbeArchive.open(identity: identity, appName: AXProbeFixture.slack.appName)
        try archive.ensureScenarioPlan()
        try archive.seedFixture(.slack)
        let latest = try archive.requireLatestCapture(scenarioID: "slack.fixture")
        try assert(latest.status == "complete", "fixture capture should be complete")
        try assert(!latest.isExpired, "fixture capture should be fresh")

        let coverage = try archive.coverageRows(onlyMissing: false)
        try assert(coverage.contains { $0.scenarioID == "slack.channel.compose.empty" }, "Slack scenario plan should be seeded")
        try assert(coverage.contains { $0.scenarioID == "slack.fixture" && $0.latestCaptureID != nil }, "fixture scenario should have a capture")

        try verifyUnifiedOpenAIScenarioPlan()
        try verifyUnifiedOpenAIChatCaptureValidation()
        try verifyCodexInteractionPlans()

        try writeLongValueFixture(archive: archive)
        let longValueRows = try archive.database.rows(
            """
            SELECT value_length, is_truncated, COALESCE(full_value_path, '')
            FROM attributes
            WHERE capture_id = ? AND node_id = ? AND name = ?
            """,
            ["self-test-long-value", "node", "AXValue"]
        )
        guard let row = longValueRows.first,
              row[0] == "4500",
              row[1] == "1",
              let sidecarPath = row[2],
              !sidecarPath.isEmpty,
              FileManager.default.fileExists(atPath: sidecarPath) else {
            throw AXProbeToolError("long-value sidecar self-test failed")
        }

        try writeExpiredFixture(archive: archive)
        let expired = try archive.requireLatestCapture(scenarioID: "self-test.expired")
        try assert(expired.isExpired, "expired capture should be stale")

        print("AX probe self-test passed")
    }

    private static func verifyUnifiedOpenAIScenarioPlan() throws {
        let unifiedIdentity = AXProbeArchiveIdentity(
            bundleId: "com.openai.codex",
            surfaceId: "openai-desktop-unified"
        )
        let unifiedArchive = try AXProbeArchive.open(identity: unifiedIdentity, appName: "ChatGPT")
        try unifiedArchive.upsertScenario(AXProbeScenario(
            id: "focused.default",
            label: "Obsolete default",
            instructions: "Obsolete",
            required: true
        ))
        try unifiedArchive.ensureScenarioPlan()
        let unifiedRows = try unifiedArchive.database.rows(
            "SELECT id, required FROM scenarios ORDER BY id"
        )
        let requiredIDs = Set(unifiedRows.compactMap { row in
            row.count > 1 && row[1] == "1" ? row[0] : nil
        })
        try assert(
            requiredIDs.contains("openai.codex.transcript.completed-controls"),
            "unified plan should require completed Codex transcript controls"
        )
        try assert(
            requiredIDs.contains("openai.codex.transcript.active-no-controls"),
            "unified plan should require active Codex transcript coverage"
        )
        try assert(
            !requiredIDs.contains("focused.default"),
            "obsolete required scenarios should be demoted"
        )
        let missingRequiredRows = try unifiedArchive.coverageRows(onlyMissing: true)
        try assert(
            !missingRequiredRows.contains { $0.scenarioID == "focused.default" },
            "missing coverage should ignore demoted optional scenarios"
        )

        let legacyArchive = try AXProbeArchive.open(
            identity: AXProbeArchiveIdentity(
                bundleId: "com.openai.codex",
                surfaceId: "codex-native"
            ),
            appName: "Codex Legacy"
        )
        try legacyArchive.ensureScenarioPlan()
        let legacyRows = try legacyArchive.database.rows(
            "SELECT id FROM scenarios WHERE required = 1 ORDER BY id"
        )
        try assert(
            legacyRows.compactMap { $0.first ?? nil } == ["focused.default"],
            "legacy Codex archives should not inherit unified desktop scenarios"
        )
    }

    private static func verifyUnifiedOpenAIChatCaptureValidation() throws {
        let identity = AXProbeArchiveIdentity(
            bundleId: "com.openai.codex",
            surfaceId: "openai-desktop-unified"
        )
        let archive = try AXProbeArchive.open(
            identity: identity,
            appName: "ChatGPT"
        )
        let controlledDraft =
            "This is a temporary SpellType probe sentence"

        let emptyResult = try writeUnifiedOpenAIChatCapture(
            archive: archive,
            captureID: "self-test-chat-embedded-empty",
            scenarioID: "openai.chat.embedded.empty",
            captureScope: .focusedWindow,
            editorDescription: "Message ChatGPT",
            observedText: "\nMessage ChatGPT",
            selectionLocation: 0,
            boundarySubrole: "AXApplicationDialog",
            includesPlaceholder: true,
            windowCount: 1
        )
        try AXCodexScenarioValidator.validateCaptureIfCatalogued(
            archive: archive,
            result: emptyResult
        )

        let embeddedDraftResult = try writeUnifiedOpenAIChatCapture(
            archive: archive,
            captureID: "self-test-chat-embedded-draft",
            scenarioID: "openai.chat.embedded.existing-draft",
            captureScope: .focusedWindow,
            editorDescription: "Message ChatGPT",
            observedText: controlledDraft,
            selectionLocation: controlledDraft.utf16.count,
            boundarySubrole: "AXLandmarkRegion",
            includesPlaceholder: false,
            windowCount: 1
        )
        try AXCodexScenarioValidator.validateCaptureIfCatalogued(
            archive: archive,
            result: embeddedDraftResult
        )

        let detachedDraftResult = try writeUnifiedOpenAIChatCapture(
            archive: archive,
            captureID: "self-test-chat-detached-draft",
            scenarioID: "openai.chat.detached.existing-draft",
            captureScope: .allWindows,
            editorDescription: "Message ChatGPT",
            observedText: controlledDraft,
            selectionLocation: controlledDraft.utf16.count,
            boundarySubrole: "AXLandmarkMain",
            includesPlaceholder: false,
            windowCount: 1
        )
        try AXCodexScenarioValidator.validateCaptureIfCatalogued(
            archive: archive,
            result: detachedDraftResult
        )

        let embeddedMislabeledAsDetached =
            try writeUnifiedOpenAIChatCapture(
                archive: archive,
                captureID:
                    "self-test-chat-reject-embedded-as-detached",
                scenarioID: "openai.chat.detached.existing-draft",
                captureScope: .allWindows,
                editorDescription: "Message ChatGPT",
                observedText: controlledDraft,
                selectionLocation: controlledDraft.utf16.count,
                boundarySubrole: "AXLandmarkRegion",
                includesPlaceholder: false,
                windowCount: 1
            )
        var rejectedEmbeddedAsDetached = false
        do {
            try AXCodexScenarioValidator.validateCaptureIfCatalogued(
                archive: archive,
                result: embeddedMislabeledAsDetached
            )
        } catch let error as AXProbeToolError {
            rejectedEmbeddedAsDetached = error.message.contains(
                "found 0"
            )
        }
        try assert(
            rejectedEmbeddedAsDetached,
            "Detached Chat validation must reject an embedded Region boundary"
        )

        let embeddedInsideMainMislabeledAsDetached =
            try writeUnifiedOpenAIChatCapture(
                archive: archive,
                captureID:
                    "self-test-chat-reject-region-inside-main-as-detached",
                scenarioID: "openai.chat.detached.existing-draft",
                captureScope: .allWindows,
                editorDescription: "Message ChatGPT",
                observedText: controlledDraft,
                selectionLocation: controlledDraft.utf16.count,
                boundarySubrole: "AXLandmarkRegion",
                outerBoundarySubrole: "AXLandmarkMain",
                includesPlaceholder: false,
                windowCount: 1
            )
        var rejectedEmbeddedInsideMainAsDetached = false
        do {
            try AXCodexScenarioValidator.validateCaptureIfCatalogued(
                archive: archive,
                result: embeddedInsideMainMislabeledAsDetached
            )
        } catch let error as AXProbeToolError {
            rejectedEmbeddedInsideMainAsDetached =
                error.message.contains("found 0")
        }
        try assert(
            rejectedEmbeddedInsideMainAsDetached,
            "Detached Chat validation must reject Region inside outer Main"
        )

        let detachedMislabeledAsEmbedded =
            try writeUnifiedOpenAIChatCapture(
                archive: archive,
                captureID:
                    "self-test-chat-reject-detached-as-embedded",
                scenarioID: "openai.chat.embedded.existing-draft",
                captureScope: .focusedWindow,
                editorDescription: "Message ChatGPT",
                observedText: controlledDraft,
                selectionLocation: controlledDraft.utf16.count,
                boundarySubrole: "AXLandmarkMain",
                includesPlaceholder: false,
                windowCount: 1
            )
        var rejectedDetachedAsEmbedded = false
        do {
            try AXCodexScenarioValidator.validateCaptureIfCatalogued(
                archive: archive,
                result: detachedMislabeledAsEmbedded
            )
        } catch let error as AXProbeToolError {
            rejectedDetachedAsEmbedded = error.message.contains(
                "found 0"
            )
        }
        try assert(
            rejectedDetachedAsEmbedded,
            "Embedded Chat validation must reject a detached Main boundary"
        )

        let codexImpostorResult = try writeUnifiedOpenAIChatCapture(
            archive: archive,
            captureID: "self-test-chat-reject-codex",
            scenarioID: "openai.chat.detached.existing-draft",
            captureScope: .allWindows,
            editorDescription: "Do anything",
            observedText: "\nDo anything",
            selectionLocation: 0,
            boundarySubrole: "AXLandmarkMain",
            includesPlaceholder: true,
            windowCount: 2
        )
        var rejectedCodexSurface = false
        do {
            try AXCodexScenarioValidator.validateCaptureIfCatalogued(
                archive: archive,
                result: codexImpostorResult
            )
        } catch let error as AXProbeToolError {
            rejectedCodexSurface = error.message.contains(
                "found 0"
            )
        }
        try assert(
            rejectedCodexSurface,
            "Chat capture validation must reject a Codex Do anything editor"
        )
    }

    private static func writeUnifiedOpenAIChatCapture(
        archive: AXProbeArchive,
        captureID: String,
        scenarioID: String,
        captureScope: AXProbeCaptureScope,
        editorDescription: String,
        observedText: String,
        selectionLocation: Int,
        boundarySubrole: String,
        outerBoundarySubrole: String? = nil,
        includesPlaceholder: Bool,
        windowCount: Int
    ) throws -> LiveCaptureResult {
        let now = Date()
        let expires = Calendar.current.date(
            byAdding: .day,
            value: freshnessDays,
            to: now
        ) ?? now
        let scenario = archive.scenario(id: scenarioID)
        let boundaryParentID =
            outerBoundarySubrole == nil ? "window" : "outer-boundary"
        let boundaryDepth = outerBoundarySubrole == nil ? 2 : 3
        try archive.database.transaction {
            try archive.insertCapture(
                id: captureID,
                appName: "ChatGPT",
                workflow: "self-test-chat-validation",
                scenario: scenario,
                captureScope: captureScope,
                capturedAt: now,
                expiresAt: expires,
                appVersion: "self-test",
                actualBundleID: "com.openai.codex"
            )
            try archive.insertNode(
                captureID: captureID,
                nodeID: "app",
                parentID: nil,
                role: "AXApplication",
                subrole: nil,
                identifier: nil,
                domID: nil,
                title: "ChatGPT",
                description: nil,
                value: nil,
                depth: 0,
                childIndex: 0,
                frame: nil
            )
            try archive.insertNode(
                captureID: captureID,
                nodeID: "window",
                parentID: "app",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                identifier: nil,
                domID: nil,
                title: "ChatGPT",
                description: nil,
                value: nil,
                depth: 1,
                childIndex: 0,
                frame: Rect(
                    x: 0,
                    y: 0,
                    width: 1_000,
                    height: 800
                )
            )
            if let outerBoundarySubrole {
                try archive.insertNode(
                    captureID: captureID,
                    nodeID: "outer-boundary",
                    parentID: "window",
                    role: "AXGroup",
                    subrole: outerBoundarySubrole,
                    identifier: nil,
                    domID: nil,
                    title: nil,
                    description: nil,
                    value: nil,
                    depth: 2,
                    childIndex: 0,
                    frame: nil
                )
            }
            try archive.insertNode(
                captureID: captureID,
                nodeID: "boundary",
                parentID: boundaryParentID,
                role: "AXGroup",
                subrole: boundarySubrole,
                identifier: nil,
                domID: nil,
                title: nil,
                description: nil,
                value: nil,
                depth: boundaryDepth,
                childIndex: 0,
                frame: nil
            )
            try archive.insertNode(
                captureID: captureID,
                nodeID: "form",
                parentID: "boundary",
                role: "AXGroup",
                subrole: "AXLandmarkForm",
                identifier: nil,
                domID: nil,
                title: nil,
                description: nil,
                value: nil,
                depth: boundaryDepth + 1,
                childIndex: 0,
                frame: nil
            )
            try archive.insertNode(
                captureID: captureID,
                nodeID: "compose",
                parentID: "form",
                role: "AXTextArea",
                subrole: nil,
                identifier: nil,
                domID: nil,
                title: nil,
                description: editorDescription,
                value: observedText,
                depth: boundaryDepth + 2,
                childIndex: 0,
                frame: Rect(
                    x: 100,
                    y: 700,
                    width: 600,
                    height: 48
                )
            )
            try archive.insertEdge(
                captureID: captureID,
                parentID: "app",
                childID: "window",
                childIndex: 0,
                sourceAttribute: "AXChildren"
            )
            if outerBoundarySubrole == nil {
                try archive.insertEdge(
                    captureID: captureID,
                    parentID: "window",
                    childID: "boundary",
                    childIndex: 0,
                    sourceAttribute: "AXChildren"
                )
            } else {
                try archive.insertEdge(
                    captureID: captureID,
                    parentID: "window",
                    childID: "outer-boundary",
                    childIndex: 0,
                    sourceAttribute: "AXChildren"
                )
                try archive.insertEdge(
                    captureID: captureID,
                    parentID: "outer-boundary",
                    childID: "boundary",
                    childIndex: 0,
                    sourceAttribute: "AXChildren"
                )
            }
            try archive.insertEdge(
                captureID: captureID,
                parentID: "boundary",
                childID: "form",
                childIndex: 0,
                sourceAttribute: "AXChildren"
            )
            try archive.insertEdge(
                captureID: captureID,
                parentID: "form",
                childID: "compose",
                childIndex: 0,
                sourceAttribute: "AXChildren"
            )
            try archive.insertAttributeRecord(
                captureID: captureID,
                nodeID: "compose",
                name: "AXDOMClassList",
                status: "available",
                kind: "Array",
                value: "[ProseMirror, ProseMirror-focused]"
            )
            try archive.insertAttributeRecord(
                captureID: captureID,
                nodeID: "compose",
                name: "AXFocused",
                status: "available",
                kind: "Bool",
                value: "1"
            )
            if includesPlaceholder {
                try archive.insertNode(
                    captureID: captureID,
                    nodeID: "placeholder",
                    parentID: "compose",
                    role: "AXGroup",
                    subrole: nil,
                    identifier: nil,
                    domID: nil,
                    title: nil,
                    description: nil,
                    value: nil,
                    depth: boundaryDepth + 3,
                    childIndex: 0,
                    frame: nil
                )
                try archive.insertEdge(
                    captureID: captureID,
                    parentID: "compose",
                    childID: "placeholder",
                    childIndex: 0,
                    sourceAttribute: "AXChildren"
                )
                try archive.insertAttributeRecord(
                    captureID: captureID,
                    nodeID: "placeholder",
                    name: "AXDOMClassList",
                    status: "available",
                    kind: "Array",
                    value: "[placeholder]"
                )
            } else {
                try archive.insertNode(
                    captureID: captureID,
                    nodeID: "text",
                    parentID: "compose",
                    role: "AXGroup",
                    subrole: nil,
                    identifier: nil,
                    domID: nil,
                    title: nil,
                    description: nil,
                    value: nil,
                    depth: boundaryDepth + 3,
                    childIndex: 0,
                    frame: nil
                )
                try archive.insertEdge(
                    captureID: captureID,
                    parentID: "compose",
                    childID: "text",
                    childIndex: 0,
                    sourceAttribute: "AXChildren"
                )
            }
            if windowCount > 1 {
                try archive.insertNode(
                    captureID: captureID,
                    nodeID: "window-1",
                    parentID: "app",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    identifier: nil,
                    domID: nil,
                    title: "ChatGPT",
                    description: nil,
                    value: nil,
                    depth: 1,
                    childIndex: 1,
                    frame: Rect(
                        x: 1_000,
                        y: 0,
                        width: 500,
                        height: 800
                    )
                )
                try archive.insertEdge(
                    captureID: captureID,
                    parentID: "app",
                    childID: "window-1",
                    childIndex: 1,
                    sourceAttribute: "AXChildren"
                )
            }
            try archive.insertTextSurface(
                captureID: captureID,
                nodeID: "compose",
                observedText: observedText,
                selectedLocation: selectionLocation,
                selectedLength: 0,
                numberOfCharacters: observedText.utf16.count,
                placeholder: nil
            )
            try archive.insertWindow(
                captureID: captureID,
                index: 0,
                nodeID: "window",
                title: "ChatGPT",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                isFocused: true,
                frame: nil
            )
            if windowCount > 1 {
                try archive.insertWindow(
                    captureID: captureID,
                    index: 1,
                    nodeID: "window-1",
                    title: "ChatGPT",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    isFocused: false,
                    frame: nil
                )
            }
            try archive.updateCaptureCompletion(
                captureID: captureID,
                focusedNodeID: "compose",
                rootNodeID: "app",
                status: "complete",
                incompleteReason: nil
            )
        }

        return LiveCaptureResult(
            captureID: captureID,
            bundleId: "com.openai.codex",
            scenarioID: scenarioID,
            focusedNodeID: "compose",
            status: "complete",
            incompleteReason: nil,
            nodeCount: 6 +
                (outerBoundarySubrole == nil ? 0 : 1) +
                max(0, windowCount - 1),
            attributeCount: includesPlaceholder ? 3 : 2,
            parameterizedAttributeCount: 0,
            actionCount: 0,
            textSurfaceCount: 1,
            caretGeometryCount: 0,
            lineGeometryCount: 0,
            windowCount: windowCount,
            capabilityCount: 0,
            chromiumAccessibilityActivation:
                AXProbeChromiumAccessibilityActivationReport(
                    attributeReports: []
                )
        )
    }

    private static func verifyCodexInteractionPlans() throws {
        let doubleTab =
            try AXCodexComposerAutomation.interactionPlan(
                phase: .rapidDoubleTab,
                expectedPrefix: nil
            )
        try assert(
            doubleTab.actions == [.tabTap, .tabTap]
                && doubleTab.maximumIntervalMilliseconds == 50,
            "double-Tab plan must contain two strictly sub-50-ms Tab taps"
        )
        let tripleTab =
            try AXCodexComposerAutomation.interactionPlan(
                phase: .rapidTripleTab,
                expectedPrefix: nil
            )
        try assert(
            tripleTab.actions == [.tabTap, .tabTap, .tabTap]
                && tripleTab.maximumIntervalMilliseconds == 50,
            "triple-Tab plan must contain three strictly sub-50-ms Tab taps"
        )
        let heldTab =
            try AXCodexComposerAutomation.interactionPlan(
                phase: .heldTabAutorepeat,
                expectedPrefix: nil
            )
        try assert(
            heldTab.actions == [
                .tabDown,
                .tabAutorepeat,
                .tabAutorepeat,
                .tabAutorepeat,
                .tabUp,
            ],
            "held-Tab plan must always end with a fixed Tab key-up"
        )
        let immediateBackspace =
            try AXCodexComposerAutomation.interactionPlan(
                phase: .tabImmediateBackspace,
                expectedPrefix: nil
            )
        try assert(
            immediateBackspace.actions == [
                .tabTap,
                .backspaceTap,
            ],
            "immediate-Backspace plan must contain only Tab then Backspace"
        )
        let fixedPrefix =
            try AXCodexComposerAutomation.interactionPlan(
                phase: .typeExpectedPrefix,
                expectedPrefix: " ing"
            )
        try assert(
            fixedPrefix.actions == [.plainText(" ing")],
            "manual-consumption plan must post one fixed multi-character event"
        )
        let literalOptions = try CLIOptions(
            arguments: [
                "--expected-prefix",
                " ing ",
            ]
        )
        try assert(
            literalOptions.literalValue("expected-prefix")
                == " ing ",
            "expected-prefix CLI parsing must preserve significant spaces"
        )
        let twoBackspaces =
            try AXCodexComposerAutomation.interactionPlan(
                phase: .backspaceExpectedPrefixTwice,
                expectedPrefix: "ing"
            )
        try assert(
            twoBackspaces.actions == [
                .backspaceTap,
                .backspaceTap,
            ],
            "two-Backspace plan must contain only fixed Backspace taps"
        )
        let resize =
            try AXCodexComposerAutomation.interactionPlan(
                phase: .windowResizeAssessment,
                expectedPrefix: nil
            )
        try assert(
            resize.actions.isEmpty
                && resize.unsupportedReason
                    == AXCodexComposerAutomation.windowResizeAssessment,
            "window resizing must remain a deterministic no-mutation refusal"
        )

        guard let autocompleteSeed =
                AXCodexScenarioCatalog.composerScenario(
                    id:
                        AXCodexScenarioCatalog
                            .autocompleteSeedComposerScenarioID
                ),
              let autocompleteSeedBeforeTerminalD =
                AXCodexScenarioCatalog.composerScenario(
                    id:
                        AXCodexScenarioCatalog
                            .autocompleteSeedBeforeTerminalDScenarioID
                ),
              let autocompleteSeedSelection =
                AXCodexScenarioCatalog.composerScenario(
                    id:
                        AXCodexScenarioCatalog
                            .autocompleteSeedTerminalDSelectionScenarioID
                ),
              let multilineEndCaret =
                AXCodexScenarioCatalog.composerScenario(
                    id:
                        AXCodexScenarioCatalog
                            .multilineDraftEndCaretScenarioID
                ),
              let multilineTerminalPeriod =
                AXCodexScenarioCatalog.composerScenario(
                    id:
                        AXCodexScenarioCatalog
                            .multilineDraftFinalPeriodSelectionScenarioID
                ) else {
            throw AXProbeToolError(
                "deterministic autocomplete seed fixtures are missing"
            )
        }
        let autocompleteSeedEndCaret =
            try autocompleteSeed.selection(
                autocompleteSeed.draft
            )
        let autocompleteSeedTerminalD =
            try autocompleteSeedSelection.selection(
                autocompleteSeedSelection.draft
            )
        let autocompleteSeedBeforeTerminalDEndCaret =
            try autocompleteSeedBeforeTerminalD.selection(
                autocompleteSeedBeforeTerminalD.draft
            )
        let terminalD = (
            autocompleteSeedSelection.draft as NSString
        ).substring(
            with: NSRange(
                location:
                    autocompleteSeedTerminalD.location,
                length:
                    autocompleteSeedTerminalD.length
            )
        )
        try assert(
            autocompleteSeed.draft ==
                AXCodexScenarioCatalog
                    .controlledAutocompleteSeedDraft
                && autocompleteSeedSelection.draft ==
                    autocompleteSeed.draft
                && autocompleteSeedBeforeTerminalD.draft + "d" ==
                    autocompleteSeed.draft
                && autocompleteSeed.draft.hasSuffix("and")
                && AXCodexScenarioCatalog.rangesEqual(
                    autocompleteSeedEndCaret,
                    CFRange(
                        location:
                            autocompleteSeed.draft.utf16.count,
                        length: 0
                    )
                )
                && AXCodexScenarioCatalog.rangesEqual(
                    autocompleteSeedBeforeTerminalDEndCaret,
                    CFRange(
                        location:
                            autocompleteSeedBeforeTerminalD.draft
                                .utf16.count,
                        length: 0
                    )
                )
                && AXCodexScenarioCatalog.rangesEqual(
                    autocompleteSeedTerminalD,
                    CFRange(
                        location:
                            autocompleteSeed.draft.utf16.count - 1,
                        length: 1
                    )
                )
                && terminalD == "d",
            "autocomplete seed fixtures must produce the exact deterministic "
                + "draft through either append or terminal-d replacement"
        )
        let multilineEndSelection =
            try multilineEndCaret.selection(
                multilineEndCaret.draft
            )
        let multilinePeriodSelection =
            try multilineTerminalPeriod.selection(
                multilineTerminalPeriod.draft
            )
        let multilineTerminalLiteral = (
            multilineTerminalPeriod.draft as NSString
        ).substring(
            with: NSRange(
                location: multilinePeriodSelection.location,
                length: multilinePeriodSelection.length
            )
        )
        try assert(
            multilineEndCaret.draft ==
                AXCodexScenarioCatalog.controlledMultilineDraft
                && multilineTerminalPeriod.draft ==
                    multilineEndCaret.draft
                && AXCodexScenarioCatalog.rangesEqual(
                    multilineEndSelection,
                    CFRange(
                        location:
                            multilineEndCaret.draft.utf16.count,
                        length: 0
                    )
                )
                && AXCodexScenarioCatalog.rangesEqual(
                    multilinePeriodSelection,
                    CFRange(
                        location:
                            multilineEndCaret.draft.utf16.count - 1,
                        length: 1
                    )
                )
                && multilineTerminalLiteral == ".",
            "multiline autocomplete fixtures must share the exact draft and "
                + "differ only by end-caret versus terminal-period selection"
        )
        let seedRetrigger =
            AXCodexComposerAutomation
                .cataloguedAutocompleteRetrigger(
                    scenarioID:
                        AXCodexScenarioCatalog
                            .autocompleteSeedBeforeTerminalDScenarioID
                )
        let seedReplacementRetrigger =
            AXCodexComposerAutomation
                .cataloguedAutocompleteRetrigger(
                    scenarioID:
                        AXCodexScenarioCatalog
                            .autocompleteSeedTerminalDSelectionScenarioID
                )
        let periodRetrigger =
            AXCodexComposerAutomation
                .cataloguedAutocompleteRetrigger(
                    scenarioID:
                        AXCodexScenarioCatalog
                            .existingDraftFinalPeriodSelectionScenarioID
                )
        let multilineRetrigger =
            AXCodexComposerAutomation
                .cataloguedAutocompleteRetrigger(
                    scenarioID:
                        AXCodexScenarioCatalog
                            .multilineDraftFinalPeriodSelectionScenarioID
                )
        try assert(
            seedRetrigger ==
                AXCodexComposerAutomation
                    .CataloguedAutocompleteRetrigger(
                        sourceScenarioID:
                            AXCodexScenarioCatalog
                                .autocompleteSeedBeforeTerminalDScenarioID,
                        mutation: .appendAtEnd,
                        inputText: "d",
                        resultingEndCaretScenarioID:
                            AXCodexScenarioCatalog
                                .autocompleteSeedComposerScenarioID
                    )
                && seedReplacementRetrigger ==
                    AXCodexComposerAutomation
                    .CataloguedAutocompleteRetrigger(
                        sourceScenarioID:
                            AXCodexScenarioCatalog
                                .autocompleteSeedTerminalDSelectionScenarioID,
                        mutation: .replaceTerminalSelection,
                        inputText: "d",
                        resultingEndCaretScenarioID:
                            AXCodexScenarioCatalog
                                .autocompleteSeedComposerScenarioID
                    )
                && periodRetrigger?.inputText == "."
                && periodRetrigger?.mutation ==
                    .replaceTerminalSelection
                && periodRetrigger?
                    .resultingEndCaretScenarioID ==
                    AXCodexScenarioCatalog
                        .existingDraftComposerScenarioID
                && multilineRetrigger?.inputText == "."
                && multilineRetrigger?.mutation ==
                    .replaceTerminalSelection
                && multilineRetrigger?
                    .resultingEndCaretScenarioID ==
                    AXCodexScenarioCatalog
                        .multilineDraftEndCaretScenarioID
                && AXCodexComposerAutomation
                    .cataloguedAutocompleteRetrigger(
                        scenarioID:
                            AXCodexScenarioCatalog
                                .autocompleteSeedComposerScenarioID
                    ) == nil,
            "autocomplete retrigger must use only fixed catalogued append "
                + "or terminal-selection input mutations"
        )
        try assert(
            AXCodexComposerAutomation.supportsInteractionScenario(
                AXCodexScenarioCatalog
                    .autocompleteSeedComposerScenarioID
            )
                && !AXCodexComposerAutomation
                    .supportsInteractionScenario(
                        AXCodexScenarioCatalog
                            .autocompleteSeedTerminalDSelectionScenarioID
                    ),
            "only the autocomplete seed end-caret fixture may drive "
                + "interaction phases"
        )
        try assert(
            AXCodexScenarioCatalog.recoveryScenario(
                value: autocompleteSeed.draft,
                selectedRange:
                    autocompleteSeedEndCaret
            )?.id ==
                AXCodexScenarioCatalog
                    .autocompleteSeedComposerScenarioID,
            "exact autocomplete seed recovery must resolve to its "
                + "end-caret fixture"
        )

        let multilineScenarioID =
            AXCodexScenarioCatalog.multilineDraftEndCaretScenarioID
        guard let multiline =
                AXCodexScenarioCatalog.composerScenario(
                    id: multilineScenarioID
                ) else {
            throw AXProbeToolError(
                "multiline end-caret interaction fixture is missing"
            )
        }
        let multilineSelection =
            try multiline.selection(multiline.draft)
        try assert(
            multiline.draft.contains("\n\n")
                && AXCodexScenarioCatalog.rangesEqual(
                    multilineSelection,
                    CFRange(
                        location: multiline.draft.utf16.count,
                        length: 0
                    )
                ),
            "multiline interaction fixture must preserve blank lines and end caret"
        )
        let parsedSuffix =
            AXCodexComposerAutomation.controlledInteractionSuffix(
                observedValue: "\n\(multiline.draft)ing",
                expectedDraft: multiline.draft
            )
        try assert(
            parsedSuffix?.prefixOffset == 1
                && parsedSuffix?.suffix == "ing",
            "controlled interaction validation must preserve multiline prefix provenance"
        )
        try assert(
            AXCodexComposerAutomation.controlledInteractionSuffix(
                observedValue: "unrelated user text",
                expectedDraft: multiline.draft
            ) == nil,
            "controlled interaction validation must reject an unknown composer"
        )
        try assert(
            AXCodexComposerAutomation
                .controlledSingleBackspaceRemainder(
                    observedValue:
                        String(multiline.draft.dropLast()),
                    expectedDraft: multiline.draft
                )?.remainder
                == String(multiline.draft.dropLast()),
            "interaction recovery must recognize only the exact one-Backspace fallback"
        )
        try assert(
            AXCodexComposerAutomation
                .controlledSingleBackspaceRemainder(
                    observedValue:
                        String(multiline.draft.dropLast(2)),
                    expectedDraft: multiline.draft
                ) == nil,
            "interaction recovery must reject deeper fixture deletion"
        )

        var rejectedMissingPrefix = false
        do {
            _ = try AXCodexComposerAutomation.interactionPlan(
                phase: .typeExpectedPrefix,
                expectedPrefix: nil
            )
        } catch {
            rejectedMissingPrefix = true
        }
        try assert(
            rejectedMissingPrefix,
            "manual-consumption plan must fail closed without an expected prefix"
        )
        var rejectedUnsafePrefix = false
        do {
            _ = try AXCodexComposerAutomation.interactionPlan(
                phase: .typeExpectedPrefix,
                expectedPrefix: "safe\nunsafe"
            )
        } catch {
            rejectedUnsafePrefix = true
        }
        try assert(
            rejectedUnsafePrefix,
            "manual-consumption plan must reject newline-bearing input"
        )
        try assert(
            AXCodexLiveAXDriver.FixedSafeKey.tab.rawValue != 36
                && AXCodexLiveAXDriver.FixedSafeKey.tab.rawValue != 76
                && AXCodexLiveAXDriver.FixedSafeKey
                    .deleteBackward.rawValue != 36
                && AXCodexLiveAXDriver.FixedSafeKey
                    .deleteBackward.rawValue != 76,
            "fixed safe keys must not include Return or keypad Enter"
        )
    }

    private static func writeLongValueFixture(archive: AXProbeArchive) throws {
        let now = Date()
        let expires = Calendar.current.date(byAdding: .day, value: freshnessDays, to: now) ?? now
        let scenario = archive.scenario(id: "self-test.long-value")
        try archive.database.transaction {
            try archive.insertCapture(
                id: "self-test-long-value",
                appName: "Self Test",
                workflow: "self-test-long-value",
                scenario: scenario,
                captureScope: .focused,
                capturedAt: now,
                expiresAt: expires,
                appVersion: "self-test"
            )
            try archive.insertNode(
                captureID: "self-test-long-value",
                nodeID: "node",
                parentID: nil,
                role: "AXTextArea",
                subrole: nil,
                identifier: nil,
                domID: nil,
                title: nil,
                description: nil,
                value: nil,
                depth: 0,
                childIndex: 0,
                frame: nil
            )
            try archive.insertAttributeRecord(
                captureID: "self-test-long-value",
                nodeID: "node",
                name: "AXValue",
                status: "available",
                kind: "String",
                value: String(repeating: "x", count: 4_500)
            )
            try archive.updateCaptureCompletion(
                captureID: "self-test-long-value",
                focusedNodeID: "node",
                rootNodeID: "node",
                status: "complete",
                incompleteReason: nil
            )
        }
    }

    private static func writeExpiredFixture(archive: AXProbeArchive) throws {
        let captured = Date(timeIntervalSinceNow: -40 * 24 * 60 * 60)
        let expires = Date(timeIntervalSinceNow: -10)
        let scenario = archive.scenario(id: "self-test.expired")
        try archive.database.transaction {
            try archive.insertCapture(
                id: "self-test-expired",
                appName: "Self Test",
                workflow: "self-test-expired",
                scenario: scenario,
                captureScope: .focused,
                capturedAt: captured,
                expiresAt: expires,
                appVersion: "self-test"
            )
            try archive.insertNode(
                captureID: "self-test-expired",
                nodeID: "node",
                parentID: nil,
                role: "AXTextArea",
                subrole: nil,
                identifier: nil,
                domID: nil,
                title: nil,
                description: nil,
                value: nil,
                depth: 0,
                childIndex: 0,
                frame: nil
            )
            try archive.updateCaptureCompletion(
                captureID: "self-test-expired",
                focusedNodeID: "node",
                rootNodeID: "node",
                status: "complete",
                incompleteReason: nil
            )
        }
    }

    private static func assert(_ condition: Bool, _ message: String) throws {
        guard condition else {
            throw AXProbeToolError(message)
        }
    }
}
