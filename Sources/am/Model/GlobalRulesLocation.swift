import Foundation

/// Official user-level global rules location for an AI coding agent.
struct GlobalRulesLocation: Equatable {
    let homeDirectoryName: String
    let fileName: String

    func userDirectory(in homeDirectory: String) -> String {
        (homeDirectory as NSString).appendingPathComponent(homeDirectoryName)
    }

    func userFile(in homeDirectory: String) -> String {
        (userDirectory(in: homeDirectory) as NSString).appendingPathComponent(fileName)
    }

    var displayHomePath: String {
        "~/\(homeDirectoryName)/\(fileName)"
    }
}
