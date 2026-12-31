import Darwin
import Foundation

/// Ensures an agent's user-level global rules file exists under the home
/// directory and links `.agentmux/<agent>/<fileName>` to it via symlink.
enum GlobalRulesStore {
    enum UserFileOutcome: Equatable {
        case created(String)
        case alreadyExists(String)
    }

    enum ProjectLinkOutcome: Equatable {
        case created(String)
        case alreadyLinked(String)
    }

    struct InstallOutcome: Equatable {
        let userFile: UserFileOutcome
        let projectLink: ProjectLinkOutcome
    }

    enum Inspection: Equatable {
        case notLinked
        case valid(linkPath: String, targetPath: String)
        case notASymlink(linkPath: String)
        case wrongTarget(linkPath: String, actualTarget: String, expectedTarget: String)
        case brokenTarget(linkPath: String, targetPath: String)
        case unreadable(linkPath: String, reason: String)
    }

    static let supportedAgents: [Agent] = Agent.allCases

    static var templateData: Data { BuiltinTemplates.globalRules }

    static var defaultHomeDirectory: String {
        if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty {
            return home
        }
        return NSHomeDirectory()
    }

    /// Read-only check of `.agentmux/<agent>/<fileName>` against the expected
    /// user home rules file, used by `am doctor`.
    static func inspect(
        for agent: Agent,
        in paths: ProjectPaths,
        homeDirectory: String = defaultHomeDirectory
    ) -> Inspection {
        let location = agent.globalRulesLocation
        let userFile = location.userFile(in: homeDirectory)
        let projectLink = paths.globalRulesLink(for: agent)

        var info = stat()
        guard lstat(projectLink, &info) == 0 else {
            if errno == ENOENT {
                return .notLinked
            }
            return .unreadable(linkPath: projectLink, reason: String(cString: strerror(errno)))
        }

        guard (info.st_mode & S_IFMT) == S_IFLNK else {
            return .notASymlink(linkPath: projectLink)
        }

        let rawDestination: String
        do {
            rawDestination = try FileManager.default.destinationOfSymbolicLink(atPath: projectLink)
        } catch {
            return .unreadable(linkPath: projectLink, reason: error.localizedDescription)
        }

        let matchesExpected: Bool
        do {
            matchesExpected = try symlinkPoints(from: projectLink, to: userFile)
        } catch {
            return .unreadable(linkPath: projectLink, reason: error.localizedDescription)
        }

        guard matchesExpected else {
            return .wrongTarget(linkPath: projectLink, actualTarget: rawDestination, expectedTarget: userFile)
        }

        guard ProjectFile.isRegularFile(atPath: userFile) else {
            return .brokenTarget(linkPath: projectLink, targetPath: userFile)
        }

        return .valid(linkPath: projectLink, targetPath: userFile)
    }

    /// Copies the built-in template into the agent's official user home path
    /// when absent, then creates a symlink from `.agentmux/<agent>/<fileName>`
    /// to that file. Never overwrites existing files or conflicting links.
    static func install(
        for agent: Agent,
        in paths: ProjectPaths,
        homeDirectory: String = defaultHomeDirectory
    ) throws -> InstallOutcome {
        let location = agent.globalRulesLocation
        let userFile = location.userFile(in: homeDirectory)
        let projectLink = paths.globalRulesLink(for: agent)

        let userFileExists = try inspectUserFile(at: userFile, location: location, agent: agent)
        let projectLinkAlreadyLinked = try inspectProjectLink(
            at: projectLink,
            expectedTarget: userFile,
            agent: agent
        )

        let userFileOutcome: UserFileOutcome
        if userFileExists {
            userFileOutcome = .alreadyExists(userFile)
        } else {
            let userDir = location.userDirectory(in: homeDirectory)
            do {
                try FileManager.default.createDirectory(
                    atPath: userDir,
                    withIntermediateDirectories: true
                )
            } catch {
                throw AgentMuxError(
                    "Cannot create \(userDir)",
                    hint: error.localizedDescription
                )
            }
            try ProjectFile.write(templateData, to: userFile, mode: 0o644, createOnly: true)
            userFileOutcome = .created(userFile)
        }

        let projectLinkOutcome: ProjectLinkOutcome
        if projectLinkAlreadyLinked {
            projectLinkOutcome = .alreadyLinked(projectLink)
        } else {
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

            do {
                try FileManager.default.createSymbolicLink(
                    atPath: projectLink,
                    withDestinationPath: userFile
                )
            } catch {
                throw AgentMuxError(
                    "Cannot create symlink at \(relativeToCurrentDirectory(projectLink))",
                    hint: error.localizedDescription
                )
            }
            projectLinkOutcome = .created(projectLink)
        }

        return InstallOutcome(userFile: userFileOutcome, projectLink: projectLinkOutcome)
    }

    private static func inspectUserFile(
        at path: String,
        location: GlobalRulesLocation,
        agent: Agent
    ) throws -> Bool {
        var info = stat()
        if lstat(path, &info) == 0 {
            if ProjectFile.isRegularFile(atPath: path) {
                return true
            }
            throw AgentMuxError(
                "\(location.displayHomePath) already exists and is not a regular file",
                hint: "Remove or rename it, then run `am global-rules \(agent.id)` again"
            )
        }
        if errno == ENOENT {
            return false
        }
        throw AgentMuxError(
            "Cannot inspect \(location.displayHomePath)",
            hint: String(cString: strerror(errno))
        )
    }

    private static func inspectProjectLink(
        at path: String,
        expectedTarget: String,
        agent: Agent
    ) throws -> Bool {
        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFLNK else {
                throw AgentMuxError(
                    "\(relativeToCurrentDirectory(path)) already exists and is not a symlink",
                    hint: "Remove or rename it, then run `am global-rules \(agent.id)` again"
                )
            }
            if try symlinkPoints(from: path, to: expectedTarget) {
                return true
            }
            throw AgentMuxError(
                "\(relativeToCurrentDirectory(path)) already exists and points to a different target",
                hint: "Remove or rename it, then run `am global-rules \(agent.id)` again"
            )
        }
        if errno == ENOENT {
            return false
        }
        throw AgentMuxError(
            "Cannot inspect \(relativeToCurrentDirectory(path))",
            hint: String(cString: strerror(errno))
        )
    }

    private static func symlinkPoints(from linkPath: String, to targetPath: String) throws -> Bool {
        let rawDestination = try FileManager.default.destinationOfSymbolicLink(atPath: linkPath)
        let resolvedDestination: String
        if rawDestination.hasPrefix("/") {
            resolvedDestination = rawDestination
        } else {
            let linkDir = (linkPath as NSString).deletingLastPathComponent
            resolvedDestination = (linkDir as NSString).appendingPathComponent(rawDestination)
        }
        return canonicalComparablePath(resolvedDestination) == canonicalComparablePath(targetPath)
    }

    private static func canonicalComparablePath(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if let real = realpath(standardized, nil) {
            defer { free(real) }
            return String(cString: real)
        }
        var url = URL(fileURLWithPath: standardized)
        var trailing: [String] = []
        while url.path != "/" {
            if let real = realpath(url.path, nil) {
                defer { free(real) }
                var base = URL(fileURLWithPath: String(cString: real))
                for component in trailing.reversed() {
                    base.appendPathComponent(component)
                }
                return base.path
            }
            trailing.append(url.lastPathComponent)
            url.deleteLastPathComponent()
        }
        return standardized
    }
}
