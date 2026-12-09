import ApplicationServices
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

/// Resolves the subject only through Outlook's host-owned
/// `subjectTextField` identifier inside the same compose scope as the focused
/// body. An empty value is still positive subject-field evidence.
enum OutlookSubjectFieldExtractor {
    static func evidence<Reader: AXReading>(
        for editor: Reader.Element,
        reader: Reader
    ) -> OutlookSubjectFieldEvidence? {
        guard let composeScope = composeScope(
            for: editor,
            reader: reader
        ) else {
            return nil
        }

        var remainingNodeBudget =
            OutlookExtractionDefaults
                .composeScopeSearchNodeBudget
        var matches: [OutlookSubjectFieldEvidence] = []
        guard collectMatches(
            in: composeScope,
            reader: reader,
            depth: 0,
            remainingNodeBudget: &remainingNodeBudget,
            matches: &matches
        ),
            matches.count == 1 else {
            return nil
        }
        return matches[0]
    }

    private static func composeScope<Reader: AXReading>(
        for editor: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var current = editor
        let ancestorDepth =
            OutlookExtractionDefaults
                .composeScopeAncestorDepth
        for _ in 0..<ancestorDepth {
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout:
                    OutlookExtractionDefaults
                        .axTraversalTimeout
            ) else {
                return nil
            }
            current = parent
        }
        guard reader.stringAttribute(
            kAXRoleAttribute,
            from: current,
            timeout:
                OutlookExtractionDefaults.axTraversalTimeout
        ) == kAXSplitGroupRole as String else {
            return nil
        }
        return current
    }

    private static func collectMatches<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        remainingNodeBudget: inout Int,
        matches: inout [OutlookSubjectFieldEvidence]
    ) -> Bool {
        guard depth <=
            OutlookExtractionDefaults
                .composeScopeSearchMaxDepth,
            remainingNodeBudget > 0,
            matches.count <= 1 else {
            return false
        }
        remainingNodeBudget -= 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout:
                OutlookExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let identifier = reader.stringAttribute(
            kAXIdentifierAttribute,
            from: element,
            timeout:
                OutlookExtractionDefaults.axTraversalTimeout
        ) ?? ""
        if role == kAXTextFieldRole as String,
           identifier ==
            OutlookExtractionDefaults
                .subjectFieldIdentifier {
            switch reader.stringAttributeResult(
                kAXValueAttribute,
                from: element,
                timeout:
                    OutlookExtractionDefaults
                        .axSurfaceReadTimeout
            ) {
            case .available(let value):
                matches.append(
                    OutlookSubjectFieldEvidence(
                        text: value
                    )
                )
                return matches.count <= 1
            case .noValue, .failure:
                return false
            }
        }

        guard depth <
            OutlookExtractionDefaults
                .composeScopeSearchMaxDepth else {
            return true
        }
        switch reader.childrenResult(
            of: element,
            timeout:
                OutlookExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            guard children.count <=
                OutlookExtractionDefaults
                    .fallbackChildrenLimit else {
                return false
            }
            for child in children {
                guard collectMatches(
                    in: child,
                    reader: reader,
                    depth: depth + 1,
                    remainingNodeBudget:
                        &remainingNodeBudget,
                    matches: &matches
                ) else {
                    return false
                }
            }
            return true
        case .noValue:
            return true
        case .failure:
            return false
        }
    }
}
