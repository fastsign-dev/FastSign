// swift-tools-version: 6.0

import Foundation
import PackageDescription

// Static OpenSSL libcrypto for iOS arm64, built by scripts/build-openssl.sh.
let openssl = Context.packageDirectory + "/Vendor/openssl"

// The signer spends its time in a few tight loops. Debug builds leave them unoptimised, several times slower than what
// people get, and release builds go for size, which keeps the page hasher's state in memory instead of registers.
let optimise = "-O2"

// Official builds add FastSign's own feed client in Sources/FastSign/Private (see Feed/CatalogueFeed.swift).
let isOfficial = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Sources/FastSign/Private/FeedClient.swift")

let package = Package(
    name: "FastSign",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        // An xtool project should contain exactly one library product,
        // representing the main app.
        .library(
            name: "FastSign",
            targets: ["FastSign"]
        ),
    ],
    targets: [
        .target(
            name: "FastSign",
            dependencies: ["Burrow", "ZSign"],
            // ElleKit/CydiaSubstrate (pinned by scripts/third-party.sh), the tweaks that come with FastSign
            // (scripts/build-tweaks.sh) and the licence texts keep their folders.
            resources: [.process("Assets"), .copy("ElleKit"), .copy("ReadyTweaks"), .copy("Notices")],
            swiftSettings: isOfficial ? [.define("OFFICIAL_BUILD")] : []
        ),
        // Signs an IPA without unpacking it. It has its own repository: https://github.com/fastsign-dev/Burrow
        .target(
            name: "Burrow",
            exclude: [".github", "docs", "tests", "tools", "LICENSE", "Makefile", "NOTICE", "README.md"],
            sources: ["src"],
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-I", openssl + "/include", optimise])]
        ),
        // Upstream zsign v1.1.3 (MIT) + FastSign's C API (include/zsign_api.h). Patches: Sources/ZSign/PATCHES.md.
        .target(
            name: "ZSign",
            exclude: ["upstream/LICENSE", "PATCHES.md"],
            cSettings: [
                .headerSearchPath("upstream"),
                .headerSearchPath("upstream/common"),
                .unsafeFlags(["-I", openssl + "/include", "-w", optimise]),
            ],
            cxxSettings: [
                .headerSearchPath("upstream"),
                .headerSearchPath("upstream/common"),
                .define("ZSIGN_VERSION", to: "1.1.3-fastsign"),
                .unsafeFlags(["-I", openssl + "/include", "-w", optimise]),
            ],
            linkerSettings: [
                .unsafeFlags(["-L", openssl + "/lib"]),
                .linkedLibrary("crypto"),
                .linkedLibrary("z"),
            ]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
