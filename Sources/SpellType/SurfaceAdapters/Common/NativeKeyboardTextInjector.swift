import ApplicationServices
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff

public struct NativeTextInjectionResult: Equatable, Sendable {
    public let attempted: Bool
    public let succeeded: Bool
    public let reason: String

    public init(
        attempted: Bool,
        succeeded: Bool,
        reason: String
    ) {
        self.attempted = attempted
        self.succeeded = succeeded
        self.reason = reason
    }

    public static let posted = NativeTextInjectionResult(
        attempted: true,
        succeeded: true,
        reason: "postedUnicodeKeyboardEvents"
    )

    public static let cancelledBeforeAttempt = NativeTextInjectionResult(
        attempted: false,
        succeeded: false,
        reason: "cancelledBeforeAttempt"
    )

    public static func failed(reason: String) -> NativeTextInjectionResult {
        NativeTextInjectionResult(
            attempted: true,
            succeeded: false,
            reason: reason
        )
    }

    public static func notAttempted(reason: String) -> NativeTextInjectionResult {
        NativeTextInjectionResult(
            attempted: false,
            succeeded: false,
            reason: reason
        )
    }
}

public protocol NativeTextInjecting {
    func inject(
        _ text: String,
        destination: SuggestionKeyboardEventPostDestination,
        shouldContinue: () -> Bool
    ) -> NativeTextInjectionResult
}

public extension NativeTextInjecting {
    func inject(
        _ text: String,
        shouldContinue: () -> Bool
    ) -> NativeTextInjectionResult {
        inject(
            text,
            destination: .sessionEventTap,
            shouldContinue: shouldContinue
        )
    }
}

public struct NativeKeyboardTextInjector: NativeTextInjecting {
    public init() {}

    public func inject(
        _ text: String,
        shouldContinue: () -> Bool
    ) -> NativeTextInjectionResult {
        inject(
            text,
            destination: .sessionEventTap,
            shouldContinue: shouldContinue
        )
    }

    public func inject(
        _ text: String,
        destination: SuggestionKeyboardEventPostDestination,
        shouldContinue: () -> Bool
    ) -> NativeTextInjectionResult {
        guard !text.isEmpty else {
            return .notAttempted(reason: "emptyText")
        }
        guard shouldContinue() else {
            return .cancelledBeforeAttempt
        }

        let source = CGEventSource(stateID: .privateState)
        let utf16 = Array(text.utf16)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
            return .failed(reason: "keyboardEventCreationFailed")
        }

        keyDown.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        keyDown.setIntegerValueField(
            .eventSourceUserData,
            value: SpellTypeEventUserData.generatedBySpellType
        )

        keyUp.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        keyUp.setIntegerValueField(
            .eventSourceUserData,
            value: SpellTypeEventUserData.generatedBySpellType
        )

        guard shouldContinue() else {
            return .cancelledBeforeAttempt
        }

        switch destination {
        case .processIdentifier(let processIdentifier):
            keyDown.postToPid(processIdentifier)
            keyUp.postToPid(processIdentifier)
        case .sessionEventTap:
            keyDown.post(tap: .cgSessionEventTap)
            keyUp.post(tap: .cgSessionEventTap)
        }
        return .posted
    }
}
