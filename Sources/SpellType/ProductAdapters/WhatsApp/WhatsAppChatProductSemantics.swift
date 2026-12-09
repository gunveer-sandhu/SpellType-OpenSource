import Foundation
import SpellTypeSurfaceProductContracts

public enum WhatsAppComposeProductKind: Equatable, Sendable {
    case directChat
    case groupChat
    case unknown
}

public enum WhatsAppChatProductSemantics {
    private enum NonTextAttachmentKind {
        case video
        case document
    }

    private enum BubbleDescriptionClassification {
        case text(sender: String, body: String)
        case recognizedNonTextAttachment(NonTextAttachmentKind)
        case unrecognized
    }

    private enum OutgoingContentKind {
        case text
        case nonTextAttachment(NonTextAttachmentKind)

        var descriptionMarker: String {
            switch self {
            case .text:
                return "Your message,"
            case .nonTextAttachment(.video):
                return "Your video,"
            case .nonTextAttachment(.document):
                return "Your document,"
            }
        }
    }

    private enum OutgoingMetadataEnvelope {
        case sentTo
        case deliveryState
    }

    private enum OutgoingDeliveryState: String, CaseIterable {
        case delivered = "Delivered"
        case read = "Read"
        case sent = "Sent"
    }

    private struct OutgoingDescription {
        let contentKind: OutgoingContentKind
        let payload: String
        let metadataEnvelope: OutgoingMetadataEnvelope?
    }

    public static func composeKind(
        for surface: WhatsAppSurfaceProductContract
    ) -> WhatsAppComposeProductKind {
        guard let label = chatLabel(
            from: surface.compose.transcriptIdentityEvidence
                .rawDescription
        ) else {
            return .unknown
        }
        return label.contains(",") ? .groupChat : .directChat
    }

    static func contextBlocks(
        from snapshot: WhatsAppTranscriptSnapshot?
    ) -> [ContextTextBlock]? {
        guard let snapshot else { return [] }
        guard let chatLabel = chatLabel(
            from: snapshot.identityEvidence.rawDescription
        ) else {
            return nil
        }

        var blocks: [ContextTextBlock] = []
        blocks.reserveCapacity(snapshot.bubbles.count)
        for bubble in snapshot.bubbles {
            switch classifyBubbleDescription(
                bubble.rawText,
                chatLabel: chatLabel
            ) {
            case .text(let sender, let body):
                blocks.append(ContextTextBlock(
                    text: body,
                    proximityRank: bubble.proximityRank,
                    speakerLabel: sender,
                    displayText: "\(sender): \(body)"
                ))
            case .recognizedNonTextAttachment:
                continue
            case .unrecognized:
                // Bubble reads form one atomic conversation observation.
                // Recognized non-text attachments are intentionally absent
                // from the writing context. Every other unrecognized cell
                // still invalidates the observation rather than hiding an
                // unknown shape behind a partial prompt.
                return nil
            }
        }
        return blocks
    }

    private static func chatLabel(
        from rawTableDescription: String
    ) -> String? {
        let description = normalizedHostText(
            rawTableDescription
        )
        let prefix = "Messages in chat with "
        guard description.hasPrefix(prefix) else {
            return nil
        }
        let label = String(
            description.dropFirst(prefix.count)
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }

    private static func classifyBubbleDescription(
        _ raw: String,
        chatLabel: String
    ) -> BubbleDescriptionClassification {
        let text = normalizedHostText(raw)
        guard !text.isEmpty else { return .unrecognized }

        if text.hasPrefix("Your ") {
            guard let outgoing = parseOutgoing(text) else {
                return .unrecognized
            }
            switch outgoing.contentKind {
            case .text:
                return .text(sender: "Me", body: outgoing.payload)
            case .nonTextAttachment(let kind):
                guard outgoing.metadataEnvelope != nil else {
                    return .unrecognized
                }
                return .recognizedNonTextAttachment(kind)
            }
        }

        guard let incoming = parseIncoming(
            text,
            chatLabel: chatLabel
        ) else {
            return .unrecognized
        }
        return .text(
            sender: incoming.sender,
            body: incoming.body
        )
    }

    private static func parseOutgoing(
        _ text: String
    ) -> OutgoingDescription? {
        guard let contentKind = outgoingContentKind(
            from: text
        ) else {
            return nil
        }

        var bodyWithMetadata = String(
            text.dropFirst(
                contentKind.descriptionMarker.count
            )
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        var metadataEnvelope: OutgoingMetadataEnvelope?
        if let sentRange = bodyWithMetadata.range(
            of: ", Sent to ",
            options: .backwards
        ) {
            let destination = normalizedHostText(String(
                bodyWithMetadata[sentRange.upperBound...]
            ))
            guard !destination.isEmpty else { return nil }
            bodyWithMetadata = String(
                bodyWithMetadata[..<sentRange.lowerBound]
            )
            metadataEnvelope = .sentTo
        } else {
            let strippedDeliveryState = stripDeliveryState(
                from: bodyWithMetadata
            )
            bodyWithMetadata = strippedDeliveryState.text
            if strippedDeliveryState.didStrip {
                metadataEnvelope = .deliveryState
            }
        }
        let body = normalizedHostText(
            stripTrailingTimestamp(
                from: stripQuotedTail(
                    from: bodyWithMetadata
                )
            )
        )
        guard !body.isEmpty else { return nil }
        return OutgoingDescription(
            contentKind: contentKind,
            payload: body,
            metadataEnvelope: metadataEnvelope
        )
    }

    private static func outgoingContentKind(
        from text: String
    ) -> OutgoingContentKind? {
        guard let markerEnd = text.firstIndex(of: ",") else {
            return nil
        }
        let marker = String(text[...markerEnd])
        let textKind = OutgoingContentKind.text
        if marker == textKind.descriptionMarker {
            return .text
        }
        let videoKind = OutgoingContentKind
            .nonTextAttachment(NonTextAttachmentKind.video)
        if marker == videoKind.descriptionMarker {
            return .nonTextAttachment(.video)
        }
        let documentKind = OutgoingContentKind
            .nonTextAttachment(NonTextAttachmentKind.document)
        if marker == documentKind.descriptionMarker {
            return .nonTextAttachment(.document)
        }
        return nil
    }

    private static func parseIncoming(
        _ text: String,
        chatLabel: String
    ) -> (sender: String, body: String)? {
        guard let prefixRange = text.range(
            of: "message,"
        ) else {
            return nil
        }

        var bodyWithMetadata = String(
            text[prefixRange.upperBound...]
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        var sender = chatLabel
        if let receivedRange = bodyWithMetadata.range(
            of: ", Received from ",
            options: .backwards
        ) {
            sender = normalizedHostText(
                stripQuotedTail(
                    from: String(
                        bodyWithMetadata[
                            receivedRange.upperBound...
                        ]
                    )
                )
            )
            bodyWithMetadata = String(
                bodyWithMetadata[..<receivedRange.lowerBound]
            )
        }

        let body = normalizedHostText(
            stripTrailingTimestamp(
                from: stripQuotedTail(
                    from: bodyWithMetadata
                )
            )
        )
        guard !body.isEmpty else { return nil }
        return (
            sender.isEmpty ? chatLabel : sender,
            body
        )
    }

    private static func stripQuotedTail(
        from text: String
    ) -> String {
        guard let range = text.range(
            of: ". Quoted message.",
            options: .backwards
        ) else {
            return text
        }
        return String(text[..<range.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripDeliveryState(
        from text: String
    ) -> (text: String, didStrip: Bool) {
        for state in OutgoingDeliveryState.allCases {
            let suffix = ", \(state.rawValue)"
            if text.hasSuffix(suffix) {
                return (
                    String(text.dropLast(suffix.count))
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines
                        ),
                    true
                )
            }
        }
        return (text, false)
    }

    private static func stripTrailingTimestamp(
        from text: String
    ) -> String {
        guard let comma = text.range(
            of: ",",
            options: .backwards
        ) else {
            return text.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        }
        let possibleTimestamp = String(
            text[comma.upperBound...]
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        guard looksLikeTimestamp(possibleTimestamp) else {
            return text.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        }
        return String(text[..<comma.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeTimestamp(
        _ text: String
    ) -> Bool {
        let timeOnly =
            #"(?i)^\d{1,2}:\d{2}\s*(?:am|pm)?$"#
        if text.range(
            of: timeOnly,
            options: .regularExpression
        ) != nil {
            return true
        }
        let dated =
            #"(?i)^(?:today|yesterday|\d{1,2}\s*[a-z]{3})?\s*at\s*\d{1,2}:\d{2}\s*(?:am|pm)?$"#
        if text.range(
            of: dated,
            options: .regularExpression
        ) != nil {
            return true
        }
        let compact =
            #"(?i)^\d{1,2}[a-z]{3,9}at\d{1,2}:\d{2}\s*(?:am|pm)?$"#
        return text.range(
            of: compact,
            options: .regularExpression
        ) != nil
    }

    private static func normalizedHostText(
        _ raw: String
    ) -> String {
        var normalizedScalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x200E, 0x200F, 0x202A, 0x202B,
                 0x202C, 0x202D, 0x202E, 0x2066,
                 0x2067, 0x2068, 0x2069:
                continue
            default:
                if scalar.properties.generalCategory == .control {
                    normalizedScalars.append(UnicodeScalar(" "))
                } else if scalar.properties.generalCategory != .format {
                    normalizedScalars.append(scalar)
                }
            }
        }
        return String(normalizedScalars)
            .replacingOccurrences(
                of: #"\s+"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
