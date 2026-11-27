// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SC101Manager",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SC101Kit", targets: ["SC101Kit"]),
        .executable(name: "sc101", targets: ["sc101"]),
        .executable(name: "SC101ManagerApp", targets: ["SC101ManagerApp"]),
    ],
    targets: [
        .target(name: "SC101Kit"),
        .executableTarget(name: "sc101", dependencies: ["SC101Kit"]),
        .executableTarget(name: "SC101ManagerApp", dependencies: ["SC101Kit"]),
        .testTarget(name: "SC101KitTests", dependencies: ["SC101Kit"]),
    ]
)
