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

    @Test("Last time's gateway is preselected")
    func lastChoiceIsPreselected() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [
            Gateway(id: "alpha", label: nil, agents: ["claude": AgentConfig(settings: [:])]),
            Gateway(id: "beta", label: nil, agents: ["claude": AgentConfig(settings: [:])]),
        ]))
        LaunchState.remember(gateway: "beta", for: .claude, in: paths.stateFile)

        let session = try TerminalSession(["--dry-run", "claude"], in: paths.root)
        try session.wait(for: "Choose a gateway")
        session.send("\r")
        #expect(try session.waitUntilExit() == 0)
        #expect(session.plain.contains("· beta"))
    }
}
