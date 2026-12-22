// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Silver",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Silver", targets: ["CoverCue"])
    ],
    targets: [
        .executableTarget(
            name: "CoverCue",
            path: "Sources/CoverCue"
        )
    ],
    swiftLanguageVersions: [.v5]
)
