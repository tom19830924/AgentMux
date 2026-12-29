import Foundation

/// Per-agent configuration inside a gateway.
///
/// The fields differ by agent because the CLIs take their configuration
/// through different channels (see Sources/am/Agents/):
///   - `settings` becomes the JSON handed to `--settings` (wrapped in `env` for
///     Claude Code, or top-level settings.json keys for Antigravity CLI).
///   - `args` are extra command line arguments, used by Codex for `-c` overrides.
///   - `env` are environment variables for the launched process. Secrets belong
///     here rather than in `args` or inline `settings`, which are visible in `ps aux`.
struct AgentConfig: Codable, Equatable {
    var settings: [String: String]?
    var args: [String]?
    var env: [String: String]?

    init(
        settings: [String: String]? = nil,
        args: [String]? = nil,
        env: [String: String]? = nil
    ) {
        self.settings = settings
        self.args = args
        self.env = env
    }

    /// Never expand a secret into argv, even if a later encoding would hide it.
    func commandLineArguments() throws -> [String] {
        let arguments = args ?? []
        guard !arguments.contains(where: SecretReference.containsMarker(in:)) else {
            throw AgentMuxError.keyOnCommandLine
        }
        return arguments
    }
}
