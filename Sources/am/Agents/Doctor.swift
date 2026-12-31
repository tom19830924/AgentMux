import Darwin
import Foundation

/// Read-only pre-launch health check for local tools, project configuration,
/// key safety, and optional per-agent add-ons.
enum Doctor {
    private static let sensitiveGitPaths = [
        ".agentmux/secrets.json",
        ".agentmux/state.json",
    ]

    static func run(
        from startDirectory: String = FileManager.default.currentDirectoryPath,
        probe: ToolProbe = .live,
        homeDirectory: String = GlobalRulesStore.defaultHomeDirectory
    ) -> DoctorReport {
        let paths = ProjectPaths.discover(from: startDirectory)

        var loadedConfig: GatewayFile?
        var configError: AgentMuxError?
        if let paths {
            do {
                loadedConfig = try GatewayStore.load(paths.configFile)
            } catch let error as AgentMuxError {
                configError = error
            } catch {
                configError = AgentMuxError("\(error)")
            }
        }

        let usedAgents: Set<Agent> = {
            guard let config = loadedConfig else { return [] }
            var result = Set<Agent>()
            for gateway in config.gateways {
                for agent in Agent.allCases where gateway.bindings[agent.id] != nil {
                    result.insert(agent)
                }
            }
            return result
        }()

        let (toolsSection, agentStatuses) = checkTools(
            probe: probe,
            usedAgents: usedAgents,
            hasProject: paths != nil
        )

        guard let paths else {
            let projectSection = checkMissingProject(from: startDirectory)
            return DoctorReport(projectHeader: nil, sections: [toolsSection, projectSection])
        }

        let projectSection = checkProject(
            paths: paths,
            startDirectory: startDirectory,
            loadedConfig: loadedConfig,
            configError: configError,
            probe: probe
        )

        let addonsSection = checkAddOns(
            paths: paths,
            startDirectory: startDirectory,
            agentStatuses: agentStatuses,
            homeDirectory: homeDirectory
        )

        return DoctorReport(
            projectHeader: displayPath(paths.directory, relativeTo: startDirectory),
            sections: [toolsSection, projectSection, addonsSection]
        )
    }

    // MARK: - Tools

    private static func checkTools(
        probe: ToolProbe,
        usedAgents: Set<Agent>,
        hasProject: Bool
    ) -> (DoctorReport.Section, [Agent: ToolProbe.CommandStatus]) {
        var agentStatuses: [Agent: ToolProbe.CommandStatus] = [:]
        for agent in Agent.allCases {
            if let status = probe.probeCommand(agent.command) {
                agentStatuses[agent] = status
            }
        }

        var checks: [DoctorReport.Check] = []
        for agent in Agent.allCases {
            if let status = agentStatuses[agent] {
                checks.append(.init(
                    severity: .ok,
                    name: agent.id,
                    detail: formatCommandStatus(status)
                ))
            } else if usedAgents.contains(agent) {
                checks.append(.init(
                    severity: .fail,
                    name: agent.id,
                    detail: "not found on PATH (configured in gateways.json)",
                    hint: "Install \(agent.displayName) or remove \(agent.id) from gateways.json with `am delete`"
                ))
            } else {
                let detail = hasProject
                    ? "not installed (not used in this project)"
                    : "not installed"
                checks.append(.init(severity: .info, name: agent.id, detail: detail))
            }
        }

        if agentStatuses.isEmpty, usedAgents.isEmpty {
            let names = Agent.allCases.map(\.id).joined(separator: ", ")
            checks.append(.init(
                severity: .warn,
                name: "agents",
                detail: "no supported agent CLI found on PATH",
                hint: "Install at least one of: \(names)"
            ))
        }

        return (DoctorReport.Section(title: "Tools", checks: checks), agentStatuses)
    }

    private static func formatCommandStatus(_ status: ToolProbe.CommandStatus) -> String {
        if let version = status.version {
            return "\(version) (\(status.resolvedPath))"
        }
        return "installed (\(status.resolvedPath))"
    }

    // MARK: - Project

    private static func checkMissingProject(from startDirectory: String) -> DoctorReport.Section {
        let here = ProjectPaths(root: startDirectory)
        let check: DoctorReport.Check
        if FileManager.default.fileExists(atPath: here.legacyYAMLFile) {
            check = .init(
                severity: .fail,
                name: "project",
                detail: "found legacy .agentmux/gateways.yaml",
                hint: "This version reads gateways.json. Run `am init` to set it up again."
            )
        } else {
            check = .init(
                severity: .warn,
                name: "project",
                detail: "no .agentmux/gateways.json in this directory or above it",
                hint: "Run `am init` in your project root to initialize AgentMux"
            )
        }
        return DoctorReport.Section(title: "Project", checks: [check])
    }

    private static func checkProject(
        paths: ProjectPaths,
        startDirectory: String,
        loadedConfig: GatewayFile?,
        configError: AgentMuxError?,
        probe: ToolProbe
    ) -> DoctorReport.Section {
        var checks: [DoctorReport.Check] = []

        if let config = loadedConfig {
            if config.gateways.isEmpty {
                checks.append(.init(
                    severity: .info,
                    name: "gateways.json",
                    detail: "valid (v\(GatewayFile.currentVersion), 0 gateways)",
                    hint: "Run `am add` to add a gateway"
                ))
            } else {
                let noun = config.gateways.count == 1 ? "gateway" : "gateways"
                checks.append(.init(
                    severity: .ok,
                    name: "gateways.json",
                    detail: "valid (v\(GatewayFile.currentVersion), \(config.gateways.count) \(noun))"
                ))
            }
        } else if let configError {
            checks.append(.init(
                severity: .fail,
                name: "gateways.json",
                detail: configError.message,
                hint: configError.hint
            ))
        }

        let (secretsCheck, storedSecretNames, secretsReadable) = checkSecretsFile(
            paths.secretsFile,
            relativeTo: startDirectory
        )
        checks.append(secretsCheck)

        if let config = loadedConfig, secretsReadable {
            checks.append(contentsOf: checkKeysAndLaunches(
                config: config,
                storedSecretNames: storedSecretNames,
                paths: paths
            ))
        }

        if let stateCheck = checkStateFile(paths.stateFile, relativeTo: startDirectory) {
            checks.append(stateCheck)
        }

        checks.append(contentsOf: checkGitIgnore(paths: paths, probe: probe))

        return DoctorReport.Section(title: "Project", checks: checks)
    }

    private static func checkSecretsFile(
        _ file: String,
        relativeTo base: String
    ) -> (check: DoctorReport.Check, storedNames: Set<String>, readable: Bool) {
        guard entryExists(atPath: file) else {
            return (.init(severity: .info, name: "secrets.json", detail: "not created yet"), [], true)
        }

        let secrets: [String: String]
        do {
            secrets = try SecretStore.load(file)
        } catch let error as AgentMuxError {
            return (.init(severity: .fail, name: "secrets.json", detail: error.message, hint: error.hint), [], false)
        } catch {
            return (.init(severity: .fail, name: "secrets.json", detail: "\(error)"), [], false)
        }

        let storedNames = Set(secrets.keys)
        if let mode = filePermissions(atPath: file), mode != 0o600 {
            let shown = displayPath(file, relativeTo: base)
            return (
                .init(
                    severity: .warn,
                    name: "secrets.json",
                    detail: "permissions are \(octalMode(mode)) (expected 0600)",
                    hint: "Run `chmod 600 \(shown)`"
                ),
                storedNames,
                true
            )
        }

        return (.init(severity: .ok, name: "secrets.json", detail: "valid JSON, permissions 0600"), storedNames, true)
    }

    private static func checkKeysAndLaunches(
        config: GatewayFile,
        storedSecretNames: Set<String>,
        paths: ProjectPaths
    ) -> [DoctorReport.Check] {
        var checks: [DoctorReport.Check] = []
        let catalog = SecretCatalog(config: config, storedNames: storedSecretNames)
        let missing = catalog.entries.filter { !$0.isStored }.map(\.name)
        let referencedStored = catalog.entries.filter { $0.isStored && $0.isReferenced }
        let unused = catalog.entries.filter { $0.isStored && !$0.isReferenced }.map(\.name)

        if !missing.isEmpty {
            let noun = missing.count == 1 ? "key" : "keys"
            checks.append(.init(
                severity: .fail,
                name: "keys",
                detail: "missing referenced \(noun): \(missing.joined(separator: ", "))",
                hint: "Run `am key set \(missing[0])` to store the missing key"
            ))
        } else if !referencedStored.isEmpty {
            let noun = referencedStored.count == 1 ? "key" : "keys"
            checks.append(.init(
                severity: .ok,
                name: "keys",
                detail: "all \(referencedStored.count) referenced \(noun) present"
            ))
        } else {
            checks.append(.init(severity: .info, name: "keys", detail: "no keys referenced"))
        }

        if !unused.isEmpty {
            let noun = unused.count == 1 ? "key" : "keys"
            checks.append(.init(
                severity: .info,
                name: "unused keys",
                detail: "\(unused.count) stored \(noun) not referenced: \(unused.joined(separator: ", "))",
                hint: "Run `am key rm` to remove unused keys"
            ))
        }

        for gateway in config.gateways {
            for agent in Agent.allCases where gateway.bindings[agent.id] != nil {
                let referenced = catalog.referenced(byGateway: gateway.id, agentID: agent.id)
                guard referenced.allSatisfy(\.isStored) else { continue }
                do {
                    _ = try LaunchPlan(agent: agent, gateway: gateway, paths: paths, passthroughArguments: [])
                } catch let error as AgentMuxError {
                    checks.append(.init(
                        severity: .fail,
                        name: "launch (\(gateway.id)/\(agent.id))",
                        detail: error.message,
                        hint: error.hint
                    ))
                } catch {
                    checks.append(.init(
                        severity: .fail,
                        name: "launch (\(gateway.id)/\(agent.id))",
                        detail: "\(error)"
                    ))
                }
            }
        }

        return checks
    }

    private static func checkStateFile(_ file: String, relativeTo base: String) -> DoctorReport.Check? {
        guard entryExists(atPath: file) else { return nil }
        let shown = displayPath(file, relativeTo: base)

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
              (try? JSONDecoder().decode(LaunchState.self, from: data)) != nil
        else {
            return .init(
                severity: .warn,
                name: "state.json",
                detail: "cannot parse JSON (will be ignored on launch)",
                hint: "Delete \(shown) to reset saved gateway selections"
            )
        }

        if let mode = filePermissions(atPath: file), mode != 0o600 {
            return .init(
                severity: .warn,
                name: "state.json",
                detail: "permissions are \(octalMode(mode)) (expected 0600)",
                hint: "Run `chmod 600 \(shown)`"
            )
        }

        return .init(severity: .ok, name: "state.json", detail: "valid JSON, permissions 0600")
    }

    private static func checkGitIgnore(paths: ProjectPaths, probe: ToolProbe) -> [DoctorReport.Check] {
        switch probe.inspectGitFiles(sensitiveGitPaths, paths.root) {
        case .notAGitRepository:
            return [.init(severity: .info, name: "git", detail: "not a Git repository (skipped .gitignore check)")]
        case .unavailable:
            return [.init(severity: .info, name: "git", detail: "git unavailable (skipped .gitignore check)")]
        case let .inspected(statuses):
            let tracked = sensitiveGitPaths.filter { statuses[$0] == .tracked }
            let notIgnored = sensitiveGitPaths.filter { statuses[$0] == .notIgnored }

            var checks: [DoctorReport.Check] = []
            if !tracked.isEmpty {
                checks.append(.init(
                    severity: .fail,
                    name: "git",
                    detail: "sensitive file(s) tracked by Git: \(tracked.joined(separator: ", "))",
                    hint: "Run `git rm --cached \(tracked.joined(separator: " "))` and add them to .gitignore"
                ))
            }
            if !notIgnored.isEmpty {
                checks.append(.init(
                    severity: .warn,
                    name: "git",
                    detail: "not ignored by .gitignore: \(notIgnored.joined(separator: ", "))",
                    hint: "Add \(notIgnored.joined(separator: " and ")) to .gitignore"
                ))
            }
            if checks.isEmpty {
                checks.append(.init(
                    severity: .ok,
                    name: "git",
                    detail: ".agentmux/secrets.json and .agentmux/state.json are ignored"
                ))
            }
            return checks
        }
    }

    // MARK: - Add-ons

    private static func checkAddOns(
        paths: ProjectPaths,
        startDirectory: String,
        agentStatuses: [Agent: ToolProbe.CommandStatus],
        homeDirectory: String
    ) -> DoctorReport.Section {
        var checks: [DoctorReport.Check] = []

        for agent in Agent.allCases {
            checks.append(contentsOf: checkStatusLine(
                for: agent,
                paths: paths,
                startDirectory: startDirectory,
                agentStatus: agentStatuses[agent]
            ))
            checks.append(checkGlobalRules(
                for: agent,
                paths: paths,
                startDirectory: startDirectory,
                homeDirectory: homeDirectory
            ))
        }

        return DoctorReport.Section(title: "Add-ons", checks: checks)
    }

    private static func checkStatusLine(
        for agent: Agent,
        paths: ProjectPaths,
        startDirectory: String,
        agentStatus: ToolProbe.CommandStatus?
    ) -> [DoctorReport.Check] {
        let scriptPath = paths.statusLineFile(for: agent)
        let label = "\(agent.id) statusline"
        let shown = displayPath(scriptPath, relativeTo: startDirectory)

        var info = stat()
        guard lstat(scriptPath, &info) == 0 else {
            if errno == ENOENT {
                return [.init(severity: .info, name: label, detail: "not configured")]
            }
            return [.init(
                severity: .fail,
                name: label,
                detail: "cannot inspect \(shown): \(String(cString: strerror(errno)))"
            )]
        }

        guard ProjectFile.isRegularFile(atPath: scriptPath) else {
            return [.init(
                severity: .fail,
                name: label,
                detail: "\(shown) is not a regular file",
                hint: "Remove or rename it, then run `am statusline \(agent.id)`"
            )]
        }

        let executable = access(scriptPath, X_OK) == 0
        var issues: [DoctorReport.Check] = []

        if !executable {
            issues.append(.init(
                severity: agent.requiresExecutableStatusLine ? .fail : .warn,
                name: label,
                detail: "\(shown) is not executable",
                hint: "Run `chmod +x \(shown)`"
            ))
        }

        if let minimum = agent.minimumStatusLineVersion, let status = agentStatus {
            if let actual = status.version {
                if actual < minimum {
                    issues.append(.init(
                        severity: .warn,
                        name: label,
                        detail: "\(agent.id) \(actual) is older than \(minimum) required for statusline MCP",
                        hint: "Upgrade \(agent.displayName) to \(minimum) or newer"
                    ))
                }
            } else {
                issues.append(.init(
                    severity: .warn,
                    name: label,
                    detail: "could not verify \(agent.id) version (statusline MCP requires \(minimum)+)",
                    hint: "Run `\(agent.command) --version` to confirm \(agent.displayName) is \(minimum)+"
                ))
            }
        }

        if !issues.isEmpty {
            return issues
        }

        if let minimum = agent.minimumStatusLineVersion, let actual = agentStatus?.version {
            return [.init(
                severity: .ok,
                name: label,
                detail: "\(shown) (executable, \(agent.id) \(actual) >= \(minimum))"
            )]
        }

        return [.init(severity: .ok, name: label, detail: "\(shown) (executable)")]
    }

    private static func checkGlobalRules(
        for agent: Agent,
        paths: ProjectPaths,
        startDirectory: String,
        homeDirectory: String
    ) -> DoctorReport.Check {
        let label = "\(agent.id) global-rules"
        let displayHome = agent.globalRulesLocation.displayHomePath

        switch GlobalRulesStore.inspect(for: agent, in: paths, homeDirectory: homeDirectory) {
        case .notLinked:
            return .init(severity: .info, name: label, detail: "not linked")
        case let .valid(linkPath, _):
            return .init(
                severity: .ok,
                name: label,
                detail: "\(displayPath(linkPath, relativeTo: startDirectory)) -> \(displayHome)"
            )
        case let .notASymlink(linkPath):
            return .init(
                severity: .fail,
                name: label,
                detail: "\(displayPath(linkPath, relativeTo: startDirectory)) is not a symlink",
                hint: "Remove or rename it, then run `am global-rules \(agent.id)`"
            )
        case let .wrongTarget(linkPath, actualTarget, _):
            return .init(
                severity: .fail,
                name: label,
                detail: "\(displayPath(linkPath, relativeTo: startDirectory)) points to \(actualTarget) (expected \(displayHome))",
                hint: "Remove the symlink and run `am global-rules \(agent.id)`"
            )
        case let .brokenTarget(linkPath, _):
            return .init(
                severity: .fail,
                name: label,
                detail: "\(displayPath(linkPath, relativeTo: startDirectory)) target \(displayHome) is missing or not a regular file",
                hint: "Run `am global-rules \(agent.id)` to recreate \(displayHome)"
            )
        case let .unreadable(linkPath, reason):
            return .init(
                severity: .fail,
                name: label,
                detail: "cannot inspect \(displayPath(linkPath, relativeTo: startDirectory)): \(reason)"
            )
        }
    }

    // MARK: - Helpers

    private static func entryExists(atPath path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 || errno != ENOENT
    }

    private static func filePermissions(atPath path: String) -> mode_t? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return info.st_mode & 0o777
    }

    private static func octalMode(_ mode: mode_t) -> String {
        let raw = String(mode, radix: 8)
        if raw.count >= 4 { return raw }
        return String(repeating: "0", count: 4 - raw.count) + raw
    }

    private static func displayPath(_ path: String, relativeTo base: String) -> String {
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}
