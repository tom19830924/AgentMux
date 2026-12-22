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
func buildAgyInjection(_ config: AgentConfig, _ context: InjectionContext) throws -> Injection {
    let args = try config.commandLineArguments()

    let inlineSettings: String?
    if let settings = config.settings, !settings.isEmpty {
        for (key, raw) in settings {
            guard !SecretReference.containsMarker(in: key), !SecretReference.containsMarker(in: raw) else {
                throw AgentMuxError.keyOnCommandLine
            }
        }
        let data = try JSONSerialization.data(
            withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes]
        )
        inlineSettings = String(decoding: data, as: UTF8.self)
    } else {
        inlineSettings = nil
    }

    return Injection(
        configuredArguments: args,
        inlineSettings: inlineSettings,
        env: try context.resolver.resolve(config.env)
    )
}
