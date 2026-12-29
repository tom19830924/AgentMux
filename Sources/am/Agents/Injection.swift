import Foundation

/// What a gateway contributes to a launch.
struct Injection: Equatable {
    var configuredArguments: [String] = []
    var inlineSettings: String?
    var env: [String: String] = [:]

    var args: [String] {
        (inlineSettings.map { ["--settings", $0] } ?? []) + configuredArguments
    }

    /// Serializes a non-empty JSON settings dictionary for inline `--settings`.
    static func encodeSettings(_ object: [String: Any]) throws -> String? {
        guard !object.isEmpty else { return nil }
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        return String(decoding: data, as: UTF8.self)
    }
}
