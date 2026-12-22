import Darwin
import Foundation

/// One reference in a template, with its range in the original string.
struct SecretReference {
    private static let marker = "${secret:"

    let name: String
    let range: Range<String.Index>

    static func template(for name: String) -> String {
        marker + name + "}"
    }

    /// Also matches unfinished references, which must be refused in argv.
    static func containsMarker(in raw: String) -> Bool {
        raw.contains(marker)
    }

    /// Find the next reference without looking up its value.
    static func first(in raw: Substring) throws -> SecretReference? {
        guard let opening = raw.range(of: marker) else { return nil }
        guard let closing = raw[opening.upperBound...].firstIndex(of: "}") else {
            throw AgentMuxError("A ${secret:...} reference in the config is never closed")
        }
        return SecretReference(
            name: String(raw[opening.upperBound..<closing]),
            range: opening.lowerBound..<raw.index(after: closing)
        )
    }
}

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

/// Names referenced by `${secret:...}` inside a template, without resolving them.
func secretReferences(in raw: String) -> [String] {
    var names: [String] = []
    var rest = Substring(raw)
    // Retain the complete references even if a later one is unfinished.
    while let reference = try? SecretReference.first(in: rest) {
        names.append(reference.name)
        rest = rest[reference.range.upperBound...]
    }
    return names
}

/// The name in a value that is exactly one secret reference, e.g. `${secret:key}`.
func wholeSecretReference(_ raw: String) -> String? {
    guard let reference = try? SecretReference.first(in: raw[...]),
          reference.range == raw.startIndex..<raw.endIndex,
          !reference.name.isEmpty, !reference.name.contains("{")
    else { return nil }
    return reference.name
}

enum SecretStore {
    static func load(_ file: String) throws -> [String: String] {
        guard let data = try ProjectFile.readIfPresent(file) else { return [:] }
        return try decode(data, file: file)
    }

    private static func decode(_ data: Data, file: String) throws -> [String: String] {
        do {
            return try JSONDecoder().decode([String: String].self, from: data)
        } catch {
            throw AgentMuxError(
                "Cannot read \(file)",
                hint: "It has to be a JSON object, for example { \"my-gateway_key\": \"sk-...\" }"
            )
        }
    }

    /// Writes one named secret, keeping the file at 0600.
    static func write(name: String, value: String, to file: String) throws {
        try withUpdate(at: file, pending: (name, value), createIfMissing: true) {}
    }

    /// Keep the original bytes in memory until the gateway is on disk. Each
    /// rename is atomic; recovery across both files requires a caught error.
    static func withUpdate(
        at file: String, pending: (name: String, value: String)?, createIfMissing: Bool,
        newSecretOnly: Bool = false,
        commit: () throws -> Void
    ) throws {
        guard pending != nil || createIfMissing else { return try commit() }
        let original = try ProjectFile.readIfPresent(file)
        var secrets = try original.map { try decode($0, file: file) } ?? [:]
        if let pending {
            if newSecretOnly, secrets[pending.name] != nil {
                throw AgentMuxError("Key \"\(pending.name)\" already exists", hint: "Run `am edit` again")
            }
            secrets[pending.name] = pending.value
        } else if original != nil {
            return try commit()
        }

        let updated = try encode(secrets)
        try ProjectFile.write(updated, to: file, mode: 0o600, createOnly: original == nil)
        do {
            try commit()
        } catch {
            try restore(original, replacing: updated, at: file)
            throw error
        }
    }

    private static func restore(_ original: Data?, replacing updated: Data, at file: String) throws {
        // Another writer may have changed the file since we published it.
        guard let current = try? ProjectFile.readIfPresent(file), current == updated else {
            throw AgentMuxError(
                "Could not save gateways.json. Left \(file) untouched during recovery.",
                hint: "The secrets file changed or could not be read. Check both files before retrying."
            )
        }
        let failure = AgentMuxError(
            "Could not save gateways.json or restore \(file)",
            hint: "Check both files before retrying."
        )
        if let original {
            do {
                try ProjectFile.write(original, to: file, mode: 0o600, createOnly: false)
            } catch {
                throw failure
            }
        } else if unlink(file) != 0 {
            throw failure
        }
    }

    static func save(_ secrets: [String: String], to file: String) throws {
        try ProjectFile.write(encode(secrets), to: file, mode: 0o600, createOnly: false)
    }

    private static func encode(_ secrets: [String: String]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(secrets) + Data("\n".utf8)
    }
}
