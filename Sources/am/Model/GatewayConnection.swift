import Foundation

/// The connection a user configures, independent of any agent's launch syntax.
struct GatewayConnection: Codable, Equatable {
    let baseURL: String?
    let secretName: String?

    static func isValidBaseURL(_ value: String) -> Bool {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return false }
        return url.host != nil
    }

    func validatedLogin(gatewayID: String) throws -> GatewayLogin {
        if Agent.officialAgent(forGatewayID: gatewayID) != nil {
            guard baseURL == nil else {
                throw AgentMuxError("Official gateway \"\(gatewayID)\" cannot set a baseURL")
            }
            guard secretName == nil else {
                throw AgentMuxError("Official gateway \"\(gatewayID)\" cannot set a secretName")
            }
            return .official
        }

        guard let baseURL, Self.isValidBaseURL(baseURL) else {
            throw AgentMuxError("Gateway \"\(gatewayID)\" needs a valid baseURL")
        }
        if let secretName, SecretReference.wholeName(in: SecretReference.template(for: secretName)) != secretName {
            throw AgentMuxError("Gateway \"\(gatewayID)\" has an invalid secretName")
        }
        return .custom(gatewayID: gatewayID, baseURL: baseURL, secretName: secretName)
    }

    func agentConfig(for agent: Agent, gatewayID: String) throws -> AgentConfig {
        let login = try validatedLogin(gatewayID: gatewayID)
        let officialAgent = Agent.officialAgent(forGatewayID: gatewayID)
        if let officialAgent, officialAgent != agent {
            throw AgentMuxError("Official gateway \"\(gatewayID)\" only supports \(officialAgent.displayName)")
        }
        return agent.buildConfig(for: login)
    }
}
