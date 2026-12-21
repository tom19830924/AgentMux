import Foundation
import Testing

@testable import am

/// Replays a fixed list of answers, recording what the flow asked so a test can
/// assert on the questions as well as the result.
final class ScriptedPrompter: Prompter {
    private(set) var asked: [String] = []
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

    func select(_ message: String, _ choices: [Choice], initial: String?) throws -> String {
        let answer = try take(message)
        guard let match = choices.first(where: { $0.value == answer || $0.label.contains(answer) })
        else {
            throw AgentMuxError(
                "\"\(message)\" has no option matching \"\(answer)\": \(choices.map(\.label).joined(separator: " / "))"
            )
        }
        return match.value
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

@Suite("Overwriting what is there")
struct OverwriteTests {
    private func existing() throws -> ProjectPaths {
        try scratchProject(
            GatewayFile(version: 1, gateways: [
                Gateway(id: "alpha", label: nil, agents: [
                    "claude": AgentConfig(settings: ["ANTHROPIC_BASE_URL": "https://old.example.com"]),
                ]),
            ]),
            secrets: ["alpha_key": "sk-old"]
        )
    }

    @Test("An agent already set up asks before being replaced")
    func asksBeforeOverwriting() throws {
        let paths = try existing()
        let ui = ScriptedPrompter(["claude", "A third-party gateway", "alpha", "Cancel"])
        #expect(throws: (any Error).self) { try addCommand(paths: paths, prompter: ui) }
        #expect(ui.asked.contains { $0.contains("already has claude set up") })
    }

    /// Cancelling has to leave the old settings exactly as they were, or the
    /// confirmation would be worse than useless.
    @Test("Cancelling leaves the old settings exactly as they were")
    func cancellingKeepsTheOldSettings() throws {
        let paths = try existing()
        let ui = ScriptedPrompter(["claude", "A third-party gateway", "alpha", "Cancel"])
        #expect(throws: (any Error).self) { try addCommand(paths: paths, prompter: ui) }

        let config = try GatewayStore.load(paths.configFile)
        let settings = config.gateway(id: "alpha")?.agents["claude"]?.settings
        #expect(settings?["ANTHROPIC_BASE_URL"] == "https://old.example.com")
    }

    @Test("Replacing writes the new settings")
    func overwritingReplacesThem() throws {
        let paths = try existing()
        let ui = ScriptedPrompter([
            "claude", "A third-party gateway", "alpha", "Replace it",
            "https://new.example.com", "Reuse alpha_key",
        ])
        #expect(try addCommand(paths: paths, prompter: ui) == 0)

        let config = try GatewayStore.load(paths.configFile)
        let settings = config.gateway(id: "alpha")?.agents["claude"]?.settings
        #expect(settings?["ANTHROPIC_BASE_URL"] == "https://new.example.com")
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
            "claude", "A third-party gateway", "my-gateway",
            "https://api.example.com", "Enter a new key", "my-gateway_key",
        ])

        #expect(throws: (any Error).self) {
            try addCommand(paths: paths, prompter: ui, creatingProject: true)
        }
        #expect(!FileManager.default.fileExists(atPath: paths.directory))
    }

    /// The key used to be written the moment it was pasted, which put a secret
    /// on disk for a gateway that was never finished.
    @Test("A key pasted before abandoning is not stored")
    func abortedSecretIsNotStored() throws {
        let paths = try scratchProject()
        let ui = ScriptedPrompter([
            "claude", "A third-party gateway", "my-gateway",
            "https://api.example.com", "Enter a new key", "my-gateway_key",
        ])

        #expect(throws: (any Error).self) { try addCommand(paths: paths, prompter: ui) }
        #expect(try SecretStore.load(paths.secretsFile).isEmpty)
        #expect(try GatewayStore.load(paths.configFile).gateways.isEmpty)
    }

    @Test("Abandoning touches nothing that was already there")
    func existingConfigSurvives() throws {
        let paths = try scratchProject(
            GatewayFile(version: 1, gateways: [Gateway(id: "keep", label: nil, agents: [:])]),
            secrets: ["old_key": "sk-old"]
        )
        let ui = ScriptedPrompter(["claude", "A third-party gateway", "Add a new gateway", "later"])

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
        let ui = ScriptedPrompter(["claude", "custom", "alpha", "https://example.com"] + choice)
        _ = try addCommand(paths: paths, prompter: ui, creatingProject: true)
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
        // Simulate a conflicting path appearing after init checked for a config.
        try manager.createDirectory(atPath: paths.configFile, withIntermediateDirectories: true)
        let choice = addKey ? ["Enter a new key", "extra", "fixture"] : ["No key needed"]
        let ui = ScriptedPrompter(["claude", "custom", "alpha", "https://example.com"] + choice)
        #expect(throws: (any Error).self) {
            try addCommand(paths: paths, prompter: ui, creatingProject: true)
        }
        #expect(ui.asked.contains("Which key?"))
        #expect(ui.notes.isEmpty)
        #expect(try manager.contentsOfDirectory(atPath: paths.directory) == ["gateways.json"])
    }

    @Test("Init does not overwrite a gateway file created during the wizard")
    func concurrentInit() throws {
        let paths = ProjectPaths(root: try scratchDirectory())
        let ui = ScriptedPrompter([
            "claude", "custom", "alpha", "https://example.com", "Enter a new key", "extra", "fixture",
        ])
        ui.beforeLastAnswer = {
            try FileManager.default.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
            try GatewayStore.save(.empty(), to: paths.configFile)
        }
        #expect(throws: (any Error).self) {
            try addCommand(paths: paths, prompter: ui, creatingProject: true)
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
            "claude", "custom", "alpha", "https://example.com", "Enter a new key", name, "after",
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
}

@Suite("Wizard: first run")
struct FirstRunTests {
    @Test("A finished run leaves a working gateway, key only in secrets.json")
    func firstGateway() throws {
        let paths = try scratchProject()
        let ui = ScriptedPrompter([
            "claude",                   // which agent
            "custom",                   // where to connect
            "my-gateway",               // gateway name
            "https://api.example.com",  // base URL
            "Enter a new key",          // where the key comes from
            "",                         // keep the default name, my-gateway_key
            "sk-real-token-value",      // the key itself
        ])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)

        let config = try GatewayStore.load(paths.configFile)
        let claude = config.gateway(id: "my-gateway")?.agents["claude"]
        #expect(claude?.settings?["ANTHROPIC_BASE_URL"] == "https://api.example.com")
        #expect(claude?.settings?["ANTHROPIC_AUTH_TOKEN"] == "${secret:my-gateway_key}")

        let raw = try String(contentsOfFile: paths.configFile, encoding: .utf8)
        #expect(!raw.contains("sk-real-token-value"))
        #expect(try SecretStore.load(paths.secretsFile) == ["my-gateway_key": "sk-real-token-value"])
    }

    @Test("The official choice asks for neither name nor base URL")
    func officialNeedsNoName() throws {
        let paths = try scratchProject()
        let ui = ScriptedPrompter(["claude", "official", "No key needed", ""])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(!ui.asked.contains { $0.contains("Gateway name") })
        #expect(!ui.asked.contains { $0.contains("Base URL") })

        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: "anthropic")?.agents["claude"]?
            .settings?["ANTHROPIC_BASE_URL"] == "")
    }

    @Test("It asks where to connect before it asks for a name")
    func asksDestinationFirst() throws {
        let paths = try scratchProject()
        let ui = ScriptedPrompter([
            "claude", "custom", "gw", "https://api.example.com", "No key needed", "",
        ])
        _ = try addCommand(paths: paths, prompter: ui)

        let destination = ui.asked.firstIndex { $0.contains("Connect to what?") }
        let name = ui.asked.firstIndex { $0.contains("Gateway name") }
        #expect(destination != nil && name != nil)
        #expect(destination! < name!)
    }
}

@Suite("Wizard: Codex login")
struct CodexLoginTests {
    private let officialConfig = AgentConfig(args: ["-c", "model_provider=\"openai\""])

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
        let ui = ScriptedPrompter(["codex", "official"])

        #expect(try addCommand(paths: paths, prompter: ui, creatingProject: true) == 0)
        #expect(ui.asked == ["Which agent?", "Connect to what?"])
        #expect(try GatewayStore.load(paths.configFile).gateway(id: "openai")?.agents["codex"] == officialConfig)
        if hasSecrets {
            #expect(try Data(contentsOf: file) == original)
        } else {
            #expect(try SecretStore.load(paths.secretsFile).isEmpty)
            let attributes = try FileManager.default.attributesOfItem(atPath: paths.secretsFile)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
        }
    }

    @Test("Adding or replacing official Codex preserves existing keys", arguments: [true, false])
    func officialAdd(replacing: Bool) throws {
        let claude = AgentConfig(settings: ["ANTHROPIC_AUTH_TOKEN": "${secret:shared}"])
        let previous = AgentConfig(env: ["AGENTMUX_CODEX_KEY": "${secret:shared}"])
        let shared = Gateway(id: "third-party", label: nil, agents: ["claude": claude])
        var gateways = [shared]
        if replacing {
            gateways.append(Gateway(id: "openai", label: nil, agents: ["codex": previous]))
        }
        let paths = try scratchProject(GatewayFile(version: 1, gateways: gateways),
                                       secrets: ["shared": "fixture", "other": "another"])
        let file = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: file)
        let ui = ScriptedPrompter(["codex", "official"] + (replacing ? ["Replace it"] : []))

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which agent?", "Connect to what?"]
            + (replacing ? ["\"openai\" already has codex set up"] : []))
        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: "openai")?.agents == ["codex": officialConfig])
        #expect(config.gateway(id: "third-party") == shared)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Custom Codex skips API shape and can reuse or enter a key", arguments: [true, false])
    func customAdd(reuse: Bool) throws {
        let paths = try scratchProject(secrets: ["shared": "fixture"])
        let choice = reuse ? ["shared"] : ["Enter a new key", "extra", "another"]
        let ui = ScriptedPrompter([
            "codex", "custom", "alpha", "https://api.example.com",
        ] + choice)

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        #expect(Array(ui.asked.prefix(5)) == ["Which agent?", "Connect to what?", "Gateway name", "Base URL", "Which key?"])
        let codex = try GatewayStore.load(paths.configFile).gateway(id: "alpha")?.agents["codex"]
        #expect(codex?.args?.contains("model_providers.alpha.wire_api=\"responses\"") == true)
        #expect(codex?.env == ["AGENTMUX_CODEX_KEY": reuse ? "${secret:shared}" : "${secret:extra}"])
        #expect(try SecretStore.load(paths.secretsFile) == (reuse
            ? ["shared": "fixture"] : ["shared": "fixture", "extra": "another"]))
    }

    @Test("Adding a new Codex gateway preserves previously saved wire API values")
    func preservesLegacyGateway() throws {
        let legacy = Gateway(id: "legacy", label: nil, agents: [
            "codex": AgentConfig(args: ["-c", "model_providers.legacy.wire_api=\"chat\""]),
        ])
        let paths = try scratchProject(GatewayFile(version: 1, gateways: [legacy]))
        let ui = ScriptedPrompter([
            "codex", "custom", "Add a new gateway", "alpha", "https://api.example.com", "No key needed",
        ])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)
        let config = try GatewayStore.load(paths.configFile)
        #expect(config.gateway(id: "legacy") == legacy)
        #expect(config.gateway(id: "alpha")?.agents["codex"]?.args?
            .contains("model_providers.alpha.wire_api=\"responses\"") == true)
    }
}

@Suite("Wizard: one key, several agents")
struct SharedKeyTests {
    private func projectWithClaude() throws -> ProjectPaths {
        try scratchProject(
            GatewayFile(version: 1, gateways: [
                Gateway(id: "my-gateway", label: nil, agents: [
                    "claude": AgentConfig(settings: [
                        "ANTHROPIC_BASE_URL": "https://api.example.com",
                        "ANTHROPIC_AUTH_TOKEN": "${secret:my-gateway_key}",
                    ]),
                ]),
            ]),
            secrets: ["my-gateway_key": "sk-shared-token"]
        )
    }

    @Test("Adding codex to a gateway reuses its key without a repaste")
    func reuseKey() throws {
        let paths = try projectWithClaude()
        let ui = ScriptedPrompter([
            "codex", "custom", "my-gateway", "https://api.example.com/v1",
            "my-gateway_key",
        ])

        #expect(try addCommand(paths: paths, prompter: ui) == 0)

        let config = try GatewayStore.load(paths.configFile)
        let codex = config.gateway(id: "my-gateway")?.agents["codex"]
        #expect(codex?.env?["AGENTMUX_CODEX_KEY"] == "${secret:my-gateway_key}")
        // Nothing new was written, and the flow never asked to paste a key.
        #expect(try SecretStore.load(paths.secretsFile) == ["my-gateway_key": "sk-shared-token"])
        #expect(!ui.asked.contains { $0.contains("Paste the value") })
    }

    @Test("Reusing an existing key is the first option offered")
    func reuseIsOffered() throws {
        let paths = try projectWithClaude()
        var secretChoices: [Choice] = []

        final class Spy: Prompter {
            let inner: ScriptedPrompter
            let onSecretQuestion: ([Choice]) -> Void
            init(_ inner: ScriptedPrompter, _ onSecretQuestion: @escaping ([Choice]) -> Void) {
                self.inner = inner
                self.onSecretQuestion = onSecretQuestion
            }
            func intro(_ m: String) { inner.intro(m) }
            func outro(_ m: String) { inner.outro(m) }
            func select(_ m: String, _ c: [Choice], initial: String?) throws -> String {
                if m.contains("Which key?") { onSecretQuestion(c) }
                return try inner.select(m, c, initial: initial)
            }
            func text(_ m: String, placeholder: String?, defaultValue: String?,
                      validate: ((String) -> String?)?) throws -> String {
                try inner.text(m, placeholder: placeholder, defaultValue: defaultValue, validate: validate)
            }
            func password(_ m: String) throws -> String { try inner.password(m) }
        }

        let ui = Spy(ScriptedPrompter([
            "codex", "custom", "my-gateway", "https://api.example.com/v1",
            "my-gateway_key",
        ])) { secretChoices = $0 }

        _ = try addCommand(paths: paths, prompter: ui)
        #expect(secretChoices.first?.value == "my-gateway_key")
        #expect(secretChoices.first?.label.contains("Reuse") == true)
    }

    @Test("Another provider means another key")
    func separateKeys() throws {
        let paths = try projectWithClaude()
        let ui = ScriptedPrompter([
            "claude", "custom", "Add a new gateway", "other", "https://api.other.ai",
            "Enter a new key", "other_key", "sk-other-token", "",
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
        let config = buildAgentConfig(WizardAnswers(
            agent: .claude, mode: .custom, name: "my-gateway",
            baseURL: "https://api.example.com", secretName: "my-gateway_key"
        ))
        #expect(config.settings?["ANTHROPIC_AUTH_TOKEN"] == "${secret:my-gateway_key}")
    }

    @Test("A custom Codex endpoint takes its key through env_key")
    func codexCustom() {
        let config = buildAgentConfig(WizardAnswers(
            agent: .codex, mode: .custom, name: "my-gateway",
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
        let config = buildAgentConfig(WizardAnswers(
            agent: .codex, mode: .custom, name: "my-gateway",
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
        let config = buildAgentConfig(WizardAnswers(
            agent: .codex, mode: .custom, name: "mixroute",
            baseURL: "https://api.example.com/v1", secretName: "mixroute_key"
        ))
        let args = config.args ?? []
        #expect(args.contains("model_provider=\"mixroute\""))
        #expect(args.contains("model_providers.mixroute.base_url=\"https://api.example.com/v1\""))
        #expect(!args.joined(separator: " ").contains("agentmux"))
    }

    @Test("A different gateway name gives a different provider id")
    func anotherGatewayGetsItsOwnId() {
        let config = buildAgentConfig(WizardAnswers(
            agent: .codex, mode: .custom, name: "openrouter",
            baseURL: "https://openrouter.ai/api/v1", secretName: "openrouter_key"
        ))
        let args = config.args ?? []
        #expect(args.contains("model_provider=\"openrouter\""))
        #expect(args.contains("model_providers.openrouter.name=\"openrouter\""))
    }

    @Test("Official Codex goes back to the built-in provider, with no env")
    func codexOfficial() {
        let config = buildAgentConfig(WizardAnswers(
            agent: .codex, mode: .official, name: "openai",
            baseURL: nil, secretName: nil
        ))
        #expect(config.args == ["-c", "model_provider=\"openai\""])
        #expect(config.env == nil)
    }
}
