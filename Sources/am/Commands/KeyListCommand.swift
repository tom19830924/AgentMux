import Foundation

func keyListCommand(paths suppliedPaths: ProjectPaths? = nil) throws -> Int32 {
    let paths = try suppliedPaths ?? ProjectPaths.require()
    let config = try GatewayStore.load(paths.configFile)
    let catalog = try SecretCatalog(config: config, secretsFile: paths.secretsFile)

    guard !catalog.entries.isEmpty else {
        Terminal.write(
            "\(ansi.dim("No keys yet — run")) am add \(ansi.dim("to set up a gateway with a key"))\n"
        )
        return 0
    }

    var lines = [ansi.dim(relativeToCurrentDirectory(paths.secretsFile)), ""]
    let nameWidth = catalog.entries.map(\.name.count).max() ?? 0

    for entry in catalog.entries {
        let paddedName = entry.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
        let status: String
        let detail: String
        if !entry.isStored {
            status = ansi.red("missing")
            detail = entry.usageSummary
        } else if entry.isReferenced {
            status = ansi.green("stored ")
            detail = entry.usageSummary
        } else {
            status = ansi.yellow("unused ")
            detail = ansi.dim("not referenced")
        }
        lines.append("\(ansi.bold(paddedName))  \(status)  \(detail)")
    }

    Terminal.write(lines.joined(separator: "\n") + "\n")
    return 0
}
