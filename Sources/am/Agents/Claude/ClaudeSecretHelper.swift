import Foundation

private let secretGetWords = ["secret", "get"]
private let claudeExtensionHelperPrefix = (["am"] + secretGetWords).joined(separator: " ") + " "

private func secretHelperArguments(secretsFile: String?, name: String) -> [String] {
    secretGetWords + (secretsFile.map { ["--file", $0] } ?? []) + [name]
}

/// The command Claude Code runs to fetch a key. It re-invokes this binary, so
/// the key is read from secrets.json on demand. The command includes its name.
func secretHelperCommand(secretsFile: String, name: String) -> String {
    let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
    return ([executable] + secretHelperArguments(secretsFile: secretsFile, name: name))
        .map(shellQuote)
        .joined(separator: " ")
}

/// The editor uses a project-relative helper so it also works after a move.
func extensionSecretHelperCommand(name: String) -> String {
    (["am"] + secretHelperArguments(secretsFile: nil, name: name))
        .map { isPlainHelperWord($0) ? $0 : shellQuote($0) }
        .joined(separator: " ")
}

/// Quotes a string for the single shell command handed to an agent.
func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Only recognise the simple command that am extension writes, not user scripts.
func isAgentMuxExtensionHelper(_ command: String) -> Bool {
    guard command.hasPrefix(claudeExtensionHelperPrefix) else { return false }
    let argument = String(command.dropFirst(claudeExtensionHelperPrefix.count))
    if isPlainHelperWord(argument) { return true }

    // Accept only the exact single-argument quoting produced by AgentMux.
    guard argument.first == "'", argument.last == "'", argument.count >= 2 else { return false }
    let name = String(argument.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
    return extensionSecretHelperCommand(name: name) == command
}

private func isPlainHelperWord(_ name: String) -> Bool {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
    return !name.isEmpty && name.rangeOfCharacter(from: allowed.inverted) == nil
}
