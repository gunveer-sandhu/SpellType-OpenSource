import CoreGraphics

struct SlackLineHeightResolution: Equatable {
    let caretRectHeight: CGFloat
    let fontSize: CGFloat?
    let resolvedLineHeight: CGFloat?
    let source: String
    let cap: CGFloat?
    let wasCapped: Bool
}

enum SlackExtractionDefaults {
    // native-slack-chat archive: focused compose depth <= 32, tree depth <= 33,
    // nodes <= 389, child fanout <= 15. Longer visible chats grow breadth and
    // node count more than compose depth, so fallback search keeps more margin
    // on breadth than depth.
    static let focusPathMaxDepth = 48
    static let fallbackMaxDepth = 64
    static let fallbackNodeBudget = 3_000
    static let fallbackChildrenLimit = 512

    static let contextMaxDepth = 64
    static let contextNodeBudget = 3_000
    static let contextChildrenLimit = 512
    static let contextMaxBlocks = 120
    // native-slack-chat main compose content was found within 8 ancestors of
    // the focused text area. Keep margin for Slack wrapper churn, but require
    // content-list proof instead of falling back to broad Slack chrome.
    static let contextMainSurfaceAncestorLimit = 16
    static let contextTextAncestorLimit = 8
    // Rich Slack messages are shallow in the probe archive, including inline
    // mentions and emoji wrappers. Keep each message atomic under its own
    // tighter limits so a malformed message cannot exhaust the wider context
    // traversal or contribute a partial prompt fragment.
    static let contextRichMessageMaxDepth = 12
    static let contextRichMessageNodeBudget = 256
    static let contextRichMessageChildrenLimit = 128
    static let contextMainSurfaceVerticalReachMultiplier: CGFloat = 0.65
    static let contextMinimumHorizontalOverlapRatio: CGFloat = 0.5
    static let contextMainColumnMaximumEdgeInsetRatio: CGFloat = 0.18
    static let contextMainSurfaceMinimumHistoryRatio: CGFloat = 0.5

    static let axTraversalTimeout: Float = 0.02
    static let axSurfaceReadTimeout: Float = 0.05
    static let axGeometryTimeout: Float = 0.05
    static let axWindowTimeout: Float = 0.05

    static func normalizedLineHeight(caretRectHeight: CGFloat, fontSize: CGFloat?) -> CGFloat? {
        normalizedLineHeightResolution(
            caretRectHeight: caretRectHeight,
            fontSize: fontSize
        ).resolvedLineHeight
    }

    static func normalizedLineHeightResolution(
        caretRectHeight: CGFloat,
        fontSize: CGFloat?
    ) -> SlackLineHeightResolution {
        guard caretRectHeight.isFinite, caretRectHeight > 0 else {
            return SlackLineHeightResolution(
                caretRectHeight: caretRectHeight,
                fontSize: fontSize,
                resolvedLineHeight: nil,
                source: "invalidCaretRectHeight",
                cap: nil,
                wasCapped: false
            )
        }

        return SlackLineHeightResolution(
            caretRectHeight: caretRectHeight,
            fontSize: fontSize,
            resolvedLineHeight: caretRectHeight,
            source: "observedCaretRectHeight",
            cap: nil,
            wasCapped: false
        )
    }
}
