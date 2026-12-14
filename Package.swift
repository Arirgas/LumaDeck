// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LumaDeck",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "LumaDeck", targets: ["LumaDeck"])],
    targets: [
        .executableTarget(
            name: "LumaDeck", dependencies: ["DeckCore", "LightKit", "MonitorKit", "StudioKit", "DeviceKit"]),
        .target(name: "DisplayBridge", linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ColorSync")]),
        .target(name: "DeckCore", dependencies: ["DisplayBridge"]),
        .target(
            name: "LightBridge",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ColorSync"), .linkedFramework("QuartzCore")]),
        .target(name: "LightKit", dependencies: ["LightBridge"]),
        .target(
            name: "SignalBridge",
            linkerSettings: [
                .linkedFramework("Foundation"), .linkedFramework("IOKit"), .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"), .linkedFramework("CoreGraphics"),
            ]),
        .target(name: "DeviceKit", dependencies: ["SignalBridge"]),
        .testTarget(name: "DeviceKitTests", dependencies: ["DeviceKit"]),
        .target(
            name: "MonitorBridge",
            linkerSettings: [
                .linkedFramework("IOKit"), .linkedFramework("CoreGraphics"), .linkedFramework("Foundation"),
            ]),
        .target(name: "MonitorKit", dependencies: ["MonitorBridge"]),
        .target(
            name: "VirtualBridge",
            linkerSettings: [
                .linkedFramework("CoreGraphics"), .linkedFramework("Foundation"),
            ]),
        .target(name: "StudioKit", dependencies: ["VirtualBridge"]),
        .testTarget(
            name: "BenchTests", dependencies: ["DeckCore", "DeviceKit", "LightKit", "SignalBridge", "MonitorKit"]),
        .testTarget(name: "DeckCoreTests", dependencies: ["DeckCore"]),
        .testTarget(name: "MonitorKitTests", dependencies: ["MonitorKit"]),
        .testTarget(name: "StudioKitTests", dependencies: ["StudioKit"]),
        .testTarget(name: "LightKitTests", dependencies: ["LightKit"]),
    ]
)
