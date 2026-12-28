import Foundation
import PackagePlugin

@main
struct EmbedStatusLineTemplates: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        let tool = try context.tool(named: "EmbedStatusLineTemplatesTool")
        let templates: [(name: String, url: URL)] = [
            ("agy", context.package.directoryURL.appending(path: "Templates/agy/statusline.sh")),
            ("claude", context.package.directoryURL.appending(path: "Templates/claude/statusline.sh")),
            ("codex", context.package.directoryURL.appending(path: "Templates/codex/statusline.sh")),
        ]
        let outputFile = context.pluginWorkDirectoryURL
            .appending(path: "GeneratedStatusLineTemplates.swift")

        var arguments = [outputFile.path(percentEncoded: false)]
        for template in templates {
            arguments.append(template.name)
            arguments.append(template.url.path(percentEncoded: false))
        }

        return [
            .buildCommand(
                displayName: "Embedding built-in status line templates",
                executable: tool.url,
                arguments: arguments,
                inputFiles: templates.map(\.url),
                outputFiles: [outputFile]
            )
        ]
    }
}
