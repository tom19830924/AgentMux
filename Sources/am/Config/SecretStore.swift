import Darwin
import Foundation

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

    /// Removes one named secret, keeping the file at 0600.
    static func remove(name: String, from file: String) throws {
        guard let original = try ProjectFile.readIfPresent(file) else { return }
        var secrets = try decode(original, file: file)
        guard secrets.removeValue(forKey: name) != nil else { return }
        try ProjectFile.write(encode(secrets), to: file, mode: 0o600, createOnly: false)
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
