import Foundation

final class AXProbeArchive {
    let identity: AXProbeArchiveIdentity
    let databasePath: URL
    let database: SQLiteDatabase
    let isoFormatter = ISO8601DateFormatter()

    static func open(identity: AXProbeArchiveIdentity, appName: String?) throws -> AXProbeArchive {
        let path = archivePath(for: identity)
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let database = try SQLiteDatabase(path: path.path)
        let archive = AXProbeArchive(identity: identity, databasePath: path, database: database)
        try archive.bootstrap(appName: appName)
        return archive
    }

    static func openExisting(identity: AXProbeArchiveIdentity) throws -> AXProbeArchive {
        let path = archivePath(for: identity)
        guard FileManager.default.fileExists(atPath: path.path) else {
            throw AXProbeToolError("archive not found at \(path.path)", exitCode: 2)
        }
        let database = try SQLiteDatabase(path: path.path)
        let archive = AXProbeArchive(identity: identity, databasePath: path, database: database)
        try archive.bootstrap(appName: nil)
        return archive
    }

    private static func archiveRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["SPELLTYPE_AX_PROBE_HOME"]?.nilIfEmpty {
            return URL(fileURLWithPath: NSString(string: override).expandingTildeInPath)
        }
        return projectRoot()
            .appendingPathComponent(".spelltype-ax-probe")
            .appendingPathComponent("AXProbeArchive")
    }

    private static func projectRoot() -> URL {
        let fileManager = FileManager.default
        var directory = URL(fileURLWithPath: fileManager.currentDirectoryPath)
        while true {
            if fileManager.fileExists(atPath: directory.appendingPathComponent("project.yml").path) {
                return directory
            }
            let parent = directory.deletingLastPathComponent()
            guard parent.path != directory.path else {
                return URL(fileURLWithPath: fileManager.currentDirectoryPath)
            }
            directory = parent
        }
    }

    private static func archivePath(for identity: AXProbeArchiveIdentity) -> URL {
        archiveRoot()
            .appendingPathComponent(identity.safeBundleId)
            .appendingPathComponent(identity.safeSurfaceId)
            .appendingPathComponent("archive.sqlite")
    }

    private init(identity: AXProbeArchiveIdentity, databasePath: URL, database: SQLiteDatabase) {
        self.identity = identity
        self.databasePath = databasePath
        self.database = database
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    func bootstrap() throws {
        try bootstrap(appName: nil)
    }

    private func bootstrap(appName: String?) throws {
        try database.exec("PRAGMA foreign_keys = ON")
        try database.exec("PRAGMA journal_mode = WAL")
        try createSchema()
        try setMetadata("schemaVersion", "\(schemaVersion)")
        try setMetadata("bundleId", identity.bundleId)
        try setMetadata("surfaceId", identity.surfaceId)
        if let appName {
            try setMetadata("appName", appName)
        }
    }

    private func createSchema() throws {
        try database.exec(
            """
            CREATE TABLE IF NOT EXISTS archive_metadata (
              key TEXT PRIMARY KEY NOT NULL,
              value TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS scenarios (
              id TEXT PRIMARY KEY NOT NULL,
              label TEXT NOT NULL,
              instructions TEXT NOT NULL,
              required INTEGER NOT NULL DEFAULT 1,
              planned_at TEXT NOT NULL,
              updated_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS captures (
              id TEXT PRIMARY KEY NOT NULL,
              bundle_id TEXT NOT NULL,
              surface_id TEXT NOT NULL,
              app_name TEXT,
              app_version TEXT,
              actual_bundle_id TEXT,
              os_version TEXT NOT NULL,
              workflow TEXT NOT NULL,
              scenario_id TEXT,
              scenario_label TEXT,
              capture_scope TEXT NOT NULL DEFAULT 'all-windows',
              focused_node_id TEXT,
              root_node_id TEXT,
              status TEXT NOT NULL DEFAULT 'complete',
              incomplete_reason TEXT,
              max_depth INTEGER,
              node_budget INTEGER,
              children_limit INTEGER,
              captured_at TEXT NOT NULL,
              expires_at TEXT NOT NULL,
              schema_version INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS nodes (
              capture_id TEXT NOT NULL,
              node_id TEXT NOT NULL,
              parent_node_id TEXT,
              role TEXT NOT NULL,
              subrole TEXT,
              identifier TEXT,
              dom_identifier TEXT,
              title TEXT,
              description TEXT,
              value_text TEXT,
              depth INTEGER NOT NULL,
              child_index INTEGER NOT NULL,
              frame_x REAL,
              frame_y REAL,
              frame_width REAL,
              frame_height REAL,
              PRIMARY KEY (capture_id, node_id),
              FOREIGN KEY (capture_id) REFERENCES captures(id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS edges (
              capture_id TEXT NOT NULL,
              parent_node_id TEXT NOT NULL,
              child_node_id TEXT NOT NULL,
              child_index INTEGER NOT NULL,
              source_attribute TEXT,
              PRIMARY KEY (capture_id, parent_node_id, child_node_id),
              FOREIGN KEY (capture_id) REFERENCES captures(id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS attributes (
              capture_id TEXT NOT NULL,
              node_id TEXT NOT NULL,
              name TEXT NOT NULL,
              status TEXT NOT NULL,
              value_kind TEXT,
              value_text TEXT,
              value_length INTEGER,
              is_truncated INTEGER NOT NULL DEFAULT 0,
              full_value_path TEXT,
              PRIMARY KEY (capture_id, node_id, name),
              FOREIGN KEY (capture_id, node_id) REFERENCES nodes(capture_id, node_id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS parameterized_attributes (
              capture_id TEXT NOT NULL,
              node_id TEXT NOT NULL,
              name TEXT NOT NULL,
              input_kind TEXT NOT NULL,
              input_label TEXT,
              input_value TEXT,
              status TEXT NOT NULL,
              result_kind TEXT,
              result_text TEXT,
              result_length INTEGER,
              is_truncated INTEGER NOT NULL DEFAULT 0,
              full_value_path TEXT,
              FOREIGN KEY (capture_id, node_id) REFERENCES nodes(capture_id, node_id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS actions (
              capture_id TEXT NOT NULL,
              node_id TEXT NOT NULL,
              name TEXT NOT NULL,
              PRIMARY KEY (capture_id, node_id, name),
              FOREIGN KEY (capture_id, node_id) REFERENCES nodes(capture_id, node_id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS windows (
              capture_id TEXT NOT NULL,
              window_index INTEGER NOT NULL,
              node_id TEXT NOT NULL,
              title TEXT,
              role TEXT,
              subrole TEXT,
              is_focused INTEGER NOT NULL DEFAULT 0,
              frame_x REAL,
              frame_y REAL,
              frame_width REAL,
              frame_height REAL,
              PRIMARY KEY (capture_id, window_index),
              FOREIGN KEY (capture_id, node_id) REFERENCES nodes(capture_id, node_id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS text_surfaces (
              capture_id TEXT NOT NULL,
              node_id TEXT NOT NULL,
              value_readable INTEGER NOT NULL,
              value_settable INTEGER NOT NULL,
              selected_range_location INTEGER,
              selected_range_length INTEGER,
              visible_range_location INTEGER,
              visible_range_length INTEGER,
              number_of_characters INTEGER,
              placeholder_text TEXT,
              observed_text TEXT,
              observed_text_length INTEGER,
              observed_text_is_truncated INTEGER NOT NULL DEFAULT 0,
              observed_text_full_value_path TEXT,
              PRIMARY KEY (capture_id, node_id),
              FOREIGN KEY (capture_id, node_id) REFERENCES nodes(capture_id, node_id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS caret_geometry (
              capture_id TEXT NOT NULL,
              node_id TEXT NOT NULL,
              source TEXT NOT NULL,
              range_location INTEGER,
              range_length INTEGER,
              marker_index INTEGER,
              line_number INTEGER,
              x REAL,
              y REAL,
              width REAL,
              height REAL,
              status TEXT NOT NULL,
              evidence TEXT,
              FOREIGN KEY (capture_id, node_id) REFERENCES nodes(capture_id, node_id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS line_geometry (
              capture_id TEXT NOT NULL,
              node_id TEXT NOT NULL,
              line_number INTEGER NOT NULL,
              range_location INTEGER,
              range_length INTEGER,
              x REAL,
              y REAL,
              width REAL,
              height REAL,
              status TEXT NOT NULL,
              evidence TEXT,
              PRIMARY KEY (capture_id, node_id, line_number),
              FOREIGN KEY (capture_id, node_id) REFERENCES nodes(capture_id, node_id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS capabilities (
              capture_id TEXT NOT NULL,
              name TEXT NOT NULL,
              status TEXT NOT NULL,
              evidence_node_id TEXT,
              evidence TEXT,
              PRIMARY KEY (capture_id, name),
              FOREIGN KEY (capture_id) REFERENCES captures(id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS cursor_ticks (
              capture_id TEXT NOT NULL,
              tick_index INTEGER NOT NULL,
              node_id TEXT NOT NULL,
              observed_at TEXT NOT NULL,
              selected_range_location INTEGER,
              selected_range_length INTEGER,
              marker_index INTEGER,
              cursor_x REAL,
              cursor_y REAL,
              evidence TEXT,
              PRIMARY KEY (capture_id, tick_index),
              FOREIGN KEY (capture_id, node_id) REFERENCES nodes(capture_id, node_id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS idx_nodes_role ON nodes(capture_id, role);
            CREATE INDEX IF NOT EXISTS idx_attrs_name ON attributes(capture_id, name);
            CREATE INDEX IF NOT EXISTS idx_caps_status ON capabilities(capture_id, status);
            CREATE INDEX IF NOT EXISTS idx_windows_capture ON windows(capture_id);
            CREATE INDEX IF NOT EXISTS idx_lines_capture ON line_geometry(capture_id);
            """
        )
        try ensureColumn(table: "captures", column: "actual_bundle_id", definition: "TEXT")
        try ensureColumn(table: "captures", column: "scenario_id", definition: "TEXT")
        try ensureColumn(table: "captures", column: "scenario_label", definition: "TEXT")
        try ensureColumn(table: "captures", column: "capture_scope", definition: "TEXT NOT NULL DEFAULT 'all-windows'")
        try ensureColumn(table: "captures", column: "focused_node_id", definition: "TEXT")
        try ensureColumn(table: "captures", column: "root_node_id", definition: "TEXT")
        try ensureColumn(table: "captures", column: "status", definition: "TEXT NOT NULL DEFAULT 'complete'")
        try ensureColumn(table: "captures", column: "incomplete_reason", definition: "TEXT")
        try ensureColumn(table: "captures", column: "max_depth", definition: "INTEGER")
        try ensureColumn(table: "captures", column: "node_budget", definition: "INTEGER")
        try ensureColumn(table: "captures", column: "children_limit", definition: "INTEGER")
        try ensureColumn(table: "edges", column: "source_attribute", definition: "TEXT")
        try ensureColumn(table: "text_surfaces", column: "observed_text_length", definition: "INTEGER")
        try ensureColumn(table: "text_surfaces", column: "observed_text_is_truncated", definition: "INTEGER NOT NULL DEFAULT 0")
        try ensureColumn(table: "text_surfaces", column: "observed_text_full_value_path", definition: "TEXT")
        try database.exec("CREATE INDEX IF NOT EXISTS idx_captures_scenario ON captures(scenario_id, captured_at)")
    }

    private func ensureColumn(table: String, column: String, definition: String) throws {
        let columns = try database.rows("PRAGMA table_info(\(table))")
        let hasColumn = columns.contains { row in
            row.count > 1 && row[1] == column
        }
        guard !hasColumn else { return }
        try database.exec("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }

    func setMetadata(_ key: String, _ value: String) throws {
        try database.run(
            "INSERT INTO archive_metadata(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            [key, value]
        )
    }

    func upsertScenario(_ scenario: AXProbeScenario) throws {
        let now = isoFormatter.string(from: Date())
        try database.run(
            """
            INSERT INTO scenarios(id, label, instructions, required, planned_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
              label = excluded.label,
              instructions = excluded.instructions,
              required = excluded.required,
              updated_at = excluded.updated_at
            """,
            [scenario.id, scenario.label, scenario.instructions, scenario.required, now, now]
        )
    }

    func ensureScenarioPlan() throws {
        let now = isoFormatter.string(from: Date())
        try database.run(
            "UPDATE scenarios SET required = 0, updated_at = ? WHERE required != 0",
            [now]
        )
        for scenario in AXProbeScenarioCatalog.scenarios(for: identity) {
            try upsertScenario(scenario)
        }
    }

    func scenario(id: String) -> AXProbeScenario {
        AXProbeScenarioCatalog.scenarios(for: identity).first { $0.id == id }
            ?? AXProbeScenario(
                id: id,
                label: id,
                instructions: "Ad-hoc scenario. Focus the intended app surface before capture.",
                required: false
            )
    }

    func defaultScenarioID() -> String {
        AXProbeScenarioCatalog.scenarios(for: identity).first?.id ?? "focused.default"
    }

    func insertCapture(
        id: String,
        appName: String,
        workflow: String,
        scenario: AXProbeScenario,
        captureScope: AXProbeCaptureScope,
        capturedAt: Date,
        expiresAt: Date,
        appVersion: String = "fixture",
        actualBundleID: String? = nil,
        maxDepth: Int? = nil,
        nodeBudget: Int? = nil,
        childrenLimit: Int? = nil
    ) throws {
        try upsertScenario(scenario)
        try database.run(
            """
            INSERT INTO captures(
              id, bundle_id, surface_id, app_name, app_version, actual_bundle_id,
              os_version, workflow, scenario_id, scenario_label, capture_scope,
              status, max_depth, node_budget, children_limit,
              captured_at, expires_at, schema_version
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                id,
                identity.bundleId,
                identity.surfaceId,
                appName,
                appVersion,
                actualBundleID,
                ProcessInfo.processInfo.operatingSystemVersionString,
                workflow,
                scenario.id,
                scenario.label,
                captureScope.rawValue,
                "running",
                maxDepth,
                nodeBudget,
                childrenLimit,
                isoFormatter.string(from: capturedAt),
                isoFormatter.string(from: expiresAt),
                schemaVersion,
            ]
        )
    }

    func updateCaptureCompletion(
        captureID: String,
        focusedNodeID: String?,
        rootNodeID: String?,
        status: String,
        incompleteReason: String?
    ) throws {
        try database.run(
            """
            UPDATE captures
            SET focused_node_id = ?, root_node_id = ?, status = ?, incomplete_reason = ?
            WHERE id = ?
            """,
            [focusedNodeID, rootNodeID, status, incompleteReason, captureID]
        )
    }
}
