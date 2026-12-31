import Foundation

/// Runs pre-launch environment, configuration, security, and add-on checks.
func doctorCommand(
    _ arguments: [String],
    from startDirectory: String = FileManager.default.currentDirectoryPath,
    probe: ToolProbe = .live,
    homeDirectory: String = GlobalRulesStore.defaultHomeDirectory
) throws -> Int32 {
    guard arguments.isEmpty else {
        throw AgentMuxError(
            "Usage: am doctor",
            hint: "Checks local CLIs, .agentmux/ config, key safety, and add-ons"
        )
    }

    let report = Doctor.run(from: startDirectory, probe: probe, homeDirectory: homeDirectory)
    Terminal.write(DoctorRenderer.render(report))
    return report.hasFailures ? 1 : 0
}
