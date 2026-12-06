// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Updater",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Updater", type: .dynamic, targets: ["Updater"]),
    ],
    dependencies: [
        .package(path: "../../sdk/swift"),
        .package(path: "../notch-kit"),
    ],
    targets: [
        .target(name: "UpdaterCore"),
        .target(
            name: "Updater",
            dependencies: [
                "UpdaterCore",
                .product(name: "VehlaNotchSDK", package: "swift"),
                .product(name: "NotchKit", package: "notch-kit"),
            ]
        ),
        .testTarget(name: "UpdaterCoreTests", dependencies: ["UpdaterCore"]),
    ]
)
