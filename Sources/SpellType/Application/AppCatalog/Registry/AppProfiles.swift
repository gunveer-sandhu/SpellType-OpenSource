/// Runtime support mode associated with a profile.
public enum AppRuntimeSupportMode: String, Sendable {
    case dedicatedIntegration
    case unsupported
}

/// How to match a bundle identifier in the profile registry.
public enum BundleIdPattern: Sendable {
    case exact(String)
    case prefix(String)
}

/// Stable catalog identity for one executable host.
///
/// Product integrations reference this identity instead of copying executable
/// metadata. Bundle matching and host presentation therefore remain owned by
/// exactly one `RuntimeHostProfile`.
public enum RuntimeHostID: Hashable, Sendable {
    case unknown
    case slack
    case teams
    case messages
    case notes
    case openAIDesktop
    case claude
    case whatsApp
    case outlook
    case chrome
    case safari
}

/// One executable host that Runtime can route into.
///
/// A browser host is intentionally represented once even though it can expose
/// several supported product integrations. Runtime support lookup must never
/// depend on duplicate bundle-ID ordering.
public struct RuntimeHostProfile: Sendable {
    public let id: RuntimeHostID
    public let bundleIdPattern: BundleIdPattern
    public let displayName: String
    public let runtimeSupportMode: AppRuntimeSupportMode

    public init(
        id: RuntimeHostID,
        bundleIdPattern: BundleIdPattern,
        displayName: String,
        runtimeSupportMode: AppRuntimeSupportMode
    ) {
        self.id = id
        self.bundleIdPattern = bundleIdPattern
        self.displayName = displayName
        self.runtimeSupportMode = runtimeSupportMode
    }
}

/// User-facing metadata for one supported product surface.
///
/// Several integrations may share one executable host. Browser products share
/// Chrome or Safari, while Codex and ChatGPT share the OpenAI desktop host.
public struct SupportedIntegrationProfile: Sendable {
    public let id: String
    public let displayName: String
    public let runtimeHostID: RuntimeHostID

    public init(
        id: String,
        displayName: String,
        runtimeHostID: RuntimeHostID
    ) {
        self.id = id
        self.displayName = displayName
        self.runtimeHostID = runtimeHostID
    }
}
