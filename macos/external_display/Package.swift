// swift-tools-version: 5.9
// swift-tools-version 宣告建置此套件所需的最低 Swift 版本。

import PackageDescription

let package = Package(
    name: "external_display",
    platforms: [
        .macOS("12.0"),
    ],
    products: [
        .library(name: "external-display", targets: ["external_display"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
    ],
    targets: [
        .target(
            name: "external_display",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
            ],
            resources: [
                .process("PrivacyInfo.xcprivacy"),
            ]
        ),
    ]
)
