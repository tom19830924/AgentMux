private let codexKeyVariable = "AGENTMUX_CODEX_KEY"

func buildCodexConfig(_ answers: WizardAnswers) -> AgentConfig {
    if answers.mode == .official {
        return AgentConfig(args: ["-c", "model_provider=\"openai\""])
    }

    // Codex displays the provider ID in /status, so give each gateway its own ID.
    let provider = answers.name
    var args = [
        "-c", "model_providers.\(provider).name=\"\(provider)\"",
        "-c", "model_providers.\(provider).base_url=\"\(answers.baseURL ?? "")\"",
        "-c", "model_providers.\(provider).wire_api=\"\(answers.wireAPI ?? "chat")\"",
    ]

    // Only the environment variable's name belongs on the command line.
    let env = answers.secretReference.map { [codexKeyVariable: $0] }
    if env != nil {
        args += ["-c", "model_providers.\(provider).env_key=\"\(codexKeyVariable)\""]
    }
    args += ["-c", "model_provider=\"\(provider)\""]
    return AgentConfig(args: args, env: env)
}
