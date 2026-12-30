import Foundation
import PackagePlugin

@main
struct EmbedTemplates: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        let tool = try context.tool(named: "EmbedTemplatesTool")
        let templates: [(name: String, url: URL)] = [
            ("statusLineAgy", context.package.directoryURL.appending(path: "Templates/agy/statusline.sh")),
            ("statusLineClaude", context.package.directoryURL.appending(path: "Templates/claude/statusline.sh")),
            ("statusLineCodex", context.package.directoryURL.appending(path: "Templates/codex/statusline.sh")),
            ("globalRules", context.package.directoryURL.appending(path: "Templates/AGENTS.md")),
        ]
        let outputFile = context.pluginWorkDirectoryURL
            .appending(path: "GeneratedTemplates.swift")

        var arguments = [outputFile.path(percentEncoded: false)]
        for template in templates {
            arguments.append(template.name)
            arguments.append(template.url.path(percentEncoded: false))
        }

        return [
            .buildCommand(
                displayName: "Embedding built-in templates",
                executable: tool.url,
                arguments: arguments,
                inputFiles: templates.map(\.url),
                outputFiles: [outputFile]
            )
        ]
    }
}
