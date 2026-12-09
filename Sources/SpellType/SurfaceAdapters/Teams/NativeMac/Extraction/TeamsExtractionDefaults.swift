enum TeamsExtractionDefaults {
    static let focusPathMaxDepth = 10
    static let focusChildrenLimit = 48
    static let fallbackMaxDepth = 14
    static let fallbackChildrenLimit = 64
    static let fallbackNodeBudget = 700

    static let axTraversalTimeout: Float = 0.02
    static let axSurfaceReadTimeout: Float = 0.05
    static let axGeometryTimeout: Float = 0.05
    static let axWindowTimeout: Float = 0.05

    static let quoteReplyCaretToleranceUTF16 = 4
    static let contextContainerMaxDepth = 26
    static let contextMessageMaxDepth = 10
    static let contextTextMaxDepth = 8
    /// Bounds the host-controlled tree search before the transcript container
    /// has been identified.
    static let contextContainerNodeBudget = 3_000
    static let contextContainerChildrenLimit = 512
    /// Surface-owned mechanical read capacity. ProductAdapters still decide
    /// which of these newest host facts are useful for the writing prompt.
    static let contextTraversalNodeBudget = 3_000
    static let contextMessageReadCapacity = 128
    /// Keeps each recognized message atomic: exceeding this budget fails the
    /// read instead of contributing a partial message body.
    static let contextTextNodeBudget = 256
}
