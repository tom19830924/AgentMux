import Foundation
import Testing

@testable import am

@Suite("Antigravity CLI (agy) support", .serialized)
struct AgySupportTests {
    private struct AgyReport: Decodable {
        let argv: [String]
        let env: [String: String]
        let settings: [String: String]?
    }

    @Test("agy is a recognized agent with official gateway ID google")
    func recognizesAgyAgent() throws {
        #expect(Agent.isAgent("agy"))
        let agent = try Agent.named("agy")
        #expect(agent.id == "agy")
        #expect(agent.displayName == "Antigravity CLI")
        #expect(agent.officialId == "google")
        #expect(Agent.officialAgent(forGatewayID: "google") == agent)
    }

    @Test("am init sets up official google login for agy and launches with empty modelProvider")
    func officialLoginInitAndLaunch() throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        let ui = ScriptedPrompter(["Use official login", "agy"])

        #expect(try initCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Which agent?"])

        let config = try GatewayStore.load(paths.configFile)
        let gateway = try #require(config.gateway(id: "google"))
        #expect(gateway.agents["agy"] == AgentConfig(
            settings: ["modelProvider": ""],
            args: ["--no-server"],
            env: [
                "AGY_LLM_GATEWAY_URL": "",
                "AGY_LLM_GATEWAY_API_KEY": "",
            ]
        ))

        let preview = try runAm(["-g", "google", "--dry-run", "agy", "--continue"], in: paths.root)
        #expect(preview.status == 0)
        #expect(preview.stdout.contains("--settings (passed inline; no file is written):"))
        #expect(preview.stdout.contains("\"modelProvider\" : \"\""))
        #expect(preview.stdout.contains("AGY_LLM_GATEWAY_URL ="))
        #expect(preview.stdout.contains("--no-server --continue"))
        #expect(preview.stdout.contains("Nothing was started."))

        let launch = try runAm(
            ["-g", "google", "agy", "--continue", "--model", "neon"],
            in: paths.root,
            env: [
                "AGY_LLM_GATEWAY_URL": "https://inherited.example.com",
                "AGY_LLM_GATEWAY_API_KEY": "sk-inherited",
            ]
        )
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(AgyReport.self, from: Data(launch.stdout.utf8))
        #expect(report.argv.first == "--settings")
        #expect(report.settings == ["modelProvider": ""])
        #expect(report.env["AGY_LLM_GATEWAY_URL"] == "")
        #expect(report.env["AGY_LLM_GATEWAY_API_KEY"] == "")
        #expect(Array(report.argv.dropFirst(2)) == ["--no-server", "--continue", "--model", "neon"])
        #expect(LaunchState.load(paths.stateFile).lastGateway?["agy"] == "google")
    }

    @Test("am add sets up a third-party gateway for agy with base URL and API key in env only")
    func thirdPartyGatewayAddAndLaunch() throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        let key = "sk-agy-fixture-secret-value"
        let ui = ScriptedPrompter([
            "Add a new gateway",
            "proxy-gw",
            "https://gemini-proxy.example.com",
            "Enter a new key",
            "proxy-gw_key",
            key,
            "agy",
        ])

        #expect(try initCommand(paths: paths, prompter: ui) == 0)

        let config = try GatewayStore.load(paths.configFile)
        let agy = try #require(config.gateway(id: "proxy-gw")?.agents["agy"])
        #expect(agy.settings == ["modelProvider": ""])
        #expect(agy.args == ["--no-server"])
        #expect(agy.env == [
            "AGY_LLM_GATEWAY_URL": "https://gemini-proxy.example.com",
            "AGY_LLM_GATEWAY_API_KEY": "${secret:proxy-gw_key}",
        ])

        let preview = try runAm(["-g", "proxy-gw", "--dry-run", "agy", "-p", "hello"], in: paths.root)
        #expect(preview.status == 0)
        #expect(preview.stdout.contains("AGY_LLM_GATEWAY_URL = https://gemini-proxy.example.com"))
        #expect(preview.stdout.contains("AGY_LLM_GATEWAY_API_KEY = \(SecretResolver.mask(value: key)) (secret:proxy-gw_key)"))
        #expect(preview.stdout.contains("\"modelProvider\" : \"\""))
        #expect(preview.stdout.contains("--no-server -p hello"))
        #expect(!preview.stdout.contains(key))

        let launch = try runAm(["-g", "proxy-gw", "agy", "-p", "hello"], in: paths.root)
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(AgyReport.self, from: Data(launch.stdout.utf8))
        #expect(report.argv.first == "--settings")
        #expect(report.settings == ["modelProvider": ""])
        #expect(Array(report.argv.dropFirst(2)) == ["--no-server", "-p", "hello"])
        #expect(report.env["AGY_LLM_GATEWAY_URL"] == "https://gemini-proxy.example.com")
        #expect(report.env["AGY_LLM_GATEWAY_API_KEY"] == key)
        #expect(!report.argv.joined(separator: " ").contains(key))
    }

    @Test("Keyless third-party gateway for agy sets gateway URL and clears any inherited API key")
    func keylessThirdPartyGateway() throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        let ui = ScriptedPrompter([
            "Add a new gateway",
            "local-gw",
            "http://localhost:8080",
            "No key needed",
            "agy",
        ])

        #expect(try initCommand(paths: paths, prompter: ui) == 0)

        let config = try GatewayStore.load(paths.configFile)
        let agy = try #require(config.gateway(id: "local-gw")?.agents["agy"])
        #expect(agy.settings == ["modelProvider": ""])
        #expect(agy.args == ["--no-server"])
        #expect(agy.env == [
            "AGY_LLM_GATEWAY_URL": "http://localhost:8080",
            "AGY_LLM_GATEWAY_API_KEY": "",
        ])

        let list = try runAm(["ls"], in: paths.root)
        #expect(list.status == 0)
        #expect(list.stdout.contains("agy"))
        #expect(list.stdout.contains("no key needed"))

        let launch = try runAm(
            ["-g", "local-gw", "agy"],
            in: paths.root,
            env: ["AGY_LLM_GATEWAY_API_KEY": "sk-inherited"]
        )
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(AgyReport.self, from: Data(launch.stdout.utf8))
        #expect(report.env["AGY_LLM_GATEWAY_URL"] == "http://localhost:8080")
        #expect(report.env["AGY_LLM_GATEWAY_API_KEY"] == "")
    }

    @Test("Adding agy to an existing gateway reuses its shared URL and key")
    func addAgyToExistingGateway() throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [
                connectedGateway(id: "shared-gw", baseURL: "https://api.example.com", secretName: "shared_key", agents: [.claude]),
            ]),
            secrets: ["shared_key": "sk-shared-value"]
        )
        let ui = ScriptedPrompter(["shared-gw", "agy"])
        #expect(try addCommand(paths: paths, prompter: ui) == 0)

        let gateway = try #require(GatewayStore.load(paths.configFile).gateway(id: "shared-gw"))
        #expect(gateway.agents["agy"] == AgentConfig(
            settings: ["modelProvider": ""],
            args: ["--no-server"],
            env: [
                "AGY_LLM_GATEWAY_URL": "https://api.example.com",
                "AGY_LLM_GATEWAY_API_KEY": "${secret:shared_key}",
            ]
        ))
    }

    @Test("Secret references inside agy settings are refused before expanding")
    func rejectsSecretInAgySettings() throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [
                Gateway(id: "leaky", label: nil, agents: [
                    "agy": AgentConfig(settings: ["modelProvider": "${secret:alpha_key}"]),
                ]),
            ]),
            secrets: ["alpha_key": "sk-must-not-leak"]
        )

        let run = try runAm(["-g", "leaky", "--dry-run", "agy"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("command line"))
        #expect(!run.stderr.contains("sk-must-not-leak"))
        #expect(run.stdout.isEmpty)
    }

    @Test("Gateway name google is reserved for official login")
    func googleNameIsReserved() {
        let error = GatewayInputValidation.gatewayName("google", existing: [])
        #expect(error?.contains("reserved") == true)
    }

    @Test("--help advertises agy")
    func helpListsAgy() throws {
        let run = try runAm(["--help"], in: try scratchDirectory())
        #expect(run.status == 0)
        #expect(run.stdout.contains("agy"))
        #expect(run.stdout.contains("Antigravity CLI"))
    }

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

    @Test("Project .agents/statusline.sh is injected into agy --settings for official and third-party gateways, including from subdirectories",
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

        // Without .agents/statusline.sh, no statusLine is injected.
        let beforePreview = try runAm(["-g", gatewayID, "--dry-run", "agy"], in: paths.root)
        #expect(beforePreview.status == 0)
        #expect(!beforePreview.stdout.contains("statusLine"))

        // Add .agents/statusline.sh and run from a nested subdirectory.
        let scriptPath = (paths.root as NSString).appendingPathComponent(".agents/statusline.sh")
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
        #expect(afterPreview.stdout.contains(shellQuote(resolvedScriptPath)))

        let launch = try runAm(["-g", gatewayID, "agy"], in: nested)
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(AgyStatusLineReport.self, from: Data(launch.stdout.utf8))
        #expect(report.argv.first == "--settings")
        #expect(report.settings?.modelProvider == "")
        #expect(report.settings?.statusLine == .init(
            type: "command",
            command: shellQuote(resolvedScriptPath),
            enabled: true
        ))

        // Claude and Codex are unaffected by .agents/statusline.sh.
        if gatewayID == "proxy-gw" {
            for other in ["claude", "codex"] {
                let preview = try runAm(["-g", "proxy-gw", "--dry-run", other], in: nested)
                #expect(preview.status == 0)
                #expect(!preview.stdout.contains("statusLine"))
            }
        }
    }

    @Test("A directory at .agents/statusline.sh is ignored")
    func ignoresDirectoryAtStatusLinePath() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.agy)]))
        let dirPath = (paths.root as NSString).appendingPathComponent(".agents/statusline.sh")
        try FileManager.default.createDirectory(atPath: dirPath, withIntermediateDirectories: true)

        let preview = try runAm(["-g", "google", "--dry-run", "agy"], in: paths.root)
        #expect(preview.status == 0)
        #expect(!preview.stdout.contains("statusLine"))
    }
}
