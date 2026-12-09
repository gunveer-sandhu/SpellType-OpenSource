import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

struct SlackContextScope<Element> {
    let root: Element
    let frameScope: SlackContextFrameScope
    let excludedFrames: [CGRect]

    init(
        root: Element,
        frameScope: SlackContextFrameScope,
        excludedFrames: [CGRect] = []
    ) {
        self.root = root
        self.frameScope = frameScope
        self.excludedFrames = excludedFrames
    }
}

struct SlackContextFrameScope: Equatable {
    let frame: CGRect
    let verticalReach: CGFloat
}

enum SlackContextScopeResolver {
    static func resolve<Reader: AXReading>(
        from candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> SlackContextScope<Reader.Element>? {
        focusedListBranchScope(
            from: candidate,
            reader: reader
        ) ?? mainSurfaceScope(
            from: candidate,
            reader: reader
        )
    }

    static func contextFrameContains(
        textFrame: CGRect,
        composeFrame: CGRect,
        frameScope: SlackContextFrameScope
    ) -> Bool {
        guard !textFrame.isNull,
              !textFrame.isInfinite,
              textFrame.width > 0,
              textFrame.height > 0,
              textFrame.maxY <= composeFrame.minY,
              textFrame.maxY >= composeFrame.minY - frameScope.verticalReach else {
            return false
        }

        let textCenter = CGPoint(x: textFrame.midX, y: textFrame.midY)
        guard frameScope.frame.contains(textCenter) else {
            return false
        }

        return horizontalOverlapRatio(textFrame, frameScope.frame) >=
            SlackExtractionDefaults.contextMinimumHorizontalOverlapRatio
    }

    private enum Reach {
        case mainSurface

        func verticalReach(frame: CGRect) -> CGFloat {
            switch self {
            case .mainSurface:
                return max(0, frame.height * SlackExtractionDefaults.contextMainSurfaceVerticalReachMultiplier)
            }
        }
    }

    private struct Ancestor<Element> {
        let element: Element
        let role: String
        let subrole: String
        let title: String
        let description: String
        let frame: CGRect
    }

    private struct Child<Element> {
        let element: Element
        let frame: CGRect
    }

    private struct ContentList<Element> {
        let element: Element
    }

    private static func focusedListBranchScope<Reader: AXReading>(
        from candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> SlackContextScope<Reader.Element>? {
        guard let list = ancestors(
            of: candidate.element,
            reader: reader
        ).first(where: { $0.role == "AXList" }),
              let branch = directChildContainingFrame(
                  in: list,
                  frame: candidate.frame,
                  reader: reader
              ) else {
            return nil
        }

        let endY = min(
            candidate.frame.minY,
            branch.frame.maxY
        )
        guard endY > branch.frame.minY else {
            return nil
        }
        let contextFrame = CGRect(
            x: branch.frame.minX,
            y: branch.frame.minY,
            width: branch.frame.width,
            height: endY - branch.frame.minY
        )
        return SlackContextScope(
            root: branch.element,
            frameScope: SlackContextFrameScope(
                frame: contextFrame,
                verticalReach: contextFrame.height
            ),
            excludedFrames: [candidate.frame]
        )
    }

    private static func mainSurfaceScope<Reader: AXReading>(
        from candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> SlackContextScope<Reader.Element>? {
        let excludedFrames = [candidate.frame]
        for ancestor in ancestors(of: candidate.element, reader: reader)
            .prefix(SlackExtractionDefaults.contextMainSurfaceAncestorLimit) {
            let frameScope = SlackContextFrameScope(
                frame: ancestor.frame,
                verticalReach: Reach.mainSurface.verticalReach(frame: ancestor.frame)
            )
            guard ancestor.frame.minY < candidate.frame.minY,
                  ancestor.frame.maxY >= candidate.frame.minY,
                  horizontalOverlapRatio(ancestor.frame, candidate.frame) >=
                    SlackExtractionDefaults.contextMinimumHorizontalOverlapRatio,
                  hasMainSurfaceHistory(ancestor.frame, composeFrame: candidate.frame),
                  sharesMainColumn(ancestor.frame, composeFrame: candidate.frame) else {
                continue
            }

            if let contentList = mainContentList(
                in: ancestor.element,
                composeFrame: candidate.frame,
                frameScope: frameScope,
                reader: reader
            ) {
                return SlackContextScope(
                    root: contentList.element,
                    frameScope: frameScope,
                    excludedFrames: excludedFrames
                )
            }

            if subtreeContainsVisibleContext(
                in: ancestor.element,
                composeFrame: candidate.frame,
                frameScope: frameScope,
                reader: reader
            ) {
                return SlackContextScope(
                    root: ancestor.element,
                    frameScope: frameScope,
                    excludedFrames: excludedFrames
                )
            }
        }
        return nil
    }

    private static func mainContentList<Reader: AXReading>(
        in element: Reader.Element,
        composeFrame: CGRect,
        frameScope: SlackContextFrameScope,
        reader: Reader
    ) -> ContentList<Reader.Element>? {
        var visitedNodeCount = 0
        return mainContentList(
            in: element,
            composeFrame: composeFrame,
            frameScope: frameScope,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount
        )
    }

    private static func mainContentList<Reader: AXReading>(
        in element: Reader.Element,
        composeFrame: CGRect,
        frameScope: SlackContextFrameScope,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> ContentList<Reader.Element>? {
        guard depth < SlackExtractionDefaults.contextMaxDepth,
              visitedNodeCount < SlackExtractionDefaults.contextNodeBudget else {
            return nil
        }
        visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        )
        let subrole = reader.stringAttribute(
            kAXSubroleAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        )
        if role == "AXList", subrole == "AXContentList" {
            guard let frame = reader.frame(
                of: element,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            ),
                  frame.width > 0,
                  frame.height > 0 else {
                return nil
            }
            return contentListContainsVisibleContext(
                in: element,
                composeFrame: composeFrame,
                frameScope: frameScope,
                reader: reader
            )
                ? ContentList(element: element)
                : nil
        }

        guard let children = reader.children(
            of: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }

        for child in children.prefix(SlackExtractionDefaults.contextChildrenLimit) {
            if let contentList = mainContentList(
                in: child,
                composeFrame: composeFrame,
                frameScope: frameScope,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
                return contentList
            }
        }
        return nil
    }

    private static func contentListContainsVisibleContext<Reader: AXReading>(
        in element: Reader.Element,
        composeFrame: CGRect,
        frameScope: SlackContextFrameScope,
        reader: Reader
    ) -> Bool {
        subtreeContainsVisibleContext(
            in: element,
            composeFrame: composeFrame,
            frameScope: frameScope,
            reader: reader
        )
    }

    private static func subtreeContainsVisibleContext<Reader: AXReading>(
        in element: Reader.Element,
        composeFrame: CGRect,
        frameScope: SlackContextFrameScope,
        reader: Reader
    ) -> Bool {
        var visitedNodeCount = 0
        return subtreeContainsVisibleContext(
            in: element,
            composeFrame: composeFrame,
            frameScope: frameScope,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount
        )
    }

    private static func subtreeContainsVisibleContext<Reader: AXReading>(
        in element: Reader.Element,
        composeFrame: CGRect,
        frameScope: SlackContextFrameScope,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> Bool {
        guard depth < SlackExtractionDefaults.contextMaxDepth,
              visitedNodeCount < SlackExtractionDefaults.contextNodeBudget else {
            return false
        }
        visitedNodeCount += 1

        if reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        ) == "AXStaticText",
           SlackContextTextEligibility.isMessageBodyText(element, reader: reader),
           let frame = reader.frame(
            of: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
           ),
           contextFrameContains(textFrame: frame, composeFrame: composeFrame, frameScope: frameScope),
           horizontalOverlapRatio(frame, composeFrame) >=
            SlackExtractionDefaults.contextMinimumHorizontalOverlapRatio,
           !normalizedText(from: element, reader: reader).isEmpty {
            return true
        }

        guard let children = reader.children(
            of: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) else {
            return false
        }

        for child in children.prefix(SlackExtractionDefaults.contextChildrenLimit) {
            if subtreeContainsVisibleContext(
                in: child,
                composeFrame: composeFrame,
                frameScope: frameScope,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
                return true
            }
        }
        return false
    }

    private static func directChildContainingFrame<Reader: AXReading>(
        in ancestor: Ancestor<Reader.Element>,
        frame: CGRect,
        reader: Reader
    ) -> Child<Reader.Element>? {
        let children = directChildren(of: ancestor, reader: reader)
        guard let index = directChildIndexContainingFrame(
            in: children,
            frame: frame,
            reader: reader
        ) else {
            return nil
        }
        return children[index]
    }

    private static func directChildIndexContainingFrame<Reader: AXReading>(
        in children: [Child<Reader.Element>],
        frame: CGRect,
        reader: Reader
    ) -> Int? {
        if let focusedTextAreaIndex = children.firstIndex(where: { child in
            subtreeContainsFocusedTextArea(
                in: child.element,
                focusedFrame: frame,
                reader: reader
            )
        }) {
            return focusedTextAreaIndex
        }

        if let containingIndex = children.firstIndex(where: { child in
            child.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }) {
            return containingIndex
        }

        if let intersectingIndex = children.firstIndex(where: { child in
            child.frame.intersects(frame)
                && horizontalOverlapRatio(child.frame, frame) >=
                    SlackExtractionDefaults.contextMinimumHorizontalOverlapRatio
        }) {
            return intersectingIndex
        }

        return children
            .enumerated()
            .filter { _, child in
                horizontalOverlapRatio(child.frame, frame) >=
                    SlackExtractionDefaults.contextMinimumHorizontalOverlapRatio
            }
            .min { lhs, rhs in
                verticalDistance(lhs.element.frame, frame) < verticalDistance(rhs.element.frame, frame)
            }?
            .offset
    }

    private static func subtreeContainsFocusedTextArea<Reader: AXReading>(
        in element: Reader.Element,
        focusedFrame: CGRect,
        reader: Reader
    ) -> Bool {
        var visitedNodeCount = 0
        return subtreeContainsFocusedTextArea(
            in: element,
            focusedFrame: focusedFrame,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount
        )
    }

    private static func subtreeContainsFocusedTextArea<Reader: AXReading>(
        in element: Reader.Element,
        focusedFrame: CGRect,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> Bool {
        guard depth < SlackExtractionDefaults.contextMaxDepth,
              visitedNodeCount < SlackExtractionDefaults.contextNodeBudget else {
            return false
        }
        visitedNodeCount += 1

        if reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        ) == "AXTextArea",
           let frame = reader.frame(
            of: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
           ),
           isSameFocusedFrame(frame, focusedFrame) {
            return true
        }

        guard let children = reader.children(
            of: element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) else {
            return false
        }

        for child in children.prefix(SlackExtractionDefaults.contextChildrenLimit) {
            if subtreeContainsFocusedTextArea(
                in: child,
                focusedFrame: focusedFrame,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) {
                return true
            }
        }
        return false
    }

    private static func directChildren<Reader: AXReading>(
        of ancestor: Ancestor<Reader.Element>,
        reader: Reader
    ) -> [Child<Reader.Element>] {
        (reader.children(
            of: ancestor.element,
            timeout: SlackExtractionDefaults.axTraversalTimeout
        ) ?? []).compactMap { child in
            guard let frame = reader.frame(
                of: child,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            ),
                  !frame.isNull,
                  !frame.isInfinite,
                  frame.width > 0,
                  frame.height > 0 else {
                return nil
            }

            return Child(
                element: child,
                frame: frame
            )
        }
    }

    private static func isExcluded<Reader: AXReading>(
        _ element: Reader.Element,
        excludedFrames: [CGRect],
        reader: Reader
    ) -> Bool {
        guard let frame = reader.frame(
            of: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return false
        }
        return excludedFrames.contains { excludedFrame in
            excludedFrame.contains(CGPoint(x: frame.midX, y: frame.midY))
                && horizontalOverlapRatio(frame, excludedFrame) >=
                    SlackExtractionDefaults.contextMinimumHorizontalOverlapRatio
        }
    }

    private static func ancestors<Reader: AXReading>(
        of element: Reader.Element,
        reader: Reader
    ) -> [Ancestor<Reader.Element>] {
        var result: [Ancestor<Reader.Element>] = []
        var current = element

        for _ in 0..<SlackExtractionDefaults.contextMaxDepth {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: SlackExtractionDefaults.axTraversalTimeout
            ) else {
                break
            }
            if let ancestor = ancestor(from: parent, reader: reader) {
                result.append(ancestor)
            }
            current = parent
        }

        return result
    }

    private static func ancestor<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> Ancestor<Reader.Element>? {
        guard let frame = reader.frame(
            of: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        ),
              !frame.isNull,
              !frame.isInfinite,
              frame.width > 0,
              frame.height > 0 else {
            return nil
        }

        return Ancestor(
            element: element,
            role: reader.stringAttribute(
                kAXRoleAttribute,
                from: element,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            ) ?? "",
            subrole: reader.stringAttribute(
                kAXSubroleAttribute,
                from: element,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            ) ?? "",
            title: reader.stringAttribute(
                kAXTitleAttribute,
                from: element,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            ) ?? "",
            description: reader.stringAttribute(
                kAXDescriptionAttribute,
                from: element,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            ) ?? "",
            frame: frame
        )
    }

    private static func normalizedText<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> String {
        text(from: element, reader: reader)?
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func text<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> String? {
        reader.stringAttribute(
            kAXValueAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        )
            ?? reader.stringAttribute(
                kAXTitleAttribute,
                from: element,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            )
            ?? reader.stringAttribute(
                kAXDescriptionAttribute,
                from: element,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            )
    }

    private static func horizontalOverlapRatio(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let overlap = min(lhs.maxX, rhs.maxX) - max(lhs.minX, rhs.minX)
        guard overlap > 0 else { return 0 }
        return overlap / min(lhs.width, rhs.width)
    }

    private static func sharesMainColumn(_ frame: CGRect, composeFrame: CGRect) -> Bool {
        guard frame.minX <= composeFrame.minX,
              frame.maxX >= composeFrame.maxX,
              frame.width > 0 else {
            return false
        }

        let leadingInsetRatio = (composeFrame.minX - frame.minX) / frame.width
        let trailingInsetRatio = (frame.maxX - composeFrame.maxX) / frame.width
        return leadingInsetRatio <= SlackExtractionDefaults.contextMainColumnMaximumEdgeInsetRatio
            && trailingInsetRatio <= SlackExtractionDefaults.contextMainColumnMaximumEdgeInsetRatio
    }

    private static func hasMainSurfaceHistory(_ frame: CGRect, composeFrame: CGRect) -> Bool {
        guard frame.height > 0 else { return false }
        let historyHeight = composeFrame.minY - frame.minY
        return historyHeight >= frame.height * SlackExtractionDefaults.contextMainSurfaceMinimumHistoryRatio
    }

    private static func isSameFocusedFrame(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        guard horizontalOverlapRatio(lhs, rhs) >=
                SlackExtractionDefaults.contextMinimumHorizontalOverlapRatio else {
            return false
        }

        let tolerance = min(lhs.height, rhs.height)
        return abs(lhs.midY - rhs.midY) <= tolerance
            && verticalDistance(lhs, rhs) <= tolerance
    }

    private static func verticalDistance(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        if lhs.intersects(rhs) {
            return 0
        }
        if lhs.maxY < rhs.minY {
            return rhs.minY - lhs.maxY
        }
        return lhs.minY - rhs.maxY
    }
}
