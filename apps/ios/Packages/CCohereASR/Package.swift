// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CCohereASR",
    platforms: [.iOS("18.0")],
    products: [
        .library(name: "CCohereASR", targets: ["CCohereASR"]),
    ],
    targets: [
        .binaryTarget(
            name: "CohereASR",
            url: "https://github.com/justrach/nanoattention/releases/download/v0.3.79/CohereASR.xcframework.zip",
            checksum: "eb50a72453f51c2a76e6bf672f9c0adfc2b6611cb6c2c52adef103e5fcf88953"
        ),
        .target(
            name: "CCohereASR",
            dependencies: ["CohereASR"],
            path: "Sources/CCohereASR",
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
            ]
        ),
    ]
)
