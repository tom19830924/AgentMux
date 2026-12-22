import Foundation
import Testing

@testable import am

/// `am extension` writes two keys into `.claude/settings.local.json`, which is a
/// file `am` does not own: Claude Code keeps approvals and permission rules
/// there, and the user keeps their own variables and their own layout. So
/// every test here is really the same test — did anything else change?
@Suite("am extension", .serialized)
struct ExtensionCommandTests {
    private func project(
        secrets: [String: String] = ["linkai_key": "sk-one", "mixroute_key": "sk-two"]
    ) throws -> ProjectPaths {
        try projectFixture(
            gateways: GatewayFile(gateways: [
                Gateway(id: "linkai", label: nil, agents: [
                    "claude": AgentConfig(settings: [
                        "ANTHROPIC_BASE_URL": "https://api.linkai.chat",
                        "ANTHROPIC_AUTH_TOKEN": "${secret:linkai_key}",
                    ]),
                ]),
                Gateway(id: "mixroute", label: nil, agents: [
                    "claude": AgentConfig(settings: [
                        "ANTHROPIC_BASE_URL": "https://api.mixroute.ai",
                        "ANTHROPIC_AUTH_TOKEN": "${secret:mixroute_key}",
                    ]),
                ]),
                officialGateway(.claude),
            ]),
            secrets: secrets
        )
    }

    private func write(_ text: String, to paths: ProjectPaths) throws {
        try FileManager.default.createDirectory(
            atPath: (paths.claudeSettingsFile as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try text.write(toFile: paths.claudeSettingsFile, atomically: true, encoding: .utf8)
    }

    private func read(_ paths: ProjectPaths) throws -> String {
        try String(contentsOfFile: paths.claudeSettingsFile, encoding: .utf8)
    }

    private func parsed(_ paths: ProjectPaths) throws -> [String: Any] {
        let data = Data(try read(paths).utf8)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    // MARK: Writing it the first time

    @Test("The extension prefers a matching editor URL and otherwise remembers the last Claude gateway",
          arguments: ["https://first.example.com", "https://unknown.example.com", "", nil] as [String?])
    func preselectsGateway(currentURL: String?) throws {
        let first = try connectedGateway(id: "first", baseURL: "https://first.example.com", agents: [.claude], label: "First gateway")
        let last = try connectedGateway(id: "last", baseURL: "https://last.example.com", agents: [.claude, .codex], label: "Last gateway")
        let paths = try projectFixture(gateways: GatewayFile(gateways: [first, officialGateway(.codex), last, officialGateway(.claude)]))
        LaunchState.remember(gateway: "last", for: .claude, in: paths.stateFile)
        if let currentURL {
            try write("{\"env\":{\"ANTHROPIC_BASE_URL\":\"\(currentURL)\"}}", to: paths)
        }

        let ui = ScriptedPrompter([])
        #expect(throws: AgentMuxError.self) { try extensionCommand(paths: paths, prompter: ui) }
        let choices = try #require(ui.offered["Which gateway?"] as? [Choice<String>])
        #expect(choices.map(\.value) == ["first", "last", "anthropic"])
        #expect(choices.map(\.label) == ["First gateway", "Last gateway", "anthropic"])
        #expect(choices.map(\.hint) == ["https://first.example.com", "https://last.example.com", "Claude Code's own login"])
        let expected = switch currentURL {
        case "https://first.example.com": "first"
        case "": "anthropic"
        default: "last"
        }
        #expect(ui.initialSelections["Which gateway?"] as? String == expected)
    }

    @Test("With no file, it writes one holding just the two keys")
    func createsTheFile() throws {
        let paths = try project()
        #expect(try extensionCommand(
            paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"])
        ) == 0)

        let object = try parsed(paths)
        #expect(object["apiKeyHelper"] as? String == "am secret get linkai_key")
        #expect((object["env"] as? [String: Any])?["ANTHROPIC_BASE_URL"] as? String
            == "https://api.linkai.chat")
        #expect(object.count == 2)
    }

    /// An absolute path would name this project inside a file that is supposed
    /// to survive being copied into the next one.
    @Test("The helper it writes carries no path")
    func theHelperIsRelative() throws {
        let paths = try project()
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))

        let helper = try #require(parsed(paths)["apiKeyHelper"] as? String)
        #expect(helper == "am secret get linkai_key")
        #expect(!helper.contains("/"))
    }

    @Test("A quoted key name remains one helper argument and the helper can be cleared later")
    func quotedKeyName() throws {
        let name = "team's key"
        let keyed = try connectedGateway(id: "keyed", baseURL: "https://example.com", secretName: name, agents: [.claude])
        let keyless = try connectedGateway(id: "local", baseURL: "https://local.example.com", agents: [.claude])
        let paths = try projectFixture(gateways: GatewayFile(gateways: [keyed, keyless]), secrets: [name: "fixture-value"])

        #expect(try extensionCommand(paths: paths, prompter: ScriptedPrompter(["keyed", name])) == 0)
        let helper = try #require(parsed(paths)["apiKeyHelper"] as? String)
        try #require(helper == "am secret get 'team'\\''s key'")
        #expect(isAgentMuxExtensionHelper(helper))
        #expect(!(try read(paths)).contains("fixture-value"))

        // Run the exact relative helper against the built binary and the fake key.
        let bin = URL(fileURLWithPath: paths.root).appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("am"), withDestinationURL: amBinary)
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", helper]
        shell.currentDirectoryURL = URL(fileURLWithPath: paths.root)
        shell.environment = ["PATH": bin.path + ":/usr/bin:/bin"]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        let fetched = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        shell.waitUntilExit()
        #expect(shell.terminationStatus == 0)
        #expect(fetched == "fixture-value")

        let original = try read(paths)
        let preview = try runAm(["--dry-run", "-g", "local", "claude"], in: paths.root)
        #expect(preview.status == 0)
        #expect(preview.stdout.contains("\"apiKeyHelper\" : \"\""))
        #expect(try read(paths) == original)

        #expect(try extensionCommand(paths: paths, prompter: ScriptedPrompter(["local"])) == 0)
        #expect(try parsed(paths)["apiKeyHelper"] as? String == "")
    }

    /// The file is read by an editor, shown in screenshots, and read over
    /// shoulders. It names a key; it never holds one.
    @Test("The key's value never reaches the file")
    func theKeyItselfStaysOut() throws {
        let paths = try project()
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))
        #expect(!(try read(paths)).contains("sk-one"))
    }

    // MARK: Leaving the rest of the file alone

    @Test("Settings created or changed while the menu is open survive",
          arguments: [true, false])
    func preservesConcurrentSettings(existing: Bool) throws {
        let paths = try project()
        if existing { try write("{}", to: paths) }
        let updated = #"{"permissions":{"allow":["new approval"]}}"#
        let ui = ScriptedPrompter(["anthropic"])
        ui.beforeLastAnswer = { try self.write(updated, to: paths) }
        let error = #expect(throws: AgentMuxError.self) {
            try extensionCommand(paths: paths, prompter: ui)
        }
        #expect(error?.message.contains("changed") == true)
        #expect(try read(paths) == updated)
    }

    @Test("An unreadable file is never replaced, even when its directory is writable")
    func refusesUnreadableSettings() throws {
        let paths = try project()
        let original = #"{"permissions":{"allow":["test"]}}"#
        try write(original, to: paths)
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: paths.claudeSettingsFile)
        let ui = ScriptedPrompter(["anthropic"])
        let error = #expect(throws: AgentMuxError.self) {
            try extensionCommand(paths: paths, prompter: ui)
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.claudeSettingsFile)
        #expect(error?.message.contains("settings.local.json") == true)
        #expect(ui.asked.isEmpty)
        #expect(try read(paths) == original)
    }

    @Test("Everything Claude Code put there survives")
    func otherKeysSurvive() throws {
        let paths = try project()
        try write("""
        {
          "enabledMcpjsonServers": [
            "github"
          ],
          "permissions": {
            "allow": [
              "Bash(swift build)"
            ]
          },
          "statusLine": {
            "type": "command",
            "command": "printf custom"
          },
          "env": {
            "ANTHROPIC_MODEL": "claude-opus-5"
          }
        }

        """, to: paths)
        let before = try read(paths)

        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["mixroute", "mixroute_key"]))
        let after = try read(paths)
        let object = try parsed(paths)

        #expect(object["enabledMcpjsonServers"] as? [String] == ["github"])
        #expect(((object["permissions"] as? [String: Any])?["allow"] as? [String])
            == ["Bash(swift build)"])
        #expect(object["statusLine"] as? [String: String] == ["type": "command", "command": "printf custom"])
        #expect((object["env"] as? [String: Any])?["ANTHROPIC_MODEL"] as? String
            == "claude-opus-5")

        // Every line that is not ours comes through spelled the same, in order.
        let ours = { (line: String) in
            line.contains("apiKeyHelper") || line.contains("ANTHROPIC_BASE_URL")
        }
        var remaining = after.components(separatedBy: "\n")[...]
        for line in before.components(separatedBy: "\n") where !ours(line) {
            let at = remaining.firstIndex { $0 == line || $0 == line + "," }
            #expect(at != nil, "a line was reformatted: \(line)")
            if let at { remaining = remaining[(at + 1)...] }
        }
        #expect(after.hasSuffix("\n"), "the trailing newline was not kept")
    }

    @Test("Indentation is whatever the file already used")
    func indentationIsKept() throws {
        let paths = try project()
        try write("{\n\t\"enabledMcpjsonServers\": [\n\t\t\"github\"\n\t]\n}\n", to: paths)

        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))
        let after = try read(paths)
        #expect(after.contains("\n\t\"apiKeyHelper\""), Comment(rawValue: after))
        #expect(!after.contains("\n  \"apiKeyHelper\""), Comment(rawValue: after))
    }

    @Test("Running it again replaces the two values and adds nothing")
    func secondRunReplaces() throws {
        let paths = try project()
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["mixroute", "mixroute_key"]))

        let text = try read(paths)
        #expect(text.components(separatedBy: "apiKeyHelper").count - 1 == 1)
        #expect(text.components(separatedBy: "ANTHROPIC_BASE_URL").count - 1 == 1)

        let object = try parsed(paths)
        #expect(object["apiKeyHelper"] as? String == "am secret get mixroute_key")
        #expect((object["env"] as? [String: Any])?["ANTHROPIC_BASE_URL"] as? String
            == "https://api.mixroute.ai")
    }

    // MARK: Refusing rather than overwriting

    @Test("A file that is not valid JSON is left exactly as it was")
    func refusesBrokenJSON() throws {
        let paths = try project()
        let broken = "{ this is not json\n"
        try write(broken, to: paths)

        #expect(throws: AgentMuxError.self) {
            try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))
        }
        #expect(try read(paths) == broken)
    }

    @Test("An env that is not an object stops it")
    func refusesScalarEnv() throws {
        let paths = try project()
        let odd = #"{"env": "not an object"}"#
        try write(odd, to: paths)

        #expect(throws: AgentMuxError.self) {
            try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))
        }
        #expect(try read(paths) == odd)
    }

    @Test("A JSON array is not a settings file")
    func refusesArray() throws {
        let paths = try project()
        try write("[1, 2]", to: paths)
        #expect(throws: AgentMuxError.self) {
            try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))
        }
        #expect(try read(paths) == "[1, 2]")
    }

    @Test("Without a project it says to run am init")
    func needsAProject() throws {
        let run = try runAm(["extension"], in: try scratchDirectory())
        #expect(run.status != 0)
        #expect(run.stderr.contains("am init"))
    }

    @Test("Without a terminal it asks nothing and writes nothing")
    func needsATerminal() throws {
        let paths = try project()
        let run = try runAm(["extension"], in: paths.root)
        #expect(run.status != 0)
        #expect(!FileManager.default.fileExists(atPath: paths.claudeSettingsFile))
    }

    // MARK: Gateways and keys

    private func projectWithMetadata(token: String?) throws -> ProjectPaths {
        var settings = ["ANTHROPIC_BASE_URL": "https://local.example.com"]
        settings["ANTHROPIC_AUTH_TOKEN"] = token
        return try projectFixture(
            gateways: GatewayFile(gateways: [
                Gateway(id: "local", label: nil, agents: [
                    "claude": AgentConfig(settings: settings, env: ["EXTRA_HEADER": "${secret:metadata}"]),
                ]),
            ]),
            secrets: ["metadata": "fixture", "alternate": "fixture-2", "token": "fixture-3"]
        )
    }

    @Test("Only a whole token reference prompts for a key",
          arguments: [nil, "", "Bearer ${secret:token}"] as [String?])
    func ignoresUnrelatedSecrets(token: String?) throws {
        let paths = try projectWithMetadata(token: token)
        try write(#"{"apiKeyHelper":"my-helper"}"#, to: paths)
        let ui = ScriptedPrompter(["local", "metadata"])

        _ = try extensionCommand(paths: paths, prompter: ui)

        #expect(ui.asked == ["Which gateway?"])
        let settings = try parsed(paths)
        #expect(settings["apiKeyHelper"] as? String == "my-helper")
        #expect((settings["env"] as? [String: String])?["ANTHROPIC_BASE_URL"] == "https://local.example.com")
    }

    @Test("Enter accepts the token as the default key even when another name sorts first")
    func preselectsToken() throws {
        let paths = try projectWithMetadata(token: "${secret:token}")
        let session = try TerminalSession(["extension"], in: paths.root)
        try session.wait(for: "Which gateway?")
        session.send("\r")
        try session.wait(for: "Which key?")
        session.send("\r")
        #expect(try session.waitUntilExit() == 0)
        #expect(try parsed(paths)["apiKeyHelper"] as? String == "am secret get token")
    }

    @Test("A gateway with multiple references still allows a different key")
    func overridesToken() throws {
        let paths = try projectWithMetadata(token: "${secret:token}")
        let ui = ScriptedPrompter(["local", "alternate"])
        _ = try extensionCommand(paths: paths, prompter: ui)
        #expect(try parsed(paths)["apiKeyHelper"] as? String == "am secret get alternate")
    }

    /// "Use Claude Code's own login" has no endpoint. Writing an empty string
    /// is how am says that everywhere else, and it is a replacement rather
    /// than the deletion this command never does.
    @Test("A gateway with no base URL writes an empty one")
    func officialGatewayWritesEmpty() throws {
        let paths = try project()
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["anthropic"]))
        #expect((try parsed(paths)["env"] as? [String: Any])?["ANTHROPIC_BASE_URL"] as? String == "")
    }

    /// Claude Code's own login fetches no key, so there is no key to pick.
    @Test("The official gateway is not asked about a key")
    func officialGatewaySkipsTheKey() throws {
        let paths = try project()
        let prompter = ScriptedPrompter(["anthropic"])
        _ = try extensionCommand(paths: paths, prompter: prompter)

        #expect(prompter.asked == ["Which gateway?"])
        #expect(try parsed(paths)["apiKeyHelper"] as? String == "")
    }

    /// A helper left from an earlier gateway would quietly keep winning over
    /// the sign-in, which is the one way this could mislead. Emptying it is
    /// how Claude Code reads "unset", and it is a replacement — the same one
    /// the base URL gets — rather than the deletion this command never does.
    @Test("Choosing the official gateway empties a helper from an earlier one")
    func officialGatewayEmptiesTheHelper() throws {
        let paths = try project()
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["anthropic"]))

        let object = try parsed(paths)
        #expect(object["apiKeyHelper"] as? String == "")
        #expect((object["env"] as? [String: Any])?["ANTHROPIC_BASE_URL"] as? String == "")
        // Emptied, not removed: the line is still there to be read and edited.
        #expect((try read(paths)).contains("apiKeyHelper"))
    }

    @Test("A keyless third-party gateway clears AgentMux helpers and preserves custom helpers",
          arguments: ["am secret get previous_key", "/opt/my-own-script.sh", "am secret get previous_key && /opt/my-own-script.sh",
                      "am secret get 'team key' && /opt/my-own-script.sh"])
    func keylessThirdPartyKeepsTheHelper(helper: String) throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [
                Gateway(id: "local", label: nil, agents: [
                    "claude": AgentConfig(settings: [
                        "ANTHROPIC_BASE_URL": "http://localhost:8080",
                    ]),
                ]),
            ]),
            secrets: [:]
        )
        try write("{\"apiKeyHelper\": \"\(helper)\"}", to: paths)

        let ui = ScriptedPrompter(["local"])
        #expect(try extensionCommand(paths: paths, prompter: ui) == 0)
        #expect(ui.asked == ["Which gateway?"])
        #expect(try parsed(paths)["apiKeyHelper"] as? String == (helper == "am secret get previous_key" ? "" : helper))
    }

    @Test("The official gateway overrides a lower-priority project helper")
    func officialGatewayOverridesProjectHelper() throws {
        let paths = try project()
        let shared = URL(fileURLWithPath: paths.claudeSettingsFile).deletingLastPathComponent()
            .appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data(#"{"apiKeyHelper":"/opt/my-own-script.sh"}"#.utf8)
        try original.write(to: shared)
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["anthropic"]))
        #expect(try parsed(paths)["apiKeyHelper"] as? String == "")
        #expect(try Data(contentsOf: shared) == original)
    }

    /// One endpoint is often reached with several keys, so the key is asked
    /// for rather than taken from the gateway.
    @Test("The key can differ from the one the gateway references")
    func keyIsChosenSeparately() throws {
        let paths = try project()
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "mixroute_key"]))
        #expect(try parsed(paths)["apiKeyHelper"] as? String == "am secret get mixroute_key")
    }

    @Test("With no keys at all it writes the URL and leaves any helper alone")
    func noKeysLeavesTheHelper() throws {
        // No stored secrets and no gateway referencing one: only then is there
        // nothing to ask about. A name a gateway references still counts, the
        // same way `am add` offers it.
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [
                Gateway(id: "linkai", label: nil, agents: [
                    "claude": AgentConfig(settings: [
                        "ANTHROPIC_BASE_URL": "https://api.linkai.chat",
                    ]),
                ]),
            ]),
            secrets: [:]
        )
        try write(#"{"apiKeyHelper": "something the user wrote"}"#, to: paths)

        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai"]))
        let object = try parsed(paths)
        #expect(object["apiKeyHelper"] as? String == "something the user wrote")
        #expect((object["env"] as? [String: Any])?["ANTHROPIC_BASE_URL"] as? String
            == "https://api.linkai.chat")
    }

    // MARK: What it tells you

    /// Emptying the helper is the one thing here that discards something the
    /// file used to say. Printing the old value is what makes that recoverable,
    /// so it is part of the behaviour, not decoration.
    @Test("Emptying the helper prints what it used to be")
    func emptyingSaysWhatItWas() throws {
        let paths = try project()
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))
        let prompter = ScriptedPrompter(["anthropic"])
        _ = try extensionCommand(paths: paths, prompter: prompter)

        // The old value has to be in the note about emptying, not merely
        // somewhere on screen: the "Currently:" block above prints it too, and
        // that one is gone from view by the time the value is overwritten.
        let note = try #require(
            prompter.notes.first { $0.contains("Emptied") },
            Comment(rawValue: "nothing was said about emptying: \(prompter.notes)")
        )
        #expect(note.contains("am secret get linkai_key"), Comment(rawValue: note))
    }

    @Test("Nothing is said about emptying when nothing was emptied")
    func noNoteWhenNothingChanged() throws {
        let paths = try project()
        let prompter = ScriptedPrompter(["linkai", "linkai_key"])
        _ = try extensionCommand(paths: paths, prompter: prompter)
        #expect(!prompter.notes.joined().contains("Emptied"), Comment(rawValue: prompter.notes.joined()))
    }

    /// The old values are shown before the questions, so the answer is given
    /// knowing what it replaces.
    @Test("The current two values are shown before anything is asked")
    func showsTheCurrentValuesFirst() throws {
        let paths = try project()
        _ = try extensionCommand(paths: paths, prompter: ScriptedPrompter(["linkai", "linkai_key"]))
        let prompter = ScriptedPrompter(["mixroute", "mixroute_key"])
        _ = try extensionCommand(paths: paths, prompter: prompter)

        let said = prompter.notes.joined()
        #expect(said.contains("https://api.linkai.chat"), Comment(rawValue: said))
        #expect(said.contains("am secret get linkai_key"), Comment(rawValue: said))
    }

    @Test("A file that is not there yet has no current values to show")
    func showsNothingForAFreshFile() throws {
        let paths = try project()
        let prompter = ScriptedPrompter(["linkai", "linkai_key"])
        _ = try extensionCommand(paths: paths, prompter: prompter)
        #expect(prompter.notes.isEmpty, Comment(rawValue: prompter.notes.joined()))
    }

    @Test("It asks for the gateway before the key")
    func asksInOrder() throws {
        let paths = try project()
        let prompter = ScriptedPrompter(["linkai", "linkai_key"])
        _ = try extensionCommand(paths: paths, prompter: prompter)
        #expect(prompter.asked == ["Which gateway?", "Which key?"])
    }
}

/// Editing JSON as text is what keeps a file's layout, and it is also how a
/// subtle mistake could drop a member or break a nesting. Before anything
/// reaches disk, the two documents are compared with our own two keys taken
/// out: they have to say the same thing. These tests are that check failing on
/// purpose, because a safety net nobody has ever seen catch anything is not
/// known to work.
@Suite("Refusing to write an edit that changed something else")
struct SettingsWriteVerificationTests {
    private func file() throws -> String {
        (try scratchDirectory() as NSString).appendingPathComponent("settings.local.json")
    }

    @Test("An edit that drops another key is refused")
    func refusesADroppedKey() throws {
        let path = try file()
        let before: [String: Any] = ["enabledMcpjsonServers": ["github"], "keep": 1]

        #expect(throws: AgentMuxError.self) {
            try writeVerifiedSettings(#"{"apiKeyHelper": "x"}"#, over: before, to: path)
        }
        #expect(!FileManager.default.fileExists(atPath: path), "it wrote the file anyway")
    }

    @Test("An edit that changes another value is refused")
    func refusesAChangedValue() throws {
        let path = try file()
        let before: [String: Any] = ["enabledMcpjsonServers": ["github"]]

        #expect(throws: AgentMuxError.self) {
            try writeVerifiedSettings(#"{"enabledMcpjsonServers": ["other"]}"#, over: before, to: path)
        }
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test("An edit that is no longer valid JSON is refused")
    func refusesBrokenResult() throws {
        let path = try file()
        #expect(throws: AgentMuxError.self) {
            try writeVerifiedSettings("{ broken", over: [:], to: path)
        }
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    /// The two keys that are ours are exactly the ones allowed to differ.
    @Test("An edit that only touches our two keys goes through")
    func allowsOurOwnChanges() throws {
        let path = try file()
        let before: [String: Any] = [
            "enabledMcpjsonServers": ["github"],
            "env": ["ANTHROPIC_MODEL": "claude-opus-5"],
        ]
        let after = """
        {"enabledMcpjsonServers": ["github"], "apiKeyHelper": "am secret get k",
         "env": {"ANTHROPIC_MODEL": "claude-opus-5", "ANTHROPIC_BASE_URL": "https://x.example.com"}}
        """

        try writeVerifiedSettings(after, over: before, to: path)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == after)
    }
}
