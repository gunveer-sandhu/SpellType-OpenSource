public enum EmailProductWritingContext: Equatable, Sendable {
    case none
    case newMessage(subject: String)
    case response(subject: String)
    case reply(subject: String)
    case forward(subject: String)

    public var subject: String {
        switch self {
        case .none:
            return ""
        case .newMessage(let subject),
             .response(let subject),
             .reply(let subject),
             .forward(let subject):
            return subject
        }
    }
}

/// One product-selected prior email message, kept structured until the shared
/// writing adapter serializes it for the model.
public struct EmailProductContextMessage: Equatable, Sendable {
    public let senderLabel: String?
    public let body: String

    public init(
        senderLabel: String? = nil,
        body: String
    ) {
        self.senderLabel = senderLabel
        self.body = body
    }
}

/// Writing-owned measurement of the exact serialized email prompt.
public struct EmailPromptSerializationMeasurement: Equatable, Sendable {
    public let serializedPromptWordCount: Int

    public init(serializedPromptWordCount: Int) {
        self.serializedPromptWordCount =
            max(0, serializedPromptWordCount)
    }
}

/// Dependency-inverted measurement boundary implemented by the shared writing
/// adapter that owns email prompt labels and separators.
public protocol EmailPromptSerializationMeasuring: Sendable {
    func serializationMeasurement(
        writingContext: EmailProductWritingContext,
        contextMessage: EmailProductContextMessage?,
        userContext: String
    ) -> EmailPromptSerializationMeasurement
}

public struct EmailProductWritingContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    /// Content-free SurfaceAdapter observation revision for the surrounding
    /// context selected by this product-writing contract.
    public let surroundingContextObservationRevision: UInt64?
    public let writingContext: EmailProductWritingContext
    public let contextMessage: EmailProductContextMessage?
    public let contextFrameID: String?
    public let maximumPromptWordCount: Int?
    public let capacityFallbackPolicy:
        ProductPromptCapacityFallbackPolicy
    public let userContext: String
    public let userDraft: String

    public var subject: String { writingContext.subject }
    public var context: String {
        contextMessage?.body ?? ""
    }

    public init(
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        writingContext: EmailProductWritingContext,
        contextMessage: EmailProductContextMessage? = nil,
        contextFrameID: String? = nil,
        maximumPromptWordCount: Int? = nil,
        capacityFallbackPolicy:
            ProductPromptCapacityFallbackPolicy =
                .preserveContextOrSkip,
        userContext: String,
        userDraft: String
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.surroundingContextObservationRevision =
            surroundingContextObservationRevision
        self.writingContext = writingContext
        self.contextMessage = contextMessage
        self.contextFrameID = contextFrameID
        self.maximumPromptWordCount =
            maximumPromptWordCount.map { max(0, $0) }
        self.capacityFallbackPolicy =
            capacityFallbackPolicy
        self.userContext = userContext
        self.userDraft = userDraft
    }
}
