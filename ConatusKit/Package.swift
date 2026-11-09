// swift-tools-version: 6.0

import PackageDescription

// Everything below the screens: the server's logic ported to the phone (quick add, repeats,
// ordering), the database, the API client, sync and the session. No UIKit, so `swift test`
// runs it on the Mac without a simulator.
let package = Package(
    name: "ConatusKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "ConatusKit", targets: ["ConatusKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.0"),
    ],
    targets: [
        .target(
            name: "ConatusKit",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "ConatusKitTests",
            dependencies: ["ConatusKit"]
        ),
    ]
)
