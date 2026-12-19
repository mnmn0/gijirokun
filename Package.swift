// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Gijirokun",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Gijirokun",
            path: "Sources/Gijirokun",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
