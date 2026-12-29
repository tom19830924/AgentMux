struct RunOptions {
    var gateway: String?
    /// Print what would be injected instead of starting the agent.
    var dryRun = false
    var passthrough: [String] = []
}

/// Picks a gateway and hands the process over to the agent.
func runCommand(agentId: String, options: RunOptions, prompter: Prompter) throws -> Int32 {
    let agent = try Agent.named(agentId)
    let paths = try ProjectPaths.require()
    let config = try GatewayStore.load(paths.configFile)

    guard !config.gateways.isEmpty else {
        throw AgentMuxError("No gateways are set up", hint: "Run `am add` to create one")
    }

    let picker = GatewayPicker(config: config, agent: agent)
    guard !picker.candidates.isEmpty else {
        throw AgentMuxError(
            "No gateway in \(paths.configFile) supports \(agent.id)",
            hint: "Run `am add` to add \(agent.id) to one of them"
        )
    }

    let gateway = try chooseGateway(
        picker: picker, options: options, paths: paths, prompter: prompter
    )

    let plan = try LaunchPlan(agent: agent, gateway: gateway, paths: paths, passthroughArguments: options.passthrough)

    if options.dryRun {
        printDryRun(plan)
        return 0
    }

    LaunchStateStore.remember(gateway: gateway.id, for: agent, in: paths.stateFile)
    try plan.execute()
}

private func chooseGateway(
    picker: GatewayPicker, options: RunOptions, paths: ProjectPaths, prompter: Prompter
) throws -> Gateway {
    if let requested = options.gateway {
        return try picker.gateway(id: requested)
    }

    let agent = picker.agent
    guard Terminal.isInteractive else {
        throw AgentMuxError(
            "No terminal here, so there is no menu to show",
            hint: "Name the gateway with -g, for example: am -g \(picker.candidates[0].id) \(agent.id)"
        )
    }

    let last = LaunchStateStore.load(paths.stateFile).lastGateway?[agent.id]
    return try picker.select("Choose a gateway for \(agent.displayName)", initial: last, ui: prompter)
}
