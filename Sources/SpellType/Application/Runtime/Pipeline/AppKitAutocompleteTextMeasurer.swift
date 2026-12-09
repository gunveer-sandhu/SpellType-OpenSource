import AppKit
import SpellTypeAutoComplete
import SpellTypeSurfaceAdapters

public struct AppKitAutocompleteTextMeasurer: AutocompleteTextMeasuring {
    private let cache: AppKitAutocompleteTextMeasurementCache

    public init() {
        self.cache = AppKitAutocompleteTextMeasurementCache()
    }

    public func width(of text: String, style: AutocompleteTextStyle) -> Double {
        guard !text.isEmpty else { return 0 }

        let styleKey = AppKitAutocompleteTextMeasurementStyleKey(style: style)
        let widthKey = AppKitAutocompleteTextMeasurementWidthKey(text: text, style: styleKey)
        if let cachedWidth = cache.width(for: widthKey) {
            return cachedWidth
        }

        let font = cache.font(for: styleKey) {
            Self.resolvedFont(for: styleKey)
        }
        let width = Double((text as NSString).size(withAttributes: [.font: font]).width)
        cache.store(width: width, for: widthKey)
        return width
    }

    private static func resolvedFont(for style: AppKitAutocompleteTextMeasurementStyleKey) -> NSFont {
        let requestedFontSize = style.fontSize.map { CGFloat($0) }
        let requestedLineHeight = style.lineHeight.map { CGFloat($0) }
        let fontResolution = AppKitSuggestionFontResolver.resolve(
            fontName: style.fontName,
            fontSize: requestedFontSize,
            lineHeight: requestedLineHeight
        )
        return fontResolution?.renderedFont
            ?? NSFont.systemFont(ofSize: style.fontSize ?? Double(NSFont.systemFontSize))
    }
}

private struct AppKitAutocompleteTextMeasurementStyleKey: Hashable {
    let fontName: String?
    let fontSize: Double?
    let lineHeight: Double?

    init(style: AutocompleteTextStyle) {
        self.fontName = style.fontName
        self.fontSize = Self.normalized(style.fontSize)
        self.lineHeight = Self.normalized(style.lineHeight)
    }

    private static func normalized(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }
}

private struct AppKitAutocompleteTextMeasurementWidthKey: Hashable {
    let text: String
    let style: AppKitAutocompleteTextMeasurementStyleKey
}

private final class AppKitAutocompleteTextMeasurementCache: @unchecked Sendable {
    private let lock = NSLock()
    private let widthLimit = 256
    private let fontLimit = 32
    private var widths: [AppKitAutocompleteTextMeasurementWidthKey: Double] = [:]
    private var widthOrder: [AppKitAutocompleteTextMeasurementWidthKey] = []
    private var fonts: [AppKitAutocompleteTextMeasurementStyleKey: NSFont] = [:]
    private var fontOrder: [AppKitAutocompleteTextMeasurementStyleKey] = []

    func width(for key: AppKitAutocompleteTextMeasurementWidthKey) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return widths[key]
    }

    func store(width: Double, for key: AppKitAutocompleteTextMeasurementWidthKey) {
        guard width.isFinite, width >= 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        insert(width: width, for: key)
    }

    func font(
        for key: AppKitAutocompleteTextMeasurementStyleKey,
        resolve: () -> NSFont
    ) -> NSFont {
        lock.lock()
        if let font = fonts[key] {
            lock.unlock()
            return font
        }
        lock.unlock()

        let resolvedFont = resolve()

        lock.lock()
        defer { lock.unlock() }
        if let font = fonts[key] {
            return font
        }
        insert(font: resolvedFont, for: key)
        return resolvedFont
    }

    private func insert(
        width: Double,
        for key: AppKitAutocompleteTextMeasurementWidthKey
    ) {
        if widths.updateValue(width, forKey: key) == nil {
            widthOrder.append(key)
        }
        trimWidths()
    }

    private func insert(
        font: NSFont,
        for key: AppKitAutocompleteTextMeasurementStyleKey
    ) {
        if fonts.updateValue(font, forKey: key) == nil {
            fontOrder.append(key)
        }
        trimFonts()
    }

    private func trimWidths() {
        while widthOrder.count > widthLimit {
            let key = widthOrder.removeFirst()
            widths[key] = nil
        }
    }

    private func trimFonts() {
        while fontOrder.count > fontLimit {
            let key = fontOrder.removeFirst()
            fonts[key] = nil
        }
    }
}
