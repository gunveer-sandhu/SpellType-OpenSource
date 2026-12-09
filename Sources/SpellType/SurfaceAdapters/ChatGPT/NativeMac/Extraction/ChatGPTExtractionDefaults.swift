enum ChatGPTExtractionDefaults {
    static let focusPathMaxDepth = 10
    static let focusChildrenLimit = 48
    static let fallbackMaxDepth = 14
    static let fallbackChildrenLimit = 80
    static let fallbackNodeBudget = 900
    static let focusedWebAreaFallbackMaxDepth = 36
    static let focusedWebAreaFallbackChildrenLimit = 120
    static let focusedWebAreaFallbackNodeBudget = 1_800
    static let focusedWindowFallbackMaxDepth = 40
    static let focusedWindowFallbackChildrenLimit = 160
    static let focusedWindowFallbackNodeBudget = 2_400

    static let transcriptMaxDepth = 70
    static let transcriptChildrenLimit = 120
    static let transcriptNodeBudget = 1_800
    static let axTraversalTimeout: Float = 0.10
    static let axSurfaceReadTimeout: Float = 0.10
    static let axGeometryTimeout: Float = 0.10
    static let axWindowTimeout: Float = 0.10
    static let axTranscriptTimeout: Float = 0.10

    static let visualTextSampleMaxDepth = 3
    static let visualTextSampleChildrenLimit = 32
}
