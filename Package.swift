// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CMDE",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(
            name: "CMDECore",
            targets: ["CMDECore"]
        ),
        .executable(
            name: "CMDE",
            targets: ["CMDEApp"]
        ),
        .executable(
            name: "cmde-cli",
            targets: ["CMDECLI"]
        )
    ],
    targets: [
        .target(
            name: "CMDECore",
            dependencies: [],
            linkerSettings: [
                .linkedFramework("DiskArbitration"),
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "CMDEApp",
            dependencies: ["CMDECore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "CMDECLI",
            dependencies: ["CMDECore"]
        ),
        .testTarget(
            name: "CMDECoreTests",
            dependencies: ["CMDECore"]
        )
    ]
)
