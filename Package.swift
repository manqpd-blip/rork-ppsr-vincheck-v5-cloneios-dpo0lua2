// swift-tools-version: 6.2
import PackageDescription

/// Host package for pure Swift 6.2 modules extracted from the Xcode app.
/// The iOS app target remains in `ios/PPSRVINCheckV2.xcodeproj`; this package
/// owns shared, testable cores as they are carved out of god types.
let package = Package(
    name: "PPSRVINCheckCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v15),
    ],
    products: [
        .library(name: "PPSRVINCheckCore", targets: ["PPSRVINCheckCore"]),
    ],
    targets: [
        .target(
            name: "PPSRVINCheckCore",
            path: "Sources/PPSRVINCheckCore"
        ),
        .testTarget(
            name: "PPSRVINCheckCoreTests",
            dependencies: ["PPSRVINCheckCore"],
            path: "Tests/PPSRVINCheckCoreTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
