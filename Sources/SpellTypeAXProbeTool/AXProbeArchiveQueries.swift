import Foundation

extension AXProbeArchive {
    func printStatus() throws {
        let metadata = try database.keyValues("SELECT key, value FROM archive_metadata ORDER BY key")
        print("Archive: \(databasePath.path)")
        for key in ["appName", "bundleId", "surfaceId", "schemaVersion"] {
            if let value = metadata[key] {
                print("\(key): \(value)")
            }
        }
        let coverage = try coverageRows(onlyMissing: false)
        let missing = coverage.filter {
            $0.required && ($0.latestCaptureID == nil || $0.isStale || $0.status == "incomplete")
        }
        print("scenarios: \(coverage.count)")
        print("requiredScenariosMissingOrStale: \(missing.count)")
        guard let capture = try latestCapture(scenarioID: nil) else {
            print("latestCapture: none")
            return
        }
        print("latestCapture: \(capture.id)")
        print("scenario: \(capture.scenarioID ?? "")")
        print("status: \(capture.status)")
        if let incompleteReason = capture.incompleteReason, !incompleteReason.isEmpty {
            print("incompleteReason: \(incompleteReason)")
        }
        print("capturedAt: \(capture.capturedAt)")
        print("expiresAt: \(capture.expiresAt)")
        print("freshness: \(capture.freshnessDescription)")
        printVersionComparison(capture)
    }

    func printScenarioPlan() throws {
        try ensureScenarioPlan()
        let rows = try database.rows(
            """
            SELECT id, label, required, instructions
            FROM scenarios
            ORDER BY required DESC, id
            """
        )
        for row in rows {
            let required = row[2] == "1" ? "required" : "optional"
            print("\(row[0] ?? "?") [\(required)] \(row[1] ?? "")")
            if let instructions = row[3], !instructions.isEmpty {
                print("  \(instructions)")
            }
        }
    }

    func printCoverage(onlyMissing: Bool) throws {
        try ensureScenarioPlan()
        let rows = try coverageRows(onlyMissing: onlyMissing)
        if onlyMissing, rows.isEmpty {
            print("missing: 0")
            print("all required scenarios are fresh and complete")
            return
        }
        for row in rows {
            let freshness: String
            if row.latestCaptureID == nil {
                freshness = "missing"
            } else {
                freshness = row.freshnessDescription
            }
            let status = row.status ?? "missing"
            print("\(row.scenarioID): \(freshness) status=\(status) capture=\(row.latestCaptureID ?? "")")
            if row.hasAppVersionMismatch {
                print(
                    "  appVersion: captured=\(row.capturedAppVersion ?? "unknown") "
                        + "installed=\(row.installedAppVersion ?? "unknown")"
                )
            }
            if let reason = row.incompleteReason, !reason.isEmpty {
                print("  incomplete: \(reason)")
            }
            if row.latestCaptureID == nil, !row.instructions.isEmpty {
                print("  \(row.instructions)")
            }
        }
    }

    func printSummary(scenarioID: String?) throws {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        printCaptureHeader(capture)
        let counts = try database.keyValues(
            """
            SELECT 'nodes' key, CAST(COUNT(*) AS TEXT) value FROM nodes WHERE capture_id = ?
            UNION ALL SELECT 'attributes', CAST(COUNT(*) AS TEXT) FROM attributes WHERE capture_id = ?
            UNION ALL SELECT 'parameterizedAttributes', CAST(COUNT(*) AS TEXT) FROM parameterized_attributes WHERE capture_id = ?
            UNION ALL SELECT 'actions', CAST(COUNT(*) AS TEXT) FROM actions WHERE capture_id = ?
            UNION ALL SELECT 'textSurfaces', CAST(COUNT(*) AS TEXT) FROM text_surfaces WHERE capture_id = ?
            UNION ALL SELECT 'caretGeometry', CAST(COUNT(*) AS TEXT) FROM caret_geometry WHERE capture_id = ?
            UNION ALL SELECT 'lineGeometry', CAST(COUNT(*) AS TEXT) FROM line_geometry WHERE capture_id = ?
            UNION ALL SELECT 'windows', CAST(COUNT(*) AS TEXT) FROM windows WHERE capture_id = ?
            UNION ALL SELECT 'capabilities', CAST(COUNT(*) AS TEXT) FROM capabilities WHERE capture_id = ?
            """,
            Array(repeating: capture.id, count: 9)
        )
        for key in ["nodes", "attributes", "parameterizedAttributes", "actions", "textSurfaces", "caretGeometry", "lineGeometry", "windows", "capabilities"] {
            print("\(key): \(counts[key] ?? "0")")
        }
    }

    func printTree(scenarioID: String?) throws {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        printCaptureHeader(capture)
        let rows = try database.rows(
            """
            SELECT node_id, parent_node_id, role, COALESCE(subrole, ''), COALESCE(identifier, ''),
                   COALESCE(dom_identifier, ''), COALESCE(title, ''), COALESCE(description, ''),
                   depth, child_index
            FROM nodes
            WHERE capture_id = ?
            ORDER BY depth, parent_node_id, child_index, node_id
            """,
            [capture.id]
        )
        for row in rows {
            let depth = Int(row[8] ?? "0") ?? 0
            let indent = String(repeating: "  ", count: depth)
            var parts = ["\(indent)- \(row[0] ?? "?")", row[2] ?? "?"]
            if let identifier = row[4], !identifier.isEmpty { parts.append("id=\(identifier)") }
            if let domID = row[5], !domID.isEmpty { parts.append("dom=\(domID)") }
            if let title = row[6], !title.isEmpty { parts.append("title=\(title)") }
            if let description = row[7], !description.isEmpty { parts.append("desc=\(description)") }
            print(parts.joined(separator: " "))
        }
    }

    func printAttributes(nodeID: String?, scenarioID: String?) throws {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        printCaptureHeader(capture)
        let rows: [[String?]]
        if let nodeID {
            rows = try database.rows(
                """
                SELECT node_id, name, status, COALESCE(value_kind, ''), COALESCE(value_text, ''),
                       COALESCE(CAST(value_length AS TEXT), ''), is_truncated,
                       COALESCE(full_value_path, '')
                FROM attributes
                WHERE capture_id = ? AND node_id = ?
                ORDER BY name
                """,
                [capture.id, nodeID]
            )
        } else {
            rows = try database.rows(
                """
                SELECT node_id, name, status, COALESCE(value_kind, ''), COALESCE(value_text, ''),
                       COALESCE(CAST(value_length AS TEXT), ''), is_truncated,
                       COALESCE(full_value_path, '')
                FROM attributes
                WHERE capture_id = ?
                ORDER BY node_id, name
                """,
                [capture.id]
            )
        }
        for row in rows {
            let truncated = row[6] == "1" ? " truncated=true" : ""
            let fullPath = (row[7] ?? "").isEmpty ? "" : " full=\(row[7] ?? "")"
            print("\(row[0] ?? "?").\(row[1] ?? "?") [\(row[2] ?? "?") \(row[3] ?? "") len=\(row[5] ?? "")\(truncated)\(fullPath)] \(row[4] ?? "")")
        }
    }

    func printTextSurfaces(scenarioID: String?) throws {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        printCaptureHeader(capture)
        let rows = try database.rows(
            """
            SELECT node_id, value_readable, value_settable,
                   COALESCE(CAST(selected_range_location AS TEXT), ''),
                   COALESCE(CAST(selected_range_length AS TEXT), ''),
                   COALESCE(CAST(visible_range_location AS TEXT), ''),
                   COALESCE(CAST(visible_range_length AS TEXT), ''),
                   COALESCE(CAST(number_of_characters AS TEXT), ''),
                   COALESCE(placeholder_text, ''),
                   COALESCE(observed_text, ''),
                   COALESCE(CAST(observed_text_length AS TEXT), ''),
                   observed_text_is_truncated,
                   COALESCE(observed_text_full_value_path, '')
            FROM text_surfaces
            WHERE capture_id = ?
            ORDER BY node_id
            """,
            [capture.id]
        )
        for row in rows {
            print(
                """
                \(row[0] ?? "?"): readable=\(row[1] ?? "?") settable=\(row[2] ?? "?") selected=\(row[3] ?? "")+\(row[4] ?? "") visible=\(row[5] ?? "")+\(row[6] ?? "") chars=\(row[7] ?? "") placeholder=\(row[8] ?? "nil")
                  text len=\(row[10] ?? "") truncated=\(row[11] ?? "0") full=\(row[12] ?? "")
                  text: \(row[9] ?? "")
                """
            )
        }
    }

    func printWindows(scenarioID: String?) throws {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        printCaptureHeader(capture)
        let rows = try database.rows(
            """
            SELECT window_index, node_id, COALESCE(title, ''), COALESCE(role, ''),
                   COALESCE(subrole, ''), is_focused,
                   COALESCE(CAST(frame_x AS TEXT), ''), COALESCE(CAST(frame_y AS TEXT), ''),
                   COALESCE(CAST(frame_width AS TEXT), ''), COALESCE(CAST(frame_height AS TEXT), '')
            FROM windows
            WHERE capture_id = ?
            ORDER BY window_index
            """,
            [capture.id]
        )
        for row in rows {
            let focused = row[5] == "1" ? " focused=true" : ""
            print(
                """
                #\(row[0] ?? "?") \(row[1] ?? "?")\(focused) role=\(row[3] ?? "") subrole=\(row[4] ?? "") title=\(row[2] ?? "")
                  frame=(\(row[6] ?? ""),\(row[7] ?? ""),\(row[8] ?? "")x\(row[9] ?? ""))
                """
            )
        }
    }

    func printActions(scenarioID: String?) throws {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        printCaptureHeader(capture)
        let rows = try database.rows(
            """
            SELECT node_id, name
            FROM actions
            WHERE capture_id = ?
            ORDER BY node_id, name
            """,
            [capture.id]
        )
        for row in rows {
            print("\(row[0] ?? "?").\(row[1] ?? "?")")
        }
    }

    func printCaretGeometry(scenarioID: String?) throws {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        printCaptureHeader(capture)
        let rows = try database.rows(
            """
            SELECT node_id, source, status,
                   COALESCE(CAST(range_location AS TEXT), ''),
                   COALESCE(CAST(range_length AS TEXT), ''),
                   COALESCE(CAST(marker_index AS TEXT), ''),
                   COALESCE(CAST(line_number AS TEXT), ''),
                   COALESCE(CAST(x AS TEXT), ''), COALESCE(CAST(y AS TEXT), ''),
                   COALESCE(CAST(width AS TEXT), ''), COALESCE(CAST(height AS TEXT), ''),
                   COALESCE(evidence, '')
            FROM caret_geometry
            WHERE capture_id = ?
            ORDER BY node_id, source
            """,
            [capture.id]
        )
        for row in rows {
            print("\(row[0] ?? "?") source=\(row[1] ?? "?") status=\(row[2] ?? "?") range=\(row[3] ?? "")+\(row[4] ?? "") marker=\(row[5] ?? "") line=\(row[6] ?? "") rect=(\(row[7] ?? ""),\(row[8] ?? ""),\(row[9] ?? "")x\(row[10] ?? ""))")
            if let evidence = row[11], !evidence.isEmpty {
                print("  evidence: \(evidence)")
            }
        }
    }

    func printLineGeometry(scenarioID: String?) throws {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        printCaptureHeader(capture)
        let rows = try database.rows(
            """
            SELECT node_id, line_number, status,
                   COALESCE(CAST(range_location AS TEXT), ''),
                   COALESCE(CAST(range_length AS TEXT), ''),
                   COALESCE(CAST(x AS TEXT), ''), COALESCE(CAST(y AS TEXT), ''),
                   COALESCE(CAST(width AS TEXT), ''), COALESCE(CAST(height AS TEXT), ''),
                   COALESCE(evidence, '')
            FROM line_geometry
            WHERE capture_id = ?
            ORDER BY node_id, line_number
            """,
            [capture.id]
        )
        for row in rows {
            print("\(row[0] ?? "?") line=\(row[1] ?? "?") status=\(row[2] ?? "?") range=\(row[3] ?? "")+\(row[4] ?? "") rect=(\(row[5] ?? ""),\(row[6] ?? ""),\(row[7] ?? "")x\(row[8] ?? ""))")
            if let evidence = row[9], !evidence.isEmpty {
                print("  evidence: \(evidence)")
            }
        }
    }

    func printCapabilities(scenarioID: String?) throws {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        printCaptureHeader(capture)
        let rows = try database.rows(
            """
            SELECT name, status, COALESCE(evidence_node_id, ''), COALESCE(evidence, '')
            FROM capabilities
            WHERE capture_id = ?
            ORDER BY name
            """,
            [capture.id]
        )
        for row in rows {
            print("\(row[0] ?? "?"): \(row[1] ?? "?") node=\(row[2] ?? "")")
            if let evidence = row[3], !evidence.isEmpty {
                print("  evidence: \(evidence)")
            }
        }
    }

    func printStaleness(scenarioID: String?) throws -> Bool {
        let capture = try requireLatestCapture(scenarioID: scenarioID)
        print("capture: \(capture.id)")
        print("scenario: \(capture.scenarioID ?? "")")
        print("status: \(capture.status)")
        print("capturedAt: \(capture.capturedAt)")
        print("expiresAt: \(capture.expiresAt)")
        print("freshness: \(capture.freshnessDescription)")
        printVersionComparison(capture)
        return capture.isStale || capture.status == "incomplete"
    }

    struct CaptureRecord {
        let id: String
        let capturedAt: String
        let expiresAt: String
        let workflow: String
        let scenarioID: String?
        let scenarioLabel: String?
        let status: String
        let incompleteReason: String?
        let capturedAppVersion: String?
        let installedAppVersion: String?
        let isExpired: Bool
        let hasAppVersionMismatch: Bool

        var isStale: Bool {
            isExpired || hasAppVersionMismatch
        }

        var freshnessDescription: String {
            if isExpired {
                return "expired"
            }
            if hasAppVersionMismatch {
                return "app-version-mismatch"
            }
            return "fresh"
        }
    }

    struct CoverageRow {
        let scenarioID: String
        let label: String
        let instructions: String
        let required: Bool
        let latestCaptureID: String?
        let status: String?
        let incompleteReason: String?
        let capturedAppVersion: String?
        let installedAppVersion: String?
        let isExpired: Bool
        let hasAppVersionMismatch: Bool

        var isStale: Bool {
            isExpired || hasAppVersionMismatch
        }

        var freshnessDescription: String {
            if isExpired {
                return "expired"
            }
            if hasAppVersionMismatch {
                return "app-version-mismatch"
            }
            return "fresh"
        }
    }

    func latestCapture(
        scenarioID: String?,
        installedAppVersionProvider: AXProbeInstalledAppVersionProvider =
            AXProbeInstalledApplicationVersion.version(bundleIdentifier:)
    ) throws -> CaptureRecord? {
        let rows: [[String?]]
        if let scenarioID {
            rows = try database.rows(
                """
                SELECT id, captured_at, expires_at, workflow, scenario_id, scenario_label,
                       status, COALESCE(incomplete_reason, ''), app_version
                FROM captures
                WHERE scenario_id = ?
                ORDER BY captured_at DESC
                LIMIT 1
                """,
                [scenarioID]
            )
        } else {
            rows = try database.rows(
                """
                SELECT id, captured_at, expires_at, workflow, scenario_id, scenario_label,
                       status, COALESCE(incomplete_reason, ''), app_version
                FROM captures
                ORDER BY captured_at DESC
                LIMIT 1
                """
            )
        }
        guard let row = rows.first,
              let id = row[0],
              let capturedAt = row[1],
              let expiresAt = row[2],
              let workflow = row[3],
              let status = row[6] else {
            return nil
        }
        let expiration = isoFormatter.date(from: expiresAt)
        let capturedAppVersion = row[8]?.nilIfEmpty
        let installedAppVersion = installedAppVersionProvider(identity.bundleId)?.nilIfEmpty
        return CaptureRecord(
            id: id,
            capturedAt: capturedAt,
            expiresAt: expiresAt,
            workflow: workflow,
            scenarioID: row[4],
            scenarioLabel: row[5],
            status: status,
            incompleteReason: row[7]?.nilIfEmpty,
            capturedAppVersion: capturedAppVersion,
            installedAppVersion: installedAppVersion,
            isExpired: expiration.map { $0 < Date() } ?? true,
            hasAppVersionMismatch: AXProbeInstalledApplicationVersion.isMismatch(
                capturedVersion: capturedAppVersion,
                installedVersion: installedAppVersion
            )
        )
    }

    func requireLatestCapture(
        scenarioID: String?,
        installedAppVersionProvider: AXProbeInstalledAppVersionProvider =
            AXProbeInstalledApplicationVersion.version(bundleIdentifier:)
    ) throws -> CaptureRecord {
        guard let capture = try latestCapture(
            scenarioID: scenarioID,
            installedAppVersionProvider: installedAppVersionProvider
        ) else {
            if let scenarioID {
                throw AXProbeToolError("archive has no captures for scenario \(scenarioID)", exitCode: 2)
            }
            throw AXProbeToolError("archive has no captures", exitCode: 2)
        }
        return capture
    }

    func coverageRows(
        onlyMissing: Bool,
        installedAppVersionProvider: AXProbeInstalledAppVersionProvider =
            AXProbeInstalledApplicationVersion.version(bundleIdentifier:)
    ) throws -> [CoverageRow] {
        try ensureScenarioPlan()
        let installedAppVersion = installedAppVersionProvider(identity.bundleId)?.nilIfEmpty
        let rows = try database.rows(
            """
            SELECT s.id, s.label, s.instructions, s.required, c.id, c.status,
                   COALESCE(c.incomplete_reason, ''), c.expires_at, c.app_version
            FROM scenarios s
            LEFT JOIN captures c ON c.id = (
              SELECT id FROM captures
              WHERE scenario_id = s.id
              ORDER BY captured_at DESC
              LIMIT 1
            )
            ORDER BY s.required DESC, s.id
            """
        )
        let mapped = rows.map { row -> CoverageRow in
            let expiresAt = row[7]
            let expired = expiresAt.flatMap { isoFormatter.date(from: $0) }.map { $0 < Date() } ?? true
            let capturedAppVersion = row[8]?.nilIfEmpty
            return CoverageRow(
                scenarioID: row[0] ?? "?",
                label: row[1] ?? "",
                instructions: row[2] ?? "",
                required: row[3] == "1",
                latestCaptureID: row[4],
                status: row[5],
                incompleteReason: row[6]?.nilIfEmpty,
                capturedAppVersion: capturedAppVersion,
                installedAppVersion: installedAppVersion,
                isExpired: row[4] == nil ? true : expired,
                hasAppVersionMismatch: row[4] != nil
                    && AXProbeInstalledApplicationVersion.isMismatch(
                        capturedVersion: capturedAppVersion,
                        installedVersion: installedAppVersion
                    )
            )
        }
        guard onlyMissing else { return mapped }
        return mapped.filter {
            $0.required && ($0.latestCaptureID == nil || $0.isStale || $0.status == "incomplete")
        }
    }

    func printCaptureHeader(_ capture: CaptureRecord) {
        print("capture: \(capture.id)")
        print("workflow: \(capture.workflow)")
        if let scenarioID = capture.scenarioID {
            print("scenario: \(scenarioID)")
        }
        print("status: \(capture.status)")
        if let incompleteReason = capture.incompleteReason {
            print("incompleteReason: \(incompleteReason)")
        }
        print("freshness: \(capture.freshnessDescription)")
        printVersionComparison(capture)
    }

    private func printVersionComparison(_ capture: CaptureRecord) {
        guard capture.hasAppVersionMismatch else { return }
        print("capturedAppVersion: \(capture.capturedAppVersion ?? "unknown")")
        print("installedAppVersion: \(capture.installedAppVersion ?? "unknown")")
    }
}
