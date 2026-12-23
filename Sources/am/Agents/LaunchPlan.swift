/// A prepared, validated launch. The raw environment is kept private to
/// execution; a preview uses only the masked snapshot.
struct LaunchPlan {
    let command: String
    let passthroughArguments: [String]
    let maskedEnvironment: [String: String]
    private let injection: Injection

    var inlineSettings: String? { injection.inlineSettings }
    var configuredArguments: [String] { injection.configuredArguments }
    var arguments: [String] { injection.args + passthroughArguments }

    init(agent: Agent, gateway: Gateway, paths: ProjectPaths, passthroughArguments: [String]) throws {
        guard let config = gateway.bindings[agent.id]?.config else {
            throw AgentMuxError("Gateway \"\(gateway.id)\" has no \(agent.id) set up")
        }

        let resolver = try SecretResolver(file: paths.secretsFile)
        let context = InjectionContext(
            resolver: resolver,
            agyStatusLineFile: paths.agyStatusLineFile,
            codexStatusLineFile: paths.codexStatusLineFile,
            passthroughArguments: passthroughArguments
        ) { name in
            // Check here before the agent tries to fetch the key itself.
            guard resolver.has(name) else {
                throw AgentMuxError(
                    "No secret named \"\(name)\"",
                    hint: "Add \"\(name)\": \"<key>\" to \(paths.secretsFile)"
                )
            }
            return secretHelperCommand(secretsFile: paths.secretsFile, name: name)
        }

        let injection = try agent.build(config, context)
        // Command lines are visible in ps, including user-supplied arguments.
        guard !(injection.args + passthroughArguments).contains(where: resolver.containsSecret) else {
            throw AgentMuxError.keyOnCommandLine
        }

        command = agent.command
        self.passthroughArguments = passthroughArguments
        self.injection = injection
        maskedEnvironment = injection.env.mapValues(resolver.mask)
    }

    func execute() throws -> Never {
        try execAgent(command: command, args: arguments, env: injection.env)
    }
}
