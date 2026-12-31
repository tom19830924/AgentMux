func keyRemoveCommand(
    name requestedName: String?, paths suppliedPaths: ProjectPaths? = nil, prompter: Prompter? = nil
) throws -> Int32 {
    let paths = try suppliedPaths ?? ProjectPaths.require()
    if prompter == nil, !Terminal.isInteractive {
        throw AgentMuxError("am key rm needs an interactive terminal", hint: "Run it in a terminal")
    }

    let config = try GatewayStore.load(paths.configFile)
    let secrets = try SecretStore.load(paths.secretsFile)
    let catalog = SecretCatalog(config: config, storedNames: Set(secrets.keys))
    let storedEntries = catalog.entries.filter(\.isStored)
    guard !storedEntries.isEmpty else {
        throw AgentMuxError("No stored keys to remove", hint: "Run `am key ls` to check key status")
    }

    let ui = prompter ?? TerminalPrompter()
    let entry: SecretCatalog.Entry
    if let requestedName {
        guard let matched = catalog.entries.first(where: { $0.name == requestedName }) else {
            throw AgentMuxError(
                "No stored key named \"\(requestedName)\"",
                hint: "Run `am key ls` to see stored keys"
            )
        }
        guard matched.isStored else {
            throw AgentMuxError(
                "Key \"\(requestedName)\" is not stored in secrets.json",
                hint: "Run `am key ls` to see stored keys"
            )
        }
        guard !matched.isReferenced else {
            throw AgentMuxError(
                "Key \"\(requestedName)\" is still in use",
                hint: "Used by: \(matched.usageSummary). Update or delete those gateways with `am edit` or `am delete` first."
            )
        }
        ui.intro("Remove an API key")
        entry = matched
    } else {
        let removable = storedEntries.filter { !$0.isReferenced }
        guard !removable.isEmpty else {
            throw AgentMuxError(
                "All stored keys are currently in use",
                hint: "Run `am key ls` to see which gateways use them, or update them with `am edit` or `am delete` first."
            )
        }
        ui.intro("Remove an API key")
        let selectedName = try ui.select("Which key?", removable.map { candidate in
            Choice(value: candidate.name, label: candidate.name, hint: "Unused")
        })
        guard let matched = removable.first(where: { $0.name == selectedName }) else {
            throw AgentMuxError("No stored key named \"\(selectedName)\"")
        }
        entry = matched
    }

    let confirmed = try ui.select("Remove key \"\(entry.name)\"?", [
        Choice(value: false, label: "Cancel"),
        Choice(value: true, label: "Remove key"),
    ])
    guard confirmed else { throw CancelledError() }

    // Recheck the selected key and its reference state after confirmation so a
    // key updated or newly referenced in the meantime is not deleted.
    let latestConfig = try GatewayStore.load(paths.configFile)
    let latestSecrets = try SecretStore.load(paths.secretsFile)
    let latestCatalog = SecretCatalog(config: latestConfig, storedNames: Set(latestSecrets.keys))
    let latestEntry = latestCatalog.entries.first(where: { $0.name == entry.name })
    guard latestSecrets[entry.name] == secrets[entry.name],
          latestEntry?.isStored == true,
          latestEntry?.isReferenced == false else {
        throw AgentMuxError(
            "Key \"\(entry.name)\" or its usage changed during confirmation",
            hint: "Run `am key rm` again"
        )
    }

    try SecretStore.remove(name: entry.name, from: paths.secretsFile)
    ui.outro("\(ansi.green("Removed")) \(entry.name)")
    return 0
}
