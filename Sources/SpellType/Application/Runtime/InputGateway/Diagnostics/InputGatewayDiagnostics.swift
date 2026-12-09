import Foundation
import SpellTypeDiagnostics
import SpellTypeInputEvents

enum InputGatewayDiagnostics {
    private static let subsystem = "input"

    static var isEnabled: Bool {
        #if DEBUG
        DevelopmentDiagnostics.shared.isRecordingEnabled()
        #else
        false
        #endif
    }

    static func nextTraceId(prefix: String) -> String {
        #if DEBUG
        guard isEnabled else { return "\(prefix)-disabled" }
        return DevelopmentDiagnostics.shared.nextTraceId(prefix: prefix)
        #else
        return DevelopmentDiagnostics.shared.nextTraceId(prefix: prefix)
        #endif
    }

    static func beginSpan(
        _ name: String,
        traceId: String? = nil,
        appBundleId: String? = nil,
        budgetMs: @autoclosure () -> Double? = nil,
        fields: @autoclosure () -> [String: String] = [:]
    ) -> DevelopmentDiagnosticSpan {
        #if DEBUG
        guard isEnabled else {
            return DevelopmentDiagnostics.shared.beginSpan(name, subsystem: subsystem)
        }
        return DevelopmentDiagnostics.shared.beginSpan(
            name,
            subsystem: subsystem,
            traceId: traceId,
            appBundleId: appBundleId,
            budgetMs: budgetMs(),
            fields: fields()
        )
        #else
        _ = traceId
        _ = appBundleId
        _ = budgetMs
        _ = fields
        return DevelopmentDiagnostics.shared.beginSpan(name, subsystem: subsystem)
        #endif
    }

    static func record(
        _ name: String,
        traceId: String? = nil,
        appBundleId: String? = nil,
        fields: @autoclosure () -> [String: String] = [:],
        includeResource: Bool = false
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: name,
            subsystem: subsystem,
            traceId: traceId,
            appBundleId: appBundleId,
            fields: fields(),
            includeResource: includeResource
        ))
        #else
        _ = name
        _ = traceId
        _ = appBundleId
        _ = fields
        _ = includeResource
        #endif
    }

    @MainActor
    static func withCurrentTrace<T>(
        _ traceId: String,
        operation: () async -> T
    ) async -> T {
        #if DEBUG
        await DevelopmentDiagnosticTrace.$currentTraceId.withValue(traceId) {
            await operation()
        }
        #else
        _ = traceId
        return await operation()
        #endif
    }

    static func keystroke(_ event: KeystrokeEvent) -> [String: String] {
        var fields: [String: String] = [
            "eventType": keystrokeType(event),
            "keyCode": "\(event.keyCode)",
            "affectsTextEntry": "\(event.affectsTextEntry)",
            "modifiersRawValue": "\(event.modifiers.rawValue)",
        ]
        if let characters = event.characters {
            fields["characters"] = characters
        }
        if let tapDelayMs = event.tapDeliveryDelayMs {
            fields["tapDelayMs"] = String(format: "%.2f", tapDelayMs)
        }
        if let sourceTimestampUptimeNanoseconds =
            event.sourceTimestampUptimeNanoseconds {
            fields["sourceTimestampUptimeNanoseconds"] = String(
                sourceTimestampUptimeNanoseconds
            )
        }
        if let capturedUptimeNanoseconds = event.capturedUptimeNanoseconds {
            fields["capturedUptimeNanoseconds"] = String(
                capturedUptimeNanoseconds
            )
        }
        if let targetProcessIdentifier = event.targetProcessIdentifier {
            fields["targetPid"] = "\(targetProcessIdentifier)"
        }
        return fields
    }

    static func keystrokeType(_ event: KeystrokeEvent) -> String {
        switch event.type {
        case .character:
            return "character"
        case .backspace:
            return "backspace"
        case .enter:
            return "enter"
        case .tab:
            return "tab"
        case .escape:
            return "escape"
        case .navigation(let direction):
            switch direction {
            case .left: return "navigation.left"
            case .right: return "navigation.right"
            case .up: return "navigation.up"
            case .down: return "navigation.down"
            case .home: return "navigation.home"
            case .end: return "navigation.end"
            case .pageUp: return "navigation.pageUp"
            case .pageDown: return "navigation.pageDown"
            }
        case .modifier:
            return "modifier"
        case .systemKey:
            return "systemKey"
        }
    }
}
