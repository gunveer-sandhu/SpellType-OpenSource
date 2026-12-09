import ApplicationServices
import CoreFoundation
import Foundation

/// Validates live Codex state without owning preparation or recovery actions.
enum AXCodexLiveScenarioValidator {
    typealias ComposerValidationPhase =
        AXCodexScenarioValidator.ComposerValidationPhase
    typealias LiveValidationReport =
        AXCodexScenarioValidator.LiveValidationReport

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
    private static let emptyAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.emptyAnnotationAuthoringScenarioID
    private static let editEmptyAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.editEmptyAnnotationAuthoringScenarioID
    private static let absentAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.absentAnnotationAuthoringScenarioID

    static func validateLiveScenario(
        identity: AXProbeArchiveIdentity,
        scenarioID: String,
        composerPhase: ComposerValidationPhase = .complete
    ) throws -> LiveValidationReport {
        try requireUnifiedCodexIdentity(identity)
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()

        if composerPhase == .focus {
            guard scenarioID == emptyComposerScenarioID
                    || AXCodexScenarioCatalog.composerScenario(id: scenarioID) != nil else {
                throw AXProbeToolError(
                    "scenario '\(scenarioID)' has no Codex composer focus validator",
                    exitCode: 2
                )
            }
            let composer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
            let value = try AXCodexLiveAXDriver.requiredStringValue(
                composer,
                kAXValueAttribute as String
            )
            guard let range = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            ), AXCodexScenarioCatalog.isProvenEmptyComposer(
                value: value,
                selectedRange: range,
                hasEmptyPlaceholderDecoration:
                    AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(in: composer)
            ), AXCodexLiveSurfaceReader.hasDOMComposerFocus(composer) else {
                throw AXProbeToolError(
                    "\(scenarioID) focus validation failed: composer is not "
                        + "proven empty with ProseMirror DOM focus"
                )
            }
            return LiveValidationReport(
                scenarioID: scenarioID,
                observedUTF16Length: value.utf16.count,
                selectedRange: range,
                evidence:
                    "proven empty composer with direct placeholder decoration "
                    + "and ProseMirror-focused DOM class"
            )
        }

        if scenarioID == emptyComposerScenarioID {
            let composer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
            let value = try AXCodexLiveAXDriver.requiredStringValue(composer, kAXValueAttribute as String)
            let range = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            )
            guard let range,
                  AXCodexScenarioCatalog.isProvenEmptyComposer(
                      value: value,
                      selectedRange: range,
                      hasEmptyPlaceholderDecoration:
                          AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(in: composer)
                  ) else {
                throw AXProbeToolError(
                    "\(scenarioID) validation failed: composer is not proven empty with selection 0+0"
                )
            }
            return LiveValidationReport(
                scenarioID: scenarioID,
                observedUTF16Length: value.utf16.count,
                selectedRange: range,
                evidence:
                    "exact empty/placeholder AXValue, selection 0+0, "
                    + "and direct placeholder decoration"
            )
        }

        if let scenario = AXCodexScenarioCatalog.composerScenario(id: scenarioID) {
            let composer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
            let value = try AXCodexLiveAXDriver.requiredStringValue(composer, kAXValueAttribute as String)
            guard let prefixOffset = AXCodexScenarioCatalog.controlledDraftPrefixOffset(
                observedValue: value,
                expectedDraft: scenario.draft
            ) else {
                throw AXProbeToolError(
                    "\(scenarioID) validation failed: AXValue does not exactly match its catalogued fixture"
                )
            }
            let observedRange = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            )
            if composerPhase == .value {
                return LiveValidationReport(
                    scenarioID: scenarioID,
                    observedUTF16Length: value.utf16.count,
                    selectedRange: observedRange,
                    evidence: "exact catalogued AXValue committed"
                )
            }
            let expectedSelection = try AXCodexScenarioCatalog.adjustedSelection(
                scenario: scenario,
                prefixOffset: prefixOffset
            )
            guard let range = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            ), AXCodexScenarioCatalog.rangesEqual(range, expectedSelection) else {
                let focused = AXCodexLiveAXDriver.boolAttribute(
                    composer,
                    kAXFocusedAttribute as String
                ).map(String.init) ?? "unavailable"
                throw AXProbeToolError(
                    "\(scenarioID) validation failed: expected selection "
                        + "\(AXCodexScenarioCatalog.rangeDescription(expectedSelection)), observed "
                        + (AXProbeArchive.cfRangeAttribute(
                            composer,
                            kAXSelectedTextRangeAttribute as String
                        ).map(AXCodexScenarioCatalog.rangeDescription)
                            ?? "unavailable")
                        + ", focused=\(focused)"
                )
            }
            return LiveValidationReport(
                scenarioID: scenarioID,
                observedUTF16Length: value.utf16.count,
                selectedRange: range,
                evidence: "exact catalogued AXValue and selection \(AXCodexScenarioCatalog.rangeDescription(range))"
            )
        }

        if scenarioID == emptyAnnotationAuthoringScenarioID
            || scenarioID == editEmptyAnnotationAuthoringScenarioID
            || scenarioID == absentAnnotationAuthoringScenarioID
            || AXCodexScenarioCatalog.annotationAuthoringScenario(id: scenarioID) != nil {
            return try validateLiveAnnotationAuthoringScenario(
                host: host,
                scenarioID: scenarioID,
                phase: composerPhase
            )
        }

        if scenarioID == collapsedAnnotationsScenarioID
            || scenarioID == expandedAnnotationsScenarioID {
            let expectedExpanded = scenarioID == expandedAnnotationsScenarioID
            guard let focusedWindow = host.focusedWindow else {
                throw AXProbeToolError(
                    "\(scenarioID) validation failed: the focused Codex window is unavailable"
                )
            }
            let buttons = AXCodexLiveSurfaceReader.annotationButtons(in: focusedWindow)
            let matches = buttons.filter {
                AXCodexLiveAXDriver.boolAttribute($0, kAXExpandedAttribute as String) == expectedExpanded
            }
            guard buttons.count == 1, matches.count == 1,
                  let title = AXProbeArchive.stringAttribute(
                    matches[0],
                    kAXTitleAttribute as String
                  ) else {
                throw AXProbeToolError(
                    "\(scenarioID) validation failed: expected exactly one annotation-count "
                        + "AXPopUpButton with AXExpanded=\(expectedExpanded)"
                )
            }
            return LiveValidationReport(
                scenarioID: scenarioID,
                observedUTF16Length: 0,
                selectedRange: nil,
                evidence: "\(title) AXExpanded=\(expectedExpanded)"
            )
        }

        throw AXProbeToolError(
            "scenario '\(scenarioID)' has no Codex live-state validator",
            exitCode: 2
        )
    }

    static func validateLiveAnnotationAuthoringScenario(
        host: AXCodexLiveHost,
        scenarioID: String,
        phase: ComposerValidationPhase
    ) throws -> LiveValidationReport {
        let mainComposer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
        try AXCodexLiveSurfaceReader.requireProvenEmptyMainComposer(mainComposer)
        guard let focusedWindow = host.focusedWindow else {
            throw AXProbeToolError(
                "\(scenarioID) validation failed: focused Codex window unavailable"
            )
        }

        if scenarioID == absentAnnotationAuthoringScenarioID {
            let wrapperCount =
                AXCodexLiveSurfaceReader.annotationAuthoringWrappers(in: focusedWindow).count
            let editorCount =
                AXCodexLiveSurfaceReader.annotationAuthoringNoteEditors(in: focusedWindow).count
            let attachmentCount =
                AXCodexLiveSurfaceReader.pendingAnnotationAttachmentRemoveButtons(
                    in: focusedWindow,
                    near: mainComposer
                ).count
            guard wrapperCount == 0, editorCount == 0,
                  attachmentCount == 0 else {
                throw AXProbeToolError(
                    "\(scenarioID) validation failed: expected wrapper/Note "
                        + "editor/pending attachment counts 0/0/0, observed "
                        + "\(wrapperCount)/\(editorCount)/\(attachmentCount)"
                )
            }
            let value = try AXCodexLiveAXDriver.requiredStringValue(
                mainComposer,
                kAXValueAttribute as String
            )
            return LiveValidationReport(
                scenarioID: scenarioID,
                observedUTF16Length: value.utf16.count,
                selectedRange: AXProbeArchive.cfRangeAttribute(
                    mainComposer,
                    kAXSelectedTextRangeAttribute as String
                ),
                evidence:
                    "authoring wrapper, Note editor, and pending annotation "
                    + "attachment absent; main composer exact-empty"
            )
        }

        let surface = try AXCodexLiveSurfaceReader.requireAnnotationAuthoringSurface(in: host)
        let value = try AXCodexLiveAXDriver.requiredStringValue(
            surface.editor,
            kAXValueAttribute as String
        )
        guard let selectedRange = AXProbeArchive.cfRangeAttribute(
            surface.editor,
            kAXSelectedTextRangeAttribute as String
        ), AXCodexLiveAXDriver.boolAttribute(
            surface.editor,
            kAXFocusedAttribute as String
        ) == true, AXCodexLiveSurfaceReader.hasDOMComposerFocus(surface.editor) else {
            throw AXProbeToolError(
                "\(scenarioID) validation failed: the exact Note editor is "
                    + "not AX- and ProseMirror-focused with a readable selection"
            )
        }

        if scenarioID == editEmptyAnnotationAuthoringScenarioID {
            guard surface.mode == .edit,
                  AXCodexScenarioCatalog.isProvenEmptyAnnotationAuthoringEditor(
                      value: value,
                      selectedRange: selectedRange,
                      hasVisualPlaceholder:
                          AXCodexLiveSurfaceReader.hasAnnotationAuthoringPlaceholder(in: surface.editor)
                  ),
                  surface.saveButton.flatMap({
                      AXCodexLiveAXDriver.boolAttribute($0, kAXEnabledAttribute as String)
                  }) == false else {
                throw AXProbeToolError(
                    "\(scenarioID) validation failed: expected the exact empty "
                        + "edit surface with Delete/Dictate/Cancel and disabled "
                        + "Save controls"
                )
            }
            return LiveValidationReport(
                scenarioID: scenarioID,
                observedUTF16Length: value.utf16.count,
                selectedRange: selectedRange,
                evidence:
                    "focused empty Note editor in exact existing-annotation "
                    + "edit mode"
            )
        }

        if scenarioID == emptyAnnotationAuthoringScenarioID {
            let submissionIsAbsentOrDisabled = [
                surface.saveButton,
                surface.commentButton,
            ].compactMap { $0 }.allSatisfy {
                AXCodexLiveAXDriver.boolAttribute($0, kAXEnabledAttribute as String) == false
            }
            guard surface.mode == .createEmpty,
                  AXCodexScenarioCatalog.isProvenEmptyAnnotationAuthoringEditor(
                value: value,
                selectedRange: selectedRange,
                hasVisualPlaceholder:
                    AXCodexLiveSurfaceReader.hasAnnotationAuthoringPlaceholder(in: surface.editor)
            ), submissionIsAbsentOrDisabled else {
                throw AXProbeToolError(
                    "\(scenarioID) validation failed: expected the exact visual "
                        + "placeholder, selection 0+0, and absent or disabled "
                        + "submission"
                )
            }
            return LiveValidationReport(
                scenarioID: scenarioID,
                observedUTF16Length: value.utf16.count,
                selectedRange: selectedRange,
                evidence:
                    "focused Note editor with exact optional-comment placeholder; "
                    + "catalogued annotation popup shape and exact "
                    + "available controls"
            )
        }

        guard let scenario = AXCodexScenarioCatalog.annotationAuthoringScenario(id: scenarioID),
              let prefixOffset = AXCodexScenarioCatalog.controlledDraftPrefixOffset(
                observedValue: value,
                expectedDraft: scenario.draft
              ) else {
            throw AXProbeToolError(
                "\(scenarioID) validation failed: Note AXValue does not exactly "
                    + "match a catalogued annotation comment"
            )
        }
        let enabledSubmissionControls = [
            surface.saveButton,
            surface.commentButton,
        ].compactMap { $0 }.filter {
            AXCodexLiveAXDriver.boolAttribute($0, kAXEnabledAttribute as String) == true
                && AXProbeArchive.actionNames($0).contains(
                    kAXPressAction as String
                )
        }
        guard surface.mode == .createDraft,
              enabledSubmissionControls.count == 1 else {
            throw AXProbeToolError(
                "\(scenarioID) validation failed: expected exact create-draft "
                    + "controls and one enabled Comment submission; found "
                    + "\(enabledSubmissionControls.count)"
            )
        }
        if phase != .value {
            let expectedRange = try AXCodexScenarioCatalog.adjustedSelection(
                scenario: scenario,
                prefixOffset: prefixOffset
            )
            guard AXCodexScenarioCatalog.rangesEqual(selectedRange, expectedRange) else {
                throw AXProbeToolError(
                    "\(scenarioID) validation failed: expected selection "
                        + "\(AXCodexScenarioCatalog.rangeDescription(expectedRange)), observed "
                        + "\(AXCodexScenarioCatalog.rangeDescription(selectedRange))"
                )
            }
        }
        return LiveValidationReport(
            scenarioID: scenarioID,
            observedUTF16Length: value.utf16.count,
            selectedRange: selectedRange,
            evidence:
                "focused Note editor with exact catalogued multiline AXValue"
                    + (phase == .value
                        ? ""
                        : " and selection \(AXCodexScenarioCatalog.rangeDescription(selectedRange))")
        )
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

}
