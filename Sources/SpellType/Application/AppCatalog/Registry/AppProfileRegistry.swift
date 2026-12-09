import Foundation

/// Central catalog for runtime hosts and user-facing product integrations.
///
/// Runtime routing is keyed only by unique executable hosts. Compatibility UI
/// reads the separate integration list, where several browser products may
/// intentionally share one host bundle identifier.
public struct AppProfileRegistry {
    public static let defaultRuntimeHostProfile = RuntimeHostProfile(
        id: .unknown,
        bundleIdPattern: .exact(""),
        displayName: "Unknown App",
        runtimeSupportMode: .unsupported
    )

    private static let runtimeHostProfiles: [RuntimeHostProfile] = [
        nativeRuntimeHost(
            id: .slack,
            bundleId: SlackAppIdentity.bundleId,
            displayName: SlackAppIdentity.displayName
        ),
        nativeRuntimeHost(
            id: .teams,
            bundleId: TeamsAppIdentity.bundleId,
            displayName: TeamsAppIdentity.displayName
        ),
        nativeRuntimeHost(
            id: .messages,
            bundleId: MessagesAppIdentity.bundleId,
            displayName: MessagesAppIdentity.displayName
        ),
        nativeRuntimeHost(
            id: .notes,
            bundleId: NotesAppIdentity.bundleId,
            displayName: NotesAppIdentity.displayName
        ),
        nativeRuntimeHost(
            id: .openAIDesktop,
            bundleId: OpenAIDesktopAppIdentity.bundleId,
            displayName: OpenAIDesktopAppIdentity.displayName
        ),
        nativeRuntimeHost(
            id: .claude,
            bundleId: ClaudeAppIdentity.bundleId,
            displayName: ClaudeAppIdentity.displayName
        ),
        nativeRuntimeHost(
            id: .whatsApp,
            bundleId: WhatsAppAppIdentity.bundleId,
            displayName: WhatsAppAppIdentity.displayName
        ),
        nativeRuntimeHost(
            id: .outlook,
            bundleId: OutlookAppIdentity.bundleId,
            displayName: OutlookAppIdentity.displayName
        ),
        nativeRuntimeHost(
            id: .chrome,
            bundleId: ChromeHostAppIdentity.bundleId,
            displayName: ChromeHostAppIdentity.displayName
        ),
        nativeRuntimeHost(
            id: .safari,
            bundleId: SafariHostAppIdentity.bundleId,
            displayName: SafariHostAppIdentity.displayName
        ),
    ]

    private static let integrations: [SupportedIntegrationProfile] = [
        hostedIntegration(
            id: "slack",
            displayName: SlackAppIdentity.displayName,
            runtimeHostID: .slack
        ),
        hostedIntegration(
            id: "teams",
            displayName: TeamsAppIdentity.displayName,
            runtimeHostID: .teams
        ),
        hostedIntegration(
            id: "messages",
            displayName: MessagesAppIdentity.displayName,
            runtimeHostID: .messages
        ),
        hostedIntegration(
            id: "notes",
            displayName: NotesAppIdentity.displayName,
            runtimeHostID: .notes
        ),
        hostedIntegration(
            id: "chatgpt-desktop",
            displayName: OpenAIDesktopAppIdentity.displayName,
            runtimeHostID: .openAIDesktop
        ),
        hostedIntegration(
            id: "codex-desktop",
            displayName: "Codex",
            runtimeHostID: .openAIDesktop
        ),
        hostedIntegration(
            id: "claude",
            displayName: ClaudeAppIdentity.displayName,
            runtimeHostID: .claude
        ),
        hostedIntegration(
            id: "whatsapp",
            displayName: WhatsAppAppIdentity.displayName,
            runtimeHostID: .whatsApp
        ),
        hostedIntegration(
            id: "outlook",
            displayName: OutlookAppIdentity.displayName,
            runtimeHostID: .outlook
        ),
        hostedIntegration(
            id: "gmail-chrome",
            displayName: GmailChromeAppIdentity.displayName,
            runtimeHostID: .chrome
        ),
        hostedIntegration(
            id: "google-docs-chrome",
            displayName: GoogleDocsChromeAppIdentity.displayName,
            runtimeHostID: .chrome
        ),
        hostedIntegration(
            id: "chatgpt-chrome",
            displayName: ChatGPTChromeAppIdentity.displayName,
            runtimeHostID: .chrome
        ),
        hostedIntegration(
            id: "gmail-safari",
            displayName: GmailSafariAppIdentity.displayName,
            runtimeHostID: .safari
        ),
        hostedIntegration(
            id: "google-docs-safari",
            displayName: GoogleDocsSafariAppIdentity.displayName,
            runtimeHostID: .safari
        ),
        hostedIntegration(
            id: "chatgpt-safari",
            displayName: ChatGPTSafariAppIdentity.displayName,
            runtimeHostID: .safari
        ),
    ]

    private static let runtimeHostIDLookup:
        [RuntimeHostID: Int] = {
        var result: [RuntimeHostID: Int] = [:]
        for (index, profile) in
            runtimeHostProfiles.enumerated() {
            precondition(
                profile.id != .unknown,
                "Unknown cannot be registered as a runtime host"
            )
            precondition(
                result.updateValue(
                    index,
                    forKey: profile.id
                ) == nil,
                "Duplicate runtime host identifier: \(profile.id)"
            )
        }
        return result
    }()

    private static let exactRuntimeHostLookup: [String: Int] = {
        var result: [String: Int] = [:]
        for (index, profile) in runtimeHostProfiles.enumerated() {
            guard case .exact(let bundleId) =
                    profile.bundleIdPattern else {
                continue
            }
            precondition(
                result.updateValue(index, forKey: bundleId) == nil,
                "Duplicate runtime host bundle identifier: \(bundleId)"
            )
        }
        return result
    }()

    private static let prefixRuntimeHostPatterns:
        [(prefix: String, index: Int)] = {
        runtimeHostProfiles.enumerated().compactMap {
            index,
            profile in
            guard case .prefix(let prefix) =
                    profile.bundleIdPattern else {
                return nil
            }
            return (prefix, index)
        }
        .sorted { $0.prefix.count > $1.prefix.count }
    }()

    private static let validatedIntegrations:
        [SupportedIntegrationProfile] = {
        var identifiers: Set<String> = []
        for integration in integrations {
            precondition(
                !integration.id.isEmpty &&
                    identifiers.insert(
                        integration.id
                    )
                    .inserted,
                "Duplicate or empty supported integration identifier: \(integration.id)"
            )
            guard let runtimeHostIndex =
                    runtimeHostIDLookup[
                        integration.runtimeHostID
                    ] else {
                preconditionFailure(
                    "Supported integration \(integration.id) references an unknown runtime host: \(integration.runtimeHostID)"
                )
            }
            let runtimeHost =
                runtimeHostProfiles[
                    runtimeHostIndex
                ]
            guard case .exact =
                    runtimeHost.bundleIdPattern else {
                preconditionFailure(
                    "Supported integration \(integration.id) requires an exact runtime host bundle identifier"
                )
            }
        }
        return integrations
    }()

    public static func runtimeHostProfile(
        for bundleId: String?
    ) -> RuntimeHostProfile {
        guard let bundleId else {
            return defaultRuntimeHostProfile
        }
        if let index = exactRuntimeHostLookup[bundleId] {
            return runtimeHostProfiles[index]
        }
        for (prefix, index) in prefixRuntimeHostPatterns
        where bundleId.hasPrefix(prefix) {
            return runtimeHostProfiles[index]
        }
        return defaultRuntimeHostProfile
    }

    public static func runtimeHostProfile(
        for runtimeHostID: RuntimeHostID
    ) -> RuntimeHostProfile {
        guard runtimeHostID != .unknown,
              let index =
                runtimeHostIDLookup[runtimeHostID] else {
            return defaultRuntimeHostProfile
        }
        return runtimeHostProfiles[index]
    }

    public static func hasKnownRuntimeHost(
        for bundleId: String?
    ) -> Bool {
        runtimeHostProfile(for: bundleId)
            .runtimeSupportMode == .dedicatedIntegration
    }

    public static func dedicatedRuntimeHostBundleIds()
        -> Set<String> {
        Set(runtimeHostProfiles.compactMap { profile in
            guard profile.runtimeSupportMode ==
                    .dedicatedIntegration,
                  case .exact(let bundleId) =
                    profile.bundleIdPattern else {
                return nil
            }
            return bundleId
        })
    }

    public static func supportedIntegrations()
        -> [SupportedIntegrationProfile] {
        validatedIntegrations.sorted {
            $0.displayName < $1.displayName
        }
    }

    private static func nativeRuntimeHost(
        id: RuntimeHostID,
        bundleId: String,
        displayName: String
    ) -> RuntimeHostProfile {
        RuntimeHostProfile(
            id: id,
            bundleIdPattern: .exact(bundleId),
            displayName: displayName,
            runtimeSupportMode: .dedicatedIntegration
        )
    }

    private static func hostedIntegration(
        id: String,
        displayName: String,
        runtimeHostID: RuntimeHostID
    ) -> SupportedIntegrationProfile {
        return SupportedIntegrationProfile(
            id: id,
            displayName: displayName,
            runtimeHostID: runtimeHostID
        )
    }
}
