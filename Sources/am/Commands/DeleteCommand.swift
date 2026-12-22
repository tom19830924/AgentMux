enum DeleteAgentOption: Equatable {
    case agent(String)
    case all
}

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

    let id = try ui.select("Which gateway?", config.gateways.map { gatewayChoice($0, value: $0.id) })
    guard let gateway = config.gateway(id: id) else {
        throw AgentMuxError("No gateway named \"\(id)\"")
    }
    let selection: DeleteAgentOption
    if gateway.agents.isEmpty {
        selection = .all
    } else {
        var choices: [Choice<DeleteAgentOption>] = gateway.agents.keys.sorted().map { id in
            Choice(value: .agent(id), label: Agent(rawValue: id)?.displayName ?? id)
        }
        choices.append(Choice(value: .all, label: "All agents (delete gateway)"))
        selection = try ui.select("Which agent?", choices)
    }
    let agentToRemove: String?
    switch selection {
    case .all:
        agentToRemove = nil
    case .agent(let agentID):
        guard gateway.agents[agentID] != nil else {
            throw AgentMuxError("No agent named \"\(agentID)\" in gateway \"\(id)\"")
        }
        agentToRemove = gateway.agents.count == 1 ? nil : agentID
    }
    let message = agentToRemove.map { "Remove \($0) from \"\(id)\"?" } ?? "Delete gateway \"\(id)\"?"
    let answer = try ui.select(message, [
        Choice(value: false, label: "Cancel"),
        Choice(value: true, label: agentToRemove == nil ? "Delete gateway" : "Remove agent", hint: "Keep all stored keys"),
    ])
    guard answer else { throw CancelledError() }

    // Reload after confirmation so changes to other gateways survive. A changed
    // target must be chosen again before it can be deleted.
    var latest = try GatewayStore.load(paths.configFile)
    guard let index = latest.gateways.firstIndex(where: { $0.id == id }), latest.gateways[index] == gateway else {
        throw AgentMuxError("Gateway \"\(id)\" changed during confirmation", hint: "Run `am delete` again")
    }
    if let agentToRemove {
        latest.gateways[index].removeAgent(agentToRemove)
    } else {
        latest.gateways.remove(at: index)
    }
    try GatewayStore.save(latest, to: paths.configFile)
    ui.outro("\(ansi.green("Deleted")) \(id)" + (agentToRemove.map { " / \($0)" } ?? ""))
    return 0
}
