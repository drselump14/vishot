// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Vishot",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Vishot", path: "Sources/Vishot")
    ]
)
