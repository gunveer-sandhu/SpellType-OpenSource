import AppKit
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff

enum GoogleDocsEnterInputBehavior: Equatable {
    case focusBoundary
    case projectedNewline
}

struct GoogleDocsRuntimeInputPolicy {
    let enterBehavior: GoogleDocsEnterInputBehavior

    func requiresFocusBoundaryReset(
        for event: KeystrokeEvent,
        hasCapturedTab: Bool
    ) -> Bool {
        switch event.type {
        case .tab:
            return !hasCapturedTab
        case .escape, .navigation, .systemKey:
            return true
        case .modifier:
            return false
        case .character(let insertedText):
            if !insertedText.isEmpty,
               event.modifiers.intersection([.command, .control, .function]).isEmpty {
                return false
            }
        case .backspace, .enter:
            break
        }

        if !event.modifiers.intersection([
            .command,
            .control,
            .option,
            .function,
        ]).isEmpty {
            return true
        }

        switch event.type {
        case .backspace:
            return event.keyCode != 51
        case .enter:
            return enterBehavior == .focusBoundary
        case .character:
            return false
        case .tab, .escape, .navigation, .modifier, .systemKey:
            return true
        }
    }

    func canProjectWithoutLiveRead(_ event: KeystrokeEvent) -> Bool {
        switch event.type {
        case .character(let insertedText):
            let allowedModifiers: NSEvent.ModifierFlags = [
                .shift,
                .option,
                .capsLock,
                .numericPad,
            ]
            return !insertedText.isEmpty &&
                event.modifiers.subtracting(allowedModifiers).isEmpty
        case .backspace:
            return event.keyCode == 51 &&
                event.modifiers.subtracting(.capsLock).isEmpty
        case .enter:
            let allowedModifiers: NSEvent.ModifierFlags = [
                .shift,
                .capsLock,
                .numericPad,
            ]
            return enterBehavior == .projectedNewline &&
                event.modifiers.subtracting(allowedModifiers).isEmpty
        case .navigation, .tab, .escape, .modifier, .systemKey:
            return false
        }
    }

    func projectedDisplayReadiness(
        for event: KeystrokeEvent
    ) -> SuggestionKeystrokeProjectionDisplayReadiness {
        guard enterBehavior == .projectedNewline,
              event.modifiers
                .subtracting([.shift, .capsLock, .numericPad])
                .isEmpty,
              case .enter = event.type else {
            return .preserveCurrent
        }
        return .suspendUntilLiveProof
    }

    func projectsEnterAsNewline(_ event: KeystrokeEvent) -> Bool {
        _ = event
        return enterBehavior == .projectedNewline
    }
}

enum GoogleDocsRuntimeCaretPolicy {
    case authoritativeAfterSettle(delayNanoseconds: UInt64)
    case preserveCurrentSurface

    func shouldRefreshSurfaceAfterCaretMove(_ event: KeystrokeEvent) -> Bool {
        guard case .authoritativeAfterSettle = self,
              case .navigation = event.type else {
            return false
        }
        return true
    }

    func settleIfNeeded(_ refresh: RuntimeSurfaceProofRefresh) async {
        guard case .authoritativeAfterSettle(let delayNanoseconds) = self,
              delayNanoseconds > 0,
              refresh.reason == .mouseFocusChanged ||
                refresh.reason == .caretMoved else {
            return
        }
        try? await Task.sleep(nanoseconds: delayNanoseconds)
    }

    func shouldClearDraftTruth(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> Bool {
        guard case .authoritativeAfterSettle = self else {
            return false
        }
        return refresh.reason == .mouseFocusChanged ||
            refresh.reason == .caretMoved
    }
}
