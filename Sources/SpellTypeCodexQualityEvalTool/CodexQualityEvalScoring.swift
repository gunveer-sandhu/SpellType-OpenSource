import Foundation
import SpellTypeProductWritingContracts

struct CodexQualityEvalScore: Equatable {
    let matchedPrefixCharacters: Int
    let expectedContinuationCharacters: Int
    let matchedPrefixRatio: Double
    let emptyOutput: Bool
    let roleLabelLeakage: Bool
    let contextEcho: Bool
    let maximumContextOverlapWordCount: Int
    let maximumUnexpectedContextEchoWordCount: Int
}

struct CodexQualityEvalCompatibilityScore: Equatable {
    let compatible: Bool
    let bestTarget: String
    let matchedCharacters: Int
    let matchedRatio: Double
}

enum CodexQualityEvalScoring {
    static let contextEchoMinimumWordCount = 3

    private static let roleLabelPattern = try! NSRegularExpression(
        pattern:
            #"(?i)(?:^|[\r\n]|[.!?;][ \t]+)[ \t]*((?:(?:agent|assistant|developer|system|tool|user)|(?:student|speaker|participant|instructor)[ \t]+\d{1,3}):)[ \t]*"#
    )

    /// Exact character-prefix scoring estimates literal keystrokes saved against
    /// one fixed synthetic target. It deliberately does not judge semantic
    /// equivalence between a generated alternative and that target.
    static func score(
        continuation: String,
        expectedContinuation: String,
        contextTurns: [ChatProductContextTurn],
        precedingText: String = ""
    ) -> CodexQualityEvalScore {
        let matchedCharacters = longestCommonPrefixCharacterCount(
            continuation,
            expectedContinuation
        )
        let expectedCharacterCount = expectedContinuation.count
        let ratio = expectedCharacterCount == 0
            ? 1
            : Double(matchedCharacters) / Double(expectedCharacterCount)
        let contextOverlapWordCount = maximumContextOverlapWordCount(
            continuation: continuation,
            contextTurns: contextTurns
        )
        let unexpectedContextEchoWordCount =
            maximumUnexpectedContextEchoWordCount(
                continuation: continuation,
                expectedContinuation: expectedContinuation,
                contextTurns: contextTurns
            )
        return CodexQualityEvalScore(
            matchedPrefixCharacters: matchedCharacters,
            expectedContinuationCharacters: expectedCharacterCount,
            matchedPrefixRatio: rounded(ratio, places: 4),
            emptyOutput: continuation
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty,
            roleLabelLeakage: containsRoleLabel(
                in: continuation,
                precedingText: precedingText
            ),
            contextEcho:
                unexpectedContextEchoWordCount >=
                    contextEchoMinimumWordCount,
            maximumContextOverlapWordCount:
                contextOverlapWordCount,
            maximumUnexpectedContextEchoWordCount:
                unexpectedContextEchoWordCount
        )
    }

    /// Measures whether the deterministic continuation remains on one of the
    /// human-authored acceptable paths. Either side may end first because the
    /// model and evaluator can use different finite generation budgets.
    static func compatibilityScore(
        continuation: String,
        acceptableContinuations: [String]
    ) -> CodexQualityEvalCompatibilityScore {
        precondition(!acceptableContinuations.isEmpty)
        return acceptableContinuations.map { target in
            let matchedCharacters = longestCommonPrefixCharacterCount(
                continuation,
                target
            )
            let compatible = !continuation.isEmpty &&
                (target.hasPrefix(continuation) ||
                    continuation.hasPrefix(target))
            return CodexQualityEvalCompatibilityScore(
                compatible: compatible,
                bestTarget: target,
                matchedCharacters: matchedCharacters,
                matchedRatio: rounded(
                    min(
                        1,
                        Double(matchedCharacters) /
                            Double(max(1, target.count))
                    ),
                    places: 4
                )
            )
        }.max { lhs, rhs in
            if lhs.compatible != rhs.compatible {
                return !lhs.compatible && rhs.compatible
            }
            if lhs.matchedRatio != rhs.matchedRatio {
                return lhs.matchedRatio < rhs.matchedRatio
            }
            return lhs.matchedCharacters < rhs.matchedCharacters
        }!
    }

    private static func longestCommonPrefixCharacterCount(
        _ lhs: String,
        _ rhs: String
    ) -> Int {
        zip(lhs, rhs).prefix { $0 == $1 }.count
    }

    private static func containsRoleLabel(
        in continuation: String,
        precedingText: String
    ) -> Bool {
        let combined = precedingText + continuation
        let range = NSRange(
            combined.startIndex..<combined.endIndex,
            in: combined
        )
        let candidateStart = precedingText.utf16.count
        let candidateEnd = candidateStart + continuation.utf16.count
        return roleLabelPattern.matches(
            in: combined,
            range: range
        ).contains { match in
            let roleRange = match.range(at: 1)
            return roleRange.location != NSNotFound &&
                roleRange.location < candidateEnd &&
                NSMaxRange(roleRange) > candidateStart
        }
    }

    private static func maximumContextOverlapWordCount(
        continuation: String,
        contextTurns: [ChatProductContextTurn]
    ) -> Int {
        let continuationWords = comparisonWords(in: continuation)
        guard !continuationWords.isEmpty else { return 0 }
        return contextTurns.reduce(0) { maximum, turn in
            max(
                maximum,
                longestCommonContiguousWordCount(
                    continuationWords,
                    comparisonWords(in: turn.text)
                )
            )
        }
    }

    private static func maximumUnexpectedContextEchoWordCount(
        continuation: String,
        expectedContinuation: String,
        contextTurns: [ChatProductContextTurn]
    ) -> Int {
        let continuationWords = comparisonWords(in: continuation)
        let expectedWords = comparisonWords(in: expectedContinuation)
        let contextWordLists = contextTurns.map {
            comparisonWords(in: $0.text)
        }
        guard !continuationWords.isEmpty,
              contextWordLists.contains(where: { !$0.isEmpty }) else {
            return 0
        }
        for length in stride(
            from: continuationWords.count,
            through: 1,
            by: -1
        ) {
            for start in 0...(continuationWords.count - length) {
                let phrase = Array(
                    continuationWords[start..<(start + length)]
                )
                if contextWordLists.contains(where: {
                    containsContiguousWords(phrase, in: $0)
                }),
                   !containsContiguousWords(phrase, in: expectedWords) {
                    return length
                }
            }
        }
        return 0
    }

    private static func containsContiguousWords(
        _ phrase: [String],
        in words: [String]
    ) -> Bool {
        guard !phrase.isEmpty, phrase.count <= words.count else {
            return false
        }
        for start in 0...(words.count - phrase.count) {
            if Array(words[start..<(start + phrase.count)]) == phrase {
                return true
            }
        }
        return false
    }

    private static func comparisonWords(in text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).compactMap { rawWord in
            let word = rawWord
                .trimmingCharacters(in: .punctuationCharacters)
                .lowercased()
            return word.isEmpty ? nil : word
        }
    }

    private static func longestCommonContiguousWordCount(
        _ lhs: [String],
        _ rhs: [String]
    ) -> Int {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        var previous = Array(repeating: 0, count: rhs.count + 1)
        var maximum = 0
        for lhsWord in lhs {
            var current = Array(repeating: 0, count: rhs.count + 1)
            for rhsIndex in rhs.indices where lhsWord == rhs[rhsIndex] {
                current[rhsIndex + 1] = previous[rhsIndex] + 1
                maximum = max(maximum, current[rhsIndex + 1])
            }
            previous = current
        }
        return maximum
    }

    static func rounded(_ value: Double, places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded() / scale
    }
}
