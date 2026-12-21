import Foundation

/// The connection a user configures, independent of any agent's launch syntax.
struct GatewayConnection: Codable, Equatable {
    let baseURL: String?
    let secretName: String?

    func validate(gatewayID: String) throws {
        if Agent.officialAgent(forGatewayID: gatewayID) != nil {
            guard baseURL == nil else {
                throw AgentMuxError("Official gateway \"\(gatewayID)\" cannot set a baseURL")
            }
            guard secretName == nil else {
                throw AgentMuxError("Official gateway \"\(gatewayID)\" cannot set a secretName")
            }
        } else {
            guard let baseURL, let url = URL(string: baseURL), url.scheme != nil, url.host != nil else {
                throw AgentMuxError("Gateway \"\(gatewayID)\" needs a valid baseURL")
            }
        }
        if let secretName, wholeSecretReference(SecretReference.template(for: secretName)) != secretName {
            throw AgentMuxError("Gateway \"\(gatewayID)\" has an invalid secretName")
        }
    }

    func agentConfig(for agent: Agent, gatewayID: String) throws -> AgentConfig {
        try validate(gatewayID: gatewayID)
        let officialAgent = Agent.officialAgent(forGatewayID: gatewayID)
        if let officialAgent, officialAgent != agent {
            throw AgentMuxError("Official gateway \"\(gatewayID)\" only supports \(officialAgent.displayName)")
        }
        let mode: GatewayMode = officialAgent == nil ? .custom : .official
        return buildAgentConfig(WizardAnswers(agent: agent, mode: mode, name: gatewayID,
                                               baseURL: baseURL, secretName: secretName))
    }
}

/// The v2 disk format shares a connection by default. A different connection
/// replaces the default for one agent. Explicit advanced settings can be
/// supplied directly in agentConfigs.
struct GatewayRecordV2: Codable {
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

        var connections: [String: GatewayConnection] = [:]
        var raw: [String: AgentConfig] = [:]
        for (agentID, binding) in gateway.bindings {
            if let connection = binding.connection {
                connections[agentID] = connection
            } else {
                raw[agentID] = binding.config
            }
        }
        let shared = gateway.sharedConnection
        baseURL = shared?.baseURL
        secretName = shared?.secretName
        let overrides = connections.filter { $0.value != shared }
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
        try shared?.validate(gatewayID: id)
        var gateway = Gateway(id: id, label: label, agents: raw, sharedConnection: shared)
        for agentID in agents where raw[agentID] == nil {
            let agent = try Agent.named(agentID)
            guard let connection = overrides[agentID] ?? shared else {
                throw AgentMuxError("Gateway \"\(id)\" has no connection for \(agentID)", hint: "Set baseURL or an agent override")
            }
            try gateway.setConnection(connection, for: agent)
        }
        return gateway
    }
}

struct GatewayFileV2: Codable {
    let version: Int
    let gateways: [GatewayRecordV2]
    let statusLine: Bool?

    init(_ config: GatewayFile) {
        version = GatewayFile.currentVersion
        gateways = config.gateways.map(GatewayRecordV2.init)
        statusLine = config.statusLine
    }

    func expanded() throws -> GatewayFile {
        GatewayFile(gateways: try gateways.map { try $0.expanded() }, statusLine: statusLine)
    }
}
