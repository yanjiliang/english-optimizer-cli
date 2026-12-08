// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "UMic",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "UMicCore", targets: ["UMicCore"]),
        .executable(name: "UMic", targets: ["UMic"])
    ],
    targets: [
        .target(
            name: "UMicCore",
            path: "Sources/UMicCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "UMic",
            dependencies: ["UMicCore"],
            path: "Sources/UMic"
        ),
        .testTarget(
            name: "UMicTests",
            dependencies: ["UMicCore"],
            path: "Tests/UMicTests"
        )
    ]
)
