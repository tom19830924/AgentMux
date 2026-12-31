import Foundation

/// Prints a shell completion script or dynamic completion candidates for `am`.
func completionCommand(
    _ arguments: [String],
    executablePath: String = CommandLine.arguments.first ?? "am",
    currentDirectory: String = FileManager.default.currentDirectoryPath
) throws -> Int32 {
    guard arguments.count == 1 else {
        throw AgentMuxError(
            "Usage: am completion zsh",
            hint: "Supported shells: zsh"
        )
    }

    switch arguments[0] {
    case "zsh":
        Terminal.write(ZshCompletion.script(for: executablePath))
        return 0
    case "gateways":
        guard let paths = ProjectPaths.discover(from: currentDirectory),
              let config = try? GatewayStore.load(paths.configFile)
        else {
            return 0
        }
        let entries = ZshCompletion.gatewayEntries(from: config)
        if !entries.isEmpty {
            Terminal.write(entries)
        }
        return 0
    default:
        throw AgentMuxError(
            "Unsupported shell \"\(arguments[0])\"",
            hint: "Supported shells: zsh"
        )
    }
}
