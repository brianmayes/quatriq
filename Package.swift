// swift-tools-version: 6.0
// SPDX-License-Identifier: AGPL-3.0-only
import PackageDescription

let package = Package(
    name: "QuatriqCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "QuatriqCore", targets: ["QuatriqCore"])],
    targets: [
        .target(name: "QuatriqCore"),
        .testTarget(name: "QuatriqCoreTests", dependencies: ["QuatriqCore"], resources: [.copy("Fixtures")]),
    ]
)
