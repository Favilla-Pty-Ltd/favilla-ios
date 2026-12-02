// swift-tools-version:5.9
// The Bitcoin wallet's core with no UI in it, so it builds and is tested on
// Linux (the workflow "bitcoin") as well as inside the iPhone app, where the
// same source files are compiled straight into the app target (project.yml).
import PackageDescription

let package = Package(
    name: "FavillaBitcoin",
    products: [.library(name: "FavillaBitcoin", targets: ["FavillaBitcoin"])],
    dependencies: [.package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0")],
    targets: [
        .target(name: "FavillaBitcoin", dependencies: [.product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))]),
        .executableTarget(name: "btctests", dependencies: ["FavillaBitcoin"]),
    ]
)
