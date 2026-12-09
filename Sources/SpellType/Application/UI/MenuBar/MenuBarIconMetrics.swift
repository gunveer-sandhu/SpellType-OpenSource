import CoreGraphics

public enum MenuBarIconMetrics {
    public static let iconWidth: CGFloat = 22
    public static let iconHeight: CGFloat = 18
    public static let cursorLineX: CGFloat = 2
    public static let cursorLineY: CGFloat = 1
    public static let cursorLineWidth: CGFloat = 1.5
    public static let cursorLineHeight: CGFloat = 16
    public static let cursorLineCornerRadius: CGFloat = 0.75
    public static let dotRadius: CGFloat = 1.8
    public static let dotCenterY: CGFloat = 9.0
    public static let dots: [(x: CGFloat, alpha: CGFloat)] = [
        (9.0, 0.85),
        (14.0, 0.55),
        (19.0, 0.30),
    ]
}
