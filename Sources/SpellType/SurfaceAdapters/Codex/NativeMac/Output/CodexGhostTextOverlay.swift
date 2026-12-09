import AppKit
import SpellTypeSuggestionHandoff

@_spi(Validation)
@MainActor
public protocol CodexGhostTextDisplaying: AnyObject {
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

@_spi(Validation)
@MainActor
public extension CodexGhostTextDisplaying {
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
final class CodexGhostTextOverlay: CodexGhostTextDisplaying {
    private static let diagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "codex.surface.render.placement",
        subsystem: "surface.codex.nativeMac",
        appBundleId: "com.openai.codex"
    )

    private let renderer = AppKitGhostTextOverlayRenderer(configuration: .init(
        diagnosticScope: CodexGhostTextOverlay.diagnosticScope,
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
