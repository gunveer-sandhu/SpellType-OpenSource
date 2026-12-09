import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

struct ClaudeTranscriptContext: Equatable {
    let messages: [AgentTranscriptMessageEvidence]

    var hasAnyMessage: Bool {
        !messages.isEmpty
    }
}

enum ClaudeTranscriptRead: Equatable {
    case provenEmpty
    case proven([AgentTranscriptMessageEvidence])
    case unavailable(SurfaceContextUnavailableReason)
}

struct ClaudeTranscriptExtractor {
    private enum Speaker {
        case user
        case assistant
    }

    private enum TextEntry {
        case blockBoundary
        case leafBoundary
        case text(String)
    }

    private struct DirectTurnOwner<Element> {
        let speaker: Speaker
        let markerElement: Element
    }

    private enum DirectTurnOwnerResolution<Element> {
        case none
        case owner(DirectTurnOwner<Element>)
        case unsupported
        case readFailed
    }

    private enum TranscriptRootResolution<Element> {
        case found(Element)
        case missing
        case ambiguous
        case readFailed
    }

    private enum SpeakerMarkerResolution {
        case notMarker
        case marker(Speaker)
        case readFailed
    }

    private struct TraversalState {
        var messages: [AgentTranscriptMessageEvidence] = []
        var visitedNodeCount = 0
        var encounteredOrphanTurnContent = false
        var encounteredUnsupportedStructure = false
    }

    static func context<Reader: AXReading>(
        in root: Reader.Element?,
        composer: Reader.Element,
        reader: Reader
    ) -> ClaudeTranscriptContext? {
        guard case .proven(let messages) = read(
            in: root,
            composer: composer,
            reader: reader
        ) else {
            return nil
        }
        return ClaudeTranscriptContext(messages: messages)
    }

    static func read<Reader: AXReading>(
        in root: Reader.Element?,
        composer: Reader.Element,
        reader: Reader
    ) -> ClaudeTranscriptRead {
        guard let root else {
            return .unavailable(.sourceMissing)
        }

        let transcriptRoot: Reader.Element
        switch transcriptRootResolution(
            in: root,
            composer: composer,
            reader: reader
        ) {
        case .found(let resolvedRoot):
            transcriptRoot = resolvedRoot
        case .missing:
            return .unavailable(.sourceMissing)
        case .ambiguous:
            return .unavailable(.unsupportedStructure)
        case .readFailed:
            return .unavailable(.readFailed)
        }

        var state = TraversalState()
        guard collectOwnedTurns(
            in: transcriptRoot,
            composer: composer,
            reader: reader,
            depth: 0,
            state: &state
        ) else {
            return .unavailable(.readFailed)
        }
        guard !state.encounteredUnsupportedStructure,
              !state.encounteredOrphanTurnContent else {
            return .unavailable(.unsupportedStructure)
        }
        return state.messages.isEmpty
            ? .provenEmpty
            : .proven(state.messages)
    }

    private static func collectOwnedTurns<Reader: AXReading>(
        in element: Reader.Element,
        composer: Reader.Element,
        reader: Reader,
        depth: Int,
        state: inout TraversalState
    ) -> Bool {
        guard depth <= ClaudeExtractionDefaults.transcriptMaxDepth,
              state.visitedNodeCount <
                ClaudeExtractionDefaults.transcriptNodeBudget else {
            return false
        }
        state.visitedNodeCount += 1

        if reader.elementsEqual(element, composer) {
            return true
        }

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTranscriptTimeout
        ) ?? ""
        if shouldSkipTranscriptSubtree(
            element,
            role: role,
            reader: reader
        ) {
            return true
        }
        if role == kAXTextAreaRole as String,
           reader.isAttributeSettable(
               kAXValueAttribute,
               from: element,
               timeout: ClaudeExtractionDefaults.axTranscriptTimeout
           ) == true {
            return true
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: ClaudeExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return isKnownTranscriptLeafRole(role)
        case .failure:
            return false
        }
        guard children.count <=
            ClaudeExtractionDefaults.transcriptChildrenLimit else {
            return false
        }

        switch directTurnOwner(
            among: children,
            reader: reader
        ) {
        case .none:
            if isTurnContentContainer(element, reader: reader) {
                state.encounteredOrphanTurnContent = true
                return true
            }
        case .owner(let owner):
            var entries: [TextEntry] = []
            let contentChildren = children.filter {
                !reader.elementsEqual($0, owner.markerElement)
            }
            for (index, child) in contentChildren.enumerated() {
                let entryCountBeforeChild = entries.count
                guard collectOwnedText(
                    in: child,
                    composer: composer,
                    reader: reader,
                    depth: depth + 1,
                    state: &state,
                    entries: &entries
                ) else {
                    return false
                }
                if index < contentChildren.count - 1,
                   entries.count > entryCountBeforeChild {
                    entries.append(.leafBoundary)
                }
            }
            guard !state.encounteredUnsupportedStructure else {
                return true
            }
            let text = joinedText(entries)
            if let message = transcriptMessage(
                speaker: owner.speaker,
                text: text
            ) {
                state.messages.append(message)
            }
            return true
        case .unsupported:
            state.encounteredUnsupportedStructure = true
            return true
        case .readFailed:
            return false
        }

        for child in children {
            guard collectOwnedTurns(
                in: child,
                composer: composer,
                reader: reader,
                depth: depth + 1,
                state: &state
            ) else {
                return false
            }
        }
        return true
    }

    private static func collectOwnedText<Reader: AXReading>(
        in element: Reader.Element,
        composer: Reader.Element,
        reader: Reader,
        depth: Int,
        state: inout TraversalState,
        entries: inout [TextEntry]
    ) -> Bool {
        guard depth <= ClaudeExtractionDefaults.transcriptMaxDepth,
              state.visitedNodeCount <
                ClaudeExtractionDefaults.transcriptNodeBudget else {
            return false
        }
        state.visitedNodeCount += 1

        if reader.elementsEqual(element, composer) {
            return true
        }
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTranscriptTimeout
        ) ?? ""
        switch speakerMarker(
            in: element,
            role: role,
            reader: reader
        ) {
        case .notMarker:
            break
        case .marker:
            state.encounteredUnsupportedStructure = true
            return true
        case .readFailed:
            return false
        }
        if shouldSkipTranscriptSubtree(
            element,
            role: role,
            reader: reader
        ) {
            return true
        }
        if role == kAXTextAreaRole as String,
           reader.isAttributeSettable(
               kAXValueAttribute,
               from: element,
               timeout: ClaudeExtractionDefaults.axTranscriptTimeout
           ) == true {
            return true
        }

        if role == kAXStaticTextRole as String {
            if let text = firstStringAttribute(
                [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute],
                from: element,
                reader: reader
            ) {
                entries.append(.text(text))
            }
            return true
        }
        if role == "AXListMarker" {
            return true
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: ClaudeExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return isKnownTranscriptLeafRole(role)
        case .failure:
            return false
        }
        guard children.count <=
            ClaudeExtractionDefaults.transcriptChildrenLimit else {
            return false
        }

        let isHeading = role == "AXHeading"
        if isHeading {
            entries.append(.blockBoundary)
        }
        if role == kAXListRole as String {
            for child in children {
                entries.append(.blockBoundary)
                entries.append(.text("- "))
                guard collectOwnedText(
                    in: child,
                    composer: composer,
                    reader: reader,
                    depth: depth + 1,
                    state: &state,
                    entries: &entries
                ) else {
                    return false
                }
                entries.append(.blockBoundary)
            }
        } else {
            for (index, child) in children.enumerated() {
                let entryCountBeforeChild = entries.count
                guard collectOwnedText(
                    in: child,
                    composer: composer,
                    reader: reader,
                    depth: depth + 1,
                    state: &state,
                    entries: &entries
                ) else {
                    return false
                }
                if index < children.count - 1,
                   entries.count > entryCountBeforeChild {
                    entries.append(.leafBoundary)
                }
            }
        }
        if isHeading {
            entries.append(.blockBoundary)
        }
        return true
    }

    private static func directTurnOwner<Reader: AXReading>(
        among children: [Reader.Element],
        reader: Reader
    ) -> DirectTurnOwnerResolution<Reader.Element> {
        var owner: DirectTurnOwner<Reader.Element>?
        for child in children {
            let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: child,
                timeout: ClaudeExtractionDefaults.axTranscriptTimeout
            ) ?? ""
            switch speakerMarker(
                in: child,
                role: role,
                reader: reader
            ) {
            case .notMarker:
                continue
            case .marker(let speaker):
                guard owner == nil else {
                    return .unsupported
                }
                owner = DirectTurnOwner(
                    speaker: speaker,
                    markerElement: child
                )
            case .readFailed:
                return .readFailed
            }
        }
        return owner.map(DirectTurnOwnerResolution.owner) ?? .none
    }

    private static func speakerMarker<Reader: AXReading>(
        in element: Reader.Element,
        role: String,
        reader: Reader
    ) -> SpeakerMarkerResolution {
        guard role == "AXHeading",
              domClasses(from: element, reader: reader).contains("sr-only") else {
            return .notMarker
        }

        if let text = firstStringAttribute(
            [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute],
            from: element,
            reader: reader
        ), let speaker = semanticSpeakerMarker(in: text) {
            return .marker(speaker)
        }

        switch reader.childrenResult(
            of: element,
            timeout: ClaudeExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let children):
            guard children.count <=
                ClaudeExtractionDefaults.transcriptChildrenLimit else {
                return .readFailed
            }
            for child in children {
                if let text = firstStringAttribute(
                    [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute],
                    from: child,
                    reader: reader
                ), let speaker = semanticSpeakerMarker(in: text) {
                    return .marker(speaker)
                }
            }
            return .notMarker
        case .noValue:
            return .notMarker
        case .failure:
            return .readFailed
        }
    }

    private static func transcriptRootResolution<Reader: AXReading>(
        in root: Reader.Element,
        composer: Reader.Element,
        reader: Reader
    ) -> TranscriptRootResolution<Reader.Element> {
        var current = composer
        var bestCandidate: Reader.Element?
        var bestPriority = Int.min
        var hasEqualPriorityCandidate = false

        for _ in 0...ClaudeExtractionDefaults.transcriptMaxDepth {
            let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: current,
                timeout: ClaudeExtractionDefaults.axTranscriptTimeout
            ) ?? ""
            if let priority = transcriptRootPriority(
                current,
                role: role,
                reader: reader
            ) {
                if priority > bestPriority {
                    bestCandidate = current
                    bestPriority = priority
                    hasEqualPriorityCandidate = false
                } else if priority == bestPriority,
                          let bestCandidate,
                          !reader.elementsEqual(current, bestCandidate) {
                    hasEqualPriorityCandidate = true
                }
            }

            if reader.elementsEqual(current, root) {
                guard !hasEqualPriorityCandidate else {
                    return .ambiguous
                }
                return bestCandidate.map(
                    TranscriptRootResolution.found
                ) ?? .missing
            }
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: ClaudeExtractionDefaults.axTranscriptTimeout
            ) else {
                return .readFailed
            }
            current = parent
        }
        return .readFailed
    }

    private static func transcriptRootPriority<Reader: AXReading>(
        _ element: Reader.Element,
        role: String,
        reader: Reader
    ) -> Int? {
        let subrole = reader.stringAttribute(
            kAXSubroleAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axTranscriptTimeout
        ) ?? ""
        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: ClaudeExtractionDefaults.axTranscriptTimeout
        ) ?? ""
        let classes = domClasses(from: element, reader: reader)

        if domIdentifier == "dframe-main" {
            return 4
        }
        if role == kAXGroupRole as String,
           subrole == "AXLandmarkMain" {
            return 3
        }
        if role == kAXListRole as String,
           subrole == "AXCollectionList" || subrole == "AXSectionList" {
            return 2
        }
        if classes.contains("chat-ui-core") {
            return 1
        }
        return nil
    }

    private static func shouldSkipTranscriptSubtree<Reader: AXReading>(
        _ element: Reader.Element,
        role: String,
        reader: Reader
    ) -> Bool {
        if isInteractionOnlyRole(role) {
            return true
        }
        return domClasses(
            from: element,
            reader: reader
        ).contains("sr-only")
    }

    private static func isInteractionOnlyRole(_ role: String) -> Bool {
        switch role {
        case "AXButton", "AXCheckBox", "AXPopUpButton", "AXRadioButton",
             "AXMenuButton", "AXMenu", "AXMenuItem", "AXSlider",
             "AXSwitch", "AXToolbar":
            return true
        default:
            return false
        }
    }

    private static func isTurnContentContainer<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        domClasses(
            from: element,
            reader: reader
        ).contains("font-claude-response")
    }

    private static func isKnownTranscriptLeafRole(_ role: String) -> Bool {
        switch role {
        case "AXStaticText", "AXTextArea", "AXButton", "AXCheckBox",
             "AXPopUpButton", "AXRadioButton", "AXMenuButton", "AXMenu",
             "AXMenuItem", "AXSlider", "AXSwitch", "AXToolbar", "AXLink",
             "AXImage", "AXListMarker":
            return true
        default:
            return false
        }
    }

    private static func transcriptMessage(
        speaker: Speaker,
        text: String
    ) -> AgentTranscriptMessageEvidence? {
        guard text.contains(where: { !$0.isWhitespace }) else {
            return nil
        }
        return AgentTranscriptMessageEvidence(
            speaker: speaker == .user ? .user : .agent,
            text: text
        )
    }

    private static func firstStringAttribute<Reader: AXReading>(
        _ attributes: [String],
        from element: Reader.Element,
        reader: Reader
    ) -> String? {
        for attribute in attributes {
            guard let value = reader.stringAttribute(
                attribute,
                from: element,
                timeout: ClaudeExtractionDefaults.axTranscriptTimeout
            ), !value.isEmpty else {
                continue
            }
            return value
        }
        return nil
    }

    private static func semanticSpeakerMarker(in text: String) -> Speaker? {
        let normalized = normalizedSpeakerMarkerText(text)
        if normalized.hasPrefix("claude responded:") {
            return .assistant
        }
        if normalized.hasPrefix("you said:") {
            return .user
        }
        return nil
    }

    private static func normalizedSpeakerMarkerText(_ text: String) -> String {
        text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    private static func joinedText(_ entries: [TextEntry]) -> String {
        enum PendingBoundary {
            case none
            case leaf
            case block
        }

        var joined = ""
        var pendingBoundary = PendingBoundary.none
        for entry in entries {
            switch entry {
            case .blockBoundary:
                pendingBoundary = .block
            case .leafBoundary:
                if case .none = pendingBoundary {
                    pendingBoundary = .leaf
                }
            case .text(let text):
                guard !text.isEmpty else {
                    continue
                }
                switch pendingBoundary {
                case .none:
                    break
                case .leaf:
                    if let previous = joined.last,
                       let next = text.first,
                       !previous.isWhitespace,
                       !next.isWhitespace {
                        joined.append(" ")
                    }
                case .block:
                    if !joined.isEmpty,
                       !joined.hasSuffix("\n") {
                        joined.append("\n")
                    }
                }
                joined.append(text)
                pendingBoundary = .none
            }
        }
        return joined.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func domClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String] {
        if let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ClaudeExtractionDefaults.axTranscriptTimeout
        ) {
            return classes
        }
        guard let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ClaudeExtractionDefaults.axTranscriptTimeout
        ) else {
            return []
        }
        return classString.split {
            $0.isWhitespace || $0 == "," || $0 == "[" || $0 == "]"
        }.map(String.init)
    }
}
