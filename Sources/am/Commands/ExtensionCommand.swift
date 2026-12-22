/// Writes this project's gateway where Claude Code's editor extension reads
/// it: `.claude/settings.local.json`.
///
/// `am claude` needs none of this — it passes the gateway to the agent as it
/// starts it, and writes nothing. The extension never goes through `am`, so
/// the only way it can know about a gateway is to find it in the file Claude
/// Code reads for personal, per-project settings. That file is git-ignored,
/// which is also where a base URL and a key's name belong.
///
/// Two keys, and only ever those two:
///
///   - `apiKeyHelper`, as `am secret get <name>` — relative, so the file keeps
///     working if the project moves, and the key itself stays in secrets.json
///   - `env.ANTHROPIC_BASE_URL`
///
/// Everything else in the file is Claude Code's or the user's — approvals,
/// permission rules, their own variables, their own indentation — and comes
/// through untouched. See `JSONTextEdit`.
func extensionCommand(paths suppliedPaths: ProjectPaths? = nil, prompter: Prompter? = nil) throws
    -> Int32
{
    let paths = try suppliedPaths ?? ProjectPaths.require()
    if prompter == nil, !Terminal.isInteractive {
        throw AgentMuxError(
            "This command needs an interactive terminal",
            hint: "Run it in a terminal, or edit \(relativeToCurrentDirectory(paths.claudeSettingsFile)) by hand"
        )
    }
    let ui = prompter ?? TerminalPrompter()

    let config = try GatewayStore.load(paths.configFile)
    let picker = GatewayPicker(config: config, agent: .claude)
    guard !picker.candidates.isEmpty else {
        throw AgentMuxError(
            "No gateway in \(relativeToCurrentDirectory(paths.configFile)) supports claude",
            hint: "Run `am add` to add claude to one of them"
        )
    }

    // Read before asking: refusing a file we cannot edit is worth doing before
    // the questions, not after them.
    let existing = try readClaudeProjectSettings(at: paths.claudeSettingsFile)
    ui.intro("Write a gateway into \(relativeToCurrentDirectory(paths.claudeSettingsFile))")
    showCurrent(existing, ui: ui)

    let gateway = try chooseGateway(picker, current: existing, paths: paths, ui: ui)

    guard let claude = gateway.bindings[Agent.claude.id]?.config else {
        throw AgentMuxError("Gateway \"\(gateway.id)\" has no claude set up")
    }
    let baseURL = claude.settings?["ANTHROPIC_BASE_URL"] ?? ""

    // An empty base URL is how am spells "Claude Code's own login" — it is
    // what the menu offers as the hint, and the one gateway that signs in
    // rather than presenting a key.
    let isOwnLogin = baseURL.isEmpty

    // Only a whole token reference asks Claude to fetch an API key. Other
    // variables can reference secrets for unrelated purposes.
    let tokenName = claude.settings?["ANTHROPIC_AUTH_TOKEN"].flatMap(wholeSecretReference)
    let key = try tokenName.map {
        try chooseKey(initial: $0, config: config, paths: paths, ui: ui)
    }

    let edit = try ClaudeExtensionEdit(
        existing: existing, baseURL: baseURL, keyName: key, file: paths.claudeSettingsFile
    )
    try edit.apply()

    ui.outro("\(ansi.green("Ready")) \(gateway.displayName)"
        + (key.map { " / \($0)" } ?? "")
        + ansi.dim("   the editor picks this up next time it starts"))

    if let cleared = edit.clearedHelper {
        let reason = isOwnLogin ? "so this gateway uses Claude Code's own login"
            : "because this gateway does not request an AgentMux key"
        ui.note(ansi.dim(
            "Emptied apiKeyHelper \(reason).\n"
                + "It was: \(cleared)\n"
        ))
    }
    return 0
}

// MARK: Showing what is already there

private func showCurrent(_ settings: ClaudeProjectSettings?, ui: Prompter) {
    let helper = settings?.apiKeyHelper
    let url = settings?.baseURL
    guard helper != nil || url != nil else { return }

    var lines = [ansi.dim("Currently:")]
    if let url { lines.append("  ANTHROPIC_BASE_URL  \(url.isEmpty ? ansi.dim("(empty)") : url)") }
    if let helper { lines.append("  apiKeyHelper        \(helper)") }
    ui.note(lines.joined(separator: "\n") + "\n")
}

// MARK: Asking

private func chooseGateway(
    _ picker: GatewayPicker, current: ClaudeProjectSettings?, paths: ProjectPaths, ui: Prompter
) throws -> Gateway {
    let currentURL = current?.baseURL
    let matching = picker.candidates.first {
        $0.agents["claude"]?.settings?["ANTHROPIC_BASE_URL"] == currentURL
    }
    let initial = matching?.id ?? LaunchState.load(paths.stateFile).lastGateway?["claude"]

    return try picker.select("Which gateway?", initial: initial, ui: ui) { gateway in
        let url = gateway.agents["claude"]?.settings?["ANTHROPIC_BASE_URL"] ?? ""
        return url.isEmpty ? "Claude Code's own login" : url
    }
}

/// Which key the helper should fetch. Asked separately from the gateway
/// because one endpoint is often reached with more than one key, and the
/// gateway's own reference is only the obvious default.
private func chooseKey(
    initial: String, config: GatewayFile, paths: ProjectPaths, ui: Prompter
) throws -> String {
    let catalog = try SecretCatalog(config: config, secretsFile: paths.secretsFile)

    return try ui.select(
        "Which key?",
        catalog.entries.map { entry in
            Choice(
                value: entry.name, label: entry.name,
                hint: entry.isStored ? nil : "Referenced, but has no value yet"
            )
        },
        initial: initial
    )
}
