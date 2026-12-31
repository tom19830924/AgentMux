import Foundation

/// Codex gateway configuration is injected through the highest-priority
/// CLI overrides (`-c key=value`), which apply for the current invocation and
/// need no writes to the user's Codex configuration.
///
/// Secrets never go through `-c`: command lines are visible in `ps aux`. The
/// provider's `env_key` names an environment variable instead, and the value
/// travels in the launched process's environment.
struct CodexAgent: AgentAdapter {
    private static let keyVariable = "AGENTMUX_CODEX_KEY"

    let displayName = "Codex CLI"
    let officialGatewayID = "openai"
    let injectionSummary = "-c overrides"
    var statusLineTemplate: Data { BuiltinTemplates.statusLineCodex }
    let globalRulesLocation = GlobalRulesLocation(homeDirectoryName: ".codex", fileName: "AGENTS.md")
    let minimumStatusLineVersion: SemanticVersion? = SemanticVersion(major: 0, minor: 171, patch: 0)
    let requiresExecutableStatusLine = false

    func buildConfig(for login: GatewayLogin) -> AgentConfig {
        guard case let .custom(provider, baseURL, secretName) = login else {
            return AgentConfig(args: ["-c", "model_provider=\"openai\""])
        }

        let key = TOML.key(provider)
        let quotedProvider = TOML.basicString(provider)
        let quotedBaseURL = TOML.basicString(Self.responsesBaseURL(baseURL))

        // Codex displays the provider ID in /status, so give each gateway its own ID.
        var args = [
            "-c", "model_providers.\(key).name=\(quotedProvider)",
            "-c", "model_providers.\(key).base_url=\(quotedBaseURL)",
            "-c", "model_providers.\(key).wire_api=\"responses\"",
        ]

        // Only the environment variable's name belongs on the command line.
        let env = secretName.map { [Self.keyVariable: SecretReference.template(for: $0)] }
        if env != nil {
            args += ["-c", "model_providers.\(key).env_key=\"\(Self.keyVariable)\""]
        }
        args += ["-c", "model_provider=\(quotedProvider)"]
        return AgentConfig(args: args, env: env)
    }

    func assembleInjection(
        arguments: [String],
        settings: [String: String]?,
        statusLineFile: String?,
        context: InjectionContext
    ) throws -> (configuredArguments: [String], inlineSettings: String?) {
        if let settings, !settings.isEmpty {
            throw AgentMuxError(
                "Codex has no `settings` field",
                hint: "Use `args` with -c overrides instead, and put the key in `env` with env_key pointing at it"
            )
        }

        var args = arguments
        if let statusLineFile {
            // Footer discovery requires a session-local MCP server. Isolate the
            // app server so the provider belongs to this launch only.
            if !(args + context.passthroughArguments).prefix(while: { $0 != "--" }).contains("--no-daemon") {
                args.append("--no-daemon")
            }
            let script = TOML.basicString(statusLineFile)
            args += [
                "-c", "mcp_servers.agentmux_footer={command=\"/bin/bash\",args=[\(script),\"--mcp\"]}",
                "-c", #"tui.status_line_provider={server="agentmux_footer",tool="statusline"}"#,
            ]
        }

        return (configuredArguments: args, inlineSettings: nil)
    }

    /// Codex's responses wire API appends only `/responses` to `base_url`, so an
    /// OpenAI-style host must carry the `/v1` segment itself. Unlike Claude and agy,
    /// whose SDKs add their own path, Codex does not — normalize it here.
    private static func responsesBaseURL(_ raw: String) -> String {
        guard let schemeRange = raw.range(of: "://") else { return raw }
        // Split off any query/fragment so we only touch the path component.
        let boundary = [raw.firstIndex(of: "?"), raw.firstIndex(of: "#")]
            .compactMap { $0 }
            .min()
        let head = boundary.map { String(raw[..<$0]) } ?? raw
        let tail = boundary.map { String(raw[$0...]) } ?? ""
        let afterScheme = schemeRange.upperBound
        let pathStart = head[afterScheme...].firstIndex(of: "/") ?? head.endIndex
        let path = String(head[pathStart...])
        var trimmed = Substring(path)
        while trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        // Already versioned (path contains a /v1/ component or ends in /v1): leave as-is.
        if path.contains("/v1/") || trimmed.hasSuffix("/v1") { return raw }
        let prefix = String(head[..<pathStart])
        return prefix + String(trimmed) + "/v1" + tail
    }
}
