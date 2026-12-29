import Foundation
import Testing

@testable import am

@Suite("am delete", .serialized)
struct DeleteCommandTests {
    private func project() throws -> ProjectPaths {
        let keep = try connectedGateway(id: "keep", baseURL: "https://keep.example.com", secretName: "shared", agents: [.claude])
        var remove = try connectedGateway(id: "remove", baseURL: "https://old.example.com", secretName: "shared",
                                          agents: [.claude], label: "Old Gateway")
        try remove.setConnection(GatewayConnection(baseURL: "https://old.example.com/v1", secretName: "exclusive"), for: .codex)
        return try projectFixture(gateways: GatewayFile(gateways: [keep, remove]),
                                  secrets: ["shared": "fixture", "exclusive": "another"])
    }

    @Test("Deleting a gateway removes every agent binding and preserves other files")
    func deletesOnlySelectedGateway() throws {
        let paths = try project()
        let original = try GatewayStore.load(paths.configFile)
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = Data(#"{ "shared" : "fixture", "exclusive" : "another" }"#.utf8)
        try originalSecrets.write(to: secrets)
        LaunchStateStore.remember(gateway: "remove", for: .claude, in: paths.stateFile)
        let state = URL(fileURLWithPath: paths.stateFile)
        let originalState = try Data(contentsOf: state)
        let local = URL(fileURLWithPath: (paths.root as NSString).appendingPathComponent(".claude/settings.local.json"))
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        let originalLocal = Data(#"{"apiKeyHelper":"am secret get shared"}"#.utf8)
        try originalLocal.write(to: local)

        let session = try TerminalSession(["delete"], in: paths.root)
        try session.wait(for: "Which gateway?")
        try session.wait(for: "Old Gateway (remove)")
        session.send("j\r")
        try session.wait(for: "Which agent?")
        session.send("k\r")
        try session.wait(for: "Delete gateway \"remove\"?")
        session.send("j\r")
        #expect(try session.waitUntilExit() == 0)
        #expect(session.plain.contains("Deleted"))

        var expected = original
        expected.gateways.removeAll { $0.id == "remove" }
        #expect(try GatewayStore.load(paths.configFile) == expected)
        #expect(try Data(contentsOf: secrets) == originalSecrets)
        #expect(try Data(contentsOf: state) == originalState)
        #expect(try Data(contentsOf: local) == originalLocal)
        #expect(!session.plain.contains("fixture"))
        #expect(!session.plain.contains("another"))
    }

    @Test("Deleting only one agent preserves the gateway, the other agent, and all keys")
    func deletesOnlySelectedAgent() throws {
        let paths = try project()
        var expected = try GatewayStore.load(paths.configFile)
        expected.gateways[1].removeAgent("codex")
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: secrets)
        let ui = ScriptedPrompter(["remove", "codex", "Remove agent"])

        #expect(try deleteCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Which agent?", "Remove codex from \"remove\"?"])
        #expect(try GatewayStore.load(paths.configFile) == expected)
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("Deleting the only agent also removes its gateway")
    func deletesLastAgent() throws {
        let paths = try project()
        var expected = try GatewayStore.load(paths.configFile)
        expected.gateways.removeAll { $0.id == "keep" }
        let ui = ScriptedPrompter(["keep", "claude", "Delete gateway"])

        #expect(try deleteCommand(paths: paths, prompter: ui) == 0)
        #expect(try GatewayStore.load(paths.configFile) == expected)
    }

    @Test("An empty gateway can be deleted without choosing an agent")
    func deletesEmptyGateway() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "empty", label: nil, agents: [:]),
        ]))
        let ui = ScriptedPrompter(["empty", "Delete gateway"])

        #expect(try deleteCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Delete gateway \"empty\"?"])
        #expect(try GatewayStore.load(paths.configFile).gateways.isEmpty)
    }

    @Test("A deleted agent can be added back using the gateway's shared key")
    func readdsAgentWithPreservedKey() throws {
        let paths = try project()
        let original = try GatewayStore.load(paths.configFile)
        let file = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: file)

        #expect(try deleteCommand(paths: paths, prompter: ScriptedPrompter(["remove", "codex", "Remove agent"])) == 0)
        #expect(try addCommand(paths: paths, prompter: ScriptedPrompter([
            "remove", "codex",
        ])) == 0)

        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: "remove")?.agents["claude"] == original.gateway(id: "remove")?.agents["claude"])
        #expect(config.gateway(id: "remove")?.agents["codex"]?.env == ["AGENTMUX_CODEX_KEY": "${secret:shared}"])
        #expect(try Data(contentsOf: file) == originalSecrets)
    }

    @Test("Without a terminal deletion is refused")
    func refusesNoninteractiveDeletion() throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.configFile)
        let original = try Data(contentsOf: file)
        let run = try runAm(["delete"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("interactive terminal"))
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Pressing Enter at the confirmation cancels deletion")
    func cancelIsTheDefault() throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.configFile)
        let original = try Data(contentsOf: file)
        let session = try TerminalSession(["delete"], in: paths.root)
        try session.wait(for: "Which gateway?")
        session.send("j\r")
        try session.wait(for: "Which agent?")
        session.send("k\r")
        try session.wait(for: "Delete gateway \"remove\"?")
        session.send("\r")
        #expect(try session.waitUntilExit() == 130)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Cancelling leaves the gateways and secrets byte-for-byte intact")
    func cancelPreservesFiles() throws {
        let paths = try project()
        let gatewayFile = URL(fileURLWithPath: paths.configFile)
        let secretsFile = URL(fileURLWithPath: paths.secretsFile)
        let originalGateways = try Data(contentsOf: gatewayFile)
        let originalSecrets = try Data(contentsOf: secretsFile)
        let ui = ScriptedPrompter(["remove", "All agents", "Cancel"])

        #expect(throws: CancelledError.self) { try deleteCommand(paths: paths, prompter: ui) }
        #expect(try Data(contentsOf: gatewayFile) == originalGateways)
        #expect(try Data(contentsOf: secretsFile) == originalSecrets)
    }

    @Test("Deleting the last gateway does not read or create a secrets file",
          arguments: [nil, "invalid JSON"] as [String?])
    func deletesLastGateway(secrets: String?) throws {
        let paths = try projectFixture()
        let file = URL(fileURLWithPath: paths.secretsFile)
        if let secrets {
            try Data(secrets.utf8).write(to: file)
        } else {
            try FileManager.default.removeItem(at: file)
        }
        let ui = ScriptedPrompter(["alpha", "claude", "Delete gateway"])

        #expect(try deleteCommand(paths: paths, prompter: ui) == 0)
        #expect(try GatewayStore.load(paths.configFile).gateways.isEmpty)
        if let secrets {
            #expect(try Data(contentsOf: file) == Data(secrets.utf8))
        } else {
            #expect(!FileManager.default.fileExists(atPath: paths.secretsFile))
        }
    }

    @Test("An empty or invalid gateway file is refused without prompting", arguments: [true, false])
    func refusesEmptyOrInvalidConfig(empty: Bool) throws {
        let paths = try projectFixture(gateways: .empty())
        let file = URL(fileURLWithPath: paths.configFile)
        if !empty { try Data("[".utf8).write(to: file) }
        let original = try Data(contentsOf: file)
        let ui = ScriptedPrompter([])

        let error = #expect(throws: AgentMuxError.self) {
            try deleteCommand(paths: paths, prompter: ui)
        }
        #expect(error?.message.contains(empty ? "No gateways" : "is not valid") == true)
        #expect(ui.asked.isEmpty)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Extra arguments are rejected instead of selecting a gateway")
    func refusesUnexpectedArguments() throws {
        let paths = try project()
        let original = try Data(contentsOf: URL(fileURLWithPath: paths.configFile))
        let result = try runAm(["delete", "keep"], in: paths.root)
        #expect(result.status == 1)
        #expect(result.stderr.contains("Usage: am delete"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: paths.configFile)) == original)
    }

    @Test("A gateway added while the confirmation is open survives deletion")
    func preservesConcurrentAdd() throws {
        let paths = try project()
        var changed = try GatewayStore.load(paths.configFile)
        changed.gateways.append(Gateway(id: "another", label: nil, agents: [:]))
        changed.gateways[0].label = "Updated Gateway"
        let ui = ScriptedPrompter(["remove", "All agents", "Delete gateway"])
        ui.beforeLastAnswer = { try GatewayStore.save(changed, to: paths.configFile) }

        #expect(try deleteCommand(paths: paths, prompter: ui) == 0)
        changed.gateways.removeAll { $0.id == "remove" }
        #expect(try GatewayStore.load(paths.configFile) == changed)
    }

    @Test("A gateway that changed or disappeared during confirmation is not deleted",
          arguments: [true, false])
    func refusesChangedGateway(removed: Bool) throws {
        let paths = try project()
        var changed = try GatewayStore.load(paths.configFile)
        if removed {
            changed.gateways.removeAll { $0.id == "remove" }
        } else {
            changed.gateways[1].label = "Reconfigured"
        }
        let ui = ScriptedPrompter(["remove", "All agents", "Delete gateway"])
        ui.beforeLastAnswer = { try GatewayStore.save(changed, to: paths.configFile) }

        let error = #expect(throws: AgentMuxError.self) {
            try deleteCommand(paths: paths, prompter: ui)
        }
        #expect(error?.message.contains("changed") == true)
        #expect(try GatewayStore.load(paths.configFile) == changed)
    }
}
