// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "boo_box",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "boo_box", targets: ["boo_box"]),
        .executable(name: "boobox-attach", targets: ["BooBoxAttach"]),
        .executable(name: "boobox-clone", targets: ["BooBoxClone"]),
        .executable(name: "boobox-proxy", targets: ["BooBoxProxy"]),
        .executable(name: "booboxd", targets: ["BooBoxDaemon"]),
        .executable(name: "boobox-overlay", targets: ["BooBoxOverlay"]),
    ],
    dependencies: [
        .package(url: "https://github.com/loeschg/GhosttyKit", exact: "1.4.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.76.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.28.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.10.0"),
    ],
    targets: [
        .executableTarget(
            name: "boo_box",
            dependencies: [
                .product(name: "GhosttyKit", package: "GhosttyKit"),
            ],
            path: "Sources/BooBox",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("sqlite3"),
                .linkedFramework("Carbon"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Security"),
                .linkedFramework("Virtualization"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .executableTarget(
            name: "BooBoxAttach",
            path: "Sources/BooBoxAttach"
        ),
        .executableTarget(
            name: "BooBoxClone",
            path: "Sources/BooBoxClone"
        ),
        .executableTarget(
            name: "BooBoxProxy",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            path: "Sources/BooBoxProxy"
        ),
        .executableTarget(
            name: "BooBoxDaemon",
            path: "Sources/BooBoxDaemon"
        ),
        .executableTarget(
            name: "BooBoxOverlay",
            path: "Sources/BooBoxOverlay",
            linkerSettings: [
                .linkedFramework("Security"),
            ]
        ),
    ]
)
