import Foundation

@main
struct SpellTypeAXProbeTool {
    static func main() {
        do {
            try run(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch let error as AXProbeToolError {
            fputs("error: \(error.message)\n", stderr)
            exit(error.exitCode)
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func run(arguments: [String]) throws {
        guard let command = arguments.first, command != "help", command != "--help", command != "-h" else {
            printUsage()
            return
        }

        let options = try CLIOptions(arguments: Array(arguments.dropFirst()))
        switch command {
        case "request-accessibility":
            AXProbeAccessibilityPermission.request()

        case "self-test":
            try AXProbeSelfTest.run()

        case "init":
            let identity = try options.identity()
            let archive = try AXProbeArchive.open(identity: identity, appName: options.value("app"))
            try archive.bootstrap()
            try archive.ensureScenarioPlan()
            print("Initialized \(archive.databasePath.path)")

        case "seed-fixture":
            let fixture = try options.fixture()
            let identity = try options.identity(defaults: fixture.identityDefaults)
            let archive = try AXProbeArchive.open(identity: identity, appName: fixture.appName)
            try archive.bootstrap()
            try archive.ensureScenarioPlan()
            try archive.seedFixture(fixture)
            print("Seeded \(fixture.rawValue) fixture at \(archive.databasePath.path)")

        case "plan", "scenarios":
            let archive = try AXProbeArchive.open(identity: options.identity(), appName: options.value("app"))
            try archive.printScenarioPlan()

        case "coverage":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printCoverage(onlyMissing: false)

        case "missing":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printCoverage(onlyMissing: true)

        case "capture":
            let identity = try options.identity()
            let archive = try AXProbeArchive.open(identity: identity, appName: options.value("app"))
            try archive.ensureScenarioPlan()
            let captureOptions = try options.captureOptions(defaultScenarioID: archive.defaultScenarioID())
            let result = try archive.captureLive(options: captureOptions)
            do {
                try AXCodexScenarioValidator.validateCaptureIfCatalogued(
                    archive: archive,
                    result: result
                )
            } catch {
                try AXCodexScenarioValidator.markCaptureValidationFailure(
                    archive: archive,
                    captureID: result.captureID,
                    error: error
                )
                let message = (error as? AXProbeToolError)?.message
                    ?? error.localizedDescription
                throw AXProbeToolError(
                    "captured \(result.captureID), but catalogued scenario validation failed: \(message)"
                )
            }
            print("Captured \(result.captureID) at \(archive.databasePath.path)")
            print("bundle: \(result.bundleId)")
            print("scenario: \(result.scenarioID)")
            print("focusedNode: \(result.focusedNodeID)")
            print("status: \(result.status)")
            if let incompleteReason = result.incompleteReason {
                print("incompleteReason: \(incompleteReason)")
            }
            print("nodes: \(result.nodeCount)")
            print("attributes: \(result.attributeCount)")
            print("parameterizedAttributes: \(result.parameterizedAttributeCount)")
            print("actions: \(result.actionCount)")
            print("textSurfaces: \(result.textSurfaceCount)")
            print("caretGeometry: \(result.caretGeometryCount)")
            print("lineGeometry: \(result.lineGeometryCount)")
            print("windows: \(result.windowCount)")
            print("capabilities: \(result.capabilityCount)")
            for attributeReport in result.chromiumAccessibilityActivation.attributeReports {
                print(
                    "chromiumAccessibilityActivation.\(attributeReport.attributeName): "
                    + attributeReport.evidence
                )
            }

        case "validate-codex-scenario":
            let identity = try options.identity()
            let rawPhase = options.value("phase") ?? "complete"
            guard let phase = AXCodexScenarioValidator.ComposerValidationPhase(
                rawValue: rawPhase
            ) else {
                throw AXProbeToolError(
                    "--phase must be focus, value, or complete",
                    exitCode: 2
                )
            }
            let report = try AXCodexScenarioValidator.validateLiveScenario(
                identity: identity,
                scenarioID: try options.requiredValue("scenario"),
                composerPhase: phase
            )
            print("scenario: \(report.scenarioID)")
            print("validation: passed")
            print("observedUTF16Length: \(report.observedUTF16Length)")
            if let selectedRange = report.selectedRange {
                print("selectedRange: \(selectedRange.location)+\(selectedRange.length)")
            }
            print("evidence: \(report.evidence)")

        case "inspect-codex-annotation-capture":
            let identity = try options.identity()
            let archive = try AXProbeArchive.openExisting(
                identity: identity
            )
            let evidence = try AXCodexScenarioValidator
                .inspectCapturedAnnotationAuthoringScenario(
                    archive: archive,
                    captureID: try options.requiredValue("capture")
                )
            print("validation: passed")
            print("evidence: \(evidence)")

        case "inspect-codex-inline-comments-capture":
            let identity = try options.identity()
            let archive = try AXProbeArchive.openExisting(
                identity: identity
            )
            let evidence = try AXCodexScenarioValidator
                .inspectCapturedInlineCodeCommentsScenario(
                    archive: archive,
                    captureID: try options.requiredValue("capture")
                )
            print("validation: passed")
            print("evidence: \(evidence)")

        case "inspect-codex-markdown-table-capture":
            let identity = try options.identity()
            let archive = try AXProbeArchive.openExisting(
                identity: identity
            )
            let evidence = try AXCodexScenarioValidator
                .inspectCapturedMarkdownTableScenario(
                    archive: archive,
                    captureID: try options.requiredValue("capture")
                )
            print("validation: passed")
            print("evidence: \(evidence)")

        case "prepare-codex-scenario":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "prepare-codex-scenario requires --bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let rawPhase = try options.requiredValue("phase")
            guard let phase = AXCodexScenarioValidator.ComposerPreparationPhase(
                rawValue: rawPhase
            ) else {
                throw AXProbeToolError(
                    "--phase must be focus, value, or selection",
                    exitCode: 2
                )
            }
            let scenarioID = try options.requiredValue("scenario")
            let requestedSelection = try AXCodexScenarioValidator
                .prepareCataloguedComposerScenario(
                    scenarioID: scenarioID,
                    phase: phase
                )
            print("scenario: \(scenarioID)")
            print("requestedPhase: \(phase.rawValue)")
            if let requestedSelection {
                print(
                    "requestedSelection: "
                        + "\(requestedSelection.location)+\(requestedSelection.length)"
                )
            }
            print(
                "Codex commits this AX write after the mutating process exits; "
                    + "validate it from a new invocation before the next phase."
            )

        case "recover-codex-composer":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "recover-codex-composer requires --bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let recovery = try AXCodexScenarioValidator
                .requestSafeEmptyComposerRecovery()
            if let recoveredScenario = recovery.scenarioID {
                print("controlledScenario: \(recoveredScenario)")
            }
            print("recoveryPhase: \(recovery.phase.rawValue)")
            print(
                "Run recover-codex-composer from a new invocation until "
                    + "recoveryPhase is value or alreadyEmpty, then validate "
                    + "openai.codex.compose.empty."
            )

        case "retrigger-codex-autocomplete":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "retrigger-codex-autocomplete requires "
                        + "--bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let scenarioID = try options.requiredValue("scenario")
            let retrigger =
                try AXCodexComposerAutomation
                    .retriggerCataloguedAutocomplete(
                        scenarioID: scenarioID
                    )
            print("scenario: \(scenarioID)")
            print(
                "physicalInput: type fixed terminal literal "
                    + String(
                        reflecting:
                            retrigger.inputText
                    )
            )
            print("mutation: \(retrigger.mutation.rawValue)")
            print(
                "resultingEndCaretScenario: "
                    + retrigger.resultingEndCaretScenarioID
            )
            print(
                "Validate "
                    + retrigger.resultingEndCaretScenarioID
                    + " from a new invocation "
                    + "before capture or recovery."
            )

        case "select-codex-terminal-character-by-drag":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "select-codex-terminal-character-by-drag requires "
                        + "--bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let scenarioID = try options.requiredValue("scenario")
            let resultingScenarioID =
                try AXCodexComposerAutomation
                    .physicallySelectCataloguedTerminalCharacter(
                        scenarioID: scenarioID
                    )
            print("scenario: \(scenarioID)")
            print("physicalInput: fixed terminal-character pointer drag")
            print("resultingSelectionScenario: \(resultingScenarioID)")
            print(
                "Validate \(resultingScenarioID) from a new invocation "
                    + "before retrigger or recovery."
            )

        case "exercise-codex-interaction":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "exercise-codex-interaction requires "
                        + "--bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let rawPhase = try options.requiredValue("phase")
            guard let phase =
                AXCodexComposerAutomation.InteractionPhase(
                    rawValue: rawPhase
                ) else {
                throw AXProbeToolError(
                    "--phase must be rapid-double-tab, rapid-triple-tab, "
                        + "held-tab-autorepeat, tab-immediate-backspace, "
                        + "backspace-after-confirmation, type-expected-prefix, "
                        + "backspace-expected-prefix-once, "
                        + "backspace-expected-prefix-twice, or "
                        + "window-resize-assessment",
                    exitCode: 2
                )
            }
            let report =
                try AXCodexComposerAutomation.exerciseInteraction(
                    scenarioID: try options.requiredValue("scenario"),
                    phase: phase,
                    expectedPrefix:
                        options.literalValue("expected-prefix")
                )
            print("scenario: \(report.scenarioID)")
            print("interactionPhase: \(report.phase.rawValue)")
            print("physicalActionCount: \(report.actionCount)")
            if phase == .windowResizeAssessment {
                print("liveResize: refused")
                print(
                    "evidence: "
                        + AXCodexComposerAutomation
                            .windowResizeAssessment
                )
            } else if !report.observedIntervalsMilliseconds.isEmpty {
                let intervals = report
                    .observedIntervalsMilliseconds
                    .map { String(format: "%.3f", $0) }
                    .joined(separator: ",")
                print("observedIntervalsMilliseconds: \(intervals)")
            }
            if let receipt = report.recoveryReceipt {
                print(
                    "recoveryReceipt.processIdentifier: "
                        + "\(receipt.processIdentifier)"
                )
                print(
                    "recoveryReceipt.observedValueSHA256: "
                        + receipt.observedValueSHA256
                )
                print(
                    "recoveryReceipt.issuedUptimeNanoseconds: "
                        + "\(receipt.issuedUptimeNanoseconds)"
                )
            }
            if let automaticRecoveryPhase =
                report.automaticRecoveryPhase {
                print(
                    "automaticRecoveryPhase: "
                        + automaticRecoveryPhase.rawValue
                )
            }
            if report.actionCount > 0 {
                if report.automaticRecoveryPhase == nil {
                    print(
                        "Validate the controlled composer from a fresh invocation, "
                            + "then run recover-codex-interaction unconditionally. "
                            + "Pass the exerciser-issued receipt when one was emitted."
                    )
                } else {
                    print(
                        "The post-action value did not settle for receipt issuance; "
                            + "the exerciser restored and proved the empty composer "
                            + "before returning."
                    )
                }
            }

        case "validate-codex-interaction":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "validate-codex-interaction requires "
                        + "--bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let report =
                try AXCodexComposerAutomation
                    .validateControlledInteraction(
                        scenarioID:
                            try options.requiredValue("scenario"),
                        expectedPrefix:
                            options.literalValue("expected-prefix")
                    )
            print("scenario: \(report.scenarioID)")
            print("validation: passed")
            print("controlledState: \(report.state)")
            print(
                "controlledSuffixUTF16Length: "
                    + "\(report.controlledSuffixUTF16Length)"
            )
            print(
                "selectedRange: "
                    + "\(report.selectedRange.location)+"
                    + "\(report.selectedRange.length)"
            )
        case "recover-codex-interaction":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "recover-codex-interaction requires "
                        + "--bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let expectedProcessIdentifier: pid_t?
            if let rawPID = options.value("expected-pid") {
                guard let parsedPID = pid_t(rawPID),
                      parsedPID > 0 else {
                    throw AXProbeToolError(
                        "--expected-pid must be a positive process identifier",
                        exitCode: 2
                    )
                }
                expectedProcessIdentifier = parsedPID
            } else {
                expectedProcessIdentifier = nil
            }
            let receiptUptimeNanoseconds: UInt64?
            if let rawUptime = options.value(
                "receipt-uptime-nanoseconds"
            ) {
                guard let parsedUptime = UInt64(rawUptime),
                      parsedUptime > 0 else {
                    throw AXProbeToolError(
                        "--receipt-uptime-nanoseconds must be positive",
                        exitCode: 2
                    )
                }
                receiptUptimeNanoseconds = parsedUptime
            } else {
                receiptUptimeNanoseconds = nil
            }
            let recovery =
                try AXCodexComposerAutomation
                    .recoverControlledInteractionComposer(
                        scenarioID:
                            try options.requiredValue("scenario"),
                        expectedProcessIdentifier:
                            expectedProcessIdentifier,
                        expectedValueSHA256:
                            options.value("expected-value-sha256"),
                        validationUptimeNanoseconds:
                            receiptUptimeNanoseconds
                    )
            if let scenarioID = recovery.scenarioID {
                print("controlledScenario: \(scenarioID)")
            }
            print("recoveryPhase: \(recovery.phase.rawValue)")
            print(
                "Recovery re-proves the controlled fixture prefix before "
                    + "fixed Cmd+A and Backspace input. A receipt-bound "
                    + "extension may use an exact AX full-selection fallback "
                    + "when Cmd+A is not yet observable. Run this command "
                    + "again when selectAllRequested is reported; "
                    + "an extended fixture also requires the still-fresh exerciser "
                    + "receipt arguments on every invocation. "
                    + "after deleteRequested, validate "
                    + "openai.codex.compose.empty from a fresh invocation."
            )

        case "prepare-codex-annotations":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "prepare-codex-annotations requires --bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let rawPhase = try options.requiredValue("phase")
            guard let phase = AXCodexScenarioValidator.AnnotationPreparationPhase(
                rawValue: rawPhase
            ) else {
                throw AXProbeToolError(
                    "--phase must be expand or collapse",
                    exitCode: 2
                )
            }
            let title = try AXCodexScenarioValidator.prepareResponseAnnotations(
                phase: phase
            )
            print("annotationControl: \(title)")
            print("requestedPhase: \(phase.rawValue)")
            print(
                "Codex commits this AX action after the mutating process exits; "
                    + "validate it from a new invocation."
            )

        case "prepare-codex-annotation-authoring":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "prepare-codex-annotation-authoring requires "
                        + "--bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let rawPhase = try options.requiredValue("phase")
            guard let phase =
                AXCodexScenarioValidator.AnnotationAuthoringPreparationPhase(
                    rawValue: rawPhase
                ) else {
                throw AXProbeToolError(
                    "--phase must be inspect, scroll-source, select-source, "
                        + "drag-source, type-plain, "
                        + "type-plain-when-ready, "
                        + "value, or selection",
                    exitCode: 2
                )
            }
            let annotationCount = try options.intValue(
                "annotation-count",
                default: 1
            )
            guard (1...AXCodexScenarioCatalog
                    .maximumControlledAnnotationCount).contains(
                        annotationCount
                    ) else {
                throw AXProbeToolError(
                    "--annotation-count must be 1..."
                        + "\(AXCodexScenarioCatalog.maximumControlledAnnotationCount)",
                    exitCode: 2
                )
            }
            guard phase == .dragSource || annotationCount == 1 else {
                throw AXProbeToolError(
                    "--annotation-count is supported only with "
                        + "--phase drag-source",
                    exitCode: 2
                )
            }
            let holdMilliseconds = try options.intValue(
                "hold-ms",
                default: 0
            )
            guard (0...60_000).contains(holdMilliseconds) else {
                throw AXProbeToolError(
                    "--hold-ms must be 0...60000",
                    exitCode: 2
                )
            }
            guard phase == .dragSource || holdMilliseconds == 0 else {
                throw AXProbeToolError(
                    "--hold-ms is supported only with --phase drag-source",
                    exitCode: 2
                )
            }
            let waitMilliseconds = try options.intValue(
                "wait-ms",
                default: 0
            )
            guard (0...5_000).contains(waitMilliseconds) else {
                throw AXProbeToolError(
                    "--wait-ms must be at most 5000",
                    exitCode: 2
                )
            }
            guard phase == .typePlainWhenReady ||
                    waitMilliseconds == 0 else {
                throw AXProbeToolError(
                    "--wait-ms is supported only with "
                        + "--phase type-plain-when-ready",
                    exitCode: 2
                )
            }
            guard phase != .typePlainWhenReady ||
                    waitMilliseconds > 0 else {
                throw AXProbeToolError(
                    "--phase type-plain-when-ready requires "
                        + "--wait-ms 1...5000",
                    exitCode: 2
                )
            }
            let evidence = try AXCodexScenarioValidator
                .prepareAnnotationAuthoring(
                    phase: phase,
                    scenarioID: options.value("scenario"),
                    waitMilliseconds: waitMilliseconds,
                    annotationCount: annotationCount
                )
            print("requestedPhase: \(phase.rawValue)")
            if phase == .dragSource {
                print("requestedAnnotationCount: \(annotationCount)")
                print("verifiedPendingAnnotationCount: \(annotationCount)")
                print("selectedSourceText: \(evidence)")
                print(
                    "selectionProof: exact pre-mouse-up "
                        + "AXStringForTextMarkerRange"
                )
            } else if phase == .inspect {
                print("evidence: \(evidence)")
            } else {
                print("requestedEvidence: \(evidence)")
            }
            if phase != .inspect {
                print(
                    "Codex commits this bounded AX mutation after the process "
                        + "exits; validate it from a new invocation."
                )
            }
            if holdMilliseconds > 0 {
                print(
                    "holdingCodexFrontmostMilliseconds: \(holdMilliseconds)"
                )
                // stdout is commonly a pipe or PTY under autonomous runners;
                // FileHandle.synchronizeFile() throws for those descriptors.
                // A stdio flush preserves the phase evidence without assuming
                // the descriptor is a seekable file.
                fflush(stdout)
                Thread.sleep(
                    forTimeInterval: Double(holdMilliseconds) / 1_000
                )
            }

        case "recover-codex-annotation-authoring":
            let identity = try options.identity()
            guard identity.bundleId == "com.openai.codex",
                  identity.surfaceId == "openai-desktop-unified" else {
                throw AXProbeToolError(
                    "recover-codex-annotation-authoring requires "
                        + "--bundle com.openai.codex "
                        + "--surface openai-desktop-unified",
                    exitCode: 2
                )
            }
            let recovery = try AXCodexScenarioValidator
                .requestSafeAnnotationAuthoringRecovery()
            if let scenarioID = recovery.controlledScenarioID {
                print("controlledScenario: \(scenarioID)")
            }
            print("recoveryPhase: \(recovery.phase.rawValue)")
            if recovery.phase == .requestedAttachmentRemoval {
                print(
                    "Only the exact enabled Remove annotations attachment "
                        + "control was pressed. Run recovery again from a fresh "
                        + "invocation until it reports alreadyAbsent."
                )
            } else {
                print(
                    "Recovery proof: authoring wrapper, Note editor, and pending "
                        + "annotation attachment are absent; main composer is "
                        + "exact-empty."
                )
            }

        case "select-focused":
            try AXFocusedSelectionTool.selectFocusedText(
                bundleId: try options.requiredValue("bundle"),
                location: try options.selectionLocationValue("location", default: .absolute(0)),
                length: try options.intValue("length", default: 0),
                allowBundleMismatch: try options.boolValue("allow-bundle-mismatch", default: false)
            )

        case "status":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printStatus()

        case "summary":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printSummary(scenarioID: options.value("scenario"))

        case "tree":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printTree(scenarioID: options.value("scenario"))

        case "attributes":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printAttributes(nodeID: options.value("node"), scenarioID: options.value("scenario"))

        case "text-surfaces":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printTextSurfaces(scenarioID: options.value("scenario"))

        case "windows":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printWindows(scenarioID: options.value("scenario"))

        case "actions":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printActions(scenarioID: options.value("scenario"))

        case "caret":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printCaretGeometry(scenarioID: options.value("scenario"))

        case "lines":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printLineGeometry(scenarioID: options.value("scenario"))

        case "capabilities":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            try archive.printCapabilities(scenarioID: options.value("scenario"))

        case "stale":
            let archive = try AXProbeArchive.openExisting(identity: options.identity())
            let isStale = try archive.printStaleness(scenarioID: options.value("scenario"))
            if isStale {
                exit(1)
            }

        default:
            throw AXProbeToolError("unknown command '\(command)'", exitCode: 2)
        }
    }

    private static func printUsage() {
        print(
            """
            spelltype-axprobe

            Commands:
              request-accessibility
              self-test
              init --bundle <id> --surface <id> [--app <name>]
              seed-fixture --fixture slack|teams|messages
              plan --bundle <id> --surface <id>
              scenarios --bundle <id> --surface <id>
              coverage --bundle <id> --surface <id>
              missing --bundle <id> --surface <id>
              capture --bundle <id> --surface <id> [--app <name>]
                      [--scenario <id>] [--workflow <label>]
                      [--scope focused|focused-window|all-windows]
                      [--depth <n>] [--node-budget <n>] [--children-limit <n>]
                      [--allow-bundle-mismatch true|false]
              validate-codex-scenario --bundle com.openai.codex
                      --surface openai-desktop-unified --scenario <catalogued-id>
                      [--phase focus|value|complete]
              inspect-codex-annotation-capture --bundle com.openai.codex
                      --surface openai-desktop-unified --capture <capture-id>
              inspect-codex-inline-comments-capture --bundle com.openai.codex
                      --surface openai-desktop-unified --capture <capture-id>
              inspect-codex-markdown-table-capture --bundle com.openai.codex
                      --surface openai-desktop-unified --capture <capture-id>
              prepare-codex-scenario --bundle com.openai.codex
                      --surface openai-desktop-unified --scenario <catalogued-id>
                      --phase focus|value|selection
              recover-codex-composer --bundle com.openai.codex
                      --surface openai-desktop-unified [--app <name>]
              retrigger-codex-autocomplete --bundle com.openai.codex
                      --surface openai-desktop-unified
                      --scenario {openai.codex.compose.autocomplete-seed-before-terminal-d|
                                  openai.codex.compose.existing-draft-final-period-selection|
                                  openai.codex.compose.autocomplete-seed-terminal-d-selection|
                                  openai.codex.compose.multiline-draft-final-period-selection}
              select-codex-terminal-character-by-drag
                      --bundle com.openai.codex
                      --surface openai-desktop-unified
                      --scenario openai.codex.compose.autocomplete-seed
              exercise-codex-interaction --bundle com.openai.codex
                      --surface openai-desktop-unified
                      --scenario <catalogued-end-caret-fixture>
                      --phase rapid-double-tab|rapid-triple-tab|held-tab-autorepeat|tab-immediate-backspace|backspace-after-confirmation|type-expected-prefix|backspace-expected-prefix-once|backspace-expected-prefix-twice|window-resize-assessment
                      [--expected-prefix <fixed-plain-text>]
              validate-codex-interaction --bundle com.openai.codex
                      --surface openai-desktop-unified
                      --scenario <catalogued-end-caret-fixture>
                      [--expected-prefix <fixed-plain-text>]
              recover-codex-interaction --bundle com.openai.codex
                      --surface openai-desktop-unified
                      --scenario <catalogued-end-caret-fixture>
                      [--expected-pid <pid>
                       --expected-value-sha256 <sha256>
                       --receipt-uptime-nanoseconds <uptime>]
              prepare-codex-annotations --bundle com.openai.codex
                      --surface openai-desktop-unified --phase expand|collapse
              prepare-codex-annotation-authoring --bundle com.openai.codex
                      --surface openai-desktop-unified
                      --phase inspect|scroll-source|select-source|drag-source|type-plain|type-plain-when-ready|value|selection
                      [--scenario <catalogued-authoring-id>]
                      [--annotation-count <1...5> (drag-source only)]
                      [--hold-ms <0...60000> (drag-source only)]
                      [--wait-ms <1...5000> (type-plain-when-ready only)]
              recover-codex-annotation-authoring --bundle com.openai.codex
                      --surface openai-desktop-unified
              select-focused --bundle <id> --location <n|end> --length <n>
                             [--allow-bundle-mismatch true|false]
              status --bundle <id> --surface <id>
              summary --bundle <id> --surface <id> [--scenario <id>]
              tree --bundle <id> --surface <id> [--scenario <id>]
              attributes --bundle <id> --surface <id> [--node <node-id>] [--scenario <id>]
              text-surfaces --bundle <id> --surface <id> [--scenario <id>]
              windows --bundle <id> --surface <id> [--scenario <id>]
              actions --bundle <id> --surface <id> [--scenario <id>]
              caret --bundle <id> --surface <id> [--scenario <id>]
              lines --bundle <id> --surface <id> [--scenario <id>]
              capabilities --bundle <id> --surface <id> [--scenario <id>]
              stale --bundle <id> --surface <id> [--scenario <id>]

            Environment:
              Default archive root is <project>/.spelltype-ax-probe/AXProbeArchive.
              SPELLTYPE_AX_PROBE_HOME overrides the archive root.
              Codex orchestration contract: docs/ax-probe-codex-scenario-loop.md.
            """
        )
    }
}
