// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "AIQuotaBar",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "QuotaCore", targets: ["QuotaCore"]),
        .executable(name: "AIQuotaBar", targets: ["QuotaBarApp"]),
    ],
    targets: [
        .target(name: "QuotaCore", path: "Sources/QuotaCore"),
        .executableTarget(
            name: "QuotaBarApp",
            dependencies: ["QuotaCore"],
            path: "Sources/QuotaBarApp"
        ),
        // CommandLineTools ships neither XCTest nor Swift Testing, so the
        // fixture suite is a plain executable check harness.
        // Run with: swift run QuotaCoreChecks
        .executableTarget(
            name: "QuotaCoreChecks",
            dependencies: ["QuotaCore"],
            path: "Tests/QuotaCoreTests"
        ),
    ]
)
