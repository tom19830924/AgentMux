import Foundation

private let newGatewaySentinel = "\u{0}new-gateway"
private let officialGatewaySentinel = "\u{0}official-gateway"
private let newSecretSentinel = "\u{0}new-secret"
private let noSecretSentinel = "\u{0}no-secret"

private enum GatewaySelection {
    case new(String)
    case existing(Gateway)
    case official
}

/// `creatingProject` is what `am init` passes: there is no `.agentmux/` yet,
/// and none is created until the wizard has run all the way through.
func addCommand(
    paths suppliedPaths: ProjectPaths? = nil, prompter: Prompter? = nil,
    creatingProject: Bool = false
) throws -> Int32 {
    let paths = try suppliedPaths ?? ProjectPaths.require()
    let scripted = prompter != nil
    if !scripted, !Terminal.isInteractive {
        throw AgentMuxError(
            "This command needs an interactive terminal",
            hint: "Run it in a terminal, or edit \(paths.configFile) by hand"
        )
    }
    let ui = prompter ?? TerminalPrompter()

    let config = creatingProject ? GatewayFile.empty() : try GatewayStore.load(paths.configFile)
    ui.intro(creatingProject ? "Set up the first gateway" : "Add a gateway")

    let selection = try selectGateway(config: config, ui: ui)
    let agent: Agent
    let previous: Gateway?
    let connection: GatewayConnection
    let pendingSecret: (name: String, value: String)?
    var gateway: Gateway
    switch selection {
    case .new(let id):
        let baseURL = try askBaseURL(ui: ui)
        let secret = try chooseSecret(config: config, gatewayID: id, paths: paths, ui: ui)
        connection = GatewayConnection(baseURL: baseURL, secretName: secret.name)
        agent = try selectAgent(Agent.allCases, ui: ui)
        previous = nil
        pendingSecret = secret.pending
        gateway = Gateway(id: id, label: nil, agents: [:], sharedConnection: connection)
    case .existing(let existing):
        let available = Agent.allCases.filter { existing.bindings[$0.id] == nil }
        guard !available.isEmpty else {
            throw AgentMuxError("Gateway \"\(existing.id)\" already supports all agents")
        }
        guard let shared = existing.sharedConnection else {
            throw AgentMuxError("Gateway \"\(existing.id)\" has no shared connection", hint: "Set a baseURL for this gateway first")
        }
        connection = shared
        agent = try selectAgent(available, ui: ui)
        previous = existing
        pendingSecret = nil
        gateway = existing
    case .official:
        let available = availableOfficialAgents(in: config)
        guard !available.isEmpty else {
            throw AgentMuxError("Official gateways already have all agents set up")
        }
        agent = try selectAgent(available, ui: ui)
        previous = nil
        connection = GatewayConnection(baseURL: nil, secretName: nil)
        pendingSecret = nil
        gateway = Gateway(id: agent.officialId, label: nil, agents: [:], sharedConnection: connection)
    }

    try gateway.setConnection(connection, for: agent)

    // Defer all writes until the wizard has finished, even on Ctrl-C.
    try GatewayStore.commit(
        gateway, replacing: previous, in: paths, creatingProject: creatingProject, pendingSecret: pendingSecret
    )
    if creatingProject {
        ui.note("\(ansi.green("Created")) \(relativeToCurrentDirectory(paths.configFile))\n")
    }

    ui.outro("\(ansi.green("Ready")) \(gateway.id) / \(agent.id)   "
        + ansi.dim("try am \(agent.id)"))
    return 0
}

private func availableOfficialAgents(in config: GatewayFile) -> [Agent] {
    Agent.allCases.filter { config.gateway(id: $0.officialId) == nil }
}

private func selectGateway(config: GatewayFile, ui: Prompter) throws -> GatewaySelection {
    var choices = config.gateways
        .filter { Agent.officialAgent(forGatewayID: $0.id) == nil }
        .map(gatewayChoice)
    choices.append(Choice(value: newGatewaySentinel, label: "Add a new gateway"))
    if !availableOfficialAgents(in: config).isEmpty {
        choices.append(Choice(value: officialGatewaySentinel, label: "Use official login", hint: "Use the CLI's own account"))
    }

    let chosen = try ui.select("Which gateway?", choices)
    switch chosen {
    case newGatewaySentinel:
        return .new(try askGatewayName(existing: config.gateways.map(\.id), ui: ui))
    case officialGatewaySentinel:
        return .official
    default:
        guard let gateway = config.gateway(id: chosen) else {
            throw AgentMuxError("No gateway named \"\(chosen)\"")
        }
        return .existing(gateway)
    }
}

private func selectAgent(_ agents: [Agent], ui: Prompter) throws -> Agent {
    try Agent.named(ui.select("Which agent?", agents.map {
        Choice(value: $0.id, label: $0.displayName)
    }))
}

private func askGatewayName(existing: [String], ui: Prompter) throws -> String {
    try ui.text("Gateway name", placeholder: "my-gateway", defaultValue: nil) { value in
        if value.isEmpty { return "Required" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        if value.rangeOfCharacter(from: allowed.inverted) != nil
            || !(value.first?.isLetter ?? false) && !(value.first?.isNumber ?? false)
        {
            return "Letters, digits, underscores and hyphens only (the menu and -g both use this)"
        }
        if Agent.officialAgent(forGatewayID: value) != nil {
            return "\"\(value)\" is reserved for official login"
        }
        if existing.contains(value) { return "There is already a gateway called \"\(value)\"" }
        return nil
    }
}

private func askBaseURL(ui: Prompter) throws -> String {
    // Copy the provider's base URL without adding a request path. Each agent
    // appends its own path when making requests.
    try ui.text("Base URL", placeholder: nil, defaultValue: nil) { value in
        if value.isEmpty { return "Required" }
        guard let url = URL(string: value), url.scheme != nil, url.host != nil else {
            return "Enter a full URL, for example https://api.example.com"
        }
        return nil
    }
}

/// What the wizard settled on for the key: the name the config references, and
/// the value to store when the user typed a new one. Writing is the caller's
/// job, once the whole wizard has succeeded.
struct SecretDecision {
    var name: String?
    var pending: (name: String, value: String)?
}

/// Keys are often shared: the same provider token drives both Claude and Codex.
/// Offer the ones already on disk before asking for another paste.
private func chooseSecret(
    config: GatewayFile, gatewayID: String,
    paths: ProjectPaths, ui: Prompter
) throws -> SecretDecision {
    let stored = try SecretStore.load(paths.secretsFile)
    let referenced = config.gateways.flatMap { gateway in
        gateway.agents.values.flatMap(secretReferencesIn)
    }
    let known = Set(stored.keys).union(referenced).sorted()

    var choices = known.map { name in
        Choice(
            value: name, label: "Reuse \(name)",
            hint: stored[name] != nil ? "Stored" : "Referenced, but has no value yet"
        )
    }
    choices.append(Choice(value: newSecretSentinel, label: "Enter a new key"))
    choices.append(Choice(value: noSecretSentinel, label: "No key needed"))

    let chosen = try ui.select("Which key?", choices, initial: newSecretSentinel)

    if chosen == noSecretSentinel { return SecretDecision(name: nil, pending: nil) }
    if chosen != newSecretSentinel { return SecretDecision(name: chosen, pending: nil) }

    let name = try ui.text(
        "Name for this key (the key name inside secrets.json)",
        placeholder: "\(gatewayID)_key", defaultValue: "\(gatewayID)_key"
    ) { value in
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        return value.rangeOfCharacter(from: allowed.inverted) != nil
            ? "Letters, digits, underscores, dots and hyphens only" : nil
    }

    let value = try ui.password("Paste the value for \(name)")
    return SecretDecision(name: name, pending: (name: name, value: value))
}
