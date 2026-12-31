// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "am",
    platforms: [.macOS(.v15)],
    targets: [
        // No external dependencies: configuration is JSON (Codable), argument
        // parsing and the interactive menu are written here.
        .executableTarget(
            name: "am",
            path: "Sources/am",
            plugins: [.plugin(name: "EmbedTemplates")]
        ),
        .executableTarget(
            name: "EmbedTemplatesTool",
            path: "Tools/EmbedTemplatesTool"
        ),
        .plugin(
            name: "EmbedTemplates",
            capability: .buildTool(),
            dependencies: ["EmbedTemplatesTool"],
            path: "Plugins/EmbedTemplates"
        ),
        .testTarget(name: "amTests", dependencies: ["am"], path: "Tests/amTests"),
    ]
)
