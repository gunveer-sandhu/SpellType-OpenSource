import Foundation

/// A product-owned conversational role.
///
/// Agent-chat products use the typed `user` and `assistant` cases. `custom`
/// keeps other chat products, such as selected-text annotation flows, inside
/// the same structured prompt boundary without teaching the writing adapter
/// product-specific labels.
public enum ChatProductParticipantRole: Equatable, Sendable {
    case user
    case assistant
    case custom(String)

    public var promptLabel: String {
        switch self {
        case .user:
            return "User"
        case .assistant:
            return "Assistant"
        case .custom(let label):
            return label
        }
    }

    public init?(promptLabel: String?) {
        guard let promptLabel else { return nil }
        let normalized = promptLabel.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !normalized.isEmpty else { return nil }
        switch normalized.lowercased() {
        case "user":
            self = .user
        case "assistant":
            self = .assistant
        default:
            self = .custom(normalized)
        }
    }
}

/// One product-selected conversational turn, kept structured until the shared
/// writing adapter serializes it for the model.
public struct ChatProductContextTurn: Equatable, Sendable {
    public let role: ChatProductParticipantRole?
    public let text: String

    public var speakerLabel: String? {
        role?.promptLabel
    }

    public init(
        role: ChatProductParticipantRole?,
        text: String
    ) {
        self.role = role
        self.text = text
    }

    /// Compatibility initializer for chat products with product-specific
    /// labels. Agent-chat code should construct typed roles directly.
    public init(
        speakerLabel: String? = nil,
        text: String
    ) {
        self.role = ChatProductParticipantRole(
            promptLabel: speakerLabel
        )
        self.text = text
    }
}

/// Writing-owned facts about the exact prompt serialization of structured chat
/// context.
///
/// Product adapters use these facts to enforce their semantic context budgets
/// without reconstructing the writing adapter's separators or label syntax.
public struct ChatPromptSerializationMeasurement: Equatable, Sendable {
    public let serializedContextCharacterCount: Int
    public let serializedContextWordCount: Int
    public let serializedPromptCharacterCount: Int
    public let serializedPromptWordCount: Int

    public init(
        serializedContextCharacterCount: Int,
        serializedContextWordCount: Int,
        serializedPromptCharacterCount: Int,
        serializedPromptWordCount: Int
    ) {
        self.serializedContextCharacterCount =
            max(0, serializedContextCharacterCount)
        self.serializedContextWordCount =
            max(0, serializedContextWordCount)
        self.serializedPromptCharacterCount =
            max(0, serializedPromptCharacterCount)
        self.serializedPromptWordCount =
            max(0, serializedPromptWordCount)
    }
}

/// Dependency-inverted measurement boundary implemented by the shared writing
/// adapter that owns prompt serialization.
public protocol ChatPromptSerializationMeasuring: Sendable {
    func serializationMeasurement(
        contextTurns: [ChatProductContextTurn],
        ongoingRoleBoundary: ChatProductParticipantRole?,
        userContext: String
    ) -> ChatPromptSerializationMeasurement
}

public extension ChatPromptSerializationMeasuring {
    /// Compatibility bridge for product-specific prompt labels.
    func serializationMeasurement(
        contextTurns: [ChatProductContextTurn],
        ongoingUserSpeakerLabel: String?,
        userContext: String
    ) -> ChatPromptSerializationMeasurement {
        serializationMeasurement(
            contextTurns: contextTurns,
            ongoingRoleBoundary: ChatProductParticipantRole(
                promptLabel: ongoingUserSpeakerLabel
            ),
            userContext: userContext
        )
    }
}

/// Product-owned policy for the exact live-draft suffix exposed to the model.
///
/// `maximumPromptWordCount` is the hard ceiling for the complete serialized
/// prompt. `headroomWordCount` controls how much capacity is restored when a
/// growing draft crosses that ceiling. A value of zero preserves the legacy
/// one-word-at-a-time tail window. Writing mechanically caps effective
/// headroom when stable context leaves less draft capacity.
///
/// The policy is declarative. Product adapters select the values; writing owns
/// prompt serialization and applies the corresponding complete-word projection.
public struct ProductPromptTailWindowPolicy: Equatable, Sendable {
    public let maximumPromptWordCount: Int
    public let headroomWordCount: Int

    public init(
        maximumPromptWordCount: Int,
        headroomWordCount: Int = 0
    ) {
        let maximumPromptWordCount = max(0, maximumPromptWordCount)
        self.maximumPromptWordCount = maximumPromptWordCount
        self.headroomWordCount = min(
            max(0, headroomWordCount),
            maximumPromptWordCount
        )
    }
}

public struct ChatProductWritingContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    /// Content-free SurfaceAdapter observation revision for the surrounding
    /// context selected by this product-writing contract.
    public let surroundingContextObservationRevision: UInt64?
    public let contextTurns: [ChatProductContextTurn]
    public let contextFrameID: String?
    public let promptTailWindowPolicy:
        ProductPromptTailWindowPolicy?
    public var maximumPromptWordCount: Int? {
        promptTailWindowPolicy?.maximumPromptWordCount
    }
    public let promptContextCharacterLimit: Int?
    public let promptContextLineLimit: Int?
    public let capacityFallbackPolicy:
        ProductPromptCapacityFallbackPolicy
    /// Product-selected role boundary for the live continuation.
    ///
    /// The writing adapter applies this only when contextual turns are present,
    /// so a context-free new task remains a raw causal-language-model prefix.
    public let ongoingRoleBoundary: ChatProductParticipantRole?
    public var ongoingUserSpeakerLabel: String? {
        ongoingRoleBoundary?.promptLabel
    }
    public let userContext: String
    public let userDraft: String

    /// Plain context content retained for diagnostics and compatibility.
    ///
    /// Prompt serialization, including speaker labels, belongs to
    /// `ChatWritingAdapter` and must not be reconstructed from this property.
    public var context: String {
        contextTurns.map(\.text).joined(separator: "\n")
    }

    public init(
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        contextTurns: [ChatProductContextTurn],
        contextFrameID: String? = nil,
        maximumPromptWordCount: Int? = nil,
        promptContextCharacterLimit: Int? = nil,
        promptContextLineLimit: Int? = nil,
        capacityFallbackPolicy:
            ProductPromptCapacityFallbackPolicy =
                .preserveContextOrSkip,
        ongoingRoleBoundary: ChatProductParticipantRole? = nil,
        ongoingUserSpeakerLabel: String? = nil,
        userContext: String,
        userDraft: String
    ) {
        self.init(
            surfaceID: surfaceID,
            revisionId: revisionId,
            surroundingContextObservationRevision:
                surroundingContextObservationRevision,
            contextTurns: contextTurns,
            contextFrameID: contextFrameID,
            promptTailWindowPolicy:
                maximumPromptWordCount.map {
                    ProductPromptTailWindowPolicy(
                        maximumPromptWordCount: $0
                    )
                },
            promptContextCharacterLimit:
                promptContextCharacterLimit,
            promptContextLineLimit: promptContextLineLimit,
            capacityFallbackPolicy: capacityFallbackPolicy,
            ongoingRoleBoundary: ongoingRoleBoundary,
            ongoingUserSpeakerLabel: ongoingUserSpeakerLabel,
            userContext: userContext,
            userDraft: userDraft
        )
    }

    public init(
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        contextTurns: [ChatProductContextTurn],
        contextFrameID: String? = nil,
        promptTailWindowPolicy:
            ProductPromptTailWindowPolicy?,
        promptContextCharacterLimit: Int? = nil,
        promptContextLineLimit: Int? = nil,
        capacityFallbackPolicy:
            ProductPromptCapacityFallbackPolicy =
                .preserveContextOrSkip,
        ongoingRoleBoundary: ChatProductParticipantRole? = nil,
        ongoingUserSpeakerLabel: String? = nil,
        userContext: String,
        userDraft: String
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.surroundingContextObservationRevision =
            surroundingContextObservationRevision
        self.contextTurns = contextTurns
        self.contextFrameID = contextFrameID
        self.promptTailWindowPolicy =
            promptTailWindowPolicy
        self.promptContextCharacterLimit = promptContextCharacterLimit
        self.promptContextLineLimit = promptContextLineLimit
        self.capacityFallbackPolicy =
            capacityFallbackPolicy
        self.ongoingRoleBoundary =
            ongoingRoleBoundary ??
            ChatProductParticipantRole(
                promptLabel: ongoingUserSpeakerLabel
            )
        self.userContext = userContext
        self.userDraft = userDraft
    }

}
