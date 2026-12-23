import Foundation
import Testing

@testable import am

@Suite("Retired Claude status line", .serialized)
struct StatusLineTests {
    private func projectWithRetiredSetting(enabled: Bool?) throws -> ProjectPaths {
        let paths = try projectFixture()
        let field = enabled.map { ",\"statusLine\":\($0)" } ?? ""
        let raw = """
        {"version":2\(field),"gateways":[{"id":"alpha","baseURL":"https://api.example.com","secretName":"alpha_key","agents":["claude","codex"]}]}
        """
        try raw.write(toFile: paths.configFile, atomically: true, encoding: .utf8)
        return paths
    }

    @Test("The retired statusLine setting never overrides the user's Claude settings", arguments: [true, false, nil] as [Bool?])
    func retiredSettingNeverOverridesClaude(enabled: Bool?) throws {
        let paths = try projectWithRetiredSetting(enabled: enabled)
        let gatewayFile = URL(fileURLWithPath: paths.configFile)
        let originalConfig = try Data(contentsOf: gatewayFile)
        let local = URL(fileURLWithPath: (paths.root as NSString).appendingPathComponent(".claude/settings.local.json"))
        let shared = local.deletingLastPathComponent().appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        let originalLocal = Data(#"{"statusLine":{"type":"command","command":"printf local"}}"#.utf8)
        let originalShared = Data(#"{"statusLine":{"type":"command","command":"printf shared"}}"#.utf8)
        try originalLocal.write(to: local)
        try originalShared.write(to: shared)

        let preview = try runAm(["-g", "alpha", "--dry-run", "claude"], in: paths.root)
        #expect(preview.status == 0)
        #expect(!preview.stdout.contains("statusLine"))
        #expect(preview.stdout.contains("alpha_key"))
        #expect(!preview.stdout.contains("sk-fixture-value"))
        let launch = try runAm(["-g", "alpha", "claude"], in: paths.root)
        #expect(launch.status == 0)
        let report = try #require(JSONSerialization.jsonObject(with: Data(launch.stdout.utf8)) as? [String: Any])
        let settings = try #require(report["settings"] as? [String: Any])
        #expect(settings["statusLine"] == nil)
        #expect(settings["apiKeyHelper"] != nil)
        #expect((settings["env"] as? [String: String])?["ANTHROPIC_BASE_URL"] == "https://api.example.com")
        #expect(try Data(contentsOf: gatewayFile) == originalConfig)
        #expect(try Data(contentsOf: local) == originalLocal)
        #expect(try Data(contentsOf: shared) == originalShared)
    }

    @Test("The retired statusLine setting is absent after saving gateways", arguments: [true, false, nil] as [Bool?])
    func retiredSettingIsNotSaved(enabled: Bool?) throws {
        let paths = try projectWithRetiredSetting(enabled: enabled)
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: secrets)
        #expect(try addCommand(paths: paths, prompter: ScriptedPrompter(["Use official login", "codex"])) == 0)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: paths.configFile))) as? [String: Any])
        #expect(Set(saved.keys) == ["version", "gateways"])
        #expect(try GatewayStore.load(paths.configFile).gateways.map(\.id) == ["alpha", "openai"])
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("The retired statusLine setting has no effect on Codex")
    func codexIsUnaffected() throws {
        let on = try runAm(["-g", "alpha", "--dry-run", "codex"], in: try projectWithRetiredSetting(enabled: true).root)
        let off = try runAm(["-g", "alpha", "--dry-run", "codex"], in: try projectWithRetiredSetting(enabled: nil).root)
        #expect(on.status == 0)
        #expect(off.status == 0)
        #expect(!on.stdout.contains("statusLine"))
        #expect(on.stdout == off.stdout)
    }
}

@Suite("Codex project status line", .serialized)
struct CodexStatusLineTests {
    private struct LaunchReport: Decodable {
        let argv: [String]
    }

    @Test("Project .codex/statusline.sh registers a session-local MCP provider for every Codex gateway",
          arguments: ["openai", "proxy-gw"])
    func injectsProjectStatusLine(gatewayID: String) throws {
        let root = URL(fileURLWithPath: try scratchDirectory())
            .appendingPathComponent("project with \"quotes\" and \\slashes")
        let paths = ProjectPaths(root: root.path)
        try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
        try GatewayStore.save(GatewayFile(gateways: [
            officialGateway(.codex),
            connectedGateway(id: "proxy-gw", baseURL: "https://api.example.com", secretName: "proxy_key", agents: [.codex]),
        ]), to: paths.configFile)
        try SecretStore.save(["proxy_key": "sk-fixture-secret"], to: paths.secretsFile)

        let before = try runAm(["-g", gatewayID, "codex"], in: paths.root)
        #expect(before.status == 0)
        let original = try JSONDecoder().decode(LaunchReport.self, from: Data(before.stdout.utf8))
        #expect(!original.argv.contains("--no-daemon"))

        let script = root.appendingPathComponent(".codex/statusline.sh")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/bash\nexit 0\n".utf8).write(to: script)
        let canonical = try #require(realpath(script.path, nil))
        defer { free(canonical) }
        let canonicalPath = String(cString: canonical)
        let escapedPath = canonicalPath.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let injected = [
            "--no-daemon",
            "-c", "mcp_servers.agentmux_footer={command=\"/bin/bash\",args=[\"\(escapedPath)\",\"--mcp\"]}",
            "-c", #"tui.status_line_provider={server="agentmux_footer",tool="statusline"}"#,
        ]
        let nested = root.appendingPathComponent("Sources/Sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let resume = ["resume", "--last"]

        let preview = try runAm(["-g", gatewayID, "--dry-run", "codex"] + resume, in: nested.path)
        #expect(preview.status == 0)
        #expect(preview.stdout.contains("tui.status_line_provider"))
        #expect(preview.stdout.contains("statusline.sh"))
        #expect(!preview.stdout.contains("sk-fixture-secret"))

        let launch = try runAm(["-g", gatewayID, "codex"] + resume, in: nested.path)
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(LaunchReport.self, from: Data(launch.stdout.utf8))
        #expect(report.argv == original.argv + injected + resume)
    }

    @Test("A directory at .codex/statusline.sh is ignored")
    func ignoresDirectoryAtStatusLinePath() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex)]))
        let script = URL(fileURLWithPath: paths.root).appendingPathComponent(".codex/statusline.sh")
        try FileManager.default.createDirectory(at: script, withIntermediateDirectories: true)
        let run = try runAm(["-g", "openai", "codex"], in: paths.root)
        #expect(run.status == 0)
        let report = try JSONDecoder().decode(LaunchReport.self, from: Data(run.stdout.utf8))
        #expect(report.argv == ["-c", #"model_provider="openai""#])
    }

    @Test("An explicit --no-daemon flag is not duplicated", arguments: [true, false])
    func preservesExplicitNoDaemon(configured: Bool) throws {
        let args = configured ? ["--no-daemon"] : []
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: ["codex": AgentConfig(args: args)]),
        ]))
        let script = URL(fileURLWithPath: paths.root).appendingPathComponent(".codex/statusline.sh")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/bash\nexit 0\n".utf8).write(to: script)
        let passthrough = configured ? [] : ["--no-daemon"]
        let run = try runAm(["-g", "alpha", "codex"] + passthrough, in: paths.root)
        #expect(run.status == 0)
        let report = try JSONDecoder().decode(LaunchReport.self, from: Data(run.stdout.utf8))
        #expect(report.argv.filter { $0 == "--no-daemon" }.count == 1)
        #expect(report.argv.contains { $0.hasPrefix("tui.status_line_provider=") })
    }
}
