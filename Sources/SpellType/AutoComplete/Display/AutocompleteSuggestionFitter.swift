import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff

struct AutocompleteFittedSuggestion: Equatable, Sendable {
    let suggestionText: String
    let acceptanceUnits: [String]
    let requiredInlineWidth: Double
    let stopReason: AutocompleteSuggestionFitStopReason
    let sourceInlineTextLength: Int
    let remainingInlineTextLength: Int
    let terminalGenerationTermination: InferenceGenerationTermination?

    static func == (
        lhs: AutocompleteFittedSuggestion,
        rhs: AutocompleteFittedSuggestion
    ) -> Bool {
        AutocompleteUTF8Text.equals(
            lhs.suggestionText,
            rhs.suggestionText
        ) &&
            AutocompleteUTF8Text.equals(
                lhs.acceptanceUnits,
                rhs.acceptanceUnits
            ) &&
            lhs.requiredInlineWidth ==
                rhs.requiredInlineWidth &&
            lhs.stopReason == rhs.stopReason &&
            lhs.sourceInlineTextLength ==
                rhs.sourceInlineTextLength &&
            lhs.remainingInlineTextLength ==
                rhs.remainingInlineTextLength &&
            lhs.terminalGenerationTermination ==
                rhs.terminalGenerationTermination
    }
}

struct AutocompleteVisibleSuggestionKey: Equatable, Sendable {
    let suggestionText: String
    let acceptanceUnits: [String]

    init(_ suggestion: AutocompleteFittedSuggestion) {
        self.suggestionText = suggestion.suggestionText
        self.acceptanceUnits = suggestion.acceptanceUnits
    }

    static func == (
        lhs: AutocompleteVisibleSuggestionKey,
        rhs: AutocompleteVisibleSuggestionKey
    ) -> Bool {
        AutocompleteUTF8Text.equals(
            lhs.suggestionText,
            rhs.suggestionText
        ) &&
            AutocompleteUTF8Text.equals(
                lhs.acceptanceUnits,
                rhs.acceptanceUnits
            )
    }
}

enum AutocompleteSuggestionFitStopReason: String, Equatable, Sendable {
    case inputExhausted
    case unprovenFinalLexicalBoundary
    case widthLimit
    case visibleUnitLimit
    case progressiveSafetyLimit
}

struct AutocompleteSuggestionFitUnavailable: Equatable, Sendable {
    let reason: AutocompleteSuggestionFitUnavailableReason
}

enum AutocompleteSuggestionFitUnavailableReason: String, Equatable, Sendable {
    case invalidBoundary
    case noFirstAcceptanceUnit
    case unprovenFinalLexicalBoundary
    case noInlineWidth
    case firstAcceptanceUnitWidthLimit
    case progressiveSafetyLimit
}

enum AutocompleteSuggestionFitOutcome: Equatable, Sendable {
    case fitted(AutocompleteFittedSuggestion)
    case unavailable(AutocompleteSuggestionFitUnavailable)
}

enum AutocompleteSuggestionFitter {
    static func fit(
        chunk0: String,
        chunk1: String?,
        chunk0Facts: AutocompleteScopedTokenEvidence?,
        chunk1Facts: AutocompleteScopedTokenEvidence?,
        chunk0TerminalBoundaryProvenByTopUp: Bool = false,
        authorizedVisibleAcceptanceUnits: [String]?,
        pendingVisibleAcceptanceUnits: [String]?,
        precedingText: String,
        qualityContext: AutocompleteCandidateQualityContext?,
        candidateExtent: AutocompleteCandidateExtent,
        placement: SuggestionPlacement,
        textMeasurer: any AutocompleteTextMeasuring,
        maxAcceptanceUnits: Int
    ) -> AutocompleteSuggestionFitOutcome {
        let inlineSuggestion = AutocompleteTextUnit.inlineSuggestionPrefix(
            from: chunk0 + (chunk1 ?? "")
        )
        guard hasValidBoundary(inlineSuggestion, after: precedingText) else {
            return unavailable(.invalidBoundary)
        }
        let pendingVisiblePrefix = pendingVisibleAcceptanceUnits?.joined()
        let hasMatchingPendingBoundary = pendingVisiblePrefix.map {
            !$0.isEmpty &&
                AutocompleteUTF8Text.hasPrefix(
                    $0,
                    in: inlineSuggestion
                )
        } == true
        // Pending display units may preserve parsing boundaries, but only a
        // prefix that was actually rendered is authorized product behavior.
        // Do not promote an unrendered pending plan into authorization.
        let authorizedUnits: [String]? = authorizedVisibleAcceptanceUnits.flatMap {
            units -> [String]? in
            guard !units.isEmpty,
                  units.allSatisfy({ !$0.isEmpty }),
                  AutocompleteUTF8Text.hasPrefix(
                      units.joined(),
                      in: inlineSuggestion
                  ) else { return nil }
            return units
        }
        let authorizedPrefix = authorizedUnits?.joined()
        let prefixAuthorization =
            AutocompleteCandidateQualityPolicy.prefixAuthorization(
                for: inlineSuggestion,
                context: qualityContext,
                extent: candidateExtent
            )
        let authorizedUTF8Count = authorizedPrefix?.utf8.count ?? 0
        // Authorization is append-only for the lifetime of an opportunity.
        // Absolute logical-candidate analysis may later locate a terminal
        // taint before the consumed frontier, but it cannot revoke units that
        // were already rendered under an earlier open-prefix proof.
        let effectiveSafeUTF8Count = max(
            authorizedUTF8Count,
            prefixAuthorization.safeUTF8Count
        )
        let parsedAcceptanceUnits: [String]
        if let authorizedUnits {
            parsedAcceptanceUnits = AutocompleteTextUnit.acceptanceUnits(
                from: inlineSuggestion,
                preservingAcceptanceUnits: authorizedUnits
            )
        } else if hasMatchingPendingBoundary, let pendingVisibleAcceptanceUnits {
            parsedAcceptanceUnits = AutocompleteTextUnit.acceptanceUnits(
                from: inlineSuggestion,
                preservingAcceptanceUnits: pendingVisibleAcceptanceUnits
            )
        } else {
            parsedAcceptanceUnits = AutocompleteTextUnit.acceptanceUnits(from: inlineSuggestion)
        }
        let finalLexicalBoundaryIsProven = finalLexicalBoundaryIsProven(
            inlineSuggestion: inlineSuggestion,
            acceptanceUnits: parsedAcceptanceUnits,
            terminalEvidence: chunk1 == nil ? chunk0Facts : chunk1Facts,
            terminalBoundaryOverride: chunk1 == nil &&
                chunk0TerminalBoundaryProvenByTopUp
        )
        let authorizedVisiblePrefixLength =
            authorizedPrefix?.utf8.count ?? 0
        let parsedLength = parsedAcceptanceUnits.reduce(0) {
            $0 + $1.utf8.count
        }
        let withheldUnprovenFinalLexicalUnit = !finalLexicalBoundaryIsProven &&
            authorizedVisiblePrefixLength < parsedLength
        let lexicallyProvenAcceptanceUnits = withheldUnprovenFinalLexicalUnit
            ? Array(parsedAcceptanceUnits.dropLast())
            : parsedAcceptanceUnits
        var safeUTF8Count = 0
        let candidateAcceptanceUnits = Array(
            lexicallyProvenAcceptanceUnits.prefix { unit in
                let nextUTF8Count = safeUTF8Count + unit.utf8.count
                guard nextUTF8Count <=
                    effectiveSafeUTF8Count else {
                    return false
                }
                safeUTF8Count = nextUTF8Count
                return true
            }
        )
        let progressiveSafetyLimited =
            candidateAcceptanceUnits.count <
                lexicallyProvenAcceptanceUnits.count
        guard let firstUnit = candidateAcceptanceUnits.first else {
            if progressiveSafetyLimited {
                return unavailable(.progressiveSafetyLimit)
            }
            if withheldUnprovenFinalLexicalUnit {
                return unavailable(.unprovenFinalLexicalBoundary)
            }
            return unavailable(.noFirstAcceptanceUnit)
        }

        let availableWidth = Double(placement.remainingInlineWidth)
        guard availableWidth.isFinite, availableWidth > 0 else {
            return unavailable(.noInlineWidth)
        }

        let style = AutocompleteTextStyle(
            fontName: placement.fontName,
            fontSize: placement.fontSize.map { Double($0) },
            lineHeight: placement.lineHeight.map { Double($0) }
        )

        guard fits(firstUnit, style: style, availableWidth: availableWidth, textMeasurer: textMeasurer) else {
            return unavailable(.firstAcceptanceUnitWidthLimit)
        }

        var acceptanceUnits = [firstUnit]
        var fittedText = firstUnit
        var remainingText =
            AutocompleteUTF8Text.droppingPrefix(
                firstUnit,
                from: inlineSuggestion
            ) ?? ""
        var stopReason = progressiveSafetyLimited
            ? AutocompleteSuggestionFitStopReason.progressiveSafetyLimit
            : withheldUnprovenFinalLexicalUnit
                ? .unprovenFinalLexicalBoundary
                : .inputExhausted

        for nextUnit in candidateAcceptanceUnits.dropFirst() {
            guard acceptanceUnits.count < maxAcceptanceUnits else {
                stopReason = .visibleUnitLimit
                break
            }
            let candidate = fittedText + nextUnit
            guard fits(candidate, style: style, availableWidth: availableWidth, textMeasurer: textMeasurer) else {
                stopReason = .widthLimit
                break
            }
            acceptanceUnits.append(nextUnit)
            fittedText = candidate
            remainingText =
                AutocompleteUTF8Text.droppingPrefix(
                    nextUnit,
                    from: remainingText
                ) ?? ""
        }

        if isStandalonePunctuationSuggestion(firstUnit: firstUnit, fittedText: fittedText) {
            let terminalGenerationTermination = (chunk1 == nil ? chunk0Facts : chunk1Facts)?
                .runtimeFacts.generationTermination
            let punctuationNeedsBoundaryTopUp = remainingText.isEmpty &&
                generationStoppedAtBudget(terminalGenerationTermination)
            if punctuationNeedsBoundaryTopUp {
                var boundaryProvenAcceptanceUnits = acceptanceUnitPrefix(
                    from: acceptanceUnits,
                    coveredBy: authorizedPrefix,
                    within: inlineSuggestion
                )
                if chunk0TerminalBoundaryProvenByTopUp {
                    let modelProvenAcceptanceUnits = acceptanceUnitPrefix(
                        from: acceptanceUnits,
                        coveredBy: chunk0,
                        within: inlineSuggestion
                    )
                    if modelProvenAcceptanceUnits.joined().utf8.count >
                        boundaryProvenAcceptanceUnits.joined().utf8.count {
                        boundaryProvenAcceptanceUnits = modelProvenAcceptanceUnits
                    }
                }
                if !boundaryProvenAcceptanceUnits.isEmpty {
                    let boundaryProvenText = boundaryProvenAcceptanceUnits.joined()
                    guard let requiredInlineWidth = requiredInlineWidth(
                        of: boundaryProvenText,
                        style: style,
                        textMeasurer: textMeasurer
                    ) else {
                        return unavailable(.noInlineWidth)
                    }
                    return .fitted(AutocompleteFittedSuggestion(
                        suggestionText: boundaryProvenText,
                        acceptanceUnits: boundaryProvenAcceptanceUnits,
                        requiredInlineWidth: requiredInlineWidth,
                        stopReason: .unprovenFinalLexicalBoundary,
                        sourceInlineTextLength: inlineSuggestion.count,
                        remainingInlineTextLength: inlineSuggestion.count - boundaryProvenText.count,
                        terminalGenerationTermination: terminalGenerationTermination
                    ))
                }
                return unavailable(.unprovenFinalLexicalBoundary)
            }
        }

        guard let requiredInlineWidth = requiredInlineWidth(
            of: fittedText,
            style: style,
            textMeasurer: textMeasurer
        ) else {
            return unavailable(.noInlineWidth)
        }
        return .fitted(AutocompleteFittedSuggestion(
            suggestionText: fittedText,
            acceptanceUnits: acceptanceUnits,
            requiredInlineWidth: requiredInlineWidth,
            stopReason: stopReason,
            sourceInlineTextLength: inlineSuggestion.count,
            remainingInlineTextLength: remainingText.count,
            terminalGenerationTermination: (chunk1 == nil ? chunk0Facts : chunk1Facts)?
                .runtimeFacts.generationTermination
        ))
    }

    private static func unavailable(
        _ reason: AutocompleteSuggestionFitUnavailableReason
    ) -> AutocompleteSuggestionFitOutcome {
        .unavailable(AutocompleteSuggestionFitUnavailable(
            reason: reason
        ))
    }

    private static func fits(
        _ text: String,
        style: AutocompleteTextStyle,
        availableWidth: Double,
        textMeasurer: any AutocompleteTextMeasuring
    ) -> Bool {
        let width = textMeasurer.width(of: text, style: style)
        return width.isFinite && width >= 0 && width <= availableWidth
    }

    private static func requiredInlineWidth(
        of text: String,
        style: AutocompleteTextStyle,
        textMeasurer: any AutocompleteTextMeasuring
    ) -> Double? {
        let width = textMeasurer.width(of: text, style: style)
        return width.isFinite && width >= 0 ? width : nil
    }

    private static func finalLexicalBoundaryIsProven(
        inlineSuggestion: String,
        acceptanceUnits: [String],
        terminalEvidence: AutocompleteScopedTokenEvidence?,
        terminalBoundaryOverride: Bool
    ) -> Bool {
        guard let finalUnit = acceptanceUnits.last,
              let finalCharacter = finalUnit.last else {
            return true
        }
        let endsInLexicalBody = finalCharacter.isLetter || finalCharacter.isNumber
        let endsInDanglingWordJoiner = ["'", "’", "-", "_"].contains(finalCharacter)
        guard endsInLexicalBody || endsInDanglingWordJoiner else { return true }
        if terminalBoundaryOverride { return true }
        let parsedLength = acceptanceUnits.reduce(0) {
            $0 + $1.utf8.count
        }
        if parsedLength < inlineSuggestion.utf8.count {
            return true
        }
        switch terminalEvidence?.runtimeFacts.generationTermination {
        case .stopToken, .inlineBoundary:
            return true
        case .visibleTokenBudget,
             .healingReplayLimit,
             .modelTokenLimit,
             .producerCancelled,
             .streamEnded,
             .none:
            return false
        }
    }

    private static func generationStoppedAtBudget(
        _ termination: InferenceGenerationTermination?
    ) -> Bool {
        switch termination {
        case .visibleTokenBudget, .healingReplayLimit, .modelTokenLimit:
            return true
        case .stopToken, .inlineBoundary, .producerCancelled, .streamEnded, .none:
            return false
        }
    }

    private static func hasValidBoundary(
        _ suggestion: String,
        after precedingText: String
    ) -> Bool {
        guard AutocompleteBoundaryWhitespace
            .precedingTextOwnsBoundaryWhitespace(precedingText),
              let first = suggestion.first else {
            return true
        }
        guard !first.isWhitespace else { return false }
        return !isSuffixPunctuation(first)
    }

    private static func isSuffixPunctuation(_ character: Character) -> Bool {
        if character == "'" || character == "\u{2019}" {
            return true
        }
        return character.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .closePunctuation,
                 .connectorPunctuation,
                 .dashPunctuation,
                 .finalPunctuation,
                 .otherPunctuation:
                return true
            default:
                return false
            }
        }
    }

    private static func startsWithInlinePunctuation(_ text: String) -> Bool {
        guard let first = text.first,
              !first.isWhitespace,
              !first.isLetter,
              !first.isNumber else {
            return false
        }
        return first.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .closePunctuation,
                 .connectorPunctuation,
                 .dashPunctuation,
                 .finalPunctuation,
                 .initialPunctuation,
                 .openPunctuation,
                 .otherPunctuation:
                return true
            default:
                return false
            }
        }
    }

    private static func isStandalonePunctuationSuggestion(
        firstUnit: String,
        fittedText: String
    ) -> Bool {
        let trimmedFirstUnit = String(firstUnit.drop(while: { $0.isWhitespace }))
        guard startsWithInlinePunctuation(trimmedFirstUnit) else { return false }
        return !fittedText.contains { $0.isLetter || $0.isNumber }
    }

    private static func acceptanceUnitPrefix(
        from fittedAcceptanceUnits: [String],
        coveredBy safePrefix: String?,
        within inlineSuggestion: String
    ) -> [String] {
        guard let safePrefix,
              !safePrefix.isEmpty else {
            return []
        }

        let compatibleSafeText: String
        if AutocompleteUTF8Text.hasPrefix(
            safePrefix,
            in: inlineSuggestion
        ) {
            compatibleSafeText = safePrefix
        } else if AutocompleteUTF8Text.hasPrefix(
            inlineSuggestion,
            in: safePrefix
        ) {
            compatibleSafeText = inlineSuggestion
        } else {
            return []
        }

        var acceptedUnits: [String] = []
        var acceptedText = ""
        for unit in fittedAcceptanceUnits {
            let candidateText = acceptedText + unit
            guard AutocompleteUTF8Text.hasPrefix(
                candidateText,
                in: compatibleSafeText
            ) else {
                break
            }
            acceptedUnits.append(unit)
            acceptedText = candidateText
        }
        return acceptedUnits
    }

}
