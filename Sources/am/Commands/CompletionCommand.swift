import Foundation

/// Prints a shell completion script for `am`.
func completionCommand(
    _ arguments: [String],
    executablePath: String = CommandLine.arguments.first ?? "am"
) throws -> Int32 {
    guard arguments.count == 1 else {
        throw AgentMuxError(
            "Usage: am completion zsh",
            hint: "Supported shells: zsh"
        )
    }

    let shell = arguments[0]
    guard shell == "zsh" else {
        throw AgentMuxError(
            "Unsupported shell \"\(shell)\"",
            hint: "Supported shells: zsh"
        )
    }

    Terminal.write(ZshCompletion.script(for: executablePath))
    return 0
}
