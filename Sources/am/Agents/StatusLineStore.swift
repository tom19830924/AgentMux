import Darwin
import Foundation

/// Manages per-project status line scripts under `.agentmux/<agent>/statusline.sh`.
enum StatusLineStore {
    enum InstallOutcome: Equatable {
        case created(String)
        case alreadyExists(String)
    }

    static let supportedAgents: [Agent] = Agent.allCases

    static func templateData(for agent: Agent) -> Data {
        agent.statusLineTemplate
    }

    /// Writes the built-in status line script to `.agentmux/<agent>/statusline.sh`
    /// if absent. Existing files are never overwritten.
    static func install(for agent: Agent, in paths: ProjectPaths) throws -> InstallOutcome {
        let template = templateData(for: agent)
        let targetFile = paths.statusLineFile(for: agent)

        var info = stat()
        if lstat(targetFile, &info) == 0 {
            if ProjectFile.isRegularFile(atPath: targetFile) {
                return .alreadyExists(targetFile)
            }
            throw AgentMuxError(
                "\(relativeToCurrentDirectory(targetFile)) already exists and is not a regular file",
                hint: "Remove or rename it, then run `am statusline \(agent.id)` again"
            )
        } else if errno != ENOENT {
            throw AgentMuxError(
                "Cannot inspect \(relativeToCurrentDirectory(targetFile))",
                hint: String(cString: strerror(errno))
            )
        }

        let agentDir = paths.agentDirectory(for: agent)
        do {
            try FileManager.default.createDirectory(
                atPath: agentDir,
                withIntermediateDirectories: true
            )
        } catch {
            throw AgentMuxError(
                "Cannot create \(relativeToCurrentDirectory(agentDir))",
                hint: error.localizedDescription
            )
        }

        try ProjectFile.write(template, to: targetFile, mode: 0o755, createOnly: true)
        return .created(targetFile)
    }
}
