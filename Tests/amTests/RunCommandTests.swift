import Foundation
import Testing

@testable import am

/// Everything between "the user typed `am claude`" and the agent taking over.
@Suite("Guards before launch", .serialized)
struct RunCommandGuardTests {
    @Test("With no gateways at all, it points at am add")
    func noGatewaysAtAll() throws {
        let paths = try projectFixture(gateways: .empty())
        let run = try runAm(["claude"], in: paths.root)
        #expect(run.status != 0)
        #expect(run.stderr.contains("am add"))
    }

    @Test("Gateways exist, but none supports this agent")
    func noGatewaySupportsTheAgent() throws {
        let paths = try projectFixture()  // claude only
        let run = try runAm(["codex"], in: paths.root)
        #expect(run.status != 0)
        #expect(run.stderr.contains("codex"))
    }

    @Test("An unknown -g lists the ones that exist")
    func unknownGatewayListsTheOnesThatExist() throws {
        let paths = try projectFixture()
        let run = try runAm(["-g", "nope", "claude"], in: paths.root)
        #expect(run.status != 0)
        #expect(run.stderr.contains("nope"))
        #expect(run.stderr.contains("alpha"))
    }

    /// Another gateway has to support codex, or the earlier "nothing supports
    /// this agent" guard fires first and this path is never reached.
    @Test("The named gateway has no such agent")
    func gatewayMissingTheAgent() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: ["claude": AgentConfig(settings: [:])]),
            Gateway(id: "beta", label: nil, agents: ["codex": AgentConfig(args: [])]),
        ]))
        let run = try runAm(["-g", "alpha", "codex"], in: paths.root)
        #expect(run.status != 0)
        #expect(run.stderr.contains("alpha"))
        #expect(run.stderr.contains("beta"))  // the hint names what is available
    }

    /// Without a terminal there is no menu to show, so the error has to say
    /// how to pick a gateway instead of just failing.
    @Test("Without a terminal and without -g, it says to use -g")
    func noMenuWithoutATerminal() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: ["claude": AgentConfig(settings: [:])]),
            Gateway(id: "beta", label: nil, agents: ["claude": AgentConfig(settings: [:])]),
        ]))
        let run = try runAm(["claude"], in: paths.root)
        #expect(run.status != 0)
        #expect(run.stderr.contains("-g"))
    }

    /// The promise the whole design rests on: `ps aux` shows every command
    /// line on the machine, so a key must never reach one.
    @Test("A config that would leak a key to argv is refused")
    func refusesToPutAKeyOnTheCommandLine() throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [
                Gateway(id: "leaky", label: nil, agents: [
                    "codex": AgentConfig(args: ["-c", "key=\"${secret:alpha_key}\""]),
                ]),
            ]),
            secrets: ["alpha_key": "sk-would-leak"]
        )
        let run = try runAm(["-g", "leaky", "codex"], in: paths.root)
        #expect(run.status != 0)
        #expect(run.stderr.contains("command line"))
        #expect(!run.stderr.contains("sk-would-leak"))
    }

    @Test("A Claude base URL containing a secret reference is refused")
    func rejectsSecretInBaseURL() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: [
                "claude": AgentConfig(settings: [
                    "ANTHROPIC_BASE_URL": "https://${secret:alpha_key}.example.com",
                    "ANTHROPIC_AUTH_TOKEN": "${secret:alpha_key}",
                ]),
            ]),
        ]))
        let run = try runAm(["-g", "alpha", "--dry-run", "claude"], in: paths.root)
        #expect(run.status != 0)
        #expect(run.stderr.contains("key on the command line"))
        #expect(!run.stderr.contains("sk-fixture-value"))
        #expect(run.stdout.isEmpty)
    }

    @Test("JSON escaping cannot hide an inline secret from launch or dry-run",
          arguments: [true, false])
    func rejectsEscapedSecrets(dryRun: Bool) throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [
                Gateway(id: "alpha", label: nil, agents: [
                    "claude": AgentConfig(settings: ["OTHER": "prefix=${secret:ref}"]),
                ]),
            ]),
            secrets: ["ref": "fixture\"\\must-stay-private"]
        )
        let args = (dryRun ? ["--dry-run"] : []) + ["-g", "alpha", "claude"]
        let run = try runAm(args, in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("command line"))
        #expect(!run.stderr.contains("must-stay-private"))
        #expect(run.stdout.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.stateFile))
    }

    @Test("A secret with JSON metacharacters stays masked in an environment preview")
    func masksEnvironmentPreview() throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [
                Gateway(id: "alpha", label: nil, agents: [
                    "codex": AgentConfig(env: ["AGENTMUX_CODEX_KEY": "${secret:ref}"]),
                ]),
            ]),
            secrets: ["ref": "fixture\"\\must-stay-private-suffix"]
        )
        let run = try runAm(["--dry-run", "-g", "alpha", "codex"], in: paths.root)
        #expect(run.status == 0)
        #expect(run.stdout.contains("(secret:ref)"))
        #expect(!run.stdout.contains("must-stay-private"))
        #expect(run.stderr.isEmpty)
    }

    @Test("Preview and execution use the same agent configuration and argument order", arguments: Agent.allCases)
    func previewMatchesLaunch(agent: Agent) throws {
        let key = "fixture-1234567890-value"
        let settings: [String: String]? = switch agent {
        case .claude:
            [
                "ANTHROPIC_BASE_URL": "https://api.example.com",
                "ANTHROPIC_AUTH_TOKEN": "${secret:ref}",
            ]
        case .codex:
            nil
        case .agy:
            ["modelProvider": "gemini"]
        }
        let injectedArguments = ["--model", "fixture-model"]
        let config = AgentConfig(settings: settings, args: injectedArguments, env: ["AGENTMUX_FAKE_KEY": "${secret:ref}"])
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: [agent.id: config]),
        ]), secrets: ["ref": key])
        LaunchStateStore.remember(gateway: "previous", for: agent, in: paths.stateFile)
        let stateFile = URL(fileURLWithPath: paths.stateFile)
        let previousState = try Data(contentsOf: stateFile)
        let passthrough = agent == .codex ? ["resume", "abc"] : ["--resume", "abc"]
        let prefix = ["-g", "alpha"]

        let preview = try runAm(prefix + ["--dry-run", agent.id] + passthrough, in: paths.root)
        #expect(preview.status == 0)
        #expect(preview.stdout.contains("AGENTMUX_FAKE_KEY = \(SecretResolver.mask(value: key)) (secret:ref)"))
        #expect(!preview.stdout.contains(key))
        #expect(preview.stdout.contains("Nothing was started."))
        #expect(try Data(contentsOf: stateFile) == previousState)

        let launch = try runAm(prefix + [agent.id] + passthrough, in: paths.root)
        #expect(launch.status == 0)
        let report = try #require(JSONSerialization.jsonObject(with: Data(launch.stdout.utf8)) as? [String: Any])
        let argv = try #require(report["argv"] as? [String])
        #expect((report["env"] as? [String: String])?["AGENTMUX_FAKE_KEY"] == key)
        switch agent {
        case .claude:
            #expect(argv.first == "--settings")
            #expect(Array(argv.dropFirst(2)) == injectedArguments + passthrough)
            #expect((report["settings"] as? [String: Any])?["apiKeyHelper"] != nil)
            #expect(preview.stdout.contains("apiKeyHelper"))
            #expect(preview.stdout.contains("\(fakeAgentPath) --settings <the JSON above> \(argv.dropFirst(2).joined(separator: " "))"))
        case .agy:
            #expect(argv.first == "--settings")
            #expect(Array(argv.dropFirst(2)) == injectedArguments + passthrough)
            #expect((report["settings"] as? [String: String])?["modelProvider"] == "gemini")
            #expect(preview.stdout.contains("modelProvider"))
            #expect(preview.stdout.contains("\(fakeAgentPath) --settings <the JSON above> \(argv.dropFirst(2).joined(separator: " "))"))
        case .codex:
            #expect(argv == injectedArguments + passthrough)
            #expect(preview.stdout.contains("\(fakeAgentPath) \(argv.joined(separator: " "))"))
        }
        #expect(LaunchStateStore.load(paths.stateFile).lastGateway?[agent.id] == "alpha")
    }

    @Test("User-supplied settings flags remain in their original position, even without a following value",
          arguments: Agent.allCases, ["settings.json", nil] as [String?])
    func previewKeepsUserSettings(agent: Agent, value: String?) throws {
        let injected = ["--model", "fixture-model"]
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: [agent.id: AgentConfig(args: injected)]),
        ]))
        let passthrough = ["--verbose", "--settings"] + (value.map { [$0] } ?? [])
        let preview = try runAm(["--dry-run", "-g", "alpha", agent.id] + passthrough, in: paths.root)
        #expect(preview.status == 0)
        #expect(preview.stdout.contains("\(fakeAgentPath) \((injected + passthrough).joined(separator: " "))"))
        #expect(!preview.stdout.contains("passed inline"))
        #expect(!preview.stdout.contains("<the JSON above>"))
    }

    @Test("A manually configured settings file stays in the command line")
    func previewKeepsConfiguredSettingsFile() throws {
        let injected = ["--model", "fixture-model", "--settings", "settings.json"]
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: ["claude": AgentConfig(args: injected)]),
        ]))
        let preview = try runAm(["--dry-run", "-g", "alpha", "claude", "--resume", "abc"], in: paths.root)
        #expect(preview.status == 0)
        #expect(preview.stdout.contains("\(fakeAgentPath) \(injected.joined(separator: " ")) --resume abc"))
        #expect(!preview.stdout.contains("passed inline"))
    }

    @Test("Only the generated Claude settings are shown separately when the user also passes a settings flag")
    func previewDistinguishesGeneratedSettings() throws {
        let paths = try projectFixture()
        let preview = try runAm(["--dry-run", "-g", "alpha", "claude", "--resume", "abc", "--settings", "local.json"], in: paths.root)
        #expect(preview.status == 0)
        #expect(preview.stdout.contains("--settings (passed inline; no file is written):"))
        #expect(preview.stdout.contains("apiKeyHelper"))
        #expect(preview.stdout.contains("\(fakeAgentPath) --settings <the JSON above> --resume abc --settings local.json"))
    }

    @Test("Preview shows argument boundaries for spaces, quotes and empty arguments")
    func previewQuotesArguments() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: [
                "codex": AgentConfig(args: ["-c", "model_provider=\"third-party\""]),
            ]),
        ]))
        let preview = try runAm(["--dry-run", "-g", "alpha", "codex", "exec", "two words", "", "it's here"], in: paths.root)
        #expect(preview.status == 0)
        #expect(preview.stdout.contains("\(fakeAgentPath) -c 'model_provider=\"third-party\"' exec 'two words' '' 'it'\\''s here'"))
    }

    @Test("A resolved secret in a user-supplied argument refuses both preview and launch", arguments: [true, false])
    func rejectsSecretInPassthrough(dryRun: Bool) throws {
        let key = "fixture-pass-through-secret"
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: [
                "codex": AgentConfig(env: ["AGENTMUX_CODEX_KEY": "${secret:ref}"]),
            ]),
        ]), secrets: ["ref": key])
        let args = (dryRun ? ["--dry-run"] : []) + ["-g", "alpha", "codex", "exec", key]
        let run = try runAm(args, in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("key on the command line"))
        #expect(!run.stderr.contains(key))
        #expect(run.stdout.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.stateFile))
    }

    @Test("A Claude apiKeyHelper secret in passthrough arguments refuses both preview and launch", arguments: [true, false])
    func rejectsClaudeHelperSecretInPassthrough(dryRun: Bool) throws {
        let key = "fixture-claude-helper-secret"
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: [
                "claude": AgentConfig(settings: [
                    "ANTHROPIC_BASE_URL": "https://api.example.com",
                    "ANTHROPIC_AUTH_TOKEN": "${secret:ref}",
                ]),
            ]),
        ]), secrets: ["ref": key])
        let args = (dryRun ? ["--dry-run"] : []) + ["-g", "alpha", "claude", "-p", key]
        let run = try runAm(args, in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("key on the command line"))
        #expect(!run.stderr.contains(key))
        #expect(run.stdout.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.stateFile))
    }

    @Test("Last time's eligible gateway is preselected, with a fallback for stale choices",
          arguments: ["beta", "openai", "missing"])
    func lastChoiceIsPreselected(last: String) throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: ["claude": AgentConfig(settings: [:])]),
            officialGateway(.codex),
            Gateway(id: "beta", label: nil, agents: ["claude": AgentConfig(settings: [:])]),
        ]))
        LaunchStateStore.remember(gateway: last, for: .claude, in: paths.stateFile)

        let session = try TerminalSession(["--dry-run", "claude"], in: paths.root)
        try session.wait(for: "Choose a gateway")
        session.send("\r")
        #expect(try session.waitUntilExit() == 0)
        #expect(session.plain.contains(last == "beta" ? "· beta" : "· alpha"))
        #expect(!session.plain.contains("openai"))
    }
}
