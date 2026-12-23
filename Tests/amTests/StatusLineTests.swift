import Foundation
import Testing

@testable import am

@Suite("Retired Claude status line", .serialized)
struct StatusLineTests {
    private func projectWithRetiredSetting(enabled: Bool?) throws -> ProjectPaths {
        let paths = try projectFixture()
        let field = enabled.map { ",\"statusLine\":\($0)" } ?? ""
        let raw = """
        {"version":2\(field),"gateways":[{"id":"alpha","baseURL":"https://api.example.com","secretName":"alpha_key","agents":["claude","codex"]}]}
        """
        try raw.write(toFile: paths.configFile, atomically: true, encoding: .utf8)
        return paths
    }

    @Test("The retired statusLine setting never overrides the user's Claude settings", arguments: [true, false, nil] as [Bool?])
    func retiredSettingNeverOverridesClaude(enabled: Bool?) throws {
        let paths = try projectWithRetiredSetting(enabled: enabled)
        let gatewayFile = URL(fileURLWithPath: paths.configFile)
        let originalConfig = try Data(contentsOf: gatewayFile)
        let local = URL(fileURLWithPath: (paths.root as NSString).appendingPathComponent(".claude/settings.local.json"))
        let shared = local.deletingLastPathComponent().appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        let originalLocal = Data(#"{"statusLine":{"type":"command","command":"printf local"}}"#.utf8)
        let originalShared = Data(#"{"statusLine":{"type":"command","command":"printf shared"}}"#.utf8)
        try originalLocal.write(to: local)
        try originalShared.write(to: shared)

        let preview = try runAm(["-g", "alpha", "--dry-run", "claude"], in: paths.root)
        #expect(preview.status == 0)
        #expect(!preview.stdout.contains("statusLine"))
        #expect(preview.stdout.contains("alpha_key"))
        #expect(!preview.stdout.contains("sk-fixture-value"))
        let launch = try runAm(["-g", "alpha", "claude"], in: paths.root)
        #expect(launch.status == 0)
        let report = try #require(JSONSerialization.jsonObject(with: Data(launch.stdout.utf8)) as? [String: Any])
        let settings = try #require(report["settings"] as? [String: Any])
        #expect(settings["statusLine"] == nil)
        #expect(settings["apiKeyHelper"] != nil)
        #expect((settings["env"] as? [String: String])?["ANTHROPIC_BASE_URL"] == "https://api.example.com")
        #expect(try Data(contentsOf: gatewayFile) == originalConfig)
        #expect(try Data(contentsOf: local) == originalLocal)
        #expect(try Data(contentsOf: shared) == originalShared)
    }

    @Test("The retired statusLine setting is absent after saving gateways", arguments: [true, false, nil] as [Bool?])
    func retiredSettingIsNotSaved(enabled: Bool?) throws {
        let paths = try projectWithRetiredSetting(enabled: enabled)
        let secrets = URL(fileURLWithPath: paths.secretsFile)
        let originalSecrets = try Data(contentsOf: secrets)
        #expect(try addCommand(paths: paths, prompter: ScriptedPrompter(["Use official login", "codex"])) == 0)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: paths.configFile))) as? [String: Any])
        #expect(Set(saved.keys) == ["version", "gateways"])
        #expect(try GatewayStore.load(paths.configFile).gateways.map(\.id) == ["alpha", "openai"])
        #expect(try Data(contentsOf: secrets) == originalSecrets)
    }

    @Test("The retired statusLine setting has no effect on Codex")
    func codexIsUnaffected() throws {
        let on = try runAm(["-g", "alpha", "--dry-run", "codex"], in: try projectWithRetiredSetting(enabled: true).root)
        let off = try runAm(["-g", "alpha", "--dry-run", "codex"], in: try projectWithRetiredSetting(enabled: nil).root)
        #expect(on.status == 0)
        #expect(off.status == 0)
        #expect(!on.stdout.contains("statusLine"))
        #expect(on.stdout == off.stdout)
    }
}
