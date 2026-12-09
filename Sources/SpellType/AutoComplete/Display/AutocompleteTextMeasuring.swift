public struct AutocompleteTextStyle: Equatable, Sendable {
    public let fontName: String?
    public let fontSize: Double?
    public let lineHeight: Double?

    public init(
        fontName: String?,
        fontSize: Double?,
        lineHeight: Double? = nil
    ) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.lineHeight = lineHeight
    }
}

public protocol AutocompleteTextMeasuring: Sendable {
    func width(of text: String, style: AutocompleteTextStyle) -> Double
}
