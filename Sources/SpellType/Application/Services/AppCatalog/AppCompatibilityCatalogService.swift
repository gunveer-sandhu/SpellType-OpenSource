import AppKit

@MainActor
struct AppCompatibilityRowPresentation {
    let id: String
    let displayName: String
    let hostDisplayName: String
    let hostBundleId: String
    let hostIcon: NSImage?
}

@MainActor
protocol AppCompatibilityCatalogServing: AnyObject {
    func rowPresentations()
        -> [AppCompatibilityRowPresentation]
}

/// Resolves catalog metadata and host icons before SwiftUI renders a row.
///
/// Several integrations can share one host, so icon discovery is cached once
/// per executable bundle identifier.
@MainActor
final class AppCompatibilityCatalogService:
    AppCompatibilityCatalogServing {

    private enum CachedIcon {
        case available(NSImage)
        case unavailable
    }

    private var cache: [String: CachedIcon] = [:]
    private let workspace: NSWorkspace

    init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    func rowPresentations()
        -> [AppCompatibilityRowPresentation] {
        AppProfileRegistry.supportedIntegrations()
            .map { integration in
                let runtimeHost =
                    AppProfileRegistry
                        .runtimeHostProfile(
                            for:
                                integration
                                    .runtimeHostID
                        )
                guard case .exact(let hostBundleId) =
                        runtimeHost
                            .bundleIdPattern else {
                    preconditionFailure(
                        "Compatibility integration \(integration.id) requires an exact runtime host bundle identifier"
                    )
                }
                return AppCompatibilityRowPresentation(
                    id: integration.id,
                    displayName:
                        integration.displayName,
                    hostDisplayName:
                        runtimeHost.displayName,
                    hostBundleId:
                        hostBundleId,
                    hostIcon: icon(
                        forHostBundleId:
                            hostBundleId
                    )
                )
            }
    }

    private func icon(
        forHostBundleId bundleId: String
    ) -> NSImage? {
        if let cached = cache[bundleId] {
            switch cached {
            case .available(let image):
                return image
            case .unavailable:
                return nil
            }
        }

        guard let appURL = workspace.urlForApplication(
            withBundleIdentifier: bundleId
        ) else {
            cache[bundleId] = .unavailable
            return nil
        }
        let image = workspace.icon(forFile: appURL.path)
        cache[bundleId] = .available(image)
        return image
    }
}
