import XCTest

@testable import SpellType
import SpellTypeModel
import SpellTypeSuggestionHandoff

@MainActor
final class FreeUnlimitedTransitionTests: XCTestCase {
    func testSettingsContainNoCommercialPlanRoute() {
        XCTAssertEqual(
            SettingsTab.allCases,
            [.general, .suggestions, .apps, .privacy, .support, .about]
        )
        XCTAssertEqual(
            SettingsView.route(for: .general),
            SettingsRoute(tab: .general, supportMode: .overview)
        )
    }

    func testStartupPreflightHasNoCommercialAvailabilityDependency() {
        let report = StartupPreflight.evaluate(
            modelFilesAvailable: { true },
            accessibilityTrusted: { false },
            frontmostBundleIdProvider: { "com.apple.Notes" }
        )

        XCTAssertTrue(report.modelsInstalled)
        XCTAssertFalse(report.accessibilityTrusted)
        XCTAssertEqual(report.inputStart.frontmostBundleId, "com.apple.Notes")
    }

    func testLegacyCommercialDefaultsCannotRestrictTheFreeApp() {
        let defaults = UserDefaults.standard
        let legacyValues: [String: Any] = [
            "SpellType.license.tier": "free",
            "SpellType.license.tier-debug": "free",
            "SpellType.license.key": "legacy-license-key",
            "SpellType.license.key-debug": "legacy-license-key",
            "SpellType.license.dailySuggestionsShown": 5_000,
            "SpellType.license.suggestionCountResetDate": Date(),
            "SpellType.license.lastValidationDate": Date.distantPast,
            "SpellType.license.consecutiveValidationFailures": 100,
        ]
        let priorValues = legacyValues.keys.map {
            (key: $0, value: defaults.object(forKey: $0))
        }
        for (key, value) in legacyValues {
            defaults.set(value, forKey: key)
        }
        defer {
            for (key, priorValue) in priorValues {
                if let priorValue {
                    defaults.set(priorValue, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }

        let report = StartupPreflight.evaluate(
            modelFilesAvailable: { true },
            accessibilityTrusted: { true },
            frontmostBundleIdProvider: { "com.apple.Notes" }
        )
        let setupSettings = SetupSettings()
        let onboarding = OnboardingSetupService(
            settings: setupSettings,
            modelsAreInstalledProvider: { true }
        )

        XCTAssertTrue(report.modelsInstalled)
        XCTAssertTrue(report.accessibilityTrusted)
        XCTAssertTrue(onboarding.completeOnboarding())
        XCTAssertTrue(setupSettings.hasCompletedOnboarding)
    }

    func testOnboardingCompletionNeedsOnlyLocalModelReadiness() {
        let settings = SetupSettings()
        let service = OnboardingSetupService(
            settings: settings,
            modelsAreInstalledProvider: { true }
        )

        XCTAssertTrue(service.completeOnboarding())
        XCTAssertTrue(settings.hasCompletedOnboarding)
    }

    func testOnboardingCannotCompleteWithoutLocalModel() {
        let settings = SetupSettings()
        let service = OnboardingSetupService(
            settings: settings,
            modelsAreInstalledProvider: { false }
        )

        XCTAssertFalse(service.completeOnboarding())
        XCTAssertFalse(settings.hasCompletedOnboarding)
    }

    func testFreeMigrationRemovesRetiredOnboardingEmailState() {
        let suiteName = "SpellTypeTests.RetiredOnboarding.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyKeys = [
            "SpellType.onboarding.email",
            "SpellType.onboardingCompletion.state.v1.debug",
            "SpellType.onboardingCompletion.state.v1.stable",
        ]
        let retiredKeys = legacyKeys + legacyKeys.map { "\($0)-0000000000000001" } + [
            "SpellType.onboarding.email-debug",
            "SpellType.onboarding.email-0000000000000001-debug",
            "SpellType.onboarding.email-abcdef0123456789-debug",
            "SpellType.onboardingCompletion.state.v1.debug-abcdef0123456789",
        ]
        for key in retiredKeys {
            defaults.set("retired", forKey: key)
        }
        defaults.set("preserve", forKey: "SpellType.unrelated")
        defaults.set(
            "preserve-similar",
            forKey: "SpellType.onboarding.email-not-a-retired-digest"
        )

        AppSettings.removeRetiredOnboardingIdentityState(defaults: defaults)

        for key in retiredKeys {
            XCTAssertNil(defaults.object(forKey: key))
        }
        XCTAssertEqual(defaults.string(forKey: "SpellType.unrelated"), "preserve")
        XCTAssertEqual(
            defaults.string(forKey: "SpellType.onboarding.email-not-a-retired-digest"),
            "preserve-similar"
        )
    }

    func testAcceptedSuggestionMeasurementRunsAfterSuccessWithoutAnAccessGate() async {
        let suiteName = "SpellTypeTests.FreeUnlimited.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let telemetry = TelemetrySpy()
        let appState = AppState()
        let productivity = ProductivityStatsStore(defaults: defaults)
        let recorder = AcceptedSuggestionUsageRecorder(
            appState: appState,
            autocompleteTelemetry: telemetry,
            productivityStats: productivity
        )

        recorder.recordAcceptedSuggestion(
            acceptedText: "clear words",
            surface: SuggestionSurfaceState(
                surfaceID: "test-surface",
                revisionId: 7,
                draft: "",
                placementReadiness: .definitiveUnavailable,
                canInject: true
            ),
            appBundleId: nil,
            source: .capturedTab
        )

        XCTAssertEqual(appState.suggestionsAccepted, 1)
        XCTAssertEqual(telemetry.acceptedCount, 1)

        await Task.yield()
        XCTAssertEqual(productivity.snapshot.acceptedAllTime, 1)
    }

    func testMissingModelWaitsForFolderAndFailedImportAllowsRetry() async {
        let installer = ModelRecoveryInstallerSpy()
        let coordinator = ModelRecoveryCoordinator(
            appState: AppState(), installer: installer
        )
        var recoveries = 0
        coordinator.prepareForMissingModel { recoveries += 1 }

        XCTAssertEqual(coordinator.phase, .awaitingFolder)
        XCTAssertTrue(installer.importedFolders.isEmpty)
        XCTAssertEqual(recoveries, 0)

        let badFolder = URL(fileURLWithPath: "/synthetic/invalid-model", isDirectory: true)
        let validFolder = URL(fileURLWithPath: "/synthetic/valid-model", isDirectory: true)
        coordinator.importModel(from: badFolder)
        await waitForModelRecoveryPhase(coordinator) {
            if case .failed = $0 { return true }
            return false
        }
        XCTAssertEqual(recoveries, 0)

        coordinator.importModel(from: validFolder)
        await waitForModelRecoveryPhase(coordinator) { $0 == .completed }
        XCTAssertEqual(installer.importedFolders, [badFolder, validFolder])
        XCTAssertEqual(recoveries, 1)
        XCTAssertTrue(installer.areModelsInstalled())
    }

    private func waitForModelRecoveryPhase(
        _ coordinator: ModelRecoveryCoordinator,
        matching predicate: (ModelRecoveryCoordinator.Phase) -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        for _ in 0..<200 {
            if predicate(coordinator.phase) { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Timed out waiting for model recovery phase; got \(coordinator.phase)", file: file, line: line)
    }
}

@MainActor
private final class SetupSettings: OnboardingSetupSettingsProviding {
    var hasCompletedOnboarding = false
    private(set) var disabledSystemInlinePredictions = false

    func disableSystemInlinePredictions() {
        disabledSystemInlinePredictions = true
    }
}

@MainActor
private final class TelemetrySpy: AutocompleteTelemetrySink {
    private(set) var acceptedCount = 0

    func recordWritingActivity() {}
    func recordSuggestionShown() {}

    func recordSuggestionAccepted(
        using _: AutocompleteTelemetryRecordingLease
    ) {
        acceptedCount += 1
    }
}

@MainActor
private final class ModelRecoveryInstallerSpy: ModelRecoveryInstalling {
    private(set) var importedFolders: [URL] = []
    var onStateChange: ModelInstallationManager.StateChangeHandler?
    private var installed = false

    func importModel(from directory: URL) async throws {
        importedFolders.append(directory)
        if importedFolders.count == 1 {
            throw ModelInstallationError.invalidSource
        }
        installed = true
    }

    func areModelsInstalled() -> Bool {
        installed
    }
}
