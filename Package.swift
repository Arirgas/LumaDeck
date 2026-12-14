// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LumaDeck",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "LumaDeck", targets: ["LumaDeck"])],
    targets: [
        .target(name: "LumaLanguage"),
        .testTarget(name: "LumaLanguageTests", dependencies: ["LumaLanguage"]),
        .executableTarget(
            name: "LumaDeck",
            dependencies: ["LumaLanguage", "DeckCore", "LightKit", "MonitorKit", "StudioKit", "DeviceKit"]),
        .target(name: "DisplayBridge", linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ColorSync")]),
        .target(name: "DeckCore", dependencies: ["LumaLanguage", "DisplayBridge"]),
        .target(
            name: "LightBridge",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ColorSync"), .linkedFramework("QuartzCore")]),
        .target(name: "LightKit", dependencies: ["LumaLanguage", "LightBridge"]),
        .target(
            name: "SignalBridge",
            linkerSettings: [
                .linkedFramework("Foundation"), .linkedFramework("IOKit"), .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"), .linkedFramework("CoreGraphics"),
            ]),
        .target(name: "DeviceKit", dependencies: ["LumaLanguage", "SignalBridge"]),
        .testTarget(name: "DeviceKitTests", dependencies: ["LumaLanguage", "DeviceKit"]),
        .target(
            name: "MonitorBridge",
            linkerSettings: [
                .linkedFramework("IOKit"), .linkedFramework("CoreGraphics"), .linkedFramework("Foundation"),
            ]),
        .target(name: "MonitorKit", dependencies: ["LumaLanguage", "MonitorBridge"]),
        .target(
            name: "VirtualBridge",
            linkerSettings: [
                .linkedFramework("CoreGraphics"), .linkedFramework("Foundation"),
            ]),
        .target(name: "StudioKit", dependencies: ["LumaLanguage", "VirtualBridge"]),
        .testTarget(
            name: "BenchTests", dependencies: ["DeckCore", "DeviceKit", "LightKit", "SignalBridge", "MonitorKit"]),
        .testTarget(name: "DeckCoreTests", dependencies: ["LumaLanguage", "DeckCore"]),
        .testTarget(name: "MonitorKitTests", dependencies: ["LumaLanguage", "MonitorKit"]),
        .testTarget(name: "StudioKitTests", dependencies: ["LumaLanguage", "StudioKit"]),
        .testTarget(name: "LightKitTests", dependencies: ["LumaLanguage", "LightKit"]),
    ]
)
