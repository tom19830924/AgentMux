func keySetCommand(
    name requestedName: String?, paths suppliedPaths: ProjectPaths? = nil, prompter: Prompter? = nil
) throws -> Int32 {
    let paths = try suppliedPaths ?? ProjectPaths.require()
    if prompter == nil, !Terminal.isInteractive {
        throw AgentMuxError("am key set needs an interactive terminal", hint: "Run it in a terminal")
    }

    let config = try GatewayStore.load(paths.configFile)
    let secrets = try SecretStore.load(paths.secretsFile)
    let catalog = SecretCatalog(config: config, storedNames: Set(secrets.keys))
    guard !catalog.entries.isEmpty else {
        throw AgentMuxError("No keys are available", hint: "Run `am add` to set up a gateway with a key")
    }

    let ui = prompter ?? TerminalPrompter()
    ui.intro("Update an API key")
    let name = try requestedName ?? ui.select("Which key?", catalog.entries.map { entry in
        Choice(value: entry.name, label: entry.name, hint: entry.isStored ? nil : "Missing value")
    })
    guard let entry = catalog.entries.first(where: { $0.name == name }) else {
        throw AgentMuxError("No key named \"\(name)\"", hint: "Run `am key set` to choose an available key")
    }

    if entry.usages.isEmpty {
        ui.note("No gateways use this key\n")
    } else {
        let usages = entry.usages.sorted { ($0.gatewayID, $0.agentID) < ($1.gatewayID, $1.agentID) }
            .map { "  \($0.gatewayID) / \($0.agentID)" }
        ui.note((["Gateways using this key:"] + usages).joined(separator: "\n") + "\n")
    }

    let value = try ui.password("Paste the new value for \(name)")
    let confirmed = try ui.select("Update key \"\(name)\"?", [
        Choice(value: false, label: "Cancel"),
        Choice(value: true, label: "Update key"),
    ])
    guard confirmed else { throw CancelledError() }

    // Recheck the selected key and its usage after the interactive confirmation.
    let latestConfig = try GatewayStore.load(paths.configFile)
    let latestSecrets = try SecretStore.load(paths.secretsFile)
    let latestCatalog = SecretCatalog(config: latestConfig, storedNames: Set(latestSecrets.keys))
    guard latestSecrets[name] == secrets[name],
          latestCatalog.entries.first(where: { $0.name == name })?.usages == entry.usages else {
        throw AgentMuxError("Key \"\(name)\" or its usage changed during confirmation", hint: "Run `am key set` again")
    }

    try SecretStore.write(name: name, value: value, to: paths.secretsFile)
    ui.outro("\(ansi.green("Updated")) \(name)")
    return 0
}
