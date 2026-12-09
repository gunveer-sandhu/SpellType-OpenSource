import ApplicationServices
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct TeamsComposeDraftObservation: Equatable {
    let draft: String
    let draftSelection: TeamsTextRange
    let quotedPrefixEvidence: TeamsQuotedPrefixEvidence?
}

enum TeamsComposeDraftExtractor {
    private struct BranchObservation {
        let containsQuotedCard: Bool
        let staticTextValues: [String]
    }

    static func extract<Reader: AXReading>(
        rawDraft: String,
        selectedRange: TeamsTextRange,
        from element: Reader.Element,
        reader: Reader
    ) -> TeamsComposeDraftObservation? {
        let branches: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableBranches):
            branches = availableBranches
        case .noValue:
            branches = []
        case .failure:
            return nil
        }

        var branchObservations: [BranchObservation] = []
        var visitedNodeCount = 0
        for branch in branches.prefix(
            TeamsExtractionDefaults.focusChildrenLimit
        ) {
            guard let observation = observeBranch(
                branch,
                reader: reader,
                depth: 0,
                visitedNodeCount: &visitedNodeCount
            ) else {
                return nil
            }
            branchObservations.append(observation)
        }

        let hasQuotedCard = branchObservations.contains(
            where: \.containsQuotedCard
        )
        let authoredValues = branchObservations
            .filter { !$0.containsQuotedCard }
            .flatMap(\.staticTextValues)
            .filter { !$0.isEmpty }

        let draft: String
        if hasQuotedCard {
            if let suffix = longestSuffix(
                of: rawDraft,
                among: authoredValues
            ) {
                draft = suffix
            } else if authoredValues.isEmpty {
                draft = ""
            } else {
                return nil
            }
        } else if authoredValues.contains(rawDraft) {
            draft = rawDraft
        } else if rawDraft.isEmpty ||
                    (authoredValues.isEmpty &&
                     selectedRange.location == 0 &&
                     selectedRange.length == 0) {
            // Teams exposes its empty placeholder as the editor value but
            // provides no authored static-text branch.
            draft = ""
        } else {
            return nil
        }

        let prefixUTF16 = rawDraft.utf16.count -
            draft.utf16.count
        guard prefixUTF16 >= 0 else { return nil }
        let draftSelection: TeamsTextRange
        if draft.isEmpty {
            draftSelection = TeamsTextRange(
                location: 0,
                length: 0
            )
        } else {
            let location = selectedRange.location -
                prefixUTF16
            guard location >= 0,
                  location + selectedRange.length <=
                    draft.utf16.count else {
                return nil
            }
            draftSelection = TeamsTextRange(
                location: location,
                length: selectedRange.length
            )
        }

        let quotedPrefixEvidence:
            TeamsQuotedPrefixEvidence?
        if hasQuotedCard {
            guard let prefix = rawDraft.utf16Prefix(
                length: prefixUTF16
            ) else {
                return nil
            }
            quotedPrefixEvidence =
                TeamsQuotedPrefixEvidence(rawText: prefix)
        } else {
            quotedPrefixEvidence = nil
        }

        return TeamsComposeDraftObservation(
            draft: draft,
            draftSelection: draftSelection,
            quotedPrefixEvidence: quotedPrefixEvidence
        )
    }

    private static func observeBranch<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int
    ) -> BranchObservation? {
        guard depth <= 4,
              visitedNodeCount < 48 else {
            return nil
        }
        visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        let subrole = reader.stringAttribute(
            kAXSubroleAttribute,
            from: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) ?? ""
        var containsQuotedCard =
            subrole == "AXApplicationGroup"
        var staticTextValues: [String] = []
        if role == kAXStaticTextRole as String {
            guard let value = reader.stringAttribute(
                kAXValueAttribute,
                from: element,
                timeout:
                    TeamsExtractionDefaults.axSurfaceReadTimeout
            ) else {
                return nil
            }
            staticTextValues.append(value)
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: TeamsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return BranchObservation(
                containsQuotedCard: containsQuotedCard,
                staticTextValues: staticTextValues
            )
        case .failure:
            return nil
        }

        for child in children.prefix(
            TeamsExtractionDefaults.focusChildrenLimit
        ) {
            guard let childObservation = observeBranch(
                child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount: &visitedNodeCount
            ) else {
                return nil
            }
            containsQuotedCard =
                containsQuotedCard ||
                childObservation.containsQuotedCard
            staticTextValues.append(
                contentsOf: childObservation.staticTextValues
            )
        }
        return BranchObservation(
            containsQuotedCard: containsQuotedCard,
            staticTextValues: staticTextValues
        )
    }

    private static func longestSuffix(
        of text: String,
        among candidates: [String]
    ) -> String? {
        candidates
            .filter {
                SuggestionTextBytes.hasSuffix(
                    text,
                    $0
                )
            }
            .max { lhs, rhs in
                lhs.utf16.count < rhs.utf16.count
            }
    }
}

private extension String {
    func utf16Prefix(length: Int) -> String? {
        guard length >= 0,
              length <= utf16.count else {
            return nil
        }
        let utf16Index = utf16.index(
            utf16.startIndex,
            offsetBy: length
        )
        guard let index = String.Index(
            utf16Index,
            within: self
        ) else {
            return nil
        }
        return String(self[..<index])
    }
}
