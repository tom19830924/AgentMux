import Foundation
import Testing

@testable import am

/// What the user actually sees. These drive the real binary through a
/// pseudo-terminal, so `isatty` is true and raw mode takes effect — the escape
/// sequences and the signal handling are exercised rather than described.
@Suite("What the screen shows", .serialized)
struct TerminalUITests {
    /// Answers up to and including the key prompt, leaving the cursor there.
    private func sessionAtKeyPrompt() throws -> (TerminalSession, String) {
        let root = try scratchDirectory()
        let session = try TerminalSession(["init"], in: root)
        try session.wait(for: "Which gateway?")
        session.send("\r")
        try session.wait(for: "Gateway name")
        session.send("acme\r")
        try session.wait(for: "Base URL")
        session.send("https://api.example.com\r")
        try session.wait(for: "Which key?")
        session.send("\r")
        try session.wait(for: "Name for this key")
        session.send("\r")
        try session.wait(for: "Paste the value for acme_key")
        return (session, root)
    }

    @Test("The key is drawn as dots and never appears")
    func keyIsMasked() throws {
        let (session, _) = try sessionAtKeyPrompt()
        session.send("sk-SECRET")
        try session.wait(for: "•••••••••")

        #expect(!session.plain.contains("sk-SECRET"))
        session.interrupt()
    }

    @Test("Backspace takes away a dot")
    func backspaceRemovesADot() throws {
        let (session, _) = try sessionAtKeyPrompt()
        session.send("abcd")
        try session.wait(for: "••••")
        session.clearCapture()
        session.sendByte(0x7F)
        try session.wait(for: "•••")

        #expect(!session.latestLine.contains("••••"))
        session.interrupt()
    }

    /// The menu hides the cursor. A signal unwinds nothing, so without the
    /// handler the cursor would stay hidden in the user's shell afterwards —
    /// and unlike the terminal modes, no shell puts it back.
    @Test("The cursor comes back after Ctrl-C")
    func cursorComesBackAfterInterrupt() throws {
        let root = try scratchDirectory()
        let session = try TerminalSession(["init"], in: root)
        try session.wait(for: "Which gateway?")
        try session.waitForRawMode()
        #expect(session.raw.contains("\u{1B}[?25l"))  // the menu hid the cursor

        session.clearCapture()
        session.interrupt()
        try session.wait(for: "\u{1B}[?25h")
        _ = try session.waitUntilExit()
        #expect(try session.inputFlags() == session.originalInputFlags)
    }

    @Test("An interrupt leaves no files behind")
    func interruptLeavesNothing() throws {
        let root = try scratchDirectory()
        let session = try TerminalSession(["init"], in: root)
        try session.wait(for: "Which gateway?")
        session.interrupt()
        _ = try session.waitUntilExit()

        #expect(!FileManager.default.fileExists(atPath: ProjectPaths(root: root).directory))
    }

    @Test("init through a real terminal writes only at the end")
    func fullRunThroughARealTerminal() throws {
        let (session, root) = try sessionAtKeyPrompt()
        session.send("sk-live\r")
        try session.wait(for: "Which agent?")
        #expect(!FileManager.default.fileExists(atPath: ProjectPaths(root: root).directory))
        session.send("\r")
        try session.wait(for: "Ready")
        #expect(try session.waitUntilExit() == 0)

        let paths = ProjectPaths(root: root)
        #expect(try SecretStore.load(paths.secretsFile) == ["acme_key": "sk-live"])
        #expect(try GatewayStore.load(paths.configFile).gateways.map(\.id) == ["acme"])
    }

    @Test("Codex init uses responses without asking for an API shape")
    func codexAPIShape() throws {
        let root = try scratchDirectory()
        let session = try TerminalSession(["init"], in: root)
        try session.wait(for: "Which gateway?")
        session.send("\r")
        try session.wait(for: "Gateway name")
        session.send("acme\r")
        try session.wait(for: "Base URL")
        session.send("https://api.example.com/v1\r")
        try session.wait(for: "Which key?")
        session.send("j\r")
        try session.wait(for: "Which agent?")
        session.send("j\r")
        try session.wait(for: "Ready")
        #expect(!session.plain.contains("API shape"))
        #expect(try session.waitUntilExit() == 0)

        let config = try GatewayStore.load(ProjectPaths(root: root).configFile)
        let args = config.gateway(id: "acme")?.agents["codex"]?.args
        #expect(args?.contains("model_providers.acme.wire_api=\"responses\"") == true)
    }

    @Test("A new gateway preselects a new key even when other keys exist")
    func newGatewayDefaultsToNewKey() throws {
        let paths = try projectFixture()
        let session = try TerminalSession(["add"], in: paths.root)
        try session.wait(for: "Which gateway?")
        session.send("j\r")
        try session.wait(for: "Gateway name")
        session.send("new-gateway\r")
        try session.wait(for: "Base URL")
        session.send("https://api.example.com\r")
        try session.wait(for: "Enter a new key")
        #expect(session.plain.contains("❯ Enter a new key"))
        session.interrupt()
        _ = try session.waitUntilExit()
    }

    @Test("Adding to an existing gateway shows only the missing agent")
    func existingGatewayOnlyAsksForAgent() throws {
        let gateway = try connectedGateway(id: "alpha", baseURL: "https://api.example.com", secretName: "shared", agents: [.claude])
        let paths = try projectFixture(gateways: GatewayFile(gateways: [gateway]), secrets: ["shared": "fixture"])
        let file = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: file)
        let session = try TerminalSession(["add"], in: paths.root)
        try session.wait(for: "Which gateway?")
        session.clearCapture()
        session.send("\r")
        try session.wait(for: "Which agent?")
        try session.wait(for: "Codex CLI")
        #expect(!session.plain.contains("Claude Code"))
        session.send("\r")
        try session.wait(for: "Ready")
        #expect(try session.waitUntilExit() == 0)
        #expect(!session.plain.contains("Base URL"))
        #expect(!session.plain.contains("Which key?"))
        #expect(try GatewayStore.load(paths.configFile).gateway(id: "alpha")?.agents["codex"]?.env
            == ["AGENTMUX_CODEX_KEY": "${secret:shared}"])
        #expect(try Data(contentsOf: file) == originalSecrets)
    }

    // MARK: Menu navigation

    private func menuSession() throws -> TerminalSession {
        let session = try TerminalSession(["init"], in: try scratchDirectory())
        try session.wait(for: "Which gateway?")
        return session
    }

    @Test("Arrow down moves the selection")
    func arrowDownMovesTheSelection() throws {
        let session = try menuSession()
        session.send("\u{1B}[B\r")
        try session.wait(for: "· Use official login")
        session.interrupt()
    }

    /// Two items, so pressing up from the first lands on the last.
    @Test("Arrow up from the first wraps to the last")
    func arrowUpWrapsAround() throws {
        let session = try menuSession()
        session.send("\u{1B}[A\r")
        try session.wait(for: "· Use official login")
        session.interrupt()
    }

    @Test("j and k move like the arrow keys")
    func viKeysMove() throws {
        let session = try menuSession()
        session.send("j\r")
        try session.wait(for: "· Use official login")
        session.interrupt()
    }

    @Test("Standalone Esc and incomplete escape sequences cancel without waiting for another key",
          arguments: ["\u{1B}", "\u{1B}[", "\u{1B}[1;"])
    func incompleteEscapeCancels(sequence: String) throws {
        let root = try scratchDirectory()
        let session = try TerminalSession(["init"], in: root)
        try session.wait(for: "Which gateway?")
        try session.waitForRawMode()
        session.clearCapture()
        session.send(sequence)

        #expect(try session.waitUntilExit(timeout: 2) == 130)
        #expect(session.raw.contains("\u{1B}[?25h"))
        #expect(try session.inputFlags() == session.originalInputFlags)
        #expect(!FileManager.default.fileExists(atPath: ProjectPaths(root: root).directory))
    }

    @Test("Application-mode arrows still navigate and complete unknown keys are ignored")
    func applicationModeArrowNavigates() throws {
        let session = try menuSession()
        try session.waitForRawMode()
        session.send("\u{1B}OP\u{1B}[3~\u{1B}OB\r")
        try session.wait(for: "· Use official login", timeout: 2)
        session.interrupt()
    }

    @Test("Closing terminal input cancels menus and masked prompts",
          arguments: [true, false])
    func inputEOF(password: Bool) throws {
        let paths = try projectFixture()
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: secrets)
        let args = password ? ["key", "set", "alpha_key"] : ["key", "set"]
        let session = try TerminalSession(args, in: paths.root, separateInput: true)
        try session.wait(for: password ? "Paste the new value" : "Which key?")
        try session.waitForRawMode()
        session.clearCapture()
        session.disconnectInput()

        #expect(try session.waitUntilExit(timeout: 2) == 130)
        #expect(session.raw.contains("\u{1B}[?25h"))
        #expect(try Data(contentsOf: secrets) == original)
    }

    @Test("Losing the whole terminal while a menu is open ends the command cleanly")
    func terminalHangupCancels() throws {
        let root = try scratchDirectory()
        let session = try TerminalSession(["init"], in: root)
        try session.wait(for: "Which gateway?")
        try session.waitForRawMode()
        session.disconnectTerminal()

        let status = try session.waitUntilExit(timeout: 2)
        #expect(status == 130)
        #expect(!FileManager.default.fileExists(atPath: ProjectPaths(root: root).directory))
    }

    @Test("Esc and Ctrl-D cancel a partially entered key without saving it",
          arguments: [UInt8(0x1B), UInt8(0x04)])
    func cancelsPassword(key: UInt8) throws {
        let paths = try projectFixture()
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let original = try Data(contentsOf: secrets)
        let session = try TerminalSession(["key", "set", "alpha_key"], in: paths.root)
        try session.wait(for: "Paste the new value")
        try session.waitForRawMode()
        session.send("fixture")
        try session.wait(for: "•••••••")
        session.clearCapture()
        session.sendByte(key)

        #expect(try session.waitUntilExit(timeout: 2) == 130)
        #expect(session.raw.contains("\u{1B}[?25h"))
        #expect(try session.inputFlags() == session.originalInputFlags)
        #expect(try Data(contentsOf: secrets) == original)
    }

    @Test("Arrows and other complete escape sequences cannot become part of a stored secret")
    func specialKeysDoNotPollutePassword() throws {
        let paths = try projectFixture()
        let session = try TerminalSession(["key", "set", "alpha_key"], in: paths.root)
        try session.wait(for: "Paste the new value")
        try session.waitForRawMode()
        session.send("\u{1B}[200~fixture-\u{1B}[A\u{1B}[1;5D\u{1B}OD\u{1B}[3~\u{1B}OPnew\u{1B}[201~\r")
        try session.wait(for: "Update key \"alpha_key\"?")
        session.send("j\r")
        #expect(try session.waitUntilExit() == 0)
        #expect(try SecretStore.load(paths.secretsFile) == ["alpha_key": "fixture-new"])
        #expect(!session.plain.contains("fixture-new"))
        #expect(try session.inputFlags() == session.originalInputFlags)
    }

    @Test("A rejected answer is explained and asked again")
    func validationAsksAgain() throws {
        let session = try menuSession()
        session.send("\r")
        try session.wait(for: "Gateway name")

        session.send("has a space\r")
        try session.wait(for: "Letters, digits")
        // The rejection and the re-ask land together, so count the prompt
        // rather than waiting for a second one to arrive.
        let asked = session.plain.components(separatedBy: "Gateway name").count - 1
        #expect(asked >= 2)

        session.send("fine-name\r")
        try session.wait(for: "Base URL")
        session.interrupt()
    }

    @Test("An invalid base URL and key name are explained and asked again")
    func validatesURLAndKeyName() throws {
        let session = try menuSession()
        session.send("\r")
        try session.wait(for: "Gateway name")
        session.send("custom-gateway\r")
        try session.wait(for: "Base URL")
        session.send("not-a-url\r")
        try session.wait(for: "Enter a full URL")
        session.send("https://api.example.com\r")
        try session.wait(for: "Which key?")
        session.send("\r")
        try session.wait(for: "Name for this key")
        session.send("has a space\r")
        try session.wait(for: "Letters, digits, underscores, dots and hyphens only")
        session.send("valid.key\r")
        try session.wait(for: "Paste the value for valid.key")
        session.interrupt()
        _ = try session.waitUntilExit()
    }

    @Test("Official gateway names are reserved", arguments: Agent.allCases.map(\.officialId))
    func reservedOfficialGatewayName(name: String) throws {
        let session = try menuSession()
        session.send("\r")
        try session.wait(for: "Gateway name")
        session.send("\(name)\r")
        try session.wait(for: "reserved for official login", timeout: 2)
        session.send("custom-gateway\r")
        try session.wait(for: "Base URL")
        session.interrupt()
        _ = try session.waitUntilExit()
    }
}
