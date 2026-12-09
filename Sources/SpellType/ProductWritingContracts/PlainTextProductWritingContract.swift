public struct PlainTextProductWritingContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    /// Content-free SurfaceAdapter observation revision for any surrounding
    /// context selected by this product-writing contract.
    public let surroundingContextObservationRevision: UInt64?
    public let context: String
    /// Exact product-authorized text between stable context and the live
    /// user-context suffix. WritingAdapters concatenate this value verbatim.
    public let contextBoundary: String
    public let contextFrameID: String?
    public let maximumPromptWordCount: Int?
    public let capacityFallbackPolicy:
        ProductPromptCapacityFallbackPolicy
    public let invalidatesPromptProjectionOnNewline: Bool
    public let userContext: String
    public let userDraft: String

    public init(
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        context: String = "",
        contextBoundary: String,
        contextFrameID: String? = nil,
        maximumPromptWordCount: Int? = nil,
        capacityFallbackPolicy:
            ProductPromptCapacityFallbackPolicy =
                .preserveContextOrSkip,
        invalidatesPromptProjectionOnNewline: Bool = false,
        userContext: String,
        userDraft: String
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.surroundingContextObservationRevision =
            surroundingContextObservationRevision
        self.context = context
        self.contextBoundary = contextBoundary
        self.contextFrameID = contextFrameID
        self.maximumPromptWordCount = maximumPromptWordCount
        self.capacityFallbackPolicy =
            capacityFallbackPolicy
        self.invalidatesPromptProjectionOnNewline =
            invalidatesPromptProjectionOnNewline
        self.userContext = userContext
        self.userDraft = userDraft
    }
}
