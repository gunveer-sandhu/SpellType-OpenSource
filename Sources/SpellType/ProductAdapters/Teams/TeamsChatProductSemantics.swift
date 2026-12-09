import Foundation
import SpellTypeSurfaceProductContracts

public enum TeamsQuotedReplyBaseProductKind:
    Equatable,
    Sendable
{
    case directChat
    case groupChat
    case channel
    case unknown
}

public enum TeamsComposeProductKind: Equatable, Sendable {
    case directChat
    case groupChat
    case channel
    case quotedReply(TeamsQuotedReplyBaseProductKind)
    case unknown
}

public enum TeamsChatProductSemantics {
    public static func composeKind(
        for surface: TeamsSurfaceProductContract
    ) -> TeamsComposeProductKind {
        let base = baseKind(
            fromWindowTitle:
                surface.compose.windowTitle
        )
        guard surface.compose.quotedPrefixEvidence != nil else {
            return base
        }
        return .quotedReply(quotedReplyBase(from: base))
    }

    static func quotedReplyContextBlock(
        for surface: TeamsSurfaceProductContract
    ) -> ContextTextBlock? {
        guard let evidence =
                surface.compose.quotedPrefixEvidence,
              case .quotedReply(let base) =
                composeKind(for: surface),
              base != .channel,
              base != .unknown else {
            return nil
        }
        return quotedReplyContextBlock(from: evidence)
    }

    static func contextBlocks(
        from evidence:
            [TeamsTranscriptMessageEvidence]?
    ) -> [ContextTextBlock]? {
        guard let evidence else { return [] }
        var blocks: [ContextTextBlock] = []
        blocks.reserveCapacity(evidence.count)
        for message in evidence {
            switch message.kind {
            case .hostControl:
                continue
            case .authored:
                let content = joinedInlineFragments(
                    message.rawContentFragments
                )
                guard !content.isEmpty else {
                    // One structurally authored message with no usable
                    // textual content invalidates the observed frame.
                    return nil
                }
                let author = joinedInlineFragments(
                    message.rawAuthorFragments
                )
                blocks.append(ContextTextBlock(
                    text: content,
                    proximityRank:
                        message.proximityRank,
                    speakerLabel:
                        author.isEmpty ? nil : author,
                    displayText: author.isEmpty
                        ? content
                        : "\(author): \(content)"
                ))
            }
        }
        return blocks
    }

    private static func baseKind(
        fromWindowTitle windowTitle: String
    ) -> TeamsComposeProductKind {
        let parts = windowTitle
            .components(separatedBy: " | ")
            .map(normalized)
        guard parts.count >= 3,
              parts.last == "Microsoft Teams" else {
            return .unknown
        }

        switch parts.first {
        case "Chat":
            let label = parts
                .dropFirst()
                .dropLast()
                .joined(separator: " | ")
            guard !label.isEmpty,
                  label != "New Message" else {
                return .unknown
            }
            return isGroupChatLabel(label)
                ? .groupChat
                : .directChat
        case "Community":
            return .channel
        default:
            return .unknown
        }
    }

    private static func quotedReplyBase(
        from kind: TeamsComposeProductKind
    ) -> TeamsQuotedReplyBaseProductKind {
        switch kind {
        case .directChat:
            return .directChat
        case .groupChat:
            return .groupChat
        case .channel:
            return .channel
        case .quotedReply, .unknown:
            return .unknown
        }
    }

    private static func quotedReplyContextBlock(
        from evidence: TeamsQuotedPrefixEvidence
    ) -> ContextTextBlock? {
        let lines = evidence.rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        guard lines.count >= 4 else { return nil }

        let sender = normalized(lines[0])
        let timestamp = normalized(lines[1])
        guard !sender.isEmpty,
              looksLikeQuoteTimestamp(timestamp),
              normalized(lines[2]).isEmpty else {
            return nil
        }

        var bodyLines = Array(lines.dropFirst(3))
        while bodyLines.last.map(normalized)?.isEmpty == true {
            bodyLines.removeLast()
        }
        let body = bodyLines
            .map(normalizedInline)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }

        return ContextTextBlock(
            text: body,
            proximityRank: 0,
            speakerLabel: sender,
            displayText: "\(sender): \(body)"
        )
    }

    private static func looksLikeQuoteTimestamp(
        _ value: String
    ) -> Bool {
        value.contains("/") && value.contains(":")
    }

    private static func isGroupChatLabel(
        _ label: String
    ) -> Bool {
        label.contains(",") || label.contains("+")
    }

    private static func normalized(
        _ value: String
    ) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedInline(
        _ value: String
    ) -> String {
        value
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func joinedInlineFragments(
        _ rawFragments: [String]
    ) -> String {
        var text = ""
        for rawFragment in rawFragments {
            let fragment = normalizedInline(rawFragment)
            guard !fragment.isEmpty else { continue }
            if needsInlineSeparator(
                beforeAppending: fragment,
                to: text
            ) {
                text.append(" ")
            }
            text.append(fragment)
        }
        return normalized(text)
    }

    private static func needsInlineSeparator(
        beforeAppending fragment: String,
        to text: String
    ) -> Bool {
        guard let previous = text.last,
              let next = fragment.first,
              !previous.isWhitespace,
              !next.isWhitespace else {
            return false
        }
        if ",.;:!?%)]}\u{2019}'".contains(next) {
            return false
        }
        return !"([{<".contains(previous)
    }
}
