import Foundation

/// Per-agent configuration inside a gateway.
///
/// The fields differ by agent because the two CLIs take their configuration
/// through different channels (see Sources/am/Agents/):
///   - `settings` is Claude Code only; it becomes the `env` block of the JSON
///     handed to `claude --settings`.
///   - `args` are extra command line arguments, used by Codex for `-c` overrides.
///   - `env` are environment variables for the launched process. Secrets belong
///     here rather than in `args`, which are visible in `ps aux`.
struct AgentConfig: Codable, Equatable {
    var settings: [String: String]?
    var args: [String]?
    var env: [String: String]?

    init(
        settings: [String: String]? = nil,
        args: [String]? = nil,
        env: [String: String]? = nil
    ) {
        self.settings = settings
        self.args = args
        self.env = env
    }
}

/// A configured connection carries its generated launch settings in memory.
/// Explicit advanced agent settings have no shared connection.
struct GatewayAgent: Equatable {
    let config: AgentConfig
    let connection: GatewayConnection?

    init(config: AgentConfig) {
        self.config = config
        connection = nil
    }

    init(connection: GatewayConnection, agent: Agent, gatewayID: String) throws {
        self.connection = connection
        config = try connection.agentConfig(for: agent, gatewayID: gatewayID)
    }
}

struct Gateway: Equatable {
    let id: String
    /// Optional: when absent the id is shown in the menu. `am add` asks for one
    /// name and uses it for both, so it normally stays absent.
    var label: String?
    let sharedConnection: GatewayConnection?
    private(set) var bindings: [String: GatewayAgent]

    init(id: String, label: String?, agents: [String: AgentConfig], sharedConnection: GatewayConnection? = nil) {
        self.id = id
        self.label = label
        self.sharedConnection = sharedConnection
        bindings = agents.mapValues(GatewayAgent.init(config:))
    }

    var agents: [String: AgentConfig] { bindings.mapValues(\.config) }

    mutating func setConnection(_ connection: GatewayConnection, for agent: Agent) throws {
        bindings[agent.id] = try GatewayAgent(connection: connection, agent: agent, gatewayID: id)
    }

    mutating func removeAgent(_ id: String) {
        bindings.removeValue(forKey: id)
    }

    var displayName: String { label ?? id }
}

struct GatewayFile: Equatable {
    var gateways: [Gateway]
    /// Show the chosen gateway in Claude Code's status line. Off unless asked
    /// for: a status line of our own replaces whatever the user already had,
    /// and costs the footer's keyboard hints, which is not a trade to make on
    /// someone's behalf.
    var statusLine: Bool?

    static let currentVersion = 2

    static func empty() -> GatewayFile {
        GatewayFile(gateways: [])
    }

    func gateway(id: String) -> Gateway? {
        gateways.first { $0.id == id }
    }

    /// Gateways that declare support for the given agent.
    func gateways(supporting agent: Agent) -> [Gateway] {
        gateways.filter { $0.agents[agent.id] != nil }
    }
}

enum GatewayStore {
    private struct FileVersion: Decodable {
        let version: Int
    }

    static func load(_ file: String) throws -> GatewayFile {
        guard let data = FileManager.default.contents(atPath: file) else {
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
                throw AgentMuxError("\(file) uses unsupported version \(version)",
                                    hint: "This version of am requires gateways.json version \(GatewayFile.currentVersion)")
            }
            config = try decoder.decode(GatewayFileV2.self, from: data).expanded()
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
        return try encoder.encode(GatewayFileV2(config)) + Data("\n".utf8)
    }

    static func save(_ config: GatewayFile, to file: String) throws {
        try encode(config).write(to: URL(fileURLWithPath: file), options: .atomic)
    }

    /// Publish the gateway only after its secret is available. On an existing
    /// project, preserve other gateways and refuse to replace a changed target.
    static func commit(
        _ gateway: Gateway, replacing previous: Gateway?, in paths: ProjectPaths, creatingProject: Bool,
        pendingSecret: (name: String, value: String)?
    ) throws {
        if creatingProject {
            try FileManager.default.createDirectory(
                atPath: paths.directory, withIntermediateDirectories: true
            )
        }
        try SecretStore.withUpdate(
            at: paths.secretsFile, pending: pendingSecret, createIfMissing: creatingProject
        ) {
            if creatingProject {
                let config = GatewayFile(gateways: [gateway])
                try ProjectFile.write(encode(config), to: paths.configFile, mode: 0o666, createOnly: true)
            } else {
                var config = try load(paths.configFile)
                guard config.gateway(id: gateway.id) == previous else {
                    throw AgentMuxError("Gateway \"\(gateway.id)\" changed during setup", hint: "Run `am add` again")
                }
                if let index = config.gateways.firstIndex(where: { $0.id == gateway.id }) {
                    config.gateways[index] = gateway
                } else {
                    config.gateways.append(gateway)
                }
                try save(config, to: paths.configFile)
            }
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
