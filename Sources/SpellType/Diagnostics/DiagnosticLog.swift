import Darwin
import Dispatch
import Foundation
import os

/// Lightweight fallback text logger for local diagnostics.
/// When enabled, writes to ~/Library/Logs/SpellType-Community/diagnostic.log.
/// Structured `DevelopmentDiagnostics` records are the primary live-debugging
/// surface; this text log shares the Debug opt-in for structured diagnostics.
///
/// In Release builds, writes are always disabled so production users do not pay
/// for development diagnostics.
public actor DiagnosticLog {

    // MARK: - Singleton

    static let shared = DiagnosticLog()

    // MARK: - Properties

    /// Default log directory under the user's Library. Mirrors the docs:
    /// `~/Library/Logs/SpellType-Community`.
    static let defaultDirectory: String = NSHomeDirectory() + "/Library/Logs/SpellType-Community"

    /// Default log file name inside `defaultDirectory`.
    static let defaultFileName: String = "diagnostic.log"
    static let maxTextLogBytes: UInt64 = 5 * 1024 * 1024
    static let maxTextLogLineCharacters = 16 * 1024

    /// Absolute path to the log file. Fixed at init time so every write lands in
    /// the same place within an instance.
    private let logPath: String
    private let rotatedLogPath: String

    /// Absolute path to the log directory.
    private let directoryPath: String

    /// Reused formatter — DateFormatter is expensive to instantiate.
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    // MARK: - Initialization

    /// Shared-instance init — writes to the default log path under `~/Library/Logs`.
    private init() {
        self.init(directory: DiagnosticLog.defaultDirectory, fileName: DiagnosticLog.defaultFileName)
    }

    /// Creates an isolated logger at a custom directory and file name.
    internal init(directory: String, fileName: String = DiagnosticLog.defaultFileName) {
        self.directoryPath = directory
        self.logPath = directory + "/" + fileName
        self.rotatedLogPath = self.logPath + ".1"
    }

    // MARK: - Public API

    /// Static convenience method — delegates to `shared.log()`.
    /// Preserves the existing `DiagnosticLog.log(...)` call-site API.
    /// `nonisolated` so callers don't need `await`.
    nonisolated public static func log(_ message: @autoclosure () -> String) {
        guard DevelopmentDiagnosticsConfiguration.isEnabled else { return }
        let entry = message()
        Task { await shared.writeEntry(entry) }
    }

    /// Formats a log line with the instance's timestamp format.
    private func formatLine(_ message: String, at date: Date = Date()) -> String {
        let cappedMessage = cappedMessage(message)
        let timestamp = dateFormatter.string(from: date)
        return "[\(timestamp)] \(cappedMessage)\n"
    }

    private func cappedMessage(_ message: String) -> String {
        guard message.count > Self.maxTextLogLineCharacters else { return message }
        return String(message.prefix(Self.maxTextLogLineCharacters)) +
            "...[truncated length=\(message.count)]"
    }

    private func writeEntry(_ message: String) {
        let line = formatLine(message)
        guard let data = line.data(using: .utf8) else { return }
        try? FileManager.default.createDirectory(
            atPath: directoryPath,
            withIntermediateDirectories: true,
            attributes: nil
        )

        if FileManager.default.fileExists(atPath: logPath) {
            rotateLogIfNeeded(incomingBytes: UInt64(data.count))
            if let handle = FileHandle(forWritingAtPath: logPath) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            FileManager.default.createFile(atPath: logPath, contents: data)
        }
    }

    private func rotateLogIfNeeded(incomingBytes: UInt64) {
        guard Self.maxTextLogBytes > 0,
              let attributes = try? FileManager.default.attributesOfItem(atPath: logPath),
              let currentSize = attributes[.size] as? NSNumber,
              UInt64(truncating: currentSize) + incomingBytes > Self.maxTextLogBytes else {
            return
        }
        try? FileManager.default.removeItem(atPath: rotatedLogPath)
        try? FileManager.default.moveItem(atPath: logPath, toPath: rotatedLogPath)
    }
}

#if DEBUG
private final class DevelopmentDiagnosticsFileWriter: @unchecked Sendable {
    enum WritePurpose: Sendable {
        /// Canonical raw diagnostic facts and the identity of their run.
        case evidence

        /// Recomputable latest-state, report, or convenience output.
        case projection
    }

    private struct PendingWrite {
        var data: Data
        let purpose: WritePurpose
    }

    struct PerformanceSnapshot: Codable, Sendable {
        let queuedOperationLimit: Int
        let queuedOperationCount: Int
        let queuedEvidenceOperationCount: Int
        let queuedProjectionOperationCount: Int
        let maximumObservedQueuedOperationCount: Int
        let synchronousBackpressureCount: Int
        let pendingWriteByteLimit: Int
        let pendingWriteBytes: Int
        let pendingEvidenceWriteBytes: Int
        let pendingProjectionWriteBytes: Int
        let maximumObservedPendingWriteBytes: Int
        let batchFlushDelayMilliseconds: Int
        let batchFlushCount: Int
        let coalescedReplacementCount: Int
        let directoryLimitCheckByteInterval: UInt64
        let directoryLimitCheckTimeIntervalMilliseconds: UInt64
        let directoryLimitScanCount: Int
        let failedWriteCount: Int
        let failedWriteByteCount: UInt64
        let failedEvidenceWriteCount: Int
        let failedEvidenceWriteByteCount: UInt64
        let failedProjectionWriteCount: Int
        let failedProjectionWriteByteCount: UInt64
        let failedEncodingCount: Int
        let failedEvidenceEncodingCount: Int
        let failedProjectionEncodingCount: Int
        let failedRotationCount: Int
        let failedRotationByteCount: UInt64
        let failedPurgeCount: Int
        let failedPurgeByteCount: UInt64
        let evictionCount: Int
        let evictionByteCount: UInt64
        let evidenceEvictionCount: Int
        let evidenceEvictionByteCount: UInt64
        let projectionEvictionCount: Int
        let projectionEvictionByteCount: UInt64
        let queueOverflowDroppedWriteCount: Int
    }

    private struct RetentionIntegrityRecord: Codable, Sendable {
        let schemaVersion: Int
        let maximumDirectoryBytes: UInt64
        let bytesBeforeEnforcement: UInt64
        let bytesAfterEnforcement: UInt64
        let directoryLimitScanCount: Int
        let evictionCount: Int
        let evictionByteCount: UInt64
        let evidenceEvictionCount: Int
        let evidenceEvictionByteCount: UInt64
        let projectionEvictionCount: Int
        let projectionEvictionByteCount: UInt64
        let failedPurgeCount: Int
        let failedPurgeByteCount: UInt64
    }

    // The bounded operation queue applies backpressure only after it fills.
    // Per-file append order is preserved, replacement snapshots coalesce, and
    // the byte cap plus timer bound how long data can remain in memory.
    // Filesystem failures are counted because they can still lose evidence.
    private static let maximumQueuedOperationCount = 1_024
    private static let maximumPendingWriteBytes = 512 * 1_024
    private static let batchFlushDelayMilliseconds = 50
    private static let directoryLimitCheckByteInterval: UInt64 =
        1_024 * 1_024
    private static let directoryLimitCheckTimeIntervalNanoseconds: UInt64 =
        2_000_000_000
    private static let retentionIntegrityRecordBytes = 2 * 1_024

    private let directoryURL: URL
    private let fileManager: FileManager
    private let maxJSONLBytes: UInt64
    private let maxDirectoryBytes: UInt64
    private let queue: DispatchQueue
    private let asyncWrites: Bool
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let encoder: JSONEncoder
    private let performanceLock = NSLock()
    private var queuedOperationCount = 0
    private var queuedEvidenceOperationCount = 0
    private var queuedProjectionOperationCount = 0
    private var maximumObservedQueuedOperationCount = 0
    private var synchronousBackpressureCount = 0
    private var pendingWriteBytes = 0
    private var pendingEvidenceWriteBytes = 0
    private var pendingProjectionWriteBytes = 0
    private var maximumObservedPendingWriteBytes = 0
    private var batchFlushCount = 0
    private var coalescedReplacementCount = 0
    private var directoryLimitScanCount = 0
    private var failedWriteCount = 0
    private var failedWriteByteCount: UInt64 = 0
    private var failedEvidenceWriteCount = 0
    private var failedEvidenceWriteByteCount: UInt64 = 0
    private var failedProjectionWriteCount = 0
    private var failedProjectionWriteByteCount: UInt64 = 0
    private var failedEncodingCount = 0
    private var failedEvidenceEncodingCount = 0
    private var failedProjectionEncodingCount = 0
    private var failedRotationCount = 0
    private var failedRotationByteCount: UInt64 = 0
    private var failedPurgeCount = 0
    private var failedPurgeByteCount: UInt64 = 0
    private var evictionCount = 0
    private var evictionByteCount: UInt64 = 0
    private var evidenceEvictionCount = 0
    private var evidenceEvictionByteCount: UInt64 = 0
    private var projectionEvictionCount = 0
    private var projectionEvictionByteCount: UInt64 = 0
    private var pendingAppends: [String: PendingWrite] = [:]
    private var pendingReplacements: [String: PendingWrite] = [:]
    private var scheduledBatchFlushToken: UInt64?
    private var nextBatchFlushToken: UInt64 = 0
    private var bytesWrittenSinceDirectoryLimitCheck: UInt64 = 0
    private var lastDirectoryLimitCheckUptimeNanoseconds: UInt64?
    private var directoryLimitCheckRequired = true

    init(
        directoryURL: URL,
        fileManager: FileManager,
        maxJSONLBytes: UInt64,
        maxDirectoryBytes: UInt64,
        asyncWrites: Bool
    ) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
        self.maxJSONLBytes = maxJSONLBytes
        self.maxDirectoryBytes = maxDirectoryBytes
        self.asyncWrites = asyncWrites
        self.queue = DispatchQueue(label: "com.spelltype.development-diagnostics-writer", qos: .utility)
        self.queue.setSpecific(key: queueKey, value: 1)
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.sortedKeys]
    }

    func resetDirectory(
        preservingPreviousRunAt previousRunDirectoryURL: URL?
    ) -> Bool {
        // Settle the displaced run before moving it. A run interrupted by a
        // crash or hard restart reaches this path on the next launch just like
        // a normally finished run does.
        drainPendingWrites(enforceDirectoryLimit: false)

        if fileManager.fileExists(atPath: directoryURL.path),
           directoryContainsDiagnosticArtifacts(directoryURL) {
            guard let bytesBeforeEnforcement = directoryByteCount(
                directoryURL
            ) else {
                return false
            }
            enforceDirectoryLimitNow()
            guard preserveRetentionIntegrity(
                bytesBeforeEnforcement: bytesBeforeEnforcement
            ) else {
                return false
            }
        }
        resetPerformanceCounters()

        guard rotateCurrentRunIfNeeded(
            preservingPreviousRunAt: previousRunDirectoryURL
        ) else {
            // Never append a new run to evidence whose provenance could not be
            // preserved. The caller disables this recorder for the run.
            recordWriteResult(
                false,
                byteCount: 0,
                purpose: .evidence
            )
            return false
        }

        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
        } catch {
            recordWriteResult(
                false,
                byteCount: 0,
                purpose: .evidence
            )
            return false
        }
        bytesWrittenSinceDirectoryLimitCheck = 0
        lastDirectoryLimitCheckUptimeNanoseconds =
            DispatchTime.now().uptimeNanoseconds
        directoryLimitCheckRequired = false
        return true
    }

    private func preserveRetentionIntegrity(
        bytesBeforeEnforcement: UInt64
    ) -> Bool {
        guard let bytesAfterFirstEnforcement = directoryByteCount(
            directoryURL
        ) else {
            return false
        }
        guard writeRetentionIntegrityRecord(
            performance: performanceSnapshot(),
            bytesBeforeEnforcement: bytesBeforeEnforcement,
            bytesAfterEnforcement: bytesAfterFirstEnforcement
        ) else {
            return false
        }

        // The fixed-size sidecar participates in the same cap. A second pass
        // makes room for it, and rewriting the same byte count cannot grow the
        // retained directory after the final measurement.
        enforceDirectoryLimitNow()
        guard let finalBytes = directoryByteCount(directoryURL) else {
            return false
        }
        return writeRetentionIntegrityRecord(
            performance: performanceSnapshot(),
            bytesBeforeEnforcement: bytesBeforeEnforcement,
            bytesAfterEnforcement: finalBytes
        )
    }

    private func writeRetentionIntegrityRecord(
        performance: PerformanceSnapshot,
        bytesBeforeEnforcement: UInt64,
        bytesAfterEnforcement: UInt64
    ) -> Bool {
        let record = RetentionIntegrityRecord(
            schemaVersion: 1,
            maximumDirectoryBytes: maxDirectoryBytes,
            bytesBeforeEnforcement: bytesBeforeEnforcement,
            bytesAfterEnforcement: bytesAfterEnforcement,
            directoryLimitScanCount:
                performance.directoryLimitScanCount,
            evictionCount: performance.evictionCount,
            evictionByteCount: performance.evictionByteCount,
            evidenceEvictionCount:
                performance.evidenceEvictionCount,
            evidenceEvictionByteCount:
                performance.evidenceEvictionByteCount,
            projectionEvictionCount:
                performance.projectionEvictionCount,
            projectionEvictionByteCount:
                performance.projectionEvictionByteCount,
            failedPurgeCount: performance.failedPurgeCount,
            failedPurgeByteCount: performance.failedPurgeByteCount
        )
        guard var data = try? encoder.encode(record),
              data.count <= Self.retentionIntegrityRecordBytes else {
            return false
        }
        data.append(
            Data(
                repeating: 0x20,
                count: Self.retentionIntegrityRecordBytes - data.count
            )
        )
        return writeDataNow(
            data,
            to: "retention-integrity.json"
        )
    }

    private func rotateCurrentRunIfNeeded(
        preservingPreviousRunAt previousRunDirectoryURL: URL?
    ) -> Bool {
        guard fileManager.fileExists(atPath: directoryURL.path) else {
            return true
        }

        guard directoryContainsDiagnosticArtifacts(directoryURL) else {
            do {
                try fileManager.removeItem(at: directoryURL)
                return true
            } catch {
                return false
            }
        }

        guard let previousRunDirectoryURL else {
            do {
                try fileManager.removeItem(at: directoryURL)
                return true
            } catch {
                return false
            }
        }

        guard directoryFitsRetentionLimit(directoryURL) else {
            return false
        }

        let current = directoryURL.standardizedFileURL
        let previous = previousRunDirectoryURL.standardizedFileURL
        guard current != previous,
              current.deletingLastPathComponent() ==
                previous.deletingLastPathComponent() else {
            return false
        }

        do {
            try fileManager.createDirectory(
                at: previous.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
            if fileManager.fileExists(atPath: previous.path) {
                // The active directory is still intact at this point. If
                // removing the older retained run fails, stop without touching
                // the newer evidence.
                try fileManager.removeItem(at: previous)
            }
            // Both directories share a parent, so this is a same-volume rename
            // rather than a recursive copy on the app-launch path.
            try fileManager.moveItem(at: current, to: previous)
            return true
        } catch {
            return false
        }
    }

    private func directoryContainsDiagnosticArtifacts(_ directory: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) else {
            // An unreadable directory must be treated as evidence, not as an
            // empty directory that is safe to discard.
            return true
        }
        for case let url as URL in enumerator {
            do {
                if try url.resourceValues(forKeys: keys).isRegularFile == true {
                    return true
                }
            } catch {
                return true
            }
        }
        return false
    }

    private func directoryFitsRetentionLimit(_ directory: URL) -> Bool {
        guard maxDirectoryBytes > 0 else { return true }
        guard let totalBytes = directoryByteCount(directory) else {
            return false
        }
        return totalBytes <= maxDirectoryBytes
    }

    private func directoryByteCount(_ directory: URL) -> UInt64? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) else {
            return nil
        }
        var totalBytes: UInt64 = 0
        for case let url as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: keys)
            } catch {
                return nil
            }
            guard values.isRegularFile == true else { continue }
            totalBytes = addingWithoutOverflow(
                totalBytes,
                UInt64(values.fileSize ?? 0)
            )
        }
        return totalBytes
    }

    func createDirectoryIfNeeded() {
        try? fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
    }

    func appendDataLine(
        _ data: Data,
        to fileName: String,
        purpose: WritePurpose
    ) {
        appendDataLine(data, to: [fileName], purpose: purpose)
    }

    func appendDataLine(
        _ data: Data,
        to fileNames: [String],
        purpose: WritePurpose
    ) {
        let fileNames = uniqueFileNames(fileNames)
        guard !fileNames.isEmpty else { return }
        perform(purpose: purpose) { writer in
            var line = data
            line.append(0x0A)
            for fileName in fileNames {
                writer.enqueueAppendData(
                    line,
                    to: fileName,
                    purpose: purpose
                )
            }
        }
    }

    func appendJSONLine<T: Encodable & Sendable>(
        _ value: T,
        to fileName: String,
        purpose: WritePurpose
    ) {
        appendJSONLine(value, to: [fileName], purpose: purpose)
    }

    func appendJSONLine<T: Encodable & Sendable>(
        _ value: T,
        to fileNames: [String],
        purpose: WritePurpose
    ) {
        let fileNames = uniqueFileNames(fileNames)
        guard !fileNames.isEmpty else { return }
        perform(purpose: purpose) { writer in
            let data: Data
            do {
                data = try writer.encoder.encode(value)
            } catch {
                writer.recordEncodingFailure(purpose: purpose)
                return
            }
            var line = data
            line.append(0x0A)
            for fileName in fileNames {
                writer.enqueueAppendData(
                    line,
                    to: fileName,
                    purpose: purpose
                )
            }
        }
    }

    func writeJSONFile<T: Encodable & Sendable>(
        _ value: T,
        to fileName: String,
        purpose: WritePurpose
    ) {
        perform(purpose: purpose) { writer in
            let data: Data
            do {
                data = try writer.encoder.encode(value)
            } catch {
                writer.recordEncodingFailure(purpose: purpose)
                if purpose == .projection {
                    writer.invalidateStaleProjectionNow(
                        fileName: fileName
                    )
                }
                return
            }
            writer.enqueueReplacementData(
                data,
                to: fileName,
                purpose: purpose
            )
        }
    }

    func writeData(
        _ data: Data,
        to fileName: String,
        purpose: WritePurpose
    ) {
        perform(purpose: purpose) { writer in
            writer.flushPendingWritesNow(cancelScheduledFlush: false)
            writer.recordReplacementWriteResult(
                writer.writeDataNow(data, to: fileName),
                byteCount: UInt64(data.count),
                fileName: fileName,
                purpose: purpose
            )
        }
    }

    func appendText(
        _ text: String,
        to fileName: String,
        purpose: WritePurpose
    ) {
        guard let data = text.data(using: .utf8) else { return }
        perform(purpose: purpose) { writer in
            writer.enqueueAppendData(
                data,
                to: fileName,
                purpose: purpose
            )
        }
    }

    func writeText(
        _ text: String,
        to fileName: String,
        purpose: WritePurpose
    ) {
        guard let data = text.data(using: .utf8) else { return }
        perform(purpose: purpose) { writer in
            writer.enqueueReplacementData(
                data,
                to: fileName,
                purpose: purpose
            )
        }
    }

    func flush(enforceDirectoryLimit: Bool = true) {
        drainPendingWrites(
            enforceDirectoryLimit: enforceDirectoryLimit
        )
    }

    private func drainPendingWrites(enforceDirectoryLimit: Bool) {
        let flushOperation = {
            self.flushPendingWritesNow(cancelScheduledFlush: true)
            if enforceDirectoryLimit {
                self.enforceDirectoryLimitNow()
            }
        }
        if asyncWrites,
           DispatchQueue.getSpecific(key: queueKey) == nil {
            queue.sync(execute: flushOperation)
        } else {
            flushOperation()
        }
    }

    private func perform(
        purpose: WritePurpose,
        _ operation: @escaping @Sendable (
            DevelopmentDiagnosticsFileWriter
        ) -> Void
    ) {
        guard asyncWrites else {
            operation(self)
            return
        }
        performanceLock.lock()
        if queuedOperationCount < Self.maximumQueuedOperationCount {
            queuedOperationCount += 1
            incrementQueuedOperationCount(for: purpose)
            maximumObservedQueuedOperationCount = max(
                maximumObservedQueuedOperationCount,
                queuedOperationCount
            )
            performanceLock.unlock()
            queue.async { [self] in
                operation(self)
                performanceLock.lock()
                queuedOperationCount -= 1
                decrementQueuedOperationCount(for: purpose)
                performanceLock.unlock()
            }
            return
        }
        synchronousBackpressureCount += 1
        performanceLock.unlock()
        if DispatchQueue.getSpecific(key: queueKey) == nil {
            queue.sync { operation(self) }
        } else {
            operation(self)
        }
    }

    /// Called only while `performanceLock` is held.
    private func incrementQueuedOperationCount(
        for purpose: WritePurpose
    ) {
        switch purpose {
        case .evidence:
            queuedEvidenceOperationCount += 1
        case .projection:
            queuedProjectionOperationCount += 1
        }
    }

    /// Called only while `performanceLock` is held.
    private func decrementQueuedOperationCount(
        for purpose: WritePurpose
    ) {
        switch purpose {
        case .evidence:
            queuedEvidenceOperationCount =
                max(0, queuedEvidenceOperationCount - 1)
        case .projection:
            queuedProjectionOperationCount =
                max(0, queuedProjectionOperationCount - 1)
        }
    }

    func performanceSnapshot() -> PerformanceSnapshot {
        performanceLock.lock()
        defer { performanceLock.unlock() }
        return PerformanceSnapshot(
            queuedOperationLimit: Self.maximumQueuedOperationCount,
            queuedOperationCount: queuedOperationCount,
            queuedEvidenceOperationCount:
                queuedEvidenceOperationCount,
            queuedProjectionOperationCount:
                queuedProjectionOperationCount,
            maximumObservedQueuedOperationCount:
                maximumObservedQueuedOperationCount,
            synchronousBackpressureCount: synchronousBackpressureCount,
            pendingWriteByteLimit: Self.maximumPendingWriteBytes,
            pendingWriteBytes: pendingWriteBytes,
            pendingEvidenceWriteBytes:
                pendingEvidenceWriteBytes,
            pendingProjectionWriteBytes:
                pendingProjectionWriteBytes,
            maximumObservedPendingWriteBytes:
                maximumObservedPendingWriteBytes,
            batchFlushDelayMilliseconds:
                Self.batchFlushDelayMilliseconds,
            batchFlushCount: batchFlushCount,
            coalescedReplacementCount: coalescedReplacementCount,
            directoryLimitCheckByteInterval:
                Self.directoryLimitCheckByteInterval,
            directoryLimitCheckTimeIntervalMilliseconds:
                Self.directoryLimitCheckTimeIntervalNanoseconds /
                    1_000_000,
            directoryLimitScanCount: directoryLimitScanCount,
            failedWriteCount: failedWriteCount,
            failedWriteByteCount: failedWriteByteCount,
            failedEvidenceWriteCount: failedEvidenceWriteCount,
            failedEvidenceWriteByteCount:
                failedEvidenceWriteByteCount,
            failedProjectionWriteCount:
                failedProjectionWriteCount,
            failedProjectionWriteByteCount:
                failedProjectionWriteByteCount,
            failedEncodingCount: failedEncodingCount,
            failedEvidenceEncodingCount:
                failedEvidenceEncodingCount,
            failedProjectionEncodingCount:
                failedProjectionEncodingCount,
            failedRotationCount: failedRotationCount,
            failedRotationByteCount: failedRotationByteCount,
            failedPurgeCount: failedPurgeCount,
            failedPurgeByteCount: failedPurgeByteCount,
            evictionCount: evictionCount,
            evictionByteCount: evictionByteCount,
            evidenceEvictionCount: evidenceEvictionCount,
            evidenceEvictionByteCount:
                evidenceEvictionByteCount,
            projectionEvictionCount: projectionEvictionCount,
            projectionEvictionByteCount:
                projectionEvictionByteCount,
            queueOverflowDroppedWriteCount: 0
        )
    }

    /// Returns counters only after every previously submitted writer
    /// operation and pending batch has reached a terminal filesystem result.
    /// Callers use this barrier for support/final evidence claims; ordinary
    /// periodic snapshots remain nonblocking and expose their pending counts
    /// as incomplete evidence.
    func settledPerformanceSnapshot() -> PerformanceSnapshot {
        drainPendingWrites(enforceDirectoryLimit: true)
        return performanceSnapshot()
    }

    private func resetPerformanceCounters() {
        performanceLock.lock()
        queuedOperationCount = 0
        queuedEvidenceOperationCount = 0
        queuedProjectionOperationCount = 0
        maximumObservedQueuedOperationCount = 0
        synchronousBackpressureCount = 0
        pendingWriteBytes = 0
        pendingEvidenceWriteBytes = 0
        pendingProjectionWriteBytes = 0
        maximumObservedPendingWriteBytes = 0
        batchFlushCount = 0
        coalescedReplacementCount = 0
        directoryLimitScanCount = 0
        failedWriteCount = 0
        failedWriteByteCount = 0
        failedEvidenceWriteCount = 0
        failedEvidenceWriteByteCount = 0
        failedProjectionWriteCount = 0
        failedProjectionWriteByteCount = 0
        failedEncodingCount = 0
        failedEvidenceEncodingCount = 0
        failedProjectionEncodingCount = 0
        failedRotationCount = 0
        failedRotationByteCount = 0
        failedPurgeCount = 0
        failedPurgeByteCount = 0
        evictionCount = 0
        evictionByteCount = 0
        evidenceEvictionCount = 0
        evidenceEvictionByteCount = 0
        projectionEvictionCount = 0
        projectionEvictionByteCount = 0
        performanceLock.unlock()
    }

    private func enqueueAppendData(
        _ data: Data,
        to fileName: String,
        purpose: WritePurpose
    ) {
        guard fileURL(for: fileName) != nil else {
            recordWriteResult(
                false,
                byteCount: UInt64(data.count),
                purpose: purpose
            )
            return
        }
        guard asyncWrites else {
            recordWriteResult(
                appendDataNow(
                    data,
                    to: fileName,
                    purpose: purpose
                ),
                byteCount: UInt64(data.count),
                purpose: purpose
            )
            return
        }
        if data.count > Self.maximumPendingWriteBytes {
            flushPendingWritesNow(cancelScheduledFlush: false)
            recordWriteResult(
                appendDataNow(
                    data,
                    to: fileName,
                    purpose: purpose
                ),
                byteCount: UInt64(data.count),
                purpose: purpose
            )
            return
        }
        flushPendingWritesIfAdding(data.count)
        if let existing = pendingAppends[fileName],
           existing.purpose != purpose {
            flushPendingWritesNow(cancelScheduledFlush: false)
        }
        if var existing = pendingAppends[fileName] {
            existing.data.append(data)
            pendingAppends[fileName] = existing
        } else {
            pendingAppends[fileName] = PendingWrite(
                data: data,
                purpose: purpose
            )
        }
        updatePendingWriteBytes(by: data.count, purpose: purpose)
        scheduleBatchFlushIfNeeded()
    }

    private func enqueueReplacementData(
        _ data: Data,
        to fileName: String,
        purpose: WritePurpose
    ) {
        guard fileURL(for: fileName) != nil else {
            recordWriteResult(
                false,
                byteCount: UInt64(data.count),
                purpose: purpose
            )
            return
        }
        guard asyncWrites else {
            recordReplacementWriteResult(
                writeDataNow(data, to: fileName),
                byteCount: UInt64(data.count),
                fileName: fileName,
                purpose: purpose
            )
            return
        }
        if data.count > Self.maximumPendingWriteBytes {
            flushPendingWritesNow(cancelScheduledFlush: false)
            recordReplacementWriteResult(
                writeDataNow(data, to: fileName),
                byteCount: UInt64(data.count),
                fileName: fileName,
                purpose: purpose
            )
            return
        }
        if let existing = pendingReplacements[fileName],
           existing.purpose != purpose {
            flushPendingWritesNow(cancelScheduledFlush: false)
        }
        var replacedByteCount =
            pendingReplacements[fileName]?.data.count ?? 0
        let additionalByteCount = max(0, data.count - replacedByteCount)
        if currentPendingWriteBytes() + additionalByteCount >
            Self.maximumPendingWriteBytes {
            flushPendingWritesNow(cancelScheduledFlush: false)
            replacedByteCount = 0
        }
        if pendingReplacements.updateValue(
            PendingWrite(data: data, purpose: purpose),
            forKey: fileName
        ) != nil {
            performanceLock.lock()
            coalescedReplacementCount += 1
            performanceLock.unlock()
        }
        updatePendingWriteBytes(
            by: data.count - replacedByteCount,
            purpose: purpose
        )
        scheduleBatchFlushIfNeeded()
    }

    private func flushPendingWritesIfAdding(_ byteCount: Int) {
        guard currentPendingWriteBytes() + byteCount >
                Self.maximumPendingWriteBytes else {
            return
        }
        flushPendingWritesNow(cancelScheduledFlush: false)
    }

    private func scheduleBatchFlushIfNeeded() {
        guard scheduledBatchFlushToken == nil else { return }
        nextBatchFlushToken &+= 1
        if nextBatchFlushToken == 0 {
            nextBatchFlushToken = 1
        }
        let token = nextBatchFlushToken
        scheduledBatchFlushToken = token
        queue.asyncAfter(
            deadline: .now() +
                .milliseconds(Self.batchFlushDelayMilliseconds)
        ) { [self] in
            guard scheduledBatchFlushToken == token else { return }
            scheduledBatchFlushToken = nil
            flushPendingWritesNow(cancelScheduledFlush: false)
        }
    }

    private func flushPendingWritesNow(cancelScheduledFlush: Bool) {
        if cancelScheduledFlush {
            scheduledBatchFlushToken = nil
        }
        guard !pendingAppends.isEmpty ||
                !pendingReplacements.isEmpty else {
            return
        }
        let appends = pendingAppends
        let replacements = pendingReplacements
        pendingAppends.removeAll(keepingCapacity: true)
        pendingReplacements.removeAll(keepingCapacity: true)

        for fileName in appends.keys.sorted() {
            guard let pendingWrite = appends[fileName] else { continue }
            recordWriteResult(
                appendDataNow(
                    pendingWrite.data,
                    to: fileName,
                    purpose: pendingWrite.purpose
                ),
                byteCount: UInt64(pendingWrite.data.count),
                purpose: pendingWrite.purpose
            )
        }
        for fileName in replacements.keys.sorted() {
            guard let pendingWrite = replacements[fileName] else {
                continue
            }
            recordReplacementWriteResult(
                writeDataNow(pendingWrite.data, to: fileName),
                byteCount: UInt64(pendingWrite.data.count),
                fileName: fileName,
                purpose: pendingWrite.purpose
            )
        }
        setPendingWriteBytesToZero()
        performanceLock.lock()
        batchFlushCount += 1
        performanceLock.unlock()
    }

    private func appendDataNow(
        _ data: Data,
        to fileName: String,
        purpose: WritePurpose
    ) -> Bool {
        createDirectoryIfNeeded()
        guard let url = fileURL(for: fileName) else { return false }
        createParentDirectoryIfNeeded(for: url)
        rotateIfNeeded(
            url,
            incomingByteCount: UInt64(data.count),
            purpose: purpose
        )
        if !fileManager.fileExists(atPath: url.path) {
            guard fileManager.createFile(atPath: url.path, contents: nil) else {
                return false
            }
        }
        do {
            let handle = try FileHandle(forWritingTo: url)
            do {
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.close()
                return true
            } catch {
                try? handle.close()
                return false
            }
        } catch {
            return false
        }
    }

    private func writeDataNow(_ data: Data, to fileName: String) -> Bool {
        createDirectoryIfNeeded()
        guard let url = fileURL(for: fileName) else { return false }
        createParentDirectoryIfNeeded(for: url)
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func fileURL(for relativePath: String) -> URL? {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty else { return nil }
        guard components.allSatisfy({ component in
            component != "." && component != ".." && !component.contains("\\")
        }) else {
            return nil
        }
        return components.reduce(directoryURL) { url, component in
            url.appendingPathComponent(String(component), isDirectory: false)
        }
    }

    private func fileSize(at url: URL) -> UInt64? {
        guard fileManager.fileExists(atPath: url.path),
              let attributes = try? fileManager.attributesOfItem(
                atPath: url.path
              ),
              let number = attributes[.size] as? NSNumber else {
            return nil
        }
        return number.uint64Value
    }

    private func uniqueFileNames(_ fileNames: [String]) -> [String] {
        var seen = Set<String>()
        return fileNames.filter { seen.insert($0).inserted }
    }

    private func createParentDirectoryIfNeeded(for url: URL) {
        try? fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )
    }

    private func rotateIfNeeded(
        _ url: URL,
        incomingByteCount: UInt64,
        purpose: WritePurpose
    ) {
        guard let size = try? fileManager.attributesOfItem(atPath: url.path)[.size] as? UInt64,
              size > 0,
              addingWithoutOverflow(size, incomingByteCount) >
                maxJSONLBytes
        else {
            return
        }
        let rotated = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".1")
        let staged = url.deletingLastPathComponent().appendingPathComponent(
            "\(url.lastPathComponent).rotation-staging-\(UUID().uuidString)"
        )
        let replacedByteCount = fileSize(at: rotated)
        do {
            try fileManager.copyItem(at: url, to: staged)
        } catch {
            recordRotationFailure(byteCount: size)
            return
        }
        defer {
            if fileManager.fileExists(atPath: staged.path) {
                try? fileManager.removeItem(at: staged)
            }
        }
        guard atomicallyReplaceItem(
            at: rotated,
            withItemAt: staged
        ) else {
            recordRotationFailure(byteCount: size)
            return
        }
        if let replacedByteCount {
            recordEviction(
                byteCount: replacedByteCount,
                purpose: purpose
            )
        }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            // The rotated copy is already durable. Keeping the active file is
            // recoverable and lets the caller append without losing evidence.
            recordRotationFailure(byteCount: size)
        }
    }

    private func atomicallyReplaceItem(
        at destination: URL,
        withItemAt source: URL
    ) -> Bool {
        source.withUnsafeFileSystemRepresentation { sourcePath in
            destination.withUnsafeFileSystemRepresentation {
                destinationPath in
                guard let sourcePath, let destinationPath else {
                    return false
                }
                return Darwin.rename(sourcePath, destinationPath) == 0
            }
        }
    }

    private func recordWriteResult(
        _ succeeded: Bool,
        byteCount: UInt64,
        purpose: WritePurpose
    ) {
        guard succeeded else {
            performanceLock.lock()
            failedWriteCount += 1
            failedWriteByteCount = addingWithoutOverflow(
                failedWriteByteCount,
                byteCount
            )
            switch purpose {
            case .evidence:
                failedEvidenceWriteCount += 1
                failedEvidenceWriteByteCount = addingWithoutOverflow(
                    failedEvidenceWriteByteCount,
                    byteCount
                )
            case .projection:
                failedProjectionWriteCount += 1
                failedProjectionWriteByteCount = addingWithoutOverflow(
                    failedProjectionWriteByteCount,
                    byteCount
                )
            }
            performanceLock.unlock()
            return
        }
        recordWrittenBytes(byteCount, purpose: purpose)
    }

    private func recordReplacementWriteResult(
        _ succeeded: Bool,
        byteCount: UInt64,
        fileName: String,
        purpose: WritePurpose
    ) {
        recordWriteResult(
            succeeded,
            byteCount: byteCount,
            purpose: purpose
        )
        guard !succeeded,
              purpose == .projection,
              let url = fileURL(for: fileName),
              fileManager.fileExists(atPath: url.path) else {
            return
        }

        let staleByteCount = fileSize(at: url) ?? 0
        do {
            // Atomic replacement preserves the previous file on failure. That
            // behavior is correct for ordinary data, but a stale projection can
            // retain an obsolete "complete" integrity claim. Absence is the
            // truthful state when the current projection cannot be persisted.
            try fileManager.removeItem(at: url)
        } catch {
            recordWriteResult(
                false,
                byteCount: staleByteCount,
                purpose: .projection
            )
        }
    }

    func recordEncodingFailure(purpose: WritePurpose) {
        performanceLock.lock()
        failedEncodingCount += 1
        switch purpose {
        case .evidence:
            failedEvidenceEncodingCount += 1
        case .projection:
            failedProjectionEncodingCount += 1
        }
        performanceLock.unlock()
    }

    func invalidateStaleProjection(fileName: String) {
        perform(purpose: .projection) { writer in
            writer.invalidateStaleProjectionNow(fileName: fileName)
        }
    }

    private func invalidateStaleProjectionNow(fileName: String) {
        guard let url = fileURL(for: fileName),
              fileManager.fileExists(atPath: url.path) else {
            return
        }
        let staleByteCount = fileSize(at: url) ?? 0
        do {
            try fileManager.removeItem(at: url)
        } catch {
            recordWriteResult(
                false,
                byteCount: staleByteCount,
                purpose: .projection
            )
        }
    }

    private func recordEviction(
        byteCount: UInt64,
        purpose: WritePurpose
    ) {
        performanceLock.lock()
        evictionCount += 1
        evictionByteCount = addingWithoutOverflow(
            evictionByteCount,
            byteCount
        )
        switch purpose {
        case .evidence:
            evidenceEvictionCount += 1
            evidenceEvictionByteCount = addingWithoutOverflow(
                evidenceEvictionByteCount,
                byteCount
            )
        case .projection:
            projectionEvictionCount += 1
            projectionEvictionByteCount = addingWithoutOverflow(
                projectionEvictionByteCount,
                byteCount
            )
        }
        performanceLock.unlock()
    }

    private func recordRotationFailure(byteCount: UInt64) {
        performanceLock.lock()
        failedRotationCount += 1
        failedRotationByteCount = addingWithoutOverflow(
            failedRotationByteCount,
            byteCount
        )
        performanceLock.unlock()
    }

    private func recordPurgeFailure(byteCount: UInt64) {
        performanceLock.lock()
        failedPurgeCount += 1
        failedPurgeByteCount = addingWithoutOverflow(
            failedPurgeByteCount,
            byteCount
        )
        performanceLock.unlock()
    }

    private func recordWrittenBytes(
        _ byteCount: UInt64,
        purpose: WritePurpose
    ) {
        guard maxDirectoryBytes > 0 else { return }
        bytesWrittenSinceDirectoryLimitCheck = addingWithoutOverflow(
            bytesWrittenSinceDirectoryLimitCheck,
            byteCount
        )
        guard purpose == .evidence else {
            // Projection persistence must not evict raw evidence behind the
            // integrity snapshot it is currently writing. Explicit settling
            // passes enforce the directory limit before deriving a snapshot,
            // while the shared byte/time counters make the next evidence write
            // perform any deferred capacity check.
            return
        }
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed: UInt64
        if let lastDirectoryLimitCheckUptimeNanoseconds,
           now >= lastDirectoryLimitCheckUptimeNanoseconds {
            elapsed = now - lastDirectoryLimitCheckUptimeNanoseconds
        } else {
            elapsed = UInt64.max
        }
        guard directoryLimitCheckRequired ||
                bytesWrittenSinceDirectoryLimitCheck >=
                    Self.directoryLimitCheckByteInterval ||
                elapsed >=
                    Self.directoryLimitCheckTimeIntervalNanoseconds else {
            return
        }
        enforceDirectoryLimitNow(at: now)
    }

    private func enforceDirectoryLimitNow(
        at now: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) {
        guard maxDirectoryBytes > 0 else { return }
        directoryLimitCheckRequired = false
        bytesWrittenSinceDirectoryLimitCheck = 0
        lastDirectoryLimitCheckUptimeNanoseconds = now
        performanceLock.lock()
        directoryLimitScanCount += 1
        performanceLock.unlock()
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .contentModificationDateKey,
            .fileSizeKey,
        ]
        guard let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var totalBytes: UInt64 = 0
        var purgeable: [(url: URL, size: UInt64, modified: Date)] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true else {
                continue
            }
            let size = UInt64(values.fileSize ?? 0)
            totalBytes += size
            if isPurgeableDiagnosticsFile(url) {
                purgeable.append((
                    url: url,
                    size: size,
                    modified: values.contentModificationDate ?? .distantPast
                ))
            }
        }

        guard totalBytes > maxDirectoryBytes else { return }
        for entry in purgeable.sorted(by: { $0.modified < $1.modified }) {
            do {
                try fileManager.removeItem(at: entry.url)
                recordEviction(
                    byteCount: entry.size,
                    purpose: storedFilePurpose(entry.url)
                )
                totalBytes =
                    totalBytes > entry.size
                        ? totalBytes - entry.size
                        : 0
            } catch {
                recordPurgeFailure(byteCount: entry.size)
            }
            if totalBytes <= maxDirectoryBytes {
                break
            }
        }
    }

    private func storedFilePurpose(_ url: URL) -> WritePurpose {
        let name = url.lastPathComponent
        return name.hasSuffix(".jsonl") ||
            name.hasSuffix(".jsonl.1")
            ? .evidence
            : .projection
    }

    private func updatePendingWriteBytes(
        by delta: Int,
        purpose: WritePurpose
    ) {
        performanceLock.lock()
        pendingWriteBytes = max(0, pendingWriteBytes + delta)
        switch purpose {
        case .evidence:
            pendingEvidenceWriteBytes = max(
                0,
                pendingEvidenceWriteBytes + delta
            )
        case .projection:
            pendingProjectionWriteBytes = max(
                0,
                pendingProjectionWriteBytes + delta
            )
        }
        maximumObservedPendingWriteBytes = max(
            maximumObservedPendingWriteBytes,
            pendingWriteBytes
        )
        performanceLock.unlock()
    }

    private func setPendingWriteBytesToZero() {
        performanceLock.lock()
        pendingWriteBytes = 0
        pendingEvidenceWriteBytes = 0
        pendingProjectionWriteBytes = 0
        performanceLock.unlock()
    }

    private func currentPendingWriteBytes() -> Int {
        performanceLock.lock()
        defer { performanceLock.unlock() }
        return pendingWriteBytes
    }

    private func addingWithoutOverflow(
        _ lhs: UInt64,
        _ rhs: UInt64
    ) -> UInt64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? UInt64.max : sum
    }

    private func isPurgeableDiagnosticsFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasSuffix(".jsonl") ||
            name.hasSuffix(".jsonl.1") ||
            name == "timeline.md" ||
            name == "timeline.md.1" ||
            name == "health-summary.md" ||
            name == "health-summary.md.1" ||
            name == "latest-state.json" ||
            name == "latest-cycle.json" ||
            name == "resource-usage.json" ||
            name == "health-buckets.json" ||
            name.contains(".rotation-staging-") ||
            (name == "run.json" && url.deletingLastPathComponent().path.contains("/apps/"))
    }
}

/// Automatic development-only recorder for the current app run.
///
/// `DevelopmentDiagnostics` writes a clean, structured trail under
/// `~/Library/Logs/SpellType-Community/dev-current` when enabled and retains the
/// displaced completed or interrupted run under `dev-previous`. The files are
/// intentionally simple to inspect from another process while the app runs:
/// JSONL for events/spans, plus constantly refreshed "latest" snapshots.
public final class DevelopmentDiagnostics: @unchecked Sendable {
    private static let logger = Logger(
        subsystem: "com.spelltype.diagnostics",
        category: "RunRetention"
    )
    static let defaultDirectory = DiagnosticLog.defaultDirectory + "/dev-current"
    static let defaultPreviousRunDirectory =
        DiagnosticLog.defaultDirectory + "/dev-previous"
    public static let shared = DevelopmentDiagnostics(
        directory: defaultDirectory,
        previousRunDirectory: defaultPreviousRunDirectory,
        asyncWrites: true
    )
    private static let typingRevealBudgetMilliseconds = 250.0
    private static let maximumTrustedInputClockLagNanoseconds: UInt64 =
        60_000_000_000
    // Keep development diagnostics from stalling the product path. When the
    // recorder queue reaches this cap, new records are dropped and counted.
    private static let maximumQueuedRecordingOperationCount = 2_048

    private struct TypingRevealAnchor {
        let traceId: String
        let startedAtUptimeNanoseconds: UInt64
    }

    private struct PendingTypingRevealAnchors {
        var first: TypingRevealAnchor
        var latest: TypingRevealAnchor
    }

    private struct RevealOpportunityAnchors {
        var appSwitch: TypingRevealAnchor?
        var firstTypedCharacter: TypingRevealAnchor?
        var latestTypedCharacter: TypingRevealAnchor?
        var pendingTypedCharacters: PendingTypingRevealAnchors?
        var surfaceID: String?
        var appSwitchAnchorWasDeferredAfterKeystroke: Bool
    }

    private struct DiagnosticTraceStart {
        let startedAtUptimeNanoseconds: UInt64
        let appBundleId: String?
    }

    private struct EventRecord: Codable, Sendable {
        let sequence: Int
        let detailKey: Int
        let runId: String
        let timestamp: String
        let uptimeMs: Double
        let subsystem: String
        let name: String
        let traceId: String?
        let appBundleId: String?
        let fields: [String: String]
        let resource: ResourceSnapshot?
    }

    private struct SpanRecord: Codable, Sendable {
        let sequence: Int
        let detailKey: Int
        let runId: String
        let timestamp: String
        let uptimeMs: Double
        let subsystem: String
        let name: String
        let traceId: String?
        let appBundleId: String?
        let durationMs: Double
        let status: String
        let budgetMs: Double?
        let exceededBudget: Bool
        let fields: [String: String]
        let resource: ResourceSnapshot?
    }

    private struct EventCapture: Sendable {
        let occurredAt: Date
        let occurredAtAbsoluteTime: CFAbsoluteTime
        let occurredAtUptimeNanoseconds: UInt64
        let enqueuedAtUptimeNanoseconds: UInt64
        let name: String
        let subsystem: String
        let traceId: String?
        let appBundleId: String?
        let fields: [String: String]
        let includeResource: Bool
        let forceSnapshot: Bool
    }

    private struct SpanCapture: Sendable {
        let occurredAt: Date
        let occurredAtUptimeNanoseconds: UInt64
        let enqueuedAtUptimeNanoseconds: UInt64
        let name: String
        let subsystem: String
        let traceId: String?
        let appBundleId: String?
        let durationMs: Double
        let status: String
        let budgetMs: Double?
        let fields: [String: String]
    }

    private struct RunRecord: Codable {
        let runId: String
        let startedAt: String
        let reason: String
        let processId: Int32
        let executableName: String
        let spellTypeVersion: String
        let build: String
        let macOSVersion: String
        let physicalMemoryMB: Double
        let processorCount: Int
    }

    private enum DiagnosticFieldView {
        case summary
        case detail

        var sanitizesTextSnapshots: Bool {
            switch self {
            case .summary:
                return true
            case .detail:
                return false
            }
        }

        var characterLimit: Int {
            switch self {
            case .summary:
                return 256
            case .detail:
                return 64 * 1024
            }
        }

        var fieldLimit: Int {
            switch self {
            case .summary:
                return 120
            case .detail:
                return 240
            }
        }
    }

    private struct SpanAggregate: Codable {
        var count: Int = 0
        var totalMs: Double = 0
        var maxMs: Double = 0
        var slowCount: Int = 0
        var samplesMs: [Double] = []

        mutating func record(durationMs: Double, exceededBudget: Bool) {
            count += 1
            totalMs += durationMs
            maxMs = max(maxMs, durationMs)
            if exceededBudget { slowCount += 1 }
            appendSample(durationMs)
        }

        var averageMs: Double {
            guard count > 0 else { return 0 }
            return totalMs / Double(count)
        }

        func percentile(_ percentile: Double) -> Double {
            guard !samplesMs.isEmpty else { return 0 }
            let sorted = samplesMs.sorted()
            let clamped = min(max(percentile, 0), 1)
            let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * clamped).rounded()))
            return sorted[index]
        }

        private mutating func appendSample(_ durationMs: Double) {
            let maxSamples = 2_000
            if samplesMs.count >= maxSamples {
                samplesMs.removeFirst(max(1, maxSamples / 4))
            }
            samplesMs.append(durationMs)
        }
    }

    private struct NumericAggregate: Codable {
        var count: Int = 0
        var total: Double = 0
        var max: Double = 0
        var samples: [Double] = []

        mutating func record(_ value: Double) {
            count += 1
            total += value
            max = Swift.max(max, value)
            appendSample(value)
        }

        var average: Double {
            guard count > 0 else { return 0 }
            return total / Double(count)
        }

        func percentile(_ percentile: Double) -> Double {
            guard !samples.isEmpty else { return 0 }
            let sorted = samples.sorted()
            let clamped = Swift.min(Swift.max(percentile, 0), 1)
            let index = Swift.min(sorted.count - 1, Int((Double(sorted.count - 1) * clamped).rounded()))
            return sorted[index]
        }

        private mutating func appendSample(_ value: Double) {
            let maxSamples = 2_000
            if samples.count >= maxSamples {
                samples.removeFirst(Swift.max(1, maxSamples / 4))
            }
            samples.append(value)
        }
    }

    private struct DisplayLifecycleTerminalRecord: Codable, Sendable {
        let runId: String
        let timestamp: String
        let appBundleId: String
        let surfaceID: String
        let displayID: UInt64
        let displayIDs: [UInt64]
        let renderCount: Int
        let opportunityID: String?
        let generationPolicyVersion: String?
        let evidenceSchemaVersion: String?
        let authorizationPolicyVersion: String?
        let visiblePolicyVersion: String?
        let schemaVersionMismatch: Bool
        let firstRenderLatencyMs: Double?
        let opportunityDurationMs: Double
        let visibleDurationMs: Double
        let manualMatchedCharacters: Int
        let grossManualMatchedCharacters: Int
        let manualRestoredCharacters: Int
        let pendingTabAcceptanceRestoredCharacters: Int
        let tabAcceptedCharacters: Int
        let tabAcceptedUnits: Int
        let authorizationLedger: String?
        let modelRequestIDs: [UInt64]
        let contradiction: Bool
        let superseded: Bool
        let proofFailure: Bool
        let terminalReason: String
    }

    private struct ActiveDisplayLifecycle {
        let appBundleId: String
        let surfaceID: String
        var displayID: UInt64
        var displayIDs: [UInt64]
        var renderCount: Int
        let opportunityID: String?
        var generationPolicyVersion: String?
        var evidenceSchemaVersion: String?
        var authorizationPolicyVersion: String?
        var visiblePolicyVersion: String?
        var schemaVersionMismatch: Bool
        let startedAt: CFAbsoluteTime
        var firstRenderedAt: CFAbsoluteTime?
        var firstRenderLatencyMs: Double?
        var currentVisibleSince: CFAbsoluteTime?
        var accumulatedVisibleDurationSeconds: Double
        var lastObservedAt: CFAbsoluteTime
        var grossManualMatchedCharacters: Int = 0
        var manualRestoredCharacters: Int = 0
        var pendingTabAcceptanceRestoredCharacters: Int = 0
        var tabAcceptedCharacters: Int = 0
        var tabAcceptedUnits: Int = 0
        var authorizationLedger: String?
        var modelRequestIDs: Set<UInt64>
        var pendingTerminalReason: String?
        var pendingTerminalSuperseded: Bool
        var contradiction = false
        var proofFailure = false

        var manualMatchedCharacters: Int {
            max(0, grossManualMatchedCharacters - manualRestoredCharacters)
        }
    }

    private struct SuggestionDiagnosticCounters: Codable {
        var primaryBlockers: [String: Int] = [:]
        var candidateQualityReasons: [String: Int] = [:]
        var inlineAvailabilityReasons: [String: Int] = [:]
        var modelStatuses: [String: Int] = [:]
        var modelOutcomes: [String: Int] = [:]
        var modelContinuationOutcomes: [String: Int] = [:]
        var modelGenerationFacts: [String: NumericAggregate] = [:]
        var modelStageTimings: [String: NumericAggregate] = [:]
        var modelGenerationTerminations: [String: Int] = [:]
        var modelCancellationReasons: [String: Int] = [:]
        var initialRenderedAcceptanceUnitCounts: [String: Int] = [:]
        var continuationRenderedAcceptanceUnitCounts: [String: Int] = [:]
        var visibleFitStopReasons: [String: Int] = [:]
        var visiblePrefixExtensionUnitGains = NumericAggregate()
        var displayApplyOutcomes: [String: Int] = [:]
        var displayLifecycleTerminalReasons: [String: Int] = [:]
        var revealOpportunityTerminalReasons: [String: Int] = [:]
        var revealOpportunityTerminalElapsed: [String: NumericAggregate] = [:]
        var displayLifecycleFacts: [String: NumericAggregate] = [:]
        var interactionOutcomes: [String: Int] = [:]
        var interactionLengths: [String: NumericAggregate] = [:]
        var renderRejectionReasons: [String: Int] = [:]
        var displayDropReasons: [String: Int] = [:]
        var cacheOutcomes: [String: Int] = [:]
        var cacheNumericFacts: [String: NumericAggregate] = [:]
        var refreshDelays: [String: NumericAggregate] = [:]
        var refreshWaitModes: [String: [String: Int]] = [:]
        var surfaceOnlyFullContextEscalationRequests: [String: Int] = [:]
        var surfaceOnlyFullContextEscalationSkips: [String: Int] = [:]
        private var pendingClearBlockerFingerprints: [String: Int] = [:]
        private var pendingClearBlockerFingerprintOrder: [String] = []

        private enum CodingKeys: String, CodingKey {
            case primaryBlockers
            case candidateQualityReasons
            case inlineAvailabilityReasons
            case modelStatuses
            case modelOutcomes
            case modelContinuationOutcomes
            case modelGenerationFacts
            case modelStageTimings
            case modelGenerationTerminations
            case modelCancellationReasons
            case initialRenderedAcceptanceUnitCounts
            case continuationRenderedAcceptanceUnitCounts
            case visibleFitStopReasons
            case visiblePrefixExtensionUnitGains
            case displayApplyOutcomes
            case displayLifecycleTerminalReasons
            case revealOpportunityTerminalReasons
            case revealOpportunityTerminalElapsed
            case displayLifecycleFacts
            case interactionOutcomes
            case interactionLengths
            case renderRejectionReasons
            case displayDropReasons
            case cacheOutcomes
            case cacheNumericFacts
            case refreshDelays
            case refreshWaitModes
            case surfaceOnlyFullContextEscalationRequests
            case surfaceOnlyFullContextEscalationSkips
        }

        mutating func recordEvent(name: String, fields: [String: String], traceId: String?) {
            if name == "runtimePipeline.model.executeCompleted" {
                Self.increment(fields["status"], in: &modelStatuses)
                recordCacheFacts(fields)
                recordModelYieldFacts(fields)
            }
            if name == "runtimePipeline.autocomplete.modelRequestCompleted" {
                Self.increment(fields["outcome"], in: &modelOutcomes)
            }
            if name == "runtimePipeline.autocomplete.modelRequestCancelled" ||
                name == "runtimePipeline.autocomplete.modelRequestHardCancelled" {
                Self.increment(fields["reason"], in: &modelCancellationReasons)
            }
            if name == "runtimePipeline.autocomplete.displayRenderRejected" {
                Self.increment(fields["reason"], in: &renderRejectionReasons)
            }
            if name == "runtimePipeline.autocomplete.displayDropped" {
                Self.increment(fields["reason"], in: &displayDropReasons)
            }
            if name == "runtimePipeline.autocomplete.displayRendered" {
                recordRenderedAcceptanceUnits(fields)
                recordRevealLatencyFacts(fields)
                displayApplyOutcomes["rendered", default: 0] += 1
            }
            recordRevealOpportunityTerminal(fields)
            if name == "runtimePipeline.autocomplete.displayRenderRejected" {
                displayApplyOutcomes["renderRejected", default: 0] += 1
            }
            if name == "runtimePipeline.autocomplete.displayApplyNoInteraction" {
                displayApplyOutcomes["noInteraction", default: 0] += 1
            }
            if name == "runtimePipeline.autocomplete.displayPlacementChanged" {
                displayApplyOutcomes["placementChanged", default: 0] += 1
            }
            if name == "runtimePipeline.autocomplete.displayDeferredForAcceptance" {
                displayApplyOutcomes["deferredForAcceptance", default: 0] += 1
            }
            if name == "runtimePipeline.autocomplete.visiblePrefixExtended",
               let appendedUnitCount = Double(fields["appendedAcceptanceUnitCount"] ?? "") {
                visiblePrefixExtensionUnitGains.record(appendedUnitCount)
            }
            if name.hasSuffix(".surfaceOnlyFullContextEscalationRequested") {
                Self.increment(fields["escalationReason"], in: &surfaceOnlyFullContextEscalationRequests)
            }
            if name.hasSuffix(".surfaceOnlyFullContextEscalationSkipped") {
                Self.increment(fields["skippedReason"], in: &surfaceOnlyFullContextEscalationSkips)
            }
            if name.hasSuffix(".scheduled"),
               let delayText = fields["delayMs"],
               let delayMs = Double(delayText) {
                let reason = Self.sanitizedCountKey(fields["reason"]) ?? "unknown"
                refreshDelays[reason, default: NumericAggregate()].record(delayMs)
                if let waitMode = Self.sanitizedCountKey(fields["waitMode"]) {
                    refreshWaitModes[reason, default: [:]][waitMode, default: 0] += 1
                }
            }
            recordInteractionFacts(name: name, fields: fields)
            guard Self.recordsAutocompleteDecisionBlockers(name) else { return }

            let blockerFingerprint = Self.decisionBlockerFingerprint(
                traceId: traceId,
                fields: fields
            )
            if name == "runtimePipeline.autocomplete.displayCleared",
               let blockerFingerprint,
               consumePendingClearBlockerFingerprint(blockerFingerprint) {
                return
            }
            let reasonSets = Self.decisionReasonSets(in: fields)
            if let primaryLayer = Self.sanitizedCountKey(fields["primaryBlocker.layer"]),
               let primaryReason = Self.sanitizedCountKey(fields["primaryBlocker.reason"]) {
                primaryBlockers["\(primaryLayer):\(primaryReason)", default: 0] += 1
            }
            Self.recordUniqueReasons(reasonSets.candidate, in: &candidateQualityReasons)
            Self.recordUniqueReasons(reasonSets.inline, in: &inlineAvailabilityReasons)
            if Self.recordsPreApplyClearDecisionBlockers(name, fields: fields),
               let blockerFingerprint {
                rememberPendingClearBlockerFingerprint(blockerFingerprint)
            }
        }

        mutating func recordRevealOpportunityTerminal(
            _ fields: [String: String]
        ) {
            if let outcome = Self.sanitizedCountKey(
                fields["revealOpportunityTerminalOutcome"]
            ),
            let reason = Self.sanitizedCountKey(
                fields["revealOpportunityTerminalReason"]
            ) {
                let count = max(
                    1,
                    Int(fields["revealOpportunityTerminalCount"] ?? "") ?? 1
                )
                revealOpportunityTerminalReasons[
                    "\(outcome):\(reason)",
                    default: 0
                ] += count
                if let elapsed = Double(
                    fields["revealOpportunityElapsedMs"] ?? ""
                ) {
                    revealOpportunityTerminalElapsed[
                        "\(outcome):\(reason)",
                        default: NumericAggregate()
                    ].record(elapsed)
                }
            }
        }

        private mutating func recordRenderedAcceptanceUnits(_ fields: [String: String]) {
            guard let unitCount = Int(fields["display.acceptanceUnitCount"] ?? ""),
                  unitCount > 0 else {
                return
            }
            let bucket = Self.acceptanceUnitCountBucket(unitCount)
            if fields["revealKind"] == "continuationUpdate" {
                continuationRenderedAcceptanceUnitCounts[bucket, default: 0] += 1
            } else {
                initialRenderedAcceptanceUnitCounts[bucket, default: 0] += 1
            }
            Self.increment(fields["autocomplete.fitStopReason"], in: &visibleFitStopReasons)
        }

        private mutating func recordRevealLatencyFacts(
            _ fields: [String: String]
        ) {
            for fieldName in [
                "appSwitchToRevealMs",
                "firstTypedCharacterToRevealMs",
                "latestTypedCharacterToRevealMs",
            ] {
                guard let value = Double(fields[fieldName] ?? "") else {
                    continue
                }
                displayLifecycleFacts[
                    fieldName,
                    default: NumericAggregate()
                ].record(value)
            }
        }

        mutating func recordDisplayLifecycle(_ record: DisplayLifecycleTerminalRecord) {
            displayLifecycleTerminalReasons[record.terminalReason, default: 0] += 1
            displayLifecycleFacts["visibleDurationMs", default: NumericAggregate()]
                .record(record.visibleDurationMs)
            displayLifecycleFacts["opportunityDurationMs", default: NumericAggregate()]
                .record(record.opportunityDurationMs)
            displayLifecycleFacts["renderCount", default: NumericAggregate()]
                .record(Double(record.renderCount))
            if let firstRenderLatencyMs = record.firstRenderLatencyMs {
                displayLifecycleFacts["firstRenderLatencyMs", default: NumericAggregate()]
                    .record(firstRenderLatencyMs)
            }
            displayLifecycleFacts["manualMatchedCharacters", default: NumericAggregate()]
                .record(Double(record.manualMatchedCharacters))
            displayLifecycleFacts["grossManualMatchedCharacters", default: NumericAggregate()]
                .record(Double(record.grossManualMatchedCharacters))
            displayLifecycleFacts["manualRestoredCharacters", default: NumericAggregate()]
                .record(Double(record.manualRestoredCharacters))
            displayLifecycleFacts[
                "pendingTabAcceptanceRestoredCharacters",
                default: NumericAggregate()
            ].record(Double(record.pendingTabAcceptanceRestoredCharacters))
            displayLifecycleFacts["tabAcceptedCharacters", default: NumericAggregate()]
                .record(Double(record.tabAcceptedCharacters))
            displayLifecycleFacts["tabAcceptedUnits", default: NumericAggregate()]
                .record(Double(record.tabAcceptedUnits))
            if record.contradiction {
                displayLifecycleTerminalReasons["flag.contradiction", default: 0] += 1
            }
            if record.superseded {
                displayLifecycleTerminalReasons["flag.superseded", default: 0] += 1
            }
            if record.proofFailure {
                displayLifecycleTerminalReasons["flag.proofFailure", default: 0] += 1
            }
        }

        private static func acceptanceUnitCountBucket(_ count: Int) -> String {
            switch count {
            case 1...3:
                return String(count)
            default:
                return "4+"
            }
        }

        private mutating func recordCacheFacts(_ fields: [String: String]) {
            guard fields["cache.available"] == "true" else { return }
            let outcome = fields["cache.reusedCache"] == "true" ? "reused" : "fresh"
            cacheOutcomes[outcome, default: 0] += 1
            if fields["cache.scopeChangedInvalidatedCache"] == "true" {
                cacheOutcomes["scopeInvalidated", default: 0] += 1
            }
            if fields["cache.droppedOutOfSyncCache"] == "true" {
                cacheOutcomes["droppedOutOfSync", default: 0] += 1
            }
            if fields["cache.finalizedCache"] == "false",
               fields["status"] == "cancelled" {
                cacheOutcomes["cancelledUnfinalized", default: 0] += 1
            } else if fields["cache.finalizedCache"] == "false",
                      fields["status"] == "failed" {
                cacheOutcomes["generationFailedUnfinalized", default: 0] += 1
            } else if fields["cache.finalizedCache"] == "false" {
                cacheOutcomes["finalizeFailed", default: 0] += 1
            }
            recordNumericCacheFact("promptTokens", fields["cache.promptTokenCount"])
            recordNumericCacheFact("cachedPromptTokensBefore", fields["cache.cachedPromptTokenCountBefore"])
            recordNumericCacheFact("commonPrefixTokens", fields["cache.commonPrefixTokenCount"])
            recordNumericCacheFact("deltaTokens", fields["cache.deltaTokenCount"])
            recordNumericCacheFact("trimmedTokens", fields["cache.trimmedTokenCount"])
        }

        private mutating func recordModelYieldFacts(_ fields: [String: String]) {
            let isSuccessfulYield = fields["status"] == "success"
            let isDeliveredEmptyGeneration = fields["status"] == "skipped" &&
                fields["reason"] == "emptyGeneration"
            guard isSuccessfulYield || isDeliveredEmptyGeneration else { return }
            let continuationLength = Int(fields["continuationLength"] ?? "") ?? 0
            let generatedTokenCount = Int(fields["generatedTokenCount"] ?? "") ?? 0
            let healingSkippedTokenCount = Int(fields["healingSkippedTokenCount"] ?? "") ?? 0
            let outcome = continuationLength > 0 ? "nonEmpty" : "empty"
            modelContinuationOutcomes[outcome, default: 0] += 1
            if isDeliveredEmptyGeneration {
                modelContinuationOutcomes["skippedEmptyGeneration", default: 0] += 1
            }
            Self.increment(fields["generationTermination"], in: &modelGenerationTerminations)
            modelGenerationFacts["continuationCharacters", default: NumericAggregate()]
                .record(Double(continuationLength))
            modelGenerationFacts["generatedTokens", default: NumericAggregate()]
                .record(Double(generatedTokenCount))
            modelGenerationFacts["healingSkippedTokens", default: NumericAggregate()]
                .record(Double(healingSkippedTokenCount))
            recordNumericModelGenerationFact(
                "nonReplaySampledTokens",
                fields["nonReplaySampledTokenCount"]
            )
            recordNumericModelGenerationFact(
                "returnedVisibleTokens",
                fields["returnedVisibleTokenCount"]
            )
            recordNumericModelGenerationFact(
                "requestedVisibleTokens",
                fields["requestedVisibleTokenBudget"]
            )
            recordNumericModelGenerationFact(
                "replayHeadroomTokens",
                fields["replayHeadroomTokenLimit"]
            )
            for stage in [
                "promptPreparation",
                "cachePreparation",
                "iteratorPreparation",
                "generation",
                "cacheFinalization",
                "total",
                "modelPrompt",
                "modelGeneration",
            ] {
                guard let value = Double(fields["timing.\(stage)Ms"] ?? "") else { continue }
                modelStageTimings[stage, default: NumericAggregate()].record(value)
            }
            if fields["generationTermination"] == "healingReplayLimit" {
                modelContinuationOutcomes["healingReplayExhausted", default: 0] += 1
            } else if continuationLength == 0,
                      generatedTokenCount > 0,
                      healingSkippedTokenCount >= generatedTokenCount {
                modelContinuationOutcomes["healingReplayOnlyEmpty", default: 0] += 1
            }
        }

        private mutating func recordNumericModelGenerationFact(
            _ name: String,
            _ value: String?
        ) {
            guard let value, let number = Double(value) else { return }
            modelGenerationFacts[name, default: NumericAggregate()].record(number)
        }

        private mutating func recordInteractionFacts(
            name: String,
            fields: [String: String]
        ) {
            if name == "runtimePipeline.tab.accepted" {
                interactionOutcomes["tabAccepted", default: 0] += 1
                if let length = Double(fields["acceptedTextLength"] ?? "") {
                    interactionLengths["tabAcceptedCharacters", default: NumericAggregate()]
                        .record(length)
                }
            }

            guard Self.recordsAutocompleteSessionUpdate(name) else {
                return
            }
            for (key, decisionName) in fields where Self.key(key, hasDiagnosticSuffix: "name") {
                let prefix = key.dropLast("name".count)
                let outcome: String
                switch decisionName {
                case "manualGhost.inserted":
                    outcome = "manualGhostConsumed"
                case "manualGhost.restored":
                    switch fields["\(prefix)restorationSource"] {
                    case "manualGhostConsumption":
                        outcome = "manualGhostRestored"
                    case "pendingTabAcceptance":
                        outcome = "pendingTabAcceptanceRestored"
                    default:
                        outcome = "restorationSourceUnknown"
                    }
                default:
                    continue
                }
                interactionOutcomes[outcome, default: 0] += 1
                let explicitLength = Double(fields["\(prefix)textLength"] ?? "")
                let fallbackLength = fields["\(prefix)text"].map { Double($0.count) }
                if let length = explicitLength ?? fallbackLength {
                    interactionLengths["\(outcome)Characters", default: NumericAggregate()]
                        .record(length)
                }
            }
        }

        private mutating func recordNumericCacheFact(_ name: String, _ value: String?) {
            guard let value, let number = Double(value) else { return }
            cacheNumericFacts[name, default: NumericAggregate()].record(number)
        }

        private static func sanitizedCountKey(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  value != "nil"
            else {
                return nil
            }
            return value
        }

        private static func increment(_ value: String?, in counts: inout [String: Int]) {
            guard let key = sanitizedCountKey(value) else { return }
            counts[key, default: 0] += 1
        }

        private static func recordUniqueReasons(_ reasons: Set<String>, in counts: inout [String: Int]) {
            for reason in reasons {
                counts[reason, default: 0] += 1
            }
        }

        private mutating func rememberPendingClearBlockerFingerprint(_ fingerprint: String) {
            pendingClearBlockerFingerprints[fingerprint, default: 0] += 1
            pendingClearBlockerFingerprintOrder.append(fingerprint)
            let limit = 32
            while pendingClearBlockerFingerprintOrder.count > limit {
                let expired = pendingClearBlockerFingerprintOrder.removeFirst()
                decrementPendingClearBlockerFingerprint(expired)
            }
        }

        private mutating func consumePendingClearBlockerFingerprint(_ fingerprint: String) -> Bool {
            guard pendingClearBlockerFingerprints[fingerprint, default: 0] > 0 else {
                return false
            }
            decrementPendingClearBlockerFingerprint(fingerprint)
            if let index = pendingClearBlockerFingerprintOrder.firstIndex(of: fingerprint) {
                pendingClearBlockerFingerprintOrder.remove(at: index)
            }
            return true
        }

        private mutating func decrementPendingClearBlockerFingerprint(_ fingerprint: String) {
            guard let count = pendingClearBlockerFingerprints[fingerprint] else { return }
            if count <= 1 {
                pendingClearBlockerFingerprints.removeValue(forKey: fingerprint)
            } else {
                pendingClearBlockerFingerprints[fingerprint] = count - 1
            }
        }

        private struct DecisionReasonSets {
            var candidate = Set<String>()
            var inline = Set<String>()

            var isEmpty: Bool {
                candidate.isEmpty && inline.isEmpty
            }
        }

        private static func decisionReasonSets(in fields: [String: String]) -> DecisionReasonSets {
            var reasonSets = DecisionReasonSets()
            for (key, value) in fields {
                if Self.key(key, hasDiagnosticSuffix: "candidateQuality.reason"),
                   Self.isBlockingAction(
                       Self.pairedFieldValue(
                           in: fields,
                           reasonKey: key,
                           reasonSuffix: "candidateQuality.reason",
                           actionSuffix: "candidateQuality.action"
                       ),
                       acceptedActions: ["accept"]
                   ),
                   value != "accepted",
                   let reason = Self.sanitizedCountKey(value) {
                    reasonSets.candidate.insert(reason)
                } else if Self.key(key, hasDiagnosticSuffix: "inlineAvailability.reason"),
                          Self.isBlockingAction(
                              Self.pairedFieldValue(
                                  in: fields,
                                  reasonKey: key,
                                  reasonSuffix: "inlineAvailability.reason",
                                  actionSuffix: "inlineAvailability.action"
                              ),
                              acceptedActions: ["show"]
                          ),
                          let reason = Self.sanitizedCountKey(value) {
                    reasonSets.inline.insert(reason)
                }
            }
            return reasonSets
        }

        private static func decisionBlockerFingerprint(
            traceId: String?,
            fields: [String: String]
        ) -> String? {
            var parts: [String] = []
            if let primaryLayer = sanitizedCountKey(fields["primaryBlocker.layer"]),
               let primaryReason = sanitizedCountKey(fields["primaryBlocker.reason"]) {
                parts.append("primary:\(primaryLayer):\(primaryReason)")
            }
            let reasonSets = decisionReasonSets(in: fields)
            parts += reasonSets.candidate.sorted().map { "candidate:\($0)" }
            parts += reasonSets.inline.sorted().map { "inline:\($0)" }
            guard !parts.isEmpty else { return nil }
            return ([sanitizedCountKey(traceId) ?? "trace:nil"] + parts).joined(separator: "|")
        }

        private static func isBlockingAction(
            _ action: String?,
            acceptedActions: Set<String>
        ) -> Bool {
            guard let action = sanitizedCountKey(action) else { return true }
            return !acceptedActions.contains(action)
        }

        private static func key(_ key: String, hasDiagnosticSuffix suffix: String) -> Bool {
            key == suffix || key.hasSuffix(".\(suffix)")
        }

        private static func pairedFieldValue(
            in fields: [String: String],
            reasonKey: String,
            reasonSuffix: String,
            actionSuffix: String
        ) -> String? {
            guard key(reasonKey, hasDiagnosticSuffix: reasonSuffix) else { return nil }
            let prefix = reasonKey.dropLast(reasonSuffix.count)
            return fields["\(prefix)\(actionSuffix)"]
        }

        private static func recordsAutocompleteDecisionBlockers(_ name: String) -> Bool {
            name == "runtimePipeline.autocomplete.displayCleared" ||
                recordsAutocompleteSessionUpdate(name)
        }

        private static func recordsAutocompleteSessionUpdate(_ name: String) -> Bool {
            guard name.hasPrefix("runtimePipeline.autocomplete."),
                  let eventName = name.split(separator: ".").last else {
                return false
            }
            return eventName.lowercased().hasSuffix("sessionupdated")
        }

        private static func recordsPreApplyClearDecisionBlockers(
            _ name: String,
            fields: [String: String]
        ) -> Bool {
            guard name != "runtimePipeline.autocomplete.displayCleared",
                  recordsAutocompleteDecisionBlockers(name),
                  fields["display"] == "clear" else {
                return false
            }
            return true
        }
    }

    private struct HealthBucket: Codable {
        var eventCounts: [String: Int] = [:]
        var spanCounts: [String: Int] = [:]
        var slowSpanCounts: [String: Int] = [:]
        var lastSeenAt: String = ""
        var lastDetailKey: Int?
        var lastTraceId: String?
    }

    private struct ScopedDiagnosticsState {
        var eventCounts: [String: Int] = [:]
        var subsystemCounts: [String: Int] = [:]
        var spanStats: [String: SpanAggregate] = [:]
        var diagnosticCounters = SuggestionDiagnosticCounters()
        var healthBuckets: [String: HealthBucket] = [:]
        var warningCount = 0
        var lastRecordName: String?
        var lastRecordAt: Date?
        var lastDetailKey: Int?
    }

    private struct ResourceSnapshot: Codable, Equatable, Sendable {
        let residentMemoryMB: Double?
        let physicalFootprintMB: Double?
        let cpuPercent: Double?
        let totalCPUSeconds: Double?
        let physicalMemoryMB: Double
        let processorCount: Int
    }

    private struct RecordingPerformanceSnapshot: Codable, Sendable {
        let queuedOperationLimit: Int
        let queuedOperationCount: Int
        let maximumObservedQueuedOperationCount: Int
        let queueOverflowDroppedRecordCount: Int
        let queueOverflowDroppedUnscopedRecordCount: Int
        let queueOverflowDroppedRecordCountByScopePath: [String: Int]
    }

    private final class RecordingSnapshotResult<Value>:
        @unchecked Sendable
    {
        private enum Storage {
            case empty
            case value(Value)
        }

        private var storage = Storage.empty

        func store(_ value: Value) {
            storage = .value(value)
        }

        func take() -> Value {
            guard case let .value(value) = storage else {
                preconditionFailure(
                    "Recording snapshot completed without a result"
                )
            }
            return value
        }
    }

    private let directoryURL: URL
    private let previousRunDirectoryURL: URL?
    private let fileManager: FileManager
    private let writer: DevelopmentDiagnosticsFileWriter
    private let recordsAsynchronously: Bool
    private let recordingQueue: DispatchQueue
    private let recordingQueueKey = DispatchSpecificKey<UInt8>()
    private let recordingSubmissionLock = NSRecursiveLock()
    private let recordingPerformanceLock = NSLock()
    private let resourceSampleMinInterval: TimeInterval
    private let snapshotWriteMinInterval: TimeInterval
    private let healthBucketWriteMinInterval: TimeInterval
    private let healthAnomalySampleLimit: Int
    private let absoluteTime: () -> CFAbsoluteTime
    private let uptimeNanoseconds: () -> UInt64
    private let lock = NSRecursiveLock()
    private let encoder: JSONEncoder
    private let isoFormatter = ISO8601DateFormatter()

    private var runId = UUID().uuidString
    private var runStartedAt = Date()
    private var isFinishingRun = false
    private var sequence = 0
    private var eventCounts: [String: Int] = [:]
    private var subsystemCounts: [String: Int] = [:]
    private var spanStats: [String: SpanAggregate] = [:]
    private var diagnosticCounters = SuggestionDiagnosticCounters()
    private var healthBuckets: [String: HealthBucket] = [:]
    private var warningCount = 0
    private var lastRecordName: String?
    private var lastRecordAt: Date?
    private var lastDetailKey: Int?
    private var currentRunRecord: RunRecord?
    private var scopedStates: [String: ScopedDiagnosticsState] = [:]
    private var initializedScopes: Set<String> = []
    private var lastCPUSample: (wall: Date, cpuSeconds: Double)?
    private var lastResourceSnapshot: ResourceSnapshot?
    private var lastResourceSnapshotAt: Date?
    private var traceStartTimes: [String: DiagnosticTraceStart] = [:]
    private var traceStartOrder: [String] = []
    private var revealOpportunityAnchorsByAppBundleId:
        [String: RevealOpportunityAnchors] = [:]
    private var lastSnapshotWriteAt: Date?
    private var lastHealthBucketWriteAt: Date?
    private var lastScopedSnapshotWriteAt: [String: Date] = [:]
    private var pendingSnapshotFlushTask: Task<Void, Never>?
    private var pendingSnapshotFlushToken: UInt64?
    private var nextSnapshotFlushToken: UInt64 = 0
    private var healthAnomalySamplesWritten = 0
    private var healthAnomalySamplesWrittenByKind: [String: Int] = [:]
    private var activeDisplayLifecycles: [String: ActiveDisplayLifecycle] = [:]
    private var activeDisplayLifecycleOrder: [String] = []
    private var activeDisplayLifecycleKeysByDisplay: [String: String] = [:]
    private var terminalDisplayLifecycleKeys: Set<String> = []
    private var terminalDisplayLifecycleKeyOrder: [String] = []
    private var acceptsRecordSubmissions = true
    private var nextTraceIdentifier = 0
    private var queuedRecordingOperationCount = 0
    private var maximumObservedQueuedRecordingOperationCount = 0
    private var queueOverflowDroppedRecordCount = 0
    private var queueOverflowDroppedUnscopedRecordCount = 0
    private var queueOverflowDroppedRecordCountByScopePath:
        [String: Int] = [:]
    private let activeDisplayLifecycleLimit = 128
    private let terminalDisplayLifecycleLimit = 512

    internal init(
        directory: String,
        previousRunDirectory: String? = nil,
        fileManager: FileManager = .default,
        maxJSONLBytes: UInt64 = 20 * 1024 * 1024,
        maxDirectoryBytes: UInt64 = 64 * 1024 * 1024,
        asyncWrites: Bool = false,
        resourceSampleMinInterval: TimeInterval = 0.25,
        snapshotWriteMinInterval: TimeInterval = 2.0,
        healthBucketWriteMinInterval: TimeInterval = 2.0,
        healthAnomalySampleLimit: Int = 1_000,
        absoluteTime: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent,
        uptimeNanoseconds: @escaping () -> UInt64 = {
            DispatchTime.now().uptimeNanoseconds
        }
    ) {
        self.directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        self.previousRunDirectoryURL = previousRunDirectory.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        self.fileManager = fileManager
        self.resourceSampleMinInterval = resourceSampleMinInterval
        self.snapshotWriteMinInterval = snapshotWriteMinInterval
        self.healthBucketWriteMinInterval = healthBucketWriteMinInterval
        self.healthAnomalySampleLimit = healthAnomalySampleLimit
        self.absoluteTime = absoluteTime
        self.uptimeNanoseconds = uptimeNanoseconds
        self.recordsAsynchronously = asyncWrites
        self.recordingQueue = DispatchQueue(
            label: "com.spelltype.development-diagnostics-recorder",
            qos: .utility
        )
        self.writer = DevelopmentDiagnosticsFileWriter(
            directoryURL: directoryURL,
            fileManager: fileManager,
            maxJSONLBytes: maxJSONLBytes,
            maxDirectoryBytes: maxDirectoryBytes,
            asyncWrites: asyncWrites
        )
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.sortedKeys]
        self.recordingQueue.setSpecific(key: recordingQueueKey, value: 1)
    }

    public func isRecordingEnabled() -> Bool {
        DevelopmentDiagnosticsConfiguration.isEnabled
    }

    public func usesCompactTextSnapshots() -> Bool {
        false
    }

    public func compactTextSnapshot(_ value: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return textSnapshotSummary(value)
    }

    public func compactTextCollectionSnapshot(partCount: Int, totalLength: Int) -> String {
        lock.lock()
        defer { lock.unlock() }
        return textCollectionSnapshotSummary(partCount: partCount, totalLength: totalLength)
    }

    private func submitRecording(
        appBundleId: String?,
        _ makeOperation: () -> (@Sendable () -> Void)
    ) {
        recordingSubmissionLock.lock()
        guard acceptsRecordSubmissions else {
            recordingSubmissionLock.unlock()
            return
        }
        if recordsAsynchronously {
            recordingPerformanceLock.lock()
            guard queuedRecordingOperationCount <
                    Self.maximumQueuedRecordingOperationCount else {
                queueOverflowDroppedRecordCount += 1
                if let appBundleId,
                   let scopePath = Self.scopePath(
                       kind: "apps",
                       rawId: appBundleId
                   ) {
                    queueOverflowDroppedRecordCountByScopePath[
                        scopePath,
                        default: 0
                    ] += 1
                } else {
                    queueOverflowDroppedUnscopedRecordCount += 1
                }
                recordingPerformanceLock.unlock()
                recordingSubmissionLock.unlock()
                return
            }
            queuedRecordingOperationCount += 1
            maximumObservedQueuedRecordingOperationCount = max(
                maximumObservedQueuedRecordingOperationCount,
                queuedRecordingOperationCount
            )
            recordingPerformanceLock.unlock()
            let operation = makeOperation()
            recordingQueue.async { [self] in
                operation()
                recordingPerformanceLock.lock()
                queuedRecordingOperationCount -= 1
                recordingPerformanceLock.unlock()
            }
            recordingSubmissionLock.unlock()
            return
        }
        let operation = makeOperation()
        operation()
        recordingSubmissionLock.unlock()
    }

    private func recordingPerformanceSnapshot() ->
        RecordingPerformanceSnapshot {
        recordingPerformanceLock.lock()
        defer { recordingPerformanceLock.unlock() }
        return RecordingPerformanceSnapshot(
            queuedOperationLimit:
                Self.maximumQueuedRecordingOperationCount,
            queuedOperationCount: queuedRecordingOperationCount,
            maximumObservedQueuedOperationCount:
                maximumObservedQueuedRecordingOperationCount,
            queueOverflowDroppedRecordCount:
                queueOverflowDroppedRecordCount,
            queueOverflowDroppedUnscopedRecordCount:
                queueOverflowDroppedUnscopedRecordCount,
            queueOverflowDroppedRecordCountByScopePath:
                queueOverflowDroppedRecordCountByScopePath
        )
    }

    private func evidenceIntegrity(
        scopePath: String?
    ) -> DevelopmentDiagnosticsEvidenceIntegrity {
        evidenceIntegrity(
            scopePath: scopePath,
            recordingPerformance: recordingPerformanceSnapshot(),
            writerPerformance: writer.performanceSnapshot()
        )
    }

    private func evidenceIntegrity(
        scopePath: String?,
        recordingPerformance: RecordingPerformanceSnapshot,
        writerPerformance: DevelopmentDiagnosticsFileWriter.PerformanceSnapshot
    ) -> DevelopmentDiagnosticsEvidenceIntegrity {
        // A record submitted for one app may terminate and be mirrored to a
        // reveal-opportunity scope owned by another app. Once a record is
        // dropped at admission, that eventual owner is unknowable. Scoped
        // completeness therefore has to use the global drop count.
        _ = scopePath
        let recorderDroppedRecordCount =
            recordingPerformance.queueOverflowDroppedRecordCount
        return DevelopmentDiagnosticsEvidenceIntegrity(
            recorderDroppedRecordCount: recorderDroppedRecordCount,
            writerFailedWriteCount:
                writerPerformance.failedEvidenceWriteCount,
            writerFailedWriteByteCount:
                writerPerformance.failedEvidenceWriteByteCount,
            writerFailedEncodingCount:
                writerPerformance.failedEvidenceEncodingCount,
            writerQueuedOperationCount:
                writerPerformance.queuedEvidenceOperationCount,
            writerPendingWriteBytes:
                writerPerformance.pendingEvidenceWriteBytes,
            writerEvidenceEvictionCount:
                writerPerformance.evidenceEvictionCount,
            writerEvidenceEvictionByteCount:
                writerPerformance.evidenceEvictionByteCount
        )
    }

    private func projectionIntegrity(
        writerPerformance:
            DevelopmentDiagnosticsFileWriter.PerformanceSnapshot
    ) -> DevelopmentDiagnosticsProjectionIntegrity {
        DevelopmentDiagnosticsProjectionIntegrity(
            writerFailedWriteCount:
                writerPerformance.failedProjectionWriteCount,
            writerFailedWriteByteCount:
                writerPerformance.failedProjectionWriteByteCount,
            writerFailedEncodingCount:
                writerPerformance.failedProjectionEncodingCount,
            writerQueuedOperationCount:
                writerPerformance.queuedProjectionOperationCount,
            writerPendingWriteBytes:
                writerPerformance.pendingProjectionWriteBytes,
            writerProjectionEvictionCount:
                writerPerformance.projectionEvictionCount,
            writerProjectionEvictionByteCount:
                writerPerformance.projectionEvictionByteCount
        )
    }

    private func evidenceIntegrityDescription(
        _ integrity: DevelopmentDiagnosticsEvidenceIntegrity
    ) -> String {
        guard !integrity.isComplete else { return "complete" }
        return "incomplete droppedRecords=\(integrity.recorderDroppedRecordCount) failedEvidenceWrites=\(integrity.writerFailedWriteCount) failedEvidenceWriteBytes=\(integrity.writerFailedWriteByteCount) failedEvidenceEncodings=\(integrity.writerFailedEncodingCount) queuedEvidenceWriterOperations=\(integrity.writerQueuedOperationCount) pendingEvidenceWriteBytes=\(integrity.writerPendingWriteBytes) evidenceEvictions=\(integrity.writerEvidenceEvictionCount) evidenceEvictionBytes=\(integrity.writerEvidenceEvictionByteCount)"
    }

    private func projectionIntegrityDescription(
        _ integrity: DevelopmentDiagnosticsProjectionIntegrity
    ) -> String {
        guard !integrity.isComplete else { return "complete" }
        return "incomplete failedProjectionWrites=\(integrity.writerFailedWriteCount) failedProjectionWriteBytes=\(integrity.writerFailedWriteByteCount) failedProjectionEncodings=\(integrity.writerFailedEncodingCount) queuedProjectionWriterOperations=\(integrity.writerQueuedOperationCount) pendingProjectionWriteBytes=\(integrity.writerPendingWriteBytes) projectionEvictions=\(integrity.writerProjectionEvictionCount) projectionEvictionBytes=\(integrity.writerProjectionEvictionByteCount)"
    }

    private func submitRecordingMaintenance(
        _ operation: @escaping @Sendable () -> Void
    ) {
        recordingSubmissionLock.lock()
        guard acceptsRecordSubmissions else {
            recordingSubmissionLock.unlock()
            return
        }
        if recordsAsynchronously {
            recordingQueue.async(execute: operation)
            recordingSubmissionLock.unlock()
            return
        }
        operation()
        recordingSubmissionLock.unlock()
    }

    private func resetRecordingPerformance() {
        recordingPerformanceLock.lock()
        queuedRecordingOperationCount = 0
        maximumObservedQueuedRecordingOperationCount = 0
        queueOverflowDroppedRecordCount = 0
        queueOverflowDroppedUnscopedRecordCount = 0
        queueOverflowDroppedRecordCountByScopePath.removeAll(
            keepingCapacity: true
        )
        recordingPerformanceLock.unlock()
    }

    private func withRecordingBarrier<T>(_ operation: () -> T) -> T {
        recordingSubmissionLock.lock()
        defer { recordingSubmissionLock.unlock() }
        guard recordsAsynchronously,
              DispatchQueue.getSpecific(key: recordingQueueKey) == nil else {
            return operation()
        }
        return recordingQueue.sync(execute: operation)
    }

    /// Reads a coherent recorder prefix while holding the submission lock only
    /// long enough to order the snapshot against reset and finish. New
    /// input-path records remain free to enqueue or take the bounded drop path
    /// while the caller waits for the recorder backlog.
    private func withRecordingSnapshot<T>(
        _ operation: @escaping @Sendable () -> T
    ) -> T {
        guard recordsAsynchronously,
              DispatchQueue.getSpecific(key: recordingQueueKey) == nil else {
            return operation()
        }
        let result = RecordingSnapshotResult<T>()
        let workItem = DispatchWorkItem {
            result.store(operation())
        }
        recordingSubmissionLock.lock()
        recordingQueue.async(execute: workItem)
        recordingSubmissionLock.unlock()
        workItem.wait()
        return result.take()
    }

    /// Clears stale diagnostics and starts a fresh development run.
    public func startNewRun(reason: String) {
        guard isRecordingEnabled() else { return }
        withRecordingBarrier {
            lock.lock()
            defer { lock.unlock() }

            guard writer.resetDirectory(
                preservingPreviousRunAt: previousRunDirectoryURL
            ) else {
                acceptsRecordSubmissions = false
                Self.logger.error(
                    "Run rotation failed; structured recording disabled to preserve existing evidence"
                )
                return
            }
            resetRecordingPerformance()

            runId = UUID().uuidString
            runStartedAt = Date()
            isFinishingRun = false
            acceptsRecordSubmissions = true
            nextTraceIdentifier = 0
            sequence = 0
            eventCounts.removeAll(keepingCapacity: true)
            subsystemCounts.removeAll(keepingCapacity: true)
            spanStats.removeAll(keepingCapacity: true)
            diagnosticCounters = SuggestionDiagnosticCounters()
            healthBuckets.removeAll(keepingCapacity: true)
            warningCount = 0
            lastRecordName = nil
            lastRecordAt = nil
            lastDetailKey = nil
            scopedStates.removeAll(keepingCapacity: true)
            initializedScopes.removeAll(keepingCapacity: true)
            lastCPUSample = nil
            lastResourceSnapshot = nil
            lastResourceSnapshotAt = nil
            traceStartTimes.removeAll(keepingCapacity: true)
            traceStartOrder.removeAll(keepingCapacity: true)
            revealOpportunityAnchorsByAppBundleId.removeAll(keepingCapacity: true)
            lastSnapshotWriteAt = nil
            lastHealthBucketWriteAt = nil
            lastScopedSnapshotWriteAt.removeAll(keepingCapacity: true)
            cancelPendingSnapshotFlushLocked()
            healthAnomalySamplesWritten = 0
            healthAnomalySamplesWrittenByKind.removeAll(keepingCapacity: true)
            activeDisplayLifecycles.removeAll(keepingCapacity: true)
            activeDisplayLifecycleOrder.removeAll(keepingCapacity: true)
            activeDisplayLifecycleKeysByDisplay.removeAll(keepingCapacity: true)
            terminalDisplayLifecycleKeys.removeAll(keepingCapacity: true)
            terminalDisplayLifecycleKeyOrder.removeAll(keepingCapacity: true)

            let runRecord = RunRecord(
                runId: runId,
                startedAt: timestamp(runStartedAt),
                reason: reason,
                processId: ProcessInfo.processInfo.processIdentifier,
                executableName: ProcessInfo.processInfo.processName,
                spellTypeVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
                build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
                macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                physicalMemoryMB: bytesToMB(ProcessInfo.processInfo.physicalMemory),
                processorCount: ProcessInfo.processInfo.processorCount
            )
            currentRunRecord = runRecord
            writeJSONFile(
                runRecord,
                to: "run.json",
                purpose: .evidence
            )

            appendText("# SpellType development diagnostics\n\n", to: "timeline.md")
            appendTimelineLocked("run.start reason=\(reason) pid=\(ProcessInfo.processInfo.processIdentifier)")
            writeLatestStateLocked(force: true)
        }
    }

    /// Creates a trace id suitable for grouping related diagnostic records.
    public func nextTraceId(prefix: String = "trace") -> String {
        recordingSubmissionLock.lock()
        defer { recordingSubmissionLock.unlock() }
        guard acceptsRecordSubmissions else {
            return "\(prefix)-run-finishing"
        }
        nextTraceIdentifier += 1
        return "\(prefix)-\(nextTraceIdentifier)-\(UUID().uuidString.prefix(8))"
    }

    public func beginSpan(
        _ name: String,
        subsystem: String,
        traceId: String? = nil,
        appBundleId: String? = nil,
        budgetMs: @autoclosure () -> Double? = nil,
        fields: @autoclosure () -> [String: String] = [:]
    ) -> DevelopmentDiagnosticSpan {
        guard isRecordingEnabled() else {
            return DevelopmentDiagnosticSpan()
        }
        recordingSubmissionLock.lock()
        let canBeginSpan = acceptsRecordSubmissions
        recordingSubmissionLock.unlock()
        guard canBeginSpan else {
            return DevelopmentDiagnosticSpan()
        }
        let resolvedTraceId = traceId ?? DevelopmentDiagnosticTrace.currentTraceId
        return DevelopmentDiagnosticSpan(
            diagnostics: self,
            name: name,
            subsystem: subsystem,
            traceId: resolvedTraceId,
            appBundleId: appBundleId,
            budgetMs: budgetMs(),
            fields: fields()
        )
    }

    public func recordEvent(
        _ name: String,
        subsystem: String,
        traceId: String? = nil,
        appBundleId: String? = nil,
        fields: @autoclosure () -> [String: String] = [:],
        includeResource: Bool = false,
        forceSnapshot: Bool = false
    ) {
        guard isRecordingEnabled() else { return }
        submitRecording(appBundleId: appBundleId) { [self] in
            let occurredAt = Date()
            let occurredAtAbsoluteTime = absoluteTime()
            let occurredAtUptimeNanoseconds = uptimeNanoseconds()
            let resolvedTraceId =
                traceId ?? DevelopmentDiagnosticTrace.currentTraceId
            let capturedFields = fields()
            let capture = EventCapture(
                occurredAt: occurredAt,
                occurredAtAbsoluteTime: occurredAtAbsoluteTime,
                occurredAtUptimeNanoseconds: occurredAtUptimeNanoseconds,
                enqueuedAtUptimeNanoseconds: uptimeNanoseconds(),
                name: name,
                subsystem: subsystem,
                traceId: resolvedTraceId,
                appBundleId: appBundleId,
                fields: capturedFields,
                includeResource: includeResource,
                forceSnapshot: forceSnapshot
            )
            return { [self] in
                recordEvent(capture)
            }
        }
    }

    private func recordEvent(_ capture: EventCapture) {
        var rawFields = capture.fields
        addIngestionQueueLag(to: &rawFields, enqueuedAt: capture.enqueuedAtUptimeNanoseconds)
        var summaryFields = sanitizedFields(rawFields, view: .summary)
        var detailFields = sanitizedFields(rawFields, view: .detail)
        lock.lock()
        defer { lock.unlock() }
        if isFinishingRun,
           capture.name != "run.finish",
           capture.name != "diagnostics.revealOpportunityTerminal" {
            return
        }
        ensureRunDirectoryLocked()
        let latencyFields = traceLatencyFieldsLocked(
            name: capture.name,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            fields: rawFields,
            nowUptimeNanoseconds: capture.occurredAtUptimeNanoseconds
        )
        for (key, value) in latencyFields {
            summaryFields[key] = value
            detailFields[key] = value
        }
        let revealOpportunityOwnerAppBundleId =
            summaryFields["revealOpportunityTerminalOutcome"] == nil
                ? nil
                : normalizedDiagnosticAppBundleId(
                    summaryFields["revealOpportunityAppBundleId"]
                )
        let terminalBelongsToDifferentApp =
            revealOpportunityOwnerAppBundleId != nil &&
            revealOpportunityOwnerAppBundleId !=
                normalizedDiagnosticAppBundleId(capture.appBundleId)
        let scopedSummaryFields = terminalBelongsToDifferentApp
            ? removingRevealOpportunityTerminalFields(summaryFields)
            : summaryFields
        let scopedDetailFields = terminalBelongsToDifferentApp
            ? removingRevealOpportunityTerminalFields(detailFields)
            : detailFields
        let lifecycleFields = rawFields.merging(latencyFields) { raw, _ in raw }
        let terminalDisplayLifecycles = updateDisplayLifecyclesLocked(
            name: capture.name,
            appBundleId: capture.appBundleId,
            fields: lifecycleFields,
            now: capture.occurredAtAbsoluteTime
        )

        sequence += 1
        let detailKey = sequence
        summaryFields["_diagnostics.detailKey"] = String(detailKey)
        detailFields["_diagnostics.detailKey"] = String(detailKey)
        eventCounts[capture.name, default: 0] += 1
        subsystemCounts[capture.subsystem, default: 0] += 1
        diagnosticCounters.recordEvent(
            name: capture.name,
            fields: summaryFields,
            traceId: capture.traceId
        )
        lastRecordName = capture.name
        lastRecordAt = capture.occurredAt
        lastDetailKey = detailKey

        let writeHealthAnomaly = shouldWriteHealthAnomalyEventLocked(
            name: capture.name,
            fields: summaryFields
        )
        let resource = capture.includeResource ? sampleResourcesLocked() : nil
        let record = EventRecord(
            sequence: sequence,
            detailKey: detailKey,
            runId: runId,
            timestamp: timestamp(capture.occurredAt),
            uptimeMs: uptimeMs(at: capture.occurredAt),
            subsystem: capture.subsystem,
            name: capture.name,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            fields: summaryFields,
            resource: resource
        )
        let detailRecord = EventRecord(
            sequence: sequence,
            detailKey: detailKey,
            runId: runId,
            timestamp: record.timestamp,
            uptimeMs: record.uptimeMs,
            subsystem: capture.subsystem,
            name: capture.name,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            fields: detailFields,
            resource: resource
        )
        let scopedDetailRecord = EventRecord(
            sequence: sequence,
            detailKey: detailKey,
            runId: runId,
            timestamp: record.timestamp,
            uptimeMs: record.uptimeMs,
            subsystem: capture.subsystem,
            name: capture.name,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            fields: scopedDetailFields,
            resource: resource
        )
        let eventScopePaths = scopePaths(appBundleId: capture.appBundleId)
        for scopePath in eventScopePaths {
            ensureScopeInitializedLocked(scopePath, at: capture.occurredAt)
        }
        for lifecycle in terminalDisplayLifecycles {
            diagnosticCounters.recordDisplayLifecycle(lifecycle)
            let lifecycleScopePaths = scopePaths(appBundleId: lifecycle.appBundleId)
            for scopePath in lifecycleScopePaths {
                ensureScopeInitializedLocked(
                    scopePath,
                    at: capture.occurredAt
                )
                mutateScopedState(scopePath) { state in
                    state.diagnosticCounters.recordDisplayLifecycle(lifecycle)
                }
            }
            appendJSONLine(
                lifecycle,
                to: ["display-lifecycles.jsonl"] + lifecycleScopePaths.map {
                    scopedFile(scopePath: $0, "display-lifecycles.jsonl")
                }
            )
        }
        appendJSONLine(
            detailRecord,
            to: ["events.jsonl"]
        )
        appendJSONLine(
            scopedDetailRecord,
            to: eventScopePaths.map {
                scopedFile(scopePath: $0, "events.jsonl")
            }
        )
        appendTimelineLocked(
            timelineLine(
                kind: "event",
                subsystem: capture.subsystem,
                name: capture.name,
                traceId: capture.traceId,
                fields: detailFields
            ),
            at: capture.occurredAt
        )
        if writeHealthAnomaly {
            appendJSONLine(
                record,
                to: ["anomalies.jsonl"] + eventScopePaths.map { scopedFile(scopePath: $0, "anomalies.jsonl") }
            )
        }
        updateHealthBucketLocked(
            name: capture.name,
            detailKey: detailKey,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            occurredAt: capture.occurredAt
        )
        writeLatestCycleLocked(detailRecord)
        mirrorEventToScopesLocked(
            record,
            detailRecord: detailRecord,
            name: capture.name,
            subsystem: capture.subsystem,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            fields: scopedSummaryFields,
            detailFields: scopedDetailFields,
            scopePaths: eventScopePaths,
            forceSnapshot: capture.forceSnapshot,
            occurredAt: capture.occurredAt
        )
        if terminalBelongsToDifferentApp,
           let revealOpportunityOwnerAppBundleId {
            mirrorRevealOpportunityTerminalToOwnerScopeLocked(
                sourceRecord: record,
                ownerAppBundleId: revealOpportunityOwnerAppBundleId,
                traceId: capture.traceId,
                fields: revealOpportunityTerminalOnlyFields(summaryFields),
                detailFields:
                    revealOpportunityTerminalOnlyFields(detailFields),
                forceSnapshot: capture.forceSnapshot,
                occurredAt: capture.occurredAt
            )
        }
        writeLatestStateLocked(force: capture.forceSnapshot)
    }

    private func updateDisplayLifecyclesLocked(
        name: String,
        appBundleId: String?,
        fields: [String: String],
        now: CFAbsoluteTime
    ) -> [DisplayLifecycleTerminalRecord] {
        guard let appBundleId = normalizedDiagnosticAppBundleId(appBundleId) else {
            return []
        }
        var terminals: [DisplayLifecycleTerminalRecord] = []

        let surfaceID = lifecycleSurfaceID(from: fields)
        let displayID = lifecycleDisplayID(from: fields)
        let opportunityID = lifecycleOpportunityID(from: fields)
        let isOpportunityStart = fields["lifecycle.opportunityEvent"] == "started" ||
            lifecycleHasDecision(named: "candidate.opportunityStarted", fields: fields)
        var lifecycleKey: String?

        if let opportunityID,
           let existingKey = activeDisplayLifecycles.first(where: { _, active in
               active.appBundleId == appBundleId &&
                   active.opportunityID == opportunityID
           })?.key {
            lifecycleKey = existingKey
        } else if let surfaceID, let opportunityID {
            let key = opportunityLifecycleKey(
                appBundleId: appBundleId,
                surfaceID: surfaceID,
                opportunityID: opportunityID
            )
            guard !terminalDisplayLifecycleKeys.contains(key) else {
                return terminals
            }
            if activeDisplayLifecycles[key] == nil {
                let replacedKeys = activeDisplayLifecycles.compactMap { priorKey, active in
                    active.appBundleId == appBundleId &&
                        active.surfaceID == surfaceID &&
                        priorKey != key
                        ? priorKey
                        : nil
                }
                if !replacedKeys.isEmpty {
                    // An ordinary late event can never retake ownership from the
                    // current opportunity. Only AutoComplete's explicit start
                    // transition may supersede it.
                    guard isOpportunityStart else { return terminals }
                    for replacedKey in replacedKeys {
                        let replaced = activeDisplayLifecycles[replacedKey]
                        if let terminal = terminalDisplayLifecycle(
                            key: replacedKey,
                            now: now,
                            reason: replaced?.pendingTerminalReason ??
                                "supersededByOpportunity",
                            superseded: replaced?.pendingTerminalReason == nil
                                ? true
                                : replaced?.pendingTerminalSuperseded ?? false
                        ) {
                            terminals.append(terminal)
                        }
                    }
                }
                ensureLifecycle(
                    key: key,
                    appBundleId: appBundleId,
                    surfaceID: surfaceID,
                    opportunityID: opportunityID,
                    displayID: displayID,
                    now: now,
                    fields: fields,
                    terminals: &terminals
                )
            }
            lifecycleKey = key
        }

        if name == "runtimePipeline.autocomplete.displayRendered",
           let surfaceID,
           let displayID {
            let renderedDisplayKey = displayLifecycleKey(
                appBundleId: appBundleId,
                surfaceID: surfaceID,
                displayID: displayID
            )
            guard !terminalDisplayLifecycleKeys.contains(renderedDisplayKey) else {
                return terminals
            }
            let key: String
            if let lifecycleKey {
                key = lifecycleKey
            } else if let activeKey = activeDisplayLifecycleKey(
                appBundleId: appBundleId,
                surfaceID: surfaceID,
                displayID: nil
            ) {
                key = activeKey
            } else {
                key = renderedDisplayKey
                ensureLifecycle(
                    key: key,
                    appBundleId: appBundleId,
                    surfaceID: surfaceID,
                    opportunityID: nil,
                    displayID: displayID,
                    now: now,
                    fields: fields,
                    terminals: &terminals
                )
            }
            registerRenderedDisplay(
                displayID,
                key: key,
                appBundleId: appBundleId,
                surfaceID: surfaceID,
                now: now,
                fields: fields
            )
            updateLifecycleSnapshot(key: key, fields: fields, now: now)
            activeDisplayLifecycles[key]?.pendingTerminalReason = nil
            activeDisplayLifecycles[key]?.pendingTerminalSuperseded = false
            return terminals
        }

        if lifecycleKey == nil, let surfaceID {
            lifecycleKey = activeDisplayLifecycleKey(
                appBundleId: appBundleId,
                surfaceID: surfaceID,
                displayID: displayID
            )
        }
        guard let key = lifecycleKey else { return terminals }
        updateLifecycleSnapshot(key: key, fields: fields, now: now)
        let semanticTerminal = semanticLifecycleTerminal(fields: fields)

        if isAutocompleteSessionUpdateEvent(name) {
            let insertedCharacters = lifecycleDecisionTextLength(
                named: "manualGhost.inserted",
                fields: fields
            )
            if insertedCharacters > 0 {
                activeDisplayLifecycles[key]?.grossManualMatchedCharacters +=
                    insertedCharacters
            }
            let manualRestoredCharacters = lifecycleDecisionTextLength(
                named: "manualGhost.restored",
                with: "restorationSource",
                equalTo: "manualGhostConsumption",
                fields: fields
            )
            if manualRestoredCharacters > 0 {
                activeDisplayLifecycles[key]?.manualRestoredCharacters +=
                    manualRestoredCharacters
            }
            let pendingTabRestoredCharacters = lifecycleDecisionTextLength(
                named: "manualGhost.restored",
                with: "restorationSource",
                equalTo: "pendingTabAcceptance",
                fields: fields
            )
            if pendingTabRestoredCharacters > 0 {
                activeDisplayLifecycles[key]?.pendingTabAcceptanceRestoredCharacters +=
                    pendingTabRestoredCharacters
            }
            if lifecycleHasDecision(
                named: "surface.typedInsertionCleared",
                reason: "manualInsertionDidNotConsumeVisibleSuggestion",
                fields: fields
            ) {
                activeDisplayLifecycles[key]?.contradiction = true
            }
            if lifecycleHasDecisionField(
                named: "lifecycleOutcome",
                value: "contradiction",
                fields: fields
            ) {
                activeDisplayLifecycles[key]?.contradiction = true
            }
            if lifecycleHasDecisionField(
                named: "lifecycleOutcome",
                value: "proofFailure",
                fields: fields
            ) {
                activeDisplayLifecycles[key]?.proofFailure = true
            }
            activeDisplayLifecycles[key]?.lastObservedAt = now
        }

        if let semanticTerminal,
           name != "runtimePipeline.autocomplete.displayRenderRejected",
           name != "runtimePipeline.autocomplete.displayCleared" {
            activeDisplayLifecycles[key]?.pendingTerminalReason = semanticTerminal.reason
            activeDisplayLifecycles[key]?.pendingTerminalSuperseded =
                semanticTerminal.superseded
            // A semantic terminal owns the candidate boundary. Delay its
            // lifecycle record only while this candidate still owns a
            // physically visible display, so the later physical clear can
            // contribute the complete visible duration. When no display is
            // visible there is no physical settlement left to await; keeping
            // the lifecycle active would let unrelated model requests attach
            // to an already-dead candidate.
            if activeDisplayLifecycles[key]?.currentVisibleSince == nil,
               let record = terminalDisplayLifecycle(
                   key: key,
                   now: now,
                   reason: semanticTerminal.reason,
                   superseded: semanticTerminal.superseded
               ) {
                terminals.append(record)
                return terminals
            }
        }

        if name == "runtimePipeline.autocomplete.accepted" {
            let acceptedCharacters = Int(fields["acceptedTextLength"] ?? "") ?? 0
            activeDisplayLifecycles[key]?.tabAcceptedCharacters += max(0, acceptedCharacters)
            activeDisplayLifecycles[key]?.tabAcceptedUnits += 1
            activeDisplayLifecycles[key]?.lastObservedAt = now
            if semanticTerminal == nil {
                activeDisplayLifecycles[key]?.pendingTerminalReason = nil
                activeDisplayLifecycles[key]?.pendingTerminalSuperseded = false
            }
        }

        if name == "runtimePipeline.autocomplete.displayClearDeferred" {
            activeDisplayLifecycles[key]?.pendingTerminalReason = nil
            activeDisplayLifecycles[key]?.pendingTerminalSuperseded = false
        }

        if name == "runtimePipeline.autocomplete.acceptRejected",
           fields["reason"]?.lowercased().contains("proof") == true {
            activeDisplayLifecycles[key]?.proofFailure = true
            activeDisplayLifecycles[key]?.lastObservedAt = now
        }

        if name == "runtimePipeline.autocomplete.displayRenderRejected" {
            let outcome = fields["lifecycle.outcome"] ?? "rendererFailure"
            switch outcome {
            case "contradiction":
                activeDisplayLifecycles[key]?.contradiction = true
            case "proofFailure":
                activeDisplayLifecycles[key]?.proofFailure = true
            default:
                break
            }
            stopVisibleDuration(key: key, now: now)
            let terminal = semanticTerminal.map { ($0.reason, $0.superseded) } ??
                activeDisplayLifecycles[key]?.pendingTerminalReason.map {
                    (
                        $0,
                        activeDisplayLifecycles[key]?.pendingTerminalSuperseded ?? false
                    )
                }
            if let terminal,
               let record = terminalDisplayLifecycle(
                   key: key,
                   now: now,
                   reason: terminal.0,
                   superseded: terminal.1
               ) {
                terminals.append(record)
            }
            return terminals
        }

        if name == "runtimePipeline.autocomplete.displayCleared" {
            stopVisibleDuration(key: key, now: now)
            let terminal = semanticTerminal.map { ($0.reason, $0.superseded) } ??
                activeDisplayLifecycles[key]?.pendingTerminalReason.map {
                    (
                        $0,
                        activeDisplayLifecycles[key]?.pendingTerminalSuperseded ?? false
                    )
                }
            if let terminal,
               let record = terminalDisplayLifecycle(
                   key: key,
                   now: now,
                   reason: terminal.0,
                   superseded: terminal.1
               ) {
                terminals.append(record)
                return terminals
            }
            if fields["cancellationCachePolicy"] == "invalidateCache",
               fields["decisionCount"] == "0" {
                let followedCommittedAcceptance =
                    activeDisplayLifecycles[key]?.tabAcceptedUnits ?? 0 > 0
                if followedCommittedAcceptance {
                    activeDisplayLifecycles[key]?.proofFailure = true
                }
                if let record = terminalDisplayLifecycle(
                   key: key,
                   now: now,
                   reason: followedCommittedAcceptance
                       ? "hardClearAfterCommittedAcceptance"
                       : "hardClearWithoutSemanticOutcome",
                   superseded: false
                ) {
                    terminals.append(record)
                }
            }
        }
        return terminals
    }

    private func ensureLifecycle(
        key: String,
        appBundleId: String,
        surfaceID: String,
        opportunityID: String?,
        displayID: UInt64?,
        now: CFAbsoluteTime,
        fields: [String: String],
        terminals: inout [DisplayLifecycleTerminalRecord]
    ) {
        guard activeDisplayLifecycles[key] == nil,
              !terminalDisplayLifecycleKeys.contains(key) else { return }
        while activeDisplayLifecycles.count >= activeDisplayLifecycleLimit,
              let oldestKey = activeDisplayLifecycleOrder.first {
            if let terminal = terminalDisplayLifecycle(
                key: oldestKey,
                now: now,
                reason: "trackerCapacityEviction",
                superseded: true
            ) {
                terminals.append(terminal)
            }
        }
        let initialDisplayID = displayID ?? 0
        activeDisplayLifecycles[key] = ActiveDisplayLifecycle(
            appBundleId: appBundleId,
            surfaceID: surfaceID,
            displayID: initialDisplayID,
            displayIDs: [],
            renderCount: 0,
            opportunityID: opportunityID,
            generationPolicyVersion: compactLifecycleValue(
                fields["behavior.generationPolicy"]
            ),
            evidenceSchemaVersion: compactLifecycleValue(
                fields["behavior.evidenceSchema"]
            ),
            authorizationPolicyVersion: compactLifecycleValue(
                fields["behavior.authorizationPolicy"]
            ),
            visiblePolicyVersion: compactLifecycleValue(
                fields["behavior.visiblePolicy"]
            ),
            schemaVersionMismatch: false,
            startedAt: now,
            firstRenderedAt: nil,
            firstRenderLatencyMs: nil,
            currentVisibleSince: nil,
            accumulatedVisibleDurationSeconds: 0,
            lastObservedAt: now,
            authorizationLedger: lifecycleAuthorizationLedger(from: fields),
            modelRequestIDs: lifecycleModelRequestIDs(from: fields),
            pendingTerminalReason: nil,
            pendingTerminalSuperseded: false
        )
        activeDisplayLifecycleOrder.removeAll { $0 == key }
        activeDisplayLifecycleOrder.append(key)
    }

    private func registerRenderedDisplay(
        _ displayID: UInt64,
        key: String,
        appBundleId: String,
        surfaceID: String,
        now: CFAbsoluteTime,
        fields: [String: String]
    ) {
        guard var active = activeDisplayLifecycles[key] else { return }
        active.displayID = displayID
        if !active.displayIDs.contains(displayID) {
            active.displayIDs.append(displayID)
            active.renderCount += 1
        }
        if active.firstRenderedAt == nil {
            active.firstRenderedAt = now
            active.firstRenderLatencyMs = Double(
                fields["firstTypedCharacterToRevealMs"] ??
                    fields["latestTypedCharacterToRevealMs"] ??
                    fields["typingRevealElapsedMs"] ??
                    fields["speculativeChainElapsedMs"] ?? ""
            )
        }
        if active.currentVisibleSince == nil {
            active.currentVisibleSince = now
        }
        active.lastObservedAt = now
        activeDisplayLifecycles[key] = active
        activeDisplayLifecycleKeysByDisplay[displayLifecycleKey(
            appBundleId: appBundleId,
            surfaceID: surfaceID,
            displayID: displayID
        )] = key
    }

    private func stopVisibleDuration(key: String, now: CFAbsoluteTime) {
        guard var active = activeDisplayLifecycles[key],
              let visibleSince = active.currentVisibleSince else { return }
        active.accumulatedVisibleDurationSeconds += max(0, now - visibleSince)
        active.currentVisibleSince = nil
        active.lastObservedAt = now
        activeDisplayLifecycles[key] = active
    }

    private func updateLifecycleSnapshot(
        key: String,
        fields: [String: String],
        now: CFAbsoluteTime
    ) {
        guard var active = activeDisplayLifecycles[key] else { return }
        let generationVersion = mergedLifecycleVersion(
            current: active.generationPolicyVersion,
            observed: fields["behavior.generationPolicy"]
        )
        active.generationPolicyVersion = generationVersion.value
        let evidenceVersion = mergedLifecycleVersion(
            current: active.evidenceSchemaVersion,
            observed: fields["behavior.evidenceSchema"]
        )
        active.evidenceSchemaVersion = evidenceVersion.value
        let authorizationVersion = mergedLifecycleVersion(
            current: active.authorizationPolicyVersion,
            observed: fields["behavior.authorizationPolicy"]
        )
        active.authorizationPolicyVersion = authorizationVersion.value
        let visibleVersion = mergedLifecycleVersion(
            current: active.visiblePolicyVersion,
            observed: fields["behavior.visiblePolicy"]
        )
        active.visiblePolicyVersion = visibleVersion.value
        active.schemaVersionMismatch = active.schemaVersionMismatch ||
            generationVersion.mismatch || evidenceVersion.mismatch ||
            authorizationVersion.mismatch || visibleVersion.mismatch
        if let ledger = lifecycleAuthorizationLedger(from: fields) {
            active.authorizationLedger = ledger
        }
        active.modelRequestIDs.formUnion(lifecycleModelRequestIDs(from: fields))
        active.lastObservedAt = now
        activeDisplayLifecycles[key] = active
    }

    private func mergedLifecycleVersion(
        current: String?,
        observed: String?
    ) -> (value: String?, mismatch: Bool) {
        guard let observed = compactLifecycleValue(observed) else {
            return (current, false)
        }
        guard let current else { return (observed, false) }
        return (current, current != observed)
    }

    private func terminalDisplayLifecycle(
        key: String,
        now: CFAbsoluteTime,
        reason: String,
        superseded: Bool
    ) -> DisplayLifecycleTerminalRecord? {
        guard var active = activeDisplayLifecycles.removeValue(forKey: key) else {
            return nil
        }
        if let visibleSince = active.currentVisibleSince {
            active.accumulatedVisibleDurationSeconds += max(0, now - visibleSince)
            active.currentVisibleSince = nil
        }
        activeDisplayLifecycleOrder.removeAll { $0 == key }
        activeDisplayLifecycleKeysByDisplay = activeDisplayLifecycleKeysByDisplay.filter {
            $0.value != key
        }
        rememberTerminalDisplayLifecycleKey(key)
        for displayID in Set(active.displayIDs + (active.displayID == 0 ? [] : [active.displayID])) {
            rememberTerminalDisplayLifecycleKey(displayLifecycleKey(
                appBundleId: active.appBundleId,
                surfaceID: active.surfaceID,
                displayID: displayID
            ))
        }
        return DisplayLifecycleTerminalRecord(
            runId: runId,
            timestamp: timestamp(),
            appBundleId: active.appBundleId,
            surfaceID: active.surfaceID,
            displayID: active.displayID,
            displayIDs: active.displayIDs,
            renderCount: active.renderCount,
            opportunityID: active.opportunityID,
            generationPolicyVersion: active.generationPolicyVersion,
            evidenceSchemaVersion: active.evidenceSchemaVersion,
            authorizationPolicyVersion: active.authorizationPolicyVersion,
            visiblePolicyVersion: active.visiblePolicyVersion,
            schemaVersionMismatch: active.schemaVersionMismatch,
            firstRenderLatencyMs: active.firstRenderLatencyMs,
            opportunityDurationMs: max(0, now - active.startedAt) * 1_000,
            visibleDurationMs: active.accumulatedVisibleDurationSeconds * 1_000,
            manualMatchedCharacters: active.manualMatchedCharacters,
            grossManualMatchedCharacters: active.grossManualMatchedCharacters,
            manualRestoredCharacters: active.manualRestoredCharacters,
            pendingTabAcceptanceRestoredCharacters:
                active.pendingTabAcceptanceRestoredCharacters,
            tabAcceptedCharacters: active.tabAcceptedCharacters,
            tabAcceptedUnits: active.tabAcceptedUnits,
            authorizationLedger: active.authorizationLedger,
            modelRequestIDs: active.modelRequestIDs.sorted(),
            contradiction: active.contradiction,
            superseded: superseded,
            proofFailure: active.proofFailure,
            terminalReason: reason
        )
    }

    private func rememberTerminalDisplayLifecycleKey(_ key: String) {
        if terminalDisplayLifecycleKeys.insert(key).inserted {
            terminalDisplayLifecycleKeyOrder.append(key)
        }
        while terminalDisplayLifecycleKeyOrder.count > terminalDisplayLifecycleLimit {
            let expired = terminalDisplayLifecycleKeyOrder.removeFirst()
            terminalDisplayLifecycleKeys.remove(expired)
        }
    }

    private func activeDisplayLifecycleKey(
        appBundleId: String,
        surfaceID: String,
        displayID: UInt64?
    ) -> String? {
        if let displayID {
            let displayKey = displayLifecycleKey(
                appBundleId: appBundleId,
                surfaceID: surfaceID,
                displayID: displayID
            )
            return activeDisplayLifecycleKeysByDisplay[displayKey]
                ?? (activeDisplayLifecycles[displayKey] == nil ? nil : displayKey)
        }
        let matches = activeDisplayLifecycles.compactMap { key, active in
            active.appBundleId == appBundleId && active.surfaceID == surfaceID
                ? key
                : nil
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private func displayLifecycleKey(
        appBundleId: String,
        surfaceID: String,
        displayID: UInt64
    ) -> String {
        "\(appBundleId)\u{1f}\(surfaceID)\u{1f}\(displayID)"
    }

    private func opportunityLifecycleKey(
        appBundleId: String,
        surfaceID: String,
        opportunityID: String
    ) -> String {
        "\(appBundleId)\u{1f}\(surfaceID)\u{1f}opportunity:\(opportunityID)"
    }

    private struct SemanticLifecycleTerminal {
        let reason: String
        let superseded: Bool
    }

    private func semanticLifecycleTerminal(
        fields: [String: String]
    ) -> SemanticLifecycleTerminal? {
        for (key, decisionName) in fields
            where key.hasSuffix(".name") && decisionName == "candidate.terminal" {
            let prefix = key.dropLast("name".count)
            let reason = fields["\(prefix)reason"]
            let outcome = fields["\(prefix)lifecycleOutcome"]
            return SemanticLifecycleTerminal(
                reason: reason ?? outcome ?? "candidateTerminal",
                superseded: outcome == "superseded"
            )
        }
        for (key, decisionName) in fields
            where key.hasSuffix(".name") {
            let prefix = key.dropLast("name".count)
            let reason = fields["\(prefix)reason"]
            let outcome = fields["\(prefix)lifecycleOutcome"]
            switch decisionName {
            case "candidate.terminal":
                continue
            case "candidate.dropped":
                return SemanticLifecycleTerminal(
                    reason: reason ?? "candidateDropped",
                    superseded: false
                )
            case "session.reset":
                return SemanticLifecycleTerminal(
                    reason: reason ?? "sessionReset",
                    superseded: false
                )
            case "surface.typedInsertionCleared":
                if reason == "manualInsertionDidNotConsumeVisibleSuggestion" {
                    return SemanticLifecycleTerminal(
                        reason: "typedContradiction",
                        superseded: false
                    )
                }
            default:
                if let outcome,
                   [
                       "dismissed", "reset", "contradiction", "proofFailure",
                       "authorizationFailure", "acceptedReframe",
                   ].contains(outcome) {
                    return SemanticLifecycleTerminal(
                        reason: reason ?? outcome,
                        superseded: false
                    )
                }
            }
        }
        return nil
    }

    private func lifecycleOpportunityID(from fields: [String: String]) -> String? {
        for candidate in [
            fields["lifecycle.opportunityID"],
            fields["candidate.opportunityID"],
        ] {
            if let value = compactLifecycleValue(candidate) {
                return value
            }
        }
        for key in fields.keys.sorted()
            where key.hasSuffix(".candidate.opportunityID") {
            if let value = compactLifecycleValue(fields[key]) {
                return value
            }
        }
        return nil
    }

    private func lifecycleAuthorizationLedger(
        from fields: [String: String]
    ) -> String? {
        for key in fields.keys.sorted()
            where key == "authorization.ledger" ||
                key.hasSuffix(".authorization.ledger") {
            if let value = compactLifecycleValue(fields[key]) {
                return value
            }
        }
        return nil
    }

    private func lifecycleModelRequestIDs(
        from fields: [String: String]
    ) -> Set<UInt64> {
        Set(fields.compactMap { key, value in
            guard key.lowercased().hasSuffix("requestid") else { return nil }
            return UInt64(value)
        })
    }

    private func lifecycleSurfaceID(from fields: [String: String]) -> String? {
        if let value = compactLifecycleValue(fields["lifecycle.surfaceID"]) {
            return value
        }
        for key in fields.keys.sorted()
            where key == "candidate.surfaceID" ||
                key.hasSuffix(".candidate.surfaceID") {
            if let value = compactLifecycleValue(fields[key]) {
                return value
            }
        }
        for candidate in [
            fields["surfaceID"],
            fields["surface.surfaceID"],
            fields["rejectedSurfaceID"],
            fields["display.surfaceID"],
            fields["clearSurfaceID"],
        ] {
            if let value = compactLifecycleValue(candidate) {
                return value
            }
        }
        for key in fields.keys.sorted()
            where key.hasSuffix(".surfaceID") {
            if let value = compactLifecycleValue(fields[key]) {
                return value
            }
        }
        return nil
    }

    private func lifecycleDisplayID(from fields: [String: String]) -> UInt64? {
        for candidate in [
            fields["lifecycle.displayID"],
            fields["renderedDisplayID"],
            fields["rejectedDisplayID"],
            fields["display.displayID"],
            fields["displayID"],
        ] {
            if let candidate = compactLifecycleValue(candidate),
               let displayID = UInt64(candidate) {
                return displayID
            }
        }
        return nil
    }

    private func compactLifecycleValue(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              value != "nil" else {
            return nil
        }
        return value
    }

    private func lifecycleDecisionTextLength(
        named decisionName: String,
        fields: [String: String]
    ) -> Int {
        var length = 0
        for (key, value) in fields
            where key.hasSuffix(".name") && value == decisionName {
            let prefix = key.dropLast("name".count)
            length += max(0, Int(fields["\(prefix)textLength"] ?? "") ?? 0)
        }
        return length
    }

    private func lifecycleDecisionTextLength(
        named decisionName: String,
        with fieldName: String,
        equalTo expectedValue: String,
        fields: [String: String]
    ) -> Int {
        var length = 0
        for (key, value) in fields
            where key.hasSuffix(".name") && value == decisionName {
            let prefix = key.dropLast("name".count)
            guard fields["\(prefix)\(fieldName)"] == expectedValue else {
                continue
            }
            length += max(0, Int(fields["\(prefix)textLength"] ?? "") ?? 0)
        }
        return length
    }

    private func isAutocompleteSessionUpdateEvent(_ name: String) -> Bool {
        guard name.hasPrefix("runtimePipeline.autocomplete."),
              let eventName = name.split(separator: ".").last else {
            return false
        }
        return eventName.lowercased().hasSuffix("sessionupdated")
    }

    private func lifecycleHasDecision(
        named decisionName: String,
        reason: String? = nil,
        fields: [String: String]
    ) -> Bool {
        for (key, value) in fields
            where key.hasSuffix(".name") && value == decisionName {
            guard let reason else { return true }
            let prefix = key.dropLast("name".count)
            if fields["\(prefix)reason"] == reason {
                return true
            }
        }
        return false
    }

    private func lifecycleHasDecisionField(
        named fieldName: String,
        value expectedValue: String,
        fields: [String: String]
    ) -> Bool {
        fields.contains { key, value in
            key.hasSuffix(".\(fieldName)") && value == expectedValue
        }
    }

    private func traceLatencyFieldsLocked(
        name: String,
        traceId: String?,
        appBundleId: String?,
        fields: [String: String],
        nowUptimeNanoseconds: UInt64
    ) -> [String: String] {
        let normalizedAppBundleId = normalizedDiagnosticAppBundleId(appBundleId)

        if name == "appSwitch.deferredFrontmostMismatchCaptured" ||
            name == "input.appSwitch.deferredFrontmostMismatchCaptured" {
            guard fields["hasDedicatedRuntimeSupport"] == "true" else {
                return removeAllRevealOpportunitiesLocked(
                    outcome: "censored",
                    reason: "unsupportedAppSwitch",
                    nowUptimeNanoseconds: nowUptimeNanoseconds
                )
            }
            guard let deferredBundleId = normalizedAppBundleId ??
                    normalizedDiagnosticAppBundleId(
                        fields["frontmostBundleId"]
                    ) else {
                return removeAllRevealOpportunitiesLocked(
                    outcome: "censored",
                    reason: "deferredAppSwitchTargetUnavailable",
                    nowUptimeNanoseconds: nowUptimeNanoseconds
                )
            }
            let terminalFields = removeAllRevealOpportunitiesLocked(
                outcome: "censored",
                reason: "deferredFrontmostMismatch",
                nowUptimeNanoseconds: nowUptimeNanoseconds
            )
            if let traceId {
                revealOpportunityAnchorsByAppBundleId[deferredBundleId] =
                    RevealOpportunityAnchors(
                        appSwitch: TypingRevealAnchor(
                            traceId: traceId,
                            startedAtUptimeNanoseconds:
                                trustedUptimeNanoseconds(
                                    fieldNames: [
                                        "activationUptimeNanoseconds",
                                    ],
                                    nowUptimeNanoseconds:
                                        nowUptimeNanoseconds,
                                    fields: fields
                                )
                        ),
                        firstTypedCharacter: nil,
                        latestTypedCharacter: nil,
                        pendingTypedCharacters: nil,
                        surfaceID: nil,
                        appSwitchAnchorWasDeferredAfterKeystroke: true
                    )
            }
            return terminalFields
        }

        if name == "appSwitch.detected" ||
            name == "input.appSwitch.detected" {
            guard fields["hasDedicatedRuntimeSupport"] == "true" else {
                return removeAllRevealOpportunitiesLocked(
                    outcome: "censored",
                    reason: "unsupportedAppSwitch",
                    nowUptimeNanoseconds: nowUptimeNanoseconds
                )
            }
            guard let switchedAppBundleId = normalizedAppBundleId ??
                normalizedDiagnosticAppBundleId(fields["bundleId"]) else {
                return removeAllRevealOpportunitiesLocked(
                    outcome: "censored",
                    reason: "appSwitchTargetUnavailable",
                    nowUptimeNanoseconds: nowUptimeNanoseconds
                )
            }

            let wasDeferredFromKeystroke =
                fields["isDeferredFromKeystroke"] == "true"
            let observedActivationUptimeNanoseconds =
                trustedUptimeNanoseconds(
                    fieldNames: ["activationUptimeNanoseconds"],
                    nowUptimeNanoseconds: nowUptimeNanoseconds,
                    fields: fields
                )
            if wasDeferredFromKeystroke,
               var opportunity =
                   revealOpportunityAnchorsByAppBundleId[switchedAppBundleId],
               revealOpportunityHasTypedAnchor(opportunity) {
                if let traceId {
                    opportunity.appSwitch = TypingRevealAnchor(
                        traceId: traceId,
                        startedAtUptimeNanoseconds:
                            observedActivationUptimeNanoseconds
                    )
                }
                opportunity.appSwitchAnchorWasDeferredAfterKeystroke = true
                revealOpportunityAnchorsByAppBundleId[switchedAppBundleId] =
                    opportunity
                return [:]
            }

            let terminalFields = removeAllRevealOpportunitiesLocked(
                outcome: "censored",
                reason: "appSwitch",
                nowUptimeNanoseconds: nowUptimeNanoseconds
            )
            if let traceId {
                revealOpportunityAnchorsByAppBundleId[switchedAppBundleId] =
                    RevealOpportunityAnchors(
                        appSwitch: TypingRevealAnchor(
                            traceId: traceId,
                            startedAtUptimeNanoseconds:
                                observedActivationUptimeNanoseconds
                        ),
                        firstTypedCharacter: nil,
                        latestTypedCharacter: nil,
                        pendingTypedCharacters: nil,
                        surfaceID: nil,
                        appSwitchAnchorWasDeferredAfterKeystroke:
                            wasDeferredFromKeystroke
                    )
            }
            return terminalFields
        }

        let isKeystrokeReceived = name == "keystroke.received" ||
            name == "input.keystroke.received"
        if isKeystrokeReceived ||
            name == "runtimePipeline.tab.bufferedRepeatDequeued" {
            if let traceId {
                let startedAtUptimeNanoseconds =
                    trustedInputEventUptimeNanoseconds(
                    nowUptimeNanoseconds: nowUptimeNanoseconds,
                    fields: fields
                )
                traceStartTimes[traceId] = DiagnosticTraceStart(
                    startedAtUptimeNanoseconds:
                        startedAtUptimeNanoseconds,
                    appBundleId: normalizedAppBundleId
                )
                traceStartOrder.removeAll { $0 == traceId }
                traceStartOrder.append(traceId)
                pruneTraceStartTimesLocked(limit: 512)
            }
            return [:]
        }

        let passedInputGates = name == "keystroke.passedInputGates" ||
            name == "input.keystroke.passedInputGates"
        if passedInputGates {
            let eventType = fields["eventType"] ?? ""
            let keyboardFocusBoundaryDetail: String?
            if eventType == "tab",
               fields["isCapturedAcceptanceTab"] != "true" {
                keyboardFocusBoundaryDetail = "uncapturedTab"
            } else if eventType == "escape" ||
                eventType.hasPrefix("navigation.") {
                keyboardFocusBoundaryDetail = eventType
            } else {
                keyboardFocusBoundaryDetail = nil
            }
            if let keyboardFocusBoundaryDetail,
               let appBundleId = normalizedAppBundleId,
               let opportunity =
                revealOpportunityAnchorsByAppBundleId.removeValue(
                    forKey: appBundleId
                ) {
                return revealOpportunityTerminalFields(
                    opportunity,
                    appBundleId: appBundleId,
                    outcome: "censored",
                    reason: "keyboardFocusBoundary",
                    detail: keyboardFocusBoundaryDetail,
                    nowUptimeNanoseconds: nowUptimeNanoseconds
                )
            }
            guard eventType == "character",
                  fields["affectsTextEntry"] == "true",
                  let traceId,
                  let appBundleId = normalizedAppBundleId else {
                return [:]
            }
            let anchor = TypingRevealAnchor(
                traceId: traceId,
                startedAtUptimeNanoseconds: trustedInputEventUptimeNanoseconds(
                    nowUptimeNanoseconds: nowUptimeNanoseconds,
                    fields: fields
                )
            )
            var terminalFields: [String: String] = [:]
            if revealOpportunityAnchorsByAppBundleId[appBundleId] == nil,
               !revealOpportunityAnchorsByAppBundleId.isEmpty {
                terminalFields = removeAllRevealOpportunitiesLocked(
                    outcome: "censored",
                    reason: "typingTargetChanged",
                    nowUptimeNanoseconds: nowUptimeNanoseconds
                )
            }
            var opportunity = revealOpportunityAnchorsByAppBundleId[
                appBundleId
            ] ?? RevealOpportunityAnchors(
                appSwitch: nil,
                firstTypedCharacter: nil,
                latestTypedCharacter: nil,
                pendingTypedCharacters: nil,
                surfaceID: nil,
                appSwitchAnchorWasDeferredAfterKeystroke: false
            )
            if opportunity.surfaceID == nil {
                if opportunity.firstTypedCharacter == nil {
                    opportunity.firstTypedCharacter = anchor
                }
                opportunity.latestTypedCharacter = anchor
            } else if var pending = opportunity.pendingTypedCharacters {
                pending.latest = anchor
                opportunity.pendingTypedCharacters = pending
            } else {
                opportunity.pendingTypedCharacters =
                    PendingTypingRevealAnchors(
                        first: anchor,
                        latest: anchor
                    )
            }
            revealOpportunityAnchorsByAppBundleId[appBundleId] = opportunity
            return terminalFields
        }

        if semanticLifecycleTerminal(fields: fields)?.reason ==
            "explicitDismiss",
           let appBundleId = normalizedAppBundleId,
           let opportunity =
               revealOpportunityAnchorsByAppBundleId.removeValue(
                   forKey: appBundleId
               ) {
            return revealOpportunityTerminalFields(
                opportunity,
                appBundleId: appBundleId,
                outcome: "censored",
                reason: "explicitDismiss",
                detail: nil,
                nowUptimeNanoseconds: nowUptimeNanoseconds
            )
        }

        var latencyFields: [String: String] = [:]

        if name == "runtimePipeline.autocomplete.reset",
           let appBundleId = normalizedAppBundleId,
           var opportunity =
               revealOpportunityAnchorsByAppBundleId[appBundleId] {
            if let preparatoryReason =
                preparatoryRevealOpportunityResetReason(fields) {
                if (
                    preparatoryReason == "mouseFocusChanged" ||
                        preparatoryReason == "focusBoundaryBeforeInput"
                ),
                revealOpportunityHasTypedAnchor(opportunity) {
                    revealOpportunityAnchorsByAppBundleId.removeValue(
                        forKey: appBundleId
                    )
                    latencyFields.merge(
                        revealOpportunityTerminalFields(
                            opportunity,
                            appBundleId: appBundleId,
                            outcome: "censored",
                            reason: "focusChangedBeforeReveal",
                            detail: fields["reason"],
                            nowUptimeNanoseconds: nowUptimeNanoseconds
                        )
                    ) { current, _ in current }
                } else {
                    // These resets clear the prior session specifically so a
                    // new focus acquisition can serve the same user wait.
                    // Rebind from the new proof instead of terminalizing the
                    // app-switch or just-accepted input anchor.
                    promotePendingTypingAnchors(&opportunity)
                    opportunity.surfaceID = nil
                    revealOpportunityAnchorsByAppBundleId[appBundleId] =
                        opportunity
                    latencyFields["revealOpportunityRebasedReason"] =
                        preparatoryReason
                }
            } else {
                let resetSurfaceID = lifecycleSurfaceID(from: fields)
                if opportunity.surfaceID == nil ||
                    resetSurfaceID == nil ||
                    opportunity.surfaceID == resetSurfaceID {
                    revealOpportunityAnchorsByAppBundleId.removeValue(
                        forKey: appBundleId
                    )
                    latencyFields.merge(
                        revealOpportunityTerminalFields(
                            opportunity,
                            appBundleId: appBundleId,
                            outcome: "censored",
                            reason: "sessionReset",
                            detail: fields["reason"],
                            nowUptimeNanoseconds: nowUptimeNanoseconds
                        )
                    ) { current, _ in current }
                }
            }
        } else if isRevealOpportunitySurfaceEvidence(name),
                  let appBundleId = normalizedAppBundleId,
                  let observedSurfaceID = lifecycleSurfaceID(from: fields),
                  var opportunity =
                      revealOpportunityAnchorsByAppBundleId[appBundleId],
                  revealOpportunityCanBeOwned(
                      by: traceId,
                      name: name,
                      opportunity: opportunity
                  ) {
            if let pending = opportunity.pendingTypedCharacters {
                if let ownedSurfaceID = opportunity.surfaceID,
                   ownedSurfaceID != observedSurfaceID {
                    let carriedAppSwitch = opportunity.appSwitch
                    var priorOpportunity = opportunity
                    priorOpportunity.appSwitch = nil
                    priorOpportunity.pendingTypedCharacters = nil
                    if revealOpportunityHasTypedAnchor(priorOpportunity) {
                        latencyFields.merge(
                            revealOpportunityTerminalFields(
                                priorOpportunity,
                                appBundleId: appBundleId,
                                outcome: "censored",
                                reason: "surfaceChangedBeforeReveal",
                                detail: observedSurfaceID,
                                nowUptimeNanoseconds: nowUptimeNanoseconds
                            )
                        ) { current, _ in current }
                    }
                    opportunity = RevealOpportunityAnchors(
                        appSwitch: carriedAppSwitch,
                        firstTypedCharacter: pending.first,
                        latestTypedCharacter: pending.latest,
                        pendingTypedCharacters: nil,
                        surfaceID: observedSurfaceID,
                        appSwitchAnchorWasDeferredAfterKeystroke:
                            opportunity
                                .appSwitchAnchorWasDeferredAfterKeystroke
                    )
                } else {
                    if opportunity.firstTypedCharacter == nil {
                        opportunity.firstTypedCharacter = pending.first
                    }
                    opportunity.latestTypedCharacter = pending.latest
                    opportunity.pendingTypedCharacters = nil
                    opportunity.surfaceID = observedSurfaceID
                }
                revealOpportunityAnchorsByAppBundleId[appBundleId] =
                    opportunity
            } else if let ownedSurfaceID = opportunity.surfaceID,
                      ownedSurfaceID != observedSurfaceID {
                revealOpportunityAnchorsByAppBundleId.removeValue(
                    forKey: appBundleId
                )
                latencyFields.merge(
                    revealOpportunityTerminalFields(
                        opportunity,
                        appBundleId: appBundleId,
                        outcome: "censored",
                        reason: "surfaceChangedBeforeReveal",
                        detail: observedSurfaceID,
                        nowUptimeNanoseconds: nowUptimeNanoseconds
                    )
                ) { current, _ in current }
            } else if opportunity.surfaceID == nil {
                opportunity.surfaceID = observedSurfaceID
                revealOpportunityAnchorsByAppBundleId[appBundleId] =
                    opportunity
            }
        }

        guard let latencyBehavior = autocompleteDisplayLatencyBehavior(
            for: name,
            fields: fields
        ) else {
            return latencyFields
        }

        let causalTraceStart = traceId.flatMap { traceStartTimes[$0] }
        let displayAppBundleId = normalizedAppBundleId
        if let traceId,
           let causalTraceStart,
           let displayAppBundleId,
           causalTraceStart.appBundleId == displayAppBundleId {
            if nowUptimeNanoseconds >=
                causalTraceStart.startedAtUptimeNanoseconds {
                let elapsedMs = Double(
                    nowUptimeNanoseconds -
                        causalTraceStart.startedAtUptimeNanoseconds
                ) / 1_000_000
                latencyFields["speculativeChainElapsedMs"] =
                    format(elapsedMs)
            }
            if latencyBehavior == .consumeTrace {
                traceStartTimes.removeValue(forKey: traceId)
                traceStartOrder.removeAll { $0 == traceId }
            }
        }

        if name == "runtimePipeline.autocomplete.displayRendered",
           let appBundleId = displayAppBundleId,
           let opportunity = revealOpportunityAnchorsByAppBundleId
               .removeValue(forKey: appBundleId) {
            let isInitialReveal = fields["revealKind"] == "initialReveal" &&
                fields["revealCause"] != "tabContinuation"
            latencyFields.merge(
                revealOpportunityTerminalFields(
                    opportunity,
                    appBundleId: appBundleId,
                    outcome: isInitialReveal
                        ? "revealed"
                        : "resolvedWhileVisible",
                    reason: isInitialReveal
                        ? "initialReveal"
                        : fields["revealCause"] == "tabContinuation"
                            ? "tabContinuation"
                            : "continuationUpdate",
                    detail: nil,
                    nowUptimeNanoseconds: nowUptimeNanoseconds
                )
            ) { current, _ in current }
            guard isInitialReveal else {
                return latencyFields
            }

            func recordLatency(
                from anchor: TypingRevealAnchor?,
                traceField: String,
                elapsedField: String
            ) -> Double? {
                guard let anchor,
                      nowUptimeNanoseconds >=
                        anchor.startedAtUptimeNanoseconds else {
                    return nil
                }
                let elapsedMilliseconds = Double(
                    nowUptimeNanoseconds -
                        anchor.startedAtUptimeNanoseconds
                ) / 1_000_000
                latencyFields[traceField] = anchor.traceId
                latencyFields[elapsedField] = format(elapsedMilliseconds)
                return elapsedMilliseconds
            }

            _ = recordLatency(
                from: opportunity.appSwitch,
                traceField: "appSwitchRevealAnchorTraceId",
                elapsedField: "appSwitchToRevealMs"
            )
            _ = recordLatency(
                from: opportunity.firstTypedCharacter,
                traceField: "firstTypedCharacterRevealAnchorTraceId",
                elapsedField: "firstTypedCharacterToRevealMs"
            )
            if let elapsedMs = recordLatency(
                from: opportunity.latestTypedCharacter,
                traceField: "latestTypedCharacterRevealAnchorTraceId",
                elapsedField: "latestTypedCharacterToRevealMs"
            ) {
                // Keep the existing field names as a telemetry compatibility
                // alias. They now mean exactly latest-character-to-reveal.
                latencyFields["typingRevealAnchorTraceId"] = opportunity
                    .latestTypedCharacter?.traceId
                latencyFields["typingRevealElapsedMs"] = format(elapsedMs)
                latencyFields["typingRevealBudgetMs"] = format(
                    Self.typingRevealBudgetMilliseconds
                )
                latencyFields["typingRevealExceededBudget"] = String(
                    elapsedMs > Self.typingRevealBudgetMilliseconds
                )
            }
            latencyFields["revealOpportunitySurfaceID"] =
                opportunity.surfaceID ?? "unbound"
            if opportunity.appSwitchAnchorWasDeferredAfterKeystroke {
                latencyFields[
                    "appSwitchRevealAnchorWasDeferredAfterKeystroke"
                ] = "true"
            }
        }

        return latencyFields
    }

    private func trustedInputEventUptimeNanoseconds(
        nowUptimeNanoseconds: UInt64,
        fields: [String: String]
    ) -> UInt64 {
        trustedUptimeNanoseconds(
            fieldNames: [
                "sourceTimestampUptimeNanoseconds",
                "capturedUptimeNanoseconds",
            ],
            nowUptimeNanoseconds: nowUptimeNanoseconds,
            fields: fields
        )
    }

    private func trustedUptimeNanoseconds(
        fieldNames: [String],
        nowUptimeNanoseconds: UInt64,
        fields: [String: String]
    ) -> UInt64 {
        for fieldName in fieldNames {
            guard let value = UInt64(fields[fieldName] ?? ""),
                  value <= nowUptimeNanoseconds,
                  nowUptimeNanoseconds - value <=
                    Self.maximumTrustedInputClockLagNanoseconds else {
                continue
            }
            return value
        }
        return nowUptimeNanoseconds
    }

    private func revealOpportunityCanBeOwned(
        by traceId: String?,
        name: String,
        opportunity: RevealOpportunityAnchors
    ) -> Bool {
        if name == "runtimePipeline.autocomplete.displayRendered" {
            return true
        }
        if let pending = opportunity.pendingTypedCharacters {
            return traceId == pending.latest.traceId ||
                traceId == pending.first.traceId
        }
        guard opportunity.firstTypedCharacter != nil else {
            return true
        }
        return traceId == opportunity.latestTypedCharacter?.traceId ||
            traceId == opportunity.firstTypedCharacter?.traceId
    }

    private func isRevealOpportunitySurfaceEvidence(_ name: String) -> Bool {
        switch name {
        case "runtimePipeline.autocomplete.update",
             "runtimePipeline.autocomplete.surfaceRefresh",
             "runtimePipeline.autocomplete.displayRendered":
            return true
        default:
            return false
        }
    }

    private func preparatoryRevealOpportunityResetReason(
        _ fields: [String: String]
    ) -> String? {
        guard let reason = fields["reason"] else { return nil }
        if reason.hasPrefix("focusBoundaryBeforeInput:") {
            return "focusBoundaryBeforeInput"
        }
        if reason.hasPrefix("appSwitchPretypingSurfaceAcquisition:") {
            return "appSwitch"
        }
        if reason.hasPrefix("mouseFocusChangedPretypingSurfaceAcquisition:") {
            return "mouseFocusChanged"
        }
        if reason.contains("PretypingSurfaceAcquisition") {
            return "pretypingSurfaceAcquisition"
        }
        return nil
    }

    private func revealOpportunityHasTypedAnchor(
        _ opportunity: RevealOpportunityAnchors
    ) -> Bool {
        opportunity.firstTypedCharacter != nil ||
            opportunity.latestTypedCharacter != nil ||
            opportunity.pendingTypedCharacters != nil
    }

    private func promotePendingTypingAnchors(
        _ opportunity: inout RevealOpportunityAnchors
    ) {
        guard let pending = opportunity.pendingTypedCharacters else {
            return
        }
        if opportunity.firstTypedCharacter == nil {
            opportunity.firstTypedCharacter = pending.first
        }
        opportunity.latestTypedCharacter = pending.latest
        opportunity.pendingTypedCharacters = nil
    }

    private func revealOpportunityTerminalFields(
        _ opportunity: RevealOpportunityAnchors,
        appBundleId: String,
        outcome: String,
        reason: String,
        detail: String?,
        nowUptimeNanoseconds: UInt64
    ) -> [String: String] {
        var fields: [String: String] = [
            "revealOpportunityTerminalOutcome": outcome,
            "revealOpportunityTerminalReason": reason,
            "revealOpportunityTerminalCount": "1",
            "revealOpportunityAppBundleId": appBundleId,
            "revealOpportunitySurfaceID": opportunity.surfaceID ?? "unbound",
        ]
        if let detail, !detail.isEmpty {
            fields["revealOpportunityTerminalDetail"] = detail
        }
        if let appSwitch = opportunity.appSwitch {
            fields["appSwitchRevealAnchorTraceId"] = appSwitch.traceId
        }
        if let firstTypedCharacter = opportunity.firstTypedCharacter {
            fields["firstTypedCharacterRevealAnchorTraceId"] =
                firstTypedCharacter.traceId
        }
        if let latestTypedCharacter = opportunity.latestTypedCharacter {
            fields["latestTypedCharacterRevealAnchorTraceId"] =
                latestTypedCharacter.traceId
        }
        if let pending = opportunity.pendingTypedCharacters {
            fields["pendingFirstTypedCharacterRevealAnchorTraceId"] =
                pending.first.traceId
            fields["pendingLatestTypedCharacterRevealAnchorTraceId"] =
                pending.latest.traceId
        }
        if opportunity.appSwitchAnchorWasDeferredAfterKeystroke {
            fields["appSwitchRevealAnchorWasDeferredAfterKeystroke"] = "true"
        }
        if let earliestStart = [
            opportunity.appSwitch?.startedAtUptimeNanoseconds,
            opportunity.firstTypedCharacter?.startedAtUptimeNanoseconds,
            opportunity.latestTypedCharacter?.startedAtUptimeNanoseconds,
            opportunity.pendingTypedCharacters?
                .first.startedAtUptimeNanoseconds,
            opportunity.pendingTypedCharacters?
                .latest.startedAtUptimeNanoseconds,
        ].compactMap({ $0 }).min(),
        nowUptimeNanoseconds >= earliestStart {
            fields["revealOpportunityElapsedMs"] = format(
                Double(nowUptimeNanoseconds - earliestStart) / 1_000_000
            )
        }
        return fields
    }

    private func removeAllRevealOpportunitiesLocked(
        outcome: String,
        reason: String,
        nowUptimeNanoseconds: UInt64
    ) -> [String: String] {
        let opportunities = revealOpportunityAnchorsByAppBundleId
        revealOpportunityAnchorsByAppBundleId.removeAll(keepingCapacity: true)
        guard let first = opportunities.sorted(by: { $0.key < $1.key }).first
        else {
            return [:]
        }
        var fields = revealOpportunityTerminalFields(
            first.value,
            appBundleId: first.key,
            outcome: outcome,
            reason: reason,
            detail: nil,
            nowUptimeNanoseconds: nowUptimeNanoseconds
        )
        fields["revealOpportunityTerminalCount"] = String(
            opportunities.count
        )
        if opportunities.count > 1 {
            fields["revealOpportunityAdditionalAppBundleIds"] =
                opportunities.keys.sorted().dropFirst().joined(separator: ",")
        }
        return fields
    }

    private func normalizedDiagnosticAppBundleId(_ appBundleId: String?) -> String? {
        guard let appBundleId = appBundleId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !appBundleId.isEmpty else {
            return nil
        }
        return appBundleId
    }

    private enum AutocompleteDisplayLatencyBehavior {
        case observeTrace
        case consumeTrace
    }

    private func autocompleteDisplayLatencyBehavior(
        for name: String,
        fields: [String: String]
    ) -> AutocompleteDisplayLatencyBehavior? {
        switch name {
        case "runtimePipeline.autocomplete.displayRendered":
            if fields["revealKind"] == "initialReveal",
               fields["revealCause"] != "tabContinuation" {
                return .consumeTrace
            }
            return .observeTrace
        case "runtimePipeline.autocomplete.displayRenderRejected",
             "runtimePipeline.autocomplete.displayDropped",
             "runtimePipeline.autocomplete.displayCleared":
            return .observeTrace
        default:
            return nil
        }
    }

    private func pruneTraceStartTimesLocked(limit: Int) {
        guard traceStartTimes.count > limit else { return }
        while traceStartTimes.count > limit, let traceId = traceStartOrder.first {
            traceStartOrder.removeFirst()
            traceStartTimes.removeValue(forKey: traceId)
        }
        guard traceStartTimes.count > limit else { return }
        let overflow = traceStartTimes.count - limit
        for traceId in traceStartTimes.keys.sorted().prefix(overflow) {
            traceStartTimes.removeValue(forKey: traceId)
        }
    }

    fileprivate func recordSpan(
        _ name: String,
        subsystem: String,
        traceId: String? = nil,
        appBundleId: String? = nil,
        durationMs: @autoclosure () -> Double,
        status: String,
        budgetMs: @autoclosure () -> Double? = nil,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        guard isRecordingEnabled() else { return }
        submitRecording(appBundleId: appBundleId) { [self] in
            let occurredAt = Date()
            let occurredAtUptimeNanoseconds = uptimeNanoseconds()
            let capturedDurationMs = durationMs()
            let capturedBudgetMs = budgetMs()
            let capturedFields = fields()
            let capture = SpanCapture(
                occurredAt: occurredAt,
                occurredAtUptimeNanoseconds: occurredAtUptimeNanoseconds,
                enqueuedAtUptimeNanoseconds: uptimeNanoseconds(),
                name: name,
                subsystem: subsystem,
                traceId: traceId,
                appBundleId: appBundleId,
                durationMs: capturedDurationMs,
                status: status,
                budgetMs: capturedBudgetMs,
                fields: capturedFields
            )
            return { [self] in
                recordSpan(capture)
            }
        }
    }

    private func recordSpan(_ capture: SpanCapture) {
        var rawFields = capture.fields
        addIngestionQueueLag(to: &rawFields, enqueuedAt: capture.enqueuedAtUptimeNanoseconds)
        var summaryFields = sanitizedFields(rawFields, view: .summary)
        var detailFields = sanitizedFields(rawFields, view: .detail)
        lock.lock()
        defer { lock.unlock() }
        guard !isFinishingRun else { return }
        ensureRunDirectoryLocked()

        sequence += 1
        let detailKey = sequence
        summaryFields["_diagnostics.detailKey"] = String(detailKey)
        detailFields["_diagnostics.detailKey"] = String(detailKey)
        let exceededBudget = capture.budgetMs.map {
            capture.durationMs > $0
        } ?? false
        if exceededBudget { warningCount += 1 }

        let spanKey = "\(capture.subsystem).\(capture.name)"
        spanStats[spanKey, default: SpanAggregate()].record(
            durationMs: capture.durationMs,
            exceededBudget: exceededBudget
        )
        lastRecordName = capture.name
        lastRecordAt = capture.occurredAt
        lastDetailKey = detailKey

        let resource = sampleResourcesLocked()
        let record = SpanRecord(
            sequence: sequence,
            detailKey: detailKey,
            runId: runId,
            timestamp: timestamp(capture.occurredAt),
            uptimeMs: uptimeMs(at: capture.occurredAt),
            subsystem: capture.subsystem,
            name: capture.name,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            durationMs: capture.durationMs,
            status: capture.status,
            budgetMs: capture.budgetMs,
            exceededBudget: exceededBudget,
            fields: summaryFields,
            resource: resource
        )
        let detailRecord = SpanRecord(
            sequence: sequence,
            detailKey: detailKey,
            runId: runId,
            timestamp: record.timestamp,
            uptimeMs: record.uptimeMs,
            subsystem: capture.subsystem,
            name: capture.name,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            durationMs: capture.durationMs,
            status: capture.status,
            budgetMs: capture.budgetMs,
            exceededBudget: exceededBudget,
            fields: detailFields,
            resource: resource
        )
        let spanScopePaths = scopePaths(appBundleId: capture.appBundleId)
        for scopePath in spanScopePaths {
            ensureScopeInitializedLocked(scopePath, at: capture.occurredAt)
        }
        appendJSONLine(
            detailRecord,
            to: ["spans.jsonl"] + spanScopePaths.map { scopedFile(scopePath: $0, "spans.jsonl") }
        )
        if exceededBudget {
            appendJSONLine(
                record,
                to: ["slow-spans.jsonl"] + spanScopePaths.map { scopedFile(scopePath: $0, "slow-spans.jsonl") }
            )
        }
        appendTimelineLocked(
            timelineLine(
                kind: "span",
                subsystem: capture.subsystem,
                name: capture.name,
                traceId: capture.traceId,
                fields: detailFields
            ) + " durationMs=\(format(capture.durationMs)) status=\(capture.status)",
            at: capture.occurredAt
        )
        updateHealthBucketLocked(
            name: capture.name,
            detailKey: detailKey,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            spanName: spanKey,
            slowSpan: exceededBudget,
            occurredAt: capture.occurredAt
        )
        writeJSONFileAsync(resource, to: "resource-usage.json")
        writeLatestCycleLocked(detailRecord)
        mirrorSpanToScopesLocked(
            record,
            detailRecord: detailRecord,
            name: capture.name,
            subsystem: capture.subsystem,
            traceId: capture.traceId,
            appBundleId: capture.appBundleId,
            durationMs: capture.durationMs,
            status: capture.status,
            fields: summaryFields,
            detailFields: detailFields,
            scopePaths: spanScopePaths,
            spanKey: spanKey,
            exceededBudget: exceededBudget,
            resource: resource,
            occurredAt: capture.occurredAt
        )
        writeLatestStateLocked()
    }

    public func finishRun(reason: String) {
        guard isRecordingEnabled() else { return }
        withRecordingBarrier {
            lock.lock()
            isFinishingRun = true
            lock.unlock()
            finishRevealOpportunities(reason: reason)

            let finishOccurredAt = Date()
            let finishUptimeNanoseconds = uptimeNanoseconds()
            recordEvent(EventCapture(
                occurredAt: finishOccurredAt,
                occurredAtAbsoluteTime: absoluteTime(),
                occurredAtUptimeNanoseconds: finishUptimeNanoseconds,
                enqueuedAtUptimeNanoseconds: finishUptimeNanoseconds,
                name: "run.finish",
                subsystem: "app",
                traceId: nil,
                appBundleId: nil,
                fields: ["reason": reason],
                includeResource: true,
                forceSnapshot: true
            ))

            lock.lock()
            let now = absoluteTime()
            let activeKeys = activeDisplayLifecycleOrder
            let terminals = activeKeys.compactMap { key in
                terminalDisplayLifecycle(
                    key: key,
                    now: now,
                    reason: "censoredAtRunFinish:\(reason)",
                    superseded: false
                )
            }
            for lifecycle in terminals {
                diagnosticCounters.recordDisplayLifecycle(lifecycle)
                let lifecycleScopePaths = scopePaths(appBundleId: lifecycle.appBundleId)
                for scopePath in lifecycleScopePaths {
                    ensureScopeInitializedLocked(scopePath)
                    mutateScopedState(scopePath) { state in
                        state.diagnosticCounters.recordDisplayLifecycle(lifecycle)
                    }
                }
                appendJSONLine(
                    lifecycle,
                    to: ["display-lifecycles.jsonl"] + lifecycleScopePaths.map {
                        scopedFile(scopePath: $0, "display-lifecycles.jsonl")
                    }
                )
            }
            cancelPendingSnapshotFlushLocked()
            lock.unlock()

            writeSettledIntegrityProjections()
            acceptsRecordSubmissions = false
        }
    }

    private func finishRevealOpportunities(reason: String) {
        guard isRecordingEnabled() else { return }
        lock.lock()
        let nowUptimeNanoseconds = uptimeNanoseconds()
        let opportunities = revealOpportunityAnchorsByAppBundleId
        revealOpportunityAnchorsByAppBundleId.removeAll(keepingCapacity: true)
        let terminalEvents = opportunities.sorted { $0.key < $1.key }.map {
            appBundleId, opportunity in
            (
                appBundleId,
                revealOpportunityTerminalFields(
                    opportunity,
                    appBundleId: appBundleId,
                    outcome: "censored",
                    reason: "runFinishedBeforeReveal",
                    detail: reason,
                    nowUptimeNanoseconds: nowUptimeNanoseconds
                )
            )
        }
        lock.unlock()
        for (appBundleId, fields) in terminalEvents {
            let occurredAt = Date()
            let occurredAtUptimeNanoseconds = uptimeNanoseconds()
            recordEvent(EventCapture(
                occurredAt: occurredAt,
                occurredAtAbsoluteTime: absoluteTime(),
                occurredAtUptimeNanoseconds: occurredAtUptimeNanoseconds,
                enqueuedAtUptimeNanoseconds: occurredAtUptimeNanoseconds,
                name: "diagnostics.revealOpportunityTerminal",
                subsystem: "diagnostics",
                traceId: nil,
                appBundleId: appBundleId,
                fields: fields,
                includeResource: false,
                forceSnapshot: false
            ))
        }
    }

    public func flush() {
        guard isRecordingEnabled() else { return }
        withRecordingBarrier {
            lock.lock()
            cancelPendingSnapshotFlushLocked()
            lock.unlock()

            writeSettledIntegrityProjections()
        }
    }

    /// Persists a terminal or explicit-flush view without allowing those
    /// projection writes to leave a stale "complete" evidence claim.
    ///
    /// The first pass enforces the directory cap and may therefore reveal an
    /// evidence eviction caused by the projection batch. A bounded second pass
    /// records that post-write state without enforcing the cap again. If that
    /// reconciliation is the first pass to expose a projection failure, one
    /// final pass publishes the now-monotonic incomplete projection state.
    private func writeSettledIntegrityProjections() {
        writer.flush(enforceDirectoryLimit: true)
        let recordingPerformance = recordingPerformanceSnapshot()
        var writerPerformance = writer.performanceSnapshot()
        var evidence = evidenceIntegrity(
            scopePath: nil,
            recordingPerformance: recordingPerformance,
            writerPerformance: writerPerformance
        )
        var projection = projectionIntegrity(
            writerPerformance: writerPerformance
        )

        writeIntegrityProjections(
            recordingPerformance: recordingPerformance,
            writerPerformance: writerPerformance
        )
        writer.flush(enforceDirectoryLimit: true)

        writerPerformance = writer.performanceSnapshot()
        var settledEvidence = evidenceIntegrity(
            scopePath: nil,
            recordingPerformance: recordingPerformance,
            writerPerformance: writerPerformance
        )
        var settledProjection = projectionIntegrity(
            writerPerformance: writerPerformance
        )
        guard settledEvidence != evidence ||
                settledProjection != projection else {
            return
        }

        evidence = settledEvidence
        projection = settledProjection
        writeIntegrityProjections(
            recordingPerformance: recordingPerformance,
            writerPerformance: writerPerformance
        )
        writer.flush(enforceDirectoryLimit: false)

        writerPerformance = writer.performanceSnapshot()
        settledEvidence = evidenceIntegrity(
            scopePath: nil,
            recordingPerformance: recordingPerformance,
            writerPerformance: writerPerformance
        )
        settledProjection = projectionIntegrity(
            writerPerformance: writerPerformance
        )
        guard settledEvidence != evidence ||
                settledProjection != projection else {
            return
        }

        // No directory enforcement occurs in reconciliation passes, so raw
        // evidence cannot regress here. A projection failure is monotonic; this
        // last bounded pass makes that incomplete state visible in every
        // projection that can still be written.
        writeIntegrityProjections(
            recordingPerformance: recordingPerformance,
            writerPerformance: writerPerformance
        )
        writer.flush(enforceDirectoryLimit: false)
    }

    private func writeIntegrityProjections(
        recordingPerformance: RecordingPerformanceSnapshot,
        writerPerformance:
            DevelopmentDiagnosticsFileWriter.PerformanceSnapshot
    ) {
        lock.lock()
        writeLatestStateLocked(
            force: true,
            recordingPerformance: recordingPerformance,
            writerPerformance: writerPerformance
        )
        for scopePath in scopedStates.keys.sorted() {
            writeScopedLatestStateLocked(
                scopePath,
                force: true,
                recordingPerformance: recordingPerformance,
                writerPerformance: writerPerformance
            )
        }
        lock.unlock()
    }

    public func productAutocompleteHealthSummary(
        appBundleId: String?
    ) -> ProductAutocompleteHealthSummary? {
        guard isRecordingEnabled() else { return nil }
        return withRecordingSnapshot { [self] in
            let recordingPerformance =
                recordingPerformanceSnapshot()
            let writerPerformance =
                writer.settledPerformanceSnapshot()
            lock.lock()
            defer { lock.unlock() }

            if let appBundleId,
               let scopePath = Self.scopePath(kind: "apps", rawId: appBundleId),
               let state = scopedStates[scopePath] {
                return productAutocompleteHealthSummary(
                    scope: scopePath,
                    evidenceIntegrity: evidenceIntegrity(
                        scopePath: scopePath,
                        recordingPerformance:
                            recordingPerformance,
                        writerPerformance:
                            writerPerformance
                    ),
                    projectionIntegrity: projectionIntegrity(
                        writerPerformance: writerPerformance
                    ),
                    state: state
                )
            }
            guard appBundleId == nil else { return nil }
            return productAutocompleteHealthSummary(
                scope: "global",
                evidenceIntegrity: evidenceIntegrity(
                    scopePath: nil,
                    recordingPerformance: recordingPerformance,
                    writerPerformance: writerPerformance
                ),
                projectionIntegrity: projectionIntegrity(
                    writerPerformance: writerPerformance
                ),
                eventCounts: eventCounts,
                spanStats: spanStats,
                counters: diagnosticCounters,
                warningCount: warningCount
            )
        }
    }

    // MARK: - Private Recording

    private func removingRevealOpportunityTerminalFields(
        _ fields: [String: String]
    ) -> [String: String] {
        fields.filter { key, _ in
            !isRevealOpportunityTerminalField(key)
        }
    }

    private func revealOpportunityTerminalOnlyFields(
        _ fields: [String: String]
    ) -> [String: String] {
        fields.filter { key, _ in
            isRevealOpportunityTerminalField(key) ||
                key == "_diagnostics.detailKey"
        }
    }

    private func isRevealOpportunityTerminalField(_ key: String) -> Bool {
        key.hasPrefix("revealOpportunity") ||
            key.hasSuffix("RevealAnchorTraceId") ||
            key == "appSwitchRevealAnchorWasDeferredAfterKeystroke"
    }

    private func mirrorRevealOpportunityTerminalToOwnerScopeLocked(
        sourceRecord: EventRecord,
        ownerAppBundleId: String,
        traceId: String?,
        fields: [String: String],
        detailFields: [String: String],
        forceSnapshot: Bool,
        occurredAt: Date
    ) {
        guard let ownerScopePath = Self.scopePath(
            kind: "apps",
            rawId: ownerAppBundleId
        ) else {
            return
        }
        ensureScopeInitializedLocked(ownerScopePath, at: occurredAt)
        let terminalName = "diagnostics.revealOpportunityTerminal"
        let terminalSubsystem = "diagnostics"
        let terminalRecord = EventRecord(
            sequence: sourceRecord.sequence,
            detailKey: sourceRecord.detailKey,
            runId: sourceRecord.runId,
            timestamp: sourceRecord.timestamp,
            uptimeMs: sourceRecord.uptimeMs,
            subsystem: terminalSubsystem,
            name: terminalName,
            traceId: traceId,
            appBundleId: ownerAppBundleId,
            fields: detailFields,
            resource: sourceRecord.resource
        )
        appendJSONLine(
            terminalRecord,
            to: [scopedFile(scopePath: ownerScopePath, "events.jsonl")]
        )
        appendScopedTimelineLocked(
            ownerScopePath,
            timelineLine(
                kind: "event",
                subsystem: terminalSubsystem,
                name: terminalName,
                traceId: traceId,
                fields: detailFields
            ),
            at: occurredAt
        )
        mutateScopedState(ownerScopePath) { state in
            state.eventCounts[terminalName, default: 0] += 1
            state.subsystemCounts[terminalSubsystem, default: 0] += 1
            state.diagnosticCounters.recordRevealOpportunityTerminal(fields)
            state.lastRecordName = terminalName
            state.lastRecordAt = occurredAt
            state.lastDetailKey = sourceRecord.detailKey
            updateHealthBucket(
                &state.healthBuckets,
                name: terminalName,
                appBundleId: ownerAppBundleId,
                detailKey: sourceRecord.detailKey,
                traceId: traceId,
                occurredAt: occurredAt
            )
        }
        writeJSONFileAsync(
            terminalRecord,
            to: scopedFile(
                scopePath: ownerScopePath,
                "latest-cycle.json"
            )
        )
        writeScopedLatestStateLocked(
            ownerScopePath,
            force: forceSnapshot
        )
    }

    private func mirrorEventToScopesLocked(
        _ record: EventRecord,
        detailRecord: EventRecord,
        name: String,
        subsystem: String,
        traceId: String?,
        appBundleId: String?,
        fields: [String: String],
        detailFields: [String: String],
        scopePaths: [String],
        forceSnapshot: Bool,
        occurredAt: Date
    ) {
        for scopePath in scopePaths {
            ensureScopeInitializedLocked(scopePath, at: occurredAt)
            appendScopedTimelineLocked(
                scopePath,
                timelineLine(
                    kind: "event",
                    subsystem: subsystem,
                    name: name,
                    traceId: traceId,
                    fields: detailFields
                ),
                at: occurredAt
            )
            mutateScopedState(scopePath) { state in
                state.eventCounts[name, default: 0] += 1
                state.subsystemCounts[subsystem, default: 0] += 1
                state.diagnosticCounters.recordEvent(name: name, fields: fields, traceId: traceId)
                state.lastRecordName = name
                state.lastRecordAt = occurredAt
                state.lastDetailKey = record.detailKey
                updateHealthBucket(
                    &state.healthBuckets,
                    name: name,
                    appBundleId: appBundleId,
                    detailKey: record.detailKey,
                    traceId: traceId,
                    occurredAt: occurredAt
                )
            }
            writeJSONFileAsync(detailRecord, to: scopedFile(scopePath: scopePath, "latest-cycle.json"))
            writeScopedLatestStateLocked(scopePath, force: forceSnapshot)
        }
    }

    private func mirrorSpanToScopesLocked(
        _ record: SpanRecord,
        detailRecord: SpanRecord,
        name: String,
        subsystem: String,
        traceId: String?,
        appBundleId: String?,
        durationMs: Double,
        status: String,
        fields: [String: String],
        detailFields: [String: String],
        scopePaths: [String],
        spanKey: String,
        exceededBudget: Bool,
        resource: ResourceSnapshot,
        occurredAt: Date
    ) {
        for scopePath in scopePaths {
            ensureScopeInitializedLocked(scopePath, at: occurredAt)
            appendScopedTimelineLocked(
                scopePath,
                timelineLine(
                    kind: "span",
                    subsystem: subsystem,
                    name: name,
                    traceId: traceId,
                    fields: detailFields
                ) + " durationMs=\(format(durationMs)) status=\(status)",
                at: occurredAt
            )
            mutateScopedState(scopePath) { state in
                if exceededBudget { state.warningCount += 1 }
                state.spanStats[spanKey, default: SpanAggregate()].record(
                    durationMs: durationMs,
                    exceededBudget: exceededBudget
                )
                state.lastRecordName = name
                state.lastRecordAt = occurredAt
                state.lastDetailKey = record.detailKey
                updateHealthBucket(
                    &state.healthBuckets,
                    name: name,
                    appBundleId: appBundleId,
                    spanName: spanKey,
                    slowSpan: exceededBudget,
                    detailKey: record.detailKey,
                    traceId: traceId,
                    occurredAt: occurredAt
                )
            }
            writeJSONFileAsync(resource, to: scopedFile(scopePath: scopePath, "resource-usage.json"))
            writeJSONFileAsync(detailRecord, to: scopedFile(scopePath: scopePath, "latest-cycle.json"))
            writeScopedLatestStateLocked(scopePath)
        }
    }

    private func updateHealthBucketLocked(
        name: String,
        detailKey: Int,
        traceId: String?,
        appBundleId: String?,
        spanName: String? = nil,
        slowSpan: Bool = false,
        occurredAt: Date
    ) {
        updateHealthBucket(
            &healthBuckets,
            name: name,
            appBundleId: appBundleId,
            spanName: spanName,
            slowSpan: slowSpan,
            detailKey: detailKey,
            traceId: traceId,
            occurredAt: occurredAt
        )
        writeHealthBucketsLocked()

    }

    private func updateHealthBucket(
        _ buckets: inout [String: HealthBucket],
        name: String,
        appBundleId: String?,
        spanName: String? = nil,
        slowSpan: Bool = false,
        detailKey: Int,
        traceId: String?,
        occurredAt: Date
    ) {
        let bucketKey = Self.validScopeValue(appBundleId) ?? "global"
        var bucket = buckets[bucketKey, default: HealthBucket()]
        bucket.eventCounts[name, default: 0] += spanName == nil ? 1 : 0
        if let spanName {
            bucket.spanCounts[spanName, default: 0] += 1
            if slowSpan {
                bucket.slowSpanCounts[spanName, default: 0] += 1
            }
        }
        bucket.lastSeenAt = timestamp(occurredAt)
        bucket.lastDetailKey = detailKey
        bucket.lastTraceId = traceId
        buckets[bucketKey] = bucket
    }

    private func writeLatestCycleLocked<T: Encodable & Sendable>(_ record: T) {
        writeJSONFileAsync(record, to: "latest-cycle.json")
    }

    private func writeHealthBucketsLocked(force: Bool = false) {
        let now = Date()
        guard force || shouldWriteSnapshot(
            lastWriteAt: lastHealthBucketWriteAt,
            now: now,
            minInterval: healthBucketWriteMinInterval
        ) else {
            scheduleSnapshotFlushLocked()
            return
        }
        lastHealthBucketWriteAt = now
        writeJSONFile(healthBuckets, to: "health-buckets.json")
    }

    private func shouldWriteSnapshot(
        lastWriteAt: Date?,
        now: Date,
        minInterval: TimeInterval
    ) -> Bool {
        guard minInterval > 0 else { return true }
        guard let lastWriteAt else { return true }
        return now.timeIntervalSince(lastWriteAt) >= minInterval
    }

    private func writeLatestStateLocked(
        force: Bool = false,
        recordingPerformance:
            RecordingPerformanceSnapshot? = nil,
        writerPerformance:
            DevelopmentDiagnosticsFileWriter.PerformanceSnapshot? = nil
    ) {
        let now = Date()
        guard force || shouldWriteSnapshot(
            lastWriteAt: lastSnapshotWriteAt,
            now: now,
            minInterval: snapshotWriteMinInterval
        ) else {
            scheduleSnapshotFlushLocked()
            return
        }
        lastSnapshotWriteAt = now
        let recordingPerformance =
            recordingPerformance ?? recordingPerformanceSnapshot()
        let writerPerformance =
            writerPerformance ?? writer.performanceSnapshot()
        let evidenceIntegrity = evidenceIntegrity(
            scopePath: nil,
            recordingPerformance: recordingPerformance,
            writerPerformance: writerPerformance
        )
        let projectionIntegrity = projectionIntegrity(
            writerPerformance: writerPerformance
        )
        let aggregateState: [String: AnyEncodable] = [
            "runId": AnyEncodable(runId),
            "startedAt": AnyEncodable(timestamp(runStartedAt)),
            "uptimeMs": AnyEncodable(uptimeMs()),
            "eventCounts": AnyEncodable(eventCounts),
            "subsystemCounts": AnyEncodable(subsystemCounts),
            "spanStats": AnyEncodable(spanStats),
            "diagnosticCounters": AnyEncodable(diagnosticCounters),
            "warningCount": AnyEncodable(warningCount),
            "lastRecordName": AnyEncodable(lastRecordName ?? ""),
            "lastRecordAt": AnyEncodable(lastRecordAt.map { timestamp($0) } ?? ""),
            "lastDetailKey": AnyEncodable(lastDetailKey ?? 0),
            "directory": AnyEncodable(directoryURL.path),
            "evidenceIntegrity": AnyEncodable(evidenceIntegrity),
            "projectionIntegrity": AnyEncodable(projectionIntegrity),
            "recordingPerformance": AnyEncodable(recordingPerformance),
            "writerPerformance": AnyEncodable(writerPerformance),
        ]
        writeJSONFile(aggregateState, to: "latest-state.json")
        writeHealthSummaryLocked(
            evidenceIntegrity: evidenceIntegrity,
            projectionIntegrity: projectionIntegrity
        )
        writeHealthBucketsLocked(force: force)
    }

    private func writeScopedLatestStateLocked(
        _ scopePath: String,
        force: Bool = false,
        recordingPerformance:
            RecordingPerformanceSnapshot? = nil,
        writerPerformance:
            DevelopmentDiagnosticsFileWriter.PerformanceSnapshot? = nil
    ) {
        guard let state = scopedStates[scopePath] else { return }
        let now = Date()
        guard force || shouldWriteSnapshot(
            lastWriteAt: lastScopedSnapshotWriteAt[scopePath],
            now: now,
            minInterval: snapshotWriteMinInterval
        ) else {
            scheduleSnapshotFlushLocked()
            return
        }
        lastScopedSnapshotWriteAt[scopePath] = now
        let recordingPerformance =
            recordingPerformance ?? recordingPerformanceSnapshot()
        let writerPerformance =
            writerPerformance ?? writer.performanceSnapshot()
        let integrity = evidenceIntegrity(
            scopePath: scopePath,
            recordingPerformance: recordingPerformance,
            writerPerformance: writerPerformance
        )
        let projectionIntegrity = projectionIntegrity(
            writerPerformance: writerPerformance
        )
        let aggregateState: [String: AnyEncodable] = [
            "runId": AnyEncodable(runId),
            "startedAt": AnyEncodable(timestamp(runStartedAt)),
            "uptimeMs": AnyEncodable(uptimeMs()),
            "scope": AnyEncodable(scopePath),
            "eventCounts": AnyEncodable(state.eventCounts),
            "subsystemCounts": AnyEncodable(state.subsystemCounts),
            "spanStats": AnyEncodable(state.spanStats),
            "diagnosticCounters": AnyEncodable(state.diagnosticCounters),
            "warningCount": AnyEncodable(state.warningCount),
            "lastRecordName": AnyEncodable(state.lastRecordName ?? ""),
            "lastRecordAt": AnyEncodable(state.lastRecordAt.map { timestamp($0) } ?? ""),
            "lastDetailKey": AnyEncodable(state.lastDetailKey ?? 0),
            "directory": AnyEncodable(directoryURL.appendingPathComponent(scopePath).path),
            "evidenceIntegrity": AnyEncodable(integrity),
            "projectionIntegrity": AnyEncodable(projectionIntegrity),
        ]
        writeJSONFile(aggregateState, to: scopedFile(scopePath: scopePath, "latest-state.json"))
        writeScopedHealthSummaryLocked(
            scopePath,
            state: state,
            evidenceIntegrity: integrity,
            projectionIntegrity: projectionIntegrity
        )
    }

    private func scheduleSnapshotFlushLocked() {
        guard snapshotWriteMinInterval > 0,
              pendingSnapshotFlushTask == nil
        else {
            return
        }
        nextSnapshotFlushToken &+= 1
        if nextSnapshotFlushToken == 0 {
            nextSnapshotFlushToken = 1
        }
        let token = nextSnapshotFlushToken
        pendingSnapshotFlushToken = token
        let delay = UInt64(snapshotWriteMinInterval * 1_000_000_000)
        pendingSnapshotFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.submitScheduledSnapshotFlush(token: token)
        }
    }

    private func cancelPendingSnapshotFlushLocked() {
        pendingSnapshotFlushTask?.cancel()
        pendingSnapshotFlushTask = nil
        pendingSnapshotFlushToken = nil
    }

    private func submitScheduledSnapshotFlush(token: UInt64) {
        submitRecordingMaintenance { [self] in
            flushSnapshotsFromScheduledTask(token: token)
        }
    }

    private func flushSnapshotsFromScheduledTask(token: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard pendingSnapshotFlushToken == token else { return }
        pendingSnapshotFlushTask = nil
        pendingSnapshotFlushToken = nil
        writeLatestStateLocked(force: true)
        for scopePath in scopedStates.keys.sorted() {
            writeScopedLatestStateLocked(scopePath, force: true)
        }
    }

    private func writeHealthSummaryLocked(
        evidenceIntegrity: DevelopmentDiagnosticsEvidenceIntegrity,
        projectionIntegrity:
            DevelopmentDiagnosticsProjectionIntegrity
    ) {
        var lines: [String] = []
        lines.append("# SpellType Dev Health")
        lines.append("")
        lines.append("- runId: \(runId)")
        lines.append("- uptimeMs: \(format(uptimeMs()))")
        lines.append("- events: \(eventCounts.values.reduce(0, +))")
        lines.append("- warnings: \(warningCount)")
        lines.append("- evidenceIntegrity: \(evidenceIntegrityDescription(evidenceIntegrity))")
        lines.append("- projectionIntegrity: \(projectionIntegrityDescription(projectionIntegrity))")
        if let lastRecordName {
            lines.append("- lastRecord: \(lastRecordName)")
        }
        if let lastDetailKey {
            lines.append("- lastDetailKey: \(lastDetailKey)")
        }
        lines.append("")
        lines.append("## Slow Spans")
        let slowSpans = spanStats
            .filter { $0.value.slowCount > 0 }
            .sorted { $0.value.maxMs > $1.value.maxMs }
        if slowSpans.isEmpty {
            lines.append("- none")
        } else {
            for (name, stats) in slowSpans.prefix(20) {
                lines.append("- \(name): slow=\(stats.slowCount)/\(stats.count), avgMs=\(format(stats.averageMs)), maxMs=\(format(stats.maxMs))")
            }
        }
        lines.append("")
        lines.append("## Key Spans")
        appendKeySpanSummary(to: &lines, spanStats: spanStats)
        lines.append("")
        lines.append("## Suggestion Funnel")
        appendSuggestionFunnelSummary(to: &lines, eventCounts: eventCounts, counters: diagnosticCounters)
        lines.append("")
        lines.append("## Completion Yield and Interaction")
        appendCompletionYieldAndInteractionSummary(to: &lines, counters: diagnosticCounters)
        lines.append("")
        lines.append("## Suggestion Blockers")
        appendSuggestionBlockers(to: &lines, counters: diagnosticCounters)
        lines.append("")
        lines.append("## Model Cache")
        appendModelCacheSummary(to: &lines, counters: diagnosticCounters)
        lines.append("")
        lines.append("## Refresh Delays")
        appendRefreshDelaySummary(to: &lines, counters: diagnosticCounters)
        lines.append("")
        lines.append("## Surface-only Full-context Escalation")
        appendSurfaceOnlyFullContextEscalationSummary(to: &lines, counters: diagnosticCounters)
        lines.append("")
        lines.append("## Findings")
        let findings = diagnosticFindingsLocked(
            evidenceIntegrity: evidenceIntegrity
        )
        if findings.isEmpty {
            lines.append("- none")
        } else {
            for finding in findings {
                lines.append("- \(finding)")
            }
        }
        lines.append("")
        lines.append("## Top Events")
        for (name, count) in eventCounts.sorted(by: { $0.value > $1.value }).prefix(20) {
            lines.append("- \(name): \(count)")
        }
        lines.append("")
        lines.append("## Health Buckets")
        for (name, bucket) in healthBuckets.sorted(by: { $0.key < $1.key }).prefix(50) {
            let total = bucket.eventCounts.values.reduce(0, +)
            let keyText = bucket.lastDetailKey.map { ", key=\($0)" } ?? ""
            let traceText = bucket.lastTraceId.map { ", trace=\($0)" } ?? ""
            lines.append("- \(name): events=\(total), last=\(bucket.lastSeenAt)\(keyText)\(traceText)")
        }
        writeText(lines.joined(separator: "\n") + "\n", to: "health-summary.md")
    }

    private func writeScopedHealthSummaryLocked(
        _ scopePath: String,
        state: ScopedDiagnosticsState,
        evidenceIntegrity: DevelopmentDiagnosticsEvidenceIntegrity,
        projectionIntegrity:
            DevelopmentDiagnosticsProjectionIntegrity
    ) {
        var lines: [String] = []
        lines.append("# SpellType Scoped Dev Health")
        lines.append("")
        lines.append("- scope: \(scopePath)")
        lines.append("- runId: \(runId)")
        lines.append("- uptimeMs: \(format(uptimeMs()))")
        lines.append("- events: \(state.eventCounts.values.reduce(0, +))")
        lines.append("- warnings: \(state.warningCount)")
        lines.append("- evidenceIntegrity: \(evidenceIntegrityDescription(evidenceIntegrity))")
        lines.append("- projectionIntegrity: \(projectionIntegrityDescription(projectionIntegrity))")
        if let lastRecordName = state.lastRecordName {
            lines.append("- lastRecord: \(lastRecordName)")
        }
        if let lastDetailKey = state.lastDetailKey {
            lines.append("- lastDetailKey: \(lastDetailKey)")
        }
        lines.append("")
        lines.append("## Slow Spans")
        let slowSpans = state.spanStats
            .filter { $0.value.slowCount > 0 }
            .sorted { $0.value.maxMs > $1.value.maxMs }
        if slowSpans.isEmpty {
            lines.append("- none")
        } else {
            for (name, stats) in slowSpans.prefix(20) {
                lines.append("- \(name): slow=\(stats.slowCount)/\(stats.count), avgMs=\(format(stats.averageMs)), maxMs=\(format(stats.maxMs))")
            }
        }
        lines.append("")
        lines.append("## Key Spans")
        appendKeySpanSummary(to: &lines, spanStats: state.spanStats)
        lines.append("")
        lines.append("## Suggestion Funnel")
        appendSuggestionFunnelSummary(to: &lines, eventCounts: state.eventCounts, counters: state.diagnosticCounters)
        lines.append("")
        lines.append("## Completion Yield and Interaction")
        appendCompletionYieldAndInteractionSummary(to: &lines, counters: state.diagnosticCounters)
        lines.append("")
        lines.append("## Suggestion Blockers")
        appendSuggestionBlockers(to: &lines, counters: state.diagnosticCounters)
        lines.append("")
        lines.append("## Model Cache")
        appendModelCacheSummary(to: &lines, counters: state.diagnosticCounters)
        lines.append("")
        lines.append("## Refresh Delays")
        appendRefreshDelaySummary(to: &lines, counters: state.diagnosticCounters)
        lines.append("")
        lines.append("## Surface-only Full-context Escalation")
        appendSurfaceOnlyFullContextEscalationSummary(to: &lines, counters: state.diagnosticCounters)
        lines.append("")
        lines.append("## Findings")
        let findings = diagnosticFindings(
            eventCounts: state.eventCounts,
            spanStats: state.spanStats,
            counters: state.diagnosticCounters,
            evidenceIntegrity: evidenceIntegrity
        )
        if findings.isEmpty {
            lines.append("- none")
        } else {
            for finding in findings {
                lines.append("- \(finding)")
            }
        }
        lines.append("")
        lines.append("## Top Events")
        for (name, count) in state.eventCounts.sorted(by: { $0.value > $1.value }).prefix(20) {
            lines.append("- \(name): \(count)")
        }
        lines.append("")
        lines.append("## Health Buckets")
        for (name, bucket) in state.healthBuckets.sorted(by: { $0.key < $1.key }).prefix(50) {
            let total = bucket.eventCounts.values.reduce(0, +)
            let keyText = bucket.lastDetailKey.map { ", key=\($0)" } ?? ""
            let traceText = bucket.lastTraceId.map { ", trace=\($0)" } ?? ""
            lines.append("- \(name): events=\(total), last=\(bucket.lastSeenAt)\(keyText)\(traceText)")
        }
        writeText(lines.joined(separator: "\n") + "\n", to: scopedFile(scopePath: scopePath, "health-summary.md"))
    }

    private func productAutocompleteHealthSummary(
        scope: String,
        evidenceIntegrity: DevelopmentDiagnosticsEvidenceIntegrity,
        projectionIntegrity:
            DevelopmentDiagnosticsProjectionIntegrity,
        state: ScopedDiagnosticsState
    ) -> ProductAutocompleteHealthSummary {
        productAutocompleteHealthSummary(
            scope: scope,
            evidenceIntegrity: evidenceIntegrity,
            projectionIntegrity: projectionIntegrity,
            eventCounts: state.eventCounts,
            spanStats: state.spanStats,
            counters: state.diagnosticCounters,
            warningCount: state.warningCount
        )
    }

    private func productAutocompleteHealthSummary(
        scope: String,
        evidenceIntegrity: DevelopmentDiagnosticsEvidenceIntegrity,
        projectionIntegrity:
            DevelopmentDiagnosticsProjectionIntegrity,
        eventCounts: [String: Int],
        spanStats: [String: SpanAggregate],
        counters: SuggestionDiagnosticCounters,
        warningCount: Int
    ) -> ProductAutocompleteHealthSummary {
        let topPrimaryBlocker = sortedCounts(counters.primaryBlockers).first
        let topRenderRejection = sortedCounts(counters.renderRejectionReasons).first
        let topDisplayDrop = sortedCounts(counters.displayDropReasons).first
        let cacheReused = counters.cacheOutcomes["reused", default: 0]
        let cacheFresh = counters.cacheOutcomes["fresh", default: 0]
        let cacheTotal = cacheReused + cacheFresh
        let modelLatencyP90Ms = spanStats["runtimePipeline.model.execute"]?.percentile(0.90)
        return ProductAutocompleteHealthSummary(
            scope: scope,
            evidenceIntegrity: evidenceIntegrity,
            projectionIntegrity: projectionIntegrity,
            totalEvents: eventCounts.values.reduce(0, +),
            warningCount: warningCount,
            topPrimaryBlocker: topPrimaryBlocker?.key,
            topPrimaryBlockerCount: topPrimaryBlocker?.value ?? 0,
            modelRequestsStarted: eventCounts[
                "runtimePipeline.autocomplete.modelRequestStarted",
                default: 0
            ],
            modelRequestsCompleted: eventCounts[
                "runtimePipeline.autocomplete.modelRequestCompleted",
                default: 0
            ],
            modelCancelCommands: eventCounts[
                "runtimePipeline.autocomplete.modelRequestCancelled",
                default: 0
            ] + eventCounts[
                "runtimePipeline.autocomplete.modelRequestHardCancelled",
                default: 0
            ],
            modelContinuationsNonEmpty: counters.modelContinuationOutcomes["nonEmpty", default: 0],
            modelContinuationsEmpty: counters.modelContinuationOutcomes["empty", default: 0],
            healingReplayExhausted: counters.modelContinuationOutcomes[
                "healingReplayExhausted",
                default: 0
            ],
            displayApplyRequested: eventCounts[
                "runtimePipeline.autocomplete.displayApplyRequested",
                default: 0
            ],
            displayRendered: eventCounts[
                "runtimePipeline.autocomplete.displayRendered",
                default: 0
            ],
            displayRenderRejected: eventCounts[
                "runtimePipeline.autocomplete.displayRenderRejected",
                default: 0
            ],
            displayDropped: eventCounts[
                "runtimePipeline.autocomplete.displayDropped",
                default: 0
            ],
            topRenderRejection: topRenderRejection?.key,
            topRenderRejectionCount: topRenderRejection?.value ?? 0,
            topDisplayDrop: topDisplayDrop?.key,
            topDisplayDropCount: topDisplayDrop?.value ?? 0,
            cacheReuseRate: cacheTotal > 0 ? Double(cacheReused) / Double(cacheTotal) : nil,
            modelLatencyP90Ms: modelLatencyP90Ms,
            tabAcceptances: counters.interactionOutcomes["tabAccepted", default: 0],
            manualGhostConsumptions: counters.interactionOutcomes["manualGhostConsumed", default: 0],
            findings: diagnosticFindings(
                eventCounts: eventCounts,
                spanStats: spanStats,
                counters: counters,
                evidenceIntegrity: evidenceIntegrity
            )
        )
    }

    private func diagnosticFindingsLocked(
        evidenceIntegrity: DevelopmentDiagnosticsEvidenceIntegrity
    ) -> [String] {
        diagnosticFindings(
            eventCounts: eventCounts,
            spanStats: spanStats,
            counters: diagnosticCounters,
            evidenceIntegrity: evidenceIntegrity
        )
    }

    private func diagnosticFindings(
        eventCounts: [String: Int],
        spanStats: [String: SpanAggregate],
        counters: SuggestionDiagnosticCounters,
        evidenceIntegrity: DevelopmentDiagnosticsEvidenceIntegrity
    ) -> [String] {
        guard evidenceIntegrity.isComplete else {
            return [
                "diagnosticsEvidenceIncomplete: \(evidenceIntegrityDescription(evidenceIntegrity)); derived findings suppressed"
            ]
        }
        var findings: [String] = []

        let modelStarted = eventCounts["runtimePipeline.autocomplete.modelRequestStarted", default: 0]
        let modelCancelCommands = eventCounts["runtimePipeline.autocomplete.modelRequestCancelled", default: 0] +
            eventCounts["runtimePipeline.autocomplete.modelRequestHardCancelled", default: 0]
        if modelStarted > 0, modelCancelCommands * 4 >= modelStarted {
            findings.append(
                "autocompleteFunnel: modelCancelCommands=\(modelCancelCommands)/started=\(modelStarted)"
            )
        }

        let displayApplyRequested = eventCounts["runtimePipeline.autocomplete.displayApplyRequested", default: 0]
        let renderRejected = eventCounts["runtimePipeline.autocomplete.displayRenderRejected", default: 0]
        let displayRendered = eventCounts["runtimePipeline.autocomplete.displayRendered", default: 0]
        let displayDropped = eventCounts["runtimePipeline.autocomplete.displayDropped", default: 0]
        if renderRejected > 0 {
            findings.append("autocompleteFunnel: displayRenderRejected=\(renderRejected)")
        }
        if displayDropped > 0 {
            findings.append("autocompleteFunnel: displayDroppedBeforeRender=\(displayDropped)")
        }
        let displayNoInteraction = eventCounts[
            "runtimePipeline.autocomplete.displayApplyNoInteraction",
            default: 0
        ]
        let displayDeferred = eventCounts[
            "runtimePipeline.autocomplete.displayDeferredForAcceptance",
            default: 0
        ]
        let displayPlacementChanged = eventCounts[
            "runtimePipeline.autocomplete.displayPlacementChanged",
            default: 0
        ]
        let resolvedDisplayApplies = displayRendered + renderRejected +
            displayNoInteraction + displayDeferred + displayPlacementChanged
        if displayApplyRequested > resolvedDisplayApplies {
            findings.append(
                "autocompleteFunnel: displayApplyUnresolved=\(displayApplyRequested - resolvedDisplayApplies) requested=\(displayApplyRequested) rendered=\(displayRendered) rejected=\(renderRejected) noInteraction=\(displayNoInteraction) placementChanged=\(displayPlacementChanged) deferred=\(displayDeferred)"
            )
        }
        if let topBlocker = sortedCounts(counters.primaryBlockers).first {
            findings.append("autocompleteBlocker: top=\(topBlocker.key) count=\(topBlocker.value)")
        }
        let healingReplayExhausted = counters.modelContinuationOutcomes[
            "healingReplayExhausted",
            default: 0
        ]
        if healingReplayExhausted > 0 {
            findings.append("modelYield: healingReplayExhausted=\(healingReplayExhausted)")
        }

        let ignoredEvents = eventCounts["runtimePipeline.event.ignored", default: 0]
        if ignoredEvents > 0 {
            findings.append("runtimeRouting: ignoredInputEvents=\(ignoredEvents)")
        }

        let refreshIgnoredNoAdapter = eventCounts["runtimePipeline.surfaceProofRefresh.ignoredNoAdapter", default: 0]
        if refreshIgnoredNoAdapter > 0 {
            findings.append("runtimeRouting: surfaceProofRefreshIgnoredNoAdapter=\(refreshIgnoredNoAdapter)")
        }

        let refreshResetActiveAdapter = eventCounts["runtimePipeline.surfaceProofRefresh.resetActiveAdapter", default: 0]
        if refreshResetActiveAdapter > 0 {
            findings.append("runtimeRouting: surfaceProofRefreshResetActiveAdapter=\(refreshResetActiveAdapter)")
        }

        let legacyRefreshReset = eventCounts["runtimePipeline.surfaceProofRefresh.reset", default: 0]
        if legacyRefreshReset > 0 {
            findings.append("runtimeRouting: surfaceProofRefreshLegacyReset=\(legacyRefreshReset)")
        }

        for (name, stats) in spanStats
            .filter({ $0.value.slowCount > 0 })
            .sorted(by: { $0.value.maxMs > $1.value.maxMs })
            .prefix(20) {
            findings.append("slowSpan: \(name) slow=\(stats.slowCount)/\(stats.count), avgMs=\(format(stats.averageMs)), maxMs=\(format(stats.maxMs))")
        }
        return findings
    }

    private func appendKeySpanSummary(
        to lines: inout [String],
        spanStats: [String: SpanAggregate]
    ) {
        let keySpans = spanStats
            .filter { entry in
                let name = entry.key
                return name.contains("model.execute") ||
                    name.contains("render.apply") ||
                    name.contains("Refresh.read") ||
                    name == "input.processEvent" ||
                    name == "input.runtimeDispatch" ||
                    name == "input.handleAppSwitch"
            }
            .sorted { lhs, rhs in
                if lhs.value.maxMs == rhs.value.maxMs {
                    return lhs.key < rhs.key
                }
                return lhs.value.maxMs > rhs.value.maxMs
            }
        guard !keySpans.isEmpty else {
            lines.append("- none")
            return
        }
        for (name, stats) in keySpans.prefix(20) {
            lines.append("- \(name): count=\(stats.count), avgMs=\(format(stats.averageMs)), p50Ms=\(format(stats.percentile(0.50))), p90Ms=\(format(stats.percentile(0.90))), p95Ms=\(format(stats.percentile(0.95))), maxMs=\(format(stats.maxMs)), slow=\(stats.slowCount)")
        }
    }

    private func appendSuggestionFunnelSummary(
        to lines: inout [String],
        eventCounts: [String: Int],
        counters: SuggestionDiagnosticCounters
    ) {
        let modelStarted = eventCounts["runtimePipeline.autocomplete.modelRequestStarted", default: 0]
        let modelTerminalCompleted = eventCounts["runtimePipeline.autocomplete.modelRequestCompleted", default: 0]
        let modelCancelCommands = eventCounts["runtimePipeline.autocomplete.modelRequestCancelled", default: 0]
        let modelHardCancelCommands = eventCounts["runtimePipeline.autocomplete.modelRequestHardCancelled", default: 0]
        let modelQueued = eventCounts["runtimePipeline.autocomplete.modelRequestQueued", default: 0]
        let modelReplacementQueued = eventCounts[
            "runtimePipeline.autocomplete.modelRequestReplacementQueued",
            default: 0
        ]
        let modelIgnored = eventCounts["runtimePipeline.autocomplete.modelRequestIgnored", default: 0]
        let displayApplyRequested = eventCounts["runtimePipeline.autocomplete.displayApplyRequested", default: 0]
        let displayRendered = eventCounts["runtimePipeline.autocomplete.displayRendered", default: 0]
        let displayRejected = eventCounts["runtimePipeline.autocomplete.displayRenderRejected", default: 0]
        let displayDropped = eventCounts["runtimePipeline.autocomplete.displayDropped", default: 0]
        let displayNoInteraction = eventCounts[
            "runtimePipeline.autocomplete.displayApplyNoInteraction",
            default: 0
        ]
        let displayDeferred = eventCounts[
            "runtimePipeline.autocomplete.displayDeferredForAcceptance",
            default: 0
        ]
        let displayPlacementChanged = eventCounts[
            "runtimePipeline.autocomplete.displayPlacementChanged",
            default: 0
        ]
        let displayClearRequested = eventCounts[
            "runtimePipeline.autocomplete.displayClearRequested",
            default: 0
        ]
        let displayClearDeferred = eventCounts[
            "runtimePipeline.autocomplete.displayClearDeferred",
            default: 0
        ]
        let displayCleared = eventCounts["runtimePipeline.autocomplete.displayCleared", default: 0]
        lines.append(
            "- modelRequests: started=\(modelStarted), terminalCompleted=\(modelTerminalCompleted), ignored=\(modelIgnored), queued=\(modelQueued), replacementQueued=\(modelReplacementQueued)"
        )
        lines.append(
            "- modelInterrupts: cancelCommands=\(modelCancelCommands), hardCancelCommands=\(modelHardCancelCommands)"
        )
        lines.append(
            "- display: requested=\(displayApplyRequested), rendered=\(displayRendered), renderRejected=\(displayRejected), noInteraction=\(displayNoInteraction), placementChanged=\(displayPlacementChanged), deferredForAcceptance=\(displayDeferred), droppedBeforeRender=\(displayDropped), clearRequested=\(displayClearRequested), clearDeferred=\(displayClearDeferred), cleared=\(displayCleared)"
        )
        appendCountSummary(
            to: &lines,
            label: "displayApplyOutcomes",
            counts: counters.displayApplyOutcomes,
            prefix: "  "
        )
        let initialRenderedTotal = counters.initialRenderedAcceptanceUnitCounts.values.reduce(0, +)
        let initialRenderedSingle = counters.initialRenderedAcceptanceUnitCounts["1", default: 0]
        let initialRenderedMulti = max(0, initialRenderedTotal - initialRenderedSingle)
        let initialRenderedMultiRate = initialRenderedTotal > 0
            ? Double(initialRenderedMulti) / Double(initialRenderedTotal)
            : 0
        lines.append(
            "- renderedUnits: initial=\(initialRenderedTotal), single=\(initialRenderedSingle), multi=\(initialRenderedMulti), multiRate=\(format(initialRenderedMultiRate)); continuationUpdates=\(counters.continuationRenderedAcceptanceUnitCounts.values.reduce(0, +))"
        )
        appendCountSummary(
            to: &lines,
            label: "modelStatuses",
            counts: counters.modelStatuses,
            prefix: "  "
        )
        appendCountSummary(
            to: &lines,
            label: "modelOutcomes",
            counts: counters.modelOutcomes,
            prefix: "  "
        )
        appendCountSummary(
            to: &lines,
            label: "modelCancellationReasons",
            counts: counters.modelCancellationReasons,
            prefix: "  "
        )
        appendCountSummary(
            to: &lines,
            label: "renderRejections",
            counts: counters.renderRejectionReasons,
            prefix: "  "
        )
        appendCountSummary(
            to: &lines,
            label: "displayDrops",
            counts: counters.displayDropReasons,
            prefix: "  "
        )
    }

    private func appendSuggestionBlockers(
        to lines: inout [String],
        counters: SuggestionDiagnosticCounters
    ) {
        appendCountSummary(to: &lines, label: "primary", counts: counters.primaryBlockers)
        appendCountSummary(to: &lines, label: "candidateQuality", counts: counters.candidateQualityReasons)
        appendCountSummary(to: &lines, label: "inlineAvailability", counts: counters.inlineAvailabilityReasons)
    }

    private func appendCompletionYieldAndInteractionSummary(
        to lines: inout [String],
        counters: SuggestionDiagnosticCounters
    ) {
        appendCountSummary(
            to: &lines,
            label: "modelContinuations",
            counts: counters.modelContinuationOutcomes
        )
        appendCountSummary(
            to: &lines,
            label: "modelTerminations",
            counts: counters.modelGenerationTerminations
        )
        appendCountSummary(
            to: &lines,
            label: "initialRenderedAcceptanceUnits",
            counts: counters.initialRenderedAcceptanceUnitCounts
        )
        appendCountSummary(
            to: &lines,
            label: "continuationRenderedAcceptanceUnits",
            counts: counters.continuationRenderedAcceptanceUnitCounts
        )
        appendCountSummary(
            to: &lines,
            label: "visibleFitStopReasons",
            counts: counters.visibleFitStopReasons
        )
        appendNumericAggregateSummary(
            to: &lines,
            label: "completionUnitGains",
            aggregates: [
                "visiblePrefixExtensionUnits": counters.visiblePrefixExtensionUnitGains,
            ]
        )
        appendCountSummary(
            to: &lines,
            label: "displayLifecycleTerminalReasons",
            counts: counters.displayLifecycleTerminalReasons
        )
        appendCountSummary(
            to: &lines,
            label: "revealOpportunityTerminalReasons",
            counts: counters.revealOpportunityTerminalReasons
        )
        appendNumericAggregateSummary(
            to: &lines,
            label: "revealOpportunityTerminalElapsedMs",
            aggregates: counters.revealOpportunityTerminalElapsed
        )
        appendNumericAggregateSummary(
            to: &lines,
            label: "displayLifecycle",
            aggregates: counters.displayLifecycleFacts
        )
        appendCountSummary(
            to: &lines,
            label: "interactions",
            counts: counters.interactionOutcomes
        )
        appendNumericAggregateSummary(
            to: &lines,
            label: "modelGeneration",
            aggregates: counters.modelGenerationFacts
        )
        appendNumericAggregateSummary(
            to: &lines,
            label: "modelStageTimingMs",
            aggregates: counters.modelStageTimings
        )
        appendNumericAggregateSummary(
            to: &lines,
            label: "interactionLengths",
            aggregates: counters.interactionLengths
        )
    }

    private func appendNumericAggregateSummary(
        to lines: inout [String],
        label: String,
        aggregates: [String: NumericAggregate]
    ) {
        let entries = aggregates.sorted { $0.key < $1.key }
        guard !entries.isEmpty else {
            lines.append("- \(label): none")
            return
        }
        let text = entries.prefix(8).map { name, aggregate in
            "\(name)={count=\(aggregate.count),avg=\(format(aggregate.average)),p90=\(format(aggregate.percentile(0.90))),max=\(format(aggregate.max))}"
        }.joined(separator: ", ")
        lines.append("- \(label): \(text)")
    }

    private func appendModelCacheSummary(
        to lines: inout [String],
        counters: SuggestionDiagnosticCounters
    ) {
        appendCountSummary(to: &lines, label: "outcomes", counts: counters.cacheOutcomes)
        let facts = counters.cacheNumericFacts.sorted { lhs, rhs in
            if lhs.key == rhs.key {
                return lhs.value.max > rhs.value.max
            }
            return lhs.key < rhs.key
        }
        guard !facts.isEmpty else {
            lines.append("- numericFacts: none")
            return
        }
        for (name, aggregate) in facts {
            lines.append("- \(name): count=\(aggregate.count), avg=\(format(aggregate.average)), p90=\(format(aggregate.percentile(0.90))), max=\(format(aggregate.max))")
        }
    }

    private func appendRefreshDelaySummary(
        to lines: inout [String],
        counters: SuggestionDiagnosticCounters
    ) {
        let delays = counters.refreshDelays.sorted { lhs, rhs in
            if lhs.value.count == rhs.value.count {
                return lhs.key < rhs.key
            }
            return lhs.value.count > rhs.value.count
        }
        guard !delays.isEmpty else {
            lines.append("- none")
            return
        }
        for (reason, aggregate) in delays.prefix(12) {
            let waitModes = sortedCounts(counters.refreshWaitModes[reason] ?? [:])
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ", ")
            let waitModeText = waitModes.isEmpty ? "" : ", waitModes={\(waitModes)}"
            lines.append("- \(reason): count=\(aggregate.count), avgMs=\(format(aggregate.average)), p90Ms=\(format(aggregate.percentile(0.90))), maxMs=\(format(aggregate.max))\(waitModeText)")
        }
    }

    private func appendSurfaceOnlyFullContextEscalationSummary(
        to lines: inout [String],
        counters: SuggestionDiagnosticCounters
    ) {
        appendCountSummary(
            to: &lines,
            label: "requested",
            counts: counters.surfaceOnlyFullContextEscalationRequests
        )
        appendCountSummary(
            to: &lines,
            label: "skipped",
            counts: counters.surfaceOnlyFullContextEscalationSkips
        )
    }

    private func appendCountSummary(
        to lines: inout [String],
        label: String,
        counts: [String: Int],
        prefix: String = ""
    ) {
        let entries = sortedCounts(counts)
        guard !entries.isEmpty else {
            lines.append("\(prefix)- \(label): none")
            return
        }
        let text = entries
            .prefix(8)
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ", ")
        lines.append("\(prefix)- \(label): \(text)")
    }

    private func sortedCounts(_ counts: [String: Int]) -> [(key: String, value: Int)] {
        counts.sorted { lhs, rhs in
            if lhs.value == rhs.value {
                return lhs.key < rhs.key
            }
            return lhs.value > rhs.value
        }
    }

    private func shouldWriteHealthAnomalyEventLocked(
        name: String,
        fields: [String: String]
    ) -> Bool {
        let anomalyKind = healthAnomalyKind(name: name, fields: fields)
        guard healthAnomalySamplesWritten < healthAnomalySampleLimit,
              let anomalyKind,
              healthAnomalySamplesWrittenByKind[anomalyKind, default: 0] < healthAnomalySampleLimit(for: anomalyKind) else {
            return false
        }
        healthAnomalySamplesWritten += 1
        healthAnomalySamplesWrittenByKind[anomalyKind, default: 0] += 1
        return true
    }

    private func healthAnomalySampleLimit(for kind: String) -> Int {
        switch kind {
        case "model.cancelled":
            return 80
        case "input.skipped":
            return 120
        default:
            return 240
        }
    }

    private func healthAnomalyKind(name: String, fields: [String: String]) -> String? {
        if let blockerKind = healthDecisionBlockerKind(name: name, fields: fields) {
            return blockerKind
        }
        if name == "runtimePipeline.autocomplete.displayRenderRejected" ||
            name.contains(".render.rejected") {
            return "render.rejected"
        }
        if name == "runtimePipeline.autocomplete.displayDropped" {
            return "display.dropped"
        }
        if name == "runtimePipeline.autocomplete.acceptRejected" {
            return "accept.rejected"
        }
        if name == "runtimePipeline.inject.completed" {
            return fields["injected"] == "false" ? "inject.rejected" : nil
        }
        if name.contains(".injection.rejected") ||
            name.contains(".injection.skipped") {
            return "inject.rejected"
        }
        if name.contains(".draftExtraction.rejected") {
            return "draftExtraction.rejected"
        }
        if name.contains(".placementMissing") {
            return "placement.missing"
        }
        if name.hasSuffix(".rejected") {
            return "rejected"
        }
        if name.hasSuffix(".failure") {
            return "failure"
        }
        if name.hasSuffix(".skipped") {
            return name.hasPrefix("input.") ? "input.skipped" : "skipped"
        }

        if name == "runtimePipeline.model.executeCompleted" {
            let status = fields["status"] ?? ""
            if status == "failed" {
                return "model.failed"
            }
            if status == "cancelled",
               !isRoutineModelCancellation(fields: fields) {
                return "model.cancelled"
            }
            return nil
        }
        if name == "runtimePipeline.render.completed" {
            return fields["renderOutcome"] == "rejected"
                ? "render.rejected"
                : nil
        }
        return nil
    }

    private func healthDecisionBlockerKind(name: String, fields: [String: String]) -> String? {
        guard name == "runtimePipeline.autocomplete.sessionUpdated" ||
            name == "runtimePipeline.autocomplete.displayCleared" ||
            (
                name.hasPrefix("runtimePipeline.autocomplete.") &&
                    name.hasSuffix("SessionUpdated")
            ) else {
            return nil
        }
        guard let layer = compactHealthKindComponent(fields["primaryBlocker.layer"]),
              let reason = compactHealthKindComponent(fields["primaryBlocker.reason"]) else {
            return nil
        }
        return "blocker.\(layer).\(reason)"
    }

    private func compactHealthKindComponent(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              value != "nil" else {
            return nil
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let component = value.unicodeScalars
            .map { allowed.contains($0) ? String($0) : "_" }
            .joined()
        return component.isEmpty ? nil : String(component.prefix(64))
    }

    private func isRoutineModelCancellation(fields: [String: String]) -> Bool {
        guard fields["status"] == "cancelled" else { return false }
        let reason = fields["reason"] ?? ""
        guard reason == "taskCancelledDuringGeneration" ||
            reason == "taskCancelledAfterGeneration" ||
            reason == "taskCancelledAfterCachePreparation" ||
            reason == "taskCancelledAfterTokenization" else {
            return false
        }
        return fields["cache.finalizedCache"] == "true" ||
            fields["cache.reusedCache"] == "true"
    }

    private func sanitizedFields(
        _ fields: [String: String],
        view: DiagnosticFieldView
    ) -> [String: String] {
        let sanitized = Dictionary(uniqueKeysWithValues: fields.map { key, value in
            (key, sanitizedFieldValue(key: key, value: value, view: view))
        })
        return cappedFieldCount(sanitized, view: view)
    }

    private func sanitizedFieldValue(
        key: String,
        value: String,
        view: DiagnosticFieldView
    ) -> String {
        if view.sanitizesTextSnapshots,
           isTextSnapshotField(key) {
            if isCompactTextSnapshotValue(value) {
                return value
            }
            return textSnapshotSummary(value)
        }

        let characterLimit = view.characterLimit
        guard value.count > characterLimit else {
            return value
        }
        return String(value.prefix(characterLimit)) +
            "...[truncated length=\(value.count)]"
    }

    private func textSnapshotSummary(_ value: String) -> String {
        let length = value.count
        let hash = textFingerprint(value)
        let signature = compactSummarySignature("length:\(length):hash:\(hash)")
        return "[text length=\(length) hash=\(hash) signature=\(signature)]"
    }

    private func textCollectionSnapshotSummary(partCount: Int, totalLength: Int) -> String {
        let signature = compactSummarySignature("parts:\(partCount):totalLength:\(totalLength)")
        return "[text parts=\(partCount) totalLength=\(totalLength) signature=\(signature)]"
    }

    private func isCompactTextSnapshotValue(_ value: String) -> Bool {
        guard value.count <= 128,
              let signedPayload = compactTextSnapshotSignedPayload(value) else {
            return false
        }
        return compactSummarySignature(signedPayload.payload) == signedPayload.signature
    }

    private func compactTextSnapshotSignedPayload(_ value: String) -> (payload: String, signature: String)? {
        if let signedText = compactTextLengthSnapshotSignedPayload(value) {
            return signedText
        }
        return compactTextCollectionSnapshotSignedPayload(value)
    }

    private func compactTextLengthSnapshotSignedPayload(_ value: String) -> (payload: String, signature: String)? {
        let prefix = "[text length="
        guard value.hasPrefix(prefix),
              value.hasSuffix("]") else {
            return nil
        }
        let body = String(value.dropFirst(prefix.count).dropLast())
        let components = body.split(separator: " ", omittingEmptySubsequences: false)
        guard components.count == 3,
              let length = compactSummaryInteger(components[0], maxDigits: 12),
              components[1].hasPrefix("hash="),
              components[2].hasPrefix("signature=") else {
            return nil
        }
        let hash = String(components[1].dropFirst("hash=".count))
        let signature = String(components[2].dropFirst("signature=".count))
        guard isCompactSummaryHex(hash, maxDigits: 16),
              isCompactSummaryHex(signature, maxDigits: 16) else {
            return nil
        }
        return ("length:\(length):hash:\(hash)", signature)
    }

    private func compactTextCollectionSnapshotSignedPayload(_ value: String) -> (payload: String, signature: String)? {
        let prefix = "[text parts="
        guard value.hasPrefix(prefix),
              value.hasSuffix("]") else {
            return nil
        }
        let body = String(value.dropFirst(prefix.count).dropLast())
        let components = body.split(separator: " ", omittingEmptySubsequences: false)
        guard components.count == 3,
              let partCount = compactSummaryInteger(components[0], maxDigits: 8),
              components[1].hasPrefix("totalLength="),
              components[2].hasPrefix("signature=") else {
            return nil
        }
        let totalLengthText = components[1].dropFirst("totalLength=".count)
        let signature = String(components[2].dropFirst("signature=".count))
        guard let totalLength = compactSummaryInteger(totalLengthText, maxDigits: 12),
              isCompactSummaryHex(signature, maxDigits: 16) else {
            return nil
        }
        return ("parts:\(partCount):totalLength:\(totalLength)", signature)
    }

    private func compactSummaryInteger(
        _ value: some StringProtocol,
        maxDigits: Int
    ) -> Int? {
        guard !value.isEmpty,
              value.count <= maxDigits,
              value.allSatisfy(\.isNumber) else {
            return nil
        }
        return Int(value)
    }

    private func isCompactSummaryHex(_ value: String, maxDigits: Int) -> Bool {
        guard !value.isEmpty,
              value.count <= maxDigits else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar)
        }
    }

    private func compactSummarySignature(_ payload: String) -> String {
        var hasher = Hasher()
        hasher.combine(runId)
        hasher.combine("compactTextSnapshot.v1")
        hasher.combine(payload)
        return String(UInt(bitPattern: hasher.finalize()), radix: 16)
    }

    private func textFingerprint(_ value: String) -> String {
        var hasher = Hasher()
        hasher.combine(runId)
        hasher.combine(value)
        return String(UInt(bitPattern: hasher.finalize()), radix: 16)
    }

    private func isTextSnapshotField(_ key: String) -> Bool {
        let lower = key.lowercased()
        let explicitTextSnapshots = [
            "suggestiontext",
            "requestedtext",
            "acceptedtext",
            "texttoinject",
            "acceptanceunit",
            "decodedprefix",
            "visibleprefix",
            "rawprefix",
            "inlineprefix",
            "originaltext",
            "transformedtext",
            "surfacetext",
            "rawtext",
            "pageurl",
            "urlstring",
            "title",
            "body",
            "message",
            "recipient",
            "sender",
            "channelname",
        ]
        if lower == "text" ||
            lower.hasSuffix(".text") {
            return true
        }
        if explicitTextSnapshots.contains(where: { lower.contains($0) }) {
            return !isCompactTextFactField(lower)
        }
        if isCompactFactField(lower) {
            return false
        }
        if lower.contains("draft") ||
            lower.contains("prompt") ||
            lower.contains("continuation") ||
            lower.contains("characters") ||
            lower.contains("description") ||
            lower.contains("subject") {
            return true
        }
        return lower.contains("context")
    }

    private func isCompactTextFactField(_ lowercasedKey: String) -> Bool {
        lowercasedKey.contains("length") ||
            lowercasedKey.contains("count") ||
            lowercasedKey.contains("source")
    }

    private func isCompactFactField(_ lowercasedKey: String) -> Bool {
        if lowercasedKey.contains("contextframe") ||
            lowercasedKey.contains("contextpolicy") ||
            lowercasedKey.contains("contextshape") ||
            lowercasedKey.contains("contextbudget") ||
            lowercasedKey.contains("contextapplied") ||
            lowercasedKey.contains("contextavailable") ||
            lowercasedKey.contains("contextdropped") {
            return true
        }
        if lowercasedKey == "id" ||
            lowercasedKey.hasSuffix("id") ||
            lowercasedKey.hasSuffix(".id") ||
            lowercasedKey.hasSuffix("bundleid") ||
            lowercasedKey.hasSuffix("surfaceid") ||
            lowercasedKey.hasSuffix("displayid") ||
            lowercasedKey.hasSuffix("requestid") ||
            lowercasedKey.hasSuffix("traceid") {
            return true
        }
        let compactFragments = [
            "length", "count", "source", "reason", "policy", "kind", "status",
            "outcome", "mode", "action", "revision", "rect", "width",
            "height", "font", "size", "lineheight", "duration", "latency",
            "elapsed", "budget", "token", "cache", "probability", "entropy",
            "logit", "vocabulary", "rank", "margin", "delta", "sampled", "generated",
            "available", "ready", "enabled", "matches", "compatible", "result",
            "state"
        ]
        return compactFragments.contains { lowercasedKey.contains($0) }
    }

    private func cappedFieldCount(
        _ fields: [String: String],
        view: DiagnosticFieldView
    ) -> [String: String] {
        let limit = view.fieldLimit
        guard fields.count > limit else {
            return fields
        }
        let keptKeys = fields.keys.sorted { lhs, rhs in
            let lhsPriority = fieldPriority(lhs)
            let rhsPriority = fieldPriority(rhs)
            if lhsPriority == rhsPriority {
                return lhs < rhs
            }
            return lhsPriority < rhsPriority
        }.prefix(max(0, limit - 1))

        var capped: [String: String] = [:]
        for key in keptKeys {
            capped[key] = fields[key]
        }
        capped["_diagnostics.droppedFieldCount"] = String(fields.count - capped.count)
        return capped
    }

    private func fieldPriority(_ key: String) -> Int {
        let lower = key.lowercased()
        if lower == "reason" ||
            lower.hasSuffix(".reason") ||
            lower.contains("primaryblocker") ||
            lower.contains("quality.reason") ||
            lower.contains("availability.reason") {
            return 0
        }
        if lower.contains("status") ||
            lower.contains("outcome") ||
            lower.contains("action") ||
            lower.contains("decision") ||
            lower.contains("display") ||
            lower.contains("model") ||
            lower.contains("cache") {
            return 1
        }
        if lower.contains("surface") ||
            lower.contains("revision") ||
            lower.contains("trace") {
            return 2
        }
        return 3
    }

    // MARK: - Scoped Mirrors

    private func mutateScopedState(
        _ scopePath: String,
        _ body: (inout ScopedDiagnosticsState) -> Void
    ) {
        var state = scopedStates[scopePath, default: ScopedDiagnosticsState()]
        body(&state)
        scopedStates[scopePath] = state
    }

    private func ensureScopeInitializedLocked(
        _ scopePath: String,
        at date: Date = Date()
    ) {
        guard !initializedScopes.contains(scopePath) else { return }
        initializedScopes.insert(scopePath)
        if scopedStates[scopePath] == nil {
            scopedStates[scopePath] = ScopedDiagnosticsState()
        }
        if let currentRunRecord {
            writeJSONFile(currentRunRecord, to: scopedFile(scopePath: scopePath, "run.json"))
        }
        appendText("# SpellType scoped development diagnostics\n\n", to: scopedFile(scopePath: scopePath, "timeline.md"))
        appendScopedTimelineLocked(
            scopePath,
            "run.scope.start scope=\(scopePath) pid=\(ProcessInfo.processInfo.processIdentifier)",
            at: date
        )
        writeScopedLatestStateLocked(scopePath, force: true)
    }

    private func appendScopedTimelineLocked(
        _ scopePath: String,
        _ line: String,
        at date: Date = Date()
    ) {
        appendText(
            "[\(timestamp(date))] \(line)\n",
            to: scopedFile(scopePath: scopePath, "timeline.md")
        )
    }

    private func scopePaths(appBundleId: String?) -> [String] {
        var paths: [String] = []
        if let bundleId = Self.validScopeValue(appBundleId),
           let path = Self.scopePath(kind: "apps", rawId: bundleId) {
            paths.append(path)
        }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    private static func scopePath(kind: String, rawId: String) -> String? {
        guard let value = validScopeValue(rawId) else { return nil }
        return "\(kind)/\(sanitizedScopeComponent(value))"
    }

    private static func validScopeValue(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              value != "nil",
              value != "unknown"
        else {
            return nil
        }
        return value
    }

    private static func sanitizedScopeComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.:"))
        let safe = value.unicodeScalars
            .map { allowed.contains($0) ? String($0) : "-" }
            .joined()
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_.:"))
        return safe.isEmpty ? "unknown" : safe
    }

    private func scopedFile(scopePath: String, _ fileName: String) -> String {
        "\(scopePath)/\(fileName)"
    }

    // MARK: - Resource Sampling

    private func sampleResourcesLocked() -> ResourceSnapshot {
        let now = Date()
        if let lastResourceSnapshot,
           let lastResourceSnapshotAt,
           now.timeIntervalSince(lastResourceSnapshotAt) < resourceSampleMinInterval {
            return lastResourceSnapshot
        }

        let totalCPU = currentTotalCPUSeconds()
        let cpuPercent: Double?
        if let previous = lastCPUSample, let totalCPU {
            let wallDelta = now.timeIntervalSince(previous.wall)
            let cpuDelta = totalCPU - previous.cpuSeconds
            cpuPercent = wallDelta > 0 ? max(0, (cpuDelta / wallDelta) * 100) : nil
        } else {
            cpuPercent = nil
        }
        if let totalCPU {
            lastCPUSample = (now, totalCPU)
        }

        let snapshot = ResourceSnapshot(
            residentMemoryMB: currentResidentMemoryBytes().map(bytesToMB),
            physicalFootprintMB: currentPhysicalFootprintBytes().map(bytesToMB),
            cpuPercent: cpuPercent,
            totalCPUSeconds: totalCPU,
            physicalMemoryMB: bytesToMB(ProcessInfo.processInfo.physicalMemory),
            processorCount: ProcessInfo.processInfo.processorCount
        )
        lastResourceSnapshot = snapshot
        lastResourceSnapshotAt = now
        return snapshot
    }

    private func currentResidentMemoryBytes() -> UInt64? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return UInt64(info.resident_size)
    }

    private func currentPhysicalFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return UInt64(info.phys_footprint)
    }

    private func currentTotalCPUSeconds() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        return timeSeconds(usage.ru_utime) + timeSeconds(usage.ru_stime)
    }

    private func timeSeconds(_ value: timeval) -> Double {
        Double(value.tv_sec) + (Double(value.tv_usec) / 1_000_000)
    }

    // MARK: - File I/O

    private func ensureRunDirectoryLocked() {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            writer.createDirectoryIfNeeded()
        }
    }

    private func appendJSONLine<T: Encodable & Sendable>(_ value: T, to fileName: String) {
        writer.appendJSONLine(
            value,
            to: fileName,
            purpose: .evidence
        )
    }

    private func appendJSONLine<T: Encodable & Sendable>(_ value: T, to fileNames: [String]) {
        writer.appendJSONLine(
            value,
            to: fileNames,
            purpose: .evidence
        )
    }

    private func writeJSONFileAsync<T: Encodable & Sendable>(_ value: T, to fileName: String) {
        writer.writeJSONFile(
            value,
            to: fileName,
            purpose: .projection
        )
    }

    private func writeJSONFile<T: Encodable>(
        _ value: T,
        to fileName: String,
        purpose: DevelopmentDiagnosticsFileWriter.WritePurpose =
            .projection
    ) {
        let data: Data
        do {
            data = try encoder.encode(value)
        } catch {
            writer.recordEncodingFailure(purpose: purpose)
            if purpose == .projection {
                writer.invalidateStaleProjection(
                    fileName: fileName
                )
            }
            return
        }
        writer.writeData(
            data,
            to: fileName,
            purpose: purpose
        )
    }

    private func appendTimelineLocked(
        _ line: String,
        at date: Date = Date()
    ) {
        appendText("[\(timestamp(date))] \(line)\n", to: "timeline.md")
    }

    private func appendText(_ text: String, to fileName: String) {
        writer.appendText(
            text,
            to: fileName,
            purpose: .projection
        )
    }

    private func writeText(_ text: String, to fileName: String) {
        writer.writeText(
            text,
            to: fileName,
            purpose: .projection
        )
    }

    // MARK: - Formatting

    private func timestamp(_ date: Date = Date()) -> String {
        isoFormatter.string(from: date)
    }

    private func uptimeMs(at date: Date = Date()) -> Double {
        date.timeIntervalSince(runStartedAt) * 1000
    }

    private func addIngestionQueueLag(
        to fields: inout [String: String],
        enqueuedAt: UInt64
    ) {
        guard recordsAsynchronously else { return }
        let processingStartedAt = uptimeNanoseconds()
        guard processingStartedAt >= enqueuedAt else { return }
        fields["_diagnostics.ingestionQueueLagMs"] = String(
            format: "%.3f",
            Double(processingStartedAt - enqueuedAt) / 1_000_000
        )
    }

    private func timelineLine(
        kind: String,
        subsystem: String,
        name: String,
        traceId: String?,
        fields: [String: String]
    ) -> String {
        let priorityKeys = [
            "revealKind",
            "revealCause",
            "display.acceptanceUnitCount",
            "newlyOfferedAcceptanceUnitCount",
            "autocomplete.fitStopReason",
            "reason",
            "outcome",
            "status",
        ]
        let priorityKeySet = Set(priorityKeys)
        let prioritizedFields = priorityKeys.compactMap { key in
            fields[key].map { (key, $0) }
        }
        let remainingFields = fields
            .filter { !priorityKeySet.contains($0.key) }
            .sorted { $0.key < $1.key }
        let fieldText = (prioritizedFields + remainingFields)
            .prefix(8)
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
        let trace = traceId.map { " trace=\($0)" } ?? ""
        let qualifiedName = name.hasPrefix("\(subsystem).")
            ? name
            : "\(subsystem).\(name)"
        return "\(kind) \(qualifiedName)\(trace)\(fieldText.isEmpty ? "" : " \(fieldText)")"
    }

    private func format(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    private func bytesToMB(_ bytes: UInt64) -> Double {
        Double(bytes) / (1024 * 1024)
    }

}

public final class DevelopmentDiagnosticSpan: @unchecked Sendable {
    private let diagnostics: DevelopmentDiagnostics?
    private let name: String
    private let subsystem: String
    private let traceId: String?
    private let appBundleId: String?
    private let budgetMs: Double?
    private let initialFields: [String: String]
    private let start = CFAbsoluteTimeGetCurrent()
    private let lock = NSLock()
    private var didEnd = false

    fileprivate init(
        diagnostics: DevelopmentDiagnostics,
        name: String,
        subsystem: String,
        traceId: String?,
        appBundleId: String?,
        budgetMs: Double?,
        fields: [String: String]
    ) {
        self.diagnostics = diagnostics
        self.name = name
        self.subsystem = subsystem
        self.traceId = traceId
        self.appBundleId = appBundleId
        self.budgetMs = budgetMs
        self.initialFields = fields
    }

    fileprivate init() {
        self.diagnostics = nil
        self.name = ""
        self.subsystem = ""
        self.traceId = nil
        self.appBundleId = nil
        self.budgetMs = nil
        self.initialFields = [:]
    }

    public func end(status: String = "success", fields: @autoclosure () -> [String: String] = [:]) {
        guard let diagnostics else { return }
        lock.lock()
        guard !didEnd else {
            lock.unlock()
            return
        }
        didEnd = true
        lock.unlock()

        guard diagnostics.isRecordingEnabled() else { return }
        let durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        diagnostics.recordSpan(
            name,
            subsystem: subsystem,
            traceId: traceId,
            appBundleId: appBundleId,
            durationMs: durationMs,
            status: status,
            budgetMs: budgetMs,
            fields: initialFields.merging(fields()) { _, new in new }
        )
    }
}

/// Small Codable eraser used for heterogeneous latest-state dictionaries.
private struct AnyEncodable: Encodable {
    private let encodeClosure: (Encoder) throws -> Void

    init<T: Encodable>(_ value: T) {
        self.encodeClosure = value.encode(to:)
    }

    func encode(to encoder: Encoder) throws {
        try encodeClosure(encoder)
    }
}
#else
public final class DevelopmentDiagnostics: @unchecked Sendable {
    public static let shared = DevelopmentDiagnostics()

    private init() {}

    public func startNewRun(reason: String) {
        _ = reason
    }

    public func isRecordingEnabled() -> Bool {
        false
    }

    public func usesCompactTextSnapshots() -> Bool {
        false
    }

    public func compactTextSnapshot(_ value: String) -> String {
        "[text length=\(value.count)]"
    }

    public func compactTextCollectionSnapshot(partCount: Int, totalLength: Int) -> String {
        "[text parts=\(partCount) totalLength=\(totalLength)]"
    }

    public func nextTraceId(prefix: String = "trace") -> String {
        "\(prefix)-release"
    }

    public func beginSpan(
        _ name: String,
        subsystem: String,
        traceId: String? = nil,
        appBundleId: String? = nil,
        budgetMs: @autoclosure () -> Double? = nil,
        fields: @autoclosure () -> [String: String] = [:]
    ) -> DevelopmentDiagnosticSpan {
        _ = name
        _ = subsystem
        _ = traceId
        _ = appBundleId
        _ = budgetMs
        _ = fields
        return DevelopmentDiagnosticSpan()
    }

    public func recordEvent(
        _ name: String,
        subsystem: String,
        traceId: String? = nil,
        appBundleId: String? = nil,
        fields: @autoclosure () -> [String: String] = [:],
        includeResource: Bool = false,
        forceSnapshot: Bool = false
    ) {
        _ = name
        _ = subsystem
        _ = traceId
        _ = appBundleId
        _ = fields
        _ = includeResource
        _ = forceSnapshot
    }

    public func finishRun(reason: String) {
        _ = reason
    }

    public func flush() {}

    public func productAutocompleteHealthSummary(
        appBundleId: String?
    ) -> ProductAutocompleteHealthSummary? {
        _ = appBundleId
        return nil
    }
}

public final class DevelopmentDiagnosticSpan: @unchecked Sendable {
    fileprivate init() {}

    public func end(status: String = "success", fields: @autoclosure () -> [String: String] = [:]) {
        _ = status
        _ = fields
    }
}
#endif
