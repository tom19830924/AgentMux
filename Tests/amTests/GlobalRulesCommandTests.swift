import Darwin
import Foundation
import Testing

@testable import am

@Suite("am global-rules", .serialized)
struct GlobalRulesCommandTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static var templateURL: URL {
        repoRoot.appendingPathComponent("Templates/AGENTS.md")
    }

    private func symlinkDestination(atPath path: String) throws -> String {
        try FileManager.default.destinationOfSymbolicLink(atPath: path)
    }

    private func canonicalPath(_ path: String) throws -> String {
        let resolved = try #require(realpath(path, nil))
        defer { free(resolved) }
        return String(cString: resolved)
    }

    @Test("am global-rules claude copies the built-in template to ~/.claude/CLAUDE.md and symlinks .agentmux/claude/CLAUDE.md, even from a subdirectory")
    func installsClaudeGlobalRulesFromSubdirectory() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.claude)]))
        let fakeHome = try scratchDirectory()
        let nested = URL(fileURLWithPath: paths.root).appendingPathComponent("Sources/Sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let run = try runAm(["global-rules", "claude"], in: nested.path, env: ["HOME": fakeHome])
        #expect(run.status == 0)
        #expect(run.stdout.contains(".agentmux/claude/CLAUDE.md"))

        let homeFile = URL(fileURLWithPath: fakeHome).appendingPathComponent(".claude/CLAUDE.md")
        let projectLink = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/claude/CLAUDE.md")

        #expect(try Data(contentsOf: homeFile) == Data(contentsOf: Self.templateURL))

        var homeInfo = stat()
        #expect(lstat(homeFile.path, &homeInfo) == 0)
        #expect((homeInfo.st_mode & S_IFMT) == S_IFREG)
        #expect((homeInfo.st_mode & 0o777) == 0o644)

        var linkInfo = stat()
        #expect(lstat(projectLink.path, &linkInfo) == 0)
        #expect((linkInfo.st_mode & S_IFMT) == S_IFLNK)
        #expect(try canonicalPath(symlinkDestination(atPath: projectLink.path)) == canonicalPath(homeFile.path))
    }

    @Test("am global-rules codex links to ~/.codex/AGENTS.md and edits propagate without affecting other agents")
    func installsCodexGlobalRulesAndEditsAreIsolatedPerAgent() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex)]))
        let fakeHome = try scratchDirectory()

        let codexRun = try runAm(["global-rules", "codex"], in: paths.root, env: ["HOME": fakeHome])
        #expect(codexRun.status == 0)
        let claudeRun = try runAm(["global-rules", "claude"], in: paths.root, env: ["HOME": fakeHome])
        #expect(claudeRun.status == 0)

        let codexHome = URL(fileURLWithPath: fakeHome).appendingPathComponent(".codex/AGENTS.md")
        let claudeHome = URL(fileURLWithPath: fakeHome).appendingPathComponent(".claude/CLAUDE.md")
        let codexLink = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/codex/AGENTS.md")

        #expect(try canonicalPath(symlinkDestination(atPath: codexLink.path)) == canonicalPath(codexHome.path))

        let edited = Data("# Edited via project symlink\n".utf8)
        try edited.write(to: codexLink)

        #expect(try Data(contentsOf: codexHome) == edited)
        #expect(try Data(contentsOf: claudeHome) == Data(contentsOf: Self.templateURL))
    }

    @Test("am global-rules agy copies the built-in template to ~/.gemini/GEMINI.md and symlinks .agentmux/agy/GEMINI.md")
    func installsAgyGlobalRules() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.agy)]))
        let fakeHome = try scratchDirectory()

        let run = try runAm(["global-rules", "agy"], in: paths.root, env: ["HOME": fakeHome])
        #expect(run.status == 0)
        #expect(run.stdout.contains(".agentmux/agy/GEMINI.md"))

        let homeFile = URL(fileURLWithPath: fakeHome).appendingPathComponent(".gemini/GEMINI.md")
        let projectLink = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/agy/GEMINI.md")

        #expect(try Data(contentsOf: homeFile) == Data(contentsOf: Self.templateURL))

        var linkInfo = stat()
        #expect(lstat(projectLink.path, &linkInfo) == 0)
        #expect((linkInfo.st_mode & S_IFMT) == S_IFLNK)
        #expect(try canonicalPath(symlinkDestination(atPath: projectLink.path)) == canonicalPath(homeFile.path))
    }

    @Test("Existing user global rules file is kept untouched and only symlinked into .agentmux/<agent>/")
    func preservesExistingHomeRulesFile() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex)]))
        let fakeHome = try scratchDirectory()
        let codexDir = URL(fileURLWithPath: fakeHome).appendingPathComponent(".codex")
        let codexHome = codexDir.appendingPathComponent("AGENTS.md")
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)

        let customContent = Data("# My existing codex rules\n".utf8)
        try customContent.write(to: codexHome)

        let run = try runAm(["global-rules", "codex"], in: paths.root, env: ["HOME": fakeHome])
        #expect(run.status == 0)

        let projectLink = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/codex/AGENTS.md")
        #expect(try Data(contentsOf: codexHome) == customContent)
        #expect(try Data(contentsOf: projectLink) == customContent)

        var linkInfo = stat()
        #expect(lstat(projectLink.path, &linkInfo) == 0)
        #expect((linkInfo.st_mode & S_IFMT) == S_IFLNK)
    }

    @Test("Re-running am global-rules when already linked to the same file is idempotent")
    func reRunningIsIdempotent() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex)]))
        let fakeHome = try scratchDirectory()

        let first = try runAm(["global-rules", "codex"], in: paths.root, env: ["HOME": fakeHome])
        #expect(first.status == 0)

        let codexHome = URL(fileURLWithPath: fakeHome).appendingPathComponent(".codex/AGENTS.md")
        let customContent = Data("# Customized after first sync\n".utf8)
        try customContent.write(to: codexHome)

        let second = try runAm(["global-rules", "codex"], in: paths.root, env: ["HOME": fakeHome])
        #expect(second.status == 0)
        #expect(second.stdout.lowercased().contains("already linked"))
        #expect(try Data(contentsOf: codexHome) == customContent)
    }

    @Test("am global-rules refuses to overwrite an existing regular file, other symlink, or directory in .agentmux/<agent>/")
    func refusesConflictsAtProjectLinkPath() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex)]))
        let fakeHome = try scratchDirectory()

        // Regular file conflict for codex
        let codexAgentDir = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/codex")
        try FileManager.default.createDirectory(at: codexAgentDir, withIntermediateDirectories: true)
        let regularFile = codexAgentDir.appendingPathComponent("AGENTS.md")
        let original = Data("# Keep my local file\n".utf8)
        try original.write(to: regularFile)

        let regularRun = try runAm(["global-rules", "codex"], in: paths.root, env: ["HOME": fakeHome])
        #expect(regularRun.status != 0)
        #expect(regularRun.stderr.contains("already exists"))
        #expect(try Data(contentsOf: regularFile) == original)
        var homeInfo = stat()
        let codexHome = URL(fileURLWithPath: fakeHome).appendingPathComponent(".codex/AGENTS.md")
        #expect(lstat(codexHome.path, &homeInfo) == -1 && errno == ENOENT)

        // Symlink pointing elsewhere conflict for claude
        let claudeAgentDir = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/claude")
        try FileManager.default.createDirectory(at: claudeAgentDir, withIntermediateDirectories: true)
        let otherTarget = URL(fileURLWithPath: fakeHome).appendingPathComponent("other.md")
        try Data("# Other\n".utf8).write(to: otherTarget)
        let wrongLink = claudeAgentDir.appendingPathComponent("CLAUDE.md")
        try FileManager.default.createSymbolicLink(atPath: wrongLink.path, withDestinationPath: otherTarget.path)

        let wrongLinkRun = try runAm(["global-rules", "claude"], in: paths.root, env: ["HOME": fakeHome])
        #expect(wrongLinkRun.status != 0)
        #expect(wrongLinkRun.stderr.contains("different target"))
        #expect(try symlinkDestination(atPath: wrongLink.path) == otherTarget.path)

        // Directory conflict for agy
        let dirConflict = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/agy/GEMINI.md")
        try FileManager.default.createDirectory(at: dirConflict, withIntermediateDirectories: true)

        let dirRun = try runAm(["global-rules", "agy"], in: paths.root, env: ["HOME": fakeHome])
        #expect(dirRun.status != 0)
        #expect(dirRun.stderr.contains("already exists"))
        var info = stat()
        #expect(lstat(dirConflict.path, &info) == 0)
        #expect((info.st_mode & S_IFMT) == S_IFDIR)
    }

    @Test("am global-rules refuses invalid home targets such as a directory or dangling symlink")
    func refusesInvalidHomeTarget() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex)]))
        let fakeHome = try scratchDirectory()

        // Home path is a directory
        let codexHomeDir = URL(fileURLWithPath: fakeHome).appendingPathComponent(".codex/AGENTS.md")
        try FileManager.default.createDirectory(at: codexHomeDir, withIntermediateDirectories: true)

        let dirRun = try runAm(["global-rules", "codex"], in: paths.root, env: ["HOME": fakeHome])
        #expect(dirRun.status != 0)
        #expect(dirRun.stderr.contains("not a regular file"))
        let codexLink = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/codex/AGENTS.md")
        var info = stat()
        #expect(lstat(codexLink.path, &info) == -1 && errno == ENOENT)

        // Home path is a dangling symlink
        let claudeDir = URL(fileURLWithPath: fakeHome).appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let danglingHome = claudeDir.appendingPathComponent("CLAUDE.md")
        try FileManager.default.createSymbolicLink(
            atPath: danglingHome.path,
            withDestinationPath: URL(fileURLWithPath: fakeHome).appendingPathComponent("missing.md").path
        )

        let danglingRun = try runAm(["global-rules", "claude"], in: paths.root, env: ["HOME": fakeHome])
        #expect(danglingRun.status != 0)
        #expect(danglingRun.stderr.contains("not a regular file"))
        #expect(lstat(danglingHome.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK)
        let claudeLink = URL(fileURLWithPath: paths.root).appendingPathComponent(".agentmux/claude/CLAUDE.md")
        #expect(lstat(claudeLink.path, &info) == -1 && errno == ENOENT)
    }

    @Test("am global-rules requires exactly one valid agent argument")
    func validatesArguments() throws {
        let paths = try projectFixture(gateways: GatewayFile(gateways: [try officialGateway(.codex)]))
        let fakeHome = try scratchDirectory()

        let missing = try runAm(["global-rules"], in: paths.root, env: ["HOME": fakeHome])
        #expect(missing.status != 0)
        #expect(missing.stderr.contains("Usage: am global-rules"))

        let extra = try runAm(["global-rules", "codex", "extra"], in: paths.root, env: ["HOME": fakeHome])
        #expect(extra.status != 0)
        #expect(extra.stderr.contains("Usage: am global-rules"))

        let unknown = try runAm(["global-rules", "bogus"], in: paths.root, env: ["HOME": fakeHome])
        #expect(unknown.status != 0)
        #expect(unknown.stderr.contains("Unknown agent"))
    }

    @Test("am global-rules outside a project points at am init without writing to home")
    func requiresProject() throws {
        let fakeHome = try scratchDirectory()
        let run = try runAm(["global-rules", "codex"], in: try scratchDirectory(), env: ["HOME": fakeHome])
        #expect(run.status != 0)
        #expect(run.stderr.contains("am init"))

        let codexHome = URL(fileURLWithPath: fakeHome).appendingPathComponent(".codex/AGENTS.md")
        var info = stat()
        #expect(lstat(codexHome.path, &info) == -1 && errno == ENOENT)
    }

    @Test("--help advertises am global-rules")
    func helpListsGlobalRules() throws {
        let run = try runAm(["--help"], in: try scratchDirectory())
        #expect(run.status == 0)
        #expect(run.stdout.contains("am global-rules"))
    }
}
