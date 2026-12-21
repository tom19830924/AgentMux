import Foundation

enum GatewayMode {
    /// A third-party endpoint, reached through a base URL.
    case custom
    /// The agent's own login; AgentMux only cancels what the project pins.
    case official
}

struct WizardAnswers {
    var agent: Agent
    var mode: GatewayMode
    var name: String
    var baseURL: String?
    /// Secret to reference, or nil when the gateway needs no key.
    var secretName: String?

    var secretReference: String? {
        secretName.map(SecretReference.template(for:))
    }
}

/// Turns a gateway connection into the settings and arguments an agent needs.
func buildAgentConfig(_ answers: WizardAnswers) -> AgentConfig {
    switch answers.agent {
    case .claude: buildClaudeConfig(answers)
    case .codex: buildCodexConfig(answers)
    }
}

/// What a gateway contributes to a launch.
struct Injection: Equatable {
    var args: [String] = []
    var env: [String: String] = [:]
}

extension AgentMuxError {
    static let keyOnCommandLine = AgentMuxError(
        "The gateway would put a key on the command line",
        hint: "Command lines are visible in ps aux. For Claude, make the whole "
            + "ANTHROPIC_AUTH_TOKEN value ${secret:name}. For Codex, put the key "
            + "in env and point env_key at it."
    )
}

extension AgentConfig {
    /// Never expand a secret into argv, even if a later encoding would hide it.
    func commandLineArguments() throws -> [String] {
        let arguments = args ?? []
        guard !arguments.contains(where: SecretReference.containsMarker(in:)) else {
            throw AgentMuxError.keyOnCommandLine
        }
        return arguments
    }
}

struct InjectionContext {
    let resolver: SecretResolver
    /// The command an agent should run to draw its status line, or nil when
    /// this project has not asked for one. Built by the caller, which is the
    /// only place that knows which gateway was chosen.
    let statusLine: String?
    /// The project's local Claude settings, used to identify a helper left by am extension.
    var claudeSettingsFile: String? = nil
    /// Builds a shell command that prints the named secret, for an agent that
    /// can fetch its key on demand rather than being handed it up front.
    let secretHelperCommand: (String) throws -> String
}

enum Agent: String, CaseIterable {
    case claude
    case codex

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        }
    }

    /// Gateway name used for "use the CLI's own login"; the wizard never asks for it.
    var officialId: String {
        switch self {
        case .claude: "anthropic"
        case .codex: "openai"
        }
    }

    static func officialAgent(forGatewayID id: String) -> Agent? {
        allCases.first { $0.officialId == id }
    }

    /// One line shown by `am --help` explaining how this agent receives the gateway.
    var injectionSummary: String {
        switch self {
        case .claude: "--settings + apiKeyHelper"
        case .codex: "-c overrides"
        }
    }

    /// Executable to run. The environment override exists so tests can point an
    /// agent at a stub without touching the rest of the launch path.
    var command: String {
        ProcessInfo.processInfo.environment["AGENTMUX_\(rawValue.uppercased())_COMMAND"] ?? rawValue
    }

    func build(_ config: AgentConfig, _ context: InjectionContext) throws -> Injection {
        switch self {
        case .claude: try buildClaudeInjection(config, context)
        case .codex: try buildCodexInjection(config, context)
        }
    }

    static func named(_ id: String) throws -> Agent {
        guard let agent = Agent(rawValue: id) else {
            throw AgentMuxError(
                "Unknown agent \"\(id)\"",
                hint: "Supported agents: \(allCases.map(\.id).joined(separator: ", "))"
            )
        }
        return agent
    }

    static func isAgent(_ id: String) -> Bool { Agent(rawValue: id) != nil }
}
