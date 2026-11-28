// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "AlbumPicker",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "AlbumPicker", path: "Sources/AlbumPicker")
    ]
)
