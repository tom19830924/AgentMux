import Foundation
import Testing

@testable import am

@Suite("am key set", .serialized)
struct KeySetCommandTests {
    private func project() throws -> ProjectPaths {
        let alpha = try connectedGateway(id: "alpha", baseURL: "https://alpha.example.com",
                                         secretName: "shared", agents: [.claude, .codex])
        let beta = try connectedGateway(id: "beta", baseURL: "https://beta.example.com",
                                        secretName: "shared", agents: [.codex])
        return try projectFixture(gateways: GatewayFile(gateways: [alpha, beta]),
                                  secrets: ["shared": "fixture-old", "other": "fixture-unused"])
    }

    @Test("Both entry points show usage, mask the new key and update only the selected key",
          arguments: [true, false])
    func updatesSharedKey(named: Bool) throws {
        let paths = try project()
        let gatewayFile = URL(fileURLWithPath: paths.configFile)
        let originalGateways = try Data(contentsOf: gatewayFile)
        LaunchStateStore.remember(gateway: "alpha", for: .claude, in: paths.stateFile)
        let stateFile = URL(fileURLWithPath: paths.stateFile)
        let originalState = try Data(contentsOf: stateFile)
        let session = try TerminalSession(named ? ["key", "set", "shared"] : ["key", "set"], in: paths.root)
        if !named {
            try session.wait(for: "Which key?")
            try session.wait(for: "shared")
            session.send("j\r")
        }
        try session.wait(for: "Paste the new value for shared")
        #expect(session.plain.contains("alpha / claude"))
        #expect(session.plain.contains("alpha / codex"))
        #expect(session.plain.contains("beta / codex"))
        #expect(session.plain.contains("Which key?") == !named)
        session.send("fixture-new")
        try session.wait(for: "•••••••••••")
        session.send("\r")
        try session.wait(for: "Update key \"shared\"?")
        #expect(try SecretStore.load(paths.secretsFile)["shared"] == "fixture-old")
        session.send("j\r")
        #expect(try session.waitUntilExit() == 0)
        #expect(!session.plain.contains("fixture-old"))
        #expect(!session.plain.contains("fixture-new"))
        #expect(!session.plain.contains("fixture-unused"))
        #expect(try SecretStore.load(paths.secretsFile) == ["shared": "fixture-new", "other": "fixture-unused"])
        #expect(try Data(contentsOf: gatewayFile) == originalGateways)
        #expect(try Data(contentsOf: stateFile) == originalState)
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.secretsFile)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test("Pressing Enter at confirmation cancels and preserves the original file")
    func cancelIsTheDefault() throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)
        let session = try TerminalSession(["key", "set", "shared"], in: paths.root)
        try session.wait(for: "Paste the new value for shared")
        session.send("fixture-new\r")
        try session.wait(for: "Update key \"shared\"?")
        session.send("\r")
        #expect(try session.waitUntilExit() == 130)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Noninteractive input cannot update a key", arguments: [true, false])
    func refusesNoninteractive(named: Bool) throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)
        let run = try runAm(named ? ["key", "set", "shared"] : ["key", "set"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("interactive terminal"))
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Invalid key commands show usage",
          arguments: [
              (["key"], "Usage: am key <ls|set|rm> [<name>]"),
              (["key", "get"], "Usage: am key <ls|set|rm> [<name>]"),
              (["key", "set", "shared", "extra"], "Usage: am key set [<name>]"),
          ])
    func refusesUnexpectedArguments(arguments: [String], expectedUsage: String) throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)
        let run = try runAm(arguments, in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains(expectedUsage))
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("A stored key can be updated even when no gateway uses it")
    func unusedKey() throws {
        let paths = try project()
        let ui = ScriptedPrompter(["other", "fixture-new", "Update key"])

        #expect(try keySetCommand(name: nil, paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which key?", "Paste the new value for other", "Update key \"other\"?"])
        #expect(ui.notes.contains { $0.contains("No gateways use this key") })
        #expect(try SecretStore.load(paths.secretsFile) == ["shared": "fixture-old", "other": "fixture-new"])
    }

    @Test("A referenced but missing key can be supplied")
    func missingReferencedKey() throws {
        let paths = try project()
        try FileManager.default.removeItem(atPath: paths.secretsFile)
        let ui = ScriptedPrompter(["shared", "fixture-new", "Update key"])

        #expect(try keySetCommand(name: nil, paths: paths, prompter: ui) == 0)
        #expect(try SecretStore.load(paths.secretsFile) == ["shared": "fixture-new"])
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.secretsFile)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test("An unknown name, empty catalog, or invalid secrets file stops before prompting",
          arguments: ["unknown", "empty", "invalid"])
    func refusesUnavailableKey(scenario: String) throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        if scenario == "empty" {
            try GatewayStore.save(.empty(), to: paths.configFile)
            try SecretStore.save([:], to: paths.secretsFile)
        } else if scenario == "invalid" {
            try Data("[".utf8).write(to: file)
        }
        let original = try Data(contentsOf: file)
        let ui = ScriptedPrompter([])
        let name = scenario == "unknown" ? "nonexistent" : nil
        let error = #expect(throws: AgentMuxError.self) {
            try keySetCommand(name: name, paths: paths, prompter: ui)
        }
        let expected = scenario == "unknown" ? "No key named" : scenario == "empty" ? "No keys" : "Cannot read"
        #expect(error?.message.contains(expected) == true)
        #expect(ui.asked.isEmpty)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Other keys added during confirmation are preserved")
    func preservesConcurrentAdd() throws {
        let paths = try project()
        let ui = ScriptedPrompter(["fixture-new", "Update key"])
        ui.beforeLastAnswer = {
            try SecretStore.write(name: "added", value: "fixture-added", to: paths.secretsFile)
        }

        #expect(try keySetCommand(name: "shared", paths: paths, prompter: ui) == 0)
        #expect(try SecretStore.load(paths.secretsFile) ==
                ["shared": "fixture-new", "other": "fixture-unused", "added": "fixture-added"])
    }

    @Test("A key or its usage changed during confirmation requires a new confirmation",
          arguments: [true, false])
    func refusesChangedKey(usageChanged: Bool) throws {
        let paths = try project()
        let ui = ScriptedPrompter(["fixture-new", "Update key"])
        ui.beforeLastAnswer = {
            if usageChanged {
                var config = try GatewayStore.load(paths.configFile)
                config.gateways.removeLast()
                try GatewayStore.save(config, to: paths.configFile)
            } else {
                try SecretStore.write(name: "shared", value: "fixture-concurrent", to: paths.secretsFile)
            }
        }

        let error = #expect(throws: AgentMuxError.self) {
            try keySetCommand(name: "shared", paths: paths, prompter: ui)
        }
        #expect(error?.message.contains("changed during confirmation") == true)
        #expect(try SecretStore.load(paths.secretsFile)["shared"] ==
                (usageChanged ? "fixture-old" : "fixture-concurrent"))
    }
}
