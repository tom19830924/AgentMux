import Foundation

/// Antigravity CLI (`agy`) layers settings and gateway config from highest to lowest:
///
///   1. `agy --settings <inline-json-or-file>` and `AGY_LLM_GATEWAY_*` env vars <- we use these
///   2. ~/.gemini/antigravity-cli/settings.json
///
/// `--settings` overrides settings.json keys for a single session without
/// writing to disk, so a bare `agy` keeps behaving exactly as before.
///
/// Third-party gateways pass `AGY_LLM_GATEWAY_URL` and `AGY_LLM_GATEWAY_API_KEY`
/// in `env`, which enables automatic gateway model discovery (`agy models` /
/// `/model`), while setting `modelProvider` to `""` so a `settings.json` entry
/// of `"gemini"` cannot interfere. Both official and custom launches pass
/// `--no-server` so each launch uses an isolated embedded server and never
/// leaks a gateway into a shared server or attaches to one started with another
/// gateway. Official login clears both `modelProvider` and any inherited
/// `AGY_LLM_GATEWAY_*` variables to restore Google account auth.
///
/// Inline `--settings` JSON is visible in `ps aux`, so secret references are
/// never permitted in `settings` or `args`; API keys travel only in `env`.
struct AgyAgent: AgentAdapter {
    let displayName = "Antigravity CLI"
    let officialGatewayID = "google"
    let injectionSummary = "--settings + env"
    var statusLineTemplate: Data { BuiltinTemplates.statusLineAgy }
    let globalRulesLocation = GlobalRulesLocation(homeDirectoryName: ".gemini", fileName: "GEMINI.md")

    func buildConfig(for login: GatewayLogin) -> AgentConfig {
        switch login {
        case .official:
            return AgentConfig(
                settings: ["modelProvider": ""],
                args: ["--no-server"],
                env: [
                    "AGY_LLM_GATEWAY_URL": "",
                    "AGY_LLM_GATEWAY_API_KEY": "",
                ]
            )
        case let .custom(_, baseURL, secretName):
            return AgentConfig(
                settings: ["modelProvider": ""],
                args: ["--no-server"],
                env: [
                    "AGY_LLM_GATEWAY_URL": baseURL,
                    "AGY_LLM_GATEWAY_API_KEY": secretName.map(SecretReference.template(for:)) ?? "",
                ]
            )
        }
    }

    func assembleInjection(
        arguments: [String],
        settings: [String: String]?,
        statusLineFile: String?,
        context: InjectionContext
    ) throws -> (configuredArguments: [String], inlineSettings: String?) {
        var payload: [String: Any] = [:]
        if let settings {
            for (key, raw) in settings {
                guard !SecretReference.containsMarker(in: key), !SecretReference.containsMarker(in: raw) else {
                    throw AgentMuxError.keyOnCommandLine
                }
                payload[key] = raw
            }
        }

        if let statusLineFile {
            payload["statusLine"] = [
                "type": "command",
                "command": ShellCommand.quote(statusLineFile),
                "enabled": true,
            ]
        }

        return (configuredArguments: arguments, inlineSettings: try Injection.encodeSettings(payload))
    }
}
