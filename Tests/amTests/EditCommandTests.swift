import Foundation
import Testing

@testable import am

@Suite("am edit", .serialized)
struct EditCommandTests {
    private func project() throws -> ProjectPaths {
        let alpha = try connectedGateway(id: "alpha", baseURL: "https://old.example.com",
                                         secretName: "shared", agents: [.claude, .codex, .agy], label: "Alpha Gateway")
        let beta = try connectedGateway(id: "beta", baseURL: "https://beta.example.com",
                                        secretName: "shared", agents: [.codex])
        let gateways = try GatewayFile(gateways: [
            officialGateway(.codex), alpha, beta, officialGateway(.claude), officialGateway(.agy),
        ])
        return try projectFixture(gateways: gateways, secrets: ["shared": "fixture-old", "other": "fixture-other"])
    }

    @Test("Editing through the terminal preselects the current key, hides official gateways and updates both agents")
    func editsSharedConnection() throws {
        let paths = try project()
        let original = try GatewayStore.load(paths.configFile)
        let file = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: file)
        LaunchStateStore.remember(gateway: "alpha", for: .codex, in: paths.stateFile)
        let state = URL(fileURLWithPath: paths.stateFile)
        let originalState = try Data(contentsOf: state)
        let session = try TerminalSession(["edit"], in: paths.root)
        try session.wait(for: "Which gateway?")
        try session.wait(for: "Alpha Gateway (alpha)")
        try session.wait(for: "beta")
        #expect(!session.plain.contains("openai"))
        #expect(!session.plain.contains("anthropic"))
        #expect(!session.plain.contains("google"))
        session.send("\r")
        try session.wait(for: "Base URL (https://old.example.com)")
        session.send("not-a-url\r")
        try session.wait(for: "Enter a full URL")
        session.send("https://new.example.com/v1\r")
        try session.wait(for: "Which key?")
        try session.wait(for: "❯ Keep shared")
        session.send("\r")
        try session.wait(for: "Save changes to \"alpha\"?")
        #expect(session.plain.contains("https://new.example.com/v1"))
        #expect(try GatewayStore.load(paths.configFile) == original)
        session.send("j\r")
        #expect(try session.waitUntilExit() == 0)

        let config = try GatewayStore.load(paths.configFile)
        let expected = try connectedGateway(id: "alpha", baseURL: "https://new.example.com/v1",
                                            secretName: "shared", agents: [.claude, .codex, .agy], label: "Alpha Gateway")
        #expect(config.gateway(id: "alpha") == expected)
        #expect(config.gateways.filter { $0.id != "alpha" } == original.gateways.filter { $0.id != "alpha" })
        #expect(try Data(contentsOf: file) == originalSecrets)
        #expect(try Data(contentsOf: state) == originalState)
        #expect(!session.plain.contains("fixture-old"))
        #expect(!session.plain.contains("fixture-other"))
        for agent in Agent.allCases {
            let run = try runAm(["-g", "alpha", "--dry-run", agent.id], in: paths.root)
            #expect(run.status == 0)
            #expect(run.stdout.contains("https://new.example.com/v1"))
            #expect(run.stdout.contains("shared"))
        }
    }

    @Test("Edit needs an interactive terminal and accepts no extra arguments")
    func validatesCLIArguments() throws {
        let paths = try project()
        let run = try runAm(["edit"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("interactive terminal"))
        let extra = try runAm(["edit", "alpha"], in: paths.root)
        #expect(extra.status == 1)
        #expect(extra.stderr.contains("Usage: am edit"))
    }

    @Test("Enter retains the URL, and selecting another or no key preserves all saved secrets",
          arguments: [true, false])
    func changesKeyReference(reuseOther: Bool) throws {
        let paths = try project()
        let original = try GatewayStore.load(paths.configFile)
        let file = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: file)
        let ui = ScriptedPrompter(["alpha", "", reuseOther ? "other" : "No key needed", "Save changes"])

        #expect(try editCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Base URL", "Which key?", "Save changes to \"alpha\"?"])
        #expect(ui.initialSelections["Which key?"] as? SecretMenuOption == .reuse("shared"))
        let config = try GatewayStore.load(paths.configFile)
        let expected = try connectedGateway(id: "alpha", baseURL: "https://old.example.com",
                                            secretName: reuseOther ? "other" : nil,
                                            agents: [.claude, .codex, .agy], label: "Alpha Gateway")
        #expect(config.gateway(id: "alpha") == expected)
        #expect(config.gateway(id: "beta") == original.gateway(id: "beta"))
        #expect(try Data(contentsOf: file) == originalSecrets)
    }

    @Test("A keyless gateway defaults to no key and a no-op preserves both files")
    func noChanges() throws {
        let gateway = try connectedGateway(id: "alpha", baseURL: "https://old.example.com", agents: [.claude])
        let paths = try projectFixture(gateways: GatewayFile(gateways: [gateway]), secrets: ["unused": "fixture"])
        let config = URL(fileURLWithPath: paths.configFile)
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalConfig = try Data(contentsOf: config)
        let originalSecrets = try Data(contentsOf: secrets)
        let ui = ScriptedPrompter(["alpha", "", "No key needed"])

        #expect(try editCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.initialSelections["Which key?"] as? SecretMenuOption == .noKey)
        #expect(try Data(contentsOf: config) == originalConfig)
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("Creating a new key rejects an existing name and masks the value through confirmation")
    func createsNewKey() throws {
        let paths = try project()
        let original = try GatewayStore.load(paths.configFile)
        let session = try TerminalSession(["edit"], in: paths.root)
        try session.wait(for: "Alpha Gateway (alpha)")
        session.send("\r")
        try session.wait(for: "Base URL")
        session.send("\r")
        try session.wait(for: "❯ Keep shared")
        session.send("j\r")
        try session.wait(for: "Name for this key")
        session.send("shared\r")
        try session.wait(for: "This key name is already in use")
        session.send("new_key\r")
        try session.wait(for: "Paste the value for new_key")
        session.send("fixture-new")
        try session.wait(for: "•••••••••••")
        session.send("\r")
        try session.wait(for: "Save changes to \"alpha\"?")
        #expect(try SecretStore.load(paths.secretsFile) == ["shared": "fixture-old", "other": "fixture-other"])
        #expect(try GatewayStore.load(paths.configFile) == original)
        session.send("j\r")
        #expect(try session.waitUntilExit() == 0)
        #expect(!session.plain.contains("fixture-new"))
        #expect(try SecretStore.load(paths.secretsFile) ==
                ["shared": "fixture-old", "other": "fixture-other", "new_key": "fixture-new"])
        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: "alpha")?.sharedConnection?.secretName == "new_key")
        #expect(config.gateway(id: "beta") == original.gateway(id: "beta"))
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.secretsFile)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test("Cancelling after entering a new key leaves both files intact")
    func cancelsBeforeSaving() throws {
        let paths = try project()
        let config = URL(fileURLWithPath: paths.configFile)
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalConfig = try Data(contentsOf: config)
        let originalSecrets = try Data(contentsOf: secrets)
        let ui = ScriptedPrompter(["alpha", "https://new.example.com", "Enter a new key", "new_key", "fixture-new", "Cancel"])

        #expect(throws: CancelledError.self) { try editCommand(paths: paths, prompter: ui) }
        #expect((ui.offered["Save changes to \"alpha\"?"] as? [Choice<Bool>])?.map(\.value) == [false, true])
        #expect(try Data(contentsOf: config) == originalConfig)
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("New keys are rolled back if the gateway changes before saving",
          arguments: [true, false])
    func refusesChangedGateway(hadSecrets: Bool) throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        if !hadSecrets { try FileManager.default.removeItem(at: file) }
        let originalSecrets = try ProjectFile.readIfPresent(paths.secretsFile)
        var changed = try GatewayStore.load(paths.configFile)
        changed.gateways[1].label = "Changed by another command"
        let ui = ScriptedPrompter(["alpha", "", "Enter a new key", "new_key", "fixture-new", "Save changes"])
        ui.beforeLastAnswer = { try GatewayStore.save(changed, to: paths.configFile) }

        #expect(throws: AgentMuxError.self) { try editCommand(paths: paths, prompter: ui) }
        #expect(try GatewayStore.load(paths.configFile) == changed)
        #expect(try ProjectFile.readIfPresent(paths.secretsFile) == originalSecrets)
    }

    @Test("A new name claimed while the confirmation is open is not overwritten")
    func refusesConcurrentKeyCreation() throws {
        let paths = try project()
        let original = try GatewayStore.load(paths.configFile)
        let ui = ScriptedPrompter(["alpha", "", "Enter a new key", "new_key", "fixture-new", "Save changes"])
        ui.beforeLastAnswer = {
            try SecretStore.write(name: "new_key", value: "fixture-concurrent", to: paths.secretsFile)
        }

        #expect(throws: AgentMuxError.self) { try editCommand(paths: paths, prompter: ui) }
        #expect(try GatewayStore.load(paths.configFile) == original)
        #expect(try SecretStore.load(paths.secretsFile)["new_key"] == "fixture-concurrent")
    }

    @Test("A new name referenced by another gateway during confirmation remains reserved")
    func refusesConcurrentReference() throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: file)
        var changed = try GatewayStore.load(paths.configFile)
        changed.gateways.append(try connectedGateway(id: "new-gateway", baseURL: "https://other.example.com",
                                                     secretName: "new_key", agents: [.codex]))
        let ui = ScriptedPrompter(["alpha", "", "Enter a new key", "new_key", "fixture-new", "Save changes"])
        ui.beforeLastAnswer = { try GatewayStore.save(changed, to: paths.configFile) }

        #expect(throws: AgentMuxError.self) { try editCommand(paths: paths, prompter: ui) }
        #expect(try GatewayStore.load(paths.configFile) == changed)
        #expect(try Data(contentsOf: file) == originalSecrets)
    }

    @Test("Editing the shared connection preserves agent overrides, even when their settings become equal")
    func preservesOverrides() throws {
        let paths = try projectFixture(secrets: ["shared": "fixture-old", "other": "fixture-other"])
        let data = Data(#"""
        {"version":2,"gateways":[{"id":"alpha","baseURL":"https://old.example.com","secretName":"shared",
          "agents":["claude","codex"],"agentOverrides":{"codex":{"baseURL":"https://override.example.com","secretName":"other"}}}]}
        """#.utf8)
        try data.write(to: URL(fileURLWithPath: paths.configFile))
        let original = try GatewayStore.load(paths.configFile)
        let override = original.gateway(id: "alpha")?.agents["codex"]

        #expect(try editCommand(paths: paths, prompter: ScriptedPrompter([
            "alpha", "https://override.example.com", "other", "Save changes",
        ])) == 0)
        #expect(try editCommand(paths: paths, prompter: ScriptedPrompter([
            "alpha", "https://new.example.com", "No key needed", "Save changes",
        ])) == 0)
        let gateway = try GatewayStore.load(paths.configFile).gateway(id: "alpha")
        #expect(gateway?.agents["codex"] == override)
        #expect(gateway?.agents["claude"]?.settings == [
            "ANTHROPIC_BASE_URL": "https://new.example.com", "ANTHROPIC_AUTH_TOKEN": "",
        ])
    }

    @Test("Advanced agent settings are preserved while shared settings are edited")
    func preservesAdvancedSettings() throws {
        let shared = GatewayConnection(baseURL: "https://old.example.com", secretName: "shared")
        let raw = AgentConfig(args: ["--profile", "custom"])
        var gateway = Gateway(id: "alpha", label: nil, agents: ["codex": raw], sharedConnection: shared)
        try gateway.setConnection(shared, for: .claude)
        let paths = try projectFixture(gateways: GatewayFile(gateways: [gateway]), secrets: ["shared": "fixture"])

        #expect(try editCommand(paths: paths, prompter: ScriptedPrompter([
            "alpha", "https://new.example.com", "shared", "Save changes",
        ])) == 0)
        let edited = try GatewayStore.load(paths.configFile).gateway(id: "alpha")
        #expect(edited?.agents["codex"] == raw)
        #expect(edited?.agents["claude"]?.settings?["ANTHROPIC_BASE_URL"] == "https://new.example.com")
    }

    @Test("A missing shared key can be retained even when no agent inherits it yet")
    func retainsUnusedSharedDefault() throws {
        let shared = GatewayConnection(baseURL: "https://old.example.com", secretName: "missing")
        let gateway = Gateway(id: "alpha", label: nil, agents: [:], sharedConnection: shared)
        let paths = try projectFixture(gateways: GatewayFile(gateways: [gateway]), secrets: [:])
        try FileManager.default.removeItem(atPath: paths.secretsFile)
        let ui = ScriptedPrompter(["alpha", "https://new.example.com", "missing", "Save changes"])

        #expect(try editCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.initialSelections["Which key?"] as? SecretMenuOption == .reuse("missing"))
        #expect(try GatewayStore.load(paths.configFile).gateway(id: "alpha")?.sharedConnection ==
                GatewayConnection(baseURL: "https://new.example.com", secretName: "missing"))
        #expect(!FileManager.default.fileExists(atPath: paths.secretsFile))
    }

    @Test("Projects without editable third-party shared settings never prompt")
    func noEditableGateways() throws {
        let advanced = Gateway(id: "advanced", label: nil, agents: ["codex": AgentConfig(args: ["--profile", "custom"])])
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex), advanced]))
        let ui = ScriptedPrompter([])
        let error = #expect(throws: AgentMuxError.self) { try editCommand(paths: paths, prompter: ui) }
        #expect(error?.message.contains("No third-party gateways with shared settings") == true)
        #expect(ui.asked.isEmpty)
    }
}
