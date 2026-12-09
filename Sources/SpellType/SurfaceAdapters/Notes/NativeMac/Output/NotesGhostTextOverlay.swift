import AppKit
import SpellTypeSuggestionHandoff

@_spi(Validation)
@MainActor
public protocol NotesGhostTextDisplaying: AnyObject {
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
public extension NotesGhostTextDisplaying {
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
final class NotesGhostTextOverlay: NotesGhostTextDisplaying {
    private static let diagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "notes.surface.render.placement",
        subsystem: "surface.notes.nativeMac",
        appBundleId: "com.apple.Notes"
    )

    private let renderer = AppKitGhostTextOverlayRenderer(configuration: .init(
        diagnosticScope: NotesGhostTextOverlay.diagnosticScope,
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
