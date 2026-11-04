// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CalendarSync",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CalendarSyncCore", targets: ["CalendarSyncCore"]),
        .executable(name: "CalendarSyncApp", targets: ["CalendarSyncApp"]),
        .executable(name: "calsync", targets: ["calsync"]),
    ],
    targets: [
        .target(
            name: "CalendarSyncCore",
            path: "Sources/CalendarSyncCore"
        ),
        .executableTarget(
            name: "CalendarSyncApp",
            dependencies: ["CalendarSyncCore"],
            path: "Sources/CalendarSyncApp"
        ),
        .executableTarget(
            name: "calsync",
            dependencies: ["CalendarSyncCore"],
            path: "Sources/calsync"
        ),
        // The Command Line Tools ship neither XCTest nor a linkable Swift Testing bundle,
        // so the tests are a plain executable: `swift run calsync-tests`.
        .executableTarget(
            name: "calsync-tests",
            dependencies: ["CalendarSyncCore"],
            path: "Sources/calsync-tests"
        ),
    ]
)
