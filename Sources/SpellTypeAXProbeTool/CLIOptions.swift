import Foundation

struct CLIOptions {
    private var values: [String: String] = [:]

    init(arguments: [String]) throws {
        var index = 0
        while index < arguments.count {
            let rawKey = arguments[index]
            guard rawKey.hasPrefix("--") else {
                throw AXProbeToolError("unexpected argument '\(rawKey)'", exitCode: 2)
            }
            let key = String(rawKey.dropFirst(2))
            let valueIndex = index + 1
            guard valueIndex < arguments.count else {
                throw AXProbeToolError("missing value for --\(key)", exitCode: 2)
            }
            let value = arguments[valueIndex]
            guard !value.hasPrefix("--") else {
                throw AXProbeToolError("missing value for --\(key)", exitCode: 2)
            }
            values[key] = value
            index += 2
        }
    }

    func value(_ key: String) -> String? {
        values[key]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    func requiredValue(_ key: String) throws -> String {
        guard let value = value(key) else {
            throw AXProbeToolError("missing --\(key)", exitCode: 2)
        }
        return value
    }

    /// Returns an exact command-line literal without trimming meaningful
    /// leading or trailing spaces.
    func literalValue(_ key: String) -> String? {
        guard let value = values[key], !value.isEmpty else {
            return nil
        }
        return value
    }

    func intValue(_ key: String, default defaultValue: Int) throws -> Int {
        guard let raw = value(key) else { return defaultValue }
        guard let value = Int(raw), value >= 0 else {
            throw AXProbeToolError("--\(key) must be a non-negative integer", exitCode: 2)
        }
        return value
    }

    func selectionLocationValue(
        _ key: String,
        default defaultValue: AXFocusedSelectionTool.SelectionLocation
    ) throws -> AXFocusedSelectionTool.SelectionLocation {
        guard let raw = value(key)?.lowercased() else { return defaultValue }
        if raw == "end" {
            return .textEnd
        }
        guard let location = Int(raw), location >= 0 else {
            throw AXProbeToolError("--\(key) must be a non-negative integer or 'end'", exitCode: 2)
        }
        return .absolute(location)
    }

    func boolValue(_ key: String, default defaultValue: Bool) throws -> Bool {
        guard let raw = value(key)?.lowercased() else { return defaultValue }
        switch raw {
        case "1", "true", "yes", "y": return true
        case "0", "false", "no", "n": return false
        default:
            throw AXProbeToolError("--\(key) must be true or false", exitCode: 2)
        }
    }

    func captureScope(default defaultValue: AXProbeCaptureScope = .allWindows) throws -> AXProbeCaptureScope {
        guard let raw = value("scope") else { return defaultValue }
        guard let scope = AXProbeCaptureScope(rawValue: raw) else {
            throw AXProbeToolError("--scope must be focused, focused-window, or all-windows", exitCode: 2)
        }
        return scope
    }

    func identity(defaults: AXProbeArchiveIdentity? = nil) throws -> AXProbeArchiveIdentity {
        let bundleId = value("bundle") ?? defaults?.bundleId
        let surfaceId = value("surface") ?? defaults?.surfaceId
        guard let bundleId else {
            throw AXProbeToolError("missing --bundle", exitCode: 2)
        }
        guard let surfaceId else {
            throw AXProbeToolError("missing --surface", exitCode: 2)
        }
        return AXProbeArchiveIdentity(bundleId: bundleId, surfaceId: surfaceId)
    }

    func fixture() throws -> AXProbeFixture {
        guard let raw = value("fixture") else {
            throw AXProbeToolError("missing --fixture slack|teams|messages", exitCode: 2)
        }
        guard let fixture = AXProbeFixture(rawValue: raw) else {
            throw AXProbeToolError("unknown fixture '\(raw)'", exitCode: 2)
        }
        return fixture
    }

    func captureOptions(defaultScenarioID: String) throws -> AXProbeCaptureOptions {
        let scenarioID = value("scenario") ?? defaultScenarioID
        let workflow = value("workflow") ?? scenarioID
        return AXProbeCaptureOptions(
            scenarioID: scenarioID,
            workflow: workflow,
            maxDepth: try intValue("depth", default: defaultLiveCaptureDepth),
            nodeBudget: try intValue("node-budget", default: defaultLiveCaptureNodeBudget),
            childrenLimit: try intValue("children-limit", default: defaultLiveCaptureChildrenLimit),
            scope: try captureScope(),
            allowBundleMismatch: try boolValue("allow-bundle-mismatch", default: false)
        )
    }
}
