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
struct ClaudeAgent: AgentAdapter {
    let displayName = "Claude Code"
    let officialGatewayID = "anthropic"
    let injectionSummary = "--settings + apiKeyHelper"
    var statusLineTemplate: Data { BuiltinTemplates.statusLineClaude }
    let globalRulesLocation = GlobalRulesLocation(homeDirectoryName: ".claude", fileName: "CLAUDE.md")

    func buildConfig(for login: GatewayLogin) -> AgentConfig {
        switch login {
        case .official:
            // Empty values override the project's settings when using Claude Code's own login.
            return AgentConfig(settings: ["ANTHROPIC_BASE_URL": "", "ANTHROPIC_AUTH_TOKEN": ""])
        case let .custom(_, baseURL, secretName):
            return AgentConfig(settings: [
                "ANTHROPIC_BASE_URL": baseURL,
                "ANTHROPIC_AUTH_TOKEN": secretName.map(SecretReference.template(for:)) ?? "",
            ])
        }
    }

    func resolveSettings(
        _ rawSettings: [String: String]?,
        statusLineFile: String? = nil,
        context: InjectionContext
    ) throws -> ClaudeSettings {
        var settings = ClaudeSettings()

        for (key, raw) in rawSettings ?? [:] {
            if key == "ANTHROPIC_AUTH_TOKEN", !raw.isEmpty {
                guard let name = SecretReference.wholeName(in: raw) else {
                    throw AgentMuxError.keyOnCommandLine
                }
                settings.apiKeyHelper = try context.secretHelperCommand(name)
                settings.env[key] = ""
            } else {
                guard !SecretReference.containsMarker(in: raw) else {
                    throw AgentMuxError.keyOnCommandLine
                }
                settings.env[key] = raw
            }
        }

        if settings.apiKeyHelper == nil, settings.env["ANTHROPIC_BASE_URL"] == "" {
            // Official login overrides a lower-priority helper for this launch.
            settings.env["ANTHROPIC_AUTH_TOKEN"] = ""
            settings.apiKeyHelper = ""
        }

        if let statusLineFile {
            settings.statusLineCommand = ShellCommand.quote(statusLineFile)
        }

        return settings
    }

    func assembleInjection(
        arguments: [String],
        settings: [String: String]?,
        statusLineFile: String?,
        context: InjectionContext
    ) throws -> (configuredArguments: [String], inlineSettings: String?) {
        let resolved = try resolveSettings(settings, statusLineFile: statusLineFile, context: context)
        let inlineSettings = resolved.isEmpty ? nil : try Injection.encodeSettings(resolved.jsonObject())
        return (configuredArguments: arguments, inlineSettings: inlineSettings)
    }
}
