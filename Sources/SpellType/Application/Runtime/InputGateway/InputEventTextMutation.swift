import SpellTypeInputEvents

extension KeystrokeEvent {
    var isClipboardCommandThatMustWaitForProtectedLease: Bool {
        guard modifiers.contains(.command),
              case .character(let character) = type else {
            return false
        }
        return ["c", "v", "x"].contains(character.lowercased())
    }

    var affectsTextEntry: Bool {
        guard !modifiers.contains(.command), !modifiers.contains(.control) else {
            return false
        }

        switch type {
        case .character, .backspace, .enter, .tab:
            return true
        case .navigation, .modifier, .escape, .systemKey:
            return false
        }
    }

    var requiresRuntimeTextMutationRefresh: Bool {
        isGenericHostTextMutation
    }

    var invalidatesSuggestionAcceptability: Bool {
        if requiresRuntimeTextMutationRefresh {
            return true
        }
        switch type {
        case .character:
            return modifiers.contains(.command) || modifiers.contains(.control)
        case .backspace, .enter:
            return true
        case .tab, .escape, .navigation, .modifier, .systemKey:
            return false
        }
    }

    var invalidatesSuggestionPlacement: Bool {
        switch type {
        case .escape, .navigation:
            return true
        case .tab:
            return !modifiers.intersection([.shift, .control, .option, .command, .function]).isEmpty
        case .character, .backspace, .enter, .modifier, .systemKey:
            return false
        }
    }
}
