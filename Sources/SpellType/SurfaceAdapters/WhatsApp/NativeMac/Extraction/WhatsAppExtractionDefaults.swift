enum WhatsAppExtractionDefaults {
    static let focusPathMaxDepth = 10
    static let focusChildrenLimit = 48
    static let fallbackMaxDepth = 14
    static let fallbackChildrenLimit = 64
    static let fallbackNodeBudget = 700

    static let axTraversalTimeout: Float = 0.02
    static let axSurfaceReadTimeout: Float = 0.05
    static let axGeometryTimeout: Float = 0.05
    static let axWindowTimeout: Float = 0.05

    static let messageTableContainerMaxDepth = 20
    /// Bounds the host-controlled tree search before the message table has
    /// been identified.
    static let messageTableContainerNodeBudget = 1_024
    static let messageTableContainerChildrenLimit = 256
    static let messageBubbleCollectionMaxDepth = 8
    /// Surface-owned mechanical read capacity. ProductAdapters still decide
    /// which of these newest host facts are useful for the writing prompt.
    static let messageContextNodeBudget = 1_024
    static let messageContextMessageCapacity = 64
}
