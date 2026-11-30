// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ArchiveExplorer",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ArchiveExplorer",
            path: "Sources/ArchiveExplorer"
        ),
    ]
)
