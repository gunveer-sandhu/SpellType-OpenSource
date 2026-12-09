import AppKit
import ApplicationServices
import CoreFoundation
import CryptoKit
import Foundation

private final class AXCodexInteractionInputOwnershipState {
    // Mirrors SpellTypeEventUserData.generatedBySpellType without making the
    // standalone development tool depend on the production input module.
    static let generatedBySpellType: Int64 =
        0x4C43_4F4D_504C

    private(set) var observedUnownedInput = false

    func revokeOwnership() {
        observedUnownedInput = true
    }

    func observe(
        eventType: CGEventType,
        event: CGEvent
    ) {
        if eventType == .tapDisabledByTimeout ||
            eventType == .tapDisabledByUserInput {
            observedUnownedInput = true
            return
        }
        let sourceUserData = event.getIntegerValueField(
            .eventSourceUserData
        )
        guard sourceUserData ==
                AXCodexLiveAXDriver.controlledProbeEventUserData ||
                sourceUserData == Self.generatedBySpellType else {
            observedUnownedInput = true
            return
        }
    }
}

private final class AXCodexInteractionInputOwnershipMonitor {
    private let state: AXCodexInteractionInputOwnershipState
    private let eventTaps: [CFMachPort]
    private let runLoopSources: [CFRunLoopSource]
    private let runLoop: CFRunLoop

    private static let callback: CGEventTapCallBack = {
        _, eventType, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let state = Unmanaged<
            AXCodexInteractionInputOwnershipState
        >.fromOpaque(userInfo).takeUnretainedValue()
        state.observe(
            eventType: eventType,
            event: event
        )
        return Unmanaged.passUnretained(event)
    }

    init() throws {
        let state = AXCodexInteractionInputOwnershipState()
        let observedEventTypes: [CGEventType] = [
            .keyDown,
            .keyUp,
            .flagsChanged,
            .leftMouseDown,
            .leftMouseUp,
            .rightMouseDown,
            .rightMouseUp,
            .otherMouseDown,
            .otherMouseUp,
            .mouseMoved,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .scrollWheel,
        ]
        let eventMask = observedEventTypes.reduce(
            CGEventMask(0)
        ) { mask, eventType in
            mask | (CGEventMask(1) << CGEventMask(eventType.rawValue))
        }
        var eventTaps: [CFMachPort] = []
        var runLoopSources: [CFRunLoopSource] = []
        for tapLocation: CGEventTapLocation in [
            .cghidEventTap,
            .cgSessionEventTap,
        ] {
            guard let eventTap = CGEvent.tapCreate(
                tap: tapLocation,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: eventMask,
                callback: Self.callback,
                userInfo:
                    Unmanaged.passUnretained(state).toOpaque()
            ), let runLoopSource =
                CFMachPortCreateRunLoopSource(
                    kCFAllocatorDefault,
                    eventTap,
                    0
                ) else {
                for eventTap in eventTaps {
                    CFMachPortInvalidate(eventTap)
                }
                throw AXProbeToolError(
                    "Codex interaction refused: paired HID/session input "
                        + "ownership monitoring could not start"
                )
            }
            eventTaps.append(eventTap)
            runLoopSources.append(runLoopSource)
        }
        self.state = state
        self.eventTaps = eventTaps
        self.runLoopSources = runLoopSources
        runLoop = CFRunLoopGetCurrent()
        for (eventTap, runLoopSource) in zip(
            eventTaps,
            runLoopSources
        ) {
            CFRunLoopAddSource(
                runLoop,
                runLoopSource,
                .commonModes
            )
            CGEvent.tapEnable(
                tap: eventTap,
                enable: true
            )
        }
        drain()
    }

    deinit {
        for (eventTap, runLoopSource) in zip(
            eventTaps,
            runLoopSources
        ) {
            CGEvent.tapEnable(
                tap: eventTap,
                enable: false
            )
            CFRunLoopRemoveSource(
                runLoop,
                runLoopSource,
                .commonModes
            )
            CFMachPortInvalidate(eventTap)
        }
    }

    var observedOnlyOwnedInput: Bool {
        drain()
        return !state.observedUnownedInput
    }

    func drain() {
        for _ in 0..<32 {
            let result = CFRunLoopRunInMode(
                .defaultMode,
                0.001,
                true
            )
            guard result == .handledSource else {
                return
            }
        }
        // A saturated callback budget cannot prove that an unowned event is
        // not still queued behind generated input. Fail closed.
        state.revokeOwnership()
    }
}

/// Owns bounded preparation and recovery mutations for the main Codex composer.
enum AXCodexComposerAutomation {
    typealias ComposerPreparationPhase =
        AXCodexScenarioValidator.ComposerPreparationPhase
    typealias ComposerRecoveryReport =
        AXCodexScenarioValidator.ComposerRecoveryReport

    enum InteractionPhase: String, CaseIterable {
        case rapidDoubleTab = "rapid-double-tab"
        case rapidTripleTab = "rapid-triple-tab"
        case heldTabAutorepeat = "held-tab-autorepeat"
        case tabImmediateBackspace = "tab-immediate-backspace"
        case backspaceAfterConfirmation = "backspace-after-confirmation"
        case typeExpectedPrefix = "type-expected-prefix"
        case backspaceExpectedPrefixOnce = "backspace-expected-prefix-once"
        case backspaceExpectedPrefixTwice = "backspace-expected-prefix-twice"
        case windowResizeAssessment = "window-resize-assessment"
    }

    enum InteractionRecoveryPhase: String {
        case alreadyEmpty
        case selectAllRequested
        case deleteRequested
    }

    enum PlannedInteractionAction: Equatable {
        case tabTap
        case tabDown
        case tabAutorepeat
        case tabUp
        case backspaceTap
        case plainText(String)
    }

    struct InteractionPlan: Equatable {
        let phase: InteractionPhase
        let actions: [PlannedInteractionAction]
        let maximumIntervalMilliseconds: Int?
        let requiresControlledExtension: Bool
        let expectedPrefix: String?
        let unsupportedReason: String?
    }

    struct InteractionReport {
        let scenarioID: String
        let phase: InteractionPhase
        let actionCount: Int
        let observedIntervalsMilliseconds: [Double]
        let recoveryReceipt: InteractionRecoveryReceipt?
        let automaticRecoveryPhase: InteractionRecoveryPhase?
    }

    struct InteractionRecoveryReceipt {
        let processIdentifier: pid_t
        let observedValueSHA256: String
        let issuedUptimeNanoseconds: UInt64
    }

    enum CataloguedAutocompleteMutation: String, Equatable {
        case appendAtEnd
        case replaceTerminalSelection
    }

    struct CataloguedAutocompleteRetrigger: Equatable {
        let sourceScenarioID: String
        let mutation: CataloguedAutocompleteMutation
        let inputText: String
        let resultingEndCaretScenarioID: String
    }

    struct ControlledInteractionValidationReport {
        let scenarioID: String
        let state: String
        let controlledSuffixUTF16Length: Int
        let selectedRange: CFRange
    }

    struct InteractionRecoveryReport {
        let scenarioID: String?
        let phase: InteractionRecoveryPhase
    }

    static let windowResizeAssessment =
        "live narrow/widen is refused: the encyclopedia has no catalogued "
            + "Codex window position/size fixture, no stable AX window token "
            + "that survives a separate recovery invocation, and no proven "
            + "multi-display restoration rule. Mutating AXPosition or AXSize "
            + "could therefore leave user-owned window geometry changed."

    private enum RequiredInteractionState {
        case exactFixture
        case exactSuffix(String)
        case controlledExtension(requireNonempty: Bool)
        case controlledRecoveryProvenanceWithAnyValidSelection
        case controlledRecoveryProvenanceWithFullSelection
    }

    private struct InteractionScope {
        let processIdentifier: pid_t
        let focusedWindow: AXUIElement
        let composer: AXUIElement
        let scenario: AXCodexScenarioCatalog.ComposerScenario
    }

    private struct InteractionTargetProof {
        let selectedRange: CFRange
        let controlledSuffix: String
        let observedValueSHA256: String
        let observedValueUTF16Length: Int
    }

    private static let rapidInputMaximumIntervalMilliseconds = 50
    private static let finalHIDDrainMicroseconds: useconds_t =
        100_000
    // This exceeds the observed model p95 and the prior latest-character
    // latency maximum. It is a receipt-safety gate, not interaction evidence.
    private static let recoveryReceiptStabilityNanoseconds: UInt64 =
        750_000_000
    private static let recoveryReceiptTimeoutNanoseconds: UInt64 =
        5_000_000_000
    private static let recoveryReceiptMaximumAgeNanoseconds: UInt64 =
        60 * 1_000_000_000
    // A full-value selection is a fail-closed recovery intermediate: the
    // receipt-bound value has not changed, and no deletion can occur without
    // re-proving that exact selection. Keep a bounded grace period so a build
    // or runtime input-barrier recovery cannot strand probe-owned text merely
    // because the ordinary receipt window elapsed.
    private static let selectedRecoveryReceiptMaximumAgeNanoseconds: UInt64 =
        15 * 60 * 1_000_000_000
    private static let recoveryReceiptPollMicroseconds: useconds_t =
        25_000
    private static let supportedInteractionScenarioIDs: Set<String> = [
        AXCodexScenarioCatalog.existingDraftComposerScenarioID,
        AXCodexScenarioCatalog.autocompleteSeedComposerScenarioID,
        AXCodexScenarioCatalog.multilineDraftEndCaretScenarioID,
    ]

    static func supportsInteractionScenario(
        _ scenarioID: String
    ) -> Bool {
        supportedInteractionScenarioIDs.contains(scenarioID)
    }

    static func prepareCataloguedComposerScenario(
        scenarioID: String,
        phase: ComposerPreparationPhase
    ) throws -> CFRange? {
        guard let scenario = AXCodexScenarioCatalog.composerScenario(id: scenarioID) else {
            throw AXProbeToolError(
                "prepare-codex-scenario refuses non-catalogued scenario '\(scenarioID)'",
                exitCode: 2
            )
        }
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let composer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
        let currentValue = try AXCodexLiveAXDriver.requiredStringValue(
            composer,
            kAXValueAttribute as String
        )

        switch phase {
        case .focus:
            guard let currentRange = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            ), AXCodexScenarioCatalog.isProvenEmptyComposer(
                value: currentValue,
                selectedRange: currentRange,
                hasEmptyPlaceholderDecoration:
                    AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(in: composer)
            ) else {
                throw AXProbeToolError(
                    "focus preparation refused: composer must be proven empty "
                        + "with selection 0+0"
                )
            }
            if AXCodexLiveSurfaceReader.hasDOMComposerFocus(composer) {
                return nil
            }
            if let runningApplication = NSRunningApplication(
                processIdentifier: host.processIdentifier
            ) {
                _ = runningApplication.activate(
                    options: [.activateAllWindows]
                )
            }
            if let focusedWindow = host.focusedWindow,
               AXProbeArchive.actionNames(focusedWindow).contains(
                   kAXRaiseAction as String
               ) {
                let raiseStatus = AXUIElementPerformAction(
                    focusedWindow,
                    kAXRaiseAction as CFString
                )
                guard raiseStatus == .success else {
                    throw AXProbeToolError(
                        "failed to raise the proven Codex window: "
                            + AXProbeArchive.statusDescription(raiseStatus)
                    )
                }
            }
            guard AXProbeArchive.actionNames(composer).contains(
                kAXPressAction as String
            ) else {
                throw AXProbeToolError(
                    "focus preparation refused: exact composer has no AXPress action"
                )
            }
            let pressStatus = AXUIElementPerformAction(
                composer,
                kAXPressAction as CFString
            )
            guard pressStatus == .success else {
                throw AXProbeToolError(
                    "failed to request exact Codex composer focus: "
                    + AXProbeArchive.statusDescription(pressStatus)
                )
            }
            if AXProbeArchive.isSettable(
                composer,
                kAXFocusedAttribute as String
            ) {
                let focusStatus = AXUIElementSetAttributeValue(
                    composer,
                    kAXFocusedAttribute as CFString,
                    kCFBooleanTrue
                )
                guard focusStatus == .success else {
                    throw AXProbeToolError(
                        "failed to request AX focus for the proven composer: "
                            + AXProbeArchive.statusDescription(focusStatus)
                    )
                }
            }
            return nil

        case .value:
            guard let currentRange = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            ), AXCodexScenarioCatalog.isProvenEmptyComposer(
                value: currentValue,
                selectedRange: currentRange,
                hasEmptyPlaceholderDecoration:
                    AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(in: composer)
            ) else {
                throw AXProbeToolError(
                    "value preparation refused: composer must be proven empty with selection 0+0"
                )
            }
            guard AXCodexLiveSurfaceReader.hasDOMComposerFocus(composer) else {
                throw AXProbeToolError(
                    "value preparation refused: run the separate focus phase first"
                )
            }
            guard let focusedRange = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            ), AXCodexScenarioCatalog.isProvenEmptyComposer(
                value: try AXCodexLiveAXDriver.requiredStringValue(
                    composer,
                    kAXValueAttribute as String
                ),
                selectedRange: focusedRange,
                hasEmptyPlaceholderDecoration:
                    AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(in: composer)
            ) else {
                throw AXProbeToolError(
                    "value preparation refused: composer changed while focus was requested"
                )
            }
            guard AXProbeArchive.isSettable(
                composer,
                kAXSelectedTextRangeAttribute as String
            ), let zeroRange = AXProbeArchive.axValue(
                for: CFRange(location: 0, length: 0)
            ) else {
                throw AXProbeToolError(
                    "value preparation refused: AXSelectedTextRange is not settable"
                )
            }
            let rangeStatus = AXUIElementSetAttributeValue(
                composer,
                kAXSelectedTextRangeAttribute as CFString,
                zeroRange
            )
            guard rangeStatus == .success else {
                throw AXProbeToolError(
                    "failed to request catalogued Codex selection 0+0 before AXValue: "
                        + AXProbeArchive.statusDescription(rangeStatus)
                )
            }
            guard let reassertedRange = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            ), AXCodexScenarioCatalog.isProvenEmptyComposer(
                value: try AXCodexLiveAXDriver.requiredStringValue(
                    composer,
                    kAXValueAttribute as String
                ),
                selectedRange: reassertedRange,
                hasEmptyPlaceholderDecoration:
                    AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(in: composer)
            ) else {
                throw AXProbeToolError(
                    "value preparation refused: composer changed before AXValue write"
                )
            }
            guard AXProbeArchive.isSettable(composer, kAXValueAttribute as String) else {
                throw AXProbeToolError("value preparation refused: AXValue is not settable")
            }
            let status = AXUIElementSetAttributeValue(
                composer,
                kAXValueAttribute as CFString,
                AXCodexScenarioCatalog.axWritableDraft(scenario.draft) as CFString
            )
            guard status == .success else {
                throw AXProbeToolError(
                    "failed to request catalogued Codex AXValue: "
                        + AXProbeArchive.statusDescription(status)
                )
            }
            return nil

        case .selection:
            guard AXCodexScenarioCatalog.controlledDraftPrefixOffset(
                observedValue: currentValue,
                expectedDraft: scenario.draft
            ) != nil else {
                throw AXProbeToolError(
                    "selection preparation refused: composer does not exactly match "
                    + "the catalogued \(scenarioID) value"
                )
            }
            if let runningApplication = NSRunningApplication(
                processIdentifier: host.processIdentifier
            ) {
                _ = runningApplication.activate(options: [.activateAllWindows])
            }
            if let focusedWindow = host.focusedWindow,
               AXProbeArchive.actionNames(focusedWindow).contains(
                   kAXRaiseAction as String
               ) {
                let raiseStatus = AXUIElementPerformAction(
                    focusedWindow,
                    kAXRaiseAction as CFString
                )
                guard raiseStatus == .success else {
                    throw AXProbeToolError(
                        "selection preparation failed to raise the proven Codex window: "
                            + AXProbeArchive.statusDescription(raiseStatus)
                    )
                }
            }
            guard AXCodexLiveAXDriver.boolAttribute(
                composer,
                kAXFocusedAttribute as String
            ) == true, AXCodexLiveSurfaceReader.hasDOMComposerFocus(composer) else {
                throw AXProbeToolError(
                    "selection preparation refused: the proven Codex composer "
                        + "does not retain AX and DOM focus after value preparation"
                )
            }
            let revalidatedValue = try AXCodexLiveAXDriver.requiredStringValue(
                composer,
                kAXValueAttribute as String
            )
            guard let prefixOffset = AXCodexScenarioCatalog.controlledDraftPrefixOffset(
                observedValue: revalidatedValue,
                expectedDraft: scenario.draft
            ) else {
                throw AXProbeToolError(
                    "selection preparation refused: controlled composer proof "
                        + "changed before selection mutation"
                )
            }
            let selection = try AXCodexScenarioCatalog.adjustedSelection(
                scenario: scenario,
                prefixOffset: prefixOffset
            )
            if let currentRange = AXProbeArchive.cfRangeAttribute(
                composer,
                kAXSelectedTextRangeAttribute as String
            ), AXCodexScenarioCatalog.rangesEqual(currentRange, selection) {
                return selection
            }
            try AXCodexLiveAXDriver.requestSelectedTextRange(
                selection,
                controlledUTF16Length: revalidatedValue.utf16.count,
                composer: composer
            )
            return selection
        }
    }

    static func cataloguedAutocompleteRetrigger(
        scenarioID: String
    ) -> CataloguedAutocompleteRetrigger? {
        switch scenarioID {
        case AXCodexScenarioCatalog
            .autocompleteSeedBeforeTerminalDScenarioID:
            return CataloguedAutocompleteRetrigger(
                sourceScenarioID: scenarioID,
                mutation: .appendAtEnd,
                inputText: "d",
                resultingEndCaretScenarioID:
                    AXCodexScenarioCatalog
                        .autocompleteSeedComposerScenarioID
            )
        case AXCodexScenarioCatalog
            .existingDraftFinalPeriodSelectionScenarioID:
            return CataloguedAutocompleteRetrigger(
                sourceScenarioID: scenarioID,
                mutation: .replaceTerminalSelection,
                inputText: ".",
                resultingEndCaretScenarioID:
                    AXCodexScenarioCatalog
                        .existingDraftComposerScenarioID
            )
        case AXCodexScenarioCatalog
            .autocompleteSeedTerminalDSelectionScenarioID:
            return CataloguedAutocompleteRetrigger(
                sourceScenarioID: scenarioID,
                mutation: .replaceTerminalSelection,
                inputText: "d",
                resultingEndCaretScenarioID:
                    AXCodexScenarioCatalog
                        .autocompleteSeedComposerScenarioID
            )
        case AXCodexScenarioCatalog
            .multilineDraftFinalPeriodSelectionScenarioID:
            return CataloguedAutocompleteRetrigger(
                sourceScenarioID: scenarioID,
                mutation: .replaceTerminalSelection,
                inputText: ".",
                resultingEndCaretScenarioID:
                    AXCodexScenarioCatalog
                        .multilineDraftEndCaretScenarioID
            )
        default:
            return nil
        }
    }

    static func retriggerCataloguedAutocomplete(
        scenarioID: String
    ) throws -> CataloguedAutocompleteRetrigger {
        guard let retrigger = cataloguedAutocompleteRetrigger(
            scenarioID: scenarioID
        ),
              let scenario = AXCodexScenarioCatalog.composerScenario(
                  id: scenarioID
              ),
              let resultingScenario =
                  AXCodexScenarioCatalog.composerScenario(
                      id: retrigger.resultingEndCaretScenarioID
                  ),
              retrigger.inputText.utf16.count == 1 else {
            throw AXProbeToolError(
                "Codex autocomplete retrigger accepts only a fixed, "
                    + "catalogued terminal-character input fixture",
                exitCode: 2
            )
        }
        let expectedResultingDraft: String
        switch retrigger.mutation {
        case .appendAtEnd:
            expectedResultingDraft =
                scenario.draft + retrigger.inputText
        case .replaceTerminalSelection:
            guard scenario.draft.hasSuffix(retrigger.inputText) else {
                throw AXProbeToolError(
                    "Codex autocomplete retrigger fixture has an invalid "
                        + "terminal replacement mapping",
                    exitCode: 2
                )
            }
            expectedResultingDraft = scenario.draft
        }
        guard expectedResultingDraft == resultingScenario.draft else {
            throw AXProbeToolError(
                "Codex autocomplete retrigger fixture does not produce "
                    + "its catalogued result",
                exitCode: 2
            )
        }
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let composer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
        let value = try AXCodexLiveAXDriver.requiredStringValue(
            composer,
            kAXValueAttribute as String
        )
        guard let prefixOffset = AXCodexScenarioCatalog.controlledDraftPrefixOffset(
            observedValue: value,
            expectedDraft: scenario.draft
        ) else {
            throw AXProbeToolError(
                "Codex autocomplete retrigger refused: composer does not "
                    + "exactly match the catalogued fixture"
            )
        }
        let expectedSelection = try AXCodexScenarioCatalog.adjustedSelection(
            scenario: scenario,
            prefixOffset: prefixOffset
        )
        let expectedSelectionIsValid: Bool
        switch retrigger.mutation {
        case .appendAtEnd:
            expectedSelectionIsValid =
                expectedSelection.length == 0 &&
                expectedSelection.location == value.utf16.count
        case .replaceTerminalSelection:
            let selectedText = (value as NSString).substring(
                with: NSRange(
                    location: expectedSelection.location,
                    length: expectedSelection.length
                )
            )
            expectedSelectionIsValid =
                expectedSelection.length == 1 &&
                expectedSelection.location + expectedSelection.length ==
                    value.utf16.count &&
                selectedText == retrigger.inputText
        }
        guard expectedSelectionIsValid else {
            throw AXProbeToolError(
                "Codex autocomplete retrigger refused: the catalogued "
                    + "selection does not match its typed input mutation"
            )
        }
        guard let selectedRange = AXProbeArchive.cfRangeAttribute(
            composer,
            kAXSelectedTextRangeAttribute as String
        ), AXCodexScenarioCatalog.rangesEqual(
            selectedRange,
            expectedSelection
        ), AXCodexLiveAXDriver.boolAttribute(
            composer,
            kAXFocusedAttribute as String
        ) == true, AXCodexLiveSurfaceReader.hasDOMComposerFocus(composer) else {
            throw AXProbeToolError(
                "Codex autocomplete retrigger refused: the exact fixture "
                    + "must retain its catalogued end selection plus AX and DOM focus"
            )
        }
        guard let runningApplication = NSRunningApplication(
            processIdentifier: host.processIdentifier
        ) else {
            throw AXProbeToolError(
                "Codex autocomplete retrigger could not resolve the running app"
            )
        }
        _ = runningApplication.activate(options: [.activateAllWindows])
        if let focusedWindow = host.focusedWindow,
           AXProbeArchive.actionNames(focusedWindow).contains(
               kAXRaiseAction as String
           ) {
            let status = AXUIElementPerformAction(
                focusedWindow,
                kAXRaiseAction as CFString
            )
            guard status == .success else {
                throw AXProbeToolError(
                    "Codex autocomplete retrigger failed to raise the proven "
                        + "Codex window: "
                        + AXProbeArchive.statusDescription(status)
                )
            }
        }
        let frontmostDeadline = Date().addingTimeInterval(1)
        while !codexProcessIsFrontmost(host.processIdentifier),
              Date() < frontmostDeadline {
            usleep(20_000)
        }
        let refreshedHost =
            try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let refreshedComposer =
            try AXCodexLiveSurfaceReader.requireComposer(in: refreshedHost)
        guard refreshedHost.processIdentifier == host.processIdentifier,
              let originalFocusedWindow = host.focusedWindow,
              let refreshedFocusedWindow = refreshedHost.focusedWindow,
              AXProbeArchive.elementsEqual(
                  originalFocusedWindow,
                  refreshedFocusedWindow
              ),
              AXProbeArchive.elementsEqual(composer, refreshedComposer),
              try AXCodexLiveAXDriver.requiredStringValue(
                  refreshedComposer,
                  kAXValueAttribute as String
              ) == value,
              let revalidatedRange = AXProbeArchive.cfRangeAttribute(
                  refreshedComposer,
                  kAXSelectedTextRangeAttribute as String
              ),
              AXCodexScenarioCatalog.rangesEqual(
                  revalidatedRange,
                  expectedSelection
              ),
              AXCodexLiveAXDriver.boolAttribute(
                  refreshedComposer,
                  kAXFocusedAttribute as String
              ) == true,
              AXCodexLiveSurfaceReader.hasDOMComposerFocus(
                  refreshedComposer
              ) else {
            throw AXProbeToolError(
                "Codex autocomplete retrigger refused: focus, value, or "
                    + "selection changed before physical input"
            )
        }
        if retrigger.mutation == .appendAtEnd {
            guard let webArea = AXCodexLiveAXDriver.ancestor(
                of: refreshedComposer,
                role: "AXWebArea",
                maxDepth: 40
            ),
                  let focusedWindowFrame =
                    AXProbeArchive.frame(of: refreshedFocusedWindow) else {
                throw AXProbeToolError(
                    "Codex autocomplete append retrigger could not prove "
                        + "end-caret or focused-window geometry"
                )
            }
            let terminalBounds =
                try AXCodexLiveAXDriver.terminalCharacterBounds(
                    for: refreshedComposer,
                    in: webArea
                )
            let clickFrame = Rect(
                x: terminalBounds.x + terminalBounds.width - 10,
                y: terminalBounds.y,
                width: 20,
                height: max(16, min(20, terminalBounds.height))
            )
            try AXCodexLiveAXDriver.physicallyClick(
                frame: clickFrame,
                inside: focusedWindowFrame,
                controlName: "catalogued composer end caret"
            )
            // Let the real pointer boundary invalidate, reacquire, and prepare
            // the exact prefix before measuring the terminal append.
            usleep(900_000)
            let settledHost =
                try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
            let settledComposer =
                try AXCodexLiveSurfaceReader.requireComposer(in: settledHost)
            guard settledHost.processIdentifier ==
                    refreshedHost.processIdentifier,
                  let settledFocusedWindow =
                    settledHost.focusedWindow,
                  AXProbeArchive.elementsEqual(
                    refreshedFocusedWindow,
                    settledFocusedWindow
                  ),
                  AXProbeArchive.elementsEqual(
                    refreshedComposer,
                    settledComposer
                  ),
                  try AXCodexLiveAXDriver.requiredStringValue(
                    settledComposer,
                    kAXValueAttribute as String
                  ) == value,
                  let settledRange = AXProbeArchive.cfRangeAttribute(
                    settledComposer,
                    kAXSelectedTextRangeAttribute as String
                  ),
                  AXCodexScenarioCatalog.rangesEqual(
                    settledRange,
                    expectedSelection
                  ),
                  AXCodexLiveAXDriver.boolAttribute(
                    settledComposer,
                    kAXFocusedAttribute as String
                  ) == true,
                  AXCodexLiveSurfaceReader.hasDOMComposerFocus(
                    settledComposer
                  ) else {
                throw AXProbeToolError(
                    "Codex autocomplete append retrigger refused: the "
                        + "physical end-caret focus did not settle onto the "
                        + "same exact fixture"
                )
            }
        }
        guard codexProcessIsFrontmost(
            refreshedHost.processIdentifier
        ) else {
            throw AXProbeToolError(
                "Codex autocomplete retrigger refused: Codex lost frontmost "
                    + "status immediately before physical input"
                )
        }
        try AXCodexLiveAXDriver.physicallyTypePlainText(
            retrigger.inputText
        )
        return retrigger
    }

    static func physicallySelectCataloguedTerminalCharacter(
        scenarioID: String
    ) throws -> String {
        guard scenarioID ==
                AXCodexScenarioCatalog
                    .autocompleteSeedComposerScenarioID,
              let sourceScenario =
                AXCodexScenarioCatalog.composerScenario(
                    id: scenarioID
                ),
              let selectionScenario =
                AXCodexScenarioCatalog.composerScenario(
                    id:
                        AXCodexScenarioCatalog
                            .autocompleteSeedTerminalDSelectionScenarioID
                ),
              sourceScenario.draft == selectionScenario.draft,
              sourceScenario.draft.hasSuffix("d") else {
            throw AXProbeToolError(
                "Codex terminal-character drag accepts only the fixed "
                    + "autocomplete seed end-caret fixture",
                exitCode: 2
            )
        }
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let composer =
            try AXCodexLiveSurfaceReader.requireComposer(in: host)
        let value = try AXCodexLiveAXDriver.requiredStringValue(
            composer,
            kAXValueAttribute as String
        )
        guard let prefixOffset =
                AXCodexScenarioCatalog.controlledDraftPrefixOffset(
                    observedValue: value,
                    expectedDraft: sourceScenario.draft
                ) else {
            throw AXProbeToolError(
                "Codex terminal-character drag refused: composer does not "
                    + "exactly match the catalogued seed"
            )
        }
        let sourceSelection =
            try AXCodexScenarioCatalog.adjustedSelection(
                scenario: sourceScenario,
                prefixOffset: prefixOffset
            )
        let expectedSelection =
            try AXCodexScenarioCatalog.adjustedSelection(
                scenario: selectionScenario,
                prefixOffset: prefixOffset
            )
        guard let selectedRange = AXProbeArchive.cfRangeAttribute(
            composer,
            kAXSelectedTextRangeAttribute as String
        ),
              AXCodexScenarioCatalog.rangesEqual(
                  selectedRange,
                  sourceSelection
              ),
              AXCodexLiveAXDriver.boolAttribute(
                  composer,
                  kAXFocusedAttribute as String
              ) == true,
              AXCodexLiveSurfaceReader.hasDOMComposerFocus(
                  composer
              ),
              let focusedWindow = host.focusedWindow,
              let windowFrame =
                AXProbeArchive.frame(of: focusedWindow),
              let webArea = AXCodexLiveAXDriver.ancestor(
                  of: composer,
                  role: "AXWebArea",
                  maxDepth: 40
              ) else {
            throw AXProbeToolError(
                "Codex terminal-character drag refused: source selection, "
                    + "focus, window, or web area is not proven"
            )
        }
        guard let runningApplication = NSRunningApplication(
            processIdentifier: host.processIdentifier
        ) else {
            throw AXProbeToolError(
                "Codex terminal-character drag could not resolve the running app"
            )
        }
        _ = runningApplication.activate(options: [.activateAllWindows])
        if AXProbeArchive.actionNames(focusedWindow).contains(
            kAXRaiseAction as String
        ) {
            let status = AXUIElementPerformAction(
                focusedWindow,
                kAXRaiseAction as CFString
            )
            guard status == .success else {
                throw AXProbeToolError(
                    "Codex terminal-character drag failed to raise the "
                        + "proven focused window"
                )
            }
        }
        let frontmostDeadline = Date().addingTimeInterval(1)
        while !codexProcessIsFrontmost(host.processIdentifier),
              Date() < frontmostDeadline {
            usleep(20_000)
        }
        let endpoints =
            try AXCodexLiveAXDriver
                .terminalCharacterSelectionDragEndpoints(
                    for: composer,
                    in: webArea
                )
        guard AXCodexLiveAXDriver.point(
            endpoints.start,
            isInside: windowFrame
        ),
              AXCodexLiveAXDriver.point(
                  endpoints.end,
                  isInside: windowFrame
              ),
              codexProcessIsFrontmost(
                  host.processIdentifier
              ) else {
            throw AXProbeToolError(
                "Codex terminal-character drag refused: fixed endpoints or "
                    + "frontmost process are not safe"
            )
        }
        _ = try AXCodexLiveAXDriver.dragTextSelection(
            from: endpoints.start,
            to: endpoints.end,
            expectedSelectedText: "d",
            selectedTextBeforeMouseUp: {
                let liveHost =
                    try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
                let liveComposer =
                    try AXCodexLiveSurfaceReader.requireComposer(
                        in: liveHost
                    )
                guard liveHost.processIdentifier ==
                        host.processIdentifier,
                      AXProbeArchive.elementsEqual(
                          composer,
                          liveComposer
                      ),
                      try AXCodexLiveAXDriver.requiredStringValue(
                          liveComposer,
                          kAXValueAttribute as String
                      ) == value,
                      let liveRange =
                        AXProbeArchive.cfRangeAttribute(
                            liveComposer,
                            kAXSelectedTextRangeAttribute as String
                        ),
                      liveRange.location >= 0,
                      liveRange.length >= 0,
                      liveRange.location + liveRange.length <=
                        value.utf16.count else {
                    throw AXProbeToolError(
                        "Codex terminal-character drag lost exact composer "
                            + "ownership before mouse-up"
                    )
                }
                return (value as NSString).substring(
                    with: NSRange(
                        location: liveRange.location,
                        length: liveRange.length
                    )
                )
            }
        )
        let settledHost =
            try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let settledComposer =
            try AXCodexLiveSurfaceReader.requireComposer(in: settledHost)
        guard settledHost.processIdentifier ==
                host.processIdentifier,
              AXProbeArchive.elementsEqual(
                  composer,
                  settledComposer
              ),
              try AXCodexLiveAXDriver.requiredStringValue(
                  settledComposer,
                  kAXValueAttribute as String
              ) == value,
              let settledRange = AXProbeArchive.cfRangeAttribute(
                  settledComposer,
                  kAXSelectedTextRangeAttribute as String
              ),
              AXCodexScenarioCatalog.rangesEqual(
                  settledRange,
                  expectedSelection
              ),
              AXCodexLiveAXDriver.boolAttribute(
                  settledComposer,
                  kAXFocusedAttribute as String
              ) == true,
              AXCodexLiveSurfaceReader.hasDOMComposerFocus(
                  settledComposer
              ) else {
            throw AXProbeToolError(
                "Codex terminal-character drag did not settle onto the exact "
                    + "catalogued terminal selection"
            )
        }
        return selectionScenario.id
    }

    static func interactionPlan(
        phase: InteractionPhase,
        expectedPrefix: String?
    ) throws -> InteractionPlan {
        switch phase {
        case .rapidDoubleTab:
            try requireNoExpectedPrefix(expectedPrefix, phase: phase)
            return InteractionPlan(
                phase: phase,
                actions: [.tabTap, .tabTap],
                maximumIntervalMilliseconds:
                    rapidInputMaximumIntervalMilliseconds,
                requiresControlledExtension: false,
                expectedPrefix: nil,
                unsupportedReason: nil
            )

        case .rapidTripleTab:
            try requireNoExpectedPrefix(expectedPrefix, phase: phase)
            return InteractionPlan(
                phase: phase,
                actions: [.tabTap, .tabTap, .tabTap],
                maximumIntervalMilliseconds:
                    rapidInputMaximumIntervalMilliseconds,
                requiresControlledExtension: false,
                expectedPrefix: nil,
                unsupportedReason: nil
            )

        case .heldTabAutorepeat:
            try requireNoExpectedPrefix(expectedPrefix, phase: phase)
            return InteractionPlan(
                phase: phase,
                actions: [
                    .tabDown,
                    .tabAutorepeat,
                    .tabAutorepeat,
                    .tabAutorepeat,
                    .tabUp,
                ],
                maximumIntervalMilliseconds:
                    rapidInputMaximumIntervalMilliseconds,
                requiresControlledExtension: false,
                expectedPrefix: nil,
                unsupportedReason: nil
            )

        case .tabImmediateBackspace:
            try requireNoExpectedPrefix(expectedPrefix, phase: phase)
            return InteractionPlan(
                phase: phase,
                actions: [.tabTap, .backspaceTap],
                maximumIntervalMilliseconds:
                    rapidInputMaximumIntervalMilliseconds,
                requiresControlledExtension: false,
                expectedPrefix: nil,
                unsupportedReason: nil
            )

        case .backspaceAfterConfirmation:
            try requireNoExpectedPrefix(expectedPrefix, phase: phase)
            return InteractionPlan(
                phase: phase,
                actions: [.backspaceTap],
                maximumIntervalMilliseconds: nil,
                requiresControlledExtension: true,
                expectedPrefix: nil,
                unsupportedReason: nil
            )

        case .typeExpectedPrefix:
            let prefix = try requirePlainExpectedPrefix(
                expectedPrefix,
                minimumCharacters: 2,
                phase: phase
            )
            return InteractionPlan(
                phase: phase,
                actions: [.plainText(prefix)],
                maximumIntervalMilliseconds: nil,
                requiresControlledExtension: false,
                expectedPrefix: prefix,
                unsupportedReason: nil
            )

        case .backspaceExpectedPrefixOnce:
            let prefix = try requirePlainExpectedPrefix(
                expectedPrefix,
                minimumCharacters: 1,
                phase: phase
            )
            return InteractionPlan(
                phase: phase,
                actions: [.backspaceTap],
                maximumIntervalMilliseconds: nil,
                requiresControlledExtension: true,
                expectedPrefix: prefix,
                unsupportedReason: nil
            )

        case .backspaceExpectedPrefixTwice:
            let prefix = try requirePlainExpectedPrefix(
                expectedPrefix,
                minimumCharacters: 2,
                phase: phase
            )
            return InteractionPlan(
                phase: phase,
                actions: [.backspaceTap, .backspaceTap],
                maximumIntervalMilliseconds: nil,
                requiresControlledExtension: true,
                expectedPrefix: prefix,
                unsupportedReason: nil
            )

        case .windowResizeAssessment:
            try requireNoExpectedPrefix(expectedPrefix, phase: phase)
            return InteractionPlan(
                phase: phase,
                actions: [],
                maximumIntervalMilliseconds: nil,
                requiresControlledExtension: false,
                expectedPrefix: nil,
                unsupportedReason: windowResizeAssessment
            )
        }
    }

    static func exerciseInteraction(
        scenarioID: String,
        phase: InteractionPhase,
        expectedPrefix: String?
    ) throws -> InteractionReport {
        _ = try requireInteractionScenario(
            scenarioID: scenarioID
        )
        let plan = try interactionPlan(
            phase: phase,
            expectedPrefix: expectedPrefix
        )
        guard plan.unsupportedReason == nil else {
            return InteractionReport(
                scenarioID: scenarioID,
                phase: phase,
                actionCount: 0,
                observedIntervalsMilliseconds: [],
                recoveryReceipt: nil,
                automaticRecoveryPhase: nil
            )
        }
        let initialState: RequiredInteractionState
        if let expectedPrefix = plan.expectedPrefix,
                  phase != .typeExpectedPrefix {
            initialState = .exactSuffix(expectedPrefix)
        } else if plan.requiresControlledExtension {
            initialState = .controlledExtension(
                requireNonempty: true
            )
        } else {
            initialState = .exactFixture
        }
        let scope = try prepareInteractionScope(
            scenarioID: scenarioID,
            requiredState: initialState
        )
        let inputOwnershipMonitor =
            try AXCodexInteractionInputOwnershipMonitor()
        var previousPostUptime: TimeInterval?
        var intervals: [Double] = []
        var tabKeyIsDown = false
        var postedActionCount = 0
        defer {
            if tabKeyIsDown {
                // Releasing a key is mandatory cleanup. It cannot accept a
                // suggestion and must run even if a later AX proof fails.
                try? AXCodexLiveAXDriver.physicallyPostKeyUp(.tab)
            }
        }

        do {
            for (index, action) in plan.actions.enumerated() {
                let requiredState: RequiredInteractionState
                if index == 0 {
                    requiredState = initialState
                } else if phase == .backspaceExpectedPrefixTwice,
                          let prefix = plan.expectedPrefix {
                    requiredState = .exactSuffix(
                        String(prefix.dropLast())
                    )
                } else {
                    requiredState = .controlledExtension(
                        requireNonempty: false
                    )
                }
                _ = try requireInteractionTarget(
                    scope: scope,
                    requiredState: requiredState
                )
                let postUptime = ProcessInfo.processInfo.systemUptime
                if let previousPostUptime,
                   let maximum = plan.maximumIntervalMilliseconds {
                    let interval =
                        (postUptime - previousPostUptime) * 1_000
                    guard interval < Double(maximum) else {
                        throw AXProbeToolError(
                            "\(phase.rawValue) stopped before action \(index + 1): "
                                + "fresh PID/window/composer proof took "
                                + "\(String(format: "%.3f", interval)) ms, which "
                                + "cannot satisfy the strict <\(maximum) ms interval"
                        )
                    }
                }
                guard inputOwnershipMonitor
                    .observedOnlyOwnedInput else {
                    throw AXProbeToolError(
                        "\(phase.rawValue) stopped before action \(index + 1) "
                            + "because input ownership changed"
                    )
                }
                try postInteractionAction(action)
                postedActionCount += 1
                if action == .tabDown {
                    tabKeyIsDown = true
                } else if action == .tabUp {
                    tabKeyIsDown = false
                }
                inputOwnershipMonitor.drain()
                let actualPostUptime =
                    ProcessInfo.processInfo.systemUptime
                if let previousPostUptime {
                    let interval =
                        (actualPostUptime - previousPostUptime) * 1_000
                    if let maximum = plan.maximumIntervalMilliseconds,
                       interval >= Double(maximum) {
                        throw AXProbeToolError(
                            "\(phase.rawValue) posted an observed "
                                + "\(String(format: "%.3f", interval)) ms interval; "
                                + "the run is not valid <\(maximum) ms evidence"
                        )
                    }
                    intervals.append(interval)
                }
                previousPostUptime = actualPostUptime
                if phase == .backspaceExpectedPrefixTwice,
                   index == 0,
                   let prefix = plan.expectedPrefix {
                    try waitForExactControlledSuffix(
                        String(prefix.dropLast()),
                        scope: scope,
                        inputOwnershipMonitor:
                            inputOwnershipMonitor
                    )
                }
            }
            // Keep the posting process alive long enough for the final HID
            // event to leave its queue. This happens after interval
            // measurement, so it cannot turn a slow rapid plan into valid
            // <50 ms evidence.
            usleep(finalHIDDrainMicroseconds)
            let recoveryReceipt: InteractionRecoveryReceipt?
            let automaticRecoveryPhase: InteractionRecoveryPhase?
            if let postActionProof =
                settledInteractionRecoveryProof(
                    scope: scope,
                    inputOwnershipMonitor:
                        inputOwnershipMonitor
                ) {
                recoveryReceipt = InteractionRecoveryReceipt(
                    processIdentifier: scope.processIdentifier,
                    observedValueSHA256:
                        postActionProof.observedValueSHA256,
                    issuedUptimeNanoseconds:
                        DispatchTime.now().uptimeNanoseconds
                )
                automaticRecoveryPhase = nil
            } else if !inputOwnershipMonitor
                .observedOnlyOwnedInput {
                throw AXProbeToolError(
                    "Codex interaction aborted after input ownership changed; "
                        + "no recovery receipt or cleanup input was emitted"
                )
            } else {
                recoveryReceipt = nil
                automaticRecoveryPhase =
                    try recoverOwnedInteractionBeforeExit(
                        scope: scope,
                        inputOwnershipMonitor:
                            inputOwnershipMonitor
                    )
            }
            return InteractionReport(
                scenarioID: scenarioID,
                phase: phase,
                actionCount: plan.actions.count,
                observedIntervalsMilliseconds: intervals,
                recoveryReceipt: recoveryReceipt,
                automaticRecoveryPhase: automaticRecoveryPhase
            )
        } catch {
            let interactionError = error
            if tabKeyIsDown {
                do {
                    try AXCodexLiveAXDriver.physicallyPostKeyUp(
                        .tab
                    )
                    tabKeyIsDown = false
                    inputOwnershipMonitor.drain()
                } catch {
                    // The outer defer retries the mandatory key-up.
                }
            }
            guard postedActionCount > 0 else {
                throw interactionError
            }
            guard inputOwnershipMonitor
                .observedOnlyOwnedInput else {
                throw AXProbeToolError(
                    "Codex interaction failed after posting input and "
                        + "cleanup was refused because input ownership changed"
                )
            }
            do {
                _ = try recoverOwnedInteractionBeforeExit(
                    scope: scope,
                    inputOwnershipMonitor:
                        inputOwnershipMonitor
                )
            } catch {
                throw AXProbeToolError(
                    "Codex interaction failed after posting input and its "
                        + "same-process cleanup also failed"
                )
            }
            throw interactionError
        }
    }

    private static func settledInteractionRecoveryProof(
        scope: InteractionScope,
        inputOwnershipMonitor:
            AXCodexInteractionInputOwnershipMonitor
    ) -> InteractionTargetProof? {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        let deadline = startedAt &+
            recoveryReceiptTimeoutNanoseconds
        var stableProof: InteractionTargetProof?
        var stableSince = startedAt

        while DispatchTime.now().uptimeNanoseconds <= deadline {
            guard inputOwnershipMonitor
                .observedOnlyOwnedInput else {
                return nil
            }
            let observedProof = try? requireInteractionTarget(
                scope: scope,
                requiredState:
                    .controlledExtension(requireNonempty: false)
            )
            let now = DispatchTime.now().uptimeNanoseconds
            if let observedProof {
                let matchesStableProof =
                    stableProof?.observedValueSHA256 ==
                        observedProof.observedValueSHA256 &&
                    stableProof?.controlledSuffix ==
                        observedProof.controlledSuffix &&
                    stableProof.map {
                        AXCodexScenarioCatalog.rangesEqual(
                            $0.selectedRange,
                            observedProof.selectedRange
                        )
                    } == true
                if !matchesStableProof {
                    stableProof = observedProof
                    stableSince = now
                } else if now >= stableSince,
                          now - stableSince >=
                            recoveryReceiptStabilityNanoseconds {
                    return observedProof
                }
            } else {
                stableProof = nil
                stableSince = now
            }
            usleep(recoveryReceiptPollMicroseconds)
        }
        return nil
    }

    /// Chromium may expose the first Backspace from a two-step controlled
    /// sequence after the posting callback returns. Wait for that exact,
    /// still-owned suffix before authorizing the second Backspace; never infer
    /// settlement from elapsed time alone.
    private static func waitForExactControlledSuffix(
        _ suffix: String,
        scope: InteractionScope,
        inputOwnershipMonitor:
            AXCodexInteractionInputOwnershipMonitor
    ) throws {
        let deadline = DispatchTime.now().uptimeNanoseconds &+
            recoveryReceiptTimeoutNanoseconds
        while DispatchTime.now().uptimeNanoseconds <= deadline {
            guard inputOwnershipMonitor
                .observedOnlyOwnedInput else {
                throw AXProbeToolError(
                    "backspace-expected-prefix-twice stopped because input "
                        + "ownership changed before the second Backspace"
                )
            }
            if (try? requireInteractionTarget(
                scope: scope,
                requiredState: .exactSuffix(suffix)
            )) != nil {
                return
            }
            usleep(recoveryReceiptPollMicroseconds)
        }
        throw AXProbeToolError(
            "backspace-expected-prefix-twice could not prove the exact "
                + "one-character-shorter suffix before its second Backspace"
        )
    }

    private static func recoverOwnedInteractionBeforeExit(
        scope: InteractionScope,
        inputOwnershipMonitor:
            AXCodexInteractionInputOwnershipMonitor
    ) throws -> InteractionRecoveryPhase {
        let deadline = DispatchTime.now().uptimeNanoseconds &+
            recoveryReceiptTimeoutNanoseconds
        while DispatchTime.now().uptimeNanoseconds <= deadline {
            guard inputOwnershipMonitor
                .observedOnlyOwnedInput else {
                throw AXProbeToolError(
                    "Codex automatic cleanup stopped because input ownership "
                        + "changed"
                )
            }
            if composerIsProvenEmpty(scope: scope) {
                return .alreadyEmpty
            }
            do {
                _ = try activateAndRequireSameInteractionTarget(
                    scope: scope,
                    requiredState:
                        .controlledRecoveryProvenanceWithAnyValidSelection
                )
                let proof = try requireInteractionTarget(
                    scope: scope,
                    requiredState:
                        .controlledRecoveryProvenanceWithAnyValidSelection
                )
                let recovery =
                    try recoverControlledInteractionComposer(
                        scenarioID: scope.scenario.id,
                        expectedProcessIdentifier:
                            scope.processIdentifier,
                        expectedValueSHA256:
                            proof.observedValueSHA256,
                        validationUptimeNanoseconds:
                            DispatchTime.now().uptimeNanoseconds,
                        expectedOriginalScope: scope,
                        recoveryMutationOwnershipIsValid: {
                            inputOwnershipMonitor
                                .observedOnlyOwnedInput
                        }
                    )
                if recovery.phase == .alreadyEmpty {
                    return .alreadyEmpty
                }
            } catch {
                guard inputOwnershipMonitor
                    .observedOnlyOwnedInput else {
                    throw error
                }
            }
            usleep(finalHIDDrainMicroseconds)
        }
        throw AXProbeToolError(
            "Codex automatic cleanup could not prove an empty composer "
                + "within five seconds"
        )
    }

    private static func composerIsProvenEmpty(
        scope: InteractionScope
    ) -> Bool {
        guard let host =
                try? AXCodexLiveSurfaceReader.resolveLiveCodexHost(),
              host.processIdentifier == scope.processIdentifier,
              let focusedWindow = host.focusedWindow,
              AXProbeArchive.elementsEqual(
                  focusedWindow,
                  scope.focusedWindow
              ),
              let composer =
                try? AXCodexLiveSurfaceReader.requireComposer(
                    in: host
                ),
              AXProbeArchive.elementsEqual(
                  composer,
                  scope.composer
              ),
              let value =
                try? AXCodexLiveAXDriver.requiredStringValue(
                    composer,
                    kAXValueAttribute as String
                ),
              let selectedRange =
                AXProbeArchive.cfRangeAttribute(
                    composer,
                    kAXSelectedTextRangeAttribute as String
                ) else {
            return false
        }
        return AXCodexScenarioCatalog.isProvenEmptyComposer(
            value: value,
            selectedRange: selectedRange,
            hasEmptyPlaceholderDecoration:
                AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(
                    in: composer
                )
        )
    }

    static func validateControlledInteraction(
        scenarioID: String,
        expectedPrefix: String?
    ) throws -> ControlledInteractionValidationReport {
        let scenario = try requireInteractionScenario(
            scenarioID: scenarioID
        )
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        guard let focusedWindow = host.focusedWindow else {
            throw AXProbeToolError(
                "controlled interaction validation requires a focused Codex window"
            )
        }
        let composer =
            try AXCodexLiveSurfaceReader.requireComposer(in: host)
        let scope = InteractionScope(
            processIdentifier: host.processIdentifier,
            focusedWindow: focusedWindow,
            composer: composer,
            scenario: scenario
        )
        let requiredState: RequiredInteractionState
        if let expectedPrefix {
            requiredState = .exactSuffix(
                try requirePlainExpectedPrefix(
                    expectedPrefix,
                    minimumCharacters: 1,
                    phase: .backspaceExpectedPrefixOnce
                )
            )
        } else {
            requiredState = .controlledExtension(
                requireNonempty: false
            )
        }
        let proof = try requireInteractionTarget(
            scope: scope,
            requiredState: requiredState
        )
        return ControlledInteractionValidationReport(
            scenarioID: scenarioID,
            state: proof.controlledSuffix.isEmpty ? "exactFixture" : "extended",
            controlledSuffixUTF16Length:
                proof.controlledSuffix.utf16.count,
            selectedRange: proof.selectedRange
        )
    }

    static func recoverControlledInteractionComposer(
        scenarioID: String,
        expectedProcessIdentifier: pid_t?,
        expectedValueSHA256: String?,
        validationUptimeNanoseconds: UInt64?
    ) throws -> InteractionRecoveryReport {
        try recoverControlledInteractionComposer(
            scenarioID: scenarioID,
            expectedProcessIdentifier:
                expectedProcessIdentifier,
            expectedValueSHA256: expectedValueSHA256,
            validationUptimeNanoseconds:
                validationUptimeNanoseconds,
            expectedOriginalScope: nil,
            recoveryMutationOwnershipIsValid: nil
        )
    }

    private static func recoverControlledInteractionComposer(
        scenarioID: String,
        expectedProcessIdentifier: pid_t?,
        expectedValueSHA256: String?,
        validationUptimeNanoseconds: UInt64?,
        expectedOriginalScope: InteractionScope?,
        recoveryMutationOwnershipIsValid: (() -> Bool)?
    ) throws -> InteractionRecoveryReport {
        let scenario = try requireInteractionScenario(
            scenarioID: scenarioID
        )
        let initialHost =
            try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let initialComposer =
            try AXCodexLiveSurfaceReader.requireComposer(in: initialHost)
        guard let initialFocusedWindow =
                initialHost.focusedWindow else {
            throw AXProbeToolError(
                "controlled interaction recovery requires a focused Codex window"
            )
        }
        if let expectedOriginalScope {
            guard initialHost.processIdentifier ==
                    expectedOriginalScope.processIdentifier,
                  AXProbeArchive.elementsEqual(
                      initialFocusedWindow,
                      expectedOriginalScope.focusedWindow
                  ),
                  AXProbeArchive.elementsEqual(
                      initialComposer,
                      expectedOriginalScope.composer
                  ) else {
                throw AXProbeToolError(
                    "controlled interaction recovery refused a different "
                        + "Codex window or composer"
                )
            }
        }
        let initialValue =
            try AXCodexLiveAXDriver.requiredStringValue(
                initialComposer,
                kAXValueAttribute as String
            )
        guard let initialRange = AXProbeArchive.cfRangeAttribute(
            initialComposer,
            kAXSelectedTextRangeAttribute as String
        ) else {
            throw AXProbeToolError(
                "controlled interaction recovery refused: "
                    + "AXSelectedTextRange is unavailable"
            )
        }
        if AXCodexScenarioCatalog.isProvenEmptyComposer(
            value: initialValue,
            selectedRange: initialRange,
            hasEmptyPlaceholderDecoration:
                AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(
                    in: initialComposer
                )
        ) {
            return InteractionRecoveryReport(
                scenarioID: nil,
                phase: .alreadyEmpty
            )
        }
        let controlled = controlledInteractionSuffix(
            observedValue: initialValue,
            expectedDraft: scenario.draft
        )
        let isExactKnownFixture =
            controlled?.suffix.isEmpty == true
        let isExactKnownSingleBackspaceRemainder =
            controlled == nil &&
            controlledSingleBackspaceRemainder(
                observedValue: initialValue,
                expectedDraft: scenario.draft
            ) != nil
        let recoveryReceipt = try validatedRecoveryReceipt(
            expectedProcessIdentifier: expectedProcessIdentifier,
            expectedValueSHA256: expectedValueSHA256,
            validationUptimeNanoseconds: validationUptimeNanoseconds,
            observedProcessIdentifier:
                initialHost.processIdentifier,
            observedValue: initialValue,
            isExactKnownFixture: isExactKnownFixture,
            isExactKnownSingleBackspaceRemainder:
                isExactKnownSingleBackspaceRemainder,
            hasFullValueSelection:
                AXCodexScenarioCatalog.rangesEqual(
                    initialRange,
                    CFRange(
                        location: 0,
                        length: initialValue.utf16.count
                    )
                )
        )
        let recoveryScope =
            expectedOriginalScope ??
            InteractionScope(
                processIdentifier:
                    initialHost.processIdentifier,
                focusedWindow: initialFocusedWindow,
                composer: initialComposer,
                scenario: scenario
            )
        _ = try activateAndRequireSameInteractionTarget(
            scope: recoveryScope,
            requiredState:
                .controlledRecoveryProvenanceWithAnyValidSelection
        )
        try requireRecoveryReceipt(
            recoveryReceipt,
            proof: requireInteractionTarget(
                scope: recoveryScope,
                requiredState:
                    .controlledRecoveryProvenanceWithAnyValidSelection
            )
        )
        let fullSelectionProof = try? requireInteractionTarget(
            scope: recoveryScope,
            requiredState:
                .controlledRecoveryProvenanceWithFullSelection
        )
        if let fullSelectionProof {
            try requireRecoveryReceipt(
                recoveryReceipt,
                proof: fullSelectionProof
            )
        } else {
            let preSelectionProof = try requireInteractionTarget(
                scope: recoveryScope,
                requiredState:
                    .controlledRecoveryProvenanceWithAnyValidSelection
            )
            try requireRecoveryReceipt(
                recoveryReceipt,
                proof: preSelectionProof
            )
            try requireRecoveryMutationOwnership(
                recoveryMutationOwnershipIsValid
            )
            try AXCodexLiveAXDriver.physicallyPostCommandSelectAll()
            guard let selectedProof = try? requireInteractionTarget(
                scope: recoveryScope,
                requiredState:
                    .controlledRecoveryProvenanceWithFullSelection
            ) else {
                // Current Codex builds can defer the physical Command-A
                // selection until after this short-lived process exits. Ask
                // AX for the same exact full selection as a recovery-only
                // fallback. The next invocation must still re-prove the
                // receipt-bound value digest and full selection before it may
                // post Backspace.
                guard recoveryReceipt != nil else {
                    return InteractionRecoveryReport(
                        scenarioID: scenarioID,
                        phase: .selectAllRequested
                    )
                }
                let fallbackProof = try requireInteractionTarget(
                    scope: recoveryScope,
                    requiredState:
                        .controlledRecoveryProvenanceWithAnyValidSelection
                )
                try requireRecoveryReceipt(
                    recoveryReceipt,
                    proof: fallbackProof
                )
                try requireRecoveryMutationOwnership(
                    recoveryMutationOwnershipIsValid
                )
                try AXCodexLiveAXDriver.requestSelectedTextRange(
                    CFRange(
                        location: 0,
                        length: fallbackProof.observedValueUTF16Length
                    ),
                    controlledUTF16Length:
                        fallbackProof.observedValueUTF16Length,
                    composer: recoveryScope.composer
                )
                return InteractionRecoveryReport(
                    scenarioID: scenarioID,
                    phase: .selectAllRequested
                )
            }
            try requireRecoveryReceipt(
                recoveryReceipt,
                proof: selectedProof
            )
        }
        let finalProof = try requireInteractionTarget(
            scope: recoveryScope,
            requiredState:
                .controlledRecoveryProvenanceWithFullSelection
        )
        try requireRecoveryReceipt(
            recoveryReceipt,
            proof: finalProof
        )
        try requireRecoveryMutationOwnership(
            recoveryMutationOwnershipIsValid
        )
        try AXCodexLiveAXDriver.physicallyPostKeyTap(.deleteBackward)
        // Codex can retain the full selection when this short-lived process
        // exits immediately after posting Backspace. Drain the final HID event
        // before reporting that deletion was requested.
        usleep(finalHIDDrainMicroseconds)
        return InteractionRecoveryReport(
            scenarioID: scenarioID,
            phase: .deleteRequested
        )
    }

    private static func requireRecoveryMutationOwnership(
        _ recoveryMutationOwnershipIsValid: (() -> Bool)?
    ) throws {
        guard recoveryMutationOwnershipIsValid?() != false else {
            throw AXProbeToolError(
                "Codex automatic cleanup stopped immediately before input "
                    + "because ownership changed"
            )
        }
    }

    private static func validatedRecoveryReceipt(
        expectedProcessIdentifier: pid_t?,
        expectedValueSHA256: String?,
        validationUptimeNanoseconds: UInt64?,
        observedProcessIdentifier: pid_t,
        observedValue: String,
        isExactKnownFixture: Bool,
        isExactKnownSingleBackspaceRemainder: Bool,
        hasFullValueSelection: Bool
    ) throws -> String? {
        let suppliedValues = [
            expectedProcessIdentifier != nil,
            expectedValueSHA256 != nil,
            validationUptimeNanoseconds != nil,
        ]
        let requiresReceipt =
            !isExactKnownFixture &&
            !isExactKnownSingleBackspaceRemainder
        guard !requiresReceipt || suppliedValues.allSatisfy({ $0 }) else {
            throw AXProbeToolError(
                "controlled interaction recovery refused an unreceipted "
                    + "extension; rerun exercise-codex-interaction and pass "
                    + "its emitted PID, value SHA-256, and issue uptime"
            )
        }
        guard suppliedValues.allSatisfy({ $0 }) ||
                suppliedValues.allSatisfy({ !$0 }) else {
            throw AXProbeToolError(
                "controlled interaction recovery receipt must provide PID, "
                    + "value SHA-256, and validation uptime together",
                exitCode: 2
            )
        }
        guard let expectedProcessIdentifier,
              let expectedValueSHA256,
              let validationUptimeNanoseconds else {
            return nil
        }
        let normalizedSHA256 = expectedValueSHA256.lowercased()
        guard normalizedSHA256.count == 64,
              normalizedSHA256.allSatisfy({ $0.isHexDigit }),
              expectedProcessIdentifier == observedProcessIdentifier,
              normalizedSHA256 == sha256Hex(observedValue) else {
            throw AXProbeToolError(
                "controlled interaction recovery receipt does not match the "
                    + "current Codex PID and exact composer value"
            )
        }
        let currentUptime = DispatchTime.now().uptimeNanoseconds
        let maximumReceiptAgeNanoseconds = hasFullValueSelection
            ? selectedRecoveryReceiptMaximumAgeNanoseconds
            : recoveryReceiptMaximumAgeNanoseconds
        guard validationUptimeNanoseconds <= currentUptime,
              currentUptime - validationUptimeNanoseconds <=
                maximumReceiptAgeNanoseconds else {
            throw AXProbeToolError(
                "controlled interaction recovery receipt is older than "
                    + (hasFullValueSelection
                        ? "the 15-minute selected-recovery grace period"
                        : "60 seconds")
                    + "; rerun the controlled interaction before recovery"
            )
        }
        return normalizedSHA256
    }

    private static func requireRecoveryReceipt(
        _ expectedValueSHA256: String?,
        proof: InteractionTargetProof
    ) throws {
        guard let expectedValueSHA256 else { return }
        guard proof.observedValueSHA256 == expectedValueSHA256 else {
            throw AXProbeToolError(
                "controlled interaction recovery refused because the composer "
                    + "changed after its cross-process receipt was validated"
            )
        }
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func prepareInteractionScope(
        scenarioID: String,
        requiredState: RequiredInteractionState
    ) throws -> InteractionScope {
        let scenario = try requireInteractionScenario(
            scenarioID: scenarioID
        )
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        guard let focusedWindow = host.focusedWindow else {
            throw AXProbeToolError(
                "Codex interaction requires a focused window"
            )
        }
        let composer =
            try AXCodexLiveSurfaceReader.requireComposer(in: host)
        let scope = InteractionScope(
            processIdentifier: host.processIdentifier,
            focusedWindow: focusedWindow,
            composer: composer,
            scenario: scenario
        )
        _ = try requireInteractionTarget(
            scope: scope,
            requiredState: requiredState
        )
        return try activateAndRequireSameInteractionTarget(
            scope: scope,
            requiredState: requiredState
        )
    }

    private static func activateAndRequireSameInteractionTarget(
        scope: InteractionScope,
        requiredState: RequiredInteractionState
    ) throws -> InteractionScope {
        guard let runningApplication = NSRunningApplication(
            processIdentifier: scope.processIdentifier
        ) else {
            throw AXProbeToolError(
                "Codex interaction could not resolve the proven running app"
            )
        }
        _ = runningApplication.activate(
            options: [.activateAllWindows]
        )
        if AXProbeArchive.actionNames(
            scope.focusedWindow
        ).contains(kAXRaiseAction as String) {
            let status = AXUIElementPerformAction(
                scope.focusedWindow,
                kAXRaiseAction as CFString
            )
            guard status == .success else {
                throw AXProbeToolError(
                    "Codex interaction failed to raise the proven window: "
                        + AXProbeArchive.statusDescription(status)
                )
            }
        }
        let deadline = Date().addingTimeInterval(1)
        while !codexProcessIsFrontmost(scope.processIdentifier),
              Date() < deadline {
            usleep(10_000)
        }
        _ = try requireInteractionTarget(
            scope: scope,
            requiredState: requiredState
        )
        return scope
    }

    private static func requireInteractionTarget(
        scope: InteractionScope,
        requiredState: RequiredInteractionState
    ) throws -> InteractionTargetProof {
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let composer =
            try AXCodexLiveSurfaceReader.requireComposer(in: host)
        guard host.processIdentifier == scope.processIdentifier,
              let focusedWindow = host.focusedWindow,
              AXProbeArchive.elementsEqual(
                  focusedWindow,
                  scope.focusedWindow
              ),
              AXProbeArchive.elementsEqual(
                  composer,
                  scope.composer
              ) else {
            throw AXProbeToolError(
                "Codex interaction refused: PID, focused window, or composer "
                    + "identity changed before input"
            )
        }
        let value = try AXCodexLiveAXDriver.requiredStringValue(
            composer,
            kAXValueAttribute as String
        )
        guard let selectedRange = AXProbeArchive.cfRangeAttribute(
            composer,
            kAXSelectedTextRangeAttribute as String
        ), selectedRange.location >= 0,
              selectedRange.length >= 0,
              selectedRange.location + selectedRange.length
                <= value.utf16.count,
              AXCodexLiveAXDriver.boolAttribute(
                  composer,
                  kAXFocusedAttribute as String
              ) == true,
              AXCodexLiveSurfaceReader.hasDOMComposerFocus(composer) else {
            throw AXProbeToolError(
                "Codex interaction refused: controlled composer selection, "
                    + "AX focus, or DOM focus proof failed"
            )
        }
        let controlled = controlledInteractionSuffix(
            observedValue: value,
            expectedDraft: scope.scenario.draft
        )
        let recoveryRemainder =
            controlled == nil
                ? controlledSingleBackspaceRemainder(
                    observedValue: value,
                    expectedDraft: scope.scenario.draft
                )
                : nil
        let permitsRecoveryRemainder: Bool
        switch requiredState {
        case .controlledRecoveryProvenanceWithAnyValidSelection,
             .controlledRecoveryProvenanceWithFullSelection:
            permitsRecoveryRemainder = true
        default:
            permitsRecoveryRemainder = false
        }
        guard controlled != nil
                || (permitsRecoveryRemainder
                    && recoveryRemainder != nil) else {
            throw AXProbeToolError(
                "Codex interaction refused: composer no longer retains the "
                    + "catalogued fixture provenance"
            )
        }
        let controlledPrefixOffset =
            controlled?.prefixOffset
                ?? recoveryRemainder?.prefixOffset
                ?? 0
        let controlledSuffix = controlled?.suffix ?? ""
        let expectedFixtureSelection =
            try AXCodexScenarioCatalog.adjustedSelection(
                scenario: scope.scenario,
                prefixOffset: controlledPrefixOffset
            )
        let endSelection = CFRange(
            location: value.utf16.count,
            length: 0
        )
        switch requiredState {
        case .exactFixture:
            guard controlledSuffix.isEmpty,
                  recoveryRemainder == nil,
                  AXCodexScenarioCatalog.rangesEqual(
                      selectedRange,
                      expectedFixtureSelection
                  ) else {
                throw AXProbeToolError(
                    "Codex interaction requires the exact catalogued value "
                        + "and selection before its first input"
                )
            }

        case .exactSuffix(let expectedSuffix):
            guard controlledSuffix == expectedSuffix,
                  recoveryRemainder == nil,
                  AXCodexScenarioCatalog.rangesEqual(
                      selectedRange,
                      endSelection
                  ) else {
                throw AXProbeToolError(
                    "Codex interaction requires the exact fixed suffix and end caret"
                )
            }

        case .controlledExtension(let requireNonempty):
            guard recoveryRemainder == nil,
                  (!requireNonempty || !controlledSuffix.isEmpty),
                  AXCodexScenarioCatalog.rangesEqual(
                      selectedRange,
                      endSelection
                  ) else {
                throw AXProbeToolError(
                    "Codex interaction requires a "
                        + (requireNonempty ? "nonempty " : "")
                        + "controlled extension with the caret at its end"
                )
            }

        case .controlledRecoveryProvenanceWithAnyValidSelection:
            break

        case .controlledRecoveryProvenanceWithFullSelection:
            guard AXCodexScenarioCatalog.rangesEqual(
                selectedRange,
                CFRange(
                    location: 0,
                    length: value.utf16.count
                )
            ) else {
                throw AXProbeToolError(
                    "controlled interaction recovery requires a proven "
                        + "full-value selection before Backspace"
                )
            }
        }
        guard codexProcessIsFrontmost(
            scope.processIdentifier
        ) else {
            throw AXProbeToolError(
                "Codex interaction refused: Codex is not frontmost "
                    + "immediately before input"
            )
        }
        return InteractionTargetProof(
            selectedRange: selectedRange,
            controlledSuffix: controlledSuffix,
            observedValueSHA256: sha256Hex(value),
            observedValueUTF16Length: value.utf16.count
        )
    }

    /// `NSWorkspace.frontmostApplication` can transiently report loginwindow
    /// for a GUI session whose AX application is still authoritatively
    /// frontmost. Require either matching workspace ownership or the target
    /// application's explicit `AXFrontmost` fact; never infer focus from a
    /// focused descendant alone.
    private static func codexProcessIsFrontmost(
        _ processIdentifier: pid_t
    ) -> Bool {
        if NSWorkspace.shared.frontmostApplication?
            .processIdentifier == processIdentifier {
            return true
        }
        let application = AXUIElementCreateApplication(
            processIdentifier
        )
        return AXCodexLiveAXDriver.boolAttribute(
            application,
            kAXFrontmostAttribute as String
        ) == true
    }

    private static func requireInteractionScenario(
        scenarioID: String
    ) throws -> AXCodexScenarioCatalog.ComposerScenario {
        guard supportsInteractionScenario(scenarioID),
              let scenario = AXCodexScenarioCatalog.composerScenario(
            id: scenarioID
        ) else {
            throw AXProbeToolError(
                "Codex interaction accepts only the catalogued end-caret "
                    + "existing-draft, autocomplete-seed, or multiline fixture",
                exitCode: 2
            )
        }
        let selection = try scenario.selection(
            scenario.draft
        )
        guard AXCodexScenarioCatalog.rangesEqual(
            selection,
            CFRange(
                location: scenario.draft.utf16.count,
                length: 0
            )
        ) else {
            throw AXProbeToolError(
                "Codex interaction scenario is not an end-caret fixture"
            )
        }
        return scenario
    }

    static func controlledInteractionSuffix(
        observedValue: String,
        expectedDraft: String
    ) -> (prefixOffset: Int, suffix: String)? {
        let normalized = observedValue
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
        for prefix in ["", "\n"] {
            let controlledPrefix = prefix + expectedDraft
            guard normalized.hasPrefix(controlledPrefix) else {
                continue
            }
            let start = normalized.index(
                normalized.startIndex,
                offsetBy: controlledPrefix.count
            )
            return (
                prefix.utf16.count,
                String(normalized[start...])
            )
        }
        return nil
    }

    static func controlledSingleBackspaceRemainder(
        observedValue: String,
        expectedDraft: String
    ) -> (prefixOffset: Int, remainder: String)? {
        guard !expectedDraft.isEmpty else { return nil }
        let expectedRemainder =
            String(expectedDraft.dropLast())
        let normalized = observedValue
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
        for prefix in ["", "\n"] where
            normalized == prefix + expectedRemainder
        {
            return (
                prefix.utf16.count,
                expectedRemainder
            )
        }
        return nil
    }

    private static func requirePlainExpectedPrefix(
        _ expectedPrefix: String?,
        minimumCharacters: Int,
        phase: InteractionPhase
    ) throws -> String {
        guard let expectedPrefix,
              expectedPrefix.count >= minimumCharacters,
              expectedPrefix.utf16.count <= 64,
              !expectedPrefix.contains(where: \.isNewline),
              !expectedPrefix.contains("\t"),
              !expectedPrefix.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0)
              }) else {
            throw AXProbeToolError(
                "\(phase.rawValue) requires --expected-prefix with "
                    + "\(minimumCharacters)...64 fixed plain-text characters",
                exitCode: 2
            )
        }
        return expectedPrefix
    }

    private static func requireNoExpectedPrefix(
        _ expectedPrefix: String?,
        phase: InteractionPhase
    ) throws {
        guard expectedPrefix == nil else {
            throw AXProbeToolError(
                "\(phase.rawValue) does not accept --expected-prefix",
                exitCode: 2
            )
        }
    }

    private static func postInteractionAction(
        _ action: PlannedInteractionAction
    ) throws {
        switch action {
        case .tabTap:
            try AXCodexLiveAXDriver.physicallyPostKeyTap(.tab)
        case .tabDown:
            try AXCodexLiveAXDriver.physicallyPostKeyDown(
                .tab,
                isAutorepeat: false
            )
        case .tabAutorepeat:
            try AXCodexLiveAXDriver.physicallyPostKeyDown(
                .tab,
                isAutorepeat: true
            )
        case .tabUp:
            try AXCodexLiveAXDriver.physicallyPostKeyUp(.tab)
        case .backspaceTap:
            try AXCodexLiveAXDriver.physicallyPostKeyTap(
                .deleteBackward
            )
        case .plainText(let text):
            try AXCodexLiveAXDriver
                .physicallyTypePlainTextAsOneEvent(text)
        }
    }

    static func requestSafeEmptyComposerRecovery() throws -> ComposerRecoveryReport {
        let host = try AXCodexLiveSurfaceReader.resolveLiveCodexHost()
        let composer = try AXCodexLiveSurfaceReader.requireComposer(in: host)
        let value = try AXCodexLiveAXDriver.requiredStringValue(composer, kAXValueAttribute as String)
        guard let selectedRange = AXProbeArchive.cfRangeAttribute(
            composer,
            kAXSelectedTextRangeAttribute as String
        ) else {
            throw AXProbeToolError(
                "recovery refused: AXSelectedTextRange is unavailable"
            )
        }
        if AXCodexScenarioCatalog.isProvenEmptyComposer(
            value: value,
            selectedRange: selectedRange,
            hasEmptyPlaceholderDecoration:
                AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(in: composer)
        ) {
            return ComposerRecoveryReport(
                scenarioID: nil,
                phase: .alreadyEmpty
            )
        }
        guard let matchedScenario = AXCodexScenarioCatalog.recoveryScenario(
            value: value,
            selectedRange: selectedRange
        ) else {
            throw AXProbeToolError(
                "recovery refused: composer is neither proven empty nor an exact catalogued fixture"
            )
        }
        if let runningApplication = NSRunningApplication(
            processIdentifier: host.processIdentifier
        ) {
            _ = runningApplication.activate(options: [.activateAllWindows])
        }
        if let focusedWindow = host.focusedWindow,
           AXProbeArchive.actionNames(focusedWindow).contains(
               kAXRaiseAction as String
           ) {
            let raiseStatus = AXUIElementPerformAction(
                focusedWindow,
                kAXRaiseAction as CFString
            )
            guard raiseStatus == .success else {
                throw AXProbeToolError(
                    "recovery failed to raise the proven Codex window: "
                        + AXProbeArchive.statusDescription(raiseStatus)
                )
            }
        }
        if !AXCodexLiveSurfaceReader.hasDOMComposerFocus(composer) {
            if AXProbeArchive.actionNames(composer).contains(
                kAXPressAction as String
            ) {
                let pressStatus = AXUIElementPerformAction(
                    composer,
                    kAXPressAction as CFString
                )
                guard pressStatus == .success else {
                    throw AXProbeToolError(
                        "recovery failed to press the exact controlled composer: "
                        + AXProbeArchive.statusDescription(pressStatus)
                    )
                }
            }
            if AXProbeArchive.isSettable(
                composer,
                kAXFocusedAttribute as String
            ) {
                let focusStatus = AXUIElementSetAttributeValue(
                    composer,
                    kAXFocusedAttribute as CFString,
                    kCFBooleanTrue
                )
                guard focusStatus == .success else {
                    throw AXProbeToolError(
                        "failed to focus the exact controlled draft for recovery: "
                            + AXProbeArchive.statusDescription(focusStatus)
                    )
                }
            }
        }
        let revalidatedValue = try AXCodexLiveAXDriver.requiredStringValue(
            composer,
            kAXValueAttribute as String
        )
        guard let revalidatedRange = AXProbeArchive.cfRangeAttribute(
            composer,
            kAXSelectedTextRangeAttribute as String
        ) else {
            throw AXProbeToolError(
                "recovery refused: AXSelectedTextRange became unavailable before mutation"
            )
        }
        if AXCodexScenarioCatalog.isProvenEmptyComposer(
            value: revalidatedValue,
            selectedRange: revalidatedRange,
            hasEmptyPlaceholderDecoration:
                AXCodexLiveSurfaceReader.hasEmptyPlaceholderDecoration(in: composer)
        ) {
            return ComposerRecoveryReport(
                scenarioID: nil,
                phase: .alreadyEmpty
            )
        }
        guard AXCodexScenarioCatalog.recoveryScenario(
            value: revalidatedValue,
            selectedRange: revalidatedRange
        )?.id == matchedScenario.id else {
            throw AXProbeToolError(
                "recovery refused: controlled composer proof changed before mutation"
            )
        }
        let fullRange = CFRange(
            location: 0,
            length: revalidatedValue.utf16.count
        )
        if !AXCodexScenarioCatalog.rangesEqual(revalidatedRange, fullRange) {
            try AXCodexLiveAXDriver.requestSelectedTextRange(
                fullRange,
                controlledUTF16Length: revalidatedValue.utf16.count,
                composer: composer
            )
            return ComposerRecoveryReport(
                scenarioID: matchedScenario.id,
                phase: .selection
            )
        }
        guard AXProbeArchive.isSettable(composer, kAXValueAttribute as String) else {
            throw AXProbeToolError("recovery refused: AXValue is not settable")
        }
        let valueStatus = AXUIElementSetAttributeValue(
            composer,
            kAXValueAttribute as CFString,
            "" as CFString
        )
        guard valueStatus == .success else {
            throw AXProbeToolError(
                "failed to request empty composer recovery: "
                    + AXProbeArchive.statusDescription(valueStatus)
            )
        }
        return ComposerRecoveryReport(
            scenarioID: matchedScenario.id,
            phase: .value
        )
    }

}
