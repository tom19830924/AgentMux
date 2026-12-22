func editCommand(paths suppliedPaths: ProjectPaths? = nil, prompter: Prompter? = nil) throws -> Int32 {
    let paths = try suppliedPaths ?? ProjectPaths.require()
    if prompter == nil, !Terminal.isInteractive {
        throw AgentMuxError("am edit needs an interactive terminal", hint: "Run it in a terminal")
    }

    let config = try GatewayStore.load(paths.configFile)
    let editable = config.gateways.filter {
        Agent.officialAgent(forGatewayID: $0.id) == nil && $0.sharedConnection != nil
    }
    guard !editable.isEmpty else {
        throw AgentMuxError("No third-party gateways with shared settings to edit",
                            hint: "Run `am add` to create one")
    }
    let catalog = try SecretCatalog(config: config, secretsFile: paths.secretsFile)
    let ui = prompter ?? TerminalPrompter()
    ui.intro("Edit a gateway")
    let id = try ui.select("Which gateway?", editable.map { gatewayChoice($0, value: $0.id) })
    guard let previous = editable.first(where: { $0.id == id }), let shared = previous.sharedConnection else {
        throw AgentMuxError("No editable gateway named \"\(id)\"")
    }

    let baseURL = try ui.text("Base URL", placeholder: shared.baseURL, defaultValue: shared.baseURL,
                              validate: GatewayInputValidation.baseURL)
    let secret = try chooseSecret(gatewayID: id, catalog: catalog, ui: ui,
                                   initial: shared.secretName.map(SecretMenuOption.reuse) ?? .noKey, newNameOnly: true)
    let connection = GatewayConnection(baseURL: baseURL, secretName: secret.name)
    guard connection != shared else {
        ui.outro("No changes")
        return 0
    }

    var edited = previous
    try edited.updateSharedConnection(connection)
    let affected = previous.bindings.filter { $0.value.inheritsSharedConnection }.keys.sorted()
    let individual = previous.bindings.keys.filter { !affected.contains($0) }.sorted()
    ui.note("Base URL: \(shared.baseURL ?? "") → \(baseURL)\n"
            + "Key: \(shared.secretName ?? "No key") → \(secret.name ?? "No key")\n"
            + "Agents using shared settings: \(affected.isEmpty ? "None" : affected.joined(separator: ", "))\n")
    if !individual.isEmpty {
        ui.note("Individual agent settings kept: \(individual.joined(separator: ", "))\n")
    }
    let confirmed = try ui.select("Save changes to \"\(id)\"?", [
        Choice(value: false, label: "Cancel"),
        Choice(value: true, label: "Save changes"),
    ])
    guard confirmed else { throw CancelledError() }

    try GatewayStore.commit(edited, replacing: previous, in: paths, pendingSecret: secret.pending, newSecretOnly: true)
    ui.outro("\(ansi.green("Updated")) \(id)")
    return 0
}
