import Foundation

/// Walks straight into the add wizard, so the command leaves behind a gateway
/// that works rather than a template to fill in. `.agentmux/` appears only when
/// the wizard reaches the end: an abandoned run leaves nothing behind.
///
/// Everything it writes stays inside `.agentmux/`: nothing is read from
/// .claude/settings.json or .codex/config.toml, and no .gitignore is touched —
/// ignoring the directory is left to the project.
func initCommand(paths suppliedPaths: ProjectPaths? = nil, prompter: Prompter? = nil) throws -> Int32 {
    let paths = suppliedPaths ?? ProjectPaths(root: FileManager.default.currentDirectoryPath)

    if FileManager.default.fileExists(atPath: paths.configFile) {
        throw AgentMuxError(
            "\(relativeToCurrentDirectory(paths.configFile)) already exists",
            hint: "Use `am add` to add another gateway"
        )
    }

    if prompter == nil, !Terminal.isInteractive {
        throw AgentMuxError("am init needs an interactive terminal", hint: "Run it in a terminal")
    }

    let ui = prompter ?? TerminalPrompter()
    ui.intro("Set up the first gateway")
    let setup = try GatewayWizard(config: .empty(), secretsFile: paths.secretsFile, ui: ui).collect()

    // Publish the first gateway only after every question has been answered.
    try GatewayStore.create(setup.gateway, in: paths, pendingSecret: setup.pendingSecret)
    ui.note("\(ansi.green("Created")) \(relativeToCurrentDirectory(paths.configFile))\n")
    ui.outro(setup.readyMessage)
    return 0
}
