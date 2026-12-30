// swift-tools-version: 6.0
// SPDX-License-Identifier: AGPL-3.0-only
// Hands Xcode the engine that tools/build-engine.sh makes.
import PackageDescription

let package = Package(name: "QuatriqEngine", platforms: [.iOS(.v18)],
                      products: [.library(name: "QuatriqEngine", targets: ["QuatriqEngine"])],
                      targets: [.binaryTarget(name: "QuatriqEngine", path: "QuatriqEngine.xcframework")])
