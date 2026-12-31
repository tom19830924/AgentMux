import Foundation
import Testing

@testable import am

@Suite("am completion")
struct CompletionCommandTests {
    private func checkZshSyntax(_ script: String) throws -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-n"]
        let input = Pipe()
        let err = Pipe()
        process.standardInput = input
        process.standardError = err
        try process.run()
        input.fileHandleForWriting.write(Data(script.utf8))
        try input.fileHandleForWriting.close()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: errData, as: UTF8.self))
    }

    @Test("am completion zsh outputs a valid zsh completion script even outside a project")
    func printsValidZshCompletionScript() throws {
        let run = try runAm(["completion", "zsh"], in: try scratchDirectory())
        #expect(run.status == 0)
        #expect(run.stdout.hasPrefix("#compdef am\n"))
        #expect(run.stdout.contains("_am()"))
        #expect(run.stdout.contains("compdef _am am"))

        let syntax = try checkZshSyntax(run.stdout)
        #expect(syntax.status == 0, Comment(rawValue: syntax.stderr))
    }

    @Test("am completion zsh includes every advertised command and supported agent")
    func includesEveryAdvertisedCommandAndAgent() throws {
        let root = try scratchDirectory()
        let help = try runAm(["--help"], in: root).stdout
        let completion = try runAm(["completion", "zsh"], in: root)
        #expect(completion.status == 0)

        let advertised = help
            .components(separatedBy: "\n")
            .drop { $0.trimmingCharacters(in: .whitespaces) != "Usage:" }
            .dropFirst()
            .prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .compactMap { line -> String? in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("am ") else { return nil }
                let name = trimmed.dropFirst(3).prefix { !$0.isWhitespace }
                return name.hasPrefix("-") || name.hasPrefix("[") ? nil : String(name)
            }
        #expect(!advertised.isEmpty)

        for command in advertised {
            #expect(
                completion.stdout.contains("'\(command):"),
                "completion script is missing command \(command)"
            )
        }

        for agent in Agent.allCases {
            #expect(
                completion.stdout.contains("'\(agent.id):"),
                "completion script is missing agent \(agent.id)"
            )
        }
    }

    @Test("Invoking the binary as am-dev generates completion targeting am-dev")
    func adaptsCommandNameToExecutableBasename() throws {
        let dir = try scratchDirectory()
        let devBinary = URL(fileURLWithPath: dir).appendingPathComponent("am-dev")
        try FileManager.default.createSymbolicLink(
            atPath: devBinary.path,
            withDestinationPath: amBinary.path
        )

        let process = Process()
        process.executableURL = devBinary
        process.arguments = ["completion", "zsh"]
        process.currentDirectoryURL = URL(fileURLWithPath: dir)
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let script = String(decoding: outData, as: UTF8.self)
        #expect(process.terminationStatus == 0)
        #expect(script.hasPrefix("#compdef am-dev\n"))
        #expect(script.contains("_am-dev()"))
        #expect(script.contains("compdef _am-dev am-dev"))

        let syntax = try checkZshSyntax(script)
        #expect(syntax.status == 0, Comment(rawValue: syntax.stderr))
    }

    private func officialGateway(for agent: Agent) throws -> Gateway {
        let connection = GatewayConnection(baseURL: nil, secretName: nil)
        var gateway = Gateway(id: agent.officialId, label: nil, agents: [:], sharedConnection: connection)
        try gateway.setConnection(connection, for: agent)
        return gateway
    }

    private func makeProjectWithGateways(
        _ gateways: [Gateway],
        secrets: [String: String]? = nil
    ) throws -> ProjectPaths {
        let root = try scratchDirectory()
        let paths = ProjectPaths(root: root)
        try FileManager.default.createDirectory(
            atPath: paths.directory, withIntermediateDirectories: true
        )
        try GatewayStore.save(GatewayFile(gateways: gateways), to: paths.configFile)
        _ = try GatewayStore.load(paths.configFile)
        if let secrets {
            try SecretStore.save(secrets, to: paths.secretsFile)
        }
        return paths
    }

    private func simulateZshCompletion(
        script: String,
        functionName: String = "_am",
        words: [String],
        current: Int,
        in directory: String
    ) throws -> String {
        let quotedWords = words.map { ShellCommand.quote($0) }.joined(separator: " ")
        let harness = """
        compdef() { :; }
        compset() { print -r -- "COMPSET:$*"; }
        _describe() {
          local arr_name="$argv[-1]"
          print -r -- "DESCRIBE:$arr_name:${(j:|:)${(P)arr_name}}"
        }
        _message() { print -r -- "MESSAGE:$1"; }
        _default() { print -r -- "DEFAULT"; }
        eval \(ShellCommand.quote(script))
        words=(\(quotedWords))
        CURRENT=\(current)
        \(functionName)
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-fc", harness]
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, Comment(rawValue: String(decoding: errData, as: UTF8.self)))
        return String(decoding: outData, as: UTF8.self)
    }

    @Test("Generated zsh function completes subcommands, agents, options, and stops after the agent")
    func evaluatesZshCompletionStates() throws {
        let emptyDir = try scratchDirectory()
        let completion = try runAm(["completion", "zsh"], in: emptyDir)
        #expect(completion.status == 0)

        func simulate(words: [String], current: Int) throws -> String {
            try simulateZshCompletion(
                script: completion.stdout,
                words: words,
                current: current,
                in: emptyDir
            )
        }

        // First argument: subcommands and agents.
        let top = try simulate(words: ["am", ""], current: 2)
        #expect(top.contains("DESCRIBE:subcommands:"))
        #expect(top.contains("DESCRIBE:agents:"))

        // First argument starting with `-`: options.
        let topFlag = try simulate(words: ["am", "-"], current: 2)
        #expect(topFlag.contains("DESCRIBE:run_options:"))
        #expect(topFlag.contains("DESCRIBE:top_options:"))

        // `am statusline <Tab>` and `am global-rules <Tab>`: agents only.
        let statusline = try simulate(words: ["am", "statusline", ""], current: 3)
        #expect(statusline.contains("DESCRIBE:agents:"))
        #expect(!statusline.contains("DESCRIBE:subcommands:"))

        let globalRules = try simulate(words: ["am", "global-rules", ""], current: 3)
        #expect(globalRules.contains("DESCRIBE:agents:"))
        #expect(!globalRules.contains("DESCRIBE:subcommands:"))

        // `am key <Tab>`: `ls`, `set`, `rm`.
        let keySub = try simulate(words: ["am", "key", ""], current: 3)
        #expect(keySub.contains("ls:"))
        #expect(keySub.contains("set:Update a stored API key"))
        #expect(keySub.contains("rm:"))

        // `am -g <Tab>` outside a project: falls back to gateway id prompt.
        let gatewayVal = try simulate(words: [amBinary.path, "-g", ""], current: 3)
        #expect(gatewayVal.contains("MESSAGE:gateway id"))

        // `am -g claude <Tab>`: `-g` consumed `claude`, so agent is still next.
        let afterGatewayNamedClaude = try simulate(words: ["am", "-g", "claude", ""], current: 4)
        #expect(afterGatewayNamedClaude.contains("DESCRIBE:agents:"))
        #expect(!afterGatewayNamedClaude.contains("DEFAULT"))

        // `am claude <Tab>` and `am claude --gateway=<Tab>`: passthrough to default completion.
        let passthrough = try simulate(words: ["am", "claude", ""], current: 3)
        #expect(passthrough.trimmingCharacters(in: .whitespacesAndNewlines) == "DEFAULT")

        let passthroughGatewayFlag = try simulate(words: [amBinary.path, "claude", "--gateway="], current: 3)
        #expect(passthroughGatewayFlag.trimmingCharacters(in: .whitespacesAndNewlines) == "DEFAULT")
    }

    @Test("am completion gateways lists project gateway IDs from root or subdirectory without touching secrets.json")
    func completionGatewaysListsProjectGatewaysWithoutSecrets() throws {
        let paths = try makeProjectWithGateways(
            [
                Gateway(
                    id: "my-gateway",
                    label: nil,
                    agents: [
                        "claude": AgentConfig(settings: [
                            "ANTHROPIC_BASE_URL": "https://api.example.com",
                            "ANTHROPIC_AUTH_TOKEN": "${secret:my_key}",
                        ]),
                        "codex": AgentConfig(
                            args: ["-c", "model_provider=\"agentmux\""],
                            env: ["AGENTMUX_KEY": "${secret:my_key}"]
                        ),
                    ]
                ),
                Gateway(
                    id: "work",
                    label: "Work\tProxy\nPrimary",
                    agents: [
                        "agy": AgentConfig(env: [
                            "AGY_LLM_GATEWAY_URL": "https://work.example.com",
                            "AGY_LLM_GATEWAY_API_KEY": "${secret:work_key}",
                        ])
                    ]
                ),
                try officialGateway(for: .claude),
            ],
            secrets: ["my_key": "sk-never-read-me", "work_key": "sk-also-secret"]
        )

        // Make secrets.json unreadable to prove completion never opens it.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: paths.secretsFile)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.secretsFile) }

        let nested = (paths.root as NSString).appendingPathComponent("src/nested")
        try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)

        for dir in [paths.root, nested] {
            let run = try runAm(["completion", "gateways"], in: dir)
            #expect(run.status == 0)
            #expect(run.stderr.isEmpty)
            #expect(!run.stdout.contains("sk-never-read-me"))
            #expect(!run.stdout.contains("sk-also-secret"))

            let lines = run.stdout.split(separator: "\n").map(String.init)
            #expect(lines == [
                "my-gateway\tclaude, codex",
                "work\tWork Proxy Primary (agy)",
                "anthropic\tclaude",
            ])
        }
    }

    @Test("am completion gateways stays silent outside a project or when gateways.json is empty or invalid")
    func completionGatewaysFailsSilently() throws {
        let outside = try scratchDirectory()
        let outsideRun = try runAm(["completion", "gateways"], in: outside)
        #expect(outsideRun.status == 0)
        #expect(outsideRun.stdout.isEmpty)
        #expect(outsideRun.stderr.isEmpty)

        let emptyPaths = try makeProjectWithGateways([])
        let emptyRun = try runAm(["completion", "gateways"], in: emptyPaths.root)
        #expect(emptyRun.status == 0)
        #expect(emptyRun.stdout.isEmpty)
        #expect(emptyRun.stderr.isEmpty)

        let brokenRoot = try scratchDirectory()
        let brokenPaths = ProjectPaths(root: brokenRoot)
        try FileManager.default.createDirectory(atPath: brokenPaths.directory, withIntermediateDirectories: true)
        try Data("{ invalid json".utf8).write(to: URL(fileURLWithPath: brokenPaths.configFile))
        let brokenRun = try runAm(["completion", "gateways"], in: brokenRoot)
        #expect(brokenRun.status == 0)
        #expect(brokenRun.stdout.isEmpty)
        #expect(brokenRun.stderr.isEmpty)
    }

    @Test("Generated zsh function dynamically completes gateway IDs for -g, --gateway, and --gateway=")
    func completesProjectGatewaysDynamicallyInZsh() throws {
        let paths = try makeProjectWithGateways([
            Gateway(
                id: "my-gateway",
                label: nil,
                agents: [
                    "claude": AgentConfig(settings: [
                        "ANTHROPIC_BASE_URL": "https://api.example.com",
                        "ANTHROPIC_AUTH_TOKEN": "${secret:my_key}",
                    ]),
                    "codex": AgentConfig(
                        args: ["-c", "model_provider=\"agentmux\""],
                        env: ["AGENTMUX_KEY": "${secret:my_key}"]
                    ),
                ]
            ),
            Gateway(
                id: "team:prod",
                label: nil,
                agents: ["claude": AgentConfig(settings: ["ANTHROPIC_BASE_URL": "https://prod.example.com"])]
            ),
            try officialGateway(for: .claude),
        ])
        let completion = try runAm(["completion", "zsh"], in: paths.root)
        #expect(completion.status == 0)

        let shortFlag = try simulateZshCompletion(
            script: completion.stdout,
            words: [amBinary.path, "-g", ""],
            current: 3,
            in: paths.root
        )
        #expect(shortFlag.contains("DESCRIBE:gateways:"))
        #expect(shortFlag.contains("my-gateway:claude, codex"))
        #expect(shortFlag.contains(#"team\:prod:claude"#))
        #expect(shortFlag.contains("anthropic:claude"))
        #expect(!shortFlag.contains("MESSAGE:gateway id"))

        let longFlag = try simulateZshCompletion(
            script: completion.stdout,
            words: [amBinary.path, "--gateway", ""],
            current: 3,
            in: paths.root
        )
        #expect(longFlag.contains("DESCRIBE:gateways:"))
        #expect(longFlag.contains("my-gateway:claude, codex"))

        let equalsAtSecondWord = try simulateZshCompletion(
            script: completion.stdout,
            words: [amBinary.path, "--gateway="],
            current: 2,
            in: paths.root
        )
        #expect(equalsAtSecondWord.contains("COMPSET:-P --gateway="))
        #expect(equalsAtSecondWord.contains("DESCRIBE:gateways:"))
        #expect(equalsAtSecondWord.contains("my-gateway:claude, codex"))

        let equalsAfterDryRun = try simulateZshCompletion(
            script: completion.stdout,
            words: [amBinary.path, "--dry-run", "--gateway=an"],
            current: 3,
            in: paths.root
        )
        #expect(equalsAfterDryRun.contains("COMPSET:-P --gateway="))
        #expect(equalsAfterDryRun.contains("DESCRIBE:gateways:"))
        #expect(equalsAfterDryRun.contains("anthropic:claude"))

        let afterEqualsCompletesAgent = try simulateZshCompletion(
            script: completion.stdout,
            words: [amBinary.path, "--gateway=anthropic", ""],
            current: 3,
            in: paths.root
        )
        #expect(afterEqualsCompletesAgent.contains("DESCRIBE:agents:"))
        #expect(!afterEqualsCompletesAgent.contains("DESCRIBE:gateways:"))
    }

    @Test("Generated am-dev zsh function dynamically completes gateways using am-dev")
    func completesGatewaysUsingAliasedBinary() throws {
        let paths = try makeProjectWithGateways([
            try officialGateway(for: .codex),
        ])
        let devBinary = URL(fileURLWithPath: paths.root).appendingPathComponent("am-dev")
        try FileManager.default.createSymbolicLink(
            atPath: devBinary.path,
            withDestinationPath: amBinary.path
        )

        let process = Process()
        process.executableURL = devBinary
        process.arguments = ["completion", "zsh"]
        process.currentDirectoryURL = URL(fileURLWithPath: paths.root)
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let script = String(decoding: outData, as: UTF8.self)
        #expect(process.terminationStatus == 0)

        let result = try simulateZshCompletion(
            script: script,
            functionName: "_am-dev",
            words: [devBinary.path, "-g", ""],
            current: 3,
            in: paths.root
        )
        #expect(result.contains("DESCRIBE:gateways:"))
        #expect(result.contains("openai:codex"))
    }

    @Test("am completion validates shell arguments")
    func validatesArguments() throws {
        let root = try scratchDirectory()

        let missing = try runAm(["completion"], in: root)
        #expect(missing.status != 0)
        #expect(missing.stderr.contains("Usage: am completion zsh"))

        let extra = try runAm(["completion", "zsh", "extra"], in: root)
        #expect(extra.status != 0)
        #expect(extra.stderr.contains("Usage: am completion zsh"))

        let unsupported = try runAm(["completion", "bash"], in: root)
        #expect(unsupported.status != 0)
        #expect(unsupported.stderr.contains("Unsupported shell"))
        #expect(unsupported.stderr.contains("zsh"))
    }

    @Test("am completion is not advertised in --help or completions, and still works")
    func completionIsUnlistedButWorks() throws {
        let root = try scratchDirectory()
        let help = try runAm(["--help"], in: root)
        #expect(help.status == 0)
        #expect(!help.stdout.contains("am completion"))

        let completion = try runAm(["completion", "zsh"], in: root)
        #expect(completion.status == 0)
        #expect(!completion.stdout.contains("'completion:"))
    }
}
