import Foundation
import Testing

@testable import am

private func resolver(_ secrets: [String: String] = ["my-gateway_key": TOKEN]) -> SecretResolver {
    SecretResolver(secrets: secrets, secretsFile: "/tmp/secrets.json")
}

private func context(_ resolver: SecretResolver) -> InjectionContext {
    InjectionContext(resolver: resolver) { name in
        _ = try resolver.value(of: name)
        return "am secret get \(name)"
    }
}

let TOKEN = "sk-test-0123456789abcdefSECRET"

@Suite("Claude injection")
struct ClaudeInjectionTests {
    @Test("Settings ride on --settings as JSON; no file is written")
    func settingsInline() throws {
        let config = AgentConfig(settings: [
            "ANTHROPIC_BASE_URL": "https://api.example.com",
            "ANTHROPIC_AUTH_TOKEN": "${secret:my-gateway_key}",
        ])
        let injection = try Agent.claude.build(config, context(resolver()))

        #expect(injection.args.first == "--settings")
        let payload = try JSONSerialization.jsonObject(
            with: Data(injection.args[1].utf8)) as! [String: Any]
        let env = payload["env"] as! [String: String]

        #expect(env["ANTHROPIC_BASE_URL"] == "https://api.example.com")
        // Emptied on purpose: this cancels whatever .claude/settings.json sets,
        // and apiKeyHelper supplies the real key on demand.
        #expect(env["ANTHROPIC_AUTH_TOKEN"] == "")
        #expect(payload["apiKeyHelper"] as? String == "am secret get my-gateway_key")
    }

    @Test("The key never reaches the command line")
    func noSecretInArgs() throws {
        let config = AgentConfig(settings: ["ANTHROPIC_AUTH_TOKEN": "${secret:my-gateway_key}"])
        let injection = try Agent.claude.build(config, context(resolver()))
        #expect(!injection.args.joined(separator: " ").contains(TOKEN))
    }

    @Test("Official login overrides an inherited token and key helper",
          arguments: [nil, ""] as [String?])
    func officialNeutralises(token: String?) throws {
        var config = AgentConfig(settings: ["ANTHROPIC_BASE_URL": ""])
        config.settings?["ANTHROPIC_AUTH_TOKEN"] = token
        let injection = try Agent.claude.build(config, context(resolver()))
        let payload = try JSONSerialization.jsonObject(
            with: Data(injection.args[1].utf8)) as! [String: Any]

        #expect((payload["env"] as! [String: String])["ANTHROPIC_BASE_URL"] == "")
        #expect((payload["env"] as! [String: String])["ANTHROPIC_AUTH_TOKEN"] == "")
        #expect(payload["apiKeyHelper"] as? String == "")
    }

    @Test("A keyless third-party gateway can retain a user-defined helper",
          arguments: [nil, ""] as [String?])
    func keylessThirdParty(token: String?) throws {
        var config = AgentConfig(settings: ["ANTHROPIC_BASE_URL": "https://local.example.com"])
        config.settings?["ANTHROPIC_AUTH_TOKEN"] = token
        let settings = try ClaudeAgent().resolveSettings(config.settings, context: context(resolver()))
        #expect(settings.env["ANTHROPIC_BASE_URL"] == "https://local.example.com")
        #expect(settings.env["ANTHROPIC_AUTH_TOKEN"] == token)
        #expect(settings.apiKeyHelper == nil)
    }

    @Test("An explicitly selected key still works with the official API endpoint")
    func officialEndpointWithKey() throws {
        let config = AgentConfig(settings: [
            "ANTHROPIC_BASE_URL": "", "ANTHROPIC_AUTH_TOKEN": "${secret:my-gateway_key}",
        ])
        let settings = try ClaudeAgent().resolveSettings(config.settings, context: context(resolver()))
        #expect(settings.apiKeyHelper == "am secret get my-gateway_key")
    }

    @Test("A missing key fails immediately")
    func missingSecret() {
        let config = AgentConfig(settings: ["ANTHROPIC_AUTH_TOKEN": "${secret:nope}"])
        #expect(throws: AgentMuxError.self) {
            try Agent.claude.build(config, context(resolver()))
        }
    }

    @Test("An existing project status line script adds statusLine even when config.settings is empty")
    func projectStatusLineScriptIsInjected() throws {
        let root = try scratchDirectory()
        let scriptPath = (root as NSString).appendingPathComponent(".agentmux/claude/statusline.sh")
        try FileManager.default.createDirectory(
            atPath: (scriptPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try Data("#!/usr/bin/env bash\necho ok\n".utf8).write(to: URL(fileURLWithPath: scriptPath))

        var injectionContext = context(resolver())
        injectionContext.statusLineFile = scriptPath
        let injection = try Agent.claude.build(AgentConfig(), injectionContext)

        #expect(injection.args.first == "--settings")
        let payload = try #require(JSONSerialization.jsonObject(
            with: Data(injection.args[1].utf8)) as? [String: Any])
        let statusLine = try #require(payload["statusLine"] as? [String: Any])
        #expect(statusLine["type"] as? String == "command")
        #expect(statusLine["command"] as? String == ShellCommand.quote(scriptPath))
        #expect(statusLine["refreshInterval"] as? Int == 10)
        #expect(statusLine["padding"] as? Int == 0)
    }

    @Test("A status line path containing a resolved secret is refused inside Claude injection")
    func rejectsSecretInStatusLinePath() throws {
        let root = URL(fileURLWithPath: try scratchDirectory()).appendingPathComponent(TOKEN)
        let script = root.appendingPathComponent(".agentmux/claude/statusline.sh")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/bash\nexit 0\n".utf8).write(to: script)

        let config = AgentConfig(settings: ["ANTHROPIC_AUTH_TOKEN": "${secret:my-gateway_key}"])
        var injectionContext = context(resolver())
        injectionContext.statusLineFile = script.path
        let error = #expect(throws: AgentMuxError.self) {
            _ = try Agent.claude.build(config, injectionContext)
        }
        #expect(error?.message.contains("command line") == true)
    }
}

@Suite("Codex injection")
struct CodexInjectionTests {
    @Test("-c arguments keep their order; the key stays in the environment")
    func argsAndEnv() throws {
        let config = AgentConfig(
            args: ["-c", "model_providers.agentmux.env_key=\"AGENTMUX_CODEX_KEY\"",
                   "-c", "model_provider=\"agentmux\""],
            env: ["AGENTMUX_CODEX_KEY": "${secret:my-gateway_key}"]
        )
        let injection = try Agent.codex.build(config, context(resolver()))

        #expect(injection.args == [
            "-c", "model_providers.agentmux.env_key=\"AGENTMUX_CODEX_KEY\"",
            "-c", "model_provider=\"agentmux\"",
        ])
        #expect(injection.env["AGENTMUX_CODEX_KEY"] == TOKEN)
        #expect(!injection.args.joined(separator: " ").contains(TOKEN))
    }

    @Test("A settings field is refused")
    func rejectsSettings() {
        let config = AgentConfig(settings: ["ANYTHING": "x"])
        #expect(throws: AgentMuxError.self) {
            try Agent.codex.build(config, context(resolver()))
        }
    }

    @Test("A status line path containing a resolved secret is refused inside Codex injection")
    func rejectsSecretInStatusLinePath() throws {
        let root = URL(fileURLWithPath: try scratchDirectory()).appendingPathComponent(TOKEN)
        let script = root.appendingPathComponent(".agentmux/codex/statusline.sh")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/bash\nexit 0\n".utf8).write(to: script)

        let config = AgentConfig(env: ["AGENTMUX_CODEX_KEY": "${secret:my-gateway_key}"])
        var injectionContext = context(resolver())
        injectionContext.statusLineFile = script.path
        let error = #expect(throws: AgentMuxError.self) {
            _ = try Agent.codex.build(config, injectionContext)
        }
        #expect(error?.message.contains("command line") == true)
    }
}

@Suite("Antigravity injection")
struct AgyInjectionTests {
    @Test("Settings ride on --settings as top-level JSON; the key stays in the environment")
    func settingsAndEnv() throws {
        let config = AgentConfig(
            settings: ["modelProvider": ""],
            env: [
                "AGY_LLM_GATEWAY_URL": "https://api.example.com",
                "AGY_LLM_GATEWAY_API_KEY": "${secret:my-gateway_key}",
            ]
        )
        let injection = try Agent.agy.build(config, context(resolver()))

        #expect(injection.args.first == "--settings")
        let payload = try JSONSerialization.jsonObject(
            with: Data(injection.args[1].utf8)) as! [String: String]
        #expect(payload == ["modelProvider": ""])
        #expect(injection.env == [
            "AGY_LLM_GATEWAY_URL": "https://api.example.com",
            "AGY_LLM_GATEWAY_API_KEY": TOKEN,
        ])
        #expect(!injection.args.joined(separator: " ").contains(TOKEN))
    }

    @Test("Official login clears modelProvider, isolates the server, and clears any inherited gateway env vars")
    func officialLogin() throws {
        let config = Agent.agy.buildConfig(for: .official)
        let injection = try Agent.agy.build(config, context(resolver()))

        #expect(injection.args == ["--settings", #"{"modelProvider":""}"#, "--no-server"])
        #expect(injection.env == [
            "AGY_LLM_GATEWAY_URL": "",
            "AGY_LLM_GATEWAY_API_KEY": "",
        ])
    }

    @Test("Empty settings omit --settings")
    func emptySettingsOmitFlag() throws {
        let injection = try Agent.agy.build(AgentConfig(args: ["--continue"]), context(resolver()))
        #expect(injection.inlineSettings == nil)
        #expect(injection.args == ["--continue"])
    }

    @Test("An existing project status line script adds statusLine even when config.settings is empty")
    func projectStatusLineScriptIsInjected() throws {
        let root = try scratchDirectory()
        let scriptPath = (root as NSString).appendingPathComponent(".agentmux/agy/statusline.sh")
        try FileManager.default.createDirectory(
            atPath: (scriptPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try Data("#!/usr/bin/env bash\necho ok\n".utf8).write(to: URL(fileURLWithPath: scriptPath))

        var injectionContext = context(resolver())
        injectionContext.statusLineFile = scriptPath
        let injection = try Agent.agy.build(AgentConfig(args: ["--no-server"]), injectionContext)

        #expect(injection.args.first == "--settings")
        let payload = try #require(JSONSerialization.jsonObject(
            with: Data(injection.args[1].utf8)) as? [String: Any])
        let statusLine = try #require(payload["statusLine"] as? [String: Any])
        #expect(statusLine["type"] as? String == "command")
        #expect(statusLine["command"] as? String == ShellCommand.quote(scriptPath))
        #expect(statusLine["enabled"] as? Bool == true)
    }

    @Test("Secret markers in settings keys or values are refused before reading a secret",
          arguments: [
            ["modelProvider": "${secret:my-gateway_key}"],
            ["modelProvider": "${secret:unfinished"],
            ["${secret:my-gateway_key}": "gemini"],
          ])
    func rejectsSecretMarkersInSettings(settings: [String: String]) throws {
        let secrets = resolver()
        let error = #expect(throws: AgentMuxError.self) {
            _ = try Agent.agy.build(AgentConfig(settings: settings), context(secrets))
        }
        #expect(error?.message.contains("command line") == true)
        #expect(secrets.disclosed.isEmpty)
    }

    @Test("Secret references inside agy settings are refused before expanding via CLI dry-run")
    func rejectsSecretInAgySettingsViaCLI() throws {
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [
                Gateway(id: "leaky", label: nil, agents: [
                    "agy": AgentConfig(settings: ["modelProvider": "${secret:alpha_key}"]),
                ]),
            ]),
            secrets: ["alpha_key": "sk-must-not-leak"]
        )

        let run = try runAm(["-g", "leaky", "--dry-run", "agy"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("command line"))
        #expect(!run.stderr.contains("sk-must-not-leak"))
        #expect(run.stdout.isEmpty)
    }
}

@Suite("Handling secrets")
struct SecretTests {
    @Test("Gateway arguments reject references before reading a secret", arguments: Agent.allCases, [
        "prefix=${secret:my-gateway_key}", "prefix=${secret:unfinished",
    ])
    func rejectsArgumentReferences(agent: Agent, argument: String) throws {
        let secrets = resolver()
        let config = AgentConfig(args: ["--extra", argument])
        let error = #expect(throws: AgentMuxError.self) {
            _ = try agent.build(config, context(secrets))
        }
        #expect(error?.message.contains("command line") == true)
        #expect(secrets.disclosed.isEmpty)
    }

    @Test("Only a whole token reference can request a Claude helper", arguments: [
        ["ANTHROPIC_AUTH_TOKEN": "Bearer ${secret:my-gateway_key}"],
        ["ANTHROPIC_AUTH_TOKEN": "plaintext"],
        ["OTHER": "${secret:my-gateway_key}"],
        ["OTHER": "${secret:unfinished"],
    ])
    func rejectsUnsafeSettings(settings: [String: String]) throws {
        let secrets = resolver()
        #expect(throws: AgentMuxError.self) {
            _ = try Agent.claude.build(AgentConfig(settings: settings), context(secrets))
        }
        #expect(secrets.disclosed.isEmpty)
    }

    @Test("Expanding, masking, detecting")
    func resolveAndMask() throws {
        let subject = resolver()
        #expect(try subject.resolve("Bearer ${secret:my-gateway_key}") == "Bearer \(TOKEN)")
        #expect(subject.containsSecret("x \(TOKEN) y"))
        #expect(subject.mask(TOKEN).contains("(secret:my-gateway_key)"))
        #expect(!subject.mask(TOKEN).contains(TOKEN))
    }

    @Test("Finding referenced names without expanding them")
    func references() {
        #expect(SecretReference.names(in: "${secret:a} and ${secret:b}") == ["a", "b"])
        #expect(SecretReference.names(in: "nothing").isEmpty)
    }

    @Test("Adjacent and repeated references preserve names and text in order")
    func repeatedReferences() throws {
        let raw = "先 ${secret: 金鑰 }${secret:b} / ${secret: 金鑰 } 後"
        let subject = resolver([" 金鑰 ": "first", "b": "second"])

        #expect(SecretReference.names(in: raw) == [" 金鑰 ", "b", " 金鑰 "])
        #expect(try subject.resolve(raw) == "先 firstsecond / first 後")
        #expect(SecretReference.wholeName(in:raw) == nil)
        #expect(SecretReference.wholeName(in:"${secret: 金鑰 }") == " 金鑰 ")
        #expect(try subject.resolve("plain text") == "plain text")
    }

    @Test("Listing keeps complete references before an unclosed reference")
    func incompleteReference() {
        let raw = "${secret:a} ${secret:unfinished"
        let subject = resolver(["a": "fixture"])

        #expect(SecretReference.names(in: raw) == ["a"])
        #expect(SecretReference.wholeName(in:raw) == nil)
        let error = #expect(throws: AgentMuxError.self) { try subject.resolve(raw) }
        #expect(error?.message.contains("never closed") == true)
        #expect(subject.disclosed.count == 1)
    }

    @Test("A missing value is reported before a later unclosed reference")
    func missingBeforeIncompleteReference() {
        let raw = "${secret:missing} ${secret:unfinished"
        #expect(SecretReference.names(in: raw) == ["missing"])
        let error = #expect(throws: AgentMuxError.self) { try resolver([:]).resolve(raw) }
        #expect(error?.message == "No secret named \"missing\"")
    }

    @Test("Template lookup preserves existing names while whole-field lookup requires a nonempty name without braces",
          arguments: ["", "a{b"])
    func templateNameLookup(name: String) throws {
        let raw = "${secret:\(name)}"
        #expect(SecretReference.names(in: raw) == [name])
        #expect(try resolver([name: "fixture"]).resolve(raw) == "fixture")
        #expect(SecretReference.wholeName(in:raw) == nil)
    }

    @Test("Only a whole-field reference goes to apiKeyHelper")
    func wholeReference() {
        #expect(SecretReference.wholeName(in:"${secret:k}") == "k")
        #expect(SecretReference.wholeName(in:"Bearer ${secret:k}") == nil)
        #expect(SecretReference.wholeName(in:"${secret:k} suffix") == nil)
        #expect(SecretReference.wholeName(in:"${secret:a}${secret:b}") == nil)
        #expect(SecretReference.wholeName(in:"${secret:k") == nil)
        #expect(SecretReference.wholeName(in:"plain") == nil)
    }
}
