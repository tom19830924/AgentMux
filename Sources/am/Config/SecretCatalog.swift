/// The names of stored and referenced keys, with their usage by gateway and agent.
/// The catalog keeps no secret values.
struct SecretCatalog {
    struct Usage: Hashable {
        let gatewayID: String
        let agentID: String
    }

    struct Entry {
        let name: String
        let isStored: Bool
        let usages: Set<Usage>
        let sharedGatewayIDs: Set<String>

        var isReferenced: Bool { !usages.isEmpty || !sharedGatewayIDs.isEmpty }

        var usageSummary: String {
            var agentsByGateway: [String: [String]] = [:]
            for usage in usages {
                agentsByGateway[usage.gatewayID, default: []].append(usage.agentID)
            }

            let allGateways = Set(agentsByGateway.keys).union(sharedGatewayIDs).sorted()
            return allGateways.map { gatewayID in
                if let agents = agentsByGateway[gatewayID], !agents.isEmpty {
                    return "\(gatewayID) (\(agents.sorted().joined(separator: ", ")))"
                }
                return "\(gatewayID) (default)"
            }.joined(separator: ", ")
        }
    }

    let entries: [Entry]

    init(config: GatewayFile, secretsFile: String) throws {
        self.init(config: config, storedNames: Set(try SecretStore.load(secretsFile).keys))
    }

    init(config: GatewayFile, storedNames: Set<String>) {
        var usagesByName: [String: Set<Usage>] = [:]
        var sharedByName: [String: Set<String>] = [:]

        for gateway in config.gateways {
            // A shared default can refer to a key before an agent inherits it.
            if let name = gateway.sharedConnection?.secretName {
                sharedByName[name, default: []].insert(gateway.id)
            }
            for (agentID, agentConfig) in gateway.agents {
                let usage = Usage(gatewayID: gateway.id, agentID: agentID)
                let values = Array((agentConfig.settings ?? [:]).values)
                    + Array((agentConfig.env ?? [:]).values)
                    + (agentConfig.args ?? [])
                for name in values.flatMap(SecretReference.names(in:)) {
                    usagesByName[name, default: []].insert(usage)
                }
            }
        }

        let allNames = storedNames.union(usagesByName.keys).union(sharedByName.keys).sorted()
        entries = allNames.map { name in
            Entry(
                name: name,
                isStored: storedNames.contains(name),
                usages: usagesByName[name] ?? [],
                sharedGatewayIDs: sharedByName[name] ?? []
            )
        }
    }

    func referenced(byGateway gatewayID: String, agentID: String) -> [Entry] {
        let usage = Usage(gatewayID: gatewayID, agentID: agentID)
        return entries.filter { $0.usages.contains(usage) }
    }
}
