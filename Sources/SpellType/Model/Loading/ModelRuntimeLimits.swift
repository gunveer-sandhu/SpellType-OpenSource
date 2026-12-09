import Foundation
import MLXLLM
import MLXLMCommon

/// Capacity facts decoded from the exact, validated local-model
/// configuration that ModelRuntime loads.
struct ModelRuntimeLimits: Equatable, Sendable {
    let maximumContextTokenCount: Int
    let maximumPromptUTF8ByteCount: Int

    func canFit(
        promptTokenCount: Int,
        reservedGenerationTokenCount: Int
    ) -> Bool {
        guard promptTokenCount >= 0,
              reservedGenerationTokenCount >= 0,
              promptTokenCount <=
                maximumContextTokenCount else {
            return false
        }
        return reservedGenerationTokenCount <=
            maximumContextTokenCount -
                promptTokenCount
    }

    static func load(
        from modelDirectory: URL,
        modelContext: ModelContext,
        vocabularyIdentifier: String
    ) throws -> Self {
        let configurationURL = modelDirectory
            .appendingPathComponent("config.json", isDirectory: false)
        let data = try Data(
            contentsOf: configurationURL,
            options: [.mappedIfSafe]
        )
        let configuration = try JSONDecoder().decode(
            Configuration.self,
            from: data
        )
        guard configuration.maximumContextTokenCount > 1 else {
            throw ValidationError.invalidMaximumContextTokenCount(
                configuration.maximumContextTokenCount
            )
        }
        guard let model = modelContext.model as? Olmo2Model,
              model.vocabularySize > 0 else {
            throw ValidationError.invalidOLMoVocabulary
        }
        let vocabularyIndex =
            TokenHealingVocabularyIndex.shared(
                vocabSize: model.vocabularySize,
                vocabularyIdentifier:
                    vocabularyIdentifier,
                convertIdToToken: {
                    modelContext.tokenizer
                        .convertIdToToken($0)
                }
            )
        // The pinned OLMo tokenizer is byte-level BPE: each source byte maps
        // to one raw-token scalar. The raw spelling's UTF-8 size is equal to
        // or larger than that source-byte coverage, so this is a conservative
        // pre-tokenization bound without reading or classifying prompt
        // contents.
        let maximumRawTokenByteCount =
            vocabularyIndex
                .maximumRawTokenUTF8ByteCount
        guard maximumRawTokenByteCount > 0 else {
            throw ValidationError.emptyTokenizerVocabulary
        }
        let (maximumPromptUTF8ByteCount, overflow) =
            configuration.maximumContextTokenCount
                .multipliedReportingOverflow(
                    by: maximumRawTokenByteCount
                )
        guard !overflow,
              maximumPromptUTF8ByteCount > 0 else {
            throw ValidationError.invalidTokenizerCapacity
        }
        return Self(
            maximumContextTokenCount:
                configuration.maximumContextTokenCount,
            maximumPromptUTF8ByteCount:
                maximumPromptUTF8ByteCount
        )
    }

    private struct Configuration: Decodable {
        let maximumContextTokenCount: Int

        private enum CodingKeys: String, CodingKey {
            case maximumContextTokenCount =
                "max_position_embeddings"
        }
    }

    private enum ValidationError: LocalizedError {
        case invalidMaximumContextTokenCount(Int)
        case invalidOLMoVocabulary
        case emptyTokenizerVocabulary
        case invalidTokenizerCapacity

        var errorDescription: String? {
            switch self {
            case .invalidMaximumContextTokenCount(let count):
                return "The local model declares an invalid context capacity (\(count))."
            case .invalidOLMoVocabulary:
                return "The loaded local model does not expose the expected OLMo vocabulary."
            case .emptyTokenizerVocabulary:
                return "The loaded local tokenizer has no model-backed vocabulary."
            case .invalidTokenizerCapacity:
                return "The local tokenizer capacity could not be represented safely."
            }
        }
    }
}
