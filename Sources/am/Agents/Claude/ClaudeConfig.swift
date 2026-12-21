import Foundation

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

struct ClaudeProjectSettings {
    let text: String
    let parsed: [String: Any]
}

/// Read local settings without changing formatting or treating an invalid file as empty.
func readClaudeProjectSettings(at file: String) throws -> ClaudeProjectSettings? {
    guard let data = try ProjectFile.readIfPresent(file) else { return nil }
    let text = String(decoding: data, as: UTF8.self)

    guard let object = try? JSONSerialization.jsonObject(with: data),
          let parsed = object as? [String: Any]
    else {
        throw AgentMuxError(
            "\(relativeToCurrentDirectory(file)) is not a JSON object",
            hint: "Fix it by hand first; am will not overwrite a file it cannot read"
        )
    }
    if let env = parsed["env"], !(env is [String: Any]) {
        throw AgentMuxError(
            "\(relativeToCurrentDirectory(file)) has an \"env\" that is not an object",
            hint: "Fix it by hand first; am will not overwrite a file it cannot read"
        )
    }
    return ClaudeProjectSettings(text: text, parsed: parsed)
}

let claudeExtensionHelperPrefix = "am secret get "

/// Only recognise the simple command that am extension writes, not user scripts.
func isAgentMuxExtensionHelper(_ command: String) -> Bool {
    guard command.hasPrefix(claudeExtensionHelperPrefix) else { return false }
    let name = String(command.dropFirst(claudeExtensionHelperPrefix.count))
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
    return !name.isEmpty && name.rangeOfCharacter(from: allowed.inverted) == nil
}
