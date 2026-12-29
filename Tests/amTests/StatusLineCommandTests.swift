import Darwin
import Foundation
import Testing

@testable import am

@Suite("am statusline", .serialized)
struct StatusLineCommandTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private struct AgyLaunchReport: Decodable {
        struct Settings: Decodable {
            struct StatusLine: Decodable, Equatable {
                let type: String
                let command: String
                let enabled: Bool
            }

            let statusLine: StatusLine?
        }

        let settings: Settings?
    }

    @Test("am statusline agy writes the embedded script to .agentmux/agy/statusline.sh with 0755 permissions, even from a subdirectory")
    func installsAgyStatusLineFromSubdirectory() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.agy)]))
        let nested = URL(fileURLWithPath: paths.root).appendingPathComponent("Sources/Sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        // Before running `am statusline agy`, no statusLine is injected.
        let before = try runAm(["-g", "google", "--dry-run", "agy"], in: nested.path)
        #expect(before.status == 0)
        #expect(!before.stdout.contains("statusLine"))

        let install = try runAm(["statusline", "agy"], in: nested.path)
        #expect(install.status == 0)
        #expect(install.stdout.contains(".agentmux/agy/statusline.sh"))

        let scriptURL = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/agy/statusline.sh")
        let templateURL = Self.repoRoot.appendingPathComponent("Templates/agy/statusline.sh")
        #expect(try Data(contentsOf: scriptURL) == Data(contentsOf: templateURL))

        var info = stat()
        #expect(stat(scriptURL.path, &info) == 0)
        #expect((info.st_mode & 0o777) == 0o755)

        // Now `am agy` and `--dry-run` inject the installed script.
        let canonical = try #require(realpath(scriptURL.path, nil))
        defer { free(canonical) }
        let resolvedPath = String(cString: canonical)

        let afterPreview = try runAm(["-g", "google", "--dry-run", "agy"], in: nested.path)
        #expect(afterPreview.status == 0)
        #expect(afterPreview.stdout.contains("\"statusLine\""))
        #expect(afterPreview.stdout.contains(ShellCommand.quote(resolvedPath)))

        let launch = try runAm(["-g", "google", "agy"], in: nested.path)
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(AgyLaunchReport.self, from: Data(launch.stdout.utf8))
        #expect(report.settings?.statusLine == .init(
            type: "command",
            command: ShellCommand.quote(resolvedPath),
            enabled: true
        ))
    }

    @Test("Re-running am statusline agy keeps existing customizations, and deleting it restores the built-in script")
    func preservesExistingAndRestoresAfterDelete() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.agy)]))
        let scriptURL = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/agy/statusline.sh")

        #expect(try runAm(["statusline", "agy"], in: paths.root).status == 0)

        let customContent = Data("#!/usr/bin/env bash\necho custom\n".utf8)
        try customContent.write(to: scriptURL)

        let secondRun = try runAm(["statusline", "agy"], in: paths.root)
        #expect(secondRun.status == 0)
        #expect(secondRun.stdout.lowercased().contains("already exists"))
        #expect(try Data(contentsOf: scriptURL) == customContent)

        // Delete and re-run restores the template.
        try FileManager.default.removeItem(at: scriptURL)
        let restored = try runAm(["statusline", "agy"], in: paths.root)
        #expect(restored.status == 0)
        let templateURL = Self.repoRoot.appendingPathComponent("Templates/agy/statusline.sh")
        #expect(try Data(contentsOf: scriptURL) == Data(contentsOf: templateURL))
    }

    private struct ClaudeLaunchReport: Decodable {
        struct Settings: Decodable {
            struct StatusLine: Decodable, Equatable {
                let type: String
                let command: String
                let refreshInterval: Int
                let padding: Int
            }

            let statusLine: StatusLine?
        }

        let settings: Settings?
    }

    private struct CodexLaunchReport: Decodable {
        let argv: [String]
    }

    @Test("am statusline claude writes the embedded script to .agentmux/claude/statusline.sh with 0755 permissions and injects it on launch")
    func installsClaudeStatusLine() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.claude)]))
        let nested = URL(fileURLWithPath: paths.root).appendingPathComponent("Sources/Sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let before = try runAm(["-g", "anthropic", "--dry-run", "claude"], in: nested.path)
        #expect(before.status == 0)
        #expect(!before.stdout.contains("statusLine"))

        let install = try runAm(["statusline", "claude"], in: nested.path)
        #expect(install.status == 0)
        #expect(install.stdout.contains(".agentmux/claude/statusline.sh"))

        let scriptURL = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/claude/statusline.sh")
        let templateURL = Self.repoRoot.appendingPathComponent("Templates/claude/statusline.sh")
        #expect(try Data(contentsOf: scriptURL) == Data(contentsOf: templateURL))

        var info = stat()
        #expect(stat(scriptURL.path, &info) == 0)
        #expect((info.st_mode & 0o777) == 0o755)

        let canonical = try #require(realpath(scriptURL.path, nil))
        defer { free(canonical) }
        let resolvedPath = String(cString: canonical)

        let afterPreview = try runAm(["-g", "anthropic", "--dry-run", "claude"], in: nested.path)
        #expect(afterPreview.status == 0)
        #expect(afterPreview.stdout.contains("\"statusLine\""))
        #expect(afterPreview.stdout.contains(ShellCommand.quote(resolvedPath)))

        let launch = try runAm(["-g", "anthropic", "claude"], in: nested.path)
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(ClaudeLaunchReport.self, from: Data(launch.stdout.utf8))
        #expect(report.settings?.statusLine == .init(
            type: "command",
            command: ShellCommand.quote(resolvedPath),
            refreshInterval: 10,
            padding: 0
        ))
    }

    @Test("am statusline codex writes the embedded script to .agentmux/codex/statusline.sh with 0755 permissions and registers the MCP footer")
    func installsCodexStatusLine() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex)]))
        let nested = URL(fileURLWithPath: paths.root).appendingPathComponent("Sources/Sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let before = try runAm(["-g", "openai", "--dry-run", "codex"], in: nested.path)
        #expect(before.status == 0)
        #expect(!before.stdout.contains("tui.status_line_provider"))

        let install = try runAm(["statusline", "codex"], in: nested.path)
        #expect(install.status == 0)
        #expect(install.stdout.contains(".agentmux/codex/statusline.sh"))

        let scriptURL = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/codex/statusline.sh")
        let templateURL = Self.repoRoot.appendingPathComponent("Templates/codex/statusline.sh")
        #expect(try Data(contentsOf: scriptURL) == Data(contentsOf: templateURL))

        var info = stat()
        #expect(stat(scriptURL.path, &info) == 0)
        #expect((info.st_mode & 0o777) == 0o755)

        let afterPreview = try runAm(["-g", "openai", "--dry-run", "codex"], in: nested.path)
        #expect(afterPreview.status == 0)
        #expect(afterPreview.stdout.contains("tui.status_line_provider"))
        #expect(afterPreview.stdout.contains(".agentmux/codex/statusline.sh"))

        let launch = try runAm(["-g", "openai", "codex"], in: nested.path)
        #expect(launch.status == 0)
        let report = try JSONDecoder().decode(CodexLaunchReport.self, from: Data(launch.stdout.utf8))
        #expect(report.argv.contains("--no-daemon"))
        #expect(report.argv.contains { $0.contains(".agentmux/codex/statusline.sh") })
        #expect(report.argv.contains { $0.hasPrefix("tui.status_line_provider=") })
    }

    @Test("am statusline requires exactly one valid agent argument")
    func validatesArguments() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.agy)]))

        let missing = try runAm(["statusline"], in: paths.root)
        #expect(missing.status != 0)
        #expect(missing.stderr.contains("Usage: am statusline"))

        let extra = try runAm(["statusline", "agy", "extra"], in: paths.root)
        #expect(extra.status != 0)
        #expect(extra.stderr.contains("Usage: am statusline"))

        let unknown = try runAm(["statusline", "bogus"], in: paths.root)
        #expect(unknown.status != 0)
        #expect(unknown.stderr.contains("Unknown agent"))
    }

    @Test("am statusline agy outside a project points at am init")
    func requiresProject() throws {
        let run = try runAm(["statusline", "agy"], in: try scratchDirectory())
        #expect(run.status != 0)
        #expect(run.stderr.contains("am init"))
    }

    @Test("am statusline agy refuses to overwrite a non-regular file at .agentmux/agy/statusline.sh")
    func refusesNonRegularFileAtDestination() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.agy)]))
        let dirURL = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/agy/statusline.sh")
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let run = try runAm(["statusline", "agy"], in: paths.root)
        #expect(run.status != 0)
        #expect(run.stderr.contains("not a regular file"))
    }

    @Test("--help advertises am statusline")
    func helpListsStatusLine() throws {
        let run = try runAm(["--help"], in: try scratchDirectory())
        #expect(run.status == 0)
        #expect(run.stdout.contains("am statusline"))
    }
}
