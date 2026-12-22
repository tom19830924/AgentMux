import Foundation

func addCommand(
    paths suppliedPaths: ProjectPaths? = nil, prompter: Prompter? = nil
) throws -> Int32 {
    let paths = try suppliedPaths ?? ProjectPaths.require()
    let scripted = prompter != nil
    if !scripted, !Terminal.isInteractive {
        throw AgentMuxError(
            "This command needs an interactive terminal",
            hint: "Run it in a terminal, or edit \(paths.configFile) by hand"
        )
    }
    let ui = prompter ?? TerminalPrompter()

    let config = try GatewayStore.load(paths.configFile)
    ui.intro("Add a gateway")

    let setup = try GatewayWizard(config: config, secretsFile: paths.secretsFile, ui: ui).collect()

    // Defer all writes until the wizard has finished, even on Ctrl-C.
    try GatewayStore.commit(
        setup.gateway, replacing: setup.previous, in: paths, pendingSecret: setup.pendingSecret
    )

    ui.outro(setup.readyMessage)
    return 0
}
