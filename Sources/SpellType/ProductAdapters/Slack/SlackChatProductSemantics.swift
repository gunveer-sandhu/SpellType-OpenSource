import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public enum SlackComposeProductKind: Equatable, Sendable {
    case channel
    case directMessage
    case groupDirectMessage
    case threadReply
    case messageEdit
    case newMessageModal
    case unknown
}

public enum SlackChatProductSemantics {
    public static func composeKind(
        for surface: SlackSurfaceProductContract
    ) -> SlackComposeProductKind {
        let evidence = surface.compose.hostEvidence
        let description = normalized(evidence.description)
        let windowTitle = normalized(evidence.windowTitle)

        if description == "Edit message" {
            return .messageEdit
        }
        if description.hasPrefix("Reply to thread in ") {
            return .threadReply
        }
        guard description.hasPrefix("Message ") else {
            return .unknown
        }
        if windowTitle.hasPrefix("New message ") ||
            windowTitle == "New message" {
            return description.hasPrefix("Message to ")
                ? .newMessageModal
                : .unknown
        }
        if windowTitle.contains("(Channel)") {
            return .channel
        }
        if windowTitle.contains("(DM)") {
            return isGroupDirectMessage(
                description: description,
                windowTitle: windowTitle
            )
                ? .groupDirectMessage
                : .directMessage
        }
        return .unknown
    }

    static func contextBlocks(
        from observation:
            SlackContextObservationEvidence?
    ) -> [ContextTextBlock]? {
        guard let observation else { return [] }
        let evidence = observation.blocks
        guard evidence.allSatisfy({
            $0.proximityRank > 0
        }),
              Set(evidence.map(\.proximityRank))
                .count == evidence.count else {
            return nil
        }
        var blocks: [ContextTextBlock] = []
        blocks.reserveCapacity(evidence.count)
        for block in evidence {
            let text = joinedInlineFragments(
                block.rawTextFragments
            )
            guard !text.isEmpty else {
                return nil
            }
            let rawAuthorFragments: [String]
            switch block.authorEvidence {
            case .explicit(let fragments),
                 .compactContinuation(let fragments):
                rawAuthorFragments = fragments
            case .unresolved:
                return nil
            }
            guard let author = cleanedSpeakerLabel(
                rawAuthorFragments
            ) else {
                return nil
            }
            blocks.append(ContextTextBlock(
                text: text,
                proximityRank: block.proximityRank,
                speakerLabel: author,
                displayText: "\(author): \(text)"
            ))
        }
        return blocks
    }

    static func ongoingRoleBoundary(
        from observation:
            SlackContextObservationEvidence?
    ) -> ChatProductParticipantRole {
        guard let observation else {
            return SlackChatContextPolicy
                .fallbackOngoingRoleBoundary
        }
        switch observation.currentUserIdentity {
        case .displayLabel,
             .unresolved:
            // Slack exposes only a display label here. The live draft is
            // certainly the current user's, so keep its canonical `Me`
            // boundary; an equal historical display label is not identity
            // proof and must remain the raw author label.
            return SlackChatContextPolicy
                .fallbackOngoingRoleBoundary
        }
    }

    private static func isGroupDirectMessage(
        description: String,
        windowTitle: String
    ) -> Bool {
        directMessageName(from: description).contains(",") ||
            directMessageName(from: windowTitle).contains(",")
    }

    private static func directMessageName(
        from text: String
    ) -> String {
        if let range = text.range(of: "Message to ") {
            return String(text[range.upperBound...])
        }
        if let range = text.range(of: " (DM)") {
            return String(text[..<range.lowerBound])
        }
        return text
    }

    private static func joinedInlineFragments(
        _ rawFragments: [String]
    ) -> String {
        var text = ""
        for rawFragment in rawFragments {
            let fragment = rawFragment
                .replacingOccurrences(
                    of: "\u{00A0}",
                    with: " "
                )
                .replacingOccurrences(
                    of: "\u{202F}",
                    with: " "
                )
                .trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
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

    private static func cleanedSpeakerLabel(
        _ rawFragments: [String]
    ) -> String? {
        let label = joinedInlineFragments(
            rawFragments
        ).trimmingCharacters(
            in: CharacterSet(charactersIn: ": ")
        )
        return label.isEmpty ? nil : label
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

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
