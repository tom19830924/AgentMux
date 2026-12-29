import Foundation

enum GatewayStore {
    private struct FileVersion: Decodable {
        let version: Int
    }

    static func load(_ file: String) throws -> GatewayFile {
        guard let data = try ProjectFile.readIfPresent(file) else {
            throw AgentMuxError(
                "Cannot find \(file)",
                hint: "Run `am init` in the project root to create it"
            )
        }

        let config: GatewayFile
        let decoder = JSONDecoder()
        do {
            let version = try decoder.decode(FileVersion.self, from: data).version
            guard version == GatewayFile.currentVersion else {
                throw AgentMuxError(
                    "\(file) uses unsupported version \(version)",
                    hint: "This version of am requires gateways.json version \(GatewayFile.currentVersion)"
                )
            }
            config = try decoder.decode(GatewayFile.self, from: data)
        } catch let error as AgentMuxError {
            throw error
        } catch {
            throw AgentMuxError(
                "\(file) is not valid",
                hint: readableDecodingError(error)
            )
        }

        var seen = Set<String>()
        for gateway in config.gateways {
            guard seen.insert(gateway.id).inserted else {
                throw AgentMuxError("\(file) has two gateways with the id \"\(gateway.id)\"")
            }
        }
        return config
    }

    private static func encode(_ config: GatewayFile) throws -> Data {
        let encoder = JSONEncoder()
        // Stable key order keeps diffs clean; unescaped slashes keep URLs readable.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(config) + Data("\n".utf8)
    }

    static func save(_ config: GatewayFile, to file: String) throws {
        try encode(config).write(to: URL(fileURLWithPath: file), options: .atomic)
    }

    /// Create the initial project without overwriting a config created concurrently.
    static func create(
        _ gateway: Gateway, in paths: ProjectPaths, pendingSecret: (name: String, value: String)?
    ) throws {
        try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
        try SecretStore.withUpdate(at: paths.secretsFile, pending: pendingSecret, createIfMissing: true) {
            let config = GatewayFile(gateways: [gateway])
            try ProjectFile.write(encode(config), to: paths.configFile, mode: 0o666, createOnly: true)
        }
    }

    /// Publish the gateway only after its secret is available. Preserve other
    /// gateways and refuse to replace a changed target.
    static func commit(
        _ gateway: Gateway, replacing previous: Gateway?, in paths: ProjectPaths,
        pendingSecret: (name: String, value: String)?, newSecretOnly: Bool = false
    ) throws {
        try SecretStore.withUpdate(
            at: paths.secretsFile, pending: pendingSecret, createIfMissing: false,
            newSecretOnly: newSecretOnly
        ) {
            var config = try load(paths.configFile)
            guard config.gateway(id: gateway.id) == previous else {
                throw AgentMuxError("Gateway \"\(gateway.id)\" changed during setup", hint: "Run the command again")
            }
            if newSecretOnly, let pendingSecret {
                let catalog = SecretCatalog(config: config, storedNames: [])
                if catalog.entries.contains(where: { $0.name == pendingSecret.name }) {
                    throw AgentMuxError("Key \"\(pendingSecret.name)\" is now in use", hint: "Run `am edit` again")
                }
            }
            if let index = config.gateways.firstIndex(where: { $0.id == gateway.id }) {
                config.gateways[index] = gateway
            } else {
                config.gateways.append(gateway)
            }
            try save(config, to: paths.configFile)
        }
    }

    private static func readableDecodingError(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return "\(error)" }
        switch decoding {
        case let .keyNotFound(key, context):
            return "Missing field \"\(key.stringValue)\" (at \(path(context)))"
        case let .typeMismatch(_, context), let .valueNotFound(_, context):
            return "\(context.debugDescription) (at \(path(context)))"
        case let .dataCorrupted(context):
            return context.debugDescription
        @unknown default:
            return "\(error)"
        }
    }

    private static func path(_ context: DecodingError.Context) -> String {
        let parts = context.codingPath.map(\.stringValue)
        return parts.isEmpty ? "the top level" : parts.joined(separator: ".")
    }
}
