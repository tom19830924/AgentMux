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

@Suite("Claude project status line", .serialized)
struct ClaudeStatusLineTests {
    private struct ClaudeStatusLineReport: Decodable {
        struct Settings: Decodable {
            struct StatusLine: Decodable, Equatable {
                let type: String
                let command: String
                let refreshInterval: Int
                let padding: Int
            }

            let statusLine: StatusLine?
        }

        let argv: [String]
        let settings: Settings?
    }

    @Test("Project .agentmux/claude/statusline.sh is injected into claude --settings for official and third-party gateways, including from subdirectories; .claude/statusline.sh is ignored",
          arguments: ["anthropic", "proxy-gw"])
    func injectsProjectStatusLine(gatewayID: String) throws {
        let baseRoot = try scratchDirectory()
        let spacedRoot = (baseRoot as NSString).appendingPathComponent("my project")
        let paths = ProjectPaths(root: spacedRoot)
        try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
        try GatewayStore.save(
            GatewayFile(gateways: [
                officialGateway(.claude),
                connectedGateway(id: "proxy-gw", baseURL: "https://api.example.com", secretName: "proxy_key", agents: [.claude, .codex, .agy]),
            ]),
            to: paths.configFile
        )
        try SecretStore.save(["proxy_key": "sk-fixture-secret"], to: paths.secretsFile)

        // Even if .claude/statusline.sh exists, am does not read agent-native directories.
        let agentNativeScript = (paths.root as NSString).appendingPathComponent(".claude/statusline.sh")
        try FileManager.default.createDirectory(
            atPath: (agentNativeScript as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try Data("#!/usr/bin/env bash\necho ignored\n".utf8).write(to: URL(fileURLWithPath: agentNativeScript))

        let beforePreview = try runAm(["-g", gatewayID, "--dry-run", "claude"], in: paths.root)
        #expect(beforePreview.status == 0)
        #expect(!beforePreview.stdout.contains("statusLine"))

        let scriptPath = (paths.root as NSString).appendingPathComponent(".agentmux/claude/statusline.sh")
        try FileManager.default.createDirectory(
            atPath: (scriptPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try Data("#!/usr/bin/env bash\necho ok\n".utf8).write(to: URL(fileURLWithPath: scriptPath))
        let canonical = try #require(realpath(scriptPath, nil))
        defer { free(canonical) }
        let resolvedScriptPath = String(cString: canonical)

        let nested = (paths.root as NSString).appendingPathComponent("Sources/Sub")
        try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)

        let afterPreview = try runAm(["-g", gatewayID, "--dry-run", "claude"], in: nested)
        #expect(afterPreview.status == 0)
        #expect(afterPreview.stdout.contains("\"statusLine\""))
        #expect(afterPreview.stdout.contains(ShellCommand.quote(resolvedScriptPath)))
        #expect(!afterPreview.stdout.contains("sk-fixture-secret"))

        let launch = try runAm(["-g", gatewayID, "claude"], in: nested)
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(ClaudeStatusLineReport.self, from: Data(launch.stdout.utf8))
        #expect(report.argv.first == "--settings")
        #expect(report.settings?.statusLine == .init(
            type: "command",
            command: ShellCommand.quote(resolvedScriptPath),
            refreshInterval: 10,
            padding: 0
        ))

        if gatewayID == "proxy-gw" {
            for other in ["codex", "agy"] {
                let preview = try runAm(["-g", "proxy-gw", "--dry-run", other], in: nested)
                #expect(preview.status == 0)
                #expect(!preview.stdout.contains("statusLine"))
            }
        }
    }

    @Test("A directory at .agentmux/claude/statusline.sh is ignored")
    func ignoresDirectoryAtStatusLinePath() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.claude)]))
        let dirPath = (paths.root as NSString).appendingPathComponent(".agentmux/claude/statusline.sh")
        try FileManager.default.createDirectory(atPath: dirPath, withIntermediateDirectories: true)

        let preview = try runAm(["-g", "anthropic", "--dry-run", "claude"], in: paths.root)
        #expect(preview.status == 0)
        #expect(!preview.stdout.contains("statusLine"))
    }
}

@Suite("Codex project status line", .serialized)
struct CodexStatusLineTests {
    private struct LaunchReport: Decodable {
        let argv: [String]
    }

    @Test("Project .agentmux/codex/statusline.sh registers a session-local MCP provider for every Codex gateway; .codex/statusline.sh is ignored",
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

        // Even if .codex/statusline.sh exists, am does not read agent-native directories.
        let agentNativeScript = root.appendingPathComponent(".codex/statusline.sh")
        try FileManager.default.createDirectory(at: agentNativeScript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/bash\nexit 0\n".utf8).write(to: agentNativeScript)

        let before = try runAm(["-g", gatewayID, "codex"], in: paths.root)
        #expect(before.status == 0)
        let original = try JSONDecoder().decode(LaunchReport.self, from: Data(before.stdout.utf8))
        #expect(!original.argv.contains("--no-daemon"))

        let script = root.appendingPathComponent(".agentmux/codex/statusline.sh")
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

    @Test("A directory at .agentmux/codex/statusline.sh is ignored")
    func ignoresDirectoryAtStatusLinePath() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex)]))
        let script = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/codex/statusline.sh")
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
        let script = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/codex/statusline.sh")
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

@Suite("Antigravity project status line", .serialized)
struct AgyStatusLineTests {
    private struct AgyStatusLineReport: Decodable {
        struct Settings: Decodable {
            struct StatusLine: Decodable, Equatable {
                let type: String
                let command: String
                let enabled: Bool
            }

            let modelProvider: String?
            let statusLine: StatusLine?
        }

        let argv: [String]
        let settings: Settings?
    }

    @Test("Project .agentmux/agy/statusline.sh is injected into agy --settings for official and third-party gateways, including from subdirectories; .agents/statusline.sh is ignored",
          arguments: ["google", "proxy-gw"])
    func injectsProjectStatusLine(gatewayID: String) throws {
        let baseRoot = try scratchDirectory()
        let spacedRoot = (baseRoot as NSString).appendingPathComponent("my project")
        let paths = ProjectPaths(root: spacedRoot)
        try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
        try GatewayStore.save(
            GatewayFile(gateways: [
                officialGateway(.agy),
                connectedGateway(id: "proxy-gw", baseURL: "https://api.example.com", secretName: "proxy_key", agents: [.agy, .claude, .codex]),
            ]),
            to: paths.configFile
        )
        try SecretStore.save(["proxy_key": "sk-fixture-secret"], to: paths.secretsFile)

        // Even if .agents/statusline.sh exists, am does not read agent-native directories.
        let agentNativeScript = (paths.root as NSString).appendingPathComponent(".agents/statusline.sh")
        try FileManager.default.createDirectory(
            atPath: (agentNativeScript as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try Data("#!/usr/bin/env bash\necho ignored\n".utf8).write(to: URL(fileURLWithPath: agentNativeScript))

        let beforePreview = try runAm(["-g", gatewayID, "--dry-run", "agy"], in: paths.root)
        #expect(beforePreview.status == 0)
        #expect(!beforePreview.stdout.contains("statusLine"))

        // Add .agentmux/agy/statusline.sh and run from a nested subdirectory.
        let scriptPath = (paths.root as NSString).appendingPathComponent(".agentmux/agy/statusline.sh")
        try FileManager.default.createDirectory(
            atPath: (scriptPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try Data("#!/usr/bin/env bash\necho ok\n".utf8).write(to: URL(fileURLWithPath: scriptPath))
        let canonical = try #require(realpath(scriptPath, nil))
        defer { free(canonical) }
        let resolvedScriptPath = String(cString: canonical)

        let nested = (paths.root as NSString).appendingPathComponent("Sources/Sub")
        try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)

        let afterPreview = try runAm(["-g", gatewayID, "--dry-run", "agy"], in: nested)
        #expect(afterPreview.status == 0)
        #expect(afterPreview.stdout.contains("\"statusLine\""))
        #expect(afterPreview.stdout.contains(ShellCommand.quote(resolvedScriptPath)))

        let launch = try runAm(["-g", gatewayID, "agy"], in: nested)
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(AgyStatusLineReport.self, from: Data(launch.stdout.utf8))
        #expect(report.argv.first == "--settings")
        #expect(report.settings?.modelProvider == "")
        #expect(report.settings?.statusLine == .init(
            type: "command",
            command: ShellCommand.quote(resolvedScriptPath),
            enabled: true
        ))

        // Claude and Codex are unaffected by .agentmux/agy/statusline.sh.
        if gatewayID == "proxy-gw" {
            for other in ["claude", "codex"] {
                let preview = try runAm(["-g", "proxy-gw", "--dry-run", other], in: nested)
                #expect(preview.status == 0)
                #expect(!preview.stdout.contains("statusLine"))
            }
        }
    }

    @Test("A directory at .agentmux/agy/statusline.sh is ignored")
    func ignoresDirectoryAtStatusLinePath() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.agy)]))
        let dirPath = (paths.root as NSString).appendingPathComponent(".agentmux/agy/statusline.sh")
        try FileManager.default.createDirectory(atPath: dirPath, withIntermediateDirectories: true)

        let preview = try runAm(["-g", "google", "--dry-run", "agy"], in: paths.root)
        #expect(preview.status == 0)
        #expect(!preview.stdout.contains("statusLine"))
    }
}

@Suite("Project status line scripts", .serialized)
struct StatusLineScriptTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private struct ScriptResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private func runScript(
        _ relativePath: String,
        arguments: [String] = [],
        stdin: String,
        env extra: [String: String] = [:]
    ) throws -> ScriptResult {
        let scriptURL = Self.repoRoot.appendingPathComponent(relativePath)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path] + arguments
        process.currentDirectoryURL = Self.repoRoot

        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extra {
            environment[key] = value
        }
        process.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        if let data = stdin.data(using: .utf8) {
            stdinPipe.fileHandleForWriting.write(data)
        }
        try stdinPipe.fileHandleForWriting.close()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return ScriptResult(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }

    private func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{001B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .trimmingCharacters(in: .newlines)
    }

    private func flattenCodexTree(_ node: Any) -> String {
        if let string = node as? String {
            return string
        }
        guard let dict = node as? [String: Any],
              let children = dict["children"] as? [Any] else {
            return ""
        }
        return children.map(flattenCodexTree).joined()
    }

    private func findCodexTextColor(_ node: Any, matching target: String) -> String? {
        guard let dict = node as? [String: Any] else { return nil }
        if let children = dict["children"] as? [Any] {
            if children.count == 1, let text = children[0] as? String, text == target {
                return (dict["props"] as? [String: Any])?["color"] as? String
            }
            for child in children {
                if let found = findCodexTextColor(child, matching: target) {
                    return found
                }
            }
        }
        return nil
    }

    private func parseCodexFooterTree(from stdout: String) throws -> [String: Any] {
        let line = try #require(stdout.split(separator: "\n").first.map(String.init))
        let response = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let result = try #require(response["result"] as? [String: Any])
        let contents = try #require(result["contents"] as? [[String: Any]])
        let text = try #require(contents.first?["text"] as? String)
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test("Claude statusline renders remaining 5h and 7d quota with severity colors and omits when absent")
    func claudeQuotaDisplay() throws {
        let future = Int(Date().timeIntervalSince1970) + 3600

        let bothPayload = """
        {
          "model": {"display_name": "Claude Opus 5.6"},
          "context_window": {"used_percentage": 22},
          "cost": {"total_cost_usd": 1.25},
          "rate_limits": {
            "five_hour": {"used_percentage": 18.4, "resets_at": \(future)},
            "seven_day": {"used_percentage": 9.2, "resets_at": \(future + 86400)}
          }
        }
        """
        let both = try runScript("Templates/claude/statusline.sh", stdin: bothPayload)
        #expect(both.status == 0)
        #expect(stripANSI(both.stdout).hasSuffix("│ 5h 82% · 7d 91%"))
        #expect(both.stdout.contains("\u{001B}[38;5;108m5h 82%\u{001B}[0m"))
        #expect(both.stdout.contains("\u{001B}[38;5;108m7d 91%\u{001B}[0m"))

        let lowPayload = """
        {
          "model": {"display_name": "Claude Opus 5.6"},
          "context_window": {"used_percentage": 22},
          "rate_limits": {
            "five_hour": {"used_percentage": 85, "resets_at": \(future)},
            "seven_day": {"used_percentage": 60, "resets_at": \(future + 86400)}
          }
        }
        """
        let low = try runScript("Templates/claude/statusline.sh", stdin: lowPayload)
        #expect(low.status == 0)
        #expect(stripANSI(low.stdout).hasSuffix("│ 5h 15% · 7d 40%"))
        #expect(low.stdout.contains("\u{001B}[38;5;174m5h 15%\u{001B}[0m"))
        #expect(low.stdout.contains("\u{001B}[38;5;179m7d 40%\u{001B}[0m"))

        let weeklyOnlyPayload = """
        {
          "model": {"display_name": "Claude Opus 5.6"},
          "context_window": {"used_percentage": 10},
          "rate_limits": {
            "five_hour": {"used_percentage": 80, "resets_at": 1000000000},
            "seven_day": {"used_percentage": 25, "resets_at": \(future + 86400)}
          }
        }
        """
        let weeklyOnly = try runScript("Templates/claude/statusline.sh", stdin: weeklyOnlyPayload)
        #expect(weeklyOnly.status == 0)
        #expect(stripANSI(weeklyOnly.stdout).hasSuffix("│ 7d 75%"))
        #expect(!stripANSI(weeklyOnly.stdout).contains("5h"))

        let noQuotaPayload = """
        {
          "model": {"display_name": "Claude Opus 5.6"},
          "context_window": {"used_percentage": 10},
          "cost": {"total_cost_usd": 0.5}
        }
        """
        let noQuota = try runScript("Templates/claude/statusline.sh", stdin: noQuotaPayload)
        #expect(noQuota.status == 0)
        #expect(stripANSI(noQuota.stdout).hasSuffix("0 tok ($0.50)"))
        #expect(!stripANSI(noQuota.stdout).contains("5h"))
        #expect(!stripANSI(noQuota.stdout).contains("7d"))

        // Missing display_name falls back cleanly instead of throwing a jq type error.
        let minimalPayload = #"{"model":{},"context_window":{}}"#
        let minimal = try runScript("Templates/claude/statusline.sh", stdin: minimalPayload)
        #expect(minimal.status == 0)
        #expect(stripANSI(minimal.stdout).hasPrefix("Claude │ ctx 0%"))
    }

    @Test("Antigravity statusline renders remaining 5h and 7d quota with local reset time for active model family and omits when absent")
    func agyQuotaDisplay() throws {
        let env = ["TZ": "Asia/Taipei"]
        let sharedQuota = """
        "quota": {
          "gemini-5h": {"remaining_fraction": 0.824, "reset_time": "2026-12-31T08:15:32Z", "reset_in_seconds": 10000},
          "gemini-weekly": {"remaining_fraction": 0.912, "reset_time": "2027-01-06T07:50:32.456Z", "reset_in_seconds": 400000},
          "3p-5h": {"remaining_fraction": 0.15, "reset_time": "2026-12-31T05:30:00Z", "reset_in_seconds": 5000},
          "3p-weekly": {"remaining_fraction": 0.45, "reset_in_seconds": 300000}
        }
        """

        let geminiPayload = """
        {
          "model": {"id": "gemini-4-neon", "display_name": "Gemini 4 Neon (High)"},
          "context_window": {"used_percentage": 12},
          \(sharedQuota)
        }
        """
        let gemini = try runScript("Templates/agy/statusline.sh", stdin: geminiPayload, env: env)
        #expect(gemini.status == 0)
        #expect(stripANSI(gemini.stdout).hasSuffix("│ 5h 82% (12/31 16:15) · 7d 91% (01/06 15:50)"))
        #expect(gemini.stdout.contains("\u{001B}[38;5;108m5h 82%\u{001B}[0m \u{001B}[2m(12/31 16:15)\u{001B}[0m"))
        #expect(gemini.stdout.contains("\u{001B}[38;5;108m7d 91%\u{001B}[0m \u{001B}[2m(01/06 15:50)\u{001B}[0m"))

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Taipei")
        formatter.dateFormat = "MM/dd HH:mm"

        let thirdPartyModelPayload = """
        {
          "model": {"id": "claude-opus-5-6", "display_name": "Claude Opus 5.6"},
          "context_window": {"used_percentage": 12},
          \(sharedQuota)
        }
        """
        let before = Date().timeIntervalSince1970.rounded(.down)
        let thirdParty = try runScript("Templates/agy/statusline.sh", stdin: thirdPartyModelPayload, env: env)
        let after = Date().timeIntervalSince1970.rounded(.up)
        #expect(thirdParty.status == 0)
        let expectedFallbacks = Set([before, after].map {
            formatter.string(from: Date(timeIntervalSince1970: $0 + 300000))
        })
        let strippedThirdParty = stripANSI(thirdParty.stdout)
        #expect(expectedFallbacks.contains {
            strippedThirdParty.hasSuffix("│ 5h 15% (12/31 13:30) · 7d 45% (\($0))")
        })
        #expect(thirdParty.stdout.contains("\u{001B}[38;5;174m5h 15%\u{001B}[0m \u{001B}[2m(12/31 13:30)\u{001B}[0m"))
        #expect(thirdParty.stdout.contains("\u{001B}[38;5;179m7d 45%\u{001B}[0m"))

        let weeklyOnlyPayload = """
        {
          "model": {"id": "gemini-4-hydrogen", "display_name": "Gemini 4 Hydrogen"},
          "context_window": {"used_percentage": 12},
          "quota": {
            "gemini-5h": {"remaining_fraction": 0.5, "disabled": true},
            "gemini-weekly": {"remaining_fraction": 0.73}
          }
        }
        """
        let weeklyOnly = try runScript("Templates/agy/statusline.sh", stdin: weeklyOnlyPayload)
        #expect(weeklyOnly.status == 0)
        #expect(stripANSI(weeklyOnly.stdout).hasSuffix("│ 7d 73%"))
        #expect(!stripANSI(weeklyOnly.stdout).contains("5h"))

        let noQuotaPayload = """
        {
          "model": {"id": "gemini-4-neon", "display_name": "Gemini 4 Neon"},
          "context_window": {"used_percentage": 12}
        }
        """
        let noQuota = try runScript("Templates/agy/statusline.sh", stdin: noQuotaPayload)
        #expect(noQuota.status == 0)
        #expect(stripANSI(noQuota.stdout).hasSuffix("0 tok"))
        #expect(!stripANSI(noQuota.stdout).contains("5h"))
        #expect(!stripANSI(noQuota.stdout).contains("7d"))
    }

    @Test("Codex statusline renders remaining 5h and 7d quota from rollout and live MCP state, skipping expired or absent limits")
    func codexQuotaDisplay() throws {
        let future = Int(Date().timeIntervalSince1970) + 3600
        let codexHome = URL(fileURLWithPath: try scratchDirectory())
        let sessionsDir = codexHome.appendingPathComponent("sessions/2026/12/23")
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

        let threadID = "thread-quota-test-1"
        let rolloutURL = sessionsDir.appendingPathComponent("rollout-2026-12-23T12-00-00-\(threadID).jsonl")
        let rolloutLines = [
            #"{"timestamp":"2026-12-23T04:00:00Z","type":"token_usage_record","payload":{"usage":{"input_tokens":5000,"cached_input_tokens":4000,"output_tokens":500}}}"#,
            """
            {"timestamp":"2026-12-23T04:00:01Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":18.0,"window_minutes":300,"resets_at":\(future)},"secondary":{"used_percent":62.0,"window_minutes":10080,"resets_at":\(future + 86400)}}}}
            """.trimmingCharacters(in: .whitespacesAndNewlines),
        ].joined(separator: "\n") + "\n"
        try Data(rolloutLines.utf8).write(to: rolloutURL)

        let rolloutRequest = """
        {"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":"ui://agentmux-footer/footer","_meta":{"com.openai/codex-statusline-state":{"thread":{"id":"\(threadID)","model":{"display_name":"GPT-6.2 Sol","reasoning_level":"high"},"usage":{"context":{"used_percentage":25},"total":{"total_input_tokens":5000,"cache_read_input_tokens":4000,"output_tokens":500}}}}}}}
        """.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"

        let fromRollout = try runScript(
            "Templates/codex/statusline.sh",
            arguments: ["--mcp"],
            stdin: rolloutRequest,
            env: ["CODEX_HOME": codexHome.path]
        )
        #expect(fromRollout.status == 0)
        let rolloutTree = try parseCodexFooterTree(from: fromRollout.stdout)
        let rolloutRendered = flattenCodexTree(rolloutTree)
        #expect(rolloutRendered.hasSuffix("│ 5h 82% · 7d 38%"))
        #expect(findCodexTextColor(rolloutTree, matching: "5h 82%") == "#87af87")
        #expect(findCodexTextColor(rolloutTree, matching: "7d 38%") == "#d7af5f")

        // Live MCP state rate_limits overrides rollout data and applies red color at <= 20%.
        let liveRequest = """
        {"jsonrpc":"2.0","id":2,"method":"resources/read","params":{"uri":"ui://agentmux-footer/footer","_meta":{"com.openai/codex-statusline-state":{"rate_limits":{"five_hour":{"used_percent":88,"window_duration_mins":300,"resets_at":\(future)},"secondary":{"used_percent":10,"window_duration_mins":10080,"resets_at":\(future + 86400)}},"thread":{"id":"\(threadID)","model":{"display_name":"GPT-6.2 Sol"},"usage":{"context":{"used_percentage":25}}}}}}}
        """.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"

        let fromLive = try runScript(
            "Templates/codex/statusline.sh",
            arguments: ["--mcp"],
            stdin: liveRequest,
            env: ["CODEX_HOME": codexHome.path]
        )
        #expect(fromLive.status == 0)
        let liveTree = try parseCodexFooterTree(from: fromLive.stdout)
        #expect(flattenCodexTree(liveTree).hasSuffix("│ 5h 12% · 7d 90%"))
        #expect(findCodexTextColor(liveTree, matching: "5h 12%") == "#d78787")
        #expect(findCodexTextColor(liveTree, matching: "7d 90%") == "#87af87")

        // Expired rollout primary window is ignored; weekly-only primary is labeled 7d.
        let expiredThreadID = "thread-quota-expired-2"
        let expiredRolloutURL = sessionsDir.appendingPathComponent("rollout-2026-12-23T12-01-00-\(expiredThreadID).jsonl")
        let expiredLines = """
        {"timestamp":"2026-12-23T04:01:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":90.0,"window_minutes":300,"resets_at":1000000000},"secondary":{"used_percent":30.0,"window_minutes":10080,"resets_at":\(future + 86400)}}}}
        """.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        try Data(expiredLines.utf8).write(to: expiredRolloutURL)

        let expiredRequest = """
        {"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"ui://agentmux-footer/footer","_meta":{"com.openai/codex-statusline-state":{"thread":{"id":"\(expiredThreadID)","model":{"display_name":"GPT-6.2 Sol"},"usage":{"context":{"used_percentage":25}}}}}}}
        """.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        let fromExpired = try runScript(
            "Templates/codex/statusline.sh",
            arguments: ["--mcp"],
            stdin: expiredRequest,
            env: ["CODEX_HOME": codexHome.path]
        )
        #expect(fromExpired.status == 0)
        let expiredRendered = flattenCodexTree(try parseCodexFooterTree(from: fromExpired.stdout))
        #expect(expiredRendered.hasSuffix("│ 7d 70%"))
        #expect(!expiredRendered.contains("5h"))

        // Weekly-only primary window (10080 minutes) is labeled 7d.
        let weeklyPrimaryRequest = """
        {"jsonrpc":"2.0","id":4,"method":"resources/read","params":{"uri":"ui://agentmux-footer/footer","_meta":{"com.openai/codex-statusline-state":{"rate_limits":{"primary":{"used_percent":20,"window_minutes":10080,"resets_at":\(future + 86400)}},"thread":{"id":"thread-no-rollout","model":{"display_name":"GPT-6.2 Sol"},"usage":{"context":{"used_percentage":25}}}}}}}
        """.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        let weeklyPrimary = try runScript(
            "Templates/codex/statusline.sh",
            arguments: ["--mcp"],
            stdin: weeklyPrimaryRequest,
            env: ["CODEX_HOME": codexHome.path]
        )
        #expect(weeklyPrimary.status == 0)
        let weeklyPrimaryRendered = flattenCodexTree(try parseCodexFooterTree(from: weeklyPrimary.stdout))
        #expect(weeklyPrimaryRendered.hasSuffix("│ 7d 80%"))
        #expect(!weeklyPrimaryRendered.contains("5h"))

        // Absent rate_limits (third-party gateway / API key) omits quota segment cleanly.
        let noQuotaRequest = """
        {"jsonrpc":"2.0","id":5,"method":"resources/read","params":{"uri":"ui://agentmux-footer/footer","_meta":{"com.openai/codex-statusline-state":{"thread":{"id":"thread-no-rollout","model":{"display_name":"GPT-6.2 Sol"},"usage":{"context":{"used_percentage":25}}}}}}}
        """.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        let noQuota = try runScript(
            "Templates/codex/statusline.sh",
            arguments: ["--mcp"],
            stdin: noQuotaRequest,
            env: ["CODEX_HOME": codexHome.path]
        )
        #expect(noQuota.status == 0)
        let noQuotaRendered = flattenCodexTree(try parseCodexFooterTree(from: noQuota.stdout))
        #expect(noQuotaRendered.hasSuffix("cache ?"))
        #expect(!noQuotaRendered.contains("5h"))
        #expect(!noQuotaRendered.contains("7d"))

        // Partial usage.total (e.g. missing cache_read_input_tokens) renders safely without JSON-RPC error.
        let partialUsageRequest = """
        {"jsonrpc":"2.0","id":6,"method":"resources/read","params":{"uri":"ui://agentmux-footer/footer","_meta":{"com.openai/codex-statusline-state":{"thread":{"id":"thread-no-rollout","model":{"display_name":"GPT-6.2 Sol"},"usage":{"total":{"total_input_tokens":2000,"output_tokens":500}}}}}}}
        """.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        let partialUsage = try runScript(
            "Templates/codex/statusline.sh",
            arguments: ["--mcp"],
            stdin: partialUsageRequest,
            env: ["CODEX_HOME": codexHome.path]
        )
        #expect(partialUsage.status == 0)
        let partialRendered = flattenCodexTree(try parseCodexFooterTree(from: partialUsage.stdout))
        #expect(partialRendered.contains("2k tok"))
    }
}
