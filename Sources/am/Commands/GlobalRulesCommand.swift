import Foundation

/// Ensures an agent's user-level global rules file exists and links
/// `.agentmux/<agent>/<fileName>` to it via symlink.
func globalRulesCommand(_ arguments: [String]) throws -> Int32 {
    let supported = GlobalRulesStore.supportedAgents.map(\.id).joined(separator: "|")
    guard arguments.count == 1 else {
        throw AgentMuxError(
            "Usage: am global-rules <\(supported)>",
            hint: "Creates the user global rules file if missing and symlinks it into .agentmux/<agent>/"
        )
    }

    let agent = try Agent.named(arguments[0])
    let paths = try ProjectPaths.require()
    let outcome = try GlobalRulesStore.install(for: agent, in: paths)
    let displayHomePath = agent.globalRulesLocation.displayHomePath

    switch outcome.userFile {
    case .created:
        Terminal.write("\(ansi.green("Created")) \(displayHomePath)\n")
    case .alreadyExists:
        Terminal.write("\(ansi.dim("Kept existing \(displayHomePath)"))\n")
    }

    switch outcome.projectLink {
    case .created(let path):
        Terminal.write("\(ansi.green("Linked")) \(relativeToCurrentDirectory(path)) -> \(displayHomePath)\n")
    case .alreadyLinked(let path):
        Terminal.write("\(relativeToCurrentDirectory(path)) is already linked to \(displayHomePath).\n")
    }

    return 0
}
