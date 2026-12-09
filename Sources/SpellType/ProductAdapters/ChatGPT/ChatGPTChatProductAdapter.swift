import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public struct ChatGPTChatProductAdapter {
    private let agentChatAdapter: AgentChatProductAdapter<ChatGPTSurfaceProductContract>

    public init(
        promptSerializationMeasurer: any ChatPromptSerializationMeasuring
    ) {
        self.init(
            agentChatAdapter: AgentChatProductAdapter(
                policy: AgentChatContextPolicy(
                    ongoingRoleBoundary: .user,
                    contextPolicy:
                        "chatGPTStableTailTurnsV5",
                    promptSerializationMeasurer:
                        promptSerializationMeasurer
                )
            )
        )
    }

    public func chatContract(
        from surface: ChatGPTSurfaceProductContract
    ) -> ChatProductWritingContract {
        agentChatAdapter.chatContract(from: surface)
    }

    public var contextDiagnostics: AgentChatContextPolicyDiagnostics {
        agentChatAdapter.contextDiagnostics
    }

    public func contextRuntimeDiagnosticFields(
        from surface: ChatGPTSurfaceProductContract
    ) -> [String: String] {
        agentChatAdapter.contextRuntimeDiagnosticFields(
            from: surface,
            keyPrefix: "chatgpt"
        )
    }
}

extension ChatGPTSurfaceProductContract: AgentChatSurfaceProduct {
    public var agentChatSurfaceID: String { surfaceID }
    public var agentChatRevisionId: UInt64 { revisionId }
    public var agentChatDraft: String { compose.draft }
    public var agentChatContextObservation:
        AgentChatSurfaceContextObservation {
        AgentChatSurfaceContextObservation(
            readState: transcriptEvidence.readState,
            completedExchanges:
                transcriptEvidence.provenValue.map {
                    AgentChatRecentTranscriptPolicy
                        .completedExchanges(from: $0)
                } ?? []
        )
    }
}

private extension ChatGPTChatProductAdapter {
    init(agentChatAdapter: AgentChatProductAdapter<ChatGPTSurfaceProductContract>) {
        self.agentChatAdapter = agentChatAdapter
    }
}
