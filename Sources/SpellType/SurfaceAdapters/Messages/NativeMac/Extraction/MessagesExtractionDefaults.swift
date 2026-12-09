enum MessagesExtractionDefaults {
    static let focusPathMaxDepth = 10
    static let focusChildrenLimit = 48
    static let fallbackMaxDepth = 14
    static let fallbackChildrenLimit = 64
    static let fallbackNodeBudget = 700

    static let axTraversalTimeout: Float = 0.02
    static let axSurfaceReadTimeout: Float = 0.05
    static let axGeometryTimeout: Float = 0.05
    static let axWindowTimeout: Float = 0.05

    static let transcriptContainerMaxDepth = 20
    static let transcriptContainerNodeBudget = 700
    static let transcriptContainerChildrenLimit = 128
    /// Mechanical AX read capacity, not product context policy. If a
    /// transcript exceeds it the extractor reads the newest children and
    /// reports typed partial evidence.
    static let transcriptMessageReadCapacity = 256
}
