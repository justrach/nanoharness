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
            url: "https://github.com/justrach/nanoattention/releases/download/v0.3.81/CohereASR.xcframework.zip",
            checksum: "f7b74cf63b0c24f4a31a5b569d9c19be8661a3fa7cbb5690b9ac0158f6da7658"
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
