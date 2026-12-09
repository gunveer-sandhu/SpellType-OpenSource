enum AutocompleteTextUnit {
    static func inlineSuggestionPrefix(from text: String) -> String {
        var prefix = ""
        for character in text {
            guard isInlineSafe(character) else { break }
            prefix.append(character)
        }
        return prefix
    }

    static func acceptanceUnitPrefix(from suggestionText: String) -> String? {
        guard !suggestionText.isEmpty else { return nil }

        var index = suggestionText.startIndex
        while index < suggestionText.endIndex,
              suggestionText[index].isWhitespace {
            index = suggestionText.index(after: index)
        }
        guard index < suggestionText.endIndex else { return nil }

        let firstCharacter = suggestionText[index]
        let firstNextIndex = suggestionText.index(after: index)
        let firstNext = firstNextIndex < suggestionText.endIndex ? suggestionText[firstNextIndex] : nil
        if isAcceptanceWordStart(firstCharacter, next: firstNext) {
            var previous: Character?
            while index < suggestionText.endIndex {
                let character = suggestionText[index]
                let nextIndex = suggestionText.index(after: index)
                let next = nextIndex < suggestionText.endIndex ? suggestionText[nextIndex] : nil
                guard isAcceptanceWordContinuation(character, previous: previous, next: next) else {
                    break
                }
                previous = character
                index = nextIndex
            }
        } else {
            index = suggestionText.index(after: index)
        }

        let prefix = String(suggestionText[..<index])
        return prefix.isEmpty ? nil : prefix
    }

    static func acceptanceUnits(
        from suggestionText: String,
        preserving authorizedPrefix: String? = nil
    ) -> [String] {
        var units: [String] = []
        var remaining = suggestionText

        if let authorizedPrefix,
           !authorizedPrefix.isEmpty,
           AutocompleteUTF8Text.hasPrefix(
               authorizedPrefix,
               in: suggestionText
           ) {
            var remainingAuthorized = authorizedPrefix
            while let unit = acceptanceUnitPrefix(from: remainingAuthorized) {
                units.append(unit)
                remainingAuthorized.removeFirst(unit.count)
            }
            if remainingAuthorized.isEmpty,
               let unauthorizedRemainder =
                   AutocompleteUTF8Text.droppingPrefix(
                       authorizedPrefix,
                       from: remaining
                   ) {
                remaining = unauthorizedRemainder
            } else {
                units.removeAll(keepingCapacity: true)
            }
        }

        while let unit = acceptanceUnitPrefix(from: remaining) {
            units.append(unit)
            remaining.removeFirst(unit.count)
        }
        return units
    }

    static func acceptanceUnits(
        from suggestionText: String,
        preservingAcceptanceUnits preservedUnits: [String]
    ) -> [String] {
        guard !preservedUnits.isEmpty,
              preservedUnits.allSatisfy({ !$0.isEmpty }) else {
            return acceptanceUnits(from: suggestionText)
        }
        let preservedPrefix = preservedUnits.joined()
        guard AutocompleteUTF8Text.hasPrefix(
            preservedPrefix,
            in: suggestionText
        ) else {
            return acceptanceUnits(from: suggestionText)
        }

        var units = preservedUnits
        var remaining = AutocompleteUTF8Text.droppingPrefix(
            preservedPrefix,
            from: suggestionText
        ) ?? suggestionText
        while let unit = acceptanceUnitPrefix(from: remaining) {
            units.append(unit)
            remaining.removeFirst(unit.count)
        }
        return units
    }

    private static func isInlineSafe(_ character: Character) -> Bool {
        var containsBase = false
        var containsMark = false
        var containsEmojiModifier = false
        var containsNonWhitespaceBase = false
        for scalar in character.unicodeScalars {
            if scalar.properties.isEmojiModifier {
                containsEmojiModifier = true
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                return false
            case .nonspacingMark, .spacingMark, .enclosingMark:
                containsMark = true
                continue
            default:
                containsBase = true
                if scalar.properties.generalCategory != .spaceSeparator {
                    containsNonWhitespaceBase = true
                }
            }
        }
        if (containsMark || containsEmojiModifier), !containsNonWhitespaceBase {
            return false
        }
        return containsBase
    }

    private static func isAcceptanceWordStart(
        _ character: Character,
        next: Character?
    ) -> Bool {
        character.isLetter ||
            character.isNumber ||
            (isApostrophe(character) && next?.isLetter == true)
    }

    private static func isAcceptanceWordContinuation(
        _ character: Character,
        previous: Character?,
        next: Character?
    ) -> Bool {
        if character.isLetter || character.isNumber {
            return true
        }
        if isApostrophe(character) {
            return next?.isLetter == true
        }
        if character == "_" || character == "-" {
            return isWordBody(previous) && isWordBody(next)
        }
        return false
    }

    private static func isWordBody(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber
    }

    private static func isApostrophe(_ character: Character) -> Bool {
        character == "'" || character == "\u{2019}"
    }
}
