import CoreFoundation
import Foundation

/// Stable CLI-facing facade for Codex scenario catalog, validation, and
/// bounded live automation.
enum AXCodexScenarioValidator {
    enum ComposerPreparationPhase: String {
        case focus
        case value
        case selection
    }

    enum ComposerValidationPhase: String {
        case focus
        case value
        case complete
    }

    enum AnnotationPreparationPhase: String {
        case expand
        case collapse
    }

    enum AnnotationAuthoringPreparationPhase: String {
        case dragSource = "drag-source"
        case inspect
        case scrollSource = "scroll-source"
        case selectSource = "select-source"
        case typePlain = "type-plain"
        case typePlainWhenReady = "type-plain-when-ready"
        case value
        case selection
    }

    enum AnnotationAuthoringRecoveryPhase: String {
        case alreadyAbsent
        case requestedAttachmentRemoval
    }

    struct AnnotationAuthoringRecoveryReport {
        let phase: AnnotationAuthoringRecoveryPhase
        let controlledScenarioID: String?
    }

    enum ComposerRecoveryPhase: String {
        case alreadyEmpty
        case selection
        case value
    }

    struct ComposerRecoveryReport {
        let scenarioID: String?
        let phase: ComposerRecoveryPhase
    }

    struct LiveValidationReport {
        let scenarioID: String
        let observedUTF16Length: Int
        let selectedRange: CFRange?
        let evidence: String
    }

    static var cataloguedComposerScenarioIDs: [String] {
        AXCodexScenarioCatalog.composerScenarios.map(\.id)
    }

    static func validateLiveScenario(
        identity: AXProbeArchiveIdentity,
        scenarioID: String,
        composerPhase: ComposerValidationPhase = .complete
    ) throws -> LiveValidationReport {
        try AXCodexLiveScenarioValidator.validateLiveScenario(
            identity: identity,
            scenarioID: scenarioID,
            composerPhase: composerPhase
        )
    }

    static func prepareCataloguedComposerScenario(
        scenarioID: String,
        phase: ComposerPreparationPhase
    ) throws -> CFRange? {
        try AXCodexComposerAutomation.prepareCataloguedComposerScenario(
            scenarioID: scenarioID,
            phase: phase
        )
    }

    static func validateCaptureIfCatalogued(
        archive: AXProbeArchive,
        result: LiveCaptureResult
    ) throws {
        try AXCodexArchiveScenarioValidator.validateCaptureIfCatalogued(
            archive: archive,
            result: result
        )
    }

    static func inspectCapturedAnnotationAuthoringScenario(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> String {
        try AXCodexArchiveScenarioValidator
            .inspectCapturedAnnotationAuthoringScenario(
                archive: archive,
                captureID: captureID
            )
    }

    static func markCaptureValidationFailure(
        archive: AXProbeArchive,
        captureID: String,
        error: Error
    ) throws {
        try AXCodexArchiveScenarioValidator.markCaptureValidationFailure(
            archive: archive,
            captureID: captureID,
            error: error
        )
    }

    static func inspectCapturedInlineCodeCommentsScenario(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> String {
        try AXCodexArchiveScenarioValidator
            .inspectCapturedInlineCodeCommentsScenario(
                archive: archive,
                captureID: captureID
            )
    }

    static func inspectCapturedMarkdownTableScenario(
        archive: AXProbeArchive,
        captureID: String
    ) throws -> String {
        try AXCodexArchiveScenarioValidator
            .inspectCapturedMarkdownTableScenario(
                archive: archive,
                captureID: captureID
            )
    }

    static func requestSafeEmptyComposerRecovery()
        throws -> ComposerRecoveryReport
    {
        try AXCodexComposerAutomation.requestSafeEmptyComposerRecovery()
    }

    static func prepareResponseAnnotations(
        phase: AnnotationPreparationPhase
    ) throws -> String {
        try AXCodexAnnotationAutomation.prepareResponseAnnotations(
            phase: phase
        )
    }

    static func prepareAnnotationAuthoring(
        phase: AnnotationAuthoringPreparationPhase,
        scenarioID: String?,
        waitMilliseconds: Int = 0,
        annotationCount: Int = 1
    ) throws -> String {
        try AXCodexAnnotationAutomation.prepareAnnotationAuthoring(
            phase: phase,
            scenarioID: scenarioID,
            waitMilliseconds: waitMilliseconds,
            annotationCount: annotationCount
        )
    }

    static func requestSafeAnnotationAuthoringRecovery()
        throws -> AnnotationAuthoringRecoveryReport
    {
        try AXCodexAnnotationAutomation
            .requestSafeAnnotationAuthoringRecovery()
    }
}
