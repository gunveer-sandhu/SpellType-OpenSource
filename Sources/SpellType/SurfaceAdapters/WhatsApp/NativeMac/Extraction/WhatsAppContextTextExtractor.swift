import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

struct WhatsAppTranscriptContext {
    let identityEvidence: WhatsAppTranscriptIdentityEvidence
}

struct WhatsAppContextTextExtractor {
    private struct RawBubble {
        let rawText: String
        let frame: CGRect?
    }

    private enum MessageTableSearch<Element> {
        case found(Element)
        case missing
        case capacityExceeded
        case unavailable(SurfaceContextUnavailableReason)
    }

    private struct MessageCollection {
        let messages: [RawBubble]
        let omittedLeadingFacts: Bool
    }

    private enum MessageCollectionResult {
        case available(MessageCollection)
        case unavailable(SurfaceContextUnavailableReason)
    }

    private enum MessageTraversalOutcome: Equatable {
        case complete
        case capacityExceeded
        case unavailable(SurfaceContextUnavailableReason)
    }

    private enum BubbleTextRead {
        case text(String)
        case unavailable(SurfaceContextUnavailableReason)
    }

    static func extract<Reader: AXReading>(
        from root: Reader.Element?,
        identityEvidence: WhatsAppTranscriptIdentityEvidence,
        reader: Reader
    ) -> SurfaceContextEvidence<[WhatsAppContextTextBlock]> {
        guard let root else {
            return unavailableEvidence(reason: .sourceMissing)
        }

        var containerVisitedNodeCount = 0
        let table: Reader.Element
        switch findMessageTable(
            in: root,
            reader: reader,
            depth: 0,
            visitedNodeCount: &containerVisitedNodeCount
        ) {
        case .found(let foundTable):
            table = foundTable
        case .missing:
            return unavailableEvidence(reason: .sourceMissing)
        case .capacityExceeded:
            return unavailableEvidence(reason: .unsupportedStructure)
        case .unavailable(let reason):
            return unavailableEvidence(reason: reason)
        }

        let tableDescription: String
        switch reader.stringAttributeResult(
            kAXDescriptionAttribute,
            from: table,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let description):
            tableDescription = description
        case .noValue:
            return unavailableEvidence(reason: .unsupportedStructure)
        case .failure:
            return unavailableEvidence(reason: .readFailed)
        }
        guard tableDescription ==
                identityEvidence.rawDescription else {
            return unavailableEvidence(reason: .unsupportedStructure)
        }

        let collection: MessageCollection
        switch collectMessages(
            from: table,
            reader: reader
        ) {
        case .available(let availableCollection):
            collection = availableCollection
        case .unavailable(let reason):
            return unavailableEvidence(reason: reason)
        }

        let blocks: [WhatsAppContextTextBlock] =
            collection.messages.enumerated().map {
                offset,
                message in
                WhatsAppContextTextBlock(
                    rawText: message.rawText,
                    frame: message.frame,
                    proximityRank: offset + 1
                )
            }
        let readProof = SurfaceContextReadProof(
            continuityProof: nil
        )
        if collection.omittedLeadingFacts {
            guard !blocks.isEmpty else {
                return unavailableEvidence(reason: .unsupportedStructure)
            }
            return .partial(
                blocks,
                proof: readProof,
                omission: .leadingFactsOutsideReadCapacity
            )
        }
        if !blocks.isEmpty {
            return .proven(blocks, proof: readProof)
        }
        return .provenEmpty(proof: readProof)
    }

    static func surfaceIdentityContext<Reader: AXReading>(
        nearCompose element: Reader.Element,
        reader: Reader
    ) -> WhatsAppTranscriptContext? {
        var current = reader.elementAttribute(
            kAXParentAttribute,
            from: element,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        )
        var depth = 0
        while let container = current,
              depth < WhatsAppExtractionDefaults.focusPathMaxDepth {
            if let context = surfaceIdentityContext(inImmediateChildrenOf: container, reader: reader) {
                return context
            }
            current = reader.elementAttribute(
                kAXParentAttribute,
                from: container,
                timeout: WhatsAppExtractionDefaults.axTraversalTimeout
            )
            depth += 1
        }
        return nil
    }

    private static func surfaceIdentityContext<Reader: AXReading>(
        inImmediateChildrenOf container: Reader.Element,
        reader: Reader
    ) -> WhatsAppTranscriptContext? {
        guard let children = reader.children(
            of: container,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }
        for child in children.prefix(WhatsAppExtractionDefaults.focusChildrenLimit) {
            guard reader.stringAttribute(
                kAXIdentifierAttribute,
                from: child,
                timeout: WhatsAppExtractionDefaults.axTraversalTimeout
            ) == "ChatMessagesTableView" else {
                continue
            }
            guard let tableDescription = reader.stringAttribute(
                kAXDescriptionAttribute,
                from: child,
                timeout: WhatsAppExtractionDefaults.axTraversalTimeout
            ) else {
                return nil
            }
            return WhatsAppTranscriptContext(
                identityEvidence:
                    WhatsAppTranscriptIdentityEvidence(
                        rawDescription: tableDescription
                    )
            )
        }
        return nil
    }

    private static func findMessageTable<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> MessageTableSearch<Reader.Element> {
        guard depth < WhatsAppExtractionDefaults.messageTableContainerMaxDepth else {
            return .capacityExceeded
        }
        guard visitedNodeCount <
                WhatsAppExtractionDefaults
                    .messageTableContainerNodeBudget else {
            return .capacityExceeded
        }
        visitedNodeCount += 1

        var unavailableReason: SurfaceContextUnavailableReason?
        switch reader.stringAttributeResult(
            kAXIdentifierAttribute,
            from: element,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        ) {
        case .available("ChatMessagesTableView"):
            return .found(element)
        case .available, .noValue:
            break
        case .failure:
            unavailableReason = .readFailed
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            if let unavailableReason {
                return .unavailable(unavailableReason)
            }
            return .missing
        case .failure:
            return .unavailable(.readFailed)
        }
        guard children.count <=
                WhatsAppExtractionDefaults
                    .messageTableContainerChildrenLimit else {
            return .capacityExceeded
        }

        for child in children {
            switch findMessageTable(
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
                unavailableReason = preferredUnavailableReason(
                    unavailableReason,
                    reason
                )
            }
        }
        if let unavailableReason {
            return .unavailable(unavailableReason)
        }
        return .missing
    }

    private static func collectMessages<Reader: AXReading>(
        from table: Reader.Element,
        reader: Reader
    ) -> MessageCollectionResult {
        let children: [Reader.Element]
        switch reader.childrenResult(
            of: table,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return .unavailable(.unsupportedStructure)
        case .failure:
            return .unavailable(.readFailed)
        }

        var messages: [RawBubble] = []
        var visitedNodeCount = 0
        for child in children.reversed() {
            switch collectMessagesRecursive(
                element: child,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                messages: &messages
            ) {
            case .complete:
                continue
            case .capacityExceeded:
                guard !messages.isEmpty else {
                    return .unavailable(.unsupportedStructure)
                }
                return .available(MessageCollection(
                    messages: messages,
                    omittedLeadingFacts: true
                ))
            case .unavailable(let reason):
                return .unavailable(reason)
            }
        }
        return .available(MessageCollection(
            messages: messages,
            omittedLeadingFacts: false
        ))
    }

    private static func collectMessagesRecursive<Reader: AXReading>(
        element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        messages: inout [RawBubble]
    ) -> MessageTraversalOutcome {
        guard visitedNodeCount <
                WhatsAppExtractionDefaults.messageContextNodeBudget,
              messages.count <
                WhatsAppExtractionDefaults
                    .messageContextMessageCapacity else {
            // Traversal is newest-first. Reaching either mechanical capacity
            // therefore omits only older leading host facts.
            return .capacityExceeded
        }
        visitedNodeCount += 1

        let identifier: String?
        switch reader.stringAttributeResult(
            kAXIdentifierAttribute,
            from: element,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableIdentifier):
            identifier = availableIdentifier
        case .noValue:
            identifier = nil
        case .failure:
            return .unavailable(.readFailed)
        }
        if identifier == "WAMessageBubbleTableViewCell" {
            let raw: String
            switch bubbleText(from: element, reader: reader) {
            case .text(let text):
                raw = text
            case .unavailable(let reason):
                return .unavailable(reason)
            }
            messages.append(RawBubble(
                rawText: raw,
                frame: reader.frame(
                    of: element,
                    timeout: WhatsAppExtractionDefaults.axTraversalTimeout
                )
            ))
            return .complete
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return .complete
        case .failure:
            return .unavailable(.readFailed)
        }
        guard !children.isEmpty else {
            return .complete
        }
        guard depth <
                WhatsAppExtractionDefaults.messageBubbleCollectionMaxDepth else {
            return .capacityExceeded
        }
        for child in children.reversed() {
            let outcome = collectMessagesRecursive(
                element: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                messages: &messages
            )
            guard outcome == .complete else {
                return outcome
            }
        }
        return .complete
    }

    private static func bubbleText<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> BubbleTextRead {
        let descriptionReadFailed: Bool
        switch reader.stringAttributeResult(
            kAXDescriptionAttribute,
            from: element,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let description) where !description.isEmpty:
            return .text(description)
        case .available, .noValue:
            descriptionReadFailed = false
        case .failure:
            descriptionReadFailed = true
        }

        switch reader.stringAttributeResult(
            kAXValueAttribute,
            from: element,
            timeout: WhatsAppExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let value) where !value.isEmpty:
            return .text(value)
        case .available, .noValue:
            return .unavailable(
                descriptionReadFailed
                    ? .readFailed
                    : .unsupportedStructure
            )
        case .failure:
            return .unavailable(.readFailed)
        }
    }

    private static func preferredUnavailableReason(
        _ current: SurfaceContextUnavailableReason?,
        _ candidate: SurfaceContextUnavailableReason
    ) -> SurfaceContextUnavailableReason {
        if current == .readFailed || candidate == .readFailed {
            return .readFailed
        }
        return current ?? candidate
    }

    private static func unavailableEvidence(
        reason: SurfaceContextUnavailableReason
    ) -> SurfaceContextEvidence<[WhatsAppContextTextBlock]> {
        .unavailable(SurfaceContextUnavailability(
            reason: reason,
            continuityProof: nil
        ))
    }

}
