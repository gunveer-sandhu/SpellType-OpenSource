enum SlackComposeCurrentness {
    static func normalizedNativeDraft(
        _ rawDraft: String
    ) -> String {
        isNativeEmptyComposeSentinel(rawDraft)
            ? ""
            : rawDraft
    }

    static func isCollapsedAtDraftEnd(
        _ range: SlackComposeTextRange,
        rawDraft: String,
        normalizedDraft: String
    ) -> Bool {
        guard SurfaceAdapterTextSelection.isCollapsed(length: range.length) else { return false }

        if SurfaceAdapterTextSelection.isAtUTF16End(
            location: range.location,
            text: normalizedDraft
        ) {
            return true
        }

        return normalizedDraft.isEmpty
            && isNativeEmptyComposeSentinel(rawDraft)
            && range.location == rawDraft.utf16.count
    }

    private static func isNativeEmptyComposeSentinel(_ rawDraft: String) -> Bool {
        !rawDraft.isEmpty && rawDraft.allSatisfy { character in
            character == "\n" || character == "\r"
        }
    }
}
