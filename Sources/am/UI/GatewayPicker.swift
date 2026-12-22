/// The gateways available to an agent, shared by the launch and editor menus.
struct GatewayPicker {
    let agent: Agent
    let candidates: [Gateway]
    private let config: GatewayFile

    init(config: GatewayFile, agent: Agent) {
        self.config = config
        self.agent = agent
        candidates = config.gateways(supporting: agent)
    }

    func gateway(id: String) throws -> Gateway {
        guard let gateway = config.gateway(id: id) else {
            throw AgentMuxError(
                "No gateway named \"\(id)\"",
                hint: "Available: \(config.gateways.map(\.id).joined(separator: ", "))"
            )
        }
        guard gateway.bindings[agent.id] != nil else {
            throw AgentMuxError(
                "Gateway \"\(id)\" has no \(agent.id) set up",
                hint: "Available: \(candidates.map(\.id).joined(separator: ", "))"
            )
        }
        return gateway
    }

    /// The caller determines the default and any command-specific hint.
    func select(
        _ message: String, initial: String?, ui: Prompter,
        hint: (Gateway) -> String? = { _ in nil }
    ) throws -> Gateway {
        let id = try ui.select(message, candidates.map {
            Choice(value: $0.id, label: $0.displayName, hint: hint($0))
        }, initial: initial)
        return try gateway(id: id)
    }
}
