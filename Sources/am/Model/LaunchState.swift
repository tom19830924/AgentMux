import Foundation

/// Remembers the last gateway chosen per agent, so the menu can preselect it.
struct LaunchState: Codable, Equatable {
    var lastGateway: [String: String]?

    init(lastGateway: [String: String]? = nil) {
        self.lastGateway = lastGateway
    }
}
