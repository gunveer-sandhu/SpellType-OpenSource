import CoreGraphics

enum AXScreenCoordinateConverter {
    static func appKitTopLeftPoint(fromAXTopLeft point: CGPoint) -> CGPoint {
        let primaryDisplayBounds = CGDisplayBounds(CGMainDisplayID())
        guard !primaryDisplayBounds.isNull else {
            return point
        }

        return appKitTopLeftPoint(
            fromAXTopLeft: point,
            primaryScreenTopY: primaryDisplayBounds.maxY
        )
    }

    static func appKitTopLeftPoint(
        fromAXTopLeft point: CGPoint,
        primaryScreenTopY: CGFloat
    ) -> CGPoint {
        CGPoint(
            x: point.x,
            y: primaryScreenTopY - point.y
        )
    }
}
