private let codexKeyVariable = "AGENTMUX_CODEX_KEY"

func buildCodexConfig(_ login: GatewayLogin) -> AgentConfig {
    guard case let .custom(provider, baseURL, secretName) = login else {
        return AgentConfig(args: ["-c", "model_provider=\"openai\""])
    }

    // Codex displays the provider ID in /status, so give each gateway its own ID.
    var args = [
        "-c", "model_providers.\(provider).name=\"\(provider)\"",
        "-c", "model_providers.\(provider).base_url=\"\(baseURL)\"",
        "-c", "model_providers.\(provider).wire_api=\"responses\"",
    ]

    // Only the environment variable's name belongs on the command line.
    let env = secretName.map { [codexKeyVariable: SecretReference.template(for: $0)] }
    if env != nil {
        args += ["-c", "model_providers.\(provider).env_key=\"\(codexKeyVariable)\""]
    }
    args += ["-c", "model_provider=\"\(provider)\""]
    return AgentConfig(args: args, env: env)
}
