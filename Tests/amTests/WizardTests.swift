import Foundation
import Testing

@testable import am

/// Replays a fixed list of answers, recording what the flow asked so a test can
/// assert on the questions as well as the result.
final class ScriptedPrompter: Prompter {
    private(set) var asked: [String] = []
    private(set) var offered: [String: Any] = [:]
    private(set) var initialSelections: [String: Any] = [:]
    private var queue: [String]

    init(_ answers: [String]) { self.queue = answers }

    /// Plain output the command printed, in order, so a test can assert on
    /// what the user was actually told.
    private(set) var notes: [String] = []
    var beforeLastAnswer: (() throws -> Void)?

    func intro(_: String) {}
    func outro(_: String) {}
    func note(_ message: String) { notes.append(message) }

    private func take(_ message: String) throws -> String {
        asked.append(message)
        guard !queue.isEmpty else {
            throw AgentMuxError("The script ran out, but the flow is still asking: \(message)")
        }
        if queue.count == 1 { try beforeLastAnswer?() }
        return queue.removeFirst()
    }

    func select<Value: Equatable>(_ message: String, _ choices: [Choice<Value>], initial: Value?) throws -> Value {
        offered[message] = choices
        initialSelections[message] = initial.map { $0 as Any }
        let answer = try take(message)
        guard let match = choices.first(where: { selectionName($0.value) == answer || $0.label.contains(answer) })
        else {
            throw AgentMuxError(
                "\"\(message)\" has no option matching \"\(answer)\": \(choices.map(\.label).joined(separator: " / "))"
            )
        }
        return match.value
    }

    /// Scripts can identify a named choice by its ID or by the displayed label.
    private func selectionName<Value>(_ value: Value) -> String? {
        if let name = value as? String { return name }
        if let agent = value as? Agent { return agent.id }
        if case let .existing(id)? = value as? GatewayMenuOption { return id }
        if case let .reuse(name)? = value as? SecretMenuOption { return name }
        if case let .agent(id)? = value as? DeleteAgentOption { return id }
        if let confirm = value as? Bool { return confirm ? "delete" : "cancel" }
        return nil
    }

    func text(_ message: String, placeholder _: String?, defaultValue: String?,
              validate _: ((String) -> String?)?) throws -> String
    {
        let answer = try take(message)
        return answer.isEmpty ? (defaultValue ?? "") : answer
    }

    func password(_ message: String) throws -> String { try take(message) }
}

private func scratchProject(
    _ config: GatewayFile = .empty(), secrets: [String: String] = [:]
) throws -> ProjectPaths {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("am-wiz-\(UUID().uuidString)").path
    let paths = ProjectPaths(root: root)
    try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
    try GatewayStore.save(config, to: paths.configFile)
    try SecretStore.save(secrets, to: paths.secretsFile)
    return paths
}

@Suite("Adding to an existing gateway")
struct ExistingGatewayTests {
    private func existing() throws -> ProjectPaths {
        try scratchProject(
            GatewayFile(gateways: [
                connectedGateway(id: "alpha", baseURL: "https://old.example.com", secretName: "alpha_key", agents: [.claude]),
            ]),
            secrets: ["alpha_key": "sk-old"]
        )
    }

    @Test("An agent already set up is unavailable for addition")
    func refusesExistingAgent() throws {
        let paths = try existing()
        let file = URL(fileURLWithPath: paths.configFile)
        let original = try Data(contentsOf: file)
        let ui = ScriptedPrompter(["alpha", "claude"])
        let error = #expect(throws: AgentMuxError.self) { try addCommand(paths: paths, prompter: ui) }
        #expect(error?.message.contains("Codex CLI") == true)
        #expect(ui.asked == ["Which gateway?", "Which agent?"])
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Abandoning the agent selection leaves existing settings unchanged")
    func cancellingKeepsTheOldSettings() throws {
        let paths = try existing()
        let file = URL(fileURLWithPath: paths.configFile)
        let originalGateways = try Data(contentsOf: file)
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: secrets)
        let ui = ScriptedPrompter(["alpha"])
        #expect(throws: AgentMuxError.self) { try addCommand(paths: paths, prompter: ui) }

        #expect(ui.asked == ["Which gateway?", "Which agent?"])
        #expect(try Data(contentsOf: file) == originalGateways)
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("Adding another agent leaves the original agent using its original connection")
    func addingPreservesOriginal() throws {
        let paths = try existing()
        let original = try GatewayStore.load(paths.configFile).gateway(id: "alpha")
        let ui = ScriptedPrompter(["alpha", "codex"])
        #expect(try addCommand(paths: paths, prompter: ui) == 0)

        let gateway = try GatewayStore.load(paths.configFile).gateway(id: "alpha")
        #expect(gateway?.agents["claude"] == original?.agents["claude"])
        #expect(gateway?.sharedConnection == original?.sharedConnection)
        #expect(gateway?.agents["codex"]?.env == ["AGENTMUX_CODEX_KEY": "${secret:alpha_key}"])
        #expect(ui.asked == ["Which gateway?", "Which agent?"])
    }
}

@Suite("Abandoning the wizard")
struct AbortTests {
    /// `init` used to create the directory and two empty files before asking
    /// anything, so a Ctrl-C left a project that `am init` then refused to
    /// touch again ("already exists") while holding no usable gateway.
    @Test("Abandoning init leaves no .agentmux/")
    func initLeavesNothing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("am-abort-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let paths = ProjectPaths(root: root)

        // Answers run out at "Paste the value …": the script ends mid-wizard, the
        // same place an interrupted run would stop.
        let ui = ScriptedPrompter([
            "Add a new gateway", "my-gateway", "https://example.com", "Enter a new key", "my-gateway_key",
        ])

        #expect(throws: (any Error).self) {
            try initCommand(paths: paths, prompter: ui)
        }
        #expect(ui.asked.last == "Paste the value for my-gateway_key")
        #expect(!FileManager.default.fileExists(atPath: paths.directory))
    }

    /// The key used to be written the moment it was pasted, which put a secret
    /// on disk for a gateway that was never finished.
    @Test("A key pasted before abandoning is not stored")
    func abortedSecretIsNotStored() throws {
        let paths = try scratchProject()
        let ui = ScriptedPrompter([
            "Add a new gateway", "my-gateway", "https://example.com", "Enter a new key", "my-gateway_key", "fixture",
        ])

        #expect(throws: (any Error).self) { try addCommand(paths: paths, prompter: ui) }
        #expect(ui.asked.last == "Which agent?")
        #expect(try SecretStore.load(paths.secretsFile).isEmpty)
        #expect(try GatewayStore.load(paths.configFile).gateways.isEmpty)
    }

    @Test("Abandoning touches nothing that was already there")
    func existingConfigSurvives() throws {
        let paths = try scratchProject(
            GatewayFile(gateways: [Gateway(id: "keep", label: nil, agents: [:])]),
            secrets: ["old_key": "sk-old"]
        )
        let ui = ScriptedPrompter(["Add a new gateway", "later"])

        #expect(throws: (any Error).self) { try addCommand(paths: paths, prompter: ui) }
        #expect(try GatewayStore.load(paths.configFile).gateways.map(\.id) == ["keep"])
        #expect(try SecretStore.load(paths.secretsFile) == ["old_key": "sk-old"])
    }
}

@Suite("Initializing a project with existing secrets")
struct InitSecretTests {
    private func emptyProject() throws -> ProjectPaths {
        let paths = ProjectPaths(root: try scratchDirectory())
        try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
        return paths
    }

    private func setup(_ choice: [String], in paths: ProjectPaths) throws {
        let ui = ScriptedPrompter(["Add a new gateway", "alpha", "https://example.com"] + choice + ["claude"])
        _ = try initCommand(paths: paths, prompter: ui)
    }

    @Test("An existing gateway file blocks init with or without secrets", arguments: [true, false])
    func alreadyInitialized(hasSecrets: Bool) throws {
        let paths = try emptyProject()
        try GatewayStore.save(.empty(), to: paths.configFile)
        if hasSecrets { try SecretStore.save(["shared": "fixture"], to: paths.secretsFile) }
        let run = try runAm(["init"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("already exists"))
        #expect(run.stderr.contains("am add"))
        #expect(try GatewayStore.load(paths.configFile).gateways.isEmpty)
        #expect(FileManager.default.fileExists(atPath: paths.secretsFile) == hasSecrets)
    }

    @Test("Choosing an existing key or no key leaves the file untouched",
          arguments: ["shared", "No key needed"])
    func keepsExistingFile(choice: String) throws {
        let paths = try emptyProject()
        try SecretStore.save(["shared": "fixture", "other": "another"], to: paths.secretsFile)
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)
        try setup([choice], in: paths)
        #expect(try Data(contentsOf: file) == original)
        let config = try GatewayStore.load(paths.configFile)
        let token = config.gateway(id: "alpha")?.agents["claude"]?.settings?["ANTHROPIC_AUTH_TOKEN"]
        #expect(token == (choice == "shared" ? "${secret:shared}" : ""))
    }

    @Test("Adding a new key during init preserves other keys")
    func addsOneKey() throws {
        let paths = try emptyProject()
        try SecretStore.save(["shared": "fixture"], to: paths.secretsFile)
        try setup(["Enter a new key", "extra", "another"], in: paths)
        #expect(try SecretStore.load(paths.secretsFile) == ["shared": "fixture", "extra": "another"])
    }

    @Test("A fresh keyless project has an owner-only empty secrets file")
    func freshFile() throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        try setup(["No key needed"], in: paths)
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.secretsFile)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(try SecretStore.load(paths.secretsFile).isEmpty)
    }

    @Test("Unreadable or invalid secrets stop init before any write", arguments: [true, false])
    func refusesBadFile(unreadable: Bool) throws {
        let paths = try emptyProject()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = Data((unreadable ? #"{"shared":"fixture"}"# : "[").utf8)
        try original.write(to: file)
        let manager = FileManager.default
        if unreadable {
            try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: paths.secretsFile)
        }
        let error = #expect(throws: AgentMuxError.self) { try setup(["No key needed"], in: paths) }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.secretsFile)
        #expect(error?.message.contains("secrets.json") == true)
        #expect(try Data(contentsOf: file) == original)
        #expect(!manager.fileExists(atPath: paths.configFile))
    }
}

@Suite("Saving the gateway and its key together")
struct GatewayWriteTests {
    @Test("A failed init leaves no new secrets file", arguments: [true, false])
    func failedInit(addKey: Bool) throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        let manager = FileManager.default
        let choice = addKey ? ["Enter a new key", "extra", "fixture"] : ["No key needed"]
        let ui = ScriptedPrompter(["Add a new gateway", "alpha", "https://example.com"] + choice + ["claude"])
        // Simulate a conflicting path appearing after init checked for a config.
        ui.beforeLastAnswer = {
            try manager.createDirectory(atPath: paths.configFile, withIntermediateDirectories: true)
        }
        #expect(throws: (any Error).self) {
            try initCommand(paths: paths, prompter: ui)
        }
        #expect(ui.asked.contains("Which key?"))
        #expect(ui.notes.isEmpty)
        #expect(try manager.contentsOfDirectory(atPath: paths.directory) == ["gateways.json"])
    }

    @Test("Init does not overwrite a gateway file created during the wizard")
    func concurrentInit() throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        let ui = ScriptedPrompter([
            "Add a new gateway", "alpha", "https://example.com", "Enter a new key", "extra", "fixture", "claude",
        ])
        ui.beforeLastAnswer = {
            try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
            try GatewayStore.save(.empty(), to: paths.configFile)
        }
        #expect(throws: (any Error).self) {
            try initCommand(paths: paths, prompter: ui)
        }
        #expect(try GatewayStore.load(paths.configFile).gateways.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.secretsFile))
    }

    @Test("A failed add restores the exact original secrets after insertion or replacement",
          arguments: ["extra", "shared"])
    func failedAdd(name: String) throws {
        let paths = try scratchProject()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = Data(#"{ "shared" : "before" }"#.utf8)
        try original.write(to: file)
        let ui = ScriptedPrompter([
            "Add a new gateway", "alpha", "https://example.com", "Enter a new key", name, "after", "claude",
        ])
        let manager = FileManager.default
        ui.beforeLastAnswer = {
            try manager.moveItem(atPath: paths.configFile, toPath: paths.configFile + ".bak")
            try manager.createDirectory(atPath: paths.configFile, withIntermediateDirectories: false)
        }
        #expect(throws: (any Error).self) { try addCommand(paths: paths, prompter: ui) }
        #expect(manager.fileExists(atPath: paths.configFile + ".bak"))
        #expect(try Data(contentsOf: file) == original)
        let attributes = try manager.attributesOfItem(atPath: paths.secretsFile)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test("Adding an agent preserves a deletion made while the wizard is open")
    func preservesConcurrentDeletion() throws {
        let keep = try connectedGateway(id: "keep", baseURL: "https://example.com/v1", agents: [.claude])
        let removed = Gateway(id: "removed", label: nil, agents: ["claude": AgentConfig(settings: [:])])
        let paths = try scratchProject(GatewayFile(gateways: [keep, removed]))
        let ui = ScriptedPrompter(["keep", "codex"])
        ui.beforeLastAnswer = {
            try GatewayStore.save(GatewayFile(gateways: [keep]), to: paths.configFile)
        }

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        let latest = try GatewayStore.load(paths.configFile)
        #expect(latest.gateways.map(\.id) == ["keep"])
        #expect(latest.gateway(id: "keep")?.agents["claude"] == keep.agents["claude"])
        #expect(latest.gateway(id: "keep")?.agents["codex"]?.args?
            .contains("model_provider=\"keep\"") == true)
    }

    @Test("A changed or deleted target is not overwritten or recreated", arguments: [true, false])
    func refusesChangedTarget(deleted: Bool) throws {
        let target = try connectedGateway(id: "alpha", baseURL: "https://example.com/v1", secretName: "shared", agents: [.claude])
        let paths = try scratchProject(GatewayFile(gateways: [target]), secrets: ["shared": "fixture"])
        let file = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: file)
        var changed = GatewayFile(gateways: [target])
        if deleted {
            changed.gateways.removeAll()
        } else {
            changed.gateways[0].label = "Reconfigured"
        }
        let ui = ScriptedPrompter(["alpha", "codex"])
        ui.beforeLastAnswer = { try GatewayStore.save(changed, to: paths.configFile) }

        let error = #expect(throws: AgentMuxError.self) { try addCommand(paths: paths, prompter: ui) }
        #expect(error?.message.contains("changed") == true)
        #expect(try GatewayStore.load(paths.configFile) == changed)
        #expect(try Data(contentsOf: file) == originalSecrets)
    }

    @Test("A gateway created by another writer is not replaced and the pending key is rolled back")
    func refusesConcurrentCreation() throws {
        let paths = try scratchProject(secrets: ["shared": "fixture"])
        let file = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: file)
        let created = try connectedGateway(id: "alpha", baseURL: "https://other.example.com", agents: [.claude])
        let latest = GatewayFile(gateways: [created])
        let ui = ScriptedPrompter(["Add a new gateway", "alpha", "https://example.com/v1", "Enter a new key", "extra", "new fixture", "codex"])
        ui.beforeLastAnswer = { try GatewayStore.save(latest, to: paths.configFile) }

        let error = #expect(throws: AgentMuxError.self) { try addCommand(paths: paths, prompter: ui) }
        #expect(error?.message.contains("changed") == true)
        #expect(try GatewayStore.load(paths.configFile) == latest)
        #expect(try Data(contentsOf: file) == originalSecrets)
    }
}

@Suite("Wizard: first run")
struct FirstRunTests {
    @Test("A finished run leaves a working gateway, key only in secrets.json")
    func firstGateway() throws {
        let paths = try scratchProject()
        let ui = ScriptedPrompter([
            "Add a new gateway",        // where to connect
            "my-gateway",               // gateway name
            "https://api.example.com",  // base URL
            "Enter a new key",          // where the key comes from
            "",                         // keep the default name, my-gateway_key
            "sk-real-token-value",      // the key itself
            "claude",                   // which agent
        ])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Gateway name", "Base URL", "Which key?",
            "Name for this key (the key name inside secrets.json)", "Paste the value for my-gateway_key", "Which agent?"])

        let config = try GatewayStore.load(paths.configFile)
        let claude = config.gateway(id: "my-gateway")?.agents["claude"]
        #expect(claude?.settings?["ANTHROPIC_BASE_URL"] == "https://api.example.com")
        #expect(claude?.settings?["ANTHROPIC_AUTH_TOKEN"] == "${secret:my-gateway_key}")

        let raw = try String(contentsOfFile: paths.configFile, encoding: .utf8)
        #expect(!raw.contains("sk-real-token-value"))
        #expect(try SecretStore.load(paths.secretsFile) == ["my-gateway_key": "sk-real-token-value"])
    }

    @Test("The official Claude choice skips the gateway name, key and URL")
    func officialNeedsNoName() throws {
        let paths = try scratchProject(secrets: ["shared": "fixture"])
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: secrets)
        let ui = ScriptedPrompter(["Use official login", "claude"])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Which agent?"])
        #expect(try Data(contentsOf: secrets) == original)

        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: "anthropic")?.agents["claude"]?
            .settings?["ANTHROPIC_BASE_URL"] == "")
    }

    @Test("It asks for the gateway, base URL and key before selecting an agent")
    func asksDestinationFirst() throws {
        let paths = try scratchProject()
        let ui = ScriptedPrompter([
            "Add a new gateway", "gw", "https://api.example.com", "No key needed", "claude",
        ])
        _ = try addCommand(paths: paths, prompter: ui)

        #expect(ui.asked == ["Which gateway?", "Gateway name", "Base URL", "Which key?", "Which agent?"])
    }
}

@Suite("Wizard: Codex login")
struct CodexLoginTests {
    private let officialConfig = AgentConfig(args: ["-c", "model_provider=\"openai\""])

    @Test("Configured official gateways are hidden and the choice disappears once all exist")
    func hidesConfiguredOfficialGateways() throws {
        let paths = try scratchProject()
        let first = ScriptedPrompter(["Use official login", "codex"])
        #expect(try addCommand(paths: paths, prompter: first) == 0)
        let second = ScriptedPrompter(["Use official login", "claude"])
        #expect(try addCommand(paths: paths, prompter: second) == 0)
        #expect((second.offered["Which gateway?"] as? [Choice<GatewayMenuOption>])?.map(\.label) == ["Add a new gateway", "Use official login"])
        #expect((second.offered["Which agent?"] as? [Choice<Agent>])?.map(\.value) == [.claude, .agy])

        let third = ScriptedPrompter(["Use official login", "agy"])
        #expect(try addCommand(paths: paths, prompter: third) == 0)
        #expect((third.offered["Which agent?"] as? [Choice<Agent>])?.map(\.value) == [.agy])

        let fourth = ScriptedPrompter([])
        #expect(throws: AgentMuxError.self) { try addCommand(paths: paths, prompter: fourth) }
        #expect((fourth.offered["Which gateway?"] as? [Choice<GatewayMenuOption>])?.map(\.label) == ["Add a new gateway"])

        #expect(try deleteCommand(paths: paths, prompter: ScriptedPrompter(["openai", "codex", "Delete gateway"])) == 0)
        let fifth = ScriptedPrompter(["Use official login", "codex"])
        #expect(try addCommand(paths: paths, prompter: fifth) == 0)
        #expect((fifth.offered["Which agent?"] as? [Choice<Agent>])?.map(\.value) == [.codex])
    }

    @Test("Official Codex init skips the key menu", arguments: [true, false])
    func officialInit(hasSecrets: Bool) throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = Data(#"{ "shared" : "fixture" }"#.utf8)
        if hasSecrets {
            try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
            try original.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.secretsFile)
        }
        let ui = ScriptedPrompter(["Use official login", "codex"])

        #expect(try initCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Which agent?"])
        #expect(try GatewayStore.load(paths.configFile).gateway(id: "openai")?.agents["codex"] == officialConfig)
        if hasSecrets {
            #expect(try Data(contentsOf: file) == original)
        } else {
            #expect(try SecretStore.load(paths.secretsFile).isEmpty)
            let attributes = try FileManager.default.attributesOfItem(atPath: paths.secretsFile)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
        }
    }

    @Test("Adding official Codex preserves existing keys and will not replace a configured agent", arguments: [true, false])
    func officialAdd(alreadyConfigured: Bool) throws {
        let claude = AgentConfig(settings: ["ANTHROPIC_AUTH_TOKEN": "${secret:shared}"])
        let shared = Gateway(id: "third-party", label: nil, agents: ["claude": claude])
        var gateways = [shared]
        if alreadyConfigured {
            gateways.append(try officialGateway(.codex))
        }
        let paths = try scratchProject(GatewayFile(gateways: gateways),
                                       secrets: ["shared": "fixture", "other": "another"])
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)
        let ui = ScriptedPrompter(["Use official login", "codex"])

        if alreadyConfigured {
            let original = try GatewayStore.load(paths.configFile)
            #expect(throws: AgentMuxError.self) { try addCommand(paths: paths, prompter: ui) }
            #expect(try GatewayStore.load(paths.configFile) == original)
        } else {
            #expect(try addCommand(paths: paths, prompter: ui) == 0)
            #expect(try GatewayStore.load(paths.configFile).gateway(id: "openai")?.agents == ["codex": officialConfig])
        }
        #expect(ui.asked == ["Which gateway?", "Which agent?"])
        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: "third-party") == shared)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Add chooses a new gateway, base URL and key before the agent", arguments: [true, false])
    func customAdd(reuse: Bool) throws {
        let paths = try scratchProject(secrets: ["shared": "fixture"])
        let choice = reuse ? ["shared"] : ["Enter a new key", "extra", "another"]
        let ui = ScriptedPrompter(["Add a new gateway", "alpha", "https://api.example.com"] + choice + ["codex"])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(Array(ui.asked.prefix(4)) == ["Which gateway?", "Gateway name", "Base URL", "Which key?"])
        #expect(ui.asked.last == "Which agent?")
        let codex = try GatewayStore.load(paths.configFile).gateway(id: "alpha")?.agents["codex"]
        #expect(codex?.args?.contains("model_providers.alpha.wire_api=\"responses\"") == true)
        #expect(codex?.env == ["AGENTMUX_CODEX_KEY": reuse ? "${secret:shared}" : "${secret:extra}"])
        #expect(try SecretStore.load(paths.secretsFile) == (reuse
            ? ["shared": "fixture"] : ["shared": "fixture", "extra": "another"]))
    }

    @Test("Adding a new Codex gateway preserves explicit advanced configuration")
    func preservesAdvancedGateway() throws {
        let advanced = Gateway(id: "advanced", label: nil, agents: [
            "codex": AgentConfig(args: ["--profile", "custom"]),
        ])
        let paths = try scratchProject(GatewayFile(gateways: [advanced]))
        let ui = ScriptedPrompter([
            "Add a new gateway", "alpha", "https://api.example.com", "No key needed", "codex",
        ])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: "advanced") == advanced)
        #expect(config.gateway(id: "alpha")?.agents["codex"]?.args?
            .contains("model_providers.alpha.wire_api=\"responses\"") == true)
    }
}

@Suite("Wizard: one key, several agents")
struct SharedKeyTests {
    private func projectWithClaude() throws -> ProjectPaths {
        try scratchProject(
            GatewayFile(gateways: [
                connectedGateway(id: "my-gateway", baseURL: "https://api.example.com", secretName: "my-gateway_key", agents: [.claude]),
            ]),
            secrets: ["my-gateway_key": "sk-shared-token"]
        )
    }

    @Test("Adding Codex to an existing gateway reuses its URL and key without asking again")
    func reuseKey() throws {
        let paths = try projectWithClaude()
        let ui = ScriptedPrompter(["my-gateway", "codex"])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?", "Which agent?"])

        let config = try GatewayStore.load(paths.configFile)
        let codex = config.gateway(id: "my-gateway")?.agents["codex"]
        #expect(codex?.env?["AGENTMUX_CODEX_KEY"] == "${secret:my-gateway_key}")
        #expect(codex?.args?.contains("model_providers.my-gateway.base_url=\"https://api.example.com/v1\"") == true)
        // Nothing new was written, and the flow never asked to paste a key.
        #expect(try SecretStore.load(paths.secretsFile) == ["my-gateway_key": "sk-shared-token"])
        #expect(!ui.asked.contains { $0.contains("Paste the value") })
    }

    @Test("A new gateway still offers existing keys for reuse")
    func reuseIsOffered() throws {
        let paths = try projectWithClaude()
        let ui = ScriptedPrompter([
            "Add a new gateway", "other", "https://api.example.com/v1", "my-gateway_key", "codex",
        ])

        _ = try addCommand(paths: paths, prompter: ui)
        let secretChoices = try #require(ui.offered["Which key?"] as? [Choice<SecretMenuOption>])
        #expect(secretChoices.first?.value == .reuse("my-gateway_key"))
        #expect(secretChoices.first?.label.contains("Reuse") == true)
    }

    @Test("Another provider means another key")
    func separateKeys() throws {
        let paths = try projectWithClaude()
        let ui = ScriptedPrompter([
            "Add a new gateway", "other", "https://api.other.ai", "Enter a new key", "other_key", "sk-other-token",
            "claude",
        ])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(try SecretStore.load(paths.secretsFile) == [
            "my-gateway_key": "sk-shared-token", "other_key": "sk-other-token",
        ])
    }
}

@Suite("What the wizard writes")
struct WizardConfigTests {
    @Test("A custom Claude endpoint references the key, never inlines it")
    func claudeCustom() {
        let config = buildAgentConfig(for: .claude, login: .custom(
            gatewayID: "my-gateway",
            baseURL: "https://api.example.com", secretName: "my-gateway_key"
        ))
        #expect(config.settings?["ANTHROPIC_AUTH_TOKEN"] == "${secret:my-gateway_key}")
    }

    @Test("A custom Codex endpoint takes its key through env_key")
    func codexCustom() {
        let config = buildAgentConfig(for: .codex, login: .custom(
            gatewayID: "my-gateway",
            baseURL: "https://api.example.com/v1", secretName: "my-gateway_key"
        ))
        let args = config.args ?? []
        #expect(args.contains("model_providers.my-gateway.base_url=\"https://api.example.com/v1\""))
        #expect(args.contains("model_providers.my-gateway.wire_api=\"responses\""))
        #expect(args.contains("model_providers.my-gateway.env_key=\"AGENTMUX_CODEX_KEY\""))
        #expect(config.env == ["AGENTMUX_CODEX_KEY": "${secret:my-gateway_key}"])
        #expect(!args.joined(separator: " ").contains("${secret:"))
    }

    @Test("A keyless custom Codex endpoint uses responses")
    func codexWireAPI() {
        let config = buildAgentConfig(for: .codex, login: .custom(
            gatewayID: "my-gateway",
            baseURL: "https://api.example.com/v1", secretName: nil
        ))
        #expect(config.args?.contains("model_providers.my-gateway.wire_api=\"responses\"") == true)
    }

    /// Codex's `/status` prints the provider's id — the key the table is
    /// defined under — not its `name` field. Registering every gateway under
    /// one shared id made that line read "agentmux" whichever gateway the user
    /// had picked, which is the one thing it is there to tell them.
    @Test("The provider id is the gateway name, so /status can tell them apart")
    func providerIdIsTheGatewayName() {
        let config = buildAgentConfig(for: .codex, login: .custom(
            gatewayID: "mixroute",
            baseURL: "https://api.example.com/v1", secretName: "mixroute_key"
        ))
        let args = config.args ?? []
        #expect(args.contains("model_provider=\"mixroute\""))
        #expect(args.contains("model_providers.mixroute.base_url=\"https://api.example.com/v1\""))
        #expect(!args.joined(separator: " ").contains("agentmux"))
    }

    @Test("A different gateway name gives a different provider id")
    func anotherGatewayGetsItsOwnId() {
        let config = buildAgentConfig(for: .codex, login: .custom(
            gatewayID: "openrouter",
            baseURL: "https://openrouter.ai/api/v1", secretName: "openrouter_key"
        ))
        let args = config.args ?? []
        #expect(args.contains("model_provider=\"openrouter\""))
        #expect(args.contains("model_providers.openrouter.name=\"openrouter\""))
    }

    @Test("Official Codex goes back to the built-in provider, with no env")
    func codexOfficial() {
        let config = buildAgentConfig(for: .codex, login: .official)
        #expect(config.args == ["-c", "model_provider=\"openai\""])
        #expect(config.env == nil)
    }
}

@Suite("Wizard: Antigravity login", .serialized)
struct AgyLoginTests {
    private struct AgyReport: Decodable {
        let argv: [String]
        let env: [String: String]
        let settings: [String: String]?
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

    @Test("Gateway name google is reserved for official login")
    func googleNameIsReserved() {
        let error = GatewayInputValidation.gatewayName("google", existing: [])
        #expect(error?.contains("reserved") == true)
    }
}
