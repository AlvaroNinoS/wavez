// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Wavez",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Wavez", path: "Sources/Wavez")
    ]
)
