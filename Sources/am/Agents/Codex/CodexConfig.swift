private let codexKeyVariable = "AGENTMUX_CODEX_KEY"

func buildCodexConfig(_ login: GatewayLogin) -> AgentConfig {
    guard case let .custom(provider, baseURL, secretName) = login else {
        return AgentConfig(args: ["-c", "model_provider=\"openai\""])
    }

    let key = tomlKey(provider)
    let quotedProvider = tomlBasicString(provider)
    let quotedBaseURL = tomlBasicString(baseURL)

    // Codex displays the provider ID in /status, so give each gateway its own ID.
    var args = [
        "-c", "model_providers.\(key).name=\(quotedProvider)",
        "-c", "model_providers.\(key).base_url=\(quotedBaseURL)",
        "-c", "model_providers.\(key).wire_api=\"responses\"",
    ]

    // Only the environment variable's name belongs on the command line.
    let env = secretName.map { [codexKeyVariable: SecretReference.template(for: $0)] }
    if env != nil {
        args += ["-c", "model_providers.\(key).env_key=\"\(codexKeyVariable)\""]
    }
    args += ["-c", "model_provider=\(quotedProvider)"]
    return AgentConfig(args: args, env: env)
}

func tomlKey(_ value: String) -> String {
    let isBare = !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
        (0x41...0x5A).contains(scalar.value)
            || (0x61...0x7A).contains(scalar.value)
            || (0x30...0x39).contains(scalar.value)
            || scalar == "_"
            || scalar == "-"
    }
    return isBare ? value : tomlBasicString(value)
}

func tomlBasicString(_ value: String) -> String {
    var escaped = "\""
    for scalar in value.unicodeScalars {
        switch scalar.value {
        case 0x08: escaped += "\\b"
        case 0x09: escaped += "\\t"
        case 0x0A: escaped += "\\n"
        case 0x0C: escaped += "\\f"
        case 0x0D: escaped += "\\r"
        case 0x22: escaped += "\\\""
        case 0x5C: escaped += "\\\\"
        case 0x00...0x1F, 0x7F:
            let hex = String(scalar.value, radix: 16, uppercase: false)
            escaped += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
        default:
            escaped.unicodeScalars.append(scalar)
        }
    }
    escaped += "\""
    return escaped
}
