import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

struct TeamsContextTextExtractor {
    private struct MessageParts {
        var kind: TeamsTranscriptMessageKind = .authored
        var rawAuthorFragments: [String]? = nil
        var rawContentFragments: [String]? = nil
        var contentWasRead = false
        var frame: CGRect? = nil
    }

    private struct ExtractedMessage {
        let kind: TeamsTranscriptMessageKind
        let rawAuthorFragments: [String]
        let rawContentFragments: [String]
        let frame: CGRect?
    }

    private enum ChatPaneResolution<Element> {
        case found(Element)
        case missing
        case capacityExceeded
        case unavailable(SurfaceContextUnavailableReason)
    }

    private struct MessageCollection {
        let messages: [ExtractedMessage]
        let omittedLeadingFacts: Bool
    }

    private enum MessageCollectionResult {
        case available(MessageCollection)
        case unavailable(SurfaceContextUnavailableReason)
    }

    private enum MessageTraversalOutcome {
        case complete
        case capacityExceeded
        case unavailable(SurfaceContextUnavailableReason)
    }

    private enum StaticTextRead {
        case fragments([String])
        case unavailable(SurfaceContextUnavailableReason)
    }

    static func extract<Reader: AXReading>(
        from root: Reader.Element?,
        reader: Reader
    ) -> SurfaceContextEvidence<[TeamsContextTextBlock]> {
        guard let root else {
            return unavailableEvidence(reason: .sourceMissing)
        }

        var containerVisitedNodeCount = 0
        let chatPane: Reader.Element
        switch findChatPaneList(
            in: root,
            reader: reader,
            depth: 0,
            visitedNodeCount: &containerVisitedNodeCount
        ) {
        case .found(let element):
            chatPane = element
        case .missing:
            return unavailableEvidence(reason: .sourceMissing)
        case .capacityExceeded:
            return unavailableEvidence(reason: .unsupportedStructure)
        case .unavailable(let reason):
            return unavailableEvidence(reason: reason)
        }

        let collection: MessageCollection
        switch collectMessages(from: chatPane, reader: reader) {
        case .available(let availableCollection):
            collection = availableCollection
        case .unavailable(let reason):
            return unavailableEvidence(reason: reason)
        }

        let proof = SurfaceContextReadProof(continuityProof: nil)
        guard !collection.messages.isEmpty else {
            return .provenEmpty(proof: proof)
        }
        let blocks = collection.messages.enumerated().map {
            offset, message in
            TeamsContextTextBlock(
                kind: message.kind,
                rawAuthorFragments:
                    message.rawAuthorFragments,
                rawContentFragments:
                    message.rawContentFragments,
                frame: message.frame,
                proximityRank: offset + 1
            )
        }
        if collection.omittedLeadingFacts {
            return .partial(
                blocks,
                proof: proof,
                omission: .leadingFactsOutsideReadCapacity
            )
        }
        return .proven(blocks, proof: proof)
    }

    private static func findChatPaneList<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> ChatPaneResolution<Reader.Element> {
        guard depth < TeamsExtractionDefaults.contextContainerMaxDepth else {
            return .unavailable(.unsupportedStructure)
        }
        guard visitedNodeCount <
                TeamsExtractionDefaults.contextContainerNodeBudget else {
            return .capacityExceeded
        }
        visitedNodeCount += 1

        switch reader.stringAttributeResult(
            "AXDOMIdentifier",
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) {
        case .available("chat-pane-list"):
            return .found(element)
        case .available, .noValue:
            break
        case .failure:
            return .unavailable(.readFailed)
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return .missing
        case .failure:
            return .unavailable(.readFailed)
        }
        guard children.count <=
                TeamsExtractionDefaults
                    .contextContainerChildrenLimit else {
            return .capacityExceeded
        }

        var unavailableReason: SurfaceContextUnavailableReason?
        for child in children {
            switch findChatPaneList(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
            case .found(let found):
                return .found(found)
            case .missing:
                continue
            case .capacityExceeded:
                return .capacityExceeded
            case .unavailable(let reason):
                if unavailableReason == nil || reason == .readFailed {
                    unavailableReason = reason
                }
            }
        }
        if let unavailableReason {
            return .unavailable(unavailableReason)
        }
        return .missing
    }

    private static func collectMessages<Reader: AXReading>(
        from chatPane: Reader.Element,
        reader: Reader
    ) -> MessageCollectionResult {
        let children: [Reader.Element]
        switch reader.childrenResult(
            of: chatPane,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return .unavailable(.unsupportedStructure)
        case .failure:
            return .unavailable(.readFailed)
        }
        guard !children.isEmpty else {
            return .available(MessageCollection(
                messages: [],
                omittedLeadingFacts: false
            ))
        }

        var partsByTimestamp: [String: MessageParts] = [:]
        var orderedTimestamps: [String] = []
        var seenTimestamps = Set<String>()
        var bodyTimestamps = Set<String>()
        var recognizedMessageNodeCount = 0
        var visitedNodeCount = 0
        var omittedLeadingFacts = false

        // Teams exposes transcript children in host reading order. Visit the
        // tree newest-first so either mechanical capacity retains only the
        // facts nearest the compose surface.
        traversal: for child in children.reversed() {
            // A traversal budget can expire anywhere inside this host-owned
            // branch. Commit the branch only after it was read completely so a
            // body observed before its author never becomes false "complete"
            // evidence at the capacity boundary.
            let partsCheckpoint = partsByTimestamp
            let orderCheckpoint = orderedTimestamps
            let seenCheckpoint = seenTimestamps
            let bodyCheckpoint = bodyTimestamps
            let recognizedCheckpoint = recognizedMessageNodeCount
            switch walkMessageRegion(
                child,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                partsByTimestamp: &partsByTimestamp,
                orderedTimestamps: &orderedTimestamps,
                seenTimestamps: &seenTimestamps,
                bodyTimestamps: &bodyTimestamps,
                recognizedMessageNodeCount: &recognizedMessageNodeCount
            ) {
            case .complete:
                continue
            case .capacityExceeded:
                partsByTimestamp = partsCheckpoint
                orderedTimestamps = orderCheckpoint
                seenTimestamps = seenCheckpoint
                bodyTimestamps = bodyCheckpoint
                recognizedMessageNodeCount = recognizedCheckpoint
                omittedLeadingFacts = true
                break traversal
            case .unavailable(let reason):
                return .unavailable(reason)
            }
        }

        guard recognizedMessageNodeCount > 0 else {
            return .unavailable(.unsupportedStructure)
        }

        var messages: [ExtractedMessage] = []
        var reachedCapacityBoundary = false
        for timestamp in orderedTimestamps {
            guard let parts = partsByTimestamp[timestamp] else {
                return .unavailable(.unsupportedStructure)
            }
            guard parts.contentWasRead else {
                // Capacity can stop after an older author node but before that
                // message body. Since traversal is newest-first, only a
                // trailing suffix may be omitted as leading host facts.
                guard omittedLeadingFacts else {
                    return .unavailable(.unsupportedStructure)
                }
                reachedCapacityBoundary = true
                continue
            }
            guard !reachedCapacityBoundary else {
                return .unavailable(.unsupportedStructure)
            }
            messages.append(ExtractedMessage(
                kind: parts.kind,
                rawAuthorFragments:
                    parts.rawAuthorFragments ?? [],
                rawContentFragments:
                    parts.rawContentFragments ?? [],
                frame: parts.frame
            ))
        }
        guard !omittedLeadingFacts || !messages.isEmpty else {
            return .unavailable(.unsupportedStructure)
        }
        return .available(MessageCollection(
            messages: messages,
            omittedLeadingFacts: omittedLeadingFacts
        ))
    }

    private static func walkMessageRegion<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        partsByTimestamp: inout [String: MessageParts],
        orderedTimestamps: inout [String],
        seenTimestamps: inout Set<String>,
        bodyTimestamps: inout Set<String>,
        recognizedMessageNodeCount: inout Int
    ) -> MessageTraversalOutcome {
        guard depth < TeamsExtractionDefaults.contextMessageMaxDepth else {
            return .unavailable(.unsupportedStructure)
        }
        guard visitedNodeCount <
                TeamsExtractionDefaults.contextTraversalNodeBudget else {
            return .capacityExceeded
        }
        visitedNodeCount += 1

        let domIdentifier: String?
        switch reader.stringAttributeResult(
            "AXDOMIdentifier",
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let value):
            domIdentifier = value
        case .noValue:
            domIdentifier = nil
        case .failure:
            return .unavailable(.readFailed)
        }
        if let domIdentifier {
            if let timestamp = timestamp(from: domIdentifier, prefix: "author-") {
                guard seenTimestamps.contains(timestamp) ||
                        bodyTimestamps.count <
                            TeamsExtractionDefaults
                                .contextMessageReadCapacity else {
                    return .capacityExceeded
                }
                recognizedMessageNodeCount += 1
                let rawAuthorFragments: [String]
                switch collectStaticText(
                    in: element,
                    reader: reader,
                    depth: 0
                ) {
                case .fragments(let fragments):
                    rawAuthorFragments = fragments
                case .unavailable(let reason):
                    return .unavailable(reason)
                }
                partsByTimestamp[
                    timestamp,
                    default: MessageParts()
                ].rawAuthorFragments = rawAuthorFragments
                appendTimestamp(timestamp, orderedTimestamps: &orderedTimestamps, seenTimestamps: &seenTimestamps)
                return .complete
            }
            if let contentIdentity =
                    contentIdentity(from: domIdentifier) {
                let timestamp = contentIdentity.correlationID
                guard bodyTimestamps.contains(timestamp) ||
                        bodyTimestamps.count <
                            TeamsExtractionDefaults
                                .contextMessageReadCapacity else {
                    return .capacityExceeded
                }
                recognizedMessageNodeCount += 1
                let rawContentFragments: [String]
                switch collectStaticText(
                    in: element,
                    reader: reader,
                    depth: 0
                ) {
                case .fragments(let fragments):
                    rawContentFragments = fragments
                case .unavailable(let reason):
                    return .unavailable(reason)
                }
                partsByTimestamp[
                    timestamp,
                    default: MessageParts()
                ].kind = contentIdentity.kind
                partsByTimestamp[
                    timestamp,
                    default: MessageParts()
                ].rawContentFragments =
                    rawContentFragments
                partsByTimestamp[
                    timestamp,
                    default: MessageParts()
                ].contentWasRead = true
                partsByTimestamp[
                    timestamp,
                    default: MessageParts()
                ].frame = reader.frame(
                    of: element,
                    timeout: TeamsExtractionDefaults.axTraversalTimeout
                )
                bodyTimestamps.insert(timestamp)
                appendTimestamp(timestamp, orderedTimestamps: &orderedTimestamps, seenTimestamps: &seenTimestamps)
                return .complete
            }
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return .complete
        case .failure:
            return .unavailable(.readFailed)
        }
        for child in children.reversed() {
            switch walkMessageRegion(
                child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                partsByTimestamp: &partsByTimestamp,
                orderedTimestamps: &orderedTimestamps,
                seenTimestamps: &seenTimestamps,
                bodyTimestamps: &bodyTimestamps,
                recognizedMessageNodeCount: &recognizedMessageNodeCount
            ) {
            case .complete:
                continue
            case .capacityExceeded:
                return .capacityExceeded
            case .unavailable(let reason):
                return .unavailable(reason)
            }
        }
        return .complete
    }

    private static func collectStaticText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int
    ) -> StaticTextRead {
        var fragments: [String] = []
        var visitedNodeCount = 0
        if let reason = collectStaticTextRecursive(
            in: element,
            reader: reader,
            depth: depth,
            visitedNodeCount: &visitedNodeCount,
            fragments: &fragments
        ) {
            return .unavailable(reason)
        }
        return .fragments(fragments)
    }

    private static func collectStaticTextRecursive<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        fragments: inout [String]
    ) -> SurfaceContextUnavailableReason? {
        guard depth < TeamsExtractionDefaults.contextTextMaxDepth,
              visitedNodeCount <
                TeamsExtractionDefaults.contextTextNodeBudget else {
            return .readFailed
        }
        visitedNodeCount += 1
        let role: String?
        switch reader.stringAttributeResult(
            kAXRoleAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let value):
            role = value
        case .noValue:
            role = nil
        case .failure:
            return .readFailed
        }
        if role == kAXStaticTextRole as String {
            switch reader.stringAttributeResult(
                kAXValueAttribute,
                from: element,
                timeout: TeamsExtractionDefaults.axTraversalTimeout
            ) {
            case .available(let value):
                fragments.append(value)
            case .noValue:
                break
            case .failure:
                return .readFailed
            }
            return nil
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return nil
        case .failure:
            return .readFailed
        }
        for child in children {
            if let reason = collectStaticTextRecursive(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                fragments: &fragments
            ) {
                return reason
            }
        }
        return nil
    }

    private static func timestamp(from domIdentifier: String, prefix: String) -> String? {
        guard domIdentifier.hasPrefix(prefix) else { return nil }
        let value = String(domIdentifier.dropFirst(prefix.count))
        return value.isEmpty ? nil : value
    }

    private static func contentIdentity(
        from domIdentifier: String
    ) -> (
        correlationID: String,
        kind: TeamsTranscriptMessageKind
    )? {
        guard let correlationID = timestamp(
            from: domIdentifier,
            prefix: "content-"
        ) else {
            return nil
        }
        let kind: TeamsTranscriptMessageKind =
            correlationID.hasPrefix("control-message-")
            ? .hostControl
            : .authored
        return (correlationID, kind)
    }

    private static func appendTimestamp(
        _ timestamp: String,
        orderedTimestamps: inout [String],
        seenTimestamps: inout Set<String>
    ) {
        if seenTimestamps.insert(timestamp).inserted {
            orderedTimestamps.append(timestamp)
        }
    }

    private static func unavailableEvidence(
        reason: SurfaceContextUnavailableReason
    ) -> SurfaceContextEvidence<[TeamsContextTextBlock]> {
        .unavailable(SurfaceContextUnavailability(
            reason: reason,
            continuityProof: nil
        ))
    }
}
