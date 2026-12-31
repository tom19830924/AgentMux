func keyCommand(_ arguments: [String]) throws -> Int32 {
    guard let subcommand = arguments.first else {
        throw AgentMuxError("Usage: am key <ls|set|rm> [<name>]")
    }
    let rest = Array(arguments.dropFirst())
    switch subcommand {
    case "ls":
        guard rest.isEmpty else {
            throw AgentMuxError("Usage: am key ls")
        }
        return try keyListCommand()
    case "set":
        guard rest.count <= 1 else {
            throw AgentMuxError("Usage: am key set [<name>]")
        }
        return try keySetCommand(name: rest.first)
    case "rm":
        guard rest.count <= 1 else {
            throw AgentMuxError("Usage: am key rm [<name>]")
        }
        return try keyRemoveCommand(name: rest.first)
    default:
        throw AgentMuxError("Usage: am key <ls|set|rm> [<name>]")
    }
}
