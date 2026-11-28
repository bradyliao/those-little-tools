// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LittleTools",
    platforms: [.macOS(.v13)],
    targets: [
        // C code for the System Management Controller (fans, charging) and
        // HID temperature sensors. Kept in C so the struct layout matches the kernel.
        .target(
            name: "CSupport",
            path: "Sources/CSupport",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
        ),
        // Code shared by the app and the root helper (SMC wrapper, socket protocol).
        .target(
            name: "Shared",
            dependencies: ["CSupport"],
            path: "Sources/Shared",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        // The app (window + menu bar icon).
        .executableTarget(
            name: "LittleTools",
            dependencies: ["Shared", "CSupport"],
            path: "Sources/LittleTools",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
            ]
        ),
        // Root daemon that writes fan speed and charging state.
        .executableTarget(
            name: "LittleToolsHelper",
            dependencies: ["Shared", "CSupport"],
            path: "Sources/LittleToolsHelper",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
    ]
)
