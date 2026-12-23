// swift-tools-version: 6.0
import PackageDescription

// CryptoKit ships with macOS, so the app adds no dependency here. Building and
// testing the pure core on Linux needs the same API from swift-crypto; the
// clause is absent from the graph Xcode resolves on a Mac.
#if os(Linux)
let hashingPackages: [Package.Dependency] = [.package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1")]
let hashing: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto")]
#else
let hashingPackages: [Package.Dependency] = []
let hashing: [Target.Dependency] = []
#endif

let package = Package(
    name: "WriterFoundation",
    platforms: [.macOS(.v14)],
    products: [.library(name: "WriterFoundation", targets: ["WriterFoundation"])],
    dependencies: hashingPackages,
    targets: [
        .target(name: "WriterFoundation", dependencies: hashing),
        .testTarget(name: "WriterFoundationTests", dependencies: ["WriterFoundation"] + hashing)
    ],
    swiftLanguageModes: [.v6]
)
