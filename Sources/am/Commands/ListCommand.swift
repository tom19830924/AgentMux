import Foundation

func listCommand() throws -> Int32 {
    let paths = try ProjectPaths.require()
    let config = try GatewayStore.load(paths.configFile)
    let catalog = try SecretCatalog(config: config, secretsFile: paths.secretsFile)

    var lines = [ansi.dim(relativeToCurrentDirectory(paths.configFile)), ""]

    guard !config.gateways.isEmpty else {
        Terminal.write("\(ansi.dim("No gateways yet — run")) am add \(ansi.dim("to create one"))\n")
        return 0
    }

    for gateway in config.gateways {
        // The id is only worth repeating when a hand-written label differs from it.
        lines.append(
            gateway.displayName == gateway.id
                ? ansi.bold(gateway.id)
                : "\(ansi.bold(gateway.displayName)) \(ansi.dim("(\(gateway.id))"))"
        )

        for agent in Agent.allCases {
            guard gateway.bindings[agent.id] != nil else { continue }

            let referenced = catalog.referenced(byGateway: gateway.id, agentID: agent.id)
            let missing = referenced.filter { !$0.isStored }.map(\.name)
            let status: String
            if referenced.isEmpty {
                status = ansi.dim("no key needed")
            } else if missing.isEmpty {
                status = ansi.green("key set (\(referenced.map(\.name).joined(separator: ", ")))")
            } else {
                status = ansi.red("missing key: \(missing.joined(separator: ", "))")
            }

            lines.append("  \(agent.id.padding(toLength: 7, withPad: " ", startingAt: 0))  \(status)")
        }
        lines.append("")
    }

    Terminal.write(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n")
    return 0
}

func relativeToCurrentDirectory(_ path: String) -> String {
    let current = FileManager.default.currentDirectoryPath + "/"
    return path.hasPrefix(current) ? String(path.dropFirst(current.count)) : path
}
