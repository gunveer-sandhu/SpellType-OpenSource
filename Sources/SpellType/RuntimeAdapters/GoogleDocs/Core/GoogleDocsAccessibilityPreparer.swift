import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import SpellTypeInputEvents
import SpellTypeSurfaceAdapters

struct GoogleDocsAccessibilityPreparationReport: Equatable, Sendable {
    let before: GoogleDocsAccessibilityReadiness
    let after: GoogleDocsAccessibilityReadiness
    let actions: [String]
    let screenReaderShortcut: NativeTextInjectionResult?
    let brailleShortcut: NativeTextInjectionResult?
    let screenReaderPollCount: Int
    let screenReaderPollTimedOut: Bool
    let braillePollCount: Int
    let braillePollTimedOut: Bool

    init(
        before: GoogleDocsAccessibilityReadiness,
        after: GoogleDocsAccessibilityReadiness,
        actions: [String],
        screenReaderShortcut: NativeTextInjectionResult?,
        brailleShortcut: NativeTextInjectionResult?,
        screenReaderPollCount: Int = 0,
        screenReaderPollTimedOut: Bool = false,
        braillePollCount: Int = 0,
        braillePollTimedOut: Bool = false
    ) {
        self.before = before
        self.after = after
        self.actions = actions
        self.screenReaderShortcut = screenReaderShortcut
        self.brailleShortcut = brailleShortcut
        self.screenReaderPollCount = screenReaderPollCount
        self.screenReaderPollTimedOut = screenReaderPollTimedOut
        self.braillePollCount = braillePollCount
        self.braillePollTimedOut = braillePollTimedOut
    }

    var attemptedShortcut: Bool {
        screenReaderShortcut?.attempted == true ||
            brailleShortcut?.attempted == true
    }
}

protocol GoogleDocsKeyboardShortcutInjecting {
    func postScreenReaderSupportShortcut() -> NativeTextInjectionResult
    func postBrailleSupportShortcut() -> NativeTextInjectionResult
}

struct GoogleDocsKeyboardShortcutInjector: GoogleDocsKeyboardShortcutInjecting {
    private enum KeyCode {
        static let z: CGKeyCode = 6
        static let h: CGKeyCode = 4
    }

    func postScreenReaderSupportShortcut() -> NativeTextInjectionResult {
        postCommandOptionShortcut(keyCode: KeyCode.z, reason: "postedScreenReaderSupportShortcut")
    }

    func postBrailleSupportShortcut() -> NativeTextInjectionResult {
        postCommandOptionShortcut(keyCode: KeyCode.h, reason: "postedBrailleSupportShortcut")
    }

    private func postCommandOptionShortcut(
        keyCode: CGKeyCode,
        reason: String
    ) -> NativeTextInjectionResult {
        let source = CGEventSource(stateID: .privateState)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return .failed(reason: "shortcutEventCreationFailed")
        }

        for event in [keyDown, keyUp] {
            event.flags = [.maskCommand, .maskAlternate]
            event.setIntegerValueField(
                .eventSourceUserData,
                value: SpellTypeEventUserData.generatedBySpellType
            )
        }

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return NativeTextInjectionResult(
            attempted: true,
            succeeded: true,
            reason: reason
        )
    }
}

@MainActor
final class GoogleDocsAccessibilityPreparer {
    struct Configuration: Equatable, Sendable {
        var screenReaderReadinessTimeoutNanoseconds: UInt64
        var brailleReadinessTimeoutNanoseconds: UInt64
        var pollIntervalNanoseconds: UInt64

        static let live = Configuration(
            screenReaderReadinessTimeoutNanoseconds: 3_000_000_000,
            brailleReadinessTimeoutNanoseconds: 1_000_000_000,
            pollIntervalNanoseconds: 50_000_000
        )
    }

    private struct PollResult {
        let readiness: GoogleDocsAccessibilityReadiness
        let pollCount: Int
        let timedOut: Bool
    }

    private let shortcutInjector: any GoogleDocsKeyboardShortcutInjecting
    private let readinessProvider: @MainActor (AXUIElement) -> GoogleDocsAccessibilityReadiness
    private let configuration: Configuration

    init(
        shortcutInjector: any GoogleDocsKeyboardShortcutInjecting,
        readinessProvider: @escaping @MainActor (AXUIElement) -> GoogleDocsAccessibilityReadiness,
        configuration: Configuration = .live
    ) {
        self.shortcutInjector = shortcutInjector
        self.readinessProvider = readinessProvider
        self.configuration = configuration
    }

    func prepareIfNeeded(
        root: AXUIElement,
        processIdentifier: pid_t,
        context: String
    ) async -> GoogleDocsAccessibilityPreparationReport {
        let before = readinessProvider(root)
        var current = before
        var actions: [String] = []
        var screenReaderShortcut: NativeTextInjectionResult?
        var brailleShortcut: NativeTextInjectionResult?
        var screenReaderPollCount = 0
        var screenReaderPollTimedOut = false
        var braillePollCount = 0
        var braillePollTimedOut = false

        if current.shouldAttemptScreenReaderEnablement {
            let result = shortcutInjector.postScreenReaderSupportShortcut()
            screenReaderShortcut = result
            actions.append("screenReaderSupportShortcut")
            if result.succeeded {
                let poll = await pollReadiness(
                    root: root,
                    timeoutNanoseconds: configuration.screenReaderReadinessTimeoutNanoseconds,
                    isReady: Self.hasScreenReaderBackedOrSupportedBody
                )
                current = poll.readiness
                screenReaderPollCount = poll.pollCount
                screenReaderPollTimedOut = poll.timedOut
            }
        }

        if current.shouldAttemptBrailleEnablement ||
            Self.shouldAttemptBrailleAfterScreenReaderAttempt(
                current,
                screenReaderShortcut: screenReaderShortcut
            ) {
            let result = shortcutInjector.postBrailleSupportShortcut()
            brailleShortcut = result
            actions.append("brailleSupportShortcut")
            if result.succeeded {
                let poll = await pollReadiness(
                    root: root,
                    timeoutNanoseconds: configuration.brailleReadinessTimeoutNanoseconds,
                    isReady: Self.hasBrailleBackedBody
                )
                current = poll.readiness
                braillePollCount = poll.pollCount
                braillePollTimedOut = poll.timedOut
            }
        }

        _ = processIdentifier
        _ = context
        return GoogleDocsAccessibilityPreparationReport(
            before: before,
            after: current,
            actions: actions,
            screenReaderShortcut: screenReaderShortcut,
            brailleShortcut: brailleShortcut,
            screenReaderPollCount: screenReaderPollCount,
            screenReaderPollTimedOut: screenReaderPollTimedOut,
            braillePollCount: braillePollCount,
            braillePollTimedOut: braillePollTimedOut
        )
    }

    private func pollReadiness(
        root: AXUIElement,
        timeoutNanoseconds: UInt64,
        isReady: @MainActor (GoogleDocsAccessibilityReadiness) -> Bool
    ) async -> PollResult {
        var current = readinessProvider(root)
        var pollCount = 1
        if isReady(current) || Task.isCancelled {
            return PollResult(readiness: current, pollCount: pollCount, timedOut: false)
        }
        guard timeoutNanoseconds > 0 else {
            return PollResult(readiness: current, pollCount: pollCount, timedOut: true)
        }

        let start = DispatchTime.now().uptimeNanoseconds
        let deadline = start.addingReportingOverflow(timeoutNanoseconds).partialValue
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let now = DispatchTime.now().uptimeNanoseconds
            let remaining = deadline > now ? deadline - now : 0
            let interval = configuration.pollIntervalNanoseconds > 0
                ? min(configuration.pollIntervalNanoseconds, remaining)
                : remaining
            guard interval > 0 else { break }
            try? await Task.sleep(nanoseconds: interval)
            guard !Task.isCancelled else {
                return PollResult(readiness: current, pollCount: pollCount, timedOut: false)
            }
            current = readinessProvider(root)
            pollCount += 1
            if isReady(current) {
                return PollResult(readiness: current, pollCount: pollCount, timedOut: false)
            }
        }

        return PollResult(readiness: current, pollCount: pollCount, timedOut: true)
    }

    private static func hasScreenReaderBackedBody(_ readiness: GoogleDocsAccessibilityReadiness) -> Bool {
        readiness.hasFocusedBody &&
            readiness.hasCollapsedSelection &&
            readiness.hasReadableDocumentText
    }

    private static func hasScreenReaderBackedOrSupportedBody(
        _ readiness: GoogleDocsAccessibilityReadiness
    ) -> Bool {
        hasScreenReaderBackedBody(readiness) ||
            hasBrailleBackedBody(readiness)
    }

    private static func shouldAttemptBrailleAfterScreenReaderAttempt(
        _ readiness: GoogleDocsAccessibilityReadiness,
        screenReaderShortcut: NativeTextInjectionResult?
    ) -> Bool {
        screenReaderShortcut?.succeeded == true &&
            readiness.hasFocusedBody &&
            readiness.hasCollapsedSelection &&
            !readiness.hasReadableDocumentText &&
            !readiness.hasBrailleSupport
    }

    private static func hasBrailleBackedBody(_ readiness: GoogleDocsAccessibilityReadiness) -> Bool {
        readiness.hasFocusedBody &&
            readiness.hasCollapsedSelection &&
            readiness.hasBrailleSupport
    }
}
