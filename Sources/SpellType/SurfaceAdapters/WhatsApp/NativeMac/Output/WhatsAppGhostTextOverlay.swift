import AppKit
import SpellTypeSuggestionHandoff

@MainActor
protocol WhatsAppGhostTextDisplaying: AnyObject {
    func show(_ text: String, placement: SuggestionPlacement) -> Bool
    func hide()
    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)?
    func prepareHide() -> @MainActor () -> Void
}

extension WhatsAppGhostTextDisplaying {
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
final class WhatsAppGhostTextOverlay: WhatsAppGhostTextDisplaying {
    private static let diagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "whatsapp.surface.render.placement",
        subsystem: "surface.whatsapp.nativeMac",
        appBundleId: "net.whatsapp.WhatsApp"
    )

    private let renderer = AppKitGhostTextOverlayRenderer(configuration: .init(
        diagnosticScope: WhatsAppGhostTextOverlay.diagnosticScope,
        textColor: .placeholderTextColor,
        verticalAlignment: .centeredIntegral
    ))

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
