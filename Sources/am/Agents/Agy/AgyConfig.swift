func buildAgyConfig(_ login: GatewayLogin) -> AgentConfig {
    switch login {
    case .official:
        // Clear settings.json modelProvider and inherited gateway env vars, and
        // isolate this session with --no-server so it never attaches to a shared
        // server started with a third-party gateway.
        return AgentConfig(
            settings: ["modelProvider": ""],
            args: ["--no-server"],
            env: [
                "AGY_LLM_GATEWAY_URL": "",
                "AGY_LLM_GATEWAY_API_KEY": "",
            ]
        )
    case let .custom(_, baseURL, secretName):
        // Use AGY_LLM_GATEWAY_* so agy discovers models from the gateway, clear
        // modelProvider in case settings.json sets "gemini", and isolate with
        // --no-server so the gateway stays scoped to this launch.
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
