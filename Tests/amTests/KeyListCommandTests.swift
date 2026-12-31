import Foundation
import Testing

@testable import am

@Suite("am key ls")
struct KeyListCommandTests {
    @Test("Lists stored, unused, and missing keys with usages and never reveals values")
    func listsKeysWithStatusesAndUsages() throws {
        let alpha = try connectedGateway(
            id: "alpha",
            baseURL: "https://alpha.example.com",
            secretName: "shared_key",
            agents: [.claude, .codex]
        )
        let beta = try connectedGateway(
            id: "beta",
            baseURL: "https://beta.example.com",
            secretName: "shared_key",
            agents: [.codex]
        )
        let gamma = try connectedGateway(
            id: "gamma",
            baseURL: "https://gamma.example.com",
            secretName: "missing_key",
            agents: [.claude]
        )
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [alpha, beta, gamma, try officialGateway(.agy)]),
            secrets: [
                "shared_key": "sk-secret-shared-value",
                "orphan_key": "sk-secret-orphan-value",
            ]
        )

        let run = try runAm(["key", "ls"], in: paths.root)
        #expect(run.status == 0)
        #expect(run.stderr.isEmpty)
        #expect(run.stdout.contains(".agentmux/secrets.json"))
        #expect(!run.stdout.contains("sk-secret-shared-value"))
        #expect(!run.stdout.contains("sk-secret-orphan-value"))

        let lines = run.stdout.split(separator: "\n").map(String.init)
        let keyLines = Array(lines.dropFirst())
        #expect(keyLines.count == 3)
        #expect(keyLines[0].contains("missing_key"))
        #expect(keyLines[0].contains("missing"))
        #expect(keyLines[0].contains("gamma (claude)"))

        #expect(keyLines[1].contains("orphan_key"))
        #expect(keyLines[1].contains("unused"))
        #expect(keyLines[1].contains("not referenced"))

        #expect(keyLines[2].contains("shared_key"))
        #expect(keyLines[2].contains("stored"))
        #expect(keyLines[2].contains("alpha (claude, codex), beta (codex)"))
    }

    @Test("A gateway shared default with no inheriting agent is shown as referenced, not unused")
    func sharedDefaultOnlyKeyIsShownAsReferenced() throws {
        var gateway = Gateway(
            id: "dormant",
            label: nil,
            agents: [:],
            sharedConnection: GatewayConnection(baseURL: "https://dormant.example.com", secretName: "default_key")
        )
        try gateway.setConnection(
            GatewayConnection(baseURL: "https://override.example.com", secretName: "override_key"),
            for: .claude,
            inheritsSharedConnection: false
        )
        let paths = try projectFixture(
            gateways: GatewayFile(gateways: [gateway]),
            secrets: ["default_key": "sk-default-val", "override_key": "sk-override-val"]
        )

        let run = try runAm(["key", "ls"], in: paths.root)
        #expect(run.status == 0)
        #expect(run.stdout.contains("default_key"))
        #expect(run.stdout.contains("dormant (default)"))
        #expect(!run.stdout.contains("unused"))
        #expect(!run.stdout.contains("sk-default-val"))
        #expect(!run.stdout.contains("sk-override-val"))
    }

    @Test("Works from a nested subdirectory")
    func discoversProjectFromSubdirectory() throws {
        let paths = try projectFixture(secrets: ["alpha_key": "sk-nested-secret"])
        let nested = (paths.root as NSString).appendingPathComponent("src/nested")
        try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)

        let run = try runAm(["key", "ls"], in: nested)
        #expect(run.status == 0)
        #expect(run.stdout.contains("alpha_key"))
        #expect(run.stdout.contains("alpha (claude)"))
        #expect(!run.stdout.contains("sk-nested-secret"))
    }

    @Test("Works when secrets.json does not exist yet and does not create it")
    func missingSecretsFileShowsMissingKeysWithoutCreatingFile() throws {
        let paths = try projectFixture()
        try FileManager.default.removeItem(atPath: paths.secretsFile)

        let run = try runAm(["key", "ls"], in: paths.root)
        #expect(run.status == 0)
        #expect(run.stdout.contains("alpha_key"))
        #expect(run.stdout.contains("missing"))
        #expect(run.stdout.contains("alpha (claude)"))
        #expect(!FileManager.default.fileExists(atPath: paths.secretsFile))
    }

    @Test("Empty key catalog prints guidance and exits cleanly")
    func emptyCatalog() throws {
        let paths = try projectFixture(gateways: .empty(), secrets: [:])
        let run = try runAm(["key", "ls"], in: paths.root)
        #expect(run.status == 0)
        #expect(run.stdout.contains("No keys"))
        #expect(run.stdout.contains("am add"))
    }

    @Test("Without a project points at am init")
    func outsideProjectFails() throws {
        let run = try runAm(["key", "ls"], in: try scratchDirectory())
        #expect(run.status == 1)
        #expect(run.stderr.contains("am init"))
    }

    @Test("Malformed secrets.json fails without modifying the file")
    func malformedSecretsFails() throws {
        let paths = try projectFixture()
        let file = URL(fileURLWithPath: paths.secretsFile)
        let broken = Data("[".utf8)
        try broken.write(to: file)

        let run = try runAm(["key", "ls"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("Cannot read"))
        #expect(try Data(contentsOf: file) == broken)
    }

    @Test("Extra arguments are rejected with usage")
    func rejectsExtraArguments() throws {
        let paths = try projectFixture()
        let run = try runAm(["key", "ls", "extra"], in: paths.root)
        #expect(run.status == 1)
        #expect(run.stderr.contains("Usage: am key ls"))
    }
}
