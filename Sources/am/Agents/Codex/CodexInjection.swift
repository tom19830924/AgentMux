import Foundation

/// Codex gateway configuration is injected through the highest-priority
/// CLI overrides. The project config layer was ignored for `model` and
/// `model_providers` when tested with codex-cli 0.163.0.
///
/// `-c key=value` overrides apply for the current invocation and need no
/// writes to the user's Codex configuration.
///
/// Secrets never go through `-c`: command lines are visible in `ps aux`. The
/// provider's `env_key` names an environment variable instead, and the value
/// travels in the launched process's environment.
func buildCodexInjection(_ config: AgentConfig, _ context: InjectionContext) throws -> Injection {
    if let settings = config.settings, !settings.isEmpty {
        throw AgentMuxError(
            "Codex has no `settings` field",
            hint: "Use `args` with -c overrides instead, and put the key in `env` with env_key pointing at it"
        )
    }

    var arguments = try config.commandLineArguments()
    if let statusLineFile = context.codexStatusLineFile,
       (try? URL(fileURLWithPath: statusLineFile).resolvingSymlinksInPath()
           .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
        guard !context.resolver.containsSecret(statusLineFile) else {
            throw AgentMuxError.keyOnCommandLine
        }
        // Footer discovery requires a session-local MCP server. Isolate the
        // app server so the provider belongs to this launch only.
        if !(arguments + context.passthroughArguments).prefix(while: { $0 != "--" }).contains("--no-daemon") {
            arguments.append("--no-daemon")
        }
        // JSON string escaping also works for a TOML basic string, with
        // literal slashes and an escaped DEL character.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let script = String(decoding: try encoder.encode(statusLineFile), as: UTF8.self)
            .replacingOccurrences(of: "\u{7f}", with: "\\u007f")
        arguments += [
            "-c", "mcp_servers.agentmux_footer={command=\"/bin/bash\",args=[\(script),\"--mcp\"]}",
            "-c", #"tui.status_line_provider={server="agentmux_footer",tool="statusline"}"#,
        ]
    }

    return Injection(
        configuredArguments: arguments,
        env: try context.resolver.resolve(config.env)
    )
}
