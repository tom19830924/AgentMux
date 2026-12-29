import Foundation

struct InjectionContext {
    let resolver: SecretResolver
    /// Optional project-level status line script for the target agent.
    var statusLineFile: String? = nil
    var passthroughArguments: [String] = []
    /// Builds a shell command that prints the named secret, for an agent that
    /// can fetch its key on demand rather than being handed it up front.
    let secretHelperCommand: (String) throws -> String
}
