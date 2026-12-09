import Foundation

public enum ChatTextCleanup {
    public static func joinedContext(_ blocks: [String]) -> String {
        blocks.joined(separator: "\n")
    }

    public static func words(in text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func suffixWords(in text: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        return Array(words(in: text).suffix(limit))
    }

    public static func text(from words: [String]) -> String {
        words.joined(separator: " ")
    }

    /// Returns an exact suffix of `text` after removing complete leading
    /// words. Whitespace inside the retained suffix is left untouched so a
    /// prompt window remains projectable against the host's verbatim draft.
    public static func text(
        byDroppingFirstWords count: Int,
        from text: String
    ) -> String {
        guard count > 0 else { return text }

        var index = text.startIndex
        var droppedWordCount = 0
        while index < text.endIndex,
              droppedWordCount < count {
            while index < text.endIndex,
                  text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { return "" }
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

    public static func normalizedWhitespace(_ text: String) -> String {
        words(in: text).joined(separator: " ")
    }
}
