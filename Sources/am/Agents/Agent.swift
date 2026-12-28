import Foundation

enum GatewayLogin {
    /// The agent's own login; AgentMux only cancels what the project pins.
    case official
    /// A third-party endpoint with a validated URL and an optional key.
    case custom(gatewayID: String, baseURL: String, secretName: String?)
}

/// Turns a gateway connection into the settings and arguments an agent needs.
func buildAgentConfig(for agent: Agent, login: GatewayLogin) -> AgentConfig {
    switch agent {
    case .claude: buildClaudeConfig(login)
    case .codex: buildCodexConfig(login)
    case .agy: buildAgyConfig(login)
    }
}

/// What a gateway contributes to a launch.
struct Injection: Equatable {
    var configuredArguments: [String] = []
    var inlineSettings: String?
    var env: [String: String] = [:]

    var args: [String] {
        (inlineSettings.map { ["--settings", $0] } ?? []) + configuredArguments
    }
}

extension AgentMuxError {
    static let keyOnCommandLine = AgentMuxError(
        "The gateway would put a key on the command line",
        hint: "Command lines are visible in ps aux. For Claude, make the whole "
            + "ANTHROPIC_AUTH_TOKEN value ${secret:name}. For Codex, put the key "
            + "in env and point env_key at it. For Antigravity, put AGY_LLM_GATEWAY_API_KEY in env."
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
    /// Optional project-level status line script for Antigravity CLI.
    var agyStatusLineFile: String? = nil
    /// Optional project-level status line script for Claude Code.
    var claudeStatusLineFile: String? = nil
    /// Optional project-level status line MCP provider for Codex CLI.
    var codexStatusLineFile: String? = nil
    var passthroughArguments: [String] = []
    /// Builds a shell command that prints the named secret, for an agent that
    /// can fetch its key on demand rather than being handed it up front.
    let secretHelperCommand: (String) throws -> String
}

enum Agent: String, CaseIterable {
    case claude
    case codex
    case agy

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        case .agy: "Antigravity CLI"
        }
    }

    /// Gateway name used for "use the CLI's own login"; the wizard never asks for it.
    var officialId: String {
        switch self {
        case .claude: "anthropic"
        case .codex: "openai"
        case .agy: "google"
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
        case .agy: "--settings + env"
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
        case .agy: try buildAgyInjection(config, context)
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
