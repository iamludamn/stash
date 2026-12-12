// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Eaty",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Eaty", targets: ["Stash"])
    ],
    targets: [
        .executableTarget(
            name: "Stash",
            path: "Sources/Stash",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit")
            ]
        ),
        .testTarget(name: "StashTests", dependencies: ["Stash"])
    ]
)
