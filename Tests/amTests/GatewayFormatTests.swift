import Foundation
import Testing

@testable import am

@Suite("Gateway file format")
struct GatewayFormatTests {
    private func generated(_ agent: Agent, id: String = "mixroute", baseURL: String = "https://api.mixroute.ai",
                           secretName: String? = "mixroute_key") -> AgentConfig {
        agent.buildConfig(for: .custom(gatewayID: id, baseURL: baseURL, secretName: secretName))
    }

    private func json(_ paths: ProjectPaths) throws -> [String: Any] {
        let data = try Data(contentsOf: URL(fileURLWithPath: paths.configFile))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("Custom connections preserve the exact endpoint, key handling and launch argument order",
          arguments: Agent.allCases, [true, false])
    func customConnectionBuildsExactConfig(agent: Agent, usesKey: Bool) throws {
        let baseURL = "https://api.example.com/v1/?q=hello%20world"
        let connection = GatewayConnection(baseURL: baseURL, secretName: usesKey ? "shared_key" : nil)
        let config = try connection.agentConfig(for: agent, gatewayID: "custom")

        switch agent {
        case .claude:
            #expect(config == AgentConfig(settings: [
                "ANTHROPIC_BASE_URL": baseURL,
                "ANTHROPIC_AUTH_TOKEN": usesKey ? "${secret:shared_key}" : "",
            ]))
        case .codex:
            var args = [
                "-c", "model_providers.custom.name=\"custom\"",
                "-c", "model_providers.custom.base_url=\"\(baseURL)\"",
                "-c", "model_providers.custom.wire_api=\"responses\"",
            ]
            if usesKey { args += ["-c", "model_providers.custom.env_key=\"AGENTMUX_CODEX_KEY\""] }
            args += ["-c", "model_provider=\"custom\""]
            #expect(config == AgentConfig(args: args, env: usesKey ? ["AGENTMUX_CODEX_KEY": "${secret:shared_key}"] : nil))
        case .agy:
            #expect(config == AgentConfig(
                settings: ["modelProvider": ""],
                args: ["--no-server"],
                env: [
                    "AGY_LLM_GATEWAY_URL": baseURL,
                    "AGY_LLM_GATEWAY_API_KEY": usesKey ? "${secret:shared_key}" : "",
                ]
            ))
        }
    }

    @Test("Official connections generate only the corresponding agent's login settings", arguments: Agent.allCases)
    func officialConnectionBuildsExactConfig(agent: Agent) throws {
        let connection = GatewayConnection(baseURL: nil, secretName: nil)
        let config = try connection.agentConfig(for: agent, gatewayID: agent.officialId)
        switch agent {
        case .claude:
            #expect(config == AgentConfig(settings: ["ANTHROPIC_BASE_URL": "", "ANTHROPIC_AUTH_TOKEN": ""]))
        case .codex:
            #expect(config == AgentConfig(args: ["-c", "model_provider=\"openai\""]))
        case .agy:
            #expect(config == AgentConfig(
                settings: ["modelProvider": ""],
                args: ["--no-server"],
                env: [
                    "AGY_LLM_GATEWAY_URL": "",
                    "AGY_LLM_GATEWAY_API_KEY": "",
                ]
            ))
        }
        for otherAgent in Agent.allCases where otherAgent != agent {
            #expect(throws: AgentMuxError.self) {
                try connection.agentConfig(for: otherAgent, gatewayID: agent.officialId)
            }
        }
    }

    @Test("Custom connection settings require a full URL before generating agent settings",
          arguments: [nil, "", "api.example.com", "https:example.com", "ftp://api.example.com", "file://localhost/tmp"] as [String?])
    func invalidCustomURLIsRejected(baseURL: String?) {
        let connection = GatewayConnection(baseURL: baseURL, secretName: nil)
        let error = #expect(throws: AgentMuxError.self) { try connection.agentConfig(for: .codex, gatewayID: "custom") }
        #expect(error?.message == "Gateway \"custom\" needs a valid baseURL")
    }

    @Test("Codex TOML overrides quote non-bare provider keys and escape special characters in values")
    func codexEscapesSpecialTOMLCharacters() {
        let provider = "my.gw\"a\\b"
        let baseURL = "https://api.example.com/v1?x=\"1\"&y=\\n\t"
        let config = Agent.codex.buildConfig(for: .custom(gatewayID: provider, baseURL: baseURL, secretName: "k"))

        let quotedProvider = #""my.gw\"a\\b""#
        let quotedBaseURL = #""https://api.example.com/v1?x=\"1\"&y=\\n\t""#
        #expect(config.args == [
            "-c", "model_providers.\(quotedProvider).name=\(quotedProvider)",
            "-c", "model_providers.\(quotedProvider).base_url=\(quotedBaseURL)",
            "-c", "model_providers.\(quotedProvider).wire_api=\"responses\"",
            "-c", "model_providers.\(quotedProvider).env_key=\"AGENTMUX_CODEX_KEY\"",
            "-c", "model_provider=\(quotedProvider)",
        ])
        #expect(TOML.key("my-gw_1") == "my-gw_1")
        #expect(TOML.key("") == "\"\"")
        #expect(TOML.basicString("a\u{00}\u{08}\u{0c}\u{0d}\u{0a}\u{7f}/z") == #""a\u0000\b\f\r\n\u007f/z""#)
    }

    @Test("The wizard saves one shared base URL and secret name for two agents")
    func sharedGatewayIsCompact() throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        #expect(try initCommand(paths: paths, prompter: ScriptedPrompter([
            "Add a new gateway", "mixroute", "https://api.mixroute.ai", "Enter a new key", "mixroute_key", "fixture", "claude",
        ])) == 0)
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: secrets)
        let ui = ScriptedPrompter(["mixroute", "codex"])
        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Which agent?"])

        let document = try json(paths)
        #expect(document["version"] as? Int == 2)
        let gateway = try #require((document["gateways"] as? [[String: Any]])?.first)
        #expect(Set(gateway.keys) == ["id", "baseURL", "secretName", "agents"])
        #expect(gateway["id"] as? String == "mixroute")
        #expect(gateway["baseURL"] as? String == "https://api.mixroute.ai")
        #expect(gateway["secretName"] as? String == "mixroute_key")
        #expect(gateway["agents"] as? [String] == ["claude", "codex"])
        #expect(try GatewayStore.load(paths.configFile).gateway(id: "mixroute")?.agents == [
            "claude": generated(.claude), "codex": generated(.codex),
        ])
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("Adding an agent uses the stored gateway defaults rather than another agent's override")
    func existingGatewayUsesSharedConnection() throws {
        let paths = try projectFixture(secrets: ["mixroute_key": "fixture", "other_key": "another"])
        let file = URL(fileURLWithPath: paths.configFile)
        let original = Data(#"""
        {"version":2,"gateways":[{"id":"mixroute","baseURL":"https://api.mixroute.ai","secretName":"mixroute_key",
          "agents":["claude"],"agentOverrides":{"claude":{"baseURL":"https://other.example.com","secretName":"other_key"}}}]}
        """#.utf8)
        try original.write(to: file)
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: secrets)
        let ui = ScriptedPrompter(["mixroute", "codex"])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Which agent?"])
        let saved = try #require((try json(paths)["gateways"] as? [[String: Any]])?.first)
        #expect(saved["baseURL"] as? String == "https://api.mixroute.ai")
        #expect(saved["secretName"] as? String == "mixroute_key")
        let gateway = try GatewayStore.load(paths.configFile).gateway(id: "mixroute")
        #expect(gateway?.agents["claude"] == generated(.claude, baseURL: "https://other.example.com", secretName: "other_key"))
        #expect(gateway?.agents["codex"] == generated(.codex))
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("A gateway with all agents already added is not changed")
    func fullGatewayIsRefused() throws {
        let paths = try projectFixture(secrets: ["mixroute_key": "fixture"])
        let file = URL(fileURLWithPath: paths.configFile)
        let original = Data(#"{"version":2,"gateways":[{"id":"mixroute","baseURL":"https://api.mixroute.ai","secretName":"mixroute_key","agents":["agy","claude","codex"]}]}"#.utf8)
        try original.write(to: file)
        let ui = ScriptedPrompter(["mixroute"])

        let error = #expect(throws: AgentMuxError.self) { try addCommand(paths: paths, prompter: ui) }
        #expect(error?.message.contains("already supports all agents") == true)
        #expect(ui.asked == ["Which gateway?"])
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("An advanced gateway without shared connection settings cannot add an agent implicitly")
    func missingSharedConnectionIsRefused() throws {
        let gateway = Gateway(id: "advanced", label: nil, agents: ["claude": AgentConfig(settings: [:])])
        let paths = try projectFixture(gateways: GatewayFile(gateways: [gateway]))
        let file = URL(fileURLWithPath: paths.configFile)
        let original = try Data(contentsOf: file)
        let ui = ScriptedPrompter(["advanced"])

        let error = #expect(throws: AgentMuxError.self) { try addCommand(paths: paths, prompter: ui) }
        #expect(error?.message.contains("no shared connection") == true)
        #expect(ui.asked == ["Which gateway?"])
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("A compact file generates the same settings and launch arguments")
    func compactFileIsReadable() throws {
        let paths = try projectFixture(secrets: ["mixroute_key": "fixture-key-value"])
        let file = URL(fileURLWithPath: paths.configFile)
        let original = Data(#"{"version":2,"gateways":[{"id":"mixroute","baseURL":"https://api.mixroute.ai","secretName":"mixroute_key","agents":["agy","claude","codex"]}]}"#.utf8)
        try original.write(to: file)

        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: "mixroute")?.agents == [
            "agy": generated(.agy), "claude": generated(.claude), "codex": generated(.codex),
        ])
        let list = try runAm(["ls"], in: paths.root)
        #expect(list.status == 0)
        #expect(list.stdout.contains("mixroute_key"))
        for agent in Agent.allCases {
            let run = try runAm(["-g", "mixroute", "--dry-run", agent.id], in: paths.root)
            #expect(run.status == 0)
            #expect(run.stdout.contains("https://api.mixroute.ai"))
            #expect(run.stdout.contains("mixroute_key"))
            #expect(!run.stdout.contains("fixture-key-value"))
        }
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Version 1 is refused without rewriting the gateway file or keys")
    func refusesLegacyFile() throws {
        let paths = try projectFixture(secrets: ["mixroute_key": "fixture"])
        let file = URL(fileURLWithPath: paths.configFile)
        let legacy = Data(#"{"version":1,"gateways":[{"id":"mixroute","agents":{"claude":{"settings":{"ANTHROPIC_BASE_URL":"https://api.mixroute.ai","ANTHROPIC_AUTH_TOKEN":"${secret:mixroute_key}"}}}}]}"#.utf8)
        try legacy.write(to: file)
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: secrets)
        let error = #expect(throws: AgentMuxError.self) { try GatewayStore.load(paths.configFile) }
        #expect(error?.message.contains("version 1") == true)
        #expect(error?.hint?.contains("version 2") == true)
        let run = try runAm(["ls"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("version 1"))
        #expect(run.stderr.contains("version 2"))
        let launch = try runAm(["-g", "mixroute", "--dry-run", "claude"], in: paths.root)
        #expect(launch.status == 1)
        #expect(launch.stderr.contains("version 1"))
        let ui = ScriptedPrompter([])
        #expect(throws: AgentMuxError.self) { try addCommand(paths: paths, prompter: ui) }
        #expect(ui.asked.isEmpty)
        #expect(try Data(contentsOf: file) == legacy)
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("An agent can override a shared gateway URL and use its own key or no key",
          arguments: [true, false])
    func perAgentConnection(usesKey: Bool) throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        #expect(try initCommand(paths: paths, prompter: ScriptedPrompter([
            "Add a new gateway", "mixroute", "https://api.mixroute.ai", "Enter a new key", "mixroute_key", "fixture", "claude",
        ])) == 0)
        var config = try GatewayStore.load(paths.configFile)
        let connection = GatewayConnection(baseURL: "https://other.example.com/v1", secretName: usesKey ? "other_key" : nil)
        try config.gateways[0].setConnection(connection, for: .codex)
        if usesKey { try SecretStore.write(name: "other_key", value: "another", to: paths.secretsFile) }
        try GatewayStore.save(config, to: paths.configFile)

        let gateway = try #require((try json(paths)["gateways"] as? [[String: Any]])?.first)
        #expect(gateway["baseURL"] as? String == "https://api.mixroute.ai")
        #expect(gateway["secretName"] as? String == "mixroute_key")
        let overrides = try #require(gateway["agentOverrides"] as? [String: [String: Any]])
        #expect(overrides["codex"]?["baseURL"] as? String == "https://other.example.com/v1")
        #expect(overrides["codex"]?["secretName"] as? String == (usesKey ? "other_key" : nil))
        #expect(try GatewayStore.load(paths.configFile).gateway(id: "mixroute")?.agents == [
            "claude": generated(.claude), "codex": generated(.codex, baseURL: "https://other.example.com/v1",
                                                             secretName: usesKey ? "other_key" : nil),
        ])

        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: secrets)
        #expect(try deleteCommand(paths: paths, prompter: ScriptedPrompter(["mixroute", "claude", "Remove agent"])) == 0)
        let remaining = try #require((try json(paths)["gateways"] as? [[String: Any]])?.first)
        #expect(remaining["agents"] as? [String] == ["codex"])
        #expect(remaining["baseURL"] as? String == "https://api.mixroute.ai")
        #expect(remaining["secretName"] as? String == "mixroute_key")
        let remainingOverrides = try #require(remaining["agentOverrides"] as? [String: [String: Any]])
        #expect(remainingOverrides["codex"]?["baseURL"] as? String == "https://other.example.com/v1")
        #expect(remainingOverrides["codex"]?["secretName"] as? String == (usesKey ? "other_key" : nil))
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("Official login stays compact and requires no base URL or key", arguments: Agent.allCases)
    func officialConfig(agent: Agent) throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        #expect(try initCommand(paths: paths, prompter: ScriptedPrompter(["Use official login", agent.id])) == 0)
        let gateway = try #require((try json(paths)["gateways"] as? [[String: Any]])?.first)
        #expect(Set(gateway.keys) == ["id", "agents"])
        #expect(gateway["agents"] as? [String] == [agent.id])
        #expect(try GatewayStore.load(paths.configFile).gateway(id: agent.officialId)?.agents[agent.id]
            == agent.buildConfig(for: .official))
    }

    @Test("Official gateway IDs identify their own agent with or without the old mode field", arguments: Agent.allCases, [true, false])
    func officialIdDefinesLogin(agent: Agent, includesMode: Bool) throws {
        let paths = try projectFixture()
        let file = URL(fileURLWithPath: paths.configFile)
        let mode = includesMode ? ",\"mode\":\"official\"" : ""
        let original = Data("{\"version\":2,\"gateways\":[{\"id\":\"\(agent.officialId)\",\"agents\":[\"\(agent.id)\"]\(mode)}]}".utf8)
        try original.write(to: file)

        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: agent.officialId)?.agents[agent.id]
            == agent.buildConfig(for: .official))
        #expect(try Data(contentsOf: file) == original)
        try GatewayStore.save(config, to: paths.configFile)
        let gateway = try #require((try json(paths)["gateways"] as? [[String: Any]])?.first)
        #expect(Set(gateway.keys) == ["id", "agents"])
    }

    @Test("Invalid v2 gateway definitions are refused without overwriting the file", arguments: [
        #"{"id":"g","agents":["codex"]}"#,
        #"{"id":"g","baseURL":"https://example.com","agents":["claude","claude"]}"#,
        #"{"id":"g","baseURL":"https://example.com","agents":["claude"],"agentOverrides":{"codex":{"baseURL":"https://another.example.com"}}}"#,
        #"{"id":"g","baseURL":"https://example.com","agents":["codex"],"agentConfigs":{"codex":{}},"agentOverrides":{"codex":{"baseURL":"https://another.example.com"}}}"#,
        #"{"id":"g","mode":"official","secretName":"key","agents":["codex"]}"#,
        #"{"id":"g","mode":"official","secretName":"key","agents":["claude"]}"#,
        #"{"id":"g","mode":"official","agents":["claude"]}"#,
        #"{"id":"openai","mode":"official","agents":["claude"]}"#,
        #"{"id":"anthropic","mode":"official","agents":["claude","codex"]}"#,
        #"{"id":"openai","agents":[]}"#,
        #"{"id":"openai","agents":["codex"],"baseURL":"https://example.com"}"#,
        #"{"id":"google","agents":["agy"],"baseURL":"https://example.com"}"#,
        #"{"id":"google","agents":["claude"]}"#,
        #"{"id":"anthropic","agents":["claude"],"secretName":"key"}"#,
        #"{"id":"openai","agents":["codex"],"agentConfigs":{"codex":{"args":["--profile","custom"]}}}"#,
        #"{"id":"anthropic","agents":["claude"],"agentOverrides":{"claude":{"baseURL":"https://example.com"}}}"#,
        #"{"id":"g","baseURL":"https://example.com","agents":["unknown"]}"#,
        #"{"id":"g","baseURL":"relative","agents":["codex"],"agentConfigs":{"codex":{}}}"#,
        #"{"id":"g","baseURL":"https://example.com","secretName":"bad{name","agents":["claude"]}"#,
    ])
    func rejectsInvalidGateway(record: String) throws {
        let paths = try projectFixture()
        let file = URL(fileURLWithPath: paths.configFile)
        let original = Data("{\"version\":2,\"gateways\":[\(record)]}".utf8)
        try original.write(to: file)
        #expect(throws: AgentMuxError.self) { try GatewayStore.load(paths.configFile) }
        #expect(try Data(contentsOf: file) == original)
    }

    // MARK: - Codex responses base URL normalization

    private func codexBaseURL(_ raw: String) throws -> String {
        let args = Agent.codex.buildConfig(for: .custom(gatewayID: "clawbaby", baseURL: raw, secretName: "k")).args ?? []
        guard let line = args.first(where: { $0.hasPrefix("model_providers.clawbaby.base_url=") }) else {
            throw AgentMuxError("no base_url arg", hint: "\(args)")
        }
        return line.replacingOccurrences(of: "model_providers.clawbaby.base_url=", with: "")
    }

    @Test("Codex appends /v1 to a bare host so the responses endpoint resolves")
    func codexAppendsV1ToBareHost() throws {
        #expect(try codexBaseURL("https://api.clawbaby.fun") == "\"https://api.clawbaby.fun/v1\"")
    }

    @Test("Codex appends /v1 after stripping a trailing slash")
    func codexStripsTrailingSlashBeforeAppending() throws {
        #expect(try codexBaseURL("https://api.example.com/") == "\"https://api.example.com/v1\"")
    }

    @Test("Codex leaves an already-versioned base URL untouched")
    func codexKeepsExistingVersionSegment() throws {
        #expect(try codexBaseURL("https://openrouter.ai/api/v1") == "\"https://openrouter.ai/api/v1\"")
    }

    @Test("Codex does not double-append /v1 when the path ends in /v1/")
    func codexDoesNotDoubleAppendOnTrailingV1Slash() throws {
        #expect(try codexBaseURL("https://api.example.com/v1/") == "\"https://api.example.com/v1/\"")
    }

    @Test("Codex preserves query strings and escapes them without adding /v1 twice")
    func codexPreservesQueryAndVersion() throws {
        #expect(try codexBaseURL("https://api.example.com/v1/?q=hello%20world")
                == "\"https://api.example.com/v1/?q=hello%20world\"")
    }

    @Test("Codex checks the URL path rather than the hostname when deciding to append /v1")
    func codexChecksPathNotHostname() throws {
        #expect(try codexBaseURL("https://v1/proxy") == "\"https://v1/proxy/v1\"")
    }
}
