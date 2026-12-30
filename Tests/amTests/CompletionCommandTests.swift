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

    @Test("Generated zsh function completes subcommands, agents, options, and stops after the agent")
    func evaluatesZshCompletionStates() throws {
        let completion = try runAm(["completion", "zsh"], in: try scratchDirectory())
        #expect(completion.status == 0)

        func simulate(words: [String], current: Int) throws -> String {
            let quotedWords = words.map { ShellCommand.quote($0) }.joined(separator: " ")
            let harness = """
            compdef() { :; }
            _describe() {
              local arr_name="$argv[-1]"
              print -r -- "DESCRIBE:$arr_name:${(P)arr_name}"
            }
            _message() { print -r -- "MESSAGE:$1"; }
            _default() { print -r -- "DEFAULT"; }
            eval \(ShellCommand.quote(completion.stdout))
            words=(\(quotedWords))
            CURRENT=\(current)
            _am
            """
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-fc", harness]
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

        // `am key <Tab>`: `set`.
        let keySub = try simulate(words: ["am", "key", ""], current: 3)
        #expect(keySub.contains("set:Update a stored API key"))

        // `am -g <Tab>`: gateway id prompt.
        let gatewayVal = try simulate(words: ["am", "-g", ""], current: 3)
        #expect(gatewayVal.contains("MESSAGE:gateway id"))

        // `am -g claude <Tab>`: `-g` consumed `claude`, so agent is still next.
        let afterGatewayNamedClaude = try simulate(words: ["am", "-g", "claude", ""], current: 4)
        #expect(afterGatewayNamedClaude.contains("DESCRIBE:agents:"))
        #expect(!afterGatewayNamedClaude.contains("DEFAULT"))

        // `am claude <Tab>`: passthrough to default completion.
        let passthrough = try simulate(words: ["am", "claude", ""], current: 3)
        #expect(passthrough.trimmingCharacters(in: .whitespacesAndNewlines) == "DEFAULT")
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
