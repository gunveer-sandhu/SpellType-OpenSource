import AppKit
import SpellTypeSuggestionHandoff

@MainActor
protocol MessagesGhostTextDisplaying: AnyObject {
    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)?
    func prepareHide() -> @MainActor () -> Void
    func show(
        _ text: String,
        placement: SuggestionPlacement
    ) -> Bool
    func hide()
}

@MainActor
extension MessagesGhostTextDisplaying {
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
final class MessagesGhostTextOverlay: MessagesGhostTextDisplaying {
    private static let diagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "messages.surface.render.placement",
        subsystem: "surface.messages.nativeMac",
        appBundleId: "com.apple.MobileSMS"
    )

    private let renderer = AppKitGhostTextOverlayRenderer(configuration: .init(
        diagnosticScope: MessagesGhostTextOverlay.diagnosticScope,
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
