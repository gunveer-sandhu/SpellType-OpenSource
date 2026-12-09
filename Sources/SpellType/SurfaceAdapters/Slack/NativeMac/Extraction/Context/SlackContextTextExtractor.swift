import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

struct SlackContextTextExtractor {
    private struct UnrankedContextTextBlock: Equatable {
        let rawTextFragments: [String]
        let authorEvidence: SlackContextAuthorEvidence
        let frame: CGRect
    }

    private enum TraversalOutcome: Equatable {
        case complete
        case omittedLeadingFacts
        case unavailable(SurfaceContextUnavailableReason)
    }

    private enum MessageBlockRead: Equatable {
        case ignored
        case block(UnrankedContextTextBlock)
        case unavailable(SurfaceContextUnavailableReason)
    }

    private enum RichMessageRead: Equatable {
        case empty
        case fragments([String])
        case unavailable(SurfaceContextUnavailableReason)
    }

    private enum AuthorEvidenceRead: Equatable {
        case evidence(SlackContextAuthorEvidence)
        case unavailable(SurfaceContextUnavailableReason)
    }

    private enum VisibleTextRead: Equatable {
        case empty
        case text(String)
        case unavailable(SurfaceContextUnavailableReason)
    }

    static func extract<Reader: AXReading>(
        from candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> SurfaceContextEvidence<[SlackContextTextBlock]> {
        // The current Slack AX facts do not expose a verified durable
        // conversation identifier. A successful read proves contents for this
        // observation only; it cannot authorize reuse after a skipped read.
        let readProof = SurfaceContextReadProof(
            continuityProof: nil
        )
        guard let scope = SlackContextScopeResolver.resolve(
            from: candidate,
            reader: reader
        ) else {
            return .unavailable(SurfaceContextUnavailability(
                reason: .sourceMissing,
                continuityProof: nil
            ))
        }

        var blocks: [UnrankedContextTextBlock] = []
        var seenBlockKeys = Set<String>()
        var visitedNodeCount = 0
        var sawUnclassifiedVisibleText = false
        let traversalOutcome = collectContextText(
            in: scope.root,
            composeFrame: candidate.frame,
            frameScope: scope.frameScope,
            excludedFrames: scope.excludedFrames,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            seenBlockKeys: &seenBlockKeys,
            sawUnclassifiedVisibleText:
                &sawUnclassifiedVisibleText,
            blocks: &blocks
        )

        if case .unavailable(let reason) = traversalOutcome {
            return .unavailable(SurfaceContextUnavailability(
                reason: reason,
                continuityProof: nil
            ))
        }

        let proximityOrderedBlocks = blocks.sorted {
            contextProximityOrder(
                $0,
                $1,
                composeFrame: candidate.frame
            )
        }
        let readExceededBlockCapacity =
            proximityOrderedBlocks.count >
                SlackExtractionDefaults.contextMaxBlocks
        let retainedBlocks = Array(
            proximityOrderedBlocks.prefix(
                SlackExtractionDefaults.contextMaxBlocks
            )
        )
        let rankedBlocks = rankedByProximity(
            retainedBlocks,
            composeFrame: candidate.frame
        )
        .sorted(by: contextReadingOrder)

        let omittedLeadingFacts =
            traversalOutcome == .omittedLeadingFacts ||
                readExceededBlockCapacity
        guard !rankedBlocks.isEmpty else {
            if omittedLeadingFacts {
                // A bounded read that produced no usable trailing fact cannot
                // prove that the omitted prefix was empty.
                return .unavailable(SurfaceContextUnavailability(
                    reason: .readFailed,
                    continuityProof: nil
                ))
            }
            if sawUnclassifiedVisibleText {
                return .unavailable(SurfaceContextUnavailability(
                    reason: .unsupportedStructure,
                    continuityProof: nil
                ))
            }
            return .provenEmpty(proof: readProof)
        }

        if omittedLeadingFacts {
            return .partial(
                rankedBlocks,
                proof: readProof,
                omission: .leadingFactsOutsideReadCapacity
            )
        }
        return .proven(rankedBlocks, proof: readProof)
    }

    private static func collectContextText<Reader: AXReading>(
        in element: Reader.Element,
        composeFrame: CGRect,
        frameScope: SlackContextFrameScope,
        excludedFrames: [CGRect],
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        seenBlockKeys: inout Set<String>,
        sawUnclassifiedVisibleText: inout Bool,
        blocks: inout [UnrankedContextTextBlock]
    ) -> TraversalOutcome {
        guard depth < SlackExtractionDefaults.contextMaxDepth,
              visitedNodeCount < SlackExtractionDefaults.contextNodeBudget else {
            // Depth or aggregate-node exhaustion can occur inside a message
            // branch, so it does not prove that only older leading messages
            // were omitted.
            return .unavailable(.readFailed)
        }
        visitedNodeCount += 1

        let elementFrame = reader.frame(
            of: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        )
        let isExcludedElement = isExcluded(
            frame: elementFrame,
            excludedFrames: excludedFrames
        )
        guard !isContainedByExcludedFrame(
            frame: elementFrame,
            excludedFrames: excludedFrames
        ) else {
            return .complete
        }

        let role: String?
        switch reader.stringAttributeResult(
            kAXRoleAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        ) {
        case .available(let availableRole):
            role = availableRole
        case .noValue:
            role = nil
        case .failure:
            return .unavailable(.readFailed)
        }

        if role == kAXGroupRole as String,
           SlackContextTextEligibility.isMessageBodyContainer(element, reader: reader) {
            guard !isExcludedElement else {
                return .complete
            }
            switch richMessageBlock(
                from: element,
                frame: elementFrame,
                composeFrame: composeFrame,
                frameScope: frameScope,
                reader: reader,
                visitedNodeCount: &visitedNodeCount
            ) {
            case .ignored:
                break
            case .block(let block):
                let key = blockKey(block)
                if !seenBlockKeys.contains(key) {
                    seenBlockKeys.insert(key)
                    blocks.append(block)
                }
            case .unavailable(let reason):
                return .unavailable(reason)
            }
            // A proven Slack rich-text container is one message body. Never
            // descend again and emit its inline runs as unrelated blocks.
            return .complete
        }

        if role == kAXStaticTextRole as String,
           !isExcludedElement,
           let elementFrame,
           SlackContextScopeResolver.contextFrameContains(
               textFrame: elementFrame,
               composeFrame: composeFrame,
               frameScope: frameScope
           ) {
            switch inlineVisibleText(from: element, reader: reader) {
            case .text:
                sawUnclassifiedVisibleText = true
            case .empty:
                break
            case .unavailable(let reason):
                return .unavailable(reason)
            }
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return isKnownContextLeafRole(role)
                ? .complete
                : .unavailable(.unsupportedStructure)
        case .failure:
            return .unavailable(.readFailed)
        }

        let exceededChildrenCapacity =
            children.count >
                SlackExtractionDefaults.contextChildrenLimit
        // AX children are in host reading order. When a branch exceeds the
        // mechanical fan-out capacity, retain the trailing children nearest
        // the compose surface so the omission is specifically leading facts.
        let retainedChildren = exceededChildrenCapacity
            ? Array(children.suffix(
                SlackExtractionDefaults.contextChildrenLimit
            ))
            : children
        var outcome: TraversalOutcome = exceededChildrenCapacity
            ? .omittedLeadingFacts
            : .complete
        for child in retainedChildren {
            switch collectContextText(
                in: child,
                composeFrame: composeFrame,
                frameScope: frameScope,
                excludedFrames: excludedFrames,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                seenBlockKeys: &seenBlockKeys,
                sawUnclassifiedVisibleText:
                    &sawUnclassifiedVisibleText,
                blocks: &blocks
            ) {
            case .complete:
                break
            case .omittedLeadingFacts:
                outcome = .omittedLeadingFacts
            case .unavailable(let reason):
                return .unavailable(reason)
            }
        }
        return outcome
    }

    private static func richMessageBlock<Reader: AXReading>(
        from element: Reader.Element,
        frame: CGRect?,
        composeFrame: CGRect,
        frameScope: SlackContextFrameScope,
        reader: Reader,
        visitedNodeCount: inout Int
    ) -> MessageBlockRead {
        guard let frame else {
            return .unavailable(.readFailed)
        }
        guard SlackContextScopeResolver.contextFrameContains(
            textFrame: frame,
            composeFrame: composeFrame,
            frameScope: frameScope
        ) else {
            return .ignored
        }
        switch renderedRichMessage(
            from: element,
            reader: reader,
            visitedNodeCount: &visitedNodeCount
        ) {
        case .empty:
            return .ignored
        case .fragments(let rawTextFragments):
            switch messageAuthorEvidence(
                for: element,
                reader: reader
            ) {
            case .evidence(let authorEvidence):
                return .block(
                    UnrankedContextTextBlock(
                        rawTextFragments:
                            rawTextFragments,
                        authorEvidence:
                            authorEvidence,
                        frame: frame
                    )
                )
            case .unavailable(let reason):
                return .unavailable(reason)
            }
        case .unavailable(let reason):
            return .unavailable(reason)
        }
    }

    private static func messageAuthorEvidence<
        Reader: AXReading
    >(
        for messageBody: Reader.Element,
        reader: Reader
    ) -> AuthorEvidenceRead {
        guard let owner = reader.elementAttribute(
            kAXParentAttribute,
            from: messageBody,
            timeout:
                SlackExtractionDefaults.axTraversalTimeout
        ),
              domClasses(
                  of: owner,
                  reader: reader
              ).contains("c-message_kit__actions")
        else {
            return .evidence(.unresolved)
        }

        let directEvidence = directOwnerEvidence(
            from: owner,
            reader: reader
        )
        switch directEvidence {
        case .evidence(
            .compactContinuation
        ):
            return compactContinuationEvidence(
                owner: owner,
                remainingPredecessors:
                    SlackExtractionDefaults
                        .contextMaxBlocks,
                reader: reader
            )
        case .evidence,
             .unavailable:
            return directEvidence
        }
    }

    private static func directOwnerEvidence<
        Reader: AXReading
    >(
        from owner: Reader.Element,
        reader: Reader
    ) -> AuthorEvidenceRead {
        let children: [Reader.Element]
        switch reader.childrenResult(
            of: owner,
            timeout:
                SlackExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            guard availableChildren.count <=
                SlackExtractionDefaults
                    .contextRichMessageChildrenLimit
            else {
                return .unavailable(.readFailed)
            }
            children = availableChildren
        case .noValue:
            return .evidence(.unresolved)
        case .failure:
            return .unavailable(.readFailed)
        }

        var rawAuthors: [[String]] = []
        var compactContinuationCount = 0
        for child in children {
            guard let classes = reader.stringListAttribute(
                "AXDOMClassList",
                from: child,
                timeout:
                    SlackExtractionDefaults
                        .axSurfaceReadTimeout
            ) else {
                return .evidence(.unresolved)
            }
            if classes.contains(
                "c-message__sender_button"
            ) {
                switch inlineVisibleText(
                    from: child,
                    reader: reader
                ) {
                case .text(let rawAuthor):
                    rawAuthors.append([rawAuthor])
                case .empty:
                    return .evidence(.unresolved)
                case .unavailable(let reason):
                    return .unavailable(reason)
                }
            }
            if classes.contains(
                "p-message_pane_message__compact_timestamp--adjacent"
            ) {
                compactContinuationCount += 1
            }
        }

        if rawAuthors.count == 1,
           compactContinuationCount == 0 {
            return .evidence(.explicit(
                rawAuthorFragments: rawAuthors[0]
            ))
        }
        if rawAuthors.isEmpty,
           compactContinuationCount == 1 {
            return .evidence(.compactContinuation(
                rawAuthorFragments: []
            ))
        }
        return .evidence(.unresolved)
    }

    private static func compactContinuationEvidence<
        Reader: AXReading
    >(
        owner: Reader.Element,
        remainingPredecessors: Int,
        reader: Reader
    ) -> AuthorEvidenceRead {
        guard remainingPredecessors > 0,
              let hover = reader.elementAttribute(
            kAXParentAttribute,
            from: owner,
            timeout:
                SlackExtractionDefaults.axTraversalTimeout
        ),
              domClasses(of: hover, reader: reader)
                .contains("c-message_kit__hover"),
              let item = reader.elementAttribute(
                  kAXParentAttribute,
                  from: hover,
                  timeout:
                    SlackExtractionDefaults
                        .axTraversalTimeout
              ),
              domClasses(of: item, reader: reader)
                .contains("c-virtual_list__item"),
              let sequence = reader.elementAttribute(
                  kAXParentAttribute,
                  from: item,
                  timeout:
                    SlackExtractionDefaults
                        .axTraversalTimeout
              )
        else {
            return .evidence(.unresolved)
        }

        let siblings: [Reader.Element]
        switch reader.childrenResult(
            of: sequence,
            timeout:
                SlackExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableSiblings):
            guard availableSiblings.count <=
                SlackExtractionDefaults.contextChildrenLimit
            else {
                return .unavailable(.readFailed)
            }
            siblings = availableSiblings
        case .noValue:
            return .evidence(.unresolved)
        case .failure:
            return .unavailable(.readFailed)
        }

        guard let itemIndex = siblings.firstIndex(
            where: {
                reader.elementsEqual($0, item)
            }
        ),
              itemIndex > 0 else {
            return .evidence(.unresolved)
        }
        let predecessor = siblings[itemIndex - 1]
        guard domClasses(
            of: predecessor,
            reader: reader
        ).contains("c-virtual_list__item"),
              let predecessorHover =
                uniqueDirectChild(
                    of: predecessor,
                    containingDOMClass:
                        "c-message_kit__hover",
                    reader: reader
                ),
              let predecessorOwner =
                uniqueDirectChild(
                    of: predecessorHover,
                    containingDOMClass:
                        "c-message_kit__actions",
                    reader: reader
                ) else {
            return .evidence(.unresolved)
        }

        switch directOwnerEvidence(
            from: predecessorOwner,
            reader: reader
        ) {
        case .evidence(
            .explicit(let rawAuthorFragments)
        ):
            return .evidence(.compactContinuation(
                rawAuthorFragments:
                    rawAuthorFragments
            ))
        case .evidence(.compactContinuation):
            return compactContinuationEvidence(
                owner: predecessorOwner,
                remainingPredecessors:
                    remainingPredecessors - 1,
                reader: reader
            )
        case .evidence:
            return .evidence(.unresolved)
        case .unavailable(let reason):
            return .unavailable(reason)
        }
    }

    private static func uniqueDirectChild<
        Reader: AXReading
    >(
        of parent: Reader.Element,
        containingDOMClass expectedClass: String,
        reader: Reader
    ) -> Reader.Element? {
        guard case .available(let children) =
                reader.childrenResult(
                    of: parent,
                    timeout:
                        SlackExtractionDefaults
                            .axTraversalTimeout
                ),
              children.count <=
                SlackExtractionDefaults
                    .contextRichMessageChildrenLimit
        else {
            return nil
        }
        let matches = children.filter {
            domClasses(of: $0, reader: reader)
                .contains(expectedClass)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func domClasses<Reader: AXReading>(
        of element: Reader.Element,
        reader: Reader
    ) -> [String] {
        reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout:
                SlackExtractionDefaults.axSurfaceReadTimeout
        ) ?? []
    }

    private static func renderedRichMessage<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader,
        visitedNodeCount: inout Int
    ) -> RichMessageRead {
        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            guard availableChildren.count <= SlackExtractionDefaults.contextRichMessageChildrenLimit else {
                return .unavailable(.readFailed)
            }
            children = availableChildren
        case .noValue:
            return .unavailable(.unsupportedStructure)
        case .failure:
            return .unavailable(.readFailed)
        }

        var fragments: [String] = []
        var messageNodeCount = 0
        for child in children {
            if let unavailableReason = collectRichMessageFragments(
                in: child,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount,
                messageNodeCount: &messageNodeCount,
                fragments: &fragments
            ) {
                return .unavailable(unavailableReason)
            }
        }

        return fragments.contains(where: {
            !$0.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
        })
            ? .fragments(fragments)
            : .empty
    }

    private static func collectRichMessageFragments<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        messageNodeCount: inout Int,
        fragments: inout [String]
    ) -> SurfaceContextUnavailableReason? {
        guard depth < SlackExtractionDefaults.contextRichMessageMaxDepth,
              visitedNodeCount < SlackExtractionDefaults.contextNodeBudget,
              messageNodeCount < SlackExtractionDefaults.contextRichMessageNodeBudget else {
            return .readFailed
        }
        visitedNodeCount += 1
        messageNodeCount += 1

        let role: String
        switch reader.stringAttributeResult(
            kAXRoleAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        ) {
        case .available(let availableRole):
            role = availableRole
        case .noValue:
            return .unsupportedStructure
        case .failure:
            return .readFailed
        }

        if role == kAXStaticTextRole as String {
            switch inlineVisibleText(from: element, reader: reader) {
            case .text(let text):
                fragments.append(text)
                return nil
            case .empty:
                return .unsupportedStructure
            case .unavailable(let reason):
                return reason
            }
        }
        if role == kAXImageRole as String {
            // Slack exposes inline emoji as images. Omitting the image keeps
            // the surrounding sentence useful without injecting accessibility
            // descriptions such as "tada emoji" into the model prompt.
            return nil
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            guard availableChildren.count <= SlackExtractionDefaults.contextRichMessageChildrenLimit else {
                return .readFailed
            }
            children = availableChildren
        case .noValue:
            if role == "AXLink" {
                switch inlineVisibleText(
                    from: element,
                    reader: reader
                ) {
                case .text(let text):
                    fragments.append(text)
                    return nil
                case .empty:
                    return .unsupportedStructure
                case .unavailable(let reason):
                    return reason
                }
            }
            return .unsupportedStructure
        case .failure:
            return .readFailed
        }

        if children.isEmpty {
            if role == "AXLink" {
                switch inlineVisibleText(
                    from: element,
                    reader: reader
                ) {
                case .text(let text):
                    fragments.append(text)
                    return nil
                case .empty:
                    return .unsupportedStructure
                case .unavailable(let reason):
                    return reason
                }
            }
            return .unsupportedStructure
        }

        let initialFragmentCount = fragments.count
        for child in children {
            if let unavailableReason = collectRichMessageFragments(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                messageNodeCount: &messageNodeCount,
                fragments: &fragments
            ) {
                return unavailableReason
            }
        }
        if role == "AXLink",
           fragments.count == initialFragmentCount {
            switch inlineVisibleText(from: element, reader: reader) {
            case .text(let text):
                fragments.append(text)
            case .empty:
                break
            case .unavailable(let reason):
                return reason
            }
        }
        return nil
    }

    private static func inlineVisibleText<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> VisibleTextRead {
        for attribute in [
            kAXValueAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
        ] {
            switch reader.stringAttributeResult(
                attribute,
                from: element,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            ) {
            case .available(let text):
                if !text.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).isEmpty {
                    return .text(text)
                }
            case .noValue:
                continue
            case .failure:
                return .unavailable(.readFailed)
            }
        }
        return .empty
    }

    private static func isKnownContextLeafRole(_ role: String?) -> Bool {
        switch role {
        case kAXStaticTextRole,
             kAXImageRole,
             kAXButtonRole,
             kAXCheckBoxRole,
             kAXRadioButtonRole,
             kAXPopUpButtonRole,
             kAXTextFieldRole,
             kAXTextAreaRole,
             "AXHeading",
             "AXLink",
             "AXListMarker":
            return true
        default:
            return false
        }
    }

    private static func distanceToCompose(_ frame: CGRect, composeFrame: CGRect) -> CGFloat {
        max(0, composeFrame.minY - frame.maxY)
    }

    private static func rankedByProximity(
        _ blocks: [UnrankedContextTextBlock],
        composeFrame: CGRect
    ) -> [SlackContextTextBlock] {
        blocks
            .sorted(by: { contextProximityOrder($0, $1, composeFrame: composeFrame) })
            .enumerated()
            .map { index, block in
                SlackContextTextBlock(
                    rawTextFragments:
                        block.rawTextFragments,
                    authorEvidence:
                        block.authorEvidence,
                    frame: block.frame,
                    proximityRank: index + 1
                )
            }
    }

    private static func contextProximityOrder(
        _ lhs: UnrankedContextTextBlock,
        _ rhs: UnrankedContextTextBlock,
        composeFrame: CGRect
    ) -> Bool {
        let lhsDistance = distanceToCompose(lhs.frame, composeFrame: composeFrame)
        let rhsDistance = distanceToCompose(rhs.frame, composeFrame: composeFrame)
        if abs(lhsDistance - rhsDistance) > 1 {
            return lhsDistance < rhsDistance
        }
        return contextReadingOrder(lhs, rhs)
    }

    private static func contextReadingOrder(
        _ lhs: UnrankedContextTextBlock,
        _ rhs: UnrankedContextTextBlock
    ) -> Bool {
        if abs(lhs.frame.minY - rhs.frame.minY) > 1 {
            return lhs.frame.minY < rhs.frame.minY
        }
        return lhs.frame.minX < rhs.frame.minX
    }

    private static func contextReadingOrder(
        _ lhs: SlackContextTextBlock,
        _ rhs: SlackContextTextBlock
    ) -> Bool {
        if abs(lhs.frame.minY - rhs.frame.minY) > 1 {
            return lhs.frame.minY < rhs.frame.minY
        }
        return lhs.frame.minX < rhs.frame.minX
    }

    private static func blockKey(_ block: UnrankedContextTextBlock) -> String {
        [
            block.rawTextFragments.joined(
                separator: "\u{1e}"
            ),
            authorEvidenceKey(
                block.authorEvidence
            ),
            "\(Int(block.frame.origin.x.rounded()))",
            "\(Int(block.frame.origin.y.rounded()))",
            "\(Int(block.frame.width.rounded()))",
            "\(Int(block.frame.height.rounded()))",
        ].joined(separator: "\u{1f}")
    }

    private static func authorEvidenceKey(
        _ evidence: SlackContextAuthorEvidence
    ) -> String {
        switch evidence {
        case .explicit(let rawAuthorFragments):
            return "explicit\u{1d}" +
                rawAuthorFragments.joined(
                    separator: "\u{1c}"
                )
        case .compactContinuation(
            let rawAuthorFragments
        ):
            return "compact\u{1d}" +
                rawAuthorFragments.joined(
                    separator: "\u{1c}"
                )
        case .unresolved:
            return "unresolved"
        }
    }

    private static func isExcluded(
        frame: CGRect?,
        excludedFrames: [CGRect]
    ) -> Bool {
        guard let frame else {
            return false
        }

        return excludedFrames.contains { excludedFrame in
            excludedFrame.contains(CGPoint(x: frame.midX, y: frame.midY))
                && horizontalOverlapRatio(frame, excludedFrame) >=
                    SlackExtractionDefaults.contextMinimumHorizontalOverlapRatio
        }
    }

    private static func isContainedByExcludedFrame(
        frame: CGRect?,
        excludedFrames: [CGRect]
    ) -> Bool {
        guard let frame else {
            return false
        }

        return excludedFrames.contains { excludedFrame in
            frame.minX >= excludedFrame.minX &&
                frame.maxX <= excludedFrame.maxX &&
                frame.minY >= excludedFrame.minY &&
                frame.maxY <= excludedFrame.maxY &&
                horizontalOverlapRatio(frame, excludedFrame) >=
                    SlackExtractionDefaults.contextMinimumHorizontalOverlapRatio
        }
    }

    private static func horizontalOverlapRatio(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let overlap = min(lhs.maxX, rhs.maxX) - max(lhs.minX, rhs.minX)
        guard overlap > 0 else { return 0 }
        return overlap / min(lhs.width, rhs.width)
    }
}

enum SlackCurrentUserIdentityExtractor {
    static func extract<Reader: AXReading>(
        from root: Reader.Element,
        reader: Reader
    ) -> SlackCurrentUserIdentityEvidence {
        guard let controlStrip = controlStrip(
            in: root,
            reader: reader
        ) else {
            return .unresolved
        }
        var visitedNodeCount = 0
        var rawDisplayLabels: [String] = []
        let readCompleted = collectDisplayLabels(
            in: controlStrip,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            rawDisplayLabels: &rawDisplayLabels
        )
        guard readCompleted,
              rawDisplayLabels.count == 1 else {
            return .unresolved
        }
        return .displayLabel(
            rawIdentityFragments: rawDisplayLabels
        )
    }

    private static func controlStrip<Reader: AXReading>(
        in root: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var frontier = [root]
        var visitedNodeCount = 0

        for _ in 0..<SlackExtractionDefaults.fallbackMaxDepth {
            var nextFrontier: [Reader.Element] = []
            var matches: [Reader.Element] = []
            for element in frontier {
                guard visitedNodeCount <
                    SlackExtractionDefaults
                        .fallbackNodeBudget else {
                    return nil
                }
                visitedNodeCount += 1

                let classes = reader.stringListAttribute(
                    "AXDOMClassList",
                    from: element,
                    timeout:
                        SlackExtractionDefaults
                            .axSurfaceReadTimeout
                ) ?? []
                if classes.contains("p-control_strip"),
                   reader.stringAttribute(
                       kAXRoleAttribute,
                       from: element,
                       timeout:
                           SlackExtractionDefaults
                               .axSurfaceReadTimeout
                   ) == kAXToolbarRole as String {
                    matches.append(element)
                    continue
                }

                switch reader.childrenResult(
                    of: element,
                    timeout:
                        SlackExtractionDefaults
                            .axTraversalTimeout
                ) {
                case .available(let children):
                    guard children.count <=
                        SlackExtractionDefaults
                            .fallbackChildrenLimit
                    else {
                        return nil
                    }
                    nextFrontier.append(
                        contentsOf: children
                    )
                case .noValue:
                    break
                case .failure:
                    return nil
                }
            }
            if !matches.isEmpty {
                return matches.count == 1
                    ? matches[0]
                    : nil
            }
            guard !nextFrontier.isEmpty else {
                return nil
            }
            frontier = nextFrontier
        }
        return nil
    }

    private static func collectDisplayLabels<
        Reader: AXReading
    >(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        rawDisplayLabels: inout [String]
    ) -> Bool {
        guard depth <
                SlackExtractionDefaults.fallbackMaxDepth,
              visitedNodeCount <
                SlackExtractionDefaults.fallbackNodeBudget
        else {
            return false
        }
        visitedNodeCount += 1

        let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout:
                SlackExtractionDefaults.axSurfaceReadTimeout
        ) ?? []
        if classes.contains(
            "p-ia__nav__user__button"
        ) {
            guard reader.stringAttribute(
                kAXRoleAttribute,
                from: element,
                timeout:
                    SlackExtractionDefaults
                        .axSurfaceReadTimeout
            ) == kAXPopUpButtonRole as String,
                  case .available(let rawDescription) =
                    reader.stringAttributeResult(
                        kAXDescriptionAttribute,
                        from: element,
                        timeout:
                            SlackExtractionDefaults
                                .axSurfaceReadTimeout
                    ),
                  isAuthenticatedUserDescription(
                      rawDescription
                  ) else {
                return false
            }
            rawDisplayLabels.append(rawDescription)
            guard rawDisplayLabels.count == 1 else {
                return false
            }
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout:
                SlackExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            guard availableChildren.count <=
                SlackExtractionDefaults
                    .fallbackChildrenLimit
            else {
                return false
            }
            children = availableChildren
        case .noValue:
            return true
        case .failure:
            return false
        }

        for child in children {
            guard collectDisplayLabels(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount,
                rawDisplayLabels:
                    &rawDisplayLabels
            ) else {
                return false
            }
        }
        return true
    }

    private static func isAuthenticatedUserDescription(
        _ rawDescription: String
    ) -> Bool {
        let normalized = rawDescription
            .replacingOccurrences(
                of: "\u{00a0}",
                with: " "
            )
            .replacingOccurrences(
                of: "\u{202f}",
                with: " "
            )
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        guard normalized.hasPrefix("User:") else {
            return false
        }
        return !String(
            normalized.dropFirst("User:".count)
        )
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            .isEmpty
    }
}
