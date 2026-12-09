import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

struct MessagesTranscriptContext: Equatable, Sendable {
    let description: String?
    let blocks: [MessagesContextTextBlock]
}

struct MessagesContextTextExtractor {
    private enum TranscriptSearch<Element> {
        case found(Element)
        case notFound
        case readFailed
        case capacityExceeded
    }

    private struct MessageCollection {
        let messages: [RawMessage]
        let omittedLeadingChildren: Bool
    }

    static func extract<Reader: AXReading>(
        from root: Reader.Element?,
        reader: Reader
    ) -> SurfaceContextEvidence<MessagesTranscriptContext> {
        guard let root else {
            return unavailable(.sourceMissing)
        }

        var visitedNodeCount = 0
        let transcript: Reader.Element
        switch findTranscriptContainer(
            in: root,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount
        ) {
        case .found(let foundTranscript):
            transcript = foundTranscript
        case .notFound:
            return unavailable(.sourceMissing)
        case .readFailed:
            return unavailable(.readFailed)
        case .capacityExceeded:
            return unavailable(.unsupportedStructure)
        }

        let transcriptDescription: String?
        switch reader.stringAttributeResult(
            kAXDescriptionAttribute,
            from: transcript,
            timeout: MessagesExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let description):
            transcriptDescription = description
        case .noValue:
            transcriptDescription = nil
        case .failure:
            return unavailable(.readFailed)
        }

        let collection: MessageCollection
        switch collectMessages(from: transcript, reader: reader) {
        case .success(let collected):
            collection = collected
        case .failure(.readFailed):
            return unavailable(.readFailed)
        }
        let reversed = Array(collection.messages.reversed())
        let blocks: [MessagesContextTextBlock] = reversed.enumerated().map {
            offset,
            message in
            MessagesContextTextBlock(
                kind: message.kind,
                rawDescription: message.rawDescription,
                frame: message.frame,
                proximityRank: offset + 1
            )
        }
        let context = MessagesTranscriptContext(
            description: transcriptDescription,
            blocks: blocks
        )
        let proof = SurfaceContextReadProof(continuityProof: nil)
        if collection.omittedLeadingChildren {
            guard !blocks.isEmpty else {
                return unavailable(.unsupportedStructure)
            }
            return .partial(
                context,
                proof: proof,
                omission: .leadingFactsOutsideReadCapacity
            )
        }
        if !blocks.isEmpty {
            return .proven(context, proof: proof)
        }
        return .provenEmpty(proof: proof)
    }

    private struct RawMessage {
        let kind: MessagesTranscriptBlockKind
        let rawDescription: String
        let frame: CGRect?
    }

    private static func findTranscriptContainer<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> TranscriptSearch<Reader.Element> {
        guard depth < MessagesExtractionDefaults.transcriptContainerMaxDepth,
              visitedNodeCount <
                MessagesExtractionDefaults.transcriptContainerNodeBudget else {
            return .capacityExceeded
        }
        visitedNodeCount += 1

        switch reader.stringAttributeResult(
            kAXIdentifierAttribute,
            from: element,
            timeout: MessagesExtractionDefaults.axTraversalTimeout
        ) {
        case .available("TranscriptCollectionView"):
            return .found(element)
        case .available, .noValue:
            break
        case .failure:
            return .readFailed
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: MessagesExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            guard availableChildren.count <=
                    MessagesExtractionDefaults
                        .transcriptContainerChildrenLimit else {
                return .capacityExceeded
            }
            children = availableChildren
        case .noValue:
            return .notFound
        case .failure:
            return .readFailed
        }
        for child in children {
            switch findTranscriptContainer(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
            case .found(let transcript):
                return .found(transcript)
            case .notFound:
                continue
            case .readFailed:
                return .readFailed
            case .capacityExceeded:
                return .capacityExceeded
            }
        }
        return .notFound
    }

    private static func collectMessages<Reader: AXReading>(
        from transcript: Reader.Element,
        reader: Reader
    ) -> Result<MessageCollection, MessagesContextReadFailure> {
        let allChildren: [Reader.Element]
        switch reader.childrenResult(
            of: transcript,
            timeout: MessagesExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            allChildren = availableChildren
        case .noValue:
            return .failure(.readFailed)
        case .failure:
            return .failure(.readFailed)
        }

        let omittedLeadingChildren =
            allChildren.count >
                MessagesExtractionDefaults.transcriptMessageReadCapacity
        let children = allChildren.suffix(
            MessagesExtractionDefaults.transcriptMessageReadCapacity
        )
        var messages: [RawMessage] = []
        for child in children {
            let role: String
            switch reader.stringAttributeResult(
                kAXRoleAttribute,
                from: child,
                timeout: MessagesExtractionDefaults.axTraversalTimeout
            ) {
            case .available(let availableRole):
                role = availableRole
            case .noValue:
                role = ""
            case .failure:
                return .failure(.readFailed)
            }
            guard role == kAXGroupRole as String else {
                continue
            }
            let description: String
            switch reader.stringAttributeResult(
                kAXDescriptionAttribute,
                from: child,
                timeout: MessagesExtractionDefaults.axTraversalTimeout
            ) {
            case .available(let availableDescription):
                description = availableDescription
            case .noValue:
                // The supported direct-group message representation requires
                // a description. Captured header and date-separator AXGroups
                // have no description, so do not manufacture a message block
                // from that absence.
                continue
            case .failure:
                return .failure(.readFailed)
            }
            messages.append(RawMessage(
                kind: .messageContainer,
                rawDescription: description,
                frame: reader.frame(
                    of: child,
                    timeout: MessagesExtractionDefaults.axTraversalTimeout
                )
            ))
        }
        return .success(MessageCollection(
            messages: messages,
            omittedLeadingChildren: omittedLeadingChildren
        ))
    }

    private static func unavailable(
        _ reason: SurfaceContextUnavailableReason
    ) -> SurfaceContextEvidence<MessagesTranscriptContext> {
        .unavailable(SurfaceContextUnavailability(
            reason: reason,
            continuityProof: nil
        ))
    }
}

private enum MessagesContextReadFailure: Error {
    case readFailed
}
