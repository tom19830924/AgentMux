// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "am",
    platforms: [.macOS(.v13)],
    targets: [
        // No external dependencies: configuration is JSON (Codable), argument
        // parsing and the interactive menu are written here.
        .executableTarget(
            name: "am",
            path: "Sources/am",
            plugins: [.plugin(name: "EmbedStatusLineTemplates")]
        ),
        .executableTarget(
            name: "EmbedStatusLineTemplatesTool",
            path: "Tools/EmbedStatusLineTemplatesTool"
        ),
        .plugin(
            name: "EmbedStatusLineTemplates",
            capability: .buildTool(),
            dependencies: ["EmbedStatusLineTemplatesTool"],
            path: "Plugins/EmbedStatusLineTemplates"
        ),
        .testTarget(name: "amTests", dependencies: ["am"], path: "Tests/amTests"),
    ]
)
