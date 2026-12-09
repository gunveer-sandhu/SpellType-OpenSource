import Combine
import Foundation

public enum ProductivityStatsConfiguration {
    public static let estimatedTypingWordsPerMinute: Double = 30
    public static let fallbackAcceptedSuggestionWordCount: Double = 1
    public static let fallbackTimeSavedPerAcceptedSuggestionSeconds: TimeInterval =
        TimeInterval(estimatedTimeSavedSeconds(
            acceptedWordCount: fallbackAcceptedSuggestionWordCount,
            timeSavingAcceptedSuggestionCount: 1
        ))
    public static let retainedDailyBucketCount: Int = 370

    public static func estimatedTimeSavedSeconds(forAcceptedText acceptedText: String) -> Int {
        let acceptedWordCount = acceptedWordCount(in: acceptedText)
        let timeSavingAcceptedSuggestionCount = acceptedWordCount > 0 ? 1 : 0
        return estimatedTimeSavedSeconds(
            acceptedWordCount: acceptedWordCount,
            timeSavingAcceptedSuggestionCount: timeSavingAcceptedSuggestionCount
        )
    }

    static func estimatedTimeSavedSeconds(
        acceptedWordCount: Double,
        timeSavingAcceptedSuggestionCount: Int
    ) -> Int {
        let acceptedWordCount = max(0, acceptedWordCount)
        let timeSavingAcceptedSuggestionCount = max(0, timeSavingAcceptedSuggestionCount)
        guard acceptedWordCount > 0, timeSavingAcceptedSuggestionCount > 0 else { return 0 }

        let seconds = acceptedWordCount * 60 / estimatedTypingWordsPerMinute
        return max(timeSavingAcceptedSuggestionCount, Int(seconds.rounded()))
    }

    static func acceptedWordCount(in acceptedText: String) -> Double {
        var wordCount = 0
        var isInsideWord = false

        for scalar in acceptedText.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if !isInsideWord {
                    wordCount += 1
                }
                isInsideWord = true
            } else if isInsideWord, isWordConnector(scalar) {
                continue
            } else {
                isInsideWord = false
            }
        }

        return Double(wordCount)
    }

    private static func isWordConnector(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "'" || scalar == "’" || scalar == "-"
    }
}

public struct ProductivityStatsSnapshot: Equatable, Sendable {
    public let acceptedToday: Int
    public let acceptedThisWeek: Int
    public let acceptedAllTime: Int
    public let savedSecondsToday: Int
    public let savedSecondsThisWeek: Int
    public let savedSecondsAllTime: Int

    public static let empty = ProductivityStatsSnapshot(
        acceptedToday: 0,
        acceptedThisWeek: 0,
        acceptedAllTime: 0,
        savedSecondsToday: 0,
        savedSecondsThisWeek: 0,
        savedSecondsAllTime: 0
    )
}

/// Local-only product value counters used by menu/settings UI.
///
/// This is user-facing, local-only, and observational. Autocomplete never
/// consults these counters before generating, displaying, or accepting text.
@MainActor
public final class ProductivityStatsStore: ObservableObject {
    public static let shared = ProductivityStatsStore()

    private let defaults: UserDefaults
    private let calendar: Calendar
    private static let storageKey = "SpellType.productivityStats.payload.v2"
    private static let legacyStorageKey = "SpellType.productivityStats.payload.v1"

    @Published public private(set) var snapshot: ProductivityStatsSnapshot

    public init(
        defaults: UserDefaults = .standard,
        calendar: Calendar = ProductivityStatsStore.defaultCalendar()
    ) {
        self.defaults = defaults
        self.calendar = calendar
        let payload = Self.loadPayload(defaults: defaults, calendar: calendar)
        self.snapshot = Self.makeSnapshot(from: payload, now: Date(), calendar: calendar)
    }

    public func refresh(now: Date = Date()) {
        let payload = Self.loadPayload(defaults: defaults, calendar: calendar)
        publishSnapshotIfNeeded(from: payload, now: now)
    }

    public func recordAcceptedSuggestion(
        acceptedText: String,
        at date: Date = Date()
    ) {
        let current = Self.loadPayload(defaults: defaults, calendar: calendar)
        let next = Self.payloadAfterRecordingAcceptedSuggestion(
            from: current,
            acceptedText: acceptedText,
            acceptedAt: date,
            calendar: calendar
        )
        Self.savePayload(next, defaults: defaults)
        publishSnapshotIfNeeded(from: next, now: date)
    }

    public static func formattedCount(_ value: Int) -> String {
        if value < 1_000 { return "\(value)" }
        if value < 10_000 {
            let compact = Double(value) / 1_000
            return String(format: "%.1fk", compact)
        }
        return "\(value / 1_000)k"
    }

    public static func formattedDuration(seconds: Int) -> String {
        guard seconds > 0 else { return "0m" }
        if seconds < 60 { return "<1m" }

        let minutes = max(1, Int((Double(seconds) / 60).rounded()))
        if minutes < 60 { return "\(minutes)m" }

        let hours = Double(minutes) / 60
        if hours < 10 {
            return String(format: "%.1fh", hours)
        }
        return "\(Int(hours.rounded()))h"
    }

    private func publishSnapshotIfNeeded(from payload: Payload, now: Date) {
        let next = Self.makeSnapshot(from: payload, now: now, calendar: calendar)
        guard next != snapshot else { return }
        snapshot = next
    }

    private static func makeSnapshot(
        from payload: Payload,
        now: Date,
        calendar: Calendar
    ) -> ProductivityStatsSnapshot {
        let todayStart = calendar.startOfDay(for: now)
        let weekInterval = calendar.dateInterval(of: .weekOfYear, for: now)

        var acceptedToday = 0
        var acceptedWordCountToday = 0.0
        var timeSavingAcceptedToday = 0
        var acceptedThisWeek = 0
        var acceptedWordCountThisWeek = 0.0
        var timeSavingAcceptedThisWeek = 0

        for bucket in payload.dailyBuckets {
            if calendar.isDate(bucket.dayStart, inSameDayAs: todayStart) {
                acceptedToday += bucket.acceptedCount
                acceptedWordCountToday += bucket.acceptedWordCount
                timeSavingAcceptedToday += bucket.timeSavingAcceptedCount
            }
            if let weekInterval, weekInterval.contains(bucket.dayStart) {
                acceptedThisWeek += bucket.acceptedCount
                acceptedWordCountThisWeek += bucket.acceptedWordCount
                timeSavingAcceptedThisWeek += bucket.timeSavingAcceptedCount
            }
        }

        return ProductivityStatsSnapshot(
            acceptedToday: acceptedToday,
            acceptedThisWeek: acceptedThisWeek,
            acceptedAllTime: max(0, payload.allTimeAcceptedCount),
            savedSecondsToday: ProductivityStatsConfiguration.estimatedTimeSavedSeconds(
                acceptedWordCount: acceptedWordCountToday,
                timeSavingAcceptedSuggestionCount: timeSavingAcceptedToday
            ),
            savedSecondsThisWeek: ProductivityStatsConfiguration.estimatedTimeSavedSeconds(
                acceptedWordCount: acceptedWordCountThisWeek,
                timeSavingAcceptedSuggestionCount: timeSavingAcceptedThisWeek
            ),
            savedSecondsAllTime: ProductivityStatsConfiguration.estimatedTimeSavedSeconds(
                acceptedWordCount: payload.allTimeAcceptedWordCount,
                timeSavingAcceptedSuggestionCount: payload.allTimeTimeSavingAcceptedCount
            )
        )
    }

    private static func loadPayload(defaults: UserDefaults, calendar: Calendar) -> Payload {
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(Payload.self, from: data),
           decoded.schemaVersion == Payload.currentSchemaVersion {
            return normalizedPayload(decoded, now: Date(), calendar: calendar)
        }

        if let data = defaults.data(forKey: legacyStorageKey),
           let legacy = try? JSONDecoder().decode(LegacyPayload.self, from: data),
           legacy.schemaVersion == LegacyPayload.schemaVersion {
            return migratedPayload(from: legacy, now: Date(), calendar: calendar)
        }

        return Payload()
    }

    private static func normalizedPayload(
        _ payload: Payload,
        now: Date,
        calendar: Calendar
    ) -> Payload {
        let allTimeAcceptedCount = max(0, payload.allTimeAcceptedCount)
        return Payload(
            schemaVersion: Payload.currentSchemaVersion,
            dailyBuckets: normalizedDailyBuckets(payload.dailyBuckets, now: now, calendar: calendar),
            allTimeAcceptedCount: allTimeAcceptedCount,
            allTimeAcceptedWordCount: max(0, payload.allTimeAcceptedWordCount),
            allTimeTimeSavingAcceptedCount: min(
                max(0, payload.allTimeTimeSavingAcceptedCount),
                allTimeAcceptedCount
            )
        )
    }

    private static func migratedPayload(
        from legacy: LegacyPayload,
        now: Date,
        calendar: Calendar
    ) -> Payload {
        let dailyBuckets = legacy.dailyBuckets.map { bucket in
            let acceptedCount = max(0, bucket.acceptedCount)
            return DayBucket(
                dayStart: bucket.dayStart,
                acceptedCount: acceptedCount,
                acceptedWordCount: Double(acceptedCount) * ProductivityStatsConfiguration.fallbackAcceptedSuggestionWordCount,
                timeSavingAcceptedCount: acceptedCount
            )
        }
        let normalizedBuckets = normalizedDailyBuckets(dailyBuckets, now: now, calendar: calendar)
        let allTimeAcceptedCount = max(
            max(0, legacy.allTimeAcceptedCount),
            normalizedBuckets.reduce(0) { $0 + $1.acceptedCount }
        )

        return Payload(
            schemaVersion: Payload.currentSchemaVersion,
            dailyBuckets: normalizedBuckets,
            allTimeAcceptedCount: allTimeAcceptedCount,
            allTimeAcceptedWordCount: Double(allTimeAcceptedCount)
                * ProductivityStatsConfiguration.fallbackAcceptedSuggestionWordCount,
            allTimeTimeSavingAcceptedCount: allTimeAcceptedCount
        )
    }

    private static func payloadAfterRecordingAcceptedSuggestion(
        from payload: Payload,
        acceptedText: String,
        acceptedAt date: Date,
        calendar: Calendar
    ) -> Payload {
        let acceptedWordCount = ProductivityStatsConfiguration.acceptedWordCount(in: acceptedText)
        let timeSavingAcceptedCount = acceptedWordCount > 0 ? 1 : 0
        let dayStart = calendar.startOfDay(for: date)
        var buckets = normalizedDailyBuckets(payload.dailyBuckets, now: date, calendar: calendar)

        if let index = buckets.firstIndex(where: { calendar.isDate($0.dayStart, inSameDayAs: dayStart) }) {
            buckets[index].acceptedCount += 1
            buckets[index].acceptedWordCount += acceptedWordCount
            buckets[index].timeSavingAcceptedCount += timeSavingAcceptedCount
        } else {
            buckets.append(DayBucket(
                dayStart: dayStart,
                acceptedCount: 1,
                acceptedWordCount: acceptedWordCount,
                timeSavingAcceptedCount: timeSavingAcceptedCount
            ))
        }

        return Payload(
            schemaVersion: Payload.currentSchemaVersion,
            dailyBuckets: normalizedDailyBuckets(buckets, now: date, calendar: calendar),
            allTimeAcceptedCount: max(0, payload.allTimeAcceptedCount) + 1,
            allTimeAcceptedWordCount: max(0, payload.allTimeAcceptedWordCount) + acceptedWordCount,
            allTimeTimeSavingAcceptedCount: max(0, payload.allTimeTimeSavingAcceptedCount)
                + timeSavingAcceptedCount
        )
    }

    private static func savePayload(_ payload: Payload, defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(payload) else { return }
        defaults.set(data, forKey: storageKey)
        defaults.removeObject(forKey: legacyStorageKey)
    }

    private static func normalizedDailyBuckets(
        _ buckets: [DayBucket],
        now: Date,
        calendar: Calendar
    ) -> [DayBucket] {
        let retention = ProductivityStatsConfiguration.retainedDailyBucketCount
        let cutoff = calendar.date(byAdding: .day, value: -retention, to: calendar.startOfDay(for: now)) ?? .distantPast

        let merged = buckets.reduce(into: [Date: DayBucket]()) { partial, bucket in
            let dayStart = calendar.startOfDay(for: bucket.dayStart)
            var current = partial[dayStart] ?? DayBucket(
                dayStart: dayStart,
                acceptedCount: 0,
                acceptedWordCount: 0,
                timeSavingAcceptedCount: 0
            )
            let acceptedCount = max(0, bucket.acceptedCount)
            current.acceptedCount += acceptedCount
            current.acceptedWordCount += max(0, bucket.acceptedWordCount)
            current.timeSavingAcceptedCount += min(max(0, bucket.timeSavingAcceptedCount), acceptedCount)
            partial[dayStart] = current
        }

        return merged.values
            .filter { $0.dayStart >= cutoff }
            .sorted { $0.dayStart < $1.dayStart }
    }

    public static func defaultCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    private struct Payload: Codable, Equatable {
        static let currentSchemaVersion = 2

        var schemaVersion = currentSchemaVersion
        var dailyBuckets: [DayBucket] = []
        var allTimeAcceptedCount = 0
        var allTimeAcceptedWordCount = 0.0
        var allTimeTimeSavingAcceptedCount = 0
    }

    private struct DayBucket: Codable, Equatable {
        var dayStart: Date
        var acceptedCount: Int
        var acceptedWordCount: Double
        var timeSavingAcceptedCount: Int
    }

    private struct LegacyPayload: Codable, Equatable {
        static let schemaVersion = 1

        var schemaVersion = schemaVersion
        var dailyBuckets: [LegacyDayBucket] = []
        var allTimeAcceptedCount = 0
        var allTimeSavedSeconds = 0
    }

    private struct LegacyDayBucket: Codable, Equatable {
        var dayStart: Date
        var acceptedCount: Int
        var savedSeconds: Int
    }
}
