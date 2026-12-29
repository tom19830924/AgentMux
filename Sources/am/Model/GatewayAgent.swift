import Foundation

/// A configured connection carries its generated launch settings in memory.
/// Explicit advanced agent settings have no shared connection.
struct GatewayAgent: Equatable {
    let config: AgentConfig
    let connection: GatewayConnection?
    /// Explicit overrides stay independent even when their values match the default.
    let inheritsSharedConnection: Bool

    init(config: AgentConfig) {
        self.config = config
        connection = nil
        inheritsSharedConnection = false
    }

    init(connection: GatewayConnection, agent: Agent, gatewayID: String, inheritsSharedConnection: Bool) throws {
        self.connection = connection
        self.inheritsSharedConnection = inheritsSharedConnection
        config = try connection.agentConfig(for: agent, gatewayID: gatewayID)
    }
}
