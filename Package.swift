// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Aguacate",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AguacateCore", targets: ["AguacateCore"]),
        .executable(name: "Aguacate", targets: ["Aguacate"])
    ],
    targets: [
        .target(
            name: "AguacateCore",
            path: "Sources/AguacateCore",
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
            name: "Aguacate",
            dependencies: ["AguacateCore"],
            path: "Sources/AguacateApp"
        ),
        .testTarget(
            name: "AguacateTests",
            dependencies: ["AguacateCore"],
            path: "Tests/AguacateTests"
        )
    ]
)
