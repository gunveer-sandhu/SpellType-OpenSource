import Foundation

/// Content-agnostic text windowing shared by email product policies.
///
/// Product adapters still choose whether context is relevant and own their
/// budgets. This helper only applies the selected limits while preserving
/// authored whitespace inside the retained text.
enum EmailContextWindow {
    struct Strategy: Equatable, Sendable {
        let maximumWordCount: Int
        let leadingWordCount: Int
        let trailingWordCount: Int
        let omissionMarker: String

        init(
            maximumWordCount: Int,
            leadingWordCount: Int,
            trailingWordCount: Int,
            omissionMarker: String
        ) {
            precondition(
                maximumWordCount >= 0,
                "Email context window maximum must be nonnegative"
            )
            precondition(
                leadingWordCount >= 0 &&
                    trailingWordCount >= 0,
                "Email context window retained counts must be nonnegative"
            )
            let omissionMarkerWordCount =
                omissionMarker
                    .split(whereSeparator: \.isWhitespace)
                    .count
            precondition(
                leadingWordCount +
                    trailingWordCount +
                    omissionMarkerWordCount <=
                    maximumWordCount,
                "Email context window strategy exceeds its maximum"
            )

            self.maximumWordCount = maximumWordCount
            self.leadingWordCount = leadingWordCount
            self.trailingWordCount = trailingWordCount
            self.omissionMarker = omissionMarker
        }
    }

    static func cappedBody(
        _ rawBody: String,
        strategy: Strategy
    ) -> String {
        guard strategy.maximumWordCount > 0 else {
            return ""
        }
        let body = EmailTextCleanup
            .normalizeNewlines(rawBody)
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        let words = whitespaceDelimitedWordRanges(
            in: body
        )
        guard words.count >
                strategy.maximumWordCount else {
            return body
        }

        guard strategy.leadingWordCount > 0,
              strategy.trailingWordCount > 0 else {
            return prefixWhitespaceWords(
                in: body,
                limit:
                    strategy.maximumWordCount
            )
        }

        let headEnd =
            words[
                strategy.leadingWordCount - 1
            ]
            .upperBound
        let tailStart =
            words[
                words.count -
                    strategy.trailingWordCount
            ]
            .lowerBound
        let head = String(body[..<headEnd])
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        let tail = String(body[tailStart...])
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        return [
            head,
            strategy.omissionMarker,
            tail,
        ]
        .joined(separator: "\n")
    }

    static func wordCount(in text: String) -> Int {
        whitespaceDelimitedWordRanges(in: text).count
    }

    static func prefixWhitespaceWords(
        in text: String,
        limit: Int
    ) -> String {
        guard limit > 0 else { return "" }
        let ranges =
            whitespaceDelimitedWordRanges(in: text)
        guard !ranges.isEmpty else {
            return text.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        }
        guard ranges.count > limit else {
            return text.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        }
        let end = ranges[limit - 1].upperBound
        return String(text[..<end])
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )
    }

    static func exactSuffix(
        of text: String,
        droppingFirstWordCount wordCountToDrop: Int
    ) -> String {
        guard wordCountToDrop > 0 else {
            return text
        }

        var index = text.startIndex
        var droppedWordCount = 0
        while index < text.endIndex,
              droppedWordCount <
                wordCountToDrop {
            while index < text.endIndex,
                  text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else {
                return ""
            }
            while index < text.endIndex,
                  !text[index].isWhitespace {
                index = text.index(after: index)
            }
            droppedWordCount += 1
        }
        while index < text.endIndex,
              text[index].isWhitespace {
            index = text.index(after: index)
        }
        return String(text[index...])
    }

    private static func whitespaceDelimitedWordRanges(
        in text: String
    ) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex,
                  text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else {
                break
            }
            let start = index
            while index < text.endIndex,
                  !text[index].isWhitespace {
                index = text.index(after: index)
            }
            ranges.append(start..<index)
        }
        return ranges
    }
}
