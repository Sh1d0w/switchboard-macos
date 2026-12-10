// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Switchboard",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Switchboard", targets: ["Switchboard"])],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.6.0"),
    ],
    targets: [
        .executableTarget(
            name: "Switchboard",
            dependencies: [.product(name: "Markdown", package: "swift-markdown")],
            path: "Sources/Switchboard",
            exclude: ["Views/Artifacts/Resources/mermaid.LICENSE"],
            resources: [.copy("Views/Artifacts/Resources/mermaid.min.js")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SwitchboardTests",
            dependencies: ["Switchboard"],
            path: "Tests/SwitchboardTests",
            // the shared review-notes fixture (switchboard-core: docs/site/reference/fixtures/), copied by hand
            resources: [.copy("Fixtures")]
        ),
    ]
)
