import AppKit
import SpellTypeSuggestionHandoff

@_spi(Validation)
@MainActor
public protocol ClaudeGhostTextDisplaying: AnyObject {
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
public extension ClaudeGhostTextDisplaying {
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
final class ClaudeGhostTextOverlay: ClaudeGhostTextDisplaying {
    private static let diagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "claude.surface.render.placement",
        subsystem: "surface.claude.nativeMac",
        appBundleId: "com.anthropic.claudefordesktop"
    )

    private let renderer = AppKitGhostTextOverlayRenderer(configuration: .init(
        diagnosticScope: ClaudeGhostTextOverlay.diagnosticScope,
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
