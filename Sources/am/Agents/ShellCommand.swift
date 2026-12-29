import Foundation

enum ShellCommand {
    /// Quotes a string for a single shell command handed to an agent.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The command Claude Code runs to fetch a key. It re-invokes this binary,
    /// so the key is read from `secrets.json` on demand.
    static func secretHelper(secretsFile: String, name: String) -> String {
        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return [executable, "secret", "get", "--file", secretsFile, name]
            .map(quote)
            .joined(separator: " ")
    }
}
