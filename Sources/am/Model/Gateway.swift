import Foundation

struct Gateway: Equatable {
    let id: String
    /// Optional: when absent the id is shown in the menu. `am add` asks for one
    /// name and uses it for both, so it normally stays absent.
    var label: String?
    private(set) var sharedConnection: GatewayConnection?
    private(set) var bindings: [String: GatewayAgent]

    init(id: String, label: String?, agents: [String: AgentConfig], sharedConnection: GatewayConnection? = nil) {
        self.id = id
        self.label = label
        self.sharedConnection = sharedConnection
        bindings = agents.mapValues(GatewayAgent.init(config:))
    }

    var agents: [String: AgentConfig] { bindings.mapValues(\.config) }

    mutating func setConnection(
        _ connection: GatewayConnection, for agent: Agent, inheritsSharedConnection: Bool? = nil
    ) throws {
        bindings[agent.id] = try GatewayAgent(
            connection: connection, agent: agent, gatewayID: id,
            inheritsSharedConnection: inheritsSharedConnection ?? (connection == sharedConnection)
        )
    }

    mutating func updateSharedConnection(_ connection: GatewayConnection) throws {
        _ = try connection.validatedLogin(gatewayID: id)
        var updated = bindings
        for (agentID, binding) in bindings where binding.inheritsSharedConnection {
            updated[agentID] = try GatewayAgent(
                connection: connection, agent: Agent.named(agentID), gatewayID: id, inheritsSharedConnection: true
            )
        }
        sharedConnection = connection
        bindings = updated
    }

    mutating func removeAgent(_ id: String) {
        bindings.removeValue(forKey: id)
    }

    var displayName: String { label ?? id }
}
