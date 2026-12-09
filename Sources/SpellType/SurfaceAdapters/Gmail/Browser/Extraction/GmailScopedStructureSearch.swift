import ApplicationServices
import Foundation
import SpellTypeAccessibility

/// Bounded structural search relative to the focused Gmail composer.
///
/// Each level examines only siblings of the focus branch, nearest ancestor
/// first, and stops after the Gmail web area. This supports detached compose
/// surfaces without turning the entire web area into an unscoped text source.
enum GmailScopedStructureSearch {
    enum Result<Element> {
        case found(Element)
        case notFound
        case ambiguous
        case truncated
        case readFailed
    }

    enum TraversalCompletion: Equatable {
        case complete
        case truncated
        case readFailed

        func merging(
            _ other: TraversalCompletion
        ) -> TraversalCompletion {
            switch (self, other) {
            case (.readFailed, _), (_, .readFailed):
                return .readFailed
            case (.truncated, _), (_, .truncated):
                return .truncated
            case (.complete, .complete):
                return .complete
            }
        }
    }

    enum TraversalDirective: Equatable {
        case descend
        case skipDescendants
    }

    static func nearestUniqueSiblingDescendant<Reader: AXReading>(
        from focusedElement: Reader.Element,
        reader: Reader,
        matches: (Reader.Element) -> Bool
    ) -> Result<Reader.Element> {
        var branch = focusedElement
        var focusDepth = 0
        while focusDepth < GmailExtractionDefaults.focusPathMaxDepth {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: branch,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            ) else {
                return .notFound
            }

            let children: [Reader.Element]
            switch reader.childrenResult(
                of: parent,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            ) {
            case .available(let values):
                children = values
            case .noValue:
                return .readFailed
            case .failure:
                return .readFailed
            }
            guard children.count <=
                    GmailExtractionDefaults.fallbackChildrenLimit,
                  children.contains(where: {
                      reader.elementsEqual($0, branch)
                  }) else {
                return children.count >
                    GmailExtractionDefaults.fallbackChildrenLimit
                    ? .truncated
                    : .readFailed
            }

            var matchesAtLevel: [Reader.Element] = []
            var visitedNodeCount = 0
            var completion:
                TraversalCompletion = .complete
            for sibling in children where
                !reader.elementsEqual(sibling, branch) {
                let subtreeCompletion = traverseSubtree(
                    in: sibling,
                    reader: reader,
                    depth: 0,
                    maximumDepth:
                        GmailExtractionDefaults.fallbackMaxDepth,
                    nodeBudget:
                        GmailExtractionDefaults.priorContextNodeBudget,
                    visitedNodeCount: &visitedNodeCount,
                    visit: { element in
                        if matches(element) {
                            matchesAtLevel.append(element)
                            return .skipDescendants
                        }
                        return .descend
                    }
                )
                if matchesAtLevel.count > 1 {
                    return .ambiguous
                }
                completion = completion.merging(
                    subtreeCompletion
                )
                if completion == .readFailed {
                    return .readFailed
                }
            }
            switch completion {
            case .readFailed:
                return .readFailed
            case .truncated:
                return .truncated
            case .complete:
                break
            }
            if let match = matchesAtLevel.first {
                return .found(match)
            }

            let parentRole = reader.stringAttribute(
                kAXRoleAttribute,
                from: parent,
                timeout: GmailExtractionDefaults.axTraversalTimeout
            ) ?? ""
            if parentRole == "AXWebArea" ||
                parentRole == kAXWindowRole as String {
                return .notFound
            }
            branch = parent
            focusDepth += 1
        }
        return .truncated
    }

    static func hasClasses<Reader: AXReading>(
        _ expectedClasses: Set<String>,
        element: Reader.Element,
        reader: Reader
    ) -> Bool {
        expectedClasses.isSubset(
            of: domClasses(from: element, reader: reader)
        )
    }

    static func hasClass<Reader: AXReading>(
        _ expectedClass: String,
        element: Reader.Element,
        reader: Reader
    ) -> Bool {
        domClasses(from: element, reader: reader)
            .contains(expectedClass)
    }

    static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> Set<String> {
        let rawValues: [String]
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
            rawValues = classes
        } else if let classes = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
            rawValues = [classes]
        } else {
            return []
        }
        return Set(rawValues.flatMap { value in
            value
                .split(separator: ",")
                .map {
                    $0.trimmingCharacters(
                        in: CharacterSet(charactersIn: " []\n\t")
                    )
                }
                .filter { !$0.isEmpty }
        })
    }

    static func traverseSubtree<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        maximumDepth: Int,
        nodeBudget: Int,
        visitedNodeCount: inout Int,
        visit: (Reader.Element) -> TraversalDirective
    ) -> TraversalCompletion {
        guard depth <= maximumDepth,
              visitedNodeCount < nodeBudget else {
            return .truncated
        }
        visitedNodeCount += 1
        if visit(element) == .skipDescendants {
            return .complete
        }

        switch reader.childrenResult(
            of: element,
            timeout: GmailExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            var completion:
                TraversalCompletion = children.count >
                    GmailExtractionDefaults.fallbackChildrenLimit
                    ? .truncated
                    : .complete
            for child in children.prefix(
                GmailExtractionDefaults.fallbackChildrenLimit
            ) {
                let childCompletion = traverseSubtree(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    maximumDepth: maximumDepth,
                    nodeBudget: nodeBudget,
                    visitedNodeCount: &visitedNodeCount,
                    visit: visit
                )
                completion = completion.merging(
                    childCompletion
                )
                if completion == .readFailed {
                    return .readFailed
                }
            }
            return completion
        case .noValue:
            return .complete
        case .failure:
            return .readFailed
        }
    }
}
