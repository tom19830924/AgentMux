/// An error whose message is meant to be read by the user. `main` prints it on
/// its own; anything else would surface as a crash.
struct AgentMuxError: Error {
    let message: String
    let hint: String?

    init(_ message: String, hint: String? = nil) {
        self.message = message
        self.hint = hint
    }

    static let keyOnCommandLine = AgentMuxError(
        "The gateway would put a key on the command line",
        hint: "Command lines are visible in ps aux. For Claude, make the whole "
            + "ANTHROPIC_AUTH_TOKEN value ${secret:name}. For Codex, put the key "
            + "in env and point env_key at it. For Antigravity, put AGY_LLM_GATEWAY_API_KEY in env."
    )
}
