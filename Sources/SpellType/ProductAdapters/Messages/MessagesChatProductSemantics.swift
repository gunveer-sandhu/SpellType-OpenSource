import Foundation
import SpellTypeSurfaceProductContracts

public enum MessagesComposeProductKind: Equatable, Sendable {
    case conversation
    case reply
    case unknown
}

public enum MessagesTranscriptProductProvenance:
    Equatable,
    Sendable
{
    case conversation
    case reply
    case unknown
}

public enum MessagesChatProductSemantics {
    public static func composeKind(
        for surface: MessagesSurfaceProductContract,
        transcript: MessagesTranscriptSnapshot?
    ) -> MessagesComposeProductKind {
        let placeholder = normalized(
            surface.compose.placeholder
        )
        let transcriptDescription = normalized(
            transcript?.containerDescription
        )

        if placeholder == "Reply" ||
            transcriptDescription == "Reply transcript" {
            return .reply
        }
        if placeholder == "iMessage" {
            return .conversation
        }
        return .unknown
    }

    public static func transcriptProvenance(
        _ snapshot: MessagesTranscriptSnapshot?
    ) -> MessagesTranscriptProductProvenance {
        guard let description = normalized(
            snapshot?.containerDescription
        ), !description.isEmpty else {
            return .unknown
        }
        return description == "Reply transcript"
            ? .reply
            : .conversation
    }

    static func contextBlocks(
        from snapshot: MessagesTranscriptSnapshot?
    ) -> [ContextTextBlock]? {
        guard let snapshot else { return [] }
        var contextBlocks: [ContextTextBlock] = []
        contextBlocks.reserveCapacity(snapshot.blocks.count)

        for block in snapshot.blocks {
            guard block.kind == .messageContainer,
                  let parsed = parseMessageDescription(
                      block.rawDescription
                  ) else {
                // A transcript observation is atomic. One unrecognized
                // host-owned message block invalidates the context frame
                // instead of silently filtering a potentially relevant turn.
                return nil
            }
            contextBlocks.append(ContextTextBlock(
                text: parsed.body,
                proximityRank: block.proximityRank,
                speakerLabel: parsed.sender,
                displayText: "\(parsed.sender): \(parsed.body)"
            ))
        }
        return contextBlocks
    }

    private static func parseMessageDescription(
        _ description: String
    ) -> (sender: String, body: String)? {
        var parts = description
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { normalizeInlineWhitespace(String($0)) }
            .filter { !$0.isEmpty }

        guard parts.count >= 2 else { return nil }
        if isClockSegment(parts.last) {
            parts.removeLast()
            if isDaySegment(parts.last) {
                parts.removeLast()
            }
        }

        guard parts.count >= 2 else { return nil }
        let sender = parts.removeFirst()
        let body = parts.joined(separator: ", ")
        guard !sender.isEmpty,
              !body.isEmpty,
              !isClockSegment(body),
              !isDaySegment(body) else {
            return nil
        }
        return (sender, body)
    }

    private static func isClockSegment(_ segment: String?) -> Bool {
        guard let segment else { return false }
        return normalizeInlineWhitespace(segment).range(
            of: #"^\d{1,2}:\d{2}\s*(?:AM|PM)$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func isDaySegment(_ segment: String?) -> Bool {
        guard let segment else { return false }
        let normalized = normalizeInlineWhitespace(segment)
            .lowercased()
        return normalized == "today" || normalized == "yesterday"
    }

    private static func normalizeInlineWhitespace(
        _ text: String
    ) -> String {
        text
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalized(_ value: String?) -> String? {
        value?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
