import Darwin
import Foundation
import Testing

@testable import am

@Suite("SemanticVersion")
struct SemanticVersionTests {
    @Test("Parses three-part and two-part versions from realistic CLI output")
    func parsesVersions() {
        #expect(SemanticVersion.parse(from: "codex-cli 0.171.0") == SemanticVersion(major: 0, minor: 171, patch: 0))
        #expect(SemanticVersion.parse(from: "2.1.19 (Claude Code)") == SemanticVersion(major: 2, minor: 1, patch: 19))
        #expect(SemanticVersion.parse(from: "v1.6.2-beta.1") == SemanticVersion(major: 1, minor: 6, patch: 2))
        #expect(SemanticVersion.parse(from: "jq-1.7.1") == SemanticVersion(major: 1, minor: 7, patch: 1))
        #expect(SemanticVersion.parse(from: "jq-1.7") == SemanticVersion(major: 1, minor: 7, patch: 0))
        #expect(SemanticVersion.parse(from: "no version") == nil)
        #expect(SemanticVersion.parse(from: "error 404") == nil)
    }

    @Test("Compares major, minor, and patch in order")
    func comparesVersions() {
        let v0_170_9 = SemanticVersion(major: 0, minor: 170, patch: 9)
        let v0_171_0 = SemanticVersion(major: 0, minor: 171, patch: 0)
        let v0_171_1 = SemanticVersion(major: 0, minor: 171, patch: 1)
        let v1_0_0 = SemanticVersion(major: 1, minor: 0, patch: 0)

        #expect(v0_170_9 < v0_171_0)
        #expect(v0_171_0 < v0_171_1)
        #expect(v0_171_1 < v1_0_0)
        #expect(!(v0_171_0 < v0_171_0))
    }
}

@Suite("am doctor")
struct DoctorTests {
    private func fakeProbe(
        commands: [String: ToolProbe.CommandStatus],
        git: ToolProbe.GitInspection = .notAGitRepository
    ) -> ToolProbe {
        ToolProbe(
            probeCommand: { command in
                if let direct = commands[command] { return direct }
                let base = (command as NSString).lastPathComponent
                return commands[base]
            },
            inspectGitFiles: { _, _ in git }
        )
    }

    private func commandStatus(_ name: String, version: String?) -> ToolProbe.CommandStatus {
        ToolProbe.CommandStatus(
            resolvedPath: "/usr/local/bin/\(name)",
            versionText: version,
            version: version.flatMap(SemanticVersion.parse(from:))
        )
    }

    private func check(named name: String, in report: DoctorReport) -> DoctorReport.Check? {
        report.allChecks.first { $0.name == name }
    }

    private func writeExecutableStub(at path: String, script: String) throws {
        try Data(script.utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    private func runGit(_ arguments: [String], in directory: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test("Installing only one CLI (agy) passes with zero errors and zero warnings when only agy is configured")
    func singleInstalledCLIAgyOnlyPasses() throws {
        let gateway = try connectedGateway(
            id: "my-agy",
            baseURL: "https://gateway.example.com",
            secretName: "agy_key",
            agents: [.agy]
        )
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [gateway]),
            secrets: ["agy_key": "sk-super-secret-agy-token"]
        )
        let probe = fakeProbe(
            commands: ["agy": commandStatus("agy", version: "1.6.1")],
            git: .inspected([
                ".agentmux/secrets.json": .ignored,
                ".agentmux/state.json": .ignored,
            ])
        )

        let report = Doctor.run(from: paths.root, probe: probe, homeDirectory: try scratchDirectory())
        #expect(!report.hasFailures)
        #expect(report.warningCount == 0)
        #expect(check(named: "agy", in: report)?.severity == .ok)
        #expect(check(named: "claude", in: report)?.severity == .info)
        #expect(check(named: "codex", in: report)?.severity == .info)
        #expect(check(named: "jq", in: report) == nil)
        #expect(check(named: "agents", in: report) == nil)

        let rendered = DoctorRenderer.render(report)
        #expect(!rendered.contains("sk-super-secret-agy-token"))
        #expect(rendered.contains("Summary: 0 errors, 0 warnings"))
    }

    @Test("Missing CLI that is bound in gateways.json fails")
    func missingBoundCLIFails() throws {
        let gateway = try connectedGateway(
            id: "my-agy",
            baseURL: "https://gateway.example.com",
            secretName: "agy_key",
            agents: [.agy, .claude]
        )
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [gateway]),
            secrets: ["agy_key": "sk-value"]
        )
        let probe = fakeProbe(commands: ["agy": commandStatus("agy", version: "1.6.1")])

        let report = Doctor.run(from: paths.root, probe: probe, homeDirectory: try scratchDirectory())
        #expect(report.hasFailures)
        #expect(check(named: "agy", in: report)?.severity == .ok)
        #expect(check(named: "claude", in: report)?.severity == .fail)
        #expect(check(named: "codex", in: report)?.severity == .info)
    }

    @Test("Having no supported agent CLI installed warns when no project agents are bound")
    func noAgentCLIsInstalledWarns() throws {
        let empty = try scratchDirectory()
        let report = Doctor.run(from: empty, probe: fakeProbe(commands: [:]), homeDirectory: try scratchDirectory())

        #expect(!report.hasFailures)
        #expect(check(named: "agents", in: report)?.severity == .warn)
        #expect(check(named: "project", in: report)?.severity == .warn)
    }

    @Test("Legacy gateways.yaml without gateways.json fails with upgrade hint")
    func legacyYAMLProjectFails() throws {
        let root = try scratchDirectory()
        let paths = ProjectPaths(root: root)
        try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
        try Data("gateways: []\n".utf8).write(to: URL(fileURLWithPath: paths.legacyYAMLFile))

        let probe = fakeProbe(commands: ["agy": commandStatus("agy", version: "1.6.0")])
        let report = Doctor.run(from: root, probe: probe, homeDirectory: try scratchDirectory())

        #expect(report.hasFailures)
        let project = check(named: "project", in: report)
        #expect(project?.severity == .fail)
        #expect(project?.detail.contains("gateways.yaml") == true)
        #expect(project?.hint?.contains("am init") == true)
    }

    @Test("Reports missing keys, unused keys, loose permissions, and never reveals secret values")
    func checksSecretsPermissionsAndKeyIntegrity() throws {
        let secretValue = "sk-do-not-leak-this-value-999"
        let gateway = try connectedGateway(
            id: "alpha",
            baseURL: "https://api.example.com",
            secretName: "missing_key",
            agents: [.agy]
        )
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [gateway]),
            secrets: ["orphan_key": secretValue]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths.secretsFile)

        // Also create state.json with loose permissions.
        try Data("{\"lastGateway\":{\"agy\":\"alpha\"}}\n".utf8)
            .write(to: URL(fileURLWithPath: paths.stateFile))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths.stateFile)

        let probe = fakeProbe(commands: ["agy": commandStatus("agy", version: "1.6.0")])
        let report = Doctor.run(from: paths.root, probe: probe, homeDirectory: try scratchDirectory())

        #expect(report.hasFailures)
        #expect(check(named: "secrets.json", in: report)?.severity == .warn)
        #expect(check(named: "secrets.json", in: report)?.detail.contains("0644") == true)
        #expect(check(named: "state.json", in: report)?.severity == .warn)
        #expect(check(named: "keys", in: report)?.severity == .fail)
        #expect(check(named: "keys", in: report)?.detail.contains("missing_key") == true)
        #expect(check(named: "unused keys", in: report)?.severity == .info)
        #expect(check(named: "unused keys", in: report)?.detail.contains("orphan_key") == true)
        #expect(check(named: "unused keys", in: report)?.hint?.contains("am key rm") == true)

        let rendered = DoctorRenderer.render(report)
        #expect(!rendered.contains(secretValue))
    }

    @Test("Detects launch assembly errors such as secret markers in args without leaking key values")
    func detectsLaunchAssemblyLeakError() throws {
        let secretValue = "sk-never-show-in-doctor"
        let leaky = Gateway(id: "bad", label: nil, agents: [
            "agy": AgentConfig(args: ["--api-key", "${secret:bad_key}"]),
        ])
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [leaky]),
            secrets: ["bad_key": secretValue]
        )
        let probe = fakeProbe(commands: ["agy": commandStatus("agy", version: "1.6.0")])
        let report = Doctor.run(from: paths.root, probe: probe, homeDirectory: try scratchDirectory())

        #expect(report.hasFailures)
        let launchCheck = check(named: "launch (bad/agy)", in: report)
        #expect(launchCheck?.severity == .fail)
        #expect(launchCheck?.detail.contains("command line") == true)
        #expect(!DoctorRenderer.render(report).contains(secretValue))
    }

    @Test("Checks Git ignore and tracking status for sensitive files")
    func checksGitSafety() throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [try officialGateway(.agy)]),
            secrets: [:]
        )
        let agyOnly = ["agy": commandStatus("agy", version: "1.6.0")]

        let unignoredReport = Doctor.run(
            from: paths.root,
            probe: fakeProbe(
                commands: agyOnly,
                git: .inspected([
                    ".agentmux/secrets.json": .notIgnored,
                    ".agentmux/state.json": .ignored,
                ])
            ),
            homeDirectory: try scratchDirectory()
        )
        #expect(!unignoredReport.hasFailures)
        #expect(check(named: "git", in: unignoredReport)?.severity == .warn)
        #expect(check(named: "git", in: unignoredReport)?.detail.contains(".agentmux/secrets.json") == true)

        let trackedReport = Doctor.run(
            from: paths.root,
            probe: fakeProbe(
                commands: agyOnly,
                git: .inspected([
                    ".agentmux/secrets.json": .tracked,
                    ".agentmux/state.json": .ignored,
                ])
            ),
            homeDirectory: try scratchDirectory()
        )
        #expect(trackedReport.hasFailures)
        #expect(check(named: "git", in: trackedReport)?.severity == .fail)
        #expect(check(named: "git", in: trackedReport)?.detail.contains("tracked") == true)
    }

    @Test("Checks statusline permissions and Codex 0.171.0 minimum version")
    func checksStatusLinePermissionsAndCodexVersion() throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [try officialGateway(.codex), try officialGateway(.agy)]),
            secrets: [:]
        )
        _ = try StatusLineStore.install(for: .codex, in: paths)
        _ = try StatusLineStore.install(for: .agy, in: paths)

        // Strip +x from agy statusline (required) and codex statusline (warn only).
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths.statusLineFile(for: .agy))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths.statusLineFile(for: .codex))

        // Old Codex (0.170.9).
        let oldProbe = fakeProbe(commands: [
            "agy": commandStatus("agy", version: "1.6.0"),
            "codex": commandStatus("codex", version: "codex-cli 0.170.9"),
        ])
        let oldReport = Doctor.run(from: paths.root, probe: oldProbe, homeDirectory: try scratchDirectory())

        #expect(oldReport.hasFailures)
        #expect(check(named: "agy statusline", in: oldReport)?.severity == .fail)

        let codexChecks = oldReport.allChecks.filter { $0.name == "codex statusline" }
        #expect(codexChecks.count == 2)
        #expect(codexChecks.allSatisfy { $0.severity == .warn })
        #expect(codexChecks.contains { $0.detail.contains("not executable") })
        #expect(codexChecks.contains { $0.detail.contains("0.171.0") })

        // Fix permissions and upgrade Codex to 0.171.0.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.statusLineFile(for: .agy))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.statusLineFile(for: .codex))
        let goodProbe = fakeProbe(commands: [
            "agy": commandStatus("agy", version: "1.6.0"),
            "codex": commandStatus("codex", version: "codex-cli 0.171.0"),
        ])
        let goodReport = Doctor.run(from: paths.root, probe: goodProbe, homeDirectory: try scratchDirectory())
        #expect(!goodReport.hasFailures)
        #expect(check(named: "agy statusline", in: goodReport)?.severity == .ok)
        #expect(check(named: "codex statusline", in: goodReport)?.severity == .ok)
    }

    @Test("Checks global-rules symlinks for valid, non-symlink, wrong-target, and dangling states")
    func checksGlobalRulesSymlinks() throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [try officialGateway(.agy)]),
            secrets: [:]
        )
        let fakeHome = try scratchDirectory()

        // agy: valid symlink via GlobalRulesStore.install
        _ = try GlobalRulesStore.install(for: .agy, in: paths, homeDirectory: fakeHome)

        // claude: regular file conflict
        try FileManager.default.createDirectory(
            atPath: paths.agentDirectory(for: .claude), withIntermediateDirectories: true
        )
        try Data("# local\n".utf8).write(to: URL(fileURLWithPath: paths.globalRulesLink(for: .claude)))

        // codex: dangling symlink pointing to missing ~/.codex/AGENTS.md
        try FileManager.default.createDirectory(
            atPath: paths.agentDirectory(for: .codex), withIntermediateDirectories: true
        )
        let missingCodexHome = Agent.codex.globalRulesLocation.userFile(in: fakeHome)
        try FileManager.default.createSymbolicLink(
            atPath: paths.globalRulesLink(for: .codex),
            withDestinationPath: missingCodexHome
        )

        let probe = fakeProbe(commands: ["agy": commandStatus("agy", version: "1.6.0")])
        let report = Doctor.run(from: paths.root, probe: probe, homeDirectory: fakeHome)

        #expect(report.hasFailures)
        #expect(check(named: "agy global-rules", in: report)?.severity == .ok)
        #expect(check(named: "claude global-rules", in: report)?.severity == .fail)
        #expect(check(named: "claude global-rules", in: report)?.detail.contains("not a symlink") == true)
        #expect(check(named: "codex global-rules", in: report)?.severity == .fail)
        #expect(check(named: "codex global-rules", in: report)?.detail.contains("missing") == true)

        // Replace codex link with a symlink pointing to an unrelated file.
        try FileManager.default.removeItem(atPath: paths.globalRulesLink(for: .codex))
        let other = (fakeHome as NSString).appendingPathComponent("other.md")
        try Data("# other\n".utf8).write(to: URL(fileURLWithPath: other))
        try FileManager.default.createSymbolicLink(
            atPath: paths.globalRulesLink(for: .codex),
            withDestinationPath: other
        )
        let wrongTargetReport = Doctor.run(from: paths.root, probe: probe, homeDirectory: fakeHome)
        #expect(check(named: "codex global-rules", in: wrongTargetReport)?.severity == .fail)
        #expect(check(named: "codex global-rules", in: wrongTargetReport)?.detail.contains("expected") == true)
    }

    @Test("Doctor is strictly read-only and never modifies or creates files")
    func doctorIsReadOnly() throws {
        let root = try scratchDirectory()
        let fakeHome = try scratchDirectory()
        let report = Doctor.run(from: root, probe: fakeProbe(commands: [:]), homeDirectory: fakeHome)

        #expect(report.warningCount >= 1)
        #expect(!FileManager.default.fileExists(atPath: ProjectPaths(root: root).directory))
        #expect((try FileManager.default.contentsOfDirectory(atPath: fakeHome)).isEmpty)
    }

    @Test("Live CLI am doctor succeeds on a healthy agy-only git project and rejects extra args")
    func liveCLIDoctorIntegration() throws {
        let gateway = try connectedGateway(
            id: "my-agy",
            baseURL: "https://gateway.example.com",
            secretName: "agy_key",
            agents: [.agy]
        )
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [gateway]),
            secrets: ["agy_key": "sk-live-cli-secret"]
        )

        // Initialize a real temporary git repo with proper .gitignore.
        try runGit(["init", "-q"], in: paths.root)
        try Data(".agentmux/secrets.json\n.agentmux/state.json\n".utf8)
            .write(to: URL(fileURLWithPath: (paths.root as NSString).appendingPathComponent(".gitignore")))

        // Provide a fake agy stub that outputs a clean version, and make claude/codex absent.
        let binDir = try scratchDirectory()
        let fakeAgy = (binDir as NSString).appendingPathComponent("agy")
        try writeExecutableStub(at: fakeAgy, script: "#!/bin/sh\necho '1.6.2'\n")
        let fakeHome = try scratchDirectory()

        let healthy = try runAm(
            ["doctor"],
            in: paths.root,
            env: [
                "HOME": fakeHome,
                "AGENTMUX_AGY_COMMAND": fakeAgy,
                "AGENTMUX_CLAUDE_COMMAND": "definitely-missing-claude-xyz",
                "AGENTMUX_CODEX_COMMAND": "definitely-missing-codex-xyz",
            ]
        )
        #expect(healthy.status == 0)
        #expect(healthy.stdout.contains("1.6.2"))
        #expect(healthy.stdout.contains("not installed (not used in this project)"))
        #expect(healthy.stdout.contains("Summary: 0 errors, 0 warnings"))
        #expect(!healthy.stdout.contains("sk-live-cli-secret"))

        // Reject extra arguments.
        let badArgs = try runAm(["doctor", "extra"], in: paths.root)
        #expect(badArgs.status == 1)
        #expect(badArgs.stderr.contains("Usage: am doctor"))

        // Missing key causes non-zero exit code.
        try SecretStore.save([:], to: paths.secretsFile)
        let failing = try runAm(
            ["doctor"],
            in: paths.root,
            env: [
                "HOME": fakeHome,
                "AGENTMUX_AGY_COMMAND": fakeAgy,
                "AGENTMUX_CLAUDE_COMMAND": "definitely-missing-claude-xyz",
                "AGENTMUX_CODEX_COMMAND": "definitely-missing-codex-xyz",
            ]
        )
        #expect(failing.status == 1)
        #expect(failing.stdout.contains("missing referenced key: agy_key"))
    }
}
