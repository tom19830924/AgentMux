import Foundation

/// Writes the built-in status line script for an agent into `.agentmux/<agent>/statusline.sh`.
func statusLineCommand(_ arguments: [String]) throws -> Int32 {
    let supported = StatusLineStore.supportedAgents.map(\.id).joined(separator: "|")
    guard arguments.count == 1 else {
        throw AgentMuxError(
            "Usage: am statusline <\(supported)>",
            hint: "Writes the built-in status line script into .agentmux/<agent>/statusline.sh"
        )
    }

    let agent = try Agent.named(arguments[0])
    let paths = try ProjectPaths.require()
    let outcome = try StatusLineStore.install(for: agent, in: paths)

    switch outcome {
    case .created(let path):
        Terminal.write("\(ansi.green("Created")) \(relativeToCurrentDirectory(path))\n")
    case .alreadyExists(let path):
        Terminal.write(
            "\(relativeToCurrentDirectory(path)) already exists; kept as-is.\n"
                + "\(ansi.dim("Delete it and run `am statusline \(agent.id)` again to restore the default."))\n"
        )
    }

    return 0
}
