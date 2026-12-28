import Foundation

/// Claude Code reads settings from several layers. From highest to lowest:
///
///   1. managed settings
///   2. `claude --settings <file-or-json>`   <- we use this one
///   3. .claude/settings.local.json
///   4. .claude/settings.json
///   5. ~/.claude/settings.json
///
/// Environment variables are deliberately NOT used: a settings file's `env`
/// block replaces the value inherited from the shell, so a project's own
/// .claude/settings.json would silently win over anything we exported and the
/// user would pick one gateway but connect to another. `--settings` sits above
/// that file, and because the flag loads *additional* settings rather than
/// replacing them, the project's hooks and permissions keep working.
///
/// The settings are passed inline as JSON, which is visible in `ps`, so the
/// token never goes in it. Instead `ANTHROPIC_AUTH_TOKEN` is set to the empty
/// string — which cancels whatever the project's file sets — and `apiKeyHelper`
/// names a command Claude Code runs when it actually needs the key. The key
/// therefore never lands on disk and never reaches a command line.
///
/// What a gateway amounts to for Claude Code: the `env` block it should see,
/// and the command that fetches the key when the token is a whole reference.
struct ClaudeSettings: Equatable {
    var env: [String: String] = [:]
    var apiKeyHelper: String?
    var statusLineCommand: String?

    var isEmpty: Bool { env.isEmpty && apiKeyHelper == nil && statusLineCommand == nil }

    func jsonObject() -> [String: Any] {
        var object: [String: Any] = [:]
        if !env.isEmpty || apiKeyHelper != nil {
            object["env"] = env
        }
        if let apiKeyHelper { object["apiKeyHelper"] = apiKeyHelper }
        if let statusLineCommand {
            object["statusLine"] = [
                "type": "command",
                "command": statusLineCommand,
                "refreshInterval": 10,
                "padding": 0,
            ]
        }
        return object
    }
}

func claudeSettings(_ config: AgentConfig, _ context: InjectionContext) throws -> ClaudeSettings {
    var settings = ClaudeSettings()

    for (key, raw) in config.settings ?? [:] {
        if key == "ANTHROPIC_AUTH_TOKEN", !raw.isEmpty {
            guard let name = wholeSecretReference(raw) else {
                throw AgentMuxError.keyOnCommandLine
            }
            settings.apiKeyHelper = try context.secretHelperCommand(name)
            settings.env[key] = ""
        } else {
            guard !SecretReference.containsMarker(in: raw) else { throw AgentMuxError.keyOnCommandLine }
            settings.env[key] = raw
        }
    }

    if settings.apiKeyHelper == nil, settings.env["ANTHROPIC_BASE_URL"] == "" {
        // Official login overrides a lower-priority helper for this launch.
        settings.env["ANTHROPIC_AUTH_TOKEN"] = ""
        settings.apiKeyHelper = ""
    }

    if let statusLineFile = context.claudeStatusLineFile, ProjectFile.isRegularFile(atPath: statusLineFile) {
        guard !context.resolver.containsSecret(statusLineFile) else {
            throw AgentMuxError.keyOnCommandLine
        }
        settings.statusLineCommand = shellQuote(statusLineFile)
    }

    return settings
}

func buildClaudeInjection(_ config: AgentConfig, _ context: InjectionContext) throws -> Injection {
    let args = try config.commandLineArguments()
    let settings = try claudeSettings(config, context)
    let inlineSettings: String?
    if settings.isEmpty {
        inlineSettings = nil
    } else {
        let data = try JSONSerialization.data(
            withJSONObject: settings.jsonObject(), options: [.sortedKeys, .withoutEscapingSlashes]
        )
        inlineSettings = String(decoding: data, as: UTF8.self)
    }
    return Injection(configuredArguments: args, inlineSettings: inlineSettings, env: try context.resolver.resolve(config.env))
}
