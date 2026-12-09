import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// Owns bounded response-annotation and annotation-authoring automation.
enum AXCodexAnnotationAutomation {
    typealias AnnotationPreparationPhase =
        AXCodexScenarioValidator.AnnotationPreparationPhase
    typealias AnnotationAuthoringPreparationPhase =
        AXCodexScenarioValidator.AnnotationAuthoringPreparationPhase
    typealias AnnotationAuthoringRecoveryPhase =
        AXCodexScenarioValidator.AnnotationAuthoringRecoveryPhase
    typealias AnnotationAuthoringRecoveryReport =
        AXCodexScenarioValidator.AnnotationAuthoringRecoveryReport
    private typealias AnnotationAuthoringSurface =
        AXCodexAnnotationAuthoringSurface
    private typealias LiveCodexHost = AXCodexLiveHost

    private struct AnnotationAuthoringAttachmentRemovalProof {
        let processIdentifier: pid_t
        let controlledScenarioID: String
        let removeButton: AXUIElement
    }

    private struct MultipleAnnotationProbeScope {
        let processIdentifier: pid_t
        let focusedWindow: AXUIElement
    }

    private enum AnnotationAuthoringRecoveryState {
        case alreadyAbsent
        case removable(AnnotationAuthoringAttachmentRemovalProof)
    }

    private static let emptyAnnotationAuthoringScenarioID =
        AXCodexScenarioCatalog.emptyAnnotationAuthoringScenarioID
    private static let annotationAuthoringSourceText =
        AXCodexScenarioCatalog.annotationAuthoringSourceText
    private static let controlledAnnotationTypingPrefix =
        AXCodexScenarioCatalog.controlledAnnotationTypingPrefix
    private static let multipleAnnotationAuthoringSourceTexts =
        AXCodexScenarioCatalog.multipleAnnotationAuthoringSourceTexts

    static func prepareResponseAnnotations(
        phase: AnnotationPreparationPhase
    ) throws -> String {
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        guard let focusedWindow = host.focusedWindow else {
            throw AXProbeToolError(
                "annotation preparation requires a focused Codex window"
            )
        }
        let buttons = AXCodexLiveSurfaceReader.annotationButtons(in: focusedWindow)
        guard buttons.count == 1, let button = buttons.first else {
            throw AXProbeToolError(
                "annotation preparation requires exactly one numeric annotation-count "
                    + "AXPopUpButton; found \(buttons.count)"
            )
        }
        guard let title = AXProbeArchive.stringAttribute(
            button,
            kAXTitleAttribute as String
        ), AXCodexScenarioCatalog.isAnnotationCountTitle(title),
        AXCodexLiveAXDriver.boolAttribute(button, "AXHasPopup") == true,
        AXProbeArchive.stringAttribute(button, "AXPopupValue") == "dialog",
        let isExpanded = AXCodexLiveAXDriver.boolAttribute(button, kAXExpandedAttribute as String),
        AXProbeArchive.actionNames(button).contains(kAXPressAction as String) else {
            throw AXProbeToolError(
                "annotation preparation refused: exact pop-up role/capability proof is incomplete"
            )
        }

        switch phase {
        case .expand:
            guard !isExpanded else {
                throw AXProbeToolError(
                    "annotation expansion refused: the exact annotation-count pop-up is already expanded"
                )
            }
        case .collapse:
            guard isExpanded else {
                return title
            }
        }

        let status = AXUIElementPerformAction(
            button,
            kAXPressAction as CFString
        )
        guard status == .success else {
            throw AXProbeToolError(
                "annotation \(phase.rawValue) request failed: "
                    + AXProbeArchive.statusDescription(status)
            )
        }
        return title
    }

    private static func typePlainAnnotationDraftIfReady(
        expectedScope: MultipleAnnotationProbeScope? = nil
    ) throws -> String {
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        _ = try requireFocusedWindow(
            in: host,
            matching: expectedScope,
            operation: "annotation authoring type-plain"
        )
        let mainComposer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
        try AXCodexLiveSurfaceReader.requireProvenEmptyMainComposer(mainComposer)
        let surface = try AXCodexLiveSurfaceReader.requireAnnotationAuthoringSurface(in: host)
        let editorValue = try AXCodexLiveAXDriver.requiredStringValue(
            surface.editor,
            kAXValueAttribute as String
        )
        guard surface.mode == .createEmpty,
              let selectedRange = AXProbeArchive.cfRangeAttribute(
                  surface.editor,
                  kAXSelectedTextRangeAttribute as String
              ),
              AXCodexLiveSurfaceReader.hasDOMComposerFocus(surface.editor),
              AXCodexLiveAXDriver.boolAttribute(
                surface.editor,
                kAXFocusedAttribute as String
              ) == true,
              AXCodexScenarioCatalog.isProvenEmptyAnnotationAuthoringEditor(
                value: editorValue,
                selectedRange: selectedRange,
                hasVisualPlaceholder:
                    AXCodexLiveSurfaceReader.hasAnnotationAuthoringPlaceholder(
                        in: surface.editor
                    )
              ) else {
            throw AXProbeToolError(
                "annotation authoring type-plain refused: the exact Note "
                    + "editor is not proven focused and empty"
            )
        }
        try AXCodexLiveAXDriver.physicallyTypePlainText(
            controlledAnnotationTypingPrefix
        )
        for _ in 0..<20 {
            usleep(25_000)
            let observedValue = try AXCodexLiveAXDriver.requiredStringValue(
                surface.editor,
                kAXValueAttribute as String
            )
            if AXCodexScenarioCatalog.controlledDraftPrefixOffset(
                observedValue: observedValue,
                expectedDraft: controlledAnnotationTypingPrefix
            ) != nil {
                return controlledAnnotationTypingPrefix
            }
        }
        throw AXProbeToolError(
            "annotation authoring type-plain did not commit the exact "
                + "controlled prefix within 500 ms"
        )
    }

    /// Creates a bounded number of pending response annotations without
    /// sending the task. The final popup is left open for capture or live
    /// SpellType verification.
    private static func prepareMultipleAnnotationAuthoring(
        targetCount: Int
    ) throws -> String {
        guard (2...AXCodexScenarioCatalog.maximumControlledAnnotationCount)
                .contains(targetCount),
              multipleAnnotationAuthoringSourceTexts.count >= targetCount else {
            throw AXProbeToolError(
                "multiple annotation authoring requires 2..."
                    + "\(AXCodexScenarioCatalog.maximumControlledAnnotationCount) "
                    + "catalogued sources"
            )
        }
        let scope = try requireMultipleAnnotationProbeStartsAbsent()
        var provenPendingCount = 0
        var attemptedPendingCount = 0
        do {
            for sourceIndex in 0..<targetCount {
                attemptedPendingCount = sourceIndex + 1
                let selectedSourceText = try prepareAnnotationAuthoring(
                    phase: .dragSource,
                    scenarioID: nil,
                    waitMilliseconds: 0,
                    selectionSourceText:
                        multipleAnnotationAuthoringSourceTexts[sourceIndex],
                    expectedPendingAnnotationCount: sourceIndex,
                    expectedScope: scope
                )
                let openedAnnotationCount = sourceIndex + 1
                provenPendingCount = openedAnnotationCount
                if openedAnnotationCount == targetCount {
                    return selectedSourceText
                }
                _ = try typePlainAnnotationDraftIfReady(
                    expectedScope: scope
                )
                try commitControlledAnnotation(
                    expectedPendingCount: openedAnnotationCount,
                    expectedScope: scope
                )
            }
            preconditionFailure("bounded annotation loop did not return")
        } catch let preparationError {
            do {
                try recoverMultipleAnnotationProbeState(
                    ownedPendingCount: provenPendingCount,
                    attemptedPendingCount: attemptedPendingCount,
                    expectedScope: scope
                )
            } catch let recoveryError {
                let preparationMessage =
                    (preparationError as? AXProbeToolError)?.message
                        ?? preparationError.localizedDescription
                let recoveryMessage =
                    (recoveryError as? AXProbeToolError)?.message
                        ?? recoveryError.localizedDescription
                throw AXProbeToolError(
                    "multi-annotation preparation failed: "
                        + "\(preparationMessage); controlled cleanup failed: "
                        + recoveryMessage
                )
            }
            throw preparationError
        }
    }

    private static func requireMultipleAnnotationProbeStartsAbsent()
        throws -> MultipleAnnotationProbeScope
    {
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let composer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
        try AXCodexLiveSurfaceReader.requireProvenEmptyMainComposer(composer)
        guard let window = host.focusedWindow,
              AXCodexLiveSurfaceReader.annotationAuthoringWrappers(
                  in: window
              ).isEmpty,
              AXCodexLiveSurfaceReader.annotationAuthoringEditors(
                  in: window
              ).isEmpty,
              AXCodexLiveSurfaceReader
                .pendingAnnotationAttachmentRemoveButtons(
                    in: window,
                    near: composer
                ).isEmpty else {
            throw AXProbeToolError(
                "multiple annotation probe requires an exact absent authoring "
                    + "state before it can own recovery"
            )
        }
        return MultipleAnnotationProbeScope(
            processIdentifier: host.processIdentifier,
            focusedWindow: window
        )
    }

    private static func requireFocusedWindow(
        in host: LiveCodexHost,
        matching expectedScope: MultipleAnnotationProbeScope?,
        operation: String
    ) throws -> AXUIElement {
        guard let focusedWindow = host.focusedWindow else {
            throw AXProbeToolError(
                "\(operation) requires a focused Codex window"
            )
        }
        if let expectedScope {
            guard host.processIdentifier == expectedScope.processIdentifier,
                  AXProbeArchive.elementsEqual(
                      focusedWindow,
                      expectedScope.focusedWindow
                  ) else {
                throw AXProbeToolError(
                    "\(operation) refused a different Codex process or "
                        + "focused window"
                )
            }
        }
        return focusedWindow
    }

    private static func pendingAnnotationCountMatches(
        _ expectedCount: Int,
        in window: AXUIElement,
        near composer: AXUIElement
    ) -> Bool {
        if expectedCount == 0 {
            return AXCodexLiveSurfaceReader
                .pendingAnnotationAttachmentRemoveButtons(
                    in: window,
                    near: composer
                ).isEmpty
        }
        return AXCodexLiveSurfaceReader.pendingAnnotationAttachmentCount(
            in: window,
            near: composer
        ) == expectedCount
    }

    private static func commitControlledAnnotation(
        expectedPendingCount: Int,
        expectedScope: MultipleAnnotationProbeScope
    ) throws {
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let focusedWindow = try requireFocusedWindow(
            in: host,
            matching: expectedScope,
            operation: "controlled annotation commit"
        )
        let composer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
        try AXCodexLiveSurfaceReader.requireProvenEmptyMainComposer(composer)
        let surface = try AXCodexLiveSurfaceReader
            .requireAnnotationAuthoringSurface(in: host)
        let value = try AXCodexLiveAXDriver.requiredStringValue(
            surface.editor,
            kAXValueAttribute as String
        )
        guard surface.mode == .createDraft,
              pendingAnnotationCountMatches(
                  expectedPendingCount,
                  in: focusedWindow,
                  near: composer
              ),
              AXCodexScenarioCatalog.controlledDraftPrefixOffset(
                  observedValue: value,
                  expectedDraft: controlledAnnotationTypingPrefix
              ) != nil,
              let commentButton = surface.commentButton,
              AXCodexLiveAXDriver.boolAttribute(
                  commentButton,
                  kAXEnabledAttribute as String
              ) == true,
              AXProbeArchive.actionNames(commentButton).contains(
                  kAXPressAction as String
              ) else {
            throw AXProbeToolError(
                "controlled response annotation is not ready to commit"
            )
        }
        let status = AXUIElementPerformAction(
            commentButton,
            kAXPressAction as CFString
        )
        guard status == .success else {
            throw AXProbeToolError(
                "controlled annotation commit failed: "
                    + AXProbeArchive.statusDescription(status)
            )
        }
        for _ in 0..<20 {
            usleep(25_000)
            let settled = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
            let settledComposer = try AXCodexLiveSurfaceReader.requireComposer(
                in: settled
            )
            let settledWindow = try requireFocusedWindow(
                in: settled,
                matching: expectedScope,
                operation: "controlled annotation commit settlement"
            )
            if AXCodexLiveSurfaceReader.annotationAuthoringWrappers(
                   in: settledWindow
               ).isEmpty,
               AXCodexLiveSurfaceReader.annotationAuthoringEditors(
                   in: settledWindow
               ).isEmpty,
               pendingAnnotationCountMatches(
                   expectedPendingCount,
                   in: settledWindow,
                   near: settledComposer
               ) {
                return
            }
        }
        throw AXProbeToolError(
            "controlled annotation did not settle at pending count "
                + "\(expectedPendingCount) within 500 ms"
        )
    }

    private static func recoverMultipleAnnotationProbeState(
        ownedPendingCount: Int,
        attemptedPendingCount: Int,
        expectedScope: MultipleAnnotationProbeScope
    ) throws {
        let initialHost = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let initialWindow = try requireFocusedWindow(
            in: initialHost,
            matching: expectedScope,
            operation: "multi-annotation cleanup"
        )
        let composer = try AXCodexLiveSurfaceReader.requireComposer(
            in: initialHost
        )
        try AXCodexLiveSurfaceReader.requireProvenEmptyMainComposer(composer)
        let initialWrappers =
            AXCodexLiveSurfaceReader.annotationAuthoringWrappers(
                in: initialWindow
            )
        let initialEditors =
            AXCodexLiveSurfaceReader.annotationAuthoringEditors(
                in: initialWindow
            )
        let initialControls =
            AXCodexLiveSurfaceReader.pendingAnnotationAttachmentRemoveButtons(
                in: initialWindow,
                near: composer
            )
        let initialObservedCount =
            AXCodexLiveSurfaceReader.pendingAnnotationAttachmentCount(
                in: initialWindow,
                near: composer
            )
        if initialWrappers.isEmpty, initialEditors.isEmpty,
           initialControls.isEmpty {
            return
        }
        let initialObservedDescription = initialObservedCount.map {
            String($0)
        } ?? "unavailable"
        guard ownedPendingCount > 0 else {
            throw AXProbeToolError(
                "multi-annotation cleanup refused: attempted pending count "
                    + "\(attemptedPendingCount), but no pending count was "
                    + "proven; observed non-absent count "
                    + initialObservedDescription
            )
        }
        guard initialObservedCount == ownedPendingCount else {
            throw AXProbeToolError(
                "multi-annotation cleanup refused: owned pending count "
                    + "\(ownedPendingCount), attempted "
                    + "\(attemptedPendingCount), observed "
                    + initialObservedDescription
            )
        }
        if !initialWrappers.isEmpty || !initialEditors.isEmpty {
            guard !initialWrappers.isEmpty, !initialEditors.isEmpty else {
                throw AXProbeToolError(
                    "multi-annotation recovery refused: wrapper/editor "
                        + "state is incomplete"
                )
            }
            _ = try requestSafeAnnotationAuthoringRecovery(
                expectedPendingCount: ownedPendingCount,
                expectedScope: expectedScope
            )
            return
        }
        guard initialControls.count == 1 else {
            throw AXProbeToolError(
                "multi-annotation cleanup refused: owned pending count "
                    + "\(ownedPendingCount) has "
                    + "\(initialControls.count) removal controls"
            )
        }

        // Re-resolve immediately before the destructive press. The exact
        // pending count is the ownership token established by this invocation;
        // a different count fails closed instead of broadening cleanup.
        let mutationHost = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let mutationWindow = try requireFocusedWindow(
            in: mutationHost,
            matching: expectedScope,
            operation: "multi-annotation cleanup before removal"
        )
        let mutationComposer = try AXCodexLiveSurfaceReader.requireComposer(
            in: mutationHost
        )
        try AXCodexLiveSurfaceReader.requireProvenEmptyMainComposer(
            mutationComposer
        )
        let mutationWrappers =
            AXCodexLiveSurfaceReader.annotationAuthoringWrappers(
                in: mutationWindow
            )
        let mutationEditors =
            AXCodexLiveSurfaceReader.annotationAuthoringEditors(
                in: mutationWindow
            )
        let mutationControls =
            AXCodexLiveSurfaceReader.pendingAnnotationAttachmentRemoveButtons(
                in: mutationWindow,
                near: mutationComposer
            )
        let mutationObservedCount =
            AXCodexLiveSurfaceReader.pendingAnnotationAttachmentCount(
                in: mutationWindow,
                near: mutationComposer
            )
        if mutationWrappers.isEmpty, mutationEditors.isEmpty,
           mutationControls.isEmpty {
            return
        }
        let mutationObservedDescription = mutationObservedCount.map {
            String($0)
        } ?? "unavailable"
        guard mutationWrappers.isEmpty,
              mutationEditors.isEmpty,
              mutationObservedCount == ownedPendingCount,
              mutationControls.count == 1,
              let removeButton = mutationControls.first,
              AXCodexLiveAXDriver.boolAttribute(
                  removeButton,
                  kAXEnabledAttribute as String
              ) == true,
              AXProbeArchive.actionNames(removeButton).contains(
                  kAXPressAction as String
              ) else {
            throw AXProbeToolError(
                "multi-annotation cleanup refused before removal: owned "
                    + "count \(ownedPendingCount), observed "
                    + mutationObservedDescription
            )
        }
        let status = AXUIElementPerformAction(
            removeButton,
            kAXPressAction as CFString
        )
        guard status == .success else {
            throw AXProbeToolError(
                "multi-annotation attachment removal failed: "
                    + AXProbeArchive.statusDescription(status)
            )
        }
    }

    static func prepareAnnotationAuthoring(
        phase: AnnotationAuthoringPreparationPhase,
        scenarioID: String?,
        waitMilliseconds: Int = 0,
        annotationCount: Int = 1
    ) throws -> String {
        guard (1...AXCodexScenarioCatalog.maximumControlledAnnotationCount)
                .contains(annotationCount) else {
            throw AXProbeToolError(
                "annotation count is outside the controlled 1..."
                    + "\(AXCodexScenarioCatalog.maximumControlledAnnotationCount) "
                    + "range",
                exitCode: 2
            )
        }
        guard phase == .dragSource || annotationCount == 1 else {
            throw AXProbeToolError(
                "annotation count is supported only for drag-source",
                exitCode: 2
            )
        }
        if phase == .dragSource && annotationCount > 1 {
            guard scenarioID == nil else {
                throw AXProbeToolError(
                    "multi-annotation drag-source does not accept "
                        + "--scenario",
                    exitCode: 2
                )
            }
            return try prepareMultipleAnnotationAuthoring(
                targetCount: annotationCount
            )
        }
        return try prepareAnnotationAuthoring(
            phase: phase,
            scenarioID: scenarioID,
            waitMilliseconds: waitMilliseconds,
            selectionSourceText: annotationAuthoringSourceText,
            expectedPendingAnnotationCount: 0,
            expectedScope: nil
        )
    }

    private static func prepareAnnotationAuthoring(
        phase: AnnotationAuthoringPreparationPhase,
        scenarioID: String?,
        waitMilliseconds: Int,
        selectionSourceText: String,
        expectedPendingAnnotationCount: Int,
        expectedScope: MultipleAnnotationProbeScope?
    ) throws -> String {
        if phase == .inspect {
            let inspectedScenarioID =
                scenarioID ?? emptyAnnotationAuthoringScenarioID
            let report = try AXCodexLiveScenarioValidator.validateLiveAnnotationAuthoringScenario(
                host: AXCodexLiveSurfaceReader.resolveLiveCodexHost(),
                scenarioID: inspectedScenarioID,
                phase: .complete
            )
            return report.evidence
        }

        if phase == .typePlain || phase == .typePlainWhenReady {
            guard scenarioID == nil else {
                throw AXProbeToolError(
                    "annotation authoring type-plain does not accept --scenario",
                    exitCode: 2
                )
            }
            let deadline = DispatchTime.now().uptimeNanoseconds +
                UInt64(max(0, waitMilliseconds)) * 1_000_000
            while true {
                do {
                    return try typePlainAnnotationDraftIfReady()
                } catch {
                    guard phase == .typePlainWhenReady,
                          DispatchTime.now().uptimeNanoseconds <
                            deadline else {
                        throw error
                    }
                    usleep(5_000)
                }
            }
        }

        if phase == .value || phase == .selection {
            guard let scenarioID,
                  let scenario = AXCodexScenarioCatalog.annotationAuthoringScenario(
                    id: scenarioID
                  ) else {
                throw AXProbeToolError(
                    "annotation authoring \(phase.rawValue) requires an exact "
                        + "catalogued multiline authoring scenario",
                    exitCode: 2
                )
            }
            let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
            let mainComposer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
            try AXCodexLiveSurfaceReader.requireProvenEmptyMainComposer(mainComposer)
            let surface = try AXCodexLiveSurfaceReader.requireAnnotationAuthoringSurface(in: host)
            let editorValue = try AXCodexLiveAXDriver.requiredStringValue(
                surface.editor,
                kAXValueAttribute as String
            )
            guard AXCodexLiveSurfaceReader.hasDOMComposerFocus(surface.editor),
                  AXCodexLiveAXDriver.boolAttribute(
                    surface.editor,
                    kAXFocusedAttribute as String
                  ) == true else {
                throw AXProbeToolError(
                    "annotation authoring \(phase.rawValue) refused: the exact "
                        + "Note editor does not have AX and ProseMirror focus"
                )
            }

            if phase == .value {
                guard surface.mode == .createEmpty,
                      let range = AXProbeArchive.cfRangeAttribute(
                    surface.editor,
                    kAXSelectedTextRangeAttribute as String
                ), AXCodexScenarioCatalog.isProvenEmptyAnnotationAuthoringEditor(
                    value: editorValue,
                    selectedRange: range,
                    hasVisualPlaceholder:
                        AXCodexLiveSurfaceReader.hasAnnotationAuthoringPlaceholder(
                            in: surface.editor
                        )
                ) else {
                    throw AXProbeToolError(
                        "annotation authoring value refused: the exact Note "
                            + "editor is not proven empty"
                    )
                }
                guard AXProbeArchive.isSettable(
                    surface.editor,
                    kAXSelectedTextRangeAttribute as String
                ), let zeroRange = AXProbeArchive.axValue(
                    for: CFRange(location: 0, length: 0)
                ) else {
                    throw AXProbeToolError(
                        "annotation authoring value refused: "
                            + "AXSelectedTextRange is not settable"
                    )
                }
                let rangeStatus = AXUIElementSetAttributeValue(
                    surface.editor,
                    kAXSelectedTextRangeAttribute as CFString,
                    zeroRange
                )
                guard rangeStatus == .success else {
                    throw AXProbeToolError(
                        "failed to request annotation comment selection 0+0: "
                            + AXProbeArchive.statusDescription(rangeStatus)
                    )
                }
                guard AXProbeArchive.isSettable(
                    surface.editor,
                    kAXValueAttribute as String
                ) else {
                    throw AXProbeToolError(
                        "annotation authoring value refused: AXValue is not settable"
                    )
                }
                let valueStatus = AXUIElementSetAttributeValue(
                    surface.editor,
                    kAXValueAttribute as CFString,
                    AXCodexScenarioCatalog.axWritableDraft(scenario.draft) as CFString
                )
                guard valueStatus == .success else {
                    throw AXProbeToolError(
                        "failed to request catalogued annotation comment AXValue: "
                            + AXProbeArchive.statusDescription(valueStatus)
                    )
                }
                return scenario.id
            }

            guard surface.mode == .createDraft,
                  let prefixOffset = AXCodexScenarioCatalog.controlledDraftPrefixOffset(
                observedValue: editorValue,
                expectedDraft: scenario.draft
            ) else {
                throw AXProbeToolError(
                    "annotation authoring selection refused: the Note editor "
                        + "does not exactly match its catalogued draft"
                )
            }
            let selection = try AXCodexScenarioCatalog.adjustedSelection(
                scenario: scenario,
                prefixOffset: prefixOffset
            )
            try AXCodexLiveAXDriver.requestSelectedTextRange(
                selection,
                controlledUTF16Length: editorValue.utf16.count,
                composer: surface.editor
            )
            return "\(scenario.id) \(AXCodexScenarioCatalog.rangeDescription(selection))"
        }

        guard scenarioID == nil else {
            throw AXProbeToolError(
                "annotation authoring \(phase.rawValue) does not accept "
                    + "--scenario",
                exitCode: 2
            )
        }
        switch phase {
        case .dragSource, .scrollSource, .selectSource:
            let initialHost = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
            let initialFocusedWindow = try requireFocusedWindow(
                in: initialHost,
                matching: expectedScope,
                operation: "annotation authoring selection"
            )
            if let runningApplication = NSRunningApplication(
                processIdentifier: initialHost.processIdentifier
            ) {
                _ = runningApplication.activate(
                    options: [.activateAllWindows]
                )
            }
            if AXProbeArchive.actionNames(initialFocusedWindow).contains(
                   kAXRaiseAction as String
               ) {
                let raiseStatus = AXUIElementPerformAction(
                    initialFocusedWindow,
                    kAXRaiseAction as CFString
                )
                guard raiseStatus == .success else {
                    throw AXProbeToolError(
                        "annotation authoring selection failed to raise the proven "
                            + "Codex window: "
                            + AXProbeArchive.statusDescription(raiseStatus)
                    )
                }
            }

            // Activation can replace Chromium AX objects. Re-resolve every
            // element and re-prove the empty main composer before selecting
            // any assistant-authored text.
            let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
            let focusedWindow = try requireFocusedWindow(
                in: host,
                matching: expectedScope,
                operation: "annotation authoring selection after activation"
            )
            let composer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
            let composerValue = try AXCodexLiveAXDriver.requiredStringValue(
                composer,
                kAXValueAttribute as String
            )
            guard let composerRange = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            ), AXCodexScenarioCatalog.isProvenEmptyComposer(
                value: composerValue,
                selectedRange: composerRange,
                hasEmptyPlaceholderDecoration:
                    AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(in: composer)
            ) else {
                throw AXProbeToolError(
                    "annotation authoring selection refused: the main Codex "
                        + "composer is not proven empty"
                )
            }
            guard AXCodexLiveSurfaceReader.annotationAuthoringWrappers(in: focusedWindow).isEmpty,
                  AXCodexLiveSurfaceReader.annotationAuthoringEditors(in: focusedWindow).isEmpty,
                  pendingAnnotationCountMatches(
                      expectedPendingAnnotationCount,
                      in: focusedWindow,
                      near: composer
                  ) else {
                throw AXProbeToolError(
                    "annotation authoring selection refused: expected no open "
                        + "Note editor and \(expectedPendingAnnotationCount) "
                        + "pending annotations"
                )
            }
            let sourceMatches = AXCodexLiveAXDriver.descendants(
                of: focusedWindow,
                role: kAXStaticTextRole as String,
                nodeBudget: 20_000
            ).filter {
                AXProbeArchive.stringValueAttribute(
                    $0,
                    kAXValueAttribute as String
                ) == selectionSourceText
            }
            guard sourceMatches.count == 1, let source = sourceMatches.first else {
                throw AXProbeToolError(
                    "annotation authoring selection requires exactly one proven "
                        + "assistant source sentence; found \(sourceMatches.count)"
                )
            }
            if phase == .scrollSource {
                guard AXProbeArchive.actionNames(source).contains(
                    "AXScrollToVisible"
                ) else {
                    throw AXProbeToolError(
                        "annotation authoring source has no AXScrollToVisible action"
                    )
                }
                let status = AXUIElementPerformAction(
                    source,
                    "AXScrollToVisible" as CFString
                )
                guard status == .success else {
                    throw AXProbeToolError(
                        "annotation authoring source scroll failed: "
                            + AXProbeArchive.statusDescription(status)
                    )
                }
                return selectionSourceText
            }
            guard let webArea = AXCodexLiveAXDriver.ancestor(
                of: source,
                role: "AXWebArea",
                maxDepth: 40
            ) else {
                throw AXProbeToolError(
                    "annotation authoring selection could not prove the source "
                        + "inside a Codex AXWebArea"
                )
            }
            if phase == .dragSource {
                guard AXProbeArchive.actionNames(source).contains(
                    "AXScrollToVisible"
                ) else {
                    throw AXProbeToolError(
                        "annotation authoring drag source has no "
                            + "AXScrollToVisible action"
                    )
                }
                let scrollStatus = AXUIElementPerformAction(
                    source,
                    "AXScrollToVisible" as CFString
                )
                guard scrollStatus == .success else {
                    throw AXProbeToolError(
                        "annotation authoring drag source scroll failed: "
                            + AXProbeArchive.statusDescription(scrollStatus)
                    )
                }
                usleep(150_000)

                // Tool-call cards can move the live transcript between
                // short-lived probe invocations. Scroll, re-resolve, drag, and
                // click Add to chat in this one process so the source cannot
                // move between those phases.
                let dragHost = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
                let dragWindow = try requireFocusedWindow(
                    in: dragHost,
                    matching: expectedScope,
                    operation: "annotation authoring drag after scrolling"
                )
                let dragComposer = try AXCodexLiveSurfaceReader.requireComposer(in: dragHost)
                try AXCodexLiveSurfaceReader.requireProvenEmptyMainComposer(dragComposer)
                guard AXCodexLiveSurfaceReader.annotationAuthoringWrappers(
                          in: dragWindow
                      ).isEmpty,
                      AXCodexLiveSurfaceReader.annotationAuthoringEditors(
                          in: dragWindow
                      ).isEmpty,
                      pendingAnnotationCountMatches(
                          expectedPendingAnnotationCount,
                          in: dragWindow,
                          near: dragComposer
                      ) else {
                    throw AXProbeToolError(
                        "annotation authoring drag state changed after scrolling"
                    )
                }
                let dragSourceMatches = AXCodexLiveAXDriver.descendants(
                    of: dragWindow,
                    role: kAXStaticTextRole as String,
                    nodeBudget: 20_000
                ).filter {
                    AXProbeArchive.stringValueAttribute(
                        $0,
                        kAXValueAttribute as String
                    ) == selectionSourceText
                }
                guard dragSourceMatches.count == 1,
                      let dragSource = dragSourceMatches.first,
                      let dragWebArea = AXCodexLiveAXDriver.ancestor(
                          of: dragSource,
                          role: "AXWebArea",
                          maxDepth: 40
                      ),
                      let dragSourceMarkerRange = try? AXCodexLiveAXDriver.textMarkerRange(
                          for: dragSource,
                          in: dragWebArea
                      ),
                      case .success(let markerBoundsValue) =
                        AXProbeArchive.parameterizedAttributeValue(
                            dragWebArea,
                            name: "AXBoundsForTextMarkerRange",
                            parameter: dragSourceMarkerRange
                        ),
                      let sourceFrame =
                        AXProbeArchive.rect(from: markerBoundsValue),
                      let dragEndpoints = try?
                        AXCodexLiveAXDriver.textSelectionDragEndpoints(
                            for: dragSourceMarkerRange,
                            in: dragWebArea
                        ),
                      let windowFrame = AXProbeArchive.frame(of: dragWindow),
                      sourceFrame.width >= 40,
                      sourceFrame.width <= 1_200,
                      sourceFrame.height >= 12,
                      sourceFrame.height <= 60,
                      sourceFrame.x >= windowFrame.x,
                      sourceFrame.y >= windowFrame.y,
                      sourceFrame.x + sourceFrame.width
                        <= windowFrame.x + windowFrame.width,
                      sourceFrame.y + sourceFrame.height
                        <= windowFrame.y + windowFrame.height,
                      AXCodexLiveAXDriver.point(
                          dragEndpoints.start,
                          isInside: windowFrame
                      ),
                      AXCodexLiveAXDriver.point(
                          dragEndpoints.end,
                          isInside: windowFrame
                      ) else {
                    throw AXProbeToolError(
                        "annotation authoring drag refused: the exact source "
                            + "does not have safe visible focused-window bounds"
                    )
                }
                let selectedText = try AXCodexLiveAXDriver.dragTextSelection(
                    from: dragEndpoints.start,
                    to: dragEndpoints.end,
                    expectedSelectedText: selectionSourceText,
                    selectedTextBeforeMouseUp: {
                        let selectedRange = try AXCodexLiveAXDriver.selectedTextMarkerRange(
                            in: dragWebArea
                        )
                        return try AXCodexLiveAXDriver.string(
                            forTextMarkerRange: selectedRange,
                            in: dragWebArea
                        )
                    }
                )
                let selectionHost = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
                let selectionWindow = try requireFocusedWindow(
                    in: selectionHost,
                    matching: expectedScope,
                    operation: "annotation authoring Add to chat action"
                )
                let addToChatButtons = AXCodexLiveSurfaceReader.selectedTextAddToChatButtons(
                    in: selectionWindow,
                    near: sourceFrame
                )
                guard addToChatButtons.count == 1,
                      let addToChatButton = addToChatButtons.first,
                      AXProbeArchive.actionNames(addToChatButton).contains(
                          kAXPressAction as String
                      ),
                      let addToChatFrame =
                        AXProbeArchive.frame(of: addToChatButton),
                      let selectionWindowFrame =
                        AXProbeArchive.frame(of: selectionWindow) else {
                    throw AXProbeToolError(
                        "annotation authoring selection requires exactly one "
                            + "proven selected-text Add to chat action; found "
                            + "\(addToChatButtons.count)"
                    )
                }
                try AXCodexLiveAXDriver.physicallyClick(
                    frame: addToChatFrame,
                    inside: selectionWindowFrame,
                    controlName: "Add to chat"
                )
                for _ in 0..<10 {
                    usleep(30_000)
                    let settledHost = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
                    let settledWindow = try requireFocusedWindow(
                        in: settledHost,
                        matching: expectedScope,
                        operation: "annotation authoring popup settlement"
                    )
                    if !AXCodexLiveSurfaceReader.annotationAuthoringWrappers(
                           in: settledWindow
                       ).isEmpty {
                        break
                    }
                }
                let settledHost = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
                let settledWindow = try requireFocusedWindow(
                    in: settledHost,
                    matching: expectedScope,
                    operation: "annotation authoring popup validation"
                )
                _ = try AXCodexLiveScenarioValidator.validateLiveAnnotationAuthoringScenario(
                    host: settledHost,
                    scenarioID: emptyAnnotationAuthoringScenarioID,
                    phase: .complete
                )
                let settledComposer = try AXCodexLiveSurfaceReader
                    .requireComposer(in: settledHost)
                guard pendingAnnotationCountMatches(
                          expectedPendingAnnotationCount + 1,
                          in: settledWindow,
                          near: settledComposer
                      ) else {
                    throw AXProbeToolError(
                        "annotation authoring popup did not advance to the "
                            + "expected pending annotation count"
                    )
                }
                return selectedText
            }
            let markerRange = try AXCodexLiveAXDriver.textMarkerRange(
                for: source,
                in: webArea
            )
            let selectedText = try AXCodexLiveAXDriver.string(
                forTextMarkerRange: markerRange,
                in: webArea
            )
            guard selectedText == selectionSourceText else {
                throw AXProbeToolError(
                    "annotation authoring selection refused: the text-marker "
                        + "range does not exactly match the catalogued source"
                )
            }
            guard AXProbeArchive.isSettable(
                webArea,
                "AXSelectedTextMarkerRange"
            ) else {
                throw AXProbeToolError(
                    "annotation authoring selection refused: "
                        + "AXSelectedTextMarkerRange is not settable"
                )
            }
            let status = AXUIElementSetAttributeValue(
                webArea,
                "AXSelectedTextMarkerRange" as CFString,
                markerRange
            )
            guard status == .success else {
                throw AXProbeToolError(
                    "annotation authoring selection failed: "
                        + AXProbeArchive.statusDescription(status)
                )
            }
            return selectionSourceText
        case .inspect, .selection, .typePlain, .typePlainWhenReady, .value:
            preconditionFailure("handled before trigger preparation")
        }
    }

    static func requestSafeAnnotationAuthoringRecovery()
        throws -> AnnotationAuthoringRecoveryReport
    {
        try requestSafeAnnotationAuthoringRecovery(
            expectedPendingCount: nil,
            expectedScope: nil
        )
    }

    private static func requestSafeAnnotationAuthoringRecovery(
        expectedPendingCount: Int?,
        expectedScope: MultipleAnnotationProbeScope?
    ) throws -> AnnotationAuthoringRecoveryReport {
        let initialState = try annotationAuthoringRecoveryState(
            in: AXCodexLiveSurfaceReader.resolveLiveCodexHost(),
            expectedPendingCount: expectedPendingCount,
            expectedScope: expectedScope
        )
        guard case .removable(let initialProof) = initialState else {
            return AnnotationAuthoringRecoveryReport(
                phase: .alreadyAbsent,
                controlledScenarioID: nil
            )
        }

        // Chromium can replace its AX objects while this short-lived recovery
        // process is running. Re-resolve the host and require the same exact
        // controlled scenario immediately before the destructive press.
        let mutationState = try annotationAuthoringRecoveryState(
            in: AXCodexLiveSurfaceReader.resolveLiveCodexHost(),
            expectedPendingCount: expectedPendingCount,
            expectedScope: expectedScope
        )
        guard case .removable(let mutationProof) = mutationState else {
            return AnnotationAuthoringRecoveryReport(
                phase: .alreadyAbsent,
                controlledScenarioID: nil
            )
        }
        guard mutationProof.processIdentifier ==
                initialProof.processIdentifier,
              mutationProof.controlledScenarioID ==
                initialProof.controlledScenarioID else {
            throw AXProbeToolError(
                "annotation authoring recovery refused: controlled scenario "
                    + "provenance changed before attachment removal"
            )
        }
        let status = AXUIElementPerformAction(
            mutationProof.removeButton,
            kAXPressAction as CFString
        )
        guard status == .success else {
            throw AXProbeToolError(
                "annotation authoring attachment removal failed: "
                    + AXProbeArchive.statusDescription(status)
            )
        }
        return AnnotationAuthoringRecoveryReport(
            phase: .requestedAttachmentRemoval,
            controlledScenarioID: mutationProof.controlledScenarioID
        )
    }

    private static func annotationAuthoringRecoveryState(
        in host: LiveCodexHost,
        expectedPendingCount: Int?,
        expectedScope: MultipleAnnotationProbeScope?
    ) throws -> AnnotationAuthoringRecoveryState {
        let focusedWindow = try requireFocusedWindow(
            in: host,
            matching: expectedScope,
            operation: "annotation authoring recovery"
        )
        let mainComposer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
        try AXCodexLiveSurfaceReader.requireProvenEmptyMainComposer(mainComposer)
        let wrappers = AXCodexLiveSurfaceReader.annotationAuthoringWrappers(in: focusedWindow)
        let noteEditors = AXCodexLiveSurfaceReader.annotationAuthoringEditors(in: focusedWindow)
        let attachmentRemoveButtons =
            AXCodexLiveSurfaceReader.pendingAnnotationAttachmentRemoveButtons(
                in: focusedWindow,
                near: mainComposer
            )

        if wrappers.isEmpty && noteEditors.isEmpty
            && attachmentRemoveButtons.isEmpty
        {
            return .alreadyAbsent
        }

        if let expectedPendingCount {
            guard expectedPendingCount > 0,
                  AXCodexLiveSurfaceReader.pendingAnnotationAttachmentCount(
                      in: focusedWindow,
                      near: mainComposer
                  ) == expectedPendingCount else {
                throw AXProbeToolError(
                    "annotation authoring recovery refused: pending count "
                        + "does not match owned count "
                        + "\(expectedPendingCount)"
                )
            }
        }

        guard !wrappers.isEmpty, !noteEditors.isEmpty else {
            throw AXProbeToolError(
                "annotation authoring recovery refused: wrapper/editor/pending "
                    + "attachment counts \(wrappers.count)/\(noteEditors.count)/"
                    + "\(attachmentRemoveButtons.count) do not prove an exact "
                    + "controlled scenario; no attachment action was performed"
            )
        }

        let surface = try AXCodexLiveSurfaceReader.requireAnnotationAuthoringSurface(in: host)
        let controlledScenarioID =
            try controlledAnnotationAuthoringRecoveryScenarioID(
                for: surface
            )
        guard attachmentRemoveButtons.count == 1,
              let attachmentRemoveButton = attachmentRemoveButtons.first,
              AXCodexLiveAXDriver.boolAttribute(
                  attachmentRemoveButton,
                  kAXEnabledAttribute as String
              ) == true,
              AXProbeArchive.actionNames(attachmentRemoveButton).contains(
                kAXPressAction as String
              ) else {
            throw AXProbeToolError(
                "annotation authoring recovery refused: expected exactly one "
                    + "enabled pending-annotation removal control; found "
                    + "\(attachmentRemoveButtons.count)"
            )
        }
        return .removable(AnnotationAuthoringAttachmentRemovalProof(
            processIdentifier: host.processIdentifier,
            controlledScenarioID: controlledScenarioID,
            removeButton: attachmentRemoveButton
        ))
    }

    private static func controlledAnnotationAuthoringRecoveryScenarioID(
        for surface: AnnotationAuthoringSurface
    ) throws -> String {
        let editorValue = try AXCodexLiveAXDriver.requiredStringValue(
            surface.editor,
            kAXValueAttribute as String
        )
        guard let selectedRange = AXProbeArchive.cfRangeAttribute(
            surface.editor,
            kAXSelectedTextRangeAttribute as String
        ) else {
            throw AXProbeToolError(
                "annotation authoring recovery refused: Note selection "
                    + "is unavailable"
            )
        }
        if AXCodexScenarioCatalog.isProvenEmptyAnnotationAuthoringEditor(
            value: editorValue,
            selectedRange: selectedRange,
            hasVisualPlaceholder:
                AXCodexLiveSurfaceReader.hasAnnotationAuthoringPlaceholder(in: surface.editor)
        ) {
            guard surface.mode == .createEmpty else {
                throw AXProbeToolError(
                    "annotation authoring recovery refused: an empty Note "
                        + "editor does not have exact create-empty controls"
                )
            }
            return emptyAnnotationAuthoringScenarioID
        }
        if surface.mode == .createDraft,
           AXCodexScenarioCatalog.controlledDraftPrefixOffset(
               observedValue: editorValue,
               expectedDraft: controlledAnnotationTypingPrefix
           ) != nil,
           selectedRange.location >= 0,
           selectedRange.length >= 0,
           selectedRange.location + selectedRange.length
                <= editorValue.utf16.count {
            return "openai.codex.annotation-authoring.type-plain"
        }
        if let scenario = AXCodexScenarioCatalog.annotationAuthoringRecoveryScenario(
            value: editorValue,
            selectedRange: selectedRange
        ), surface.mode == .createDraft {
            return scenario.id
        }
        throw AXProbeToolError(
            "annotation authoring recovery refused: the Note editor is "
                + "neither proven empty nor an exact catalogued fixture"
        )
    }

}
