import Foundation

struct GatewayFile: Codable, Equatable {
    var gateways: [Gateway]

    static let currentVersion = 2

    init(gateways: [Gateway]) {
        self.gateways = gateways
    }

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

    private enum CodingKeys: String, CodingKey {
        case version
        case gateways
    }

    /// On-disk record for a single gateway in `gateways.json`.
    /// Shares a connection by default, with optional per-agent connection
    /// overrides or explicit advanced `AgentConfig` entries.
    private struct Record: Codable {
        let id: String
        let label: String?
        let baseURL: String?
        let secretName: String?
        let agents: [String]
        let agentOverrides: [String: GatewayConnection]?
        let agentConfigs: [String: AgentConfig]?

        init(_ gateway: Gateway) {
            id = gateway.id
            label = gateway.label
            agents = gateway.bindings.keys.sorted()

            var overrides: [String: GatewayConnection] = [:]
            var raw: [String: AgentConfig] = [:]
            for (agentID, binding) in gateway.bindings {
                if let connection = binding.connection {
                    if !binding.inheritsSharedConnection { overrides[agentID] = connection }
                } else {
                    raw[agentID] = binding.config
                }
            }
            let shared = gateway.sharedConnection
            baseURL = shared?.baseURL
            secretName = shared?.secretName
            agentOverrides = overrides.isEmpty ? nil : overrides
            agentConfigs = raw.isEmpty ? nil : raw
        }

        func expanded() throws -> Gateway {
            let ids = Set(agents)
            guard ids.count == agents.count else {
                throw AgentMuxError("Gateway \"\(id)\" lists an agent more than once")
            }
            if let agent = Agent.officialAgent(forGatewayID: id) {
                guard agents == [agent.id] else {
                    throw AgentMuxError("Official gateway \"\(id)\" only supports \(agent.displayName)")
                }
                guard agentOverrides == nil, agentConfigs == nil else {
                    throw AgentMuxError("Official gateway \"\(id)\" cannot set agentOverrides or agentConfigs")
                }
                let connection = GatewayConnection(baseURL: baseURL, secretName: secretName)
                var gateway = Gateway(id: id, label: label, agents: [:], sharedConnection: connection)
                try gateway.setConnection(connection, for: agent)
                return gateway
            }
            let overrides = agentOverrides ?? [:]
            let raw = agentConfigs ?? [:]
            guard Set(overrides.keys).union(raw.keys).isSubset(of: ids),
                  Set(overrides.keys).isDisjoint(with: raw.keys) else {
                throw AgentMuxError("Gateway \"\(id)\" has conflicting or unlisted agent overrides")
            }
            let shared = baseURL == nil && secretName == nil
                ? nil : GatewayConnection(baseURL: baseURL, secretName: secretName)
            _ = try shared?.validatedLogin(gatewayID: id)
            var gateway = Gateway(id: id, label: label, agents: raw, sharedConnection: shared)
            for agentID in agents where raw[agentID] == nil {
                let agent = try Agent.named(agentID)
                guard let connection = overrides[agentID] ?? shared else {
                    throw AgentMuxError("Gateway \"\(id)\" has no connection for \(agentID)", hint: "Set baseURL or an agent override")
                }
                try gateway.setConnection(connection, for: agent, inheritsSharedConnection: overrides[agentID] == nil)
            }
            return gateway
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw AgentMuxError(
                "Unsupported gateways.json version \(version)",
                hint: "This version of am requires gateways.json version \(Self.currentVersion)"
            )
        }
        let records = try container.decode([Record].self, forKey: .gateways)
        gateways = try records.map { try $0.expanded() }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(gateways.map(Record.init), forKey: .gateways)
    }
}
