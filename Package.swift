// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Shotter",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Shotter", targets: ["Shotter"]),
    ],
    targets: [
        // Pure logic with no AppKit, so it can be unit tested.
        .target(name: "ShotterCore"),
        .executableTarget(
            name: "Shotter",
            dependencies: ["ShotterCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .testTarget(name: "ShotterCoreTests", dependencies: ["ShotterCore"]),
    ]
)
