enum ProductTextBytes {
    static func equals(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    static func key(_ value: String) -> [UInt8] {
        Array(value.utf8)
    }

    static func hasPrefix(_ value: String, _ prefix: String) -> Bool {
        value.utf8.starts(with: prefix.utf8)
    }

    static func hasSuffix(_ value: String, _ suffix: String) -> Bool {
        guard suffix.utf8.count <= value.utf8.count else {
            return false
        }
        return value.utf8.suffix(suffix.utf8.count)
            .elementsEqual(suffix.utf8)
    }

    static func droppingPrefix(
        _ prefix: String,
        from value: String
    ) -> String? {
        guard hasPrefix(value, prefix) else { return nil }
        return String(
            decoding: value.utf8.dropFirst(prefix.utf8.count),
            as: UTF8.self
        )
    }

    static func droppingSuffix(
        _ suffix: String,
        from value: String
    ) -> String? {
        guard hasSuffix(value, suffix) else { return nil }
        return String(
            decoding: value.utf8.dropLast(suffix.utf8.count),
            as: UTF8.self
        )
    }
}
