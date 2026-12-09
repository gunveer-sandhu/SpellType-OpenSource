enum OutlookExtractionDefaults {
    static let focusPathMaxDepth = 24
    static let focusChildrenLimit = 160
    static let fallbackMaxDepth = 24
    static let fallbackChildrenLimit = 160
    static let fallbackNodeBudget = 1_800

    static let axTraversalTimeout: Float = 0.02
    static let axSurfaceReadTimeout: Float = 0.05
    static let axGeometryTimeout: Float = 0.05
    static let axWindowTimeout: Float = 0.05

    static let composeBodyDOMIdentifier = "ms-outlook-mac-text-editor"
    static let composeWebAreaURL = "outlook-mobile-compose://"
    static let subjectFieldIdentifier = "subjectTextField"
    static let composeScopeAncestorDepth = 6
    static let composeScopeSearchMaxDepth = 2
    static let composeScopeSearchNodeBudget = 64
    static let composeBodyDirectChildLimit = 160
    static let composeBodyTextNodeBudget = 512
}
