// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "NotchSnap",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "NotchSnap", type: .dynamic, targets: ["NotchSnap"]),
    ],
    dependencies: [
        .package(path: "../../sdk/swift"),
        .package(path: "../notch-kit"),
    ],
    targets: [
        .target(name: "NotchSnapCore"),
        .target(
            name: "NotchSnap",
            dependencies: [
                "NotchSnapCore",
                .product(name: "VehlaNotchSDK", package: "swift"),
                .product(name: "NotchKit", package: "notch-kit"),
            ]
        ),
        .testTarget(name: "NotchSnapCoreTests", dependencies: ["NotchSnapCore"]),
    ]
)
