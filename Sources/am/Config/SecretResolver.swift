import Foundation

/// Expands `${secret:NAME}` references and remembers every secret value it
/// handed out, so the caller can mask them before printing anything and refuse
/// to put them on a command line.
final class SecretResolver {
    private let secrets: [String: String]
    private let secretsFile: String
    /// secret value -> secret name
    private(set) var disclosed: [String: String] = [:]

    init(secrets: [String: String], secretsFile: String) {
        self.secrets = secrets
        self.secretsFile = secretsFile
    }

    convenience init(file: String) throws {
        self.init(secrets: try SecretStore.load(file), secretsFile: file)
    }

    func has(_ name: String) -> Bool { secrets[name] != nil }

    func resolve(_ raw: String) throws -> String {
        var result = ""
        var rest = Substring(raw)

        while let reference = try SecretReference.first(in: rest) {
            result += rest[..<reference.range.lowerBound]
            result += try value(of: reference.name)
            rest = rest[reference.range.upperBound...]
        }

        return result + rest
    }

    func resolve(_ raw: [String: String]?) throws -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in raw ?? [:] { out[key] = try resolve(value) }
        return out
    }

    func value(of name: String) throws -> String {
        guard let value = secrets[name] else {
            throw AgentMuxError(
                "No secret named \"\(name)\"",
                hint: "Add \"\(name)\": \"<key>\" to \(secretsFile)"
            )
        }
        if !value.isEmpty { disclosed[value] = name }
        return value
    }

    func containsSecret(_ text: String) -> Bool {
        disclosed.keys.contains { text.contains($0) }
    }

    /// Replaces every disclosed secret with `sk-...last4 (secret:name)`.
    func mask(_ text: String) -> String {
        var out = text
        for (value, name) in disclosed {
            out = out.replacingOccurrences(of: value, with: "\(Self.mask(value: value)) (secret:\(name))")
        }
        return out
    }

    static func mask(value: String) -> String {
        guard value.count > 8 else { return "***" }
        return "\(value.prefix(3))...\(value.suffix(4))"
    }
}
