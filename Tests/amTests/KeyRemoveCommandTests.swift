import Foundation
import Testing

@testable import am

@Suite("am key rm", .serialized)
struct KeyRemoveCommandTests {
    private func project() throws -> ProjectPaths {
        let alpha = try connectedGateway(
            id: "alpha",
            baseURL: "https://alpha.example.com",
            secretName: "shared",
            agents: [.claude, .codex]
        )
        let beta = try connectedGateway(
            id: "beta",
            baseURL: "https://beta.example.com",
            secretName: "shared",
            agents: [.codex]
        )
        return try projectFixture(
            gateways: GatewayFile(gateways: [alpha, beta]),
            secrets: [
                "shared": "fixture-shared-secret",
                "orphan_a": "fixture-orphan-a-secret",
                "orphan_b": "fixture-orphan-b-secret",
            ]
        )
    }

    @Test("Both entry points remove only the selected unused key and preserve other files",
          arguments: [true, false])
    func removesUnusedKey(named: Bool) throws {
        let paths = try project()
        let gatewayFile = URL(fileURLWithPath: paths.configFile)
        let originalGateways = try Data(contentsOf: gatewayFile)
        LaunchStateStore.remember(gateway: "alpha", for: .claude, in: paths.stateFile)
        let stateFile = URL(fileURLWithPath: paths.stateFile)
        let originalState = try Data(contentsOf: stateFile)

        let session = try TerminalSession(
            named ? ["key", "rm", "orphan_b"] : ["key", "rm"],
            in: paths.root
        )
        if !named {
            try session.wait(for: "Which key?")
            try session.wait(for: "orphan_a")
            try session.wait(for: "orphan_b")
            #expect(!session.plain.contains("shared"))
            session.send("j\r")
        }
        try session.wait(for: "Remove key \"orphan_b\"?")
        #expect(try SecretStore.load(paths.secretsFile)["orphan_b"] == "fixture-orphan-b-secret")
        session.send("j\r")
        #expect(try session.waitUntilExit() == 0)
        #expect(session.plain.contains("Removed"))
        #expect(!session.plain.contains("fixture-shared-secret"))
        #expect(!session.plain.contains("fixture-orphan-a-secret"))
        #expect(!session.plain.contains("fixture-orphan-b-secret"))

        #expect(try SecretStore.load(paths.secretsFile) == [
            "shared": "fixture-shared-secret",
            "orphan_a": "fixture-orphan-a-secret",
        ])
        #expect(try Data(contentsOf: gatewayFile) == originalGateways)
        #expect(try Data(contentsOf: stateFile) == originalState)
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.secretsFile)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test("Removing the last stored key leaves an empty JSON object with 0600 permissions")
    func removesLastStoredKey() throws {
        let paths = try projectFixture(gateways: .empty(), secrets: ["solo": "fixture-solo"])
        let ui = ScriptedPrompter(["Remove key"])

        #expect(try keyRemoveCommand(name: "solo", paths: paths, prompter: ui) == 0)
        #expect(try SecretStore.load(paths.secretsFile).isEmpty)
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.secretsFile)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test("Pressing Enter at confirmation cancels and preserves secrets.json byte-for-byte")
    func cancelIsTheDefault() throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)

        let session = try TerminalSession(["key", "rm", "orphan_a"], in: paths.root)
        try session.wait(for: "Remove key \"orphan_a\"?")
        session.send("\r")
        #expect(try session.waitUntilExit() == 130)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Noninteractive execution cannot remove a key", arguments: [true, false])
    func refusesNoninteractive(named: Bool) throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)

        let run = try runAm(named ? ["key", "rm", "orphan_a"] : ["key", "rm"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("interactive terminal"))
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Extra arguments are rejected with usage")
    func refusesExtraArguments() throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)

        let run = try runAm(["key", "rm", "orphan_a", "extra"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("Usage: am key rm [<name>]"))
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Refuses removing a key still referenced by gateways without prompting")
    func refusesReferencedKey() throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)
        let ui = ScriptedPrompter([])

        let error = #expect(throws: AgentMuxError.self) {
            try keyRemoveCommand(name: "shared", paths: paths, prompter: ui)
        }
        #expect(error?.message.contains("still in use") == true)
        #expect(error?.hint?.contains("alpha (claude, codex)") == true)
        #expect(error?.hint?.contains("beta (codex)") == true)
        #expect(error?.hint?.contains("am edit") == true)
        #expect(error?.hint?.contains("am delete") == true)
        #expect(ui.asked.isEmpty)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Refuses removing a key referenced only by a gateway shared default")
    func refusesSharedDefaultReferencedKey() throws {
        var gateway = Gateway(
            id: "dormant",
            label: nil,
            agents: [:],
            sharedConnection: GatewayConnection(baseURL: "https://dormant.example.com", secretName: "default_key")
        )
        try gateway.setConnection(
            GatewayConnection(baseURL: "https://override.example.com", secretName: "override_key"),
            for: .claude,
            inheritsSharedConnection: false
        )
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [gateway]),
            secrets: ["default_key": "fixture-default", "override_key": "fixture-override"]
        )
        let ui = ScriptedPrompter([])

        let error = #expect(throws: AgentMuxError.self) {
            try keyRemoveCommand(name: "default_key", paths: paths, prompter: ui)
        }
        #expect(error?.message.contains("still in use") == true)
        #expect(error?.hint?.contains("dormant (default)") == true)
        #expect(ui.asked.isEmpty)
        #expect(try SecretStore.load(paths.secretsFile)["default_key"] == "fixture-default")
    }

    @Test("Interactive mode refuses without prompting when all stored keys are in use")
    func refusesWhenAllKeysAreInUse() throws {
        let paths = try projectFixture()
        let ui = ScriptedPrompter([])

        let error = #expect(throws: AgentMuxError.self) {
            try keyRemoveCommand(name: nil, paths: paths, prompter: ui)
        }
        #expect(error?.message.contains("in use") == true)
        #expect(error?.hint?.contains("am key ls") == true)
        #expect(ui.asked.isEmpty)
    }

    @Test("Unavailable key, missing stored value, empty/missing/invalid secrets stop before prompting",
          arguments: ["unknown", "not-stored", "empty", "missing-file", "invalid"])
    func refusesUnavailableTargets(scenario: String) throws {
        let paths = try project()
        let file = URL(fileURLWithPath: paths.secretsFile)
        var targetName: String?

        switch scenario {
        case "unknown":
            targetName = "nonexistent"
        case "not-stored":
            try SecretStore.save(["orphan_a": "fixture-orphan-a"], to: paths.secretsFile)
            targetName = "shared"
        case "empty":
            try SecretStore.save([:], to: paths.secretsFile)
        case "missing-file":
            try FileManager.default.removeItem(atPath: paths.secretsFile)
        case "invalid":
            try Data("[".utf8).write(to: file)
        default:
            break
        }

        let original = FileManager.default.fileExists(atPath: paths.secretsFile)
            ? try Data(contentsOf: file) : nil
        let ui = ScriptedPrompter([])

        let error = #expect(throws: AgentMuxError.self) {
            try keyRemoveCommand(name: targetName, paths: paths, prompter: ui)
        }
        #expect(error != nil)
        #expect(ui.asked.isEmpty)

        if let original {
            #expect(try Data(contentsOf: file) == original)
        } else {
            #expect(!FileManager.default.fileExists(atPath: paths.secretsFile))
        }
    }

    @Test("Other keys added during confirmation are preserved")
    func preservesConcurrentAdd() throws {
        let paths = try project()
        let ui = ScriptedPrompter(["Remove key"])
        ui.beforeLastAnswer = {
            try SecretStore.write(name: "added", value: "fixture-added", to: paths.secretsFile)
        }

        #expect(try keyRemoveCommand(name: "orphan_a", paths: paths, prompter: ui) == 0)
        #expect(try SecretStore.load(paths.secretsFile) == [
            "shared": "fixture-shared-secret",
            "orphan_b": "fixture-orphan-b-secret",
            "added": "fixture-added",
        ])
    }

    @Test("A key whose value or usage changed during confirmation is not removed",
          arguments: [true, false])
    func refusesChangedKeyDuringConfirmation(becameReferenced: Bool) throws {
        let paths = try project()
        let ui = ScriptedPrompter(["Remove key"])
        ui.beforeLastAnswer = {
            if becameReferenced {
                var config = try GatewayStore.load(paths.configFile)
                let added = try connectedGateway(
                    id: "gamma",
                    baseURL: "https://gamma.example.com",
                    secretName: "orphan_a",
                    agents: [.claude]
                )
                config.gateways.append(added)
                try GatewayStore.save(config, to: paths.configFile)
            } else {
                try SecretStore.write(name: "orphan_a", value: "fixture-updated", to: paths.secretsFile)
            }
        }

        let error = #expect(throws: AgentMuxError.self) {
            try keyRemoveCommand(name: "orphan_a", paths: paths, prompter: ui)
        }
        #expect(error?.message.contains("changed during confirmation") == true)
        #expect(try SecretStore.load(paths.secretsFile)["orphan_a"] ==
                (becameReferenced ? "fixture-orphan-a-secret" : "fixture-updated"))
    }
}
