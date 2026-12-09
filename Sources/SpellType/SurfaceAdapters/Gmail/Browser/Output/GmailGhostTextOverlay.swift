import AppKit
import SpellTypeSuggestionHandoff

@_spi(Validation) public enum GmailGhostTextOverlayStyle {
    public static let whiteComponent: CGFloat = 0.45
    public static let alphaComponent: CGFloat = 1.0

    static var textColor: NSColor {
        NSColor(white: whiteComponent, alpha: alphaComponent)
    }
}

@MainActor
protocol GmailGhostTextDisplaying: AnyObject {
    func show(_ text: String, placement: SuggestionPlacement) -> Bool
    func hide()
    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)?
    func prepareHide() -> @MainActor () -> Void
}

extension GmailGhostTextDisplaying {
    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)? {
        { [weak self] in
            self?.show(text, placement: placement) ?? false
        }
    }

    func prepareHide() -> @MainActor () -> Void {
        { [weak self] in
            self?.hide()
        }
    }
}

@MainActor
final class GmailGhostTextOverlay: GmailGhostTextDisplaying {
    static let chromeDiagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "gmail.surface.render.placement",
        subsystem: "surface.gmail.chrome",
        appBundleId: "com.google.Chrome"
    )

    static let safariDiagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "gmail.surface.render.placement",
        subsystem: "surface.gmail.safari",
        appBundleId: "com.apple.Safari"
    )

    private let renderer: AppKitGhostTextOverlayRenderer

    init(diagnosticScope: GhostTextRenderDiagnostics.Scope = GmailGhostTextOverlay.chromeDiagnosticScope) {
        renderer = AppKitGhostTextOverlayRenderer(configuration: .init(
            diagnosticScope: diagnosticScope,
            textColor: GmailGhostTextOverlayStyle.textColor,
            verticalAlignment: .centeredIntegral
        ))
    }

    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)? {
        renderer.prepareShow(text, placement: placement)
    }

    func prepareHide() -> @MainActor () -> Void {
        renderer.prepareHide()
    }

    func show(_ text: String, placement: SuggestionPlacement) -> Bool {
        renderer.show(text, placement: placement)
    }

    func hide() {
        renderer.hide()
    }
}
