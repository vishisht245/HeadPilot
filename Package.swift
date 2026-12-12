// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HeadPilot",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "HeadPilot", targets: ["HeadPilot"]),
    ],
    targets: [
        // Pure, deterministic logic: pointer math, gesture + dwell detection, smart assist, settings.
        .target(name: "HeadPilotCore"),
        // The macOS app: Android Head Tracker HID, CoreMotion, CGEvent, IOBluetooth, CoreAudio, UI.
        .executableTarget(
            name: "HeadPilot",
            dependencies: ["HeadPilotCore"],
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreMotion"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("SceneKit"),
            ]
        ),
        .testTarget(name: "HeadPilotCoreTests", dependencies: ["HeadPilotCore"]),
        .testTarget(name: "HeadPilotAppTests", dependencies: ["HeadPilot"]),
    ],
    swiftLanguageModes: [.v5]
)
