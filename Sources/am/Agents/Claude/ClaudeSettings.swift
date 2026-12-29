import Foundation

/// What a gateway amounts to for Claude Code: the `env` block it should see,
/// the command that fetches the key when the token is a whole reference, and
/// an optional project status line command.
struct ClaudeSettings: Equatable {
    var env: [String: String] = [:]
    var apiKeyHelper: String?
    var statusLineCommand: String?

    var isEmpty: Bool { env.isEmpty && apiKeyHelper == nil && statusLineCommand == nil }

    func jsonObject() -> [String: Any] {
        var object: [String: Any] = [:]
        if !env.isEmpty || apiKeyHelper != nil {
            object["env"] = env
        }
        if let apiKeyHelper { object["apiKeyHelper"] = apiKeyHelper }
        if let statusLineCommand {
            object["statusLine"] = [
                "type": "command",
                "command": statusLineCommand,
                "refreshInterval": 10,
                "padding": 0,
            ]
        }
        return object
    }
}
