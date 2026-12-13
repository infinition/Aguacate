// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Axolotl",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AxolotlCore", targets: ["AxolotlCore"]),
        .executable(name: "Axolotl", targets: ["Axolotl"])
    ],
    targets: [
        .target(
            name: "AxolotlCore",
            path: "Sources/AxolotlCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("WebKit"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "Axolotl",
            dependencies: ["AxolotlCore"],
            path: "Sources/AxolotlApp"
        ),
        .testTarget(
            name: "AxolotlTests",
            dependencies: ["AxolotlCore"],
            path: "Tests/AxolotlTests"
        )
    ]
)
