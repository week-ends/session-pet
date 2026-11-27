// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SessionPet",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "SessionPet",
            path: "Sources/SessionPet"
        )
    ]
)
