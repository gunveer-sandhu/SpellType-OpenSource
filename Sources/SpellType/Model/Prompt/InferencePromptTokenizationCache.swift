import Foundation
import MLXLMCommon
import Tokenizers

enum InferencePromptTokenizationResult: Sendable {
    case tokens([Int])
    case cancelled
}

/// Owns exact prompt-token reuse and admission to the tokenizer's synchronous,
/// non-cooperatively cancellable `encode` implementation.
///
/// One live encode is the normal lane. If that encode loses every waiter, it
/// becomes an orphan drain and one newer live encode may bypass it. No other
/// overlap is admitted, so stale work cannot grow without bound while the
/// current typing request normally avoids waiting for one superseded encode.
actor InferencePromptTokenizationCoordinator {
    private struct Key: Hashable, Sendable {
        let vocabularyIdentifierUTF8: Data
        let textUTF8: Data
    }

    private struct CacheEntry {
        let key: Key
        let tokens: [Int]
    }

    private enum JobState {
        case queued
        case running
    }

    private struct Job {
        let epoch: UInt64
        let key: Key
        let text: String
        let tokenizer: any Tokenizer
        var state: JobState
        var waiters:
            [UInt64: CheckedContinuation<
                InferencePromptTokenizationResult,
                Never
            >]
        var physicalTask: Task<[Int], Never>?
        /// Sticky once a running encode loses all of its waiters. The physical
        /// work cannot be stopped by Swift task cancellation, so this identity
        /// continues to reserve the stale-drain lane even if an exact waiter
        /// later rejoins it.
        var becameOrphanDrain: Bool
        /// An orphan completion may populate the LRU only if a new live waiter
        /// explicitly joined that exact in-flight UTF-8 key.
        var orphanResultMayBeCached: Bool
    }

    private static let maximumCacheEntryCount = 8
    private static let maximumPhysicalEncodeCount = 2

    private var epoch: UInt64 = 1
    private var nextJobID: UInt64 = 1
    private var nextWaiterID: UInt64 = 1
    private var cacheEntries: [CacheEntry] = []
    private var jobsByID: [UInt64: Job] = [:]
    private var jobIDByKey: [Key: UInt64] = [:]
    private var jobIDByWaiterID: [UInt64: UInt64] = [:]
    private var queuedJobIDs: [UInt64] = []
    private var activeJobIDs: Set<UInt64> = []

    func encodedTokens(
        for text: String,
        vocabularyIdentifier: String,
        tokenizer: any Tokenizer
    ) async -> InferencePromptTokenizationResult {
        guard !Task.isCancelled else {
            return .cancelled
        }

        let key = Key(
            vocabularyIdentifierUTF8:
                Data(vocabularyIdentifier.utf8),
            textUTF8: Data(text.utf8)
        )
        if let cached = cachedTokens(for: key) {
            return Task.isCancelled
                ? .cancelled
                : .tokens(cached)
        }

        let waiterID = takeNextWaiterID()
        let result: InferencePromptTokenizationResult =
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard !Task.isCancelled else {
                        continuation.resume(returning: .cancelled)
                        return
                    }
                    register(
                        waiterID: waiterID,
                        continuation: continuation,
                        key: key,
                        text: text,
                        tokenizer: tokenizer
                    )
                    if Task.isCancelled {
                        cancelWaiter(waiterID)
                    }
                }
            } onCancel: {
                Task {
                    await self.cancelWaiter(waiterID)
                }
            }
        return Task.isCancelled
            ? .cancelled
            : result
    }

    /// Advances tokenizer ownership without pretending that already-running
    /// synchronous encodes stopped. Queued jobs and all logical waiters are
    /// cancelled immediately; physical jobs remain tracked as orphan drains
    /// until their old-epoch completion arrives.
    func reset() {
        epoch &+= 1
        if epoch == 0 {
            epoch = 1
        }
        cacheEntries.removeAll(keepingCapacity: true)
        queuedJobIDs.removeAll(keepingCapacity: true)
        jobIDByKey.removeAll(keepingCapacity: true)

        let jobIDs = Array(jobsByID.keys)
        for jobID in jobIDs {
            guard var job = jobsByID[jobID] else {
                continue
            }
            for (waiterID, continuation) in job.waiters {
                jobIDByWaiterID[waiterID] = nil
                continuation.resume(returning: .cancelled)
            }
            job.waiters.removeAll(keepingCapacity: true)

            switch job.state {
            case .queued:
                jobsByID[jobID] = nil
            case .running:
                job.becameOrphanDrain = true
                job.orphanResultMayBeCached = false
                job.physicalTask?.cancel()
                jobsByID[jobID] = job
            }
        }
    }

    private func register(
        waiterID: UInt64,
        continuation: CheckedContinuation<
            InferencePromptTokenizationResult,
            Never
        >,
        key: Key,
        text: String,
        tokenizer: any Tokenizer
    ) {
        if let cached = cachedTokens(for: key) {
            continuation.resume(returning: .tokens(cached))
            return
        }

        if let jobID = jobIDByKey[key],
           var job = jobsByID[jobID] {
            job.waiters[waiterID] = continuation
            jobIDByWaiterID[waiterID] = jobID
            if job.becameOrphanDrain {
                job.orphanResultMayBeCached = true
            }
            jobsByID[jobID] = job
            if job.state == .queued {
                promoteQueuedJob(jobID)
            }
        } else {
            let jobID = takeNextJobID()
            let job = Job(
                epoch: epoch,
                key: key,
                text: text,
                tokenizer: tokenizer,
                state: .queued,
                waiters: [waiterID: continuation],
                physicalTask: nil,
                becameOrphanDrain: false,
                orphanResultMayBeCached: false
            )
            jobsByID[jobID] = job
            jobIDByKey[key] = jobID
            jobIDByWaiterID[waiterID] = jobID
            queuedJobIDs.append(jobID)
        }

        scheduleEligibleJob()
    }

    private func cancelWaiter(_ waiterID: UInt64) {
        guard let jobID = jobIDByWaiterID.removeValue(
            forKey: waiterID
        ),
              var job = jobsByID[jobID],
              let continuation = job.waiters.removeValue(
                  forKey: waiterID
              ) else {
            return
        }

        continuation.resume(returning: .cancelled)
        guard job.waiters.isEmpty else {
            jobsByID[jobID] = job
            return
        }

        switch job.state {
        case .queued:
            jobsByID[jobID] = nil
            if jobIDByKey[job.key] == jobID {
                jobIDByKey[job.key] = nil
            }
            queuedJobIDs.removeAll { $0 == jobID }

        case .running:
            job.becameOrphanDrain = true
            job.physicalTask?.cancel()
            jobsByID[jobID] = job
        }

        scheduleEligibleJob()
    }

    private func scheduleEligibleJob() {
        while let jobID = nextEligibleQueuedJobID() {
            let activeCount = activeJobIDs.count
            guard activeCount <
                    Self.maximumPhysicalEncodeCount else {
                return
            }
            if activeCount == 1,
               !hasActiveOrphanDrain {
                return
            }
            startPhysicalEncode(jobID: jobID)
        }
    }

    /// Newest-first admission protects the live typing request. Superseded
    /// queued jobs are normally removed by their waiter cancellation before
    /// reaching this point.
    private func nextEligibleQueuedJobID() -> UInt64? {
        while let jobID = queuedJobIDs.last {
            guard let job = jobsByID[jobID],
                  job.state == .queued,
                  !job.waiters.isEmpty else {
                queuedJobIDs.removeLast()
                continue
            }
            return jobID
        }
        return nil
    }

    private var hasActiveOrphanDrain: Bool {
        activeJobIDs.contains { jobID in
            jobsByID[jobID]?.becameOrphanDrain == true
        }
    }

    private func startPhysicalEncode(jobID: UInt64) {
        guard var job = jobsByID[jobID],
              job.state == .queued,
              !job.waiters.isEmpty else {
            return
        }
        queuedJobIDs.removeAll { $0 == jobID }
        job.state = .running

        let tokenizer = job.tokenizer
        let text = job.text
        let jobEpoch = job.epoch
        let physicalTask = Task.detached(
            priority: .userInitiated
        ) {
            tokenizer.encode(text: text)
        }
        job.physicalTask = physicalTask
        jobsByID[jobID] = job
        activeJobIDs.insert(jobID)

        Task { [weak self] in
            let tokens = await physicalTask.value
            await self?.physicalEncodeCompleted(
                jobID: jobID,
                jobEpoch: jobEpoch,
                tokens: tokens
            )
        }
    }

    private func physicalEncodeCompleted(
        jobID: UInt64,
        jobEpoch: UInt64,
        tokens: [Int]
    ) {
        guard jobsByID[jobID]?.epoch ==
                jobEpoch,
              let job = jobsByID.removeValue(
            forKey: jobID
        ) else {
            return
        }
        activeJobIDs.remove(jobID)
        if jobIDByKey[job.key] == jobID {
            jobIDByKey[job.key] = nil
        }

        let mayCache =
            job.epoch == epoch &&
            (
                !job.becameOrphanDrain ||
                    job.orphanResultMayBeCached
            )
        if mayCache {
            store(tokens, for: job.key)
        }

        for (waiterID, continuation) in job.waiters {
            jobIDByWaiterID[waiterID] = nil
            continuation.resume(returning: .tokens(tokens))
        }
        scheduleEligibleJob()
    }

    private func promoteQueuedJob(_ jobID: UInt64) {
        queuedJobIDs.removeAll { $0 == jobID }
        queuedJobIDs.append(jobID)
    }

    private func cachedTokens(for key: Key) -> [Int]? {
        guard let index = cacheEntries.firstIndex(
            where: { $0.key == key }
        ) else {
            return nil
        }
        let entry = cacheEntries.remove(at: index)
        cacheEntries.append(entry)
        return entry.tokens
    }

    private func store(_ tokens: [Int], for key: Key) {
        if let index = cacheEntries.firstIndex(
            where: { $0.key == key }
        ) {
            cacheEntries.remove(at: index)
        }
        cacheEntries.append(CacheEntry(
            key: key,
            tokens: tokens
        ))
        if cacheEntries.count >
            Self.maximumCacheEntryCount {
            cacheEntries.removeFirst(
                cacheEntries.count -
                    Self.maximumCacheEntryCount
            )
        }
    }

    private func takeNextJobID() -> UInt64 {
        let id = nextJobID
        nextJobID &+= 1
        if nextJobID == 0 {
            nextJobID = 1
        }
        return id
    }

    private func takeNextWaiterID() -> UInt64 {
        let id = nextWaiterID
        nextWaiterID &+= 1
        if nextWaiterID == 0 {
            nextWaiterID = 1
        }
        return id
    }
}
