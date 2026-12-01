// swift-tools-version: 6.0
// Lớp nền tảng Apple dùng chung Mac/iOS: bọc ChiakiLib (C) và vietsub-core (Rust).
// Frameworks/*.xcframework sinh bởi native/build-chiaki-apple.sh và core/build-apple.sh.
import PackageDescription

let package = Package(
    name: "VietSubKit",
    platforms: [.macOS(.v15)],
    products: [.library(name: "VietSubKit", targets: ["VietSubKit"])],
    targets: [
        .binaryTarget(name: "ChiakiLib", path: "Frameworks/ChiakiLib.xcframework"),
        .binaryTarget(name: "VietSubCoreFFI", path: "Frameworks/VietSubCoreFFI.xcframework"),
        .target(
            name: "VietSubKit",
            dependencies: ["ChiakiLib", "VietSubCoreFFI"],
            linkerSettings: [
                // chiaki (Gestalt), curl (proxy/DNS hệ thống), zlib của curl
                .linkedFramework("CoreServices"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("Security"),
                .linkedLibrary("z"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
            ]
        ),
        .testTarget(name: "VietSubKitTests", dependencies: ["VietSubKit"], resources: [.copy("Fixtures")]),
    ]
)
