import Foundation

enum SurfaceAdapterSurfaceID {
    static func normalized(_ rawValue: String) -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum SurfaceAdapterTextSelection {
    static func isCollapsed(length: Int) -> Bool {
        length == 0
    }

    static func isAtUTF16End(location: Int, text: String) -> Bool {
        location == text.utf16.count
    }

    static func isCollapsedAtUTF16End(
        location: Int,
        length: Int,
        text: String
    ) -> Bool {
        isCollapsed(length: length) &&
            isAtUTF16End(location: location, text: text)
    }
}
