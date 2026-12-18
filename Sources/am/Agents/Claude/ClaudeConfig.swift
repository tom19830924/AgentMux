func buildClaudeConfig(_ answers: WizardAnswers) -> AgentConfig {
    // Empty values override the project's settings when using Claude Code's own login.
    AgentConfig(settings: [
        "ANTHROPIC_BASE_URL": answers.mode == .official ? "" : (answers.baseURL ?? ""),
        "ANTHROPIC_AUTH_TOKEN": answers.secretReference ?? "",
    ])
}
