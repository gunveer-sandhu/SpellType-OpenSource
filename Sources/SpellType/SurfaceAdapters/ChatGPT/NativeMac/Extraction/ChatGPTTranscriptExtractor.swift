import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts

struct ChatGPTTranscriptContext: Equatable {
    let messages: [AgentTranscriptMessageEvidence]

    var hasAnyMessage: Bool {
        !messages.isEmpty
    }
}

enum ChatGPTTranscriptRead: Equatable {
    case provenEmpty
    case proven([AgentTranscriptMessageEvidence])
    case unavailable(SurfaceContextUnavailableReason)
}

struct ChatGPTTranscriptExtractor {
    private enum Speaker {
        case user
        case assistant
    }

    private enum TextEntry {
        case blockBoundary
        case leafBoundary
        case text(String)
    }

    private enum TranscriptRootResolution<Element> {
        case found(Element)
        case unavailable(SurfaceContextUnavailableReason)
    }

    private enum SpeakerMarkerResolution {
        case notMarker
        case marker(Speaker)
        case readFailed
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

    private enum CompletedTurnBoundaryResolution {
        case notBoundary
        case boundary(Speaker)
        case unsupported
        case readFailed
    }

    private enum FlattenedTurnsResolution {
        case notApplicable
        case collected
        case unsupported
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
    ) -> ChatGPTTranscriptContext? {
        guard case .proven(let messages) = read(
            in: root,
            composer: composer,
            reader: reader
        ) else {
            return nil
        }
        return ChatGPTTranscriptContext(messages: messages)
    }

    static func read<Reader: AXReading>(
        in root: Reader.Element?,
        composer: Reader.Element,
        reader: Reader
    ) -> ChatGPTTranscriptRead {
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
        case .unavailable(let reason):
            return .unavailable(reason)
        }

        var state = TraversalState()
        guard collectOwnedTurns(
            in: transcriptRoot,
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
        reader: Reader,
        depth: Int,
        state: inout TraversalState
    ) -> Bool {
        guard depth <= ChatGPTExtractionDefaults.transcriptMaxDepth,
              state.visitedNodeCount <
                ChatGPTExtractionDefaults.transcriptNodeBudget else {
            return false
        }
        state.visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) ?? ""
        let subrole = reader.stringAttribute(
            kAXSubroleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) ?? ""

        if isComposerBoundaryElement(
            element,
            role: role,
            subrole: subrole,
            reader: reader
        ) || shouldSkipTranscriptSubtree(
            element,
            role: role,
            reader: reader
        ) {
            return true
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return isKnownTranscriptLeafRole(role)
        case .failure:
            return false
        }
        guard children.count <=
            ChatGPTExtractionDefaults.transcriptChildrenLimit else {
            return false
        }

        switch collectFlattenedCompletedTurns(
            in: element,
            role: role,
            children: children,
            reader: reader,
            depth: depth,
            state: &state
        ) {
        case .notApplicable:
            break
        case .collected:
            return true
        case .unsupported:
            state.encounteredUnsupportedStructure = true
            return true
        case .readFailed:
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
                reader: reader,
                depth: depth + 1,
                state: &state
            ) else {
                return false
            }
        }
        return true
    }

    private static func collectFlattenedCompletedTurns<Reader: AXReading>(
        in element: Reader.Element,
        role: String,
        children: [Reader.Element],
        reader: Reader,
        depth: Int,
        state: inout TraversalState
    ) -> FlattenedTurnsResolution {
        // Safari exposes ChatGPT's thread as one flat sibling list rather than
        // one owned container per turn. Keep this recovery host-shaped: the
        // exact container class and completed-turn action groups are required.
        guard state.messages.isEmpty,
              role == "AXUnknown",
              domClasses(from: element, reader: reader).contains("contents") else {
            return .notApplicable
        }

        var completedMessages: [AgentTranscriptMessageEvidence] = []
        var segmentChildren: [Reader.Element] = []
        var segmentSpeaker: Speaker?
        var foundCompletionBoundary = false

        for child in children {
            let childRole = reader.stringAttribute(
                kAXRoleAttribute,
                from: child,
                timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
            ) ?? ""
            let childSubrole = reader.stringAttribute(
                kAXSubroleAttribute,
                from: child,
                timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
            ) ?? ""

            if isComposerBoundaryElement(
                child,
                role: childRole,
                subrole: childSubrole,
                reader: reader
            ) {
                break
            }

            switch completedTurnBoundary(
                in: child,
                role: childRole,
                subrole: childSubrole,
                reader: reader
            ) {
            case .notBoundary:
                break
            case .unsupported:
                return .unsupported
            case .readFailed:
                return .readFailed
            case .boundary(let boundarySpeaker):
                // Action groups are emitted by ChatGPT after a completed turn.
                // Visible speaker markers, when present, remain an independent
                // contradiction check rather than the source of ownership.
                foundCompletionBoundary = true
                if let segmentSpeaker,
                   segmentSpeaker != boundarySpeaker {
                    return .unsupported
                }
                if let previousSpeaker = completedMessages.last?.speaker {
                    let expectedSpeaker: AgentTranscriptMessageEvidence.Speaker =
                        previousSpeaker == .user ? .agent : .user
                    let actualSpeaker: AgentTranscriptMessageEvidence.Speaker =
                        boundarySpeaker == .user ? .user : .agent
                    guard actualSpeaker == expectedSpeaker else {
                        return .unsupported
                    }
                } else if boundarySpeaker != .user {
                    return .unsupported
                }

                var entries: [TextEntry] = []
                for (index, segmentChild) in segmentChildren.enumerated() {
                    let entryCountBeforeChild = entries.count
                    guard collectOwnedText(
                        in: segmentChild,
                        reader: reader,
                        depth: depth + 1,
                        state: &state,
                        entries: &entries
                    ) else {
                        return .readFailed
                    }
                    if index < segmentChildren.count - 1,
                       entries.count > entryCountBeforeChild {
                        entries.append(.leafBoundary)
                    }
                }
                guard !state.encounteredUnsupportedStructure,
                      let message = transcriptMessage(
                          speaker: boundarySpeaker,
                          text: joinedText(entries)
                      ) else {
                    return .unsupported
                }
                completedMessages.append(message)
                segmentChildren.removeAll(keepingCapacity: true)
                segmentSpeaker = nil
                continue
            }

            if childRole == "AXSplitter" {
                continue
            }
            switch speakerMarker(
                in: child,
                role: childRole,
                reader: reader
            ) {
            case .notMarker:
                if !isSpeakerMarkerCandidate(
                    child,
                    role: childRole,
                    reader: reader
                ) {
                    segmentChildren.append(child)
                }
            case .marker(let markerSpeaker):
                guard segmentSpeaker == nil else {
                    return .unsupported
                }
                segmentSpeaker = markerSpeaker
            case .readFailed:
                return .readFailed
            }
        }

        guard foundCompletionBoundary else {
            return .notApplicable
        }
        state.messages.append(contentsOf: completedMessages)
        return .collected
    }

    private static func completedTurnBoundary<Reader: AXReading>(
        in element: Reader.Element,
        role: String,
        subrole: String,
        reader: Reader
    ) -> CompletedTurnBoundaryResolution {
        guard role == kAXGroupRole as String,
              subrole == "AXApplicationGroup" else {
            return .notBoundary
        }

        var resolvedSpeaker: Speaker?
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
            switch reader.stringAttributeResult(
                attribute,
                from: element,
                timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
            ) {
            case .noValue:
                continue
            case .failure:
                return .readFailed
            case .available(let value):
                guard let speaker = semanticCompletedTurnBoundary(in: value) else {
                    continue
                }
                if let resolvedSpeaker,
                   resolvedSpeaker != speaker {
                    return .unsupported
                }
                resolvedSpeaker = speaker
            }
        }
        return resolvedSpeaker.map(CompletedTurnBoundaryResolution.boundary) ??
            .notBoundary
    }

    private static func isSpeakerMarkerCandidate<Reader: AXReading>(
        _ element: Reader.Element,
        role: String,
        reader: Reader
    ) -> Bool {
        role == "AXHeading" &&
            domClasses(from: element, reader: reader).contains("sr-only")
    }

    private static func collectOwnedText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        state: inout TraversalState,
        entries: inout [TextEntry]
    ) -> Bool {
        guard depth <= ChatGPTExtractionDefaults.transcriptMaxDepth,
              state.visitedNodeCount <
                ChatGPTExtractionDefaults.transcriptNodeBudget else {
            return false
        }
        state.visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) ?? ""
        let subrole = reader.stringAttribute(
            kAXSubroleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) ?? ""
        if isComposerBoundaryElement(
            element,
            role: role,
            subrole: subrole,
            reader: reader
        ) || shouldSkipTranscriptSubtree(
            element,
            role: role,
            reader: reader
        ) {
            return true
        }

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
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return isKnownTranscriptLeafRole(role)
        case .failure:
            return false
        }
        guard children.count <=
            ChatGPTExtractionDefaults.transcriptChildrenLimit else {
            return false
        }

        // Current ChatGPT browser turns expose the authored message under a
        // stable `text-message` child while transient status and action chrome
        // remain siblings inside the turn container. Prefer that explicit
        // message-body boundary when it is present. The fallback traversal is
        // still required for Safari's older flattened turns, whose authored
        // content is not consistently wrapped by this class.
        if isTurnContentContainer(element, reader: reader) {
            let messageBodyChildren = children.filter {
                domClasses(from: $0, reader: reader).contains("text-message")
            }
            if !messageBodyChildren.isEmpty {
                for (index, child) in messageBodyChildren.enumerated() {
                    let entryCountBeforeChild = entries.count
                    guard collectOwnedText(
                        in: child,
                        reader: reader,
                        depth: depth + 1,
                        state: &state,
                        entries: &entries
                    ) else {
                        return false
                    }
                    if index < messageBodyChildren.count - 1,
                       entries.count > entryCountBeforeChild {
                        entries.append(.leafBoundary)
                    }
                }
                return true
            }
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
                timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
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
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) {
        case .available(let children):
            guard children.count <=
                ChatGPTExtractionDefaults.transcriptChildrenLimit else {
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

        for _ in 0...ChatGPTExtractionDefaults.transcriptMaxDepth {
            let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: current,
                timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
            ) ?? ""
            if let priority = transcriptRootPriority(
                current,
                role: role,
                isSuppliedRoot: reader.elementsEqual(current, root),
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
                    return .unavailable(.unsupportedStructure)
                }
                return bestCandidate.map(
                    TranscriptRootResolution.found
                ) ?? .unavailable(.sourceMissing)
            }
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
            ) else {
                return .unavailable(.readFailed)
            }
            current = parent
        }
        return .unavailable(.readFailed)
    }

    private static func transcriptRootPriority<Reader: AXReading>(
        _ element: Reader.Element,
        role: String,
        isSuppliedRoot: Bool,
        reader: Reader
    ) -> Int? {
        let subrole = reader.stringAttribute(
            kAXSubroleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) ?? ""
        let domIdentifier = reader.stringAttribute(
            "AXDOMIdentifier",
            from: element,
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) ?? ""

        if isSuppliedRoot,
           role == kAXGroupRole as String,
           subrole == "AXApplicationDialog" {
            return 5
        }
        if isSuppliedRoot,
           role == kAXGroupRole as String,
           subrole == "AXLandmarkRegion" {
            return 4
        }
        if role == kAXGroupRole as String,
           domIdentifier == "thread" {
            return 3
        }
        if role == kAXListRole as String,
           subrole == "AXCollectionList" || subrole == "AXSectionList" {
            return 2
        }
        if role == kAXGroupRole as String,
           subrole == "AXLandmarkMain" {
            return 1
        }
        return nil
    }

    private static func isComposerBoundaryElement<Reader: AXReading>(
        _ element: Reader.Element,
        role: String,
        subrole: String,
        reader: Reader
    ) -> Bool {
        if role == kAXTextAreaRole as String,
           reader.isAttributeSettable(
               kAXValueAttribute,
               from: element,
               timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
           ) == true {
            return true
        }
        return role == kAXGroupRole as String &&
            subrole == "AXLandmarkForm"
    }

    private static func shouldSkipTranscriptSubtree<Reader: AXReading>(
        _ element: Reader.Element,
        role: String,
        reader: Reader
    ) -> Bool {
        if isInteractionOnlyRole(role) {
            return true
        }
        return role == kAXGroupRole as String &&
            domClasses(from: element, reader: reader).contains("sr-only")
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
        let classes = domClasses(from: element, reader: reader)
        return classes.contains("group/turn-messages") ||
            classes.contains("agent-turn")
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
                timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
            ), !value.isEmpty else {
                continue
            }
            return value
        }
        return nil
    }

    private static func semanticSpeakerMarker(in text: String) -> Speaker? {
        let normalized = normalizedSpeakerMarkerText(text)
        if normalized.hasPrefix("chatgpt responded:") ||
            normalized.hasPrefix("chatgpt said:") {
            return .assistant
        }
        if normalized.hasPrefix("you said:") {
            return .user
        }
        return nil
    }

    private static func semanticCompletedTurnBoundary(
        in text: String
    ) -> Speaker? {
        switch normalizedSpeakerMarkerText(text) {
        case "your message actions":
            return .user
        case "response actions":
            return .assistant
        default:
            return nil
        }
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
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) {
            return classes
        }
        guard let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ChatGPTExtractionDefaults.axTranscriptTimeout
        ) else {
            return []
        }
        return classString.split {
            $0.isWhitespace || $0 == "," || $0 == "[" || $0 == "]"
        }.map(String.init)
    }
}

@_spi(Validation)
public enum ChatGPTTranscriptValidationRead: Equatable, Sendable {
    case provenEmpty
    case proven([AgentTranscriptMessageEvidence])
    case unavailable(SurfaceContextUnavailableReason)
}

@_spi(Validation)
public enum ChatGPTTranscriptValidation {
    public static func read<Reader: AXReading>(
        in root: Reader.Element?,
        composer: Reader.Element,
        reader: Reader
    ) -> ChatGPTTranscriptValidationRead {
        switch ChatGPTTranscriptExtractor.read(
            in: root,
            composer: composer,
            reader: reader
        ) {
        case .provenEmpty:
            return .provenEmpty
        case .proven(let messages):
            return .proven(messages)
        case .unavailable(let reason):
            return .unavailable(reason)
        }
    }
}
