import Foundation
/// Precomputed lookup table for token-healing masks.
///
/// Token healing needs to cover the typed raw BPE prefix before generation is
/// allowed to continue freely. When the remaining prefix is itself a token, the
/// healing step lets both the exact replay token and overlong, prefix-compatible
/// tokens compete. The latter are the useful word-completion path: for a typed
/// raw prefix such as "Ġcomplet", both "Ġcomplet" and "Ġcompletion"
/// remain valid next-token choices. Shorter replay pieces remain a fallback only
/// when no exact token covers the remaining prefix. This index pays the tokenizer
/// conversion cost once per model tokenizer and keeps generation-time healing
/// down to dictionary lookups plus mask materialization.
final class TokenHealingVocabularyIndex: @unchecked Sendable {
    private static let maximumIndexedPrefixScalarCount = 64

    private struct CacheKey: Hashable {
        let vocabularyIdentifier: String
        let vocabSize: Int
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [CacheKey: TokenHealingVocabularyIndex] = [:]

        func value(for key: CacheKey) -> TokenHealingVocabularyIndex? {
            lock.lock()
            defer { lock.unlock() }
            return values[key]
        }

        func store(_ value: TokenHealingVocabularyIndex, for key: CacheKey) {
            lock.lock()
            values[key] = value
            lock.unlock()
        }
    }

    private static let cache = Cache()

    let vocabSize: Int
    /// Largest UTF-8 spelling exposed by the loaded tokenizer vocabulary.
    ///
    /// OLMo's byte-level BPE maps each source byte to one raw-token scalar.
    /// Measuring the raw spelling in UTF-8 is therefore a conservative upper
    /// bound on how many source UTF-8 bytes one model token can cover.
    let maximumRawTokenUTF8ByteCount: Int
    private let rawTokenUTF8ById: [Data?]
    private let tokenIdsStartingWithPrefix: [Data: [Int]]
    private let exactTokenIdsByRawToken: [Data: [Int]]

    private init(
        vocabSize: Int,
        convertIdToToken: (Int) -> String?
    ) {
        self.vocabSize = vocabSize

        var rawTokenUTF8 = [Data?](repeating: nil, count: vocabSize)
        var prefixIndex: [Data: [Int]] = [:]
        var exactIndex: [Data: [Int]] = [:]
        var maximumRawTokenUTF8ByteCount = 0
        for id in 0..<vocabSize {
            guard let rawToken = convertIdToToken(id) else {
                continue
            }

            let rawUTF8 = Data(rawToken.utf8)
            rawTokenUTF8[id] = rawUTF8
            maximumRawTokenUTF8ByteCount = max(
                maximumRawTokenUTF8ByteCount,
                rawUTF8.count
            )
            guard !rawToken.isEmpty else { continue }
            exactIndex[rawUTF8, default: []].append(id)

            let scalars = rawToken.unicodeScalars
            var prefixEnd = scalars.startIndex
            var prefixScalarCount = 0
            while prefixEnd < scalars.endIndex,
                  prefixScalarCount <
                    Self.maximumIndexedPrefixScalarCount {
                prefixEnd = scalars.index(after: prefixEnd)
                prefixScalarCount += 1
                let prefixUTF8 = Data(
                    rawToken[..<prefixEnd].utf8
                )
                prefixIndex[prefixUTF8, default: []]
                    .append(id)
            }
        }

        self.maximumRawTokenUTF8ByteCount =
            maximumRawTokenUTF8ByteCount
        rawTokenUTF8ById = rawTokenUTF8
        tokenIdsStartingWithPrefix = prefixIndex
        exactTokenIdsByRawToken = exactIndex
    }

    static func shared(
        vocabSize: Int,
        vocabularyIdentifier: String,
        convertIdToToken: (Int) -> String?
    ) -> TokenHealingVocabularyIndex {
        let cacheKey = CacheKey(
            vocabularyIdentifier: vocabularyIdentifier,
            vocabSize: vocabSize
        )
        if let cached = cache.value(for: cacheKey) {
            return cached
        }

        let index = TokenHealingVocabularyIndex(
            vocabSize: vocabSize,
            convertIdToToken: convertIdToToken
        )
        cache.store(index, for: cacheKey)
        return index
    }

    /// Token IDs backed by an actual tokenizer entry and authorized for model
    /// selection. Output-head padding rows have no tokenizer entry and are
    /// excluded. Callers may additionally exclude proven non-generative tokens
    /// such as the tokenizer's exact padding token.
    func validGenerationTokenIds(
        actualVocabSize: Int,
        excluding excludedTokenIds: Set<Int> = []
    ) -> [Int] {
        let upperBound = min(max(0, actualVocabSize), vocabSize)
        return rawTokenUTF8ById.indices.compactMap { id in
            guard id < upperBound,
                  rawTokenUTF8ById[id] != nil,
                  !excludedTokenIds.contains(id) else {
                return nil
            }
            return id
        }
    }

    private func idsStarting(
        with rawPrefixUTF8: Data,
        actualVocabSize: Int
    ) -> [Int] {
        guard !rawPrefixUTF8.isEmpty else {
            return Array(0..<min(actualVocabSize, vocabSize))
        }

        if let ids = tokenIdsStartingWithPrefix[
            rawPrefixUTF8
        ] {
            return ids.filter { $0 < actualVocabSize }
        }

        return rawTokenUTF8ById.enumerated().compactMap { id, rawTokenUTF8 in
            guard id < actualVocabSize,
                  let rawTokenUTF8,
                  rawTokenUTF8.starts(
                      with: rawPrefixUTF8
                  )
            else {
                return nil
            }
            return id
        }
    }

    private func idsThatArePrefix(
        of rawTextUTF8: Data,
        actualVocabSize: Int
    ) -> [Int] {
        guard !rawTextUTF8.isEmpty else { return [] }
        guard let rawText = String(
            data: rawTextUTF8,
            encoding: .utf8
        ) else {
            return []
        }

        var ids = Set<Int>()
        let scalars = rawText.unicodeScalars
        var prefixEnd = scalars.startIndex
        while prefixEnd < scalars.endIndex {
            prefixEnd = scalars.index(after: prefixEnd)
            let prefixUTF8 = Data(
                rawText[..<prefixEnd].utf8
            )
            if let exactIds = exactTokenIdsByRawToken[
                prefixUTF8
            ] {
                for id in exactIds where id < actualVocabSize {
                    ids.insert(id)
                }
            }
        }
        return Array(ids)
    }

    func idsForHealingStep(
        targetRawPrefixUTF8: Data,
        generatedRawPrefixUTF8: Data,
        actualVocabSize: Int
    ) -> [Int] {
        guard !targetRawPrefixUTF8.isEmpty else {
            return Array(0..<min(actualVocabSize, vocabSize))
        }

        guard targetRawPrefixUTF8.starts(
            with: generatedRawPrefixUTF8
        ) else {
            return []
        }

        let remainingPrefixUTF8 = Data(
            targetRawPrefixUTF8.dropFirst(
                generatedRawPrefixUTF8.count
            )
        )
        guard !remainingPrefixUTF8.isEmpty else {
            return Array(0..<min(actualVocabSize, vocabSize))
        }

        let exactReplayIds = idsExactlyMatching(
            remainingPrefixUTF8,
            actualVocabSize: actualVocabSize
        )
        let completingIds = idsStarting(
            with: remainingPrefixUTF8,
            actualVocabSize: actualVocabSize
        )
        if !exactReplayIds.isEmpty {
            // `completingIds` includes the exact token and every token that
            // continues beyond it. Do not admit shorter replay pieces here:
            // they add hidden generation work without improving coverage when
            // the remaining prefix already has a one-token representation.
            return completingIds
        }

        return union(
            completingIds,
            idsThatArePrefix(
                of: remainingPrefixUTF8,
                actualVocabSize: actualVocabSize
            )
        )
    }

    private func idsExactlyMatching(
        _ rawTextUTF8: Data,
        actualVocabSize: Int
    ) -> [Int] {
        guard let ids =
            exactTokenIdsByRawToken[rawTextUTF8] else {
            return []
        }
        return ids.filter { $0 < actualVocabSize }
    }

    private func union(_ lhs: [Int], _ rhs: [Int]) -> [Int] {
        Array(Set(lhs).union(rhs))
    }
}
