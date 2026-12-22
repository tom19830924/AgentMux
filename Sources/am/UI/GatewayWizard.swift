import Foundation

enum GatewayMenuOption: Equatable {
    case new
    case existing(String)
    case official
}

enum SecretMenuOption: Equatable {
    case reuse(String)
    case new
    case noKey
}

/// A completed wizard, ready for the command to commit to disk.
struct GatewaySetup {
    let gateway: Gateway
    let previous: Gateway?
    let agent: Agent
    let pendingSecret: (name: String, value: String)?

    var readyMessage: String {
        "\(ansi.green("Ready")) \(gateway.id) / \(agent.id)   " + ansi.dim("try am \(agent.id)")
    }
}

/// What the wizard settled on for the key: the name the config references, and
/// the value to store when the user typed a new one. Writing is the caller's
/// job, once the whole wizard has succeeded.
private struct SecretDecision {
    var name: String?
    var pending: (name: String, value: String)?
}

/// Collects and validates the answers without writing any project files.
struct GatewayWizard {
    let config: GatewayFile
    let secretsFile: String
    let ui: Prompter

    func collect() throws -> GatewaySetup {
        let selection = try selectGateway()
        let agent: Agent
        let previous: Gateway?
        let connection: GatewayConnection
        let pendingSecret: (name: String, value: String)?
        var gateway: Gateway
        switch selection {
        case .new:
            let id = try askGatewayName()
            let baseURL = try askBaseURL()
            let secret = try chooseSecret(gatewayID: id)
            connection = GatewayConnection(baseURL: baseURL, secretName: secret.name)
            agent = try selectAgent(Agent.allCases)
            previous = nil
            pendingSecret = secret.pending
            gateway = Gateway(id: id, label: nil, agents: [:], sharedConnection: connection)
        case .existing(let id):
            guard let existing = config.gateway(id: id) else {
                throw AgentMuxError("No gateway named \"\(id)\"")
            }
            let available = Agent.allCases.filter { existing.bindings[$0.id] == nil }
            guard !available.isEmpty else {
                throw AgentMuxError("Gateway \"\(existing.id)\" already supports all agents")
            }
            guard let shared = existing.sharedConnection else {
                throw AgentMuxError("Gateway \"\(existing.id)\" has no shared connection", hint: "Set a baseURL for this gateway first")
            }
            connection = shared
            agent = try selectAgent(available)
            previous = existing
            pendingSecret = nil
            gateway = existing
        case .official:
            let available = availableOfficialAgents()
            guard !available.isEmpty else {
                throw AgentMuxError("Official gateways already have all agents set up")
            }
            agent = try selectAgent(available)
            previous = nil
            connection = GatewayConnection(baseURL: nil, secretName: nil)
            pendingSecret = nil
            gateway = Gateway(id: agent.officialId, label: nil, agents: [:], sharedConnection: connection)
        }

        try gateway.setConnection(connection, for: agent)
        return GatewaySetup(gateway: gateway, previous: previous, agent: agent, pendingSecret: pendingSecret)
    }

    private func availableOfficialAgents() -> [Agent] {
        Agent.allCases.filter { config.gateway(id: $0.officialId) == nil }
    }

    private func selectGateway() throws -> GatewayMenuOption {
        var choices: [Choice<GatewayMenuOption>] = config.gateways
            .filter { Agent.officialAgent(forGatewayID: $0.id) == nil }
            .map { gatewayChoice($0, value: .existing($0.id)) }
        choices.append(Choice(value: .new, label: "Add a new gateway"))
        if !availableOfficialAgents().isEmpty {
            choices.append(Choice(value: .official, label: "Use official login", hint: "Use the CLI's own account"))
        }

        return try ui.select("Which gateway?", choices)
    }

    private func selectAgent(_ agents: [Agent]) throws -> Agent {
        try ui.select("Which agent?", agents.map {
            Choice(value: $0, label: $0.displayName)
        })
    }

    private func askGatewayName() throws -> String {
        try ui.text("Gateway name", placeholder: "my-gateway", defaultValue: nil) { value in
            GatewayInputValidation.gatewayName(value, existing: config.gateways.map(\.id))
        }
    }

    private func askBaseURL() throws -> String {
        // Each agent appends its own request path to the provider's base URL.
        try ui.text("Base URL", placeholder: nil, defaultValue: nil, validate: GatewayInputValidation.baseURL)
    }

    /// Keys are often shared: the same provider token drives both Claude and Codex.
    /// Offer the ones already on disk before asking for another paste.
    private func chooseSecret(gatewayID: String) throws -> SecretDecision {
        let catalog = try SecretCatalog(config: config, secretsFile: secretsFile)

        var choices: [Choice<SecretMenuOption>] = catalog.entries.map { entry in
            Choice(
                value: .reuse(entry.name), label: "Reuse \(entry.name)",
                hint: entry.isStored ? "Stored" : "Referenced, but has no value yet"
            )
        }
        choices.append(Choice(value: .new, label: "Enter a new key"))
        choices.append(Choice(value: .noKey, label: "No key needed"))

        switch try ui.select("Which key?", choices, initial: .new) {
        case .noKey:
            return SecretDecision(name: nil, pending: nil)
        case .reuse(let name):
            return SecretDecision(name: name, pending: nil)
        case .new:
            let name = try ui.text(
                "Name for this key (the key name inside secrets.json)",
                placeholder: "\(gatewayID)_key", defaultValue: "\(gatewayID)_key",
                validate: GatewayInputValidation.keyName
            )
            let value = try ui.password("Paste the value for \(name)")
            return SecretDecision(name: name, pending: (name: name, value: value))
        }
    }
}
