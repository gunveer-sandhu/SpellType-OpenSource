import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public struct ClaudeChatProductAdapter {
    private let agentChatAdapter: AgentChatProductAdapter<ClaudeSurfaceProductContract>

    public init(
        promptSerializationMeasurer: any ChatPromptSerializationMeasuring
    ) {
        self.init(
            agentChatAdapter: AgentChatProductAdapter(
                policy: AgentChatContextPolicy(
                    ongoingRoleBoundary: .user,
                    contextPolicy:
                        "claudeStableTailTurnsV5",
                    promptSerializationMeasurer:
                        promptSerializationMeasurer
                )
            )
        )
    }

    public func chatContract(
        from surface: ClaudeSurfaceProductContract
    ) -> ChatProductWritingContract {
        agentChatAdapter.chatContract(from: surface)
    }

    public var contextDiagnostics: AgentChatContextPolicyDiagnostics {
        agentChatAdapter.contextDiagnostics
    }

    public func contextRuntimeDiagnosticFields(
        from surface: ClaudeSurfaceProductContract
    ) -> [String: String] {
        agentChatAdapter.contextRuntimeDiagnosticFields(
            from: surface,
            keyPrefix: "claude"
        )
    }
}

extension ClaudeSurfaceProductContract: AgentChatSurfaceProduct {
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

private extension ClaudeChatProductAdapter {
    init(agentChatAdapter: AgentChatProductAdapter<ClaudeSurfaceProductContract>) {
        self.agentChatAdapter = agentChatAdapter
    }
}
