import Foundation

enum ModelCacheMetadataRedactor {
    static let localModelType = "spelltype_local_lm"
    static let localTokenizerClass = "SpellTypeTokenizer"
    static let localArchitecture = "SpellTypeLocalLM"

    static func redactMetadata(in directory: URL) throws {
        try redactConfig(at: directory.appendingPathComponent("config.json"))
        try redactTokenizerConfig(at: directory.appendingPathComponent("tokenizer_config.json"))
    }

    private static func redactConfig(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let data = try Data(contentsOf: url)
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        let architectures = object["architectures"] as? [String]
        guard object["model_type"] as? String != localModelType ||
                architectures != [localArchitecture] else {
            return
        }

        object["model_type"] = localModelType
        object["architectures"] = [localArchitecture]

        try writeJSON(object, to: url)
    }

    private static func redactTokenizerConfig(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let data = try Data(contentsOf: url)
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        guard object["tokenizer_class"] as? String != localTokenizerClass ||
                object["auto_map"] != nil else {
            return
        }

        object["tokenizer_class"] = localTokenizerClass
        object["auto_map"] = nil

        try writeJSON(object, to: url)
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) throws {
        let redacted = try JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .prettyPrinted]
        )
        try redacted.write(to: url, options: [.atomic])
    }
}
