import Foundation

/// Concrete CLI specification for an AI coding agent (`agy`, `claude`, `codex`).
///
/// Common launch concerns — rejecting secret markers in `args`, detecting an
/// active project status line script, expanding `env` secrets, serializing
/// `--settings` JSON, and refusing any resolved secret on the command line —
/// are assembled centrally in `Agent.build(_:_:)`. Each concrete adapter only
/// maps the shared gateway configuration into its own CLI flags or settings.
protocol AgentAdapter {
    var displayName: String { get }
    var officialGatewayID: String { get }
    var injectionSummary: String { get }
    var statusLineTemplate: Data { get }
    var globalRulesLocation: GlobalRulesLocation { get }
    var minimumStatusLineVersion: SemanticVersion? { get }
    var requiresExecutableStatusLine: Bool { get }

    func buildConfig(for login: GatewayLogin) -> AgentConfig
    func assembleInjection(
        arguments: [String],
        settings: [String: String]?,
        statusLineFile: String?,
        context: InjectionContext
    ) throws -> (configuredArguments: [String], inlineSettings: String?)
}

extension AgentAdapter {
    var minimumStatusLineVersion: SemanticVersion? { nil }
    var requiresExecutableStatusLine: Bool { true }
}
