func buildClaudeConfig(_ login: GatewayLogin) -> AgentConfig {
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
