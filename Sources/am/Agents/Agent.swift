import Foundation

enum Agent: String, CaseIterable {
    case claude
    case codex
    case agy

    var id: String { rawValue }

    var adapter: any AgentAdapter {
        switch self {
        case .claude: ClaudeAgent()
        case .codex: CodexAgent()
        case .agy: AgyAgent()
        }
    }

    var displayName: String { adapter.displayName }

    /// Gateway name used for "use the CLI's own login"; the wizard never asks for it.
    var officialId: String { adapter.officialGatewayID }

    /// One line shown by `am --help` explaining how this agent receives the gateway.
    var injectionSummary: String { adapter.injectionSummary }

    var statusLineTemplate: Data { adapter.statusLineTemplate }
    var globalRulesLocation: GlobalRulesLocation { adapter.globalRulesLocation }
    var minimumStatusLineVersion: SemanticVersion? { adapter.minimumStatusLineVersion }
    var requiresExecutableStatusLine: Bool { adapter.requiresExecutableStatusLine }

    static func officialAgent(forGatewayID id: String) -> Agent? {
        allCases.first { $0.officialId == id }
    }

    /// Executable to run. The environment override exists so tests can point an
    /// agent at a stub without touching the rest of the launch path.
    var command: String {
        ProcessInfo.processInfo.environment["AGENTMUX_\(rawValue.uppercased())_COMMAND"] ?? rawValue
    }

    /// Turns a gateway connection into the settings and arguments this agent needs.
    func buildConfig(for login: GatewayLogin) -> AgentConfig {
        adapter.buildConfig(for: login)
    }

    /// Shared launch assembly pipeline composed across all agents:
    ///   1. Reject `${secret:...}` markers in `args` before disclosing any secret.
    ///   2. Detect whether the project's status line script exists as a regular file.
    ///   3. Delegate CLI-specific flag / `--settings` formatting to the concrete adapter.
    ///   4. Expand `${secret:...}` references in `env`.
    ///   5. Refuse the launch if any disclosed secret leaked into the command line.
    func build(_ config: AgentConfig, _ context: InjectionContext) throws -> Injection {
        let arguments = try config.commandLineArguments()
        let activeStatusLineFile: String?
        if let candidate = context.statusLineFile, ProjectFile.isRegularFile(atPath: candidate) {
            activeStatusLineFile = candidate
        } else {
            activeStatusLineFile = nil
        }

        let assembled = try adapter.assembleInjection(
            arguments: arguments,
            settings: config.settings,
            statusLineFile: activeStatusLineFile,
            context: context
        )
        let env = try context.resolver.resolve(config.env)
        let injection = Injection(
            configuredArguments: assembled.configuredArguments,
            inlineSettings: assembled.inlineSettings,
            env: env
        )

        if let activeStatusLineFile, context.resolver.containsSecret(activeStatusLineFile) {
            throw AgentMuxError.keyOnCommandLine
        }
        guard !injection.args.contains(where: context.resolver.containsSecret) else {
            throw AgentMuxError.keyOnCommandLine
        }
        return injection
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
