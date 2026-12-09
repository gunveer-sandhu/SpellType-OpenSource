enum GmailExtractionDefaults {
    static let focusPathMaxDepth = 28
    static let webAreaSearchMaxDepth = 10
    static let webAreaSearchNodeBudget = 600
    static let fallbackMaxDepth = 34
    static let fallbackChildrenLimit = 220
    static let fallbackNodeBudget = 2_400
    static let priorContextNodeBudget = 1_600
    static let chromeDirectChildEvidenceLimit = 80
    static let chromeAuthoredStructureNodeBudget = 80
    static let composerStructureMaxDepth = 34
    static let composerStructureNodeBudget = 800

    static let axTraversalTimeout: Float = 0.02
    static let axSurfaceReadTimeout: Float = 0.05
    static let axGeometryTimeout: Float = 0.05
    static let axWindowTimeout: Float = 0.05

    static let surfaceOnlyPostCaretBoundarySampleMaxLength = 96
    static let trailingAXWhitespaceArtifactMaxLength = 4

    static let defaultFontName = "ArialMT"
}
