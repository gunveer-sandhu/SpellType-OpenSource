import AppKit
import SpellTypeSuggestionHandoff

@_spi(Validation)
@MainActor
public protocol ChatGPTGhostTextDisplaying: AnyObject {
    func prepareShow(
        _ text: String,
        placement: SuggestionPlacement
    ) -> (@MainActor () -> Bool)?
    func prepareHide() -> @MainActor () -> Void
    func show(_ text: String, placement: SuggestionPlacement) -> Bool
    func hide()
}

@_spi(Validation)
@MainActor
public extension ChatGPTGhostTextDisplaying {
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
final class ChatGPTGhostTextOverlay: ChatGPTGhostTextDisplaying {
    static let unifiedDesktopDiagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "chatgpt.surface.render.placement",
        subsystem: "surface.chatgpt.unifiedDesktop",
        appBundleId: "com.openai.codex"
    )

    static func unifiedDesktopDiagnosticScope(
        appBundleId: String
    ) -> GhostTextRenderDiagnostics.Scope {
        GhostTextRenderDiagnostics.Scope(
            eventName: "chatgpt.surface.render.placement",
            subsystem: "surface.chatgpt.unifiedDesktop",
            appBundleId: appBundleId
        )
    }

    static let chromeDiagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "chatgpt.surface.render.placement",
        subsystem: "surface.chatgpt.chrome",
        appBundleId: "com.google.Chrome"
    )

    static let safariDiagnosticScope = GhostTextRenderDiagnostics.Scope(
        eventName: "chatgpt.surface.render.placement",
        subsystem: "surface.chatgpt.safari",
        appBundleId: "com.apple.Safari"
    )

    private let renderer: AppKitGhostTextOverlayRenderer

    init(
        diagnosticScope: GhostTextRenderDiagnostics.Scope =
            ChatGPTGhostTextOverlay.unifiedDesktopDiagnosticScope
    ) {
        renderer = AppKitGhostTextOverlayRenderer(configuration: .init(
            diagnosticScope: diagnosticScope,
            textColor: .placeholderTextColor,
            verticalAlignment: .bottomIntegral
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
