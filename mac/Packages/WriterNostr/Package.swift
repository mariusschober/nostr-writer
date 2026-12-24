// swift-tools-version: 6.0
import PackageDescription

#if os(Linux)
// See WriterFoundation: CryptoKit's API on Linux, where the core is also tested.
let hashingPackages: [Package.Dependency] = [.package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1")]
let hashing: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto")]
#else
let hashingPackages: [Package.Dependency] = []
let hashing: [Target.Dependency] = []
#endif

let package = Package(
    name: "WriterNostr", platforms: [.macOS(.v14)],
    products: [.library(name: "WriterNostr", targets: ["WriterNostr"])],
    dependencies: [
        .package(path: "../WriterFoundation"),
        .package(url: "https://github.com/21-DOT-DEV/swift-secp256k1.git", revision: "e70a10e036a55fffea31568f0af92d69b6d449cd"),
        .package(url: "https://github.com/krzyzanowskim/CryptoSwift.git", revision: "e45a26384239e028ec87fbcc788f513b67e10d8f")
    ] + hashingPackages,
    targets: [
        .target(name: "WriterNostr", dependencies: ["WriterFoundation", .product(name: "P256K", package: "swift-secp256k1"), .product(name: "CryptoSwift", package: "CryptoSwift")] + hashing),
        // Brings a library back without the app. See ../../SYNC-FORMAT.md.
        .executableTarget(name: "writer-restore", dependencies: ["WriterNostr"]),
        .testTarget(name: "WriterNostrTests", dependencies: ["WriterNostr", "WriterFoundation"], resources: [.copy("Vectors")])
    ],
    swiftLanguageModes: [.v6]
)
