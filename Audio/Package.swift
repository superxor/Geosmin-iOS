// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GeosminAudio",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "GeosminAudio", targets: ["GeosminAudio"]),
    ],
    targets: [
        .target(
            name: "CWavPack",
            exclude: ["LICENSE"],
            publicHeadersPath: "include",
            cSettings: [
                .define("ENABLE_DSD"),
                .define("HAVE___BUILTIN_CLZ"),
                .define("HAVE_FSEEKO"),
                .headerSearchPath("."),
            ]
        ),
        .target(
            name: "CSACD",
            publicHeadersPath: "include"
        ),
        .target(
            name: "GeosminAudio",
            dependencies: ["CWavPack", "CSACD"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "geosmin-decode",
            dependencies: ["GeosminAudio"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "GeosminAudioTests",
            dependencies: ["GeosminAudio"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
