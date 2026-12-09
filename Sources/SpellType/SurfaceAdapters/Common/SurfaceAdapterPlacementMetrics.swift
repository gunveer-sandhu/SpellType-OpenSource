import CoreGraphics

enum SurfaceAdapterPlacementMetrics {
    static func normalizedLineHeight(caretRectHeight: CGFloat) -> CGFloat? {
        guard caretRectHeight.isFinite,
              caretRectHeight > 0 else {
            return nil
        }
        return caretRectHeight
    }

    static func acceptsCaretProxyWidth(
        width: CGFloat,
        lineHeight: CGFloat
    ) -> Bool {
        guard width.isFinite,
              lineHeight.isFinite,
              lineHeight > 0,
              width >= 0 else {
            return false
        }
        return width <= lineHeight
    }

    static func maximumCaretProxyWidth(lineHeight: CGFloat) -> CGFloat {
        guard lineHeight.isFinite,
              lineHeight > 0 else {
            return 0
        }
        return lineHeight
    }

    static func frameTolerance(
        composeFrame: CGRect,
        rect: CGRect
    ) -> CGFloat {
        guard composeFrame.height.isFinite,
              rect.height.isFinite,
              composeFrame.height > 0,
              rect.height > 0 else {
            return 0
        }
        let twoObservedLines = rect.height + rect.height
        return min(composeFrame.height, twoObservedLines)
    }

    /// A line/caret rectangle must describe geometry local to the editable,
    /// not merely intersect it after a tolerance expansion. Chromium may
    /// return the entire WebArea or editor bounds for a collapsed marker; that
    /// rectangle is not insertion geometry even though it overlaps the
    /// composer.
    static func acceptsInlineLineRect(
        _ rect: CGRect,
        composeFrame: CGRect
    ) -> Bool {
        guard rectIsFinite(rect),
              rect.width > 0,
              rect.height > 0,
              rectIsFinite(composeFrame),
              composeFrame.width > 0,
              composeFrame.height > 0 else {
            return false
        }
        let dimensionTolerance = max(
            1,
            min(2, composeFrame.height * 0.125)
        )
        guard rect.height <=
                composeFrame.height * 1.25 +
                    dimensionTolerance else {
            return false
        }
        let positionTolerance = min(
            rect.height,
            max(2, composeFrame.height * 0.25)
        )
        return rect.minX >=
                composeFrame.minX - positionTolerance &&
            rect.maxX <=
                composeFrame.maxX + positionTolerance &&
            rect.maxY >=
                composeFrame.minY - positionTolerance &&
            rect.minY <=
                composeFrame.maxY + positionTolerance
    }

    static func acceptsCollapsedCaretRect(
        _ rect: CGRect,
        composeFrame: CGRect,
        lineRect: CGRect
    ) -> Bool {
        guard rectIsFinite(rect),
              rect.width == 0,
              rect.height > 0,
              rectIsFinite(composeFrame),
              composeFrame.width > 0,
              composeFrame.height > 0 else {
            return false
        }
        let dimensionTolerance = max(
            1,
            min(2, composeFrame.height * 0.125)
        )
        guard rect.height <=
                composeFrame.height * 1.25 +
                    dimensionTolerance else {
            return false
        }
        let positionTolerance = min(
            max(lineRect.height, rect.height),
            max(2, composeFrame.height * 0.25)
        )
        return rect.minX >=
                composeFrame.minX - positionTolerance &&
            rect.maxX <=
                composeFrame.maxX + positionTolerance &&
            rect.maxY >=
                composeFrame.minY - positionTolerance &&
            rect.minY <=
                composeFrame.maxY + positionTolerance
    }

    static func acceptsCollapsedTextMarkerRect(
        _ rect: CGRect,
        composeFrame: CGRect
    ) -> Bool {
        guard rectIsFinite(rect),
              rect.height > 0,
              acceptsCaretProxyWidth(
                  width: rect.width,
                  lineHeight: rect.height
              ) else {
            return false
        }
        let collapsed = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: 0,
            height: rect.height
        )
        return acceptsCollapsedCaretRect(
            collapsed,
            composeFrame: composeFrame,
            lineRect: rect
        )
    }

    private static func rectIsFinite(
        _ rect: CGRect
    ) -> Bool {
        !rect.isNull &&
            !rect.isInfinite &&
            rect.origin.x.isFinite &&
            rect.origin.y.isFinite &&
            rect.size.width.isFinite &&
            rect.size.height.isFinite &&
            rect.width >= 0 &&
            rect.height >= 0
    }
}
