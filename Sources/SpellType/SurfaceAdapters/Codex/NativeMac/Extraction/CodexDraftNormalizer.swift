import Foundation

enum CodexDraftNormalizer {
    static func emptyPlaceholderDecorationIfNeeded(
        rawDraft: String,
        selectedRange: CodexTextRange,
        placeholder: String,
        readDecoration: () -> Bool
    ) -> Bool {
        guard requiresEmptyPlaceholderProof(
            rawDraft: rawDraft,
            selectedRange: selectedRange,
            placeholder: placeholder
        ) else {
            return false
        }
        return readDecoration()
    }

    static func normalize(
        rawDraft: String,
        selectedRange: CodexTextRange,
        placeholder: String,
        hasEmptyPlaceholderDecoration: Bool
    ) -> String {
        let draft = canonicalDraft(rawDraft)
        if draft.isEmpty {
            return ""
        }
        if hasEmptyPlaceholderDecoration,
           selectedRange.location == 0,
           selectedRange.length == 0,
           (draft == "\n" ||
               isEmptyComposerPlaceholder(draft, placeholder: placeholder)) {
            return ""
        }
        return draft
    }

    private static func requiresEmptyPlaceholderProof(
        rawDraft: String,
        selectedRange: CodexTextRange,
        placeholder: String
    ) -> Bool {
        guard selectedRange.location == 0,
              selectedRange.length == 0 else {
            return false
        }
        let draft = canonicalDraft(rawDraft)
        return draft == "\n" ||
            isEmptyComposerPlaceholder(draft, placeholder: placeholder)
    }

    private static func canonicalDraft(_ rawDraft: String) -> String {
        rawDraft
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    private static func isEmptyComposerPlaceholder(
        _ draft: String,
        placeholder: String
    ) -> Bool {
        let normalized = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return false
        }
        let normalizedPlaceholder = placeholder.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedPlaceholder.isEmpty,
           normalized == normalizedPlaceholder {
            return true
        }
        return normalized.isCodexComposerPlaceholderLine
    }
}

private extension String {
    var isCodexComposerPlaceholderLine: Bool {
        let normalized = codexComposerPlaceholderNormalized()
        return normalized == "ask codex" ||
            normalized == "ask for follow up changes" ||
            normalized == "do anything" ||
            normalized == "add an optional comment…"
    }

    private func codexComposerPlaceholderNormalized() -> String {
        replacingOccurrences(of: "\u{2010}", with: " ")
            .replacingOccurrences(of: "\u{2011}", with: " ")
            .replacingOccurrences(of: "\u{2012}", with: " ")
            .replacingOccurrences(of: "\u{2013}", with: " ")
            .replacingOccurrences(of: "\u{2014}", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
