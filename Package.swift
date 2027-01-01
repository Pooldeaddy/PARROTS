// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "macSpeaker",
    platforms: [
        // 14.4 is the floor for the Core Audio process-tap API used for
        // per-application volume control.
        .macOS("14.4")
    ],
    targets: [
        .executableTarget(
            name: "macSpeaker",
            path: "Sources/macSpeaker",
            swiftSettings: [
                .unsafeFlags(["-parse-as-library"])
            ]
        )
    ]
)
