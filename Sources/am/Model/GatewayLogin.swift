import Foundation

enum GatewayLogin: Equatable {
    /// The agent's own login; AgentMux only cancels what the project pins.
    case official
    /// A third-party endpoint with a validated URL and an optional key.
    case custom(gatewayID: String, baseURL: String, secretName: String?)
}
