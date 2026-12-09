enum AutocompleteUTF8Text {
    struct Key: Hashable, Sendable {
        let text: String
        private let bytes: [UInt8]

        init(_ text: String) {
            self.text = text
            self.bytes = Array(text.utf8)
        }

        var utf8Count: Int {
            bytes.count
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.bytes == rhs.bytes
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(bytes.count)
            for byte in bytes {
                hasher.combine(byte)
            }
        }

        func utf8LexicographicallyPrecedes(_ other: Self) -> Bool {
            bytes.lexicographicallyPrecedes(other.bytes)
        }
    }

    static func equals(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    static func equals(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs else { return false }
        return equals(lhs, rhs)
    }

    static func equals(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none):
            return true
        case (.some(let lhs), .some(let rhs)):
            return equals(lhs, rhs)
        case (.none, .some), (.some, .none):
            return false
        }
    }

    static func equals(_ lhs: [String], _ rhs: [String]) -> Bool {
        guard lhs.count == rhs.count else {
            return false
        }
        return zip(lhs, rhs).allSatisfy(equals)
    }

    static func hasPrefix(_ prefix: String, in text: String) -> Bool {
        text.utf8.starts(with: prefix.utf8)
    }

    static func hasSuffix(_ suffix: String, in text: String) -> Bool {
        guard suffix.utf8.count <= text.utf8.count else {
            return false
        }
        return text.utf8.suffix(suffix.utf8.count)
            .elementsEqual(suffix.utf8)
    }

    static func droppingPrefix(
        _ prefix: String,
        from text: String
    ) -> String? {
        guard hasPrefix(prefix, in: text) else {
            return nil
        }
        return String(
            decoding: text.utf8.dropFirst(prefix.utf8.count),
            as: UTF8.self
        )
    }

    static func droppingSuffix(
        _ suffix: String,
        from text: String
    ) -> String? {
        guard hasSuffix(suffix, in: text) else {
            return nil
        }
        return String(
            decoding: text.utf8.dropLast(suffix.utf8.count),
            as: UTF8.self
        )
    }

    /// Returns the exact inserted bytes when `latest` is `previous` plus one
    /// insertion at a UTF-8 scalar boundary. No normalization equivalence is
    /// accepted.
    static func insertion(
        from previous: String,
        to latest: String
    ) -> (utf8Offset: Int, text: String)? {
        let previousBytes = Array(previous.utf8)
        let latestBytes = Array(latest.utf8)
        guard latestBytes.count > previousBytes.count else {
            return nil
        }

        let maximumSharedCount = min(
            previousBytes.count,
            latestBytes.count
        )
        var sharedCount = 0
        while sharedCount < maximumSharedCount,
              previousBytes[sharedCount] ==
                latestBytes[sharedCount] {
            sharedCount += 1
        }
        while sharedCount > 0,
              String(
                  bytes: latestBytes[..<sharedCount],
                  encoding: .utf8
              ) == nil {
            sharedCount -= 1
        }

        let insertedByteCount =
            latestBytes.count - previousBytes.count
        let insertedEnd = sharedCount + insertedByteCount
        guard insertedEnd <= latestBytes.count,
              previousBytes[sharedCount...].elementsEqual(
                  latestBytes[insertedEnd...]
              ),
              let insertedText = String(
                  bytes: latestBytes[sharedCount..<insertedEnd],
                  encoding: .utf8
              ),
              !insertedText.isEmpty else {
            return nil
        }
        return (sharedCount, insertedText)
    }

    static func inserting(
        _ insertion: String,
        atUTF8Offset offset: Int,
        in text: String
    ) -> String? {
        let textBytes = Array(text.utf8)
        guard offset >= 0,
              offset <= textBytes.count,
              String(
                  bytes: textBytes[..<offset],
                  encoding: .utf8
              ) != nil,
              String(
                  bytes: textBytes[offset...],
                  encoding: .utf8
              ) != nil else {
            return nil
        }
        var resultBytes = Array(textBytes[..<offset])
        resultBytes.append(contentsOf: insertion.utf8)
        resultBytes.append(contentsOf: textBytes[offset...])
        return String(
            decoding: resultBytes,
            as: UTF8.self
        )
    }
}
