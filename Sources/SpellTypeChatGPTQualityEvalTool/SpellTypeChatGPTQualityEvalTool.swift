import ApplicationServices
import AppKit
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeProductAdapters
@_spi(Validation) import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters
import SpellTypeWritingAutocompleteContracts

@main
struct SpellTypeChatGPTQualityEvalTool {
    static func main() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let arguments = Array(CommandLine.arguments.dropFirst())
            let encodedReport: Data
            if arguments.first == "--live" {
                guard arguments.count == 2,
                      let browser = ChatGPTBrowserKind(
                          rawValue: arguments[1].lowercased()
                      ) else {
                    throw ChatGPTTranscriptReplayError.expectationFailed(
                        "usage: spelltype-chatgpt-quality-eval [--live safari|chrome]"
                    )
                }
                encodedReport = try encoder.encode(
                    ChatGPTLiveExtraction.run(browser: browser)
                )
            } else {
                guard arguments.isEmpty else {
                    throw ChatGPTTranscriptReplayError.expectationFailed(
                        "usage: spelltype-chatgpt-quality-eval [--live safari|chrome]"
                    )
                }
                let cases = try ChatGPTTranscriptReplay.run()
                encodedReport = try encoder.encode(
                    ChatGPTTranscriptReplayReport(
                        schemaVersion: 1,
                        passedCaseCount: cases.count,
                        cases: cases
                    )
                )
            }
            FileHandle.standardOutput.write(encodedReport)
            FileHandle.standardOutput.write(Data("\n".utf8))
        } catch {
            FileHandle.standardError.write(
                Data("chatgpt-quality-eval: \(error.localizedDescription)\n".utf8)
            )
            exit(1)
        }
    }
}

private struct ChatGPTLiveExtractionReport: Codable {
    let schemaVersion: Int
    let browser: String
    let browserFrontmost: Bool
    let routeAvailable: Bool
    let routeObservationCurrent: Bool
    let focusedWindowIdentity: String?
    let focusedElementIdentity: String?
    let focusedWebAreaIdentity: String?
    let selectedRouteIdentity: String?
    let selectedTabIdentity: String?
    let contractAvailable: Bool
    let transcriptEvidence: String
    let recoveredMessageCount: Int
    let recoveredMessagesContainObservedInterfaceStatus: Bool
    let promptContainsObservedInterfaceStatus: Bool
    let promptContextTurnCount: Int
    let promptCharacterCount: Int
    let promptEndsWithExactDraft: Bool
    let draftCharacterCount: Int
}

private enum ChatGPTLiveExtraction {
    @MainActor
    static func run(
        browser: ChatGPTBrowserKind
    ) throws -> ChatGPTLiveExtractionReport {
        let bundleIdentifier: String
        switch browser {
        case .safari:
            bundleIdentifier = "com.apple.Safari"
        case .chrome:
            bundleIdentifier = "com.google.Chrome"
        }
        guard let application = NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleIdentifier
        ).first(where: { !$0.isTerminated }) else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "\(browser.rawValue) is not running"
            )
        }

        let root = AXUIElementCreateApplication(application.processIdentifier)
        let routeObservation = BrowserHostObservationProvider.observe(
            processIdentifier: application.processIdentifier,
            targetBundleId: bundleIdentifier
        )
        let routeBinding = BrowserHostObservationBinding()
        routeBinding.bind(routeObservation)
        let routeAvailable: Bool
        switch routeObservation.routeEvidence {
        case .available:
            routeAvailable = true
        case .unavailable:
            routeAvailable = false
        }
        let adapter = ChatGPTBrowserSurfaceAdapter(browserKind: browser)
        guard let contracts = adapter.surfaceContracts(
            from: root,
            pageURL: "https://chatgpt.com/",
            revisionId: 1
        ) else {
            return ChatGPTLiveExtractionReport(
                schemaVersion: 3,
                browser: browser.rawValue,
                browserFrontmost:
                    NSWorkspace.shared.frontmostApplication?
                        .processIdentifier == application.processIdentifier,
                routeAvailable: routeAvailable,
                routeObservationCurrent: routeBinding.isCurrent(
                    processIdentifier: application.processIdentifier
                ),
                focusedWindowIdentity:
                    routeObservation.focusIdentity.focusedWindowIdentity,
                focusedElementIdentity:
                    routeObservation.focusIdentity.focusedElementIdentity,
                focusedWebAreaIdentity:
                    routeObservation.focusIdentity.focusedWebAreaIdentity,
                selectedRouteIdentity:
                    routeObservation.focusIdentity.selectedRouteIdentity,
                selectedTabIdentity:
                    routeObservation.focusIdentity.selectedTabIdentity,
                contractAvailable: false,
                transcriptEvidence: "unavailable",
                recoveredMessageCount: 0,
                recoveredMessagesContainObservedInterfaceStatus: false,
                promptContainsObservedInterfaceStatus: false,
                promptContextTurnCount: 0,
                promptCharacterCount: 0,
                promptEndsWithExactDraft: false,
                draftCharacterCount: 0
            )
        }

        let evidenceState: String
        let recoveredMessageCount: Int
        let recoveredMessages: [AgentTranscriptMessageEvidence]
        switch contracts.product.transcriptEvidence {
        case .notRead:
            evidenceState = "notRead"
            recoveredMessageCount = 0
            recoveredMessages = []
        case .provenEmpty:
            evidenceState = "provenEmpty"
            recoveredMessageCount = 0
            recoveredMessages = []
        case .proven(let messages, _):
            evidenceState = "proven"
            recoveredMessageCount = messages.count
            recoveredMessages = messages
        case .partial(let messages, _, _):
            evidenceState = "partial"
            recoveredMessageCount = messages.count
            recoveredMessages = messages
        case .unavailable(let unavailability):
            evidenceState = "unavailable:\(String(describing: unavailability.reason))"
            recoveredMessageCount = 0
            recoveredMessages = []
        }
        let writingAdapter = ChatWritingAdapter()
        let productContract = ChatGPTChatProductAdapter(
            promptSerializationMeasurer: writingAdapter
        ).chatContract(from: contracts.product)
        let writingContract = writingAdapter.autocompleteContract(
            from: productContract
        )
        let observedInterfaceStatus = "Worked for 14s"
        let exactDraftSuffix = writingContract.prompt.utf8.suffix(
            writingContract.promptUserDraft.utf8.count
        )
        return ChatGPTLiveExtractionReport(
            schemaVersion: 3,
            browser: browser.rawValue,
            browserFrontmost:
                NSWorkspace.shared.frontmostApplication?
                    .processIdentifier == application.processIdentifier,
            routeAvailable: routeAvailable,
            routeObservationCurrent: routeBinding.isCurrent(
                processIdentifier: application.processIdentifier
            ),
            focusedWindowIdentity:
                routeObservation.focusIdentity.focusedWindowIdentity,
            focusedElementIdentity:
                routeObservation.focusIdentity.focusedElementIdentity,
            focusedWebAreaIdentity:
                routeObservation.focusIdentity.focusedWebAreaIdentity,
            selectedRouteIdentity:
                routeObservation.focusIdentity.selectedRouteIdentity,
            selectedTabIdentity:
                routeObservation.focusIdentity.selectedTabIdentity,
            contractAvailable: true,
            transcriptEvidence: evidenceState,
            recoveredMessageCount: recoveredMessageCount,
            recoveredMessagesContainObservedInterfaceStatus:
                recoveredMessages.contains {
                    $0.text.contains(observedInterfaceStatus)
                },
            promptContainsObservedInterfaceStatus:
                writingContract.prompt.contains(observedInterfaceStatus),
            promptContextTurnCount: productContract.contextTurns.count,
            promptCharacterCount: writingContract.prompt.count,
            promptEndsWithExactDraft: exactDraftSuffix.elementsEqual(
                writingContract.promptUserDraft.utf8
            ),
            draftCharacterCount: contracts.product.compose.draft.count
        )
    }
}

private struct ChatGPTTranscriptReplayReport: Codable {
    let schemaVersion: Int
    let passedCaseCount: Int
    let cases: [ChatGPTTranscriptReplayCaseReport]
}

private struct ChatGPTTranscriptReplayCaseReport: Codable {
    let id: String
    let outcome: String
    let recoveredMessageCount: Int
}

private enum ChatGPTTranscriptReplayError: LocalizedError {
    case expectationFailed(String)

    var errorDescription: String? {
        switch self {
        case .expectationFailed(let message):
            return message
        }
    }
}

private enum ChatGPTTranscriptReplay {
    private static let expectedMessages = [
        AgentTranscriptMessageEvidence(
            speaker: .user,
            text: "Describe the garden in two short paragraphs."
        ),
        AgentTranscriptMessageEvidence(
            speaker: .agent,
            text: "The garden is quiet after sunrise. Bees move between the flowers."
        ),
        AgentTranscriptMessageEvidence(
            speaker: .user,
            text: "Continue with one calm sentence about sunlight."
        ),
        AgentTranscriptMessageEvidence(
            speaker: .agent,
            text: "Sunlight gently warms the leaves each morning."
        ),
    ]

    static func run() throws -> [ChatGPTTranscriptReplayCaseReport] {
        var reports: [ChatGPTTranscriptReplayCaseReport] = []

        let valid = ChatGPTTranscriptFixture.make(.validWithUnfinishedTail)
        let validRead = read(valid)
        guard validRead == .proven(expectedMessages) else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "flattened-completed-turns: expected four completed messages, got \(describe(validRead))"
            )
        }
        reports.append(ChatGPTTranscriptReplayCaseReport(
            id: "flattened-completed-turns",
            outcome: "proven",
            recoveredMessageCount: expectedMessages.count
        ))

        let statusChrome = ChatGPTTranscriptFixture.make(
            .ownedTurnsWithInterfaceStatus
        )
        let statusChromeRead = read(statusChrome)
        let statusChromeMessages = [
            AgentTranscriptMessageEvidence(
                speaker: .user,
                text: "Write one calm sentence about rain."
            ),
            AgentTranscriptMessageEvidence(
                speaker: .agent,
                text: "Rain nourishes every garden."
            ),
        ]
        guard statusChromeRead == .proven(statusChromeMessages) else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "owned-turn-interface-status: expected only authored message bodies, got \(describe(statusChromeRead))"
            )
        }
        reports.append(ChatGPTTranscriptReplayCaseReport(
            id: "owned-turn-interface-status",
            outcome: "provenWithoutInterfaceStatus",
            recoveredMessageCount: statusChromeMessages.count
        ))

        let writingAdapter = ChatWritingAdapter()
        let productContract = ChatGPTChatProductAdapter(
            promptSerializationMeasurer: writingAdapter
        ).chatContract(
            from: ChatGPTSurfaceProductContract(
                surfaceID: "chatgpt-quality-eval",
                revisionId: 1,
                compose: ChatGPTComposeSnapshot(
                    draft: "Make it shorter"
                ),
                transcriptEvidence: .proven(
                    statusChromeMessages,
                    proof: SurfaceContextReadProof(
                        continuityProof: nil
                    )
                )
            )
        )
        let writingContract = writingAdapter.autocompleteContract(
            from: productContract
        )
        let expectedPrompt = """
        User: Write one calm sentence about rain.
        Assistant: Rain nourishes every garden.

        User: Make it shorter
        """
        guard writingContract.prompt == expectedPrompt,
              !writingContract.prompt.contains("Worked for 14s") else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "clean-production-prompt: unexpected serialized context: \(writingContract.prompt.debugDescription)"
            )
        }
        reports.append(ChatGPTTranscriptReplayCaseReport(
            id: "clean-production-prompt",
            outcome: "exactProductionSerializationWithoutInterfaceStatus",
            recoveredMessageCount: statusChromeMessages.count
        ))

        let routedDesktop = ChatGPTTranscriptFixture.make(
            .routedDesktopWithOutsideBoundaryPoison
        )
        let routedDesktopRoute = OpenAIDesktopSurfaceRouter.route(
            forFocusedEditable: routedDesktop.composer,
            reader: routedDesktop.reader
        )
        let routedDesktopBoundary =
            OpenAIDesktopSurfaceRouter.focusedChatTranscriptBoundary(
                from: routedDesktop.composer,
                reader: routedDesktop.reader
            )
        guard routedDesktopRoute == .chatGPT,
              routedDesktopBoundary == routedDesktop.root else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "routed-desktop-inner-main-boundary: expected ChatGPT with the inner Main boundary, got route=\(String(describing: routedDesktopRoute)) boundary=\(String(describing: routedDesktopBoundary))"
            )
        }
        let routedDesktopRead = ChatGPTTranscriptValidation.read(
            in: routedDesktopBoundary,
            composer: routedDesktop.composer,
            reader: routedDesktop.reader
        )
        guard case .proven(let routedDesktopMessages) = routedDesktopRead,
              routedDesktopMessages == expectedMessages,
              let routedDesktopDraft = routedDesktop.reader.stringAttribute(
                  kAXValueAttribute,
                  from: routedDesktop.composer,
                  timeout: 0.03
              ) else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "routed-desktop-inner-main-boundary: expected four in-boundary messages, got \(describe(routedDesktopRead))"
            )
        }
        let routedDesktopProductContract = ChatGPTChatProductAdapter(
            promptSerializationMeasurer: writingAdapter
        ).chatContract(
            from: ChatGPTSurfaceProductContract(
                surfaceID: "chatgpt-quality-eval-routed-desktop",
                revisionId: 1,
                compose: ChatGPTComposeSnapshot(
                    draft: routedDesktopDraft
                ),
                transcriptEvidence: .proven(
                    routedDesktopMessages,
                    proof: SurfaceContextReadProof(
                        continuityProof: nil
                    )
                )
            )
        )
        let routedDesktopWritingContract =
            writingAdapter.autocompleteContract(
                from: routedDesktopProductContract
            )
        let expectedRoutedDesktopPrompt = """
        User: Continue with one calm sentence about sunlight.
        Assistant: Sunlight gently warms the leaves each morning.

        User: The next launch update should
        """
        guard routedDesktopWritingContract.prompt ==
                  expectedRoutedDesktopPrompt,
              !routedDesktopWritingContract.prompt.contains(
                  ChatGPTTranscriptFixture.outsideBoundaryPoisonUserText
              ),
              !routedDesktopWritingContract.prompt.contains(
                  ChatGPTTranscriptFixture.outsideBoundaryPoisonAssistantText
              ) else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "routed-desktop-inner-main-boundary: context crossed the routed Main boundary: \(routedDesktopWritingContract.prompt.debugDescription)"
            )
        }
        reports.append(ChatGPTTranscriptReplayCaseReport(
            id: "routed-desktop-inner-main-boundary",
            outcome: "chatGPTWithoutCrossBoundaryContext",
            recoveredMessageCount: routedDesktopMessages.count
        ))

        let contradiction = ChatGPTTranscriptFixture.make(.contradictoryMarker)
        let contradictionRead = read(contradiction)
        guard contradictionRead == .unavailable(.unsupportedStructure) else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "contradictory-marker: expected unsupportedStructure, got \(describe(contradictionRead))"
            )
        }
        reports.append(ChatGPTTranscriptReplayCaseReport(
            id: "contradictory-marker",
            outcome: "unsupportedStructure",
            recoveredMessageCount: 0
        ))

        let assistantFirst = ChatGPTTranscriptFixture.make(.assistantFirst)
        let assistantFirstRead = read(assistantFirst)
        guard assistantFirstRead == .unavailable(.unsupportedStructure) else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "assistant-first: expected unsupportedStructure, got \(describe(assistantFirstRead))"
            )
        }
        reports.append(ChatGPTTranscriptReplayCaseReport(
            id: "assistant-first",
            outcome: "unsupportedStructure",
            recoveredMessageCount: 0
        ))

        let missingProof = ChatGPTTranscriptFixture.make(.multipleMarkersWithoutActions)
        let missingProofRead = read(missingProof)
        guard missingProofRead == .unavailable(.unsupportedStructure) else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "multiple-markers-without-actions: expected unsupportedStructure, got \(describe(missingProofRead))"
            )
        }
        reports.append(ChatGPTTranscriptReplayCaseReport(
            id: "multiple-markers-without-actions",
            outcome: "unsupportedStructure",
            recoveredMessageCount: 0
        ))

        let baseSurfaceID = surfaceID(
            domClasses: ["ProseMirror"]
        )
        let focusedSurfaceID = surfaceID(
            domClasses: [
                "ProseMirror",
                "ProseMirror-focused",
            ]
        )
        let semanticallyChangedSurfaceID = surfaceID(
            domClasses: [
                "ProseMirror",
                "composer-v2",
            ]
        )
        guard baseSurfaceID == focusedSurfaceID,
              baseSurfaceID != semanticallyChangedSurfaceID else {
            throw ChatGPTTranscriptReplayError.expectationFailed(
                "transient-focused-class-identity: focus-only class changed surface identity"
            )
        }
        reports.append(ChatGPTTranscriptReplayCaseReport(
            id: "transient-focused-class-identity",
            outcome: "stableAcrossFocusClass",
            recoveredMessageCount: 0
        ))

        return reports
    }

    private static func surfaceID(
        domClasses: [String]
    ) -> String {
        ChatGPTSurfaceIdentity.surfaceID(
            role: kAXTextAreaRole as String,
            subrole: "",
            description: "Chat with ChatGPT",
            title: "",
            placeholder: "",
            identifier: "",
            help: "",
            windowTitle: "Rain nourishes gardens",
            domClasses: domClasses
        )
    }

    private static func read(
        _ fixture: ChatGPTTranscriptFixture
    ) -> ChatGPTTranscriptValidationRead {
        ChatGPTTranscriptValidation.read(
            in: fixture.root,
            composer: fixture.composer,
            reader: fixture.reader
        )
    }

    private static func describe(
        _ read: ChatGPTTranscriptValidationRead
    ) -> String {
        switch read {
        case .provenEmpty:
            return "provenEmpty"
        case .proven(let messages):
            return "proven(\(messages.count))"
        case .unavailable(let reason):
            return "unavailable(\(String(describing: reason)))"
        }
    }
}

private struct ChatGPTTranscriptFixture {
    static let outsideBoundaryPoisonUserText =
        "POISON: This user turn belongs to another surface."
    static let outsideBoundaryPoisonAssistantText =
        "POISON: This assistant turn must never enter the prompt."

    enum Kind: Equatable {
        case validWithUnfinishedTail
        case ownedTurnsWithInterfaceStatus
        case routedDesktopWithOutsideBoundaryPoison
        case contradictoryMarker
        case assistantFirst
        case multipleMarkersWithoutActions
    }

    let root: String
    let composer: String
    let reader: ChatGPTTranscriptProbeReader

    static func make(_ kind: Kind) -> ChatGPTTranscriptFixture {
        var nodes: [ChatGPTTranscriptProbeNode] = []
        let children: [String]
        switch kind {
        case .validWithUnfinishedTail:
            children = validTurnNodes(
                nodes: &nodes,
                contradictoryMarker: false
            )
        case .routedDesktopWithOutsideBoundaryPoison:
            children = validTurnNodes(
                nodes: &nodes,
                contradictoryMarker: false
            )
        case .ownedTurnsWithInterfaceStatus:
            children = ownedTurnNodesWithInterfaceStatus(nodes: &nodes)
        case .contradictoryMarker:
            children = validTurnNodes(
                nodes: &nodes,
                contradictoryMarker: true
            )
        case .assistantFirst:
            nodes.append(contentsOf: [
                marker("assistant-first-marker", "ChatGPT said:"),
                textGroup(
                    "assistant-first-content",
                    "An unowned assistant response."
                ),
                actionGroup(
                    "assistant-first-actions",
                    "Response actions"
                ),
            ])
            children = nodes.map(\.id)
        case .multipleMarkersWithoutActions:
            nodes.append(contentsOf: [
                marker("unclosed-user-marker", "You said:"),
                textGroup("unclosed-user-content", "First message."),
                marker("unclosed-assistant-marker", "ChatGPT said:"),
                textGroup("unclosed-assistant-content", "Second message."),
            ])
            children = nodes.map(\.id)
        }

        nodes.append(ChatGPTTranscriptProbeNode(
            id: "composer",
            role: kAXTextAreaRole as String,
            value: "The next launch update should",
            domClasses: ["ProseMirror"],
            settableAttributes: [kAXValueAttribute]
        ))
        nodes.append(ChatGPTTranscriptProbeNode(
            id: "composer-form",
            role: kAXGroupRole as String,
            subrole: "AXLandmarkForm",
            children: ["composer"]
        ))
        nodes.append(ChatGPTTranscriptProbeNode(
            id: "contents",
            role: "AXUnknown",
            domClasses: ["contents"],
            children: children + ["composer-form"]
        ))
        nodes.append(ChatGPTTranscriptProbeNode(
            id: "main",
            role: kAXGroupRole as String,
            subrole: "AXLandmarkMain",
            children: ["contents"]
        ))
        if kind == .routedDesktopWithOutsideBoundaryPoison {
            let poisonChildren = outsideBoundaryPoisonTurnNodes(
                nodes: &nodes
            )
            nodes.append(ChatGPTTranscriptProbeNode(
                id: "application-shell",
                role: kAXGroupRole as String,
                children: ["main"] + poisonChildren
            ))
        }
        return ChatGPTTranscriptFixture(
            root: "main",
            composer: "composer",
            reader: ChatGPTTranscriptProbeReader(nodes: nodes)
        )
    }

    private static func validTurnNodes(
        nodes: inout [ChatGPTTranscriptProbeNode],
        contradictoryMarker: Bool
    ) -> [String] {
        nodes.append(contentsOf: [
            ChatGPTTranscriptProbeNode(
                id: "timestamp",
                role: "AXSplitter",
                value: "Today"
            ),
            emptyMarker("user-empty-marker"),
            textGroup(
                "user-one-content",
                "Describe the garden in two short paragraphs."
            ),
            actionGroup("user-one-actions", "Your message actions"),
            emptyMarker("assistant-empty-marker"),
            textGroup(
                "assistant-one-content",
                "The garden is quiet after sunrise.",
                "Bees move between the flowers."
            ),
            actionGroup("assistant-one-actions", "Response actions"),
            marker("user-two-marker", "You said:"),
            textGroup(
                "user-two-content",
                "Continue with one calm sentence about sunlight."
            ),
            actionGroup("user-two-actions", "Your message actions"),
            marker(
                "assistant-two-marker",
                contradictoryMarker ? "You said:" : "ChatGPT said:"
            ),
            textGroup(
                "assistant-two-content",
                "Sunlight gently warms the leaves each morning."
            ),
            actionGroup("assistant-two-actions", "Response actions"),
            marker("unfinished-assistant-marker", "ChatGPT said:"),
            textGroup(
                "unfinished-assistant-content",
                "This response is still streaming and must not be reused."
            ),
        ])
        return nodes.map(\.id)
    }

    private static func ownedTurnNodesWithInterfaceStatus(
        nodes: inout [ChatGPTTranscriptProbeNode]
    ) -> [String] {
        nodes.append(contentsOf: [
            marker("owned-user-marker", "You said:"),
            ChatGPTTranscriptProbeNode(
                id: "owned-user-body-leaf",
                role: kAXStaticTextRole as String,
                value: "Write one calm sentence about rain."
            ),
            ChatGPTTranscriptProbeNode(
                id: "owned-user-body",
                role: kAXGroupRole as String,
                domClasses: ["text-message"],
                children: ["owned-user-body-leaf"]
            ),
            ChatGPTTranscriptProbeNode(
                id: "owned-user-content",
                role: kAXGroupRole as String,
                domClasses: ["group/turn-messages"],
                children: ["owned-user-body"]
            ),
            ChatGPTTranscriptProbeNode(
                id: "owned-user-turn",
                role: kAXGroupRole as String,
                children: ["owned-user-marker", "owned-user-content"]
            ),
            marker("owned-assistant-marker", "ChatGPT said:"),
            ChatGPTTranscriptProbeNode(
                id: "owned-assistant-status-leaf",
                role: kAXStaticTextRole as String,
                value: "Worked for 14s"
            ),
            ChatGPTTranscriptProbeNode(
                id: "owned-assistant-status",
                role: kAXGroupRole as String,
                domClasses: ["fKQ0lq_Layout"],
                children: ["owned-assistant-status-leaf"]
            ),
            ChatGPTTranscriptProbeNode(
                id: "owned-assistant-body-leaf",
                role: kAXStaticTextRole as String,
                value: "Rain nourishes every garden."
            ),
            ChatGPTTranscriptProbeNode(
                id: "owned-assistant-body",
                role: kAXGroupRole as String,
                domClasses: ["text-message"],
                children: ["owned-assistant-body-leaf"]
            ),
            ChatGPTTranscriptProbeNode(
                id: "owned-assistant-actions",
                role: kAXGroupRole as String,
                subrole: "AXApplicationGroup",
                title: "Response actions",
                description: "Response actions"
            ),
            ChatGPTTranscriptProbeNode(
                id: "owned-assistant-content",
                role: kAXGroupRole as String,
                domClasses: ["group/turn-messages", "agent-turn"],
                children: [
                    "owned-assistant-status",
                    "owned-assistant-body",
                    "owned-assistant-actions",
                ]
            ),
            ChatGPTTranscriptProbeNode(
                id: "owned-assistant-turn",
                role: kAXGroupRole as String,
                children: [
                    "owned-assistant-marker",
                    "owned-assistant-content",
                ]
            ),
        ])
        return ["owned-user-turn", "owned-assistant-turn"]
    }

    private static func outsideBoundaryPoisonTurnNodes(
        nodes: inout [ChatGPTTranscriptProbeNode]
    ) -> [String] {
        nodes.append(contentsOf: [
            marker("poison-user-marker", "You said:"),
            textGroup(
                "poison-user-content",
                outsideBoundaryPoisonUserText
            ),
            ChatGPTTranscriptProbeNode(
                id: "poison-user-turn",
                role: kAXGroupRole as String,
                children: [
                    "poison-user-marker",
                    "poison-user-content",
                ]
            ),
            marker("poison-assistant-marker", "ChatGPT said:"),
            textGroup(
                "poison-assistant-content",
                outsideBoundaryPoisonAssistantText
            ),
            ChatGPTTranscriptProbeNode(
                id: "poison-assistant-turn",
                role: kAXGroupRole as String,
                children: [
                    "poison-assistant-marker",
                    "poison-assistant-content",
                ]
            ),
        ])
        return ["poison-user-turn", "poison-assistant-turn"]
    }

    private static func emptyMarker(
        _ id: String
    ) -> ChatGPTTranscriptProbeNode {
        ChatGPTTranscriptProbeNode(
            id: id,
            role: "AXHeading",
            domClasses: ["sr-only"]
        )
    }

    private static func marker(
        _ id: String,
        _ value: String
    ) -> ChatGPTTranscriptProbeNode {
        ChatGPTTranscriptProbeNode(
            id: id,
            role: "AXHeading",
            value: value,
            domClasses: ["sr-only"]
        )
    }

    private static func textGroup(
        _ id: String,
        _ values: String...
    ) -> ChatGPTTranscriptProbeNode {
        let leafIDs = values.indices.map { "\(id)-leaf-\($0)" }
        return ChatGPTTranscriptProbeNode(
            id: id,
            role: kAXGroupRole as String,
            children: leafIDs,
            additionalNodes: zip(leafIDs, values).map { leafID, value in
                ChatGPTTranscriptProbeNode(
                    id: leafID,
                    role: kAXStaticTextRole as String,
                    value: value
                )
            }
        )
    }

    private static func actionGroup(
        _ id: String,
        _ semantic: String
    ) -> ChatGPTTranscriptProbeNode {
        ChatGPTTranscriptProbeNode(
            id: id,
            role: kAXGroupRole as String,
            subrole: "AXApplicationGroup",
            title: semantic,
            description: semantic
        )
    }
}

private struct ChatGPTTranscriptProbeNode {
    let id: String
    let role: String
    let subrole: String
    let value: String
    let title: String
    let description: String
    let domClasses: [String]
    let children: [String]
    let settableAttributes: Set<String>
    let additionalNodes: [ChatGPTTranscriptProbeNode]

    init(
        id: String,
        role: String,
        subrole: String = "",
        value: String = "",
        title: String = "",
        description: String = "",
        domClasses: [String] = [],
        children: [String] = [],
        settableAttributes: Set<String> = [],
        additionalNodes: [ChatGPTTranscriptProbeNode] = []
    ) {
        self.id = id
        self.role = role
        self.subrole = subrole
        self.value = value
        self.title = title
        self.description = description
        self.domClasses = domClasses
        self.children = children
        self.settableAttributes = settableAttributes
        self.additionalNodes = additionalNodes
    }
}

private struct ChatGPTTranscriptProbeReader: AXReading {
    typealias Element = String

    private let nodes: [String: ChatGPTTranscriptProbeNode]
    private let parents: [String: String]

    init(nodes rootNodes: [ChatGPTTranscriptProbeNode]) {
        let flattenedNodes = rootNodes.flatMap { [$0] + $0.additionalNodes }
        self.nodes = Dictionary(
            uniqueKeysWithValues: flattenedNodes.map { ($0.id, $0) }
        )
        var derivedParents: [String: String] = [:]
        for node in flattenedNodes {
            for child in node.children {
                derivedParents[child] = node.id
            }
        }
        self.parents = derivedParents
    }

    func children(of element: String, timeout: Float) -> [String]? {
        nodes[element]?.children
    }

    func elementAttribute(
        _ attribute: String,
        from element: String,
        timeout: Float
    ) -> String? {
        attribute == kAXParentAttribute ? parents[element] : nil
    }

    func stringAttribute(
        _ attribute: String,
        from element: String,
        timeout: Float
    ) -> String? {
        guard let node = nodes[element] else {
            return nil
        }
        let value: String
        switch attribute {
        case kAXRoleAttribute:
            value = node.role
        case kAXSubroleAttribute:
            value = node.subrole
        case kAXValueAttribute:
            value = node.value
        case kAXTitleAttribute:
            value = node.title
        case kAXDescriptionAttribute:
            value = node.description
        default:
            return nil
        }
        return value.isEmpty ? nil : value
    }

    func stringListAttribute(
        _ attribute: String,
        from element: String,
        timeout: Float
    ) -> [String]? {
        guard attribute == "AXDOMClassList",
              let classes = nodes[element]?.domClasses,
              !classes.isEmpty else {
            return nil
        }
        return classes
    }

    func intAttribute(
        _ attribute: String,
        from element: String,
        timeout: Float
    ) -> Int? { nil }

    func boolAttribute(
        _ attribute: String,
        from element: String,
        timeout: Float
    ) -> Bool? { nil }

    func isAttributeSettable(
        _ attribute: String,
        from element: String,
        timeout: Float
    ) -> Bool? {
        nodes[element]?.settableAttributes.contains(attribute)
    }

    func stableIdentity(of element: String) -> String? { element }

    func elementsEqual(_ lhs: String, _ rhs: String) -> Bool { lhs == rhs }

    func frame(of element: String, timeout: Float) -> CGRect? { nil }

    func textRangeAttribute(
        _ attribute: String,
        from element: String,
        timeout: Float
    ) -> CFRange? { nil }

    func rangeForLine(
        _ line: Int,
        from element: String,
        timeout: Float
    ) -> CFRange? { nil }

    func selectedTextMarkerRangeBounds(
        from element: String,
        timeout: Float
    ) -> CGRect? { nil }

    func boundsForTextRange(
        _ range: CFRange,
        from element: String,
        timeout: Float
    ) -> CGRect? { nil }

    func stringForTextRange(
        _ range: CFRange,
        from element: String,
        timeout: Float
    ) -> String? { nil }

    func attributedString(
        for range: CFRange,
        from element: String,
        timeout: Float
    ) -> NSAttributedString? { nil }

    func fontDictionary(
        from element: String,
        timeout: Float
    ) -> NSDictionary? { nil }
}
