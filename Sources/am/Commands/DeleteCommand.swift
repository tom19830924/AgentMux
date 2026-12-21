private let allAgentsSentinel = "\u{0}all-agents"

func deleteCommand(paths suppliedPaths: ProjectPaths? = nil, prompter: Prompter? = nil) throws -> Int32 {
    let paths = try suppliedPaths ?? ProjectPaths.require()
    if prompter == nil, !Terminal.isInteractive {
        throw AgentMuxError("am delete needs an interactive terminal", hint: "Run it in a terminal")
    }

    let config = try GatewayStore.load(paths.configFile)
    guard !config.gateways.isEmpty else {
        throw AgentMuxError("No gateways are set up", hint: "Run `am add` to create one")
    }
    let ui = prompter ?? TerminalPrompter()
    ui.intro("Delete a gateway")

    let id = try ui.select("Which gateway?", config.gateways.map(gatewayChoice))
    guard let gateway = config.gateway(id: id) else {
        throw AgentMuxError("No gateway named \"\(id)\"")
    }
    var agent = allAgentsSentinel
    if !gateway.agents.isEmpty {
        var choices = gateway.agents.keys.sorted().map { id in
            Choice(value: id, label: Agent(rawValue: id)?.displayName ?? id)
        }
        choices.append(Choice(value: allAgentsSentinel, label: "All agents (delete gateway)"))
        agent = try ui.select("Which agent?", choices)
    }
    guard agent == allAgentsSentinel || gateway.agents[agent] != nil else {
        throw AgentMuxError("No agent named \"\(agent)\" in gateway \"\(id)\"")
    }
    let deleteGateway = agent == allAgentsSentinel || gateway.agents.count == 1
    let message = deleteGateway ? "Delete gateway \"\(id)\"?" : "Remove \(agent) from \"\(id)\"?"
    let answer = try ui.select(message, [
        Choice(value: "cancel", label: "Cancel"),
        Choice(value: "delete", label: deleteGateway ? "Delete gateway" : "Remove agent", hint: "Keep all stored keys"),
    ])
    guard answer == "delete" else { throw CancelledError() }

    // Reload after confirmation so changes to other gateways survive. A changed
    // target must be chosen again before it can be deleted.
    var latest = try GatewayStore.load(paths.configFile)
    guard let index = latest.gateways.firstIndex(where: { $0.id == id }), latest.gateways[index] == gateway else {
        throw AgentMuxError("Gateway \"\(id)\" changed during confirmation", hint: "Run `am delete` again")
    }
    if deleteGateway {
        latest.gateways.remove(at: index)
    } else {
        latest.gateways[index].removeAgent(agent)
    }
    try GatewayStore.save(latest, to: paths.configFile)
    ui.outro("\(ansi.green("Deleted")) \(id)" + (deleteGateway ? "" : " / \(agent)"))
    return 0
}
